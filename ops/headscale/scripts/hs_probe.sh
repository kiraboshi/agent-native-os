#!/usr/bin/env bash
# Deterministic read-only Headscale probe — run by systemd timer every 2-5 minutes.
# NO LLM involved in continuous polling. Writes <export>/probe.json atomically and
# exits 0 (all ok), 1 (warning or critical present) so systemd OnFailure= can wake
# an agent or page a human on anomaly.
#
# Never touches prod DB or socket directly; uses hs_ctl.sh read/HTTP checks.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPS_HOME="${HS_OPS_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
CFG="${HS_PROBE_CONFIG:-/etc/headscale/config.yaml}"
STATE_DIR="${HS_PROBE_STATE_DIR:-/var/lib/headscale}"
BACKUP_DIR="${HS_PROBE_BACKUP_DIR:-/var/backups/headscale}"
EXPORT_DIR="${HS_PROBE_EXPORT_DIR:-/var/lib/hs-ops-export}"
if [[ -z "${HEADSCALE_BIN:-}" ]]; then
  if [[ -x /opt/headscale/current/headscale ]]; then
    HEADSCALE_BIN="/opt/headscale/current/headscale"
  else
    HEADSCALE_BIN="/usr/bin/headscale"
  fi
fi
BIN="$HEADSCALE_BIN"
MIN_DISK="${HS_PROBE_MIN_DISK_BYTES:-500000000}"
CERT_HOST="${HS_PROBE_CERT_HOST:-}"
CERT_MIN_SEC="${HS_PROBE_CERT_MIN_SECONDS:-604800}"
MAX_BACKUP_AGE="${HS_PROBE_MAX_BACKUP_AGE_SECONDS:-93600}"  # 26h
SKIP_SYSCTL="${HS_PROBE_SKIP_SYSTEMCTL:-0}"
REQUIRE_BACKUP="${HS_PROBE_REQUIRE_BACKUP:-0}"

mkdir -p "$EXPORT_DIR" 2>/dev/null || true
TMP_OUT="$(mktemp)"
trap 'rm -f "$TMP_OUT"' EXIT

set +e
HEALTH_JSON="$(HS_HEALTH_URL="${HS_HEALTH_URL:-}" HEADSCALE_BIN="$BIN" "$OPS_HOME/scripts/hs_ctl.sh" --bin "$BIN" --config "$CFG" health 2>/dev/null)"
POL_FILE="$(python3 -c '
import sys
sys.path.insert(0, sys.argv[2] + "/scripts")
try:
    from yaml_subset import parse_yaml
    c = parse_yaml(open(sys.argv[1], encoding="utf-8").read())
    print(str((c.get("policy") or {}).get("path") or ""))
except Exception:
    print("")
' "$CFG" "$OPS_HOME" 2>/dev/null || true)"
LP_ARGS=(live-policy-check)
if [[ -n "$POL_FILE" && -f "$POL_FILE" ]]; then LP_ARGS+=(--file "$POL_FILE"); fi
LP_JSON="$(HEADSCALE_BIN="$BIN" "$OPS_HOME/scripts/hs_ctl.sh" --bin "$BIN" --config "$CFG" "${LP_ARGS[@]}" 2>/dev/null)"
set -e

UNIT_ACTIVE=true
N_RESTARTS=0
EXEC_MAIN_STATUS=0
if [[ "$SKIP_SYSCTL" != "1" ]]; then
  if ! systemctl is-active --quiet headscale; then UNIT_ACTIVE=false; fi
  N_RESTARTS="$(systemctl show headscale -p NRestarts --value 2>/dev/null || echo -1)"
  EXEC_MAIN_STATUS="$(systemctl show headscale -p ExecMainStatus --value 2>/dev/null || echo -1)"
fi

CERT_EXPIRING_SOON=false
CERT_CHECKED=false
if [[ -n "$CERT_HOST" ]]; then
  CERT_CHECKED=true
  if ! { echo | timeout 10 openssl s_client -connect "${CERT_HOST}:443" -servername "$CERT_HOST" 2>/dev/null | timeout 10 openssl x509 -noout -checkend "$CERT_MIN_SEC" >/dev/null 2>&1; }; then
    CERT_EXPIRING_SOON=true
  fi
fi

HEALTH_JSON="$HEALTH_JSON" LP_JSON="$LP_JSON" UNIT_ACTIVE="$UNIT_ACTIVE" N_RESTARTS="$N_RESTARTS" \
EXEC_MAIN_STATUS="$EXEC_MAIN_STATUS" STATE_DIR="$STATE_DIR" BACKUP_DIR="$BACKUP_DIR" MIN_DISK="$MIN_DISK" \
CERT_CHECKED="$CERT_CHECKED" CERT_EXPIRING_SOON="$CERT_EXPIRING_SOON" MAX_BACKUP_AGE="$MAX_BACKUP_AGE" \
REQUIRE_BACKUP="$REQUIRE_BACKUP" python3 - "$TMP_OUT" <<'PY'
import glob, json, os, sys
from datetime import datetime, timezone

out_path = sys.argv[1]
def safe_json(s, default):
    try:
        v = json.loads(s) if s and s.strip() else default
        return v if isinstance(v, dict) else default
    except Exception:
        return default
health = safe_json(os.environ["HEALTH_JSON"], {"ok": False})
lp = safe_json(os.environ["LP_JSON"], {"ok": False, "loaded": False})
unit_active = os.environ["UNIT_ACTIVE"] == "true"
n_restarts = int(os.environ["N_RESTARTS"])
exec_main = int(os.environ["EXEC_MAIN_STATUS"])
state_dir = os.environ["STATE_DIR"]
bdir = os.environ["BACKUP_DIR"]
min_disk = int(os.environ["MIN_DISK"])
max_bak_age = int(os.environ["MAX_BACKUP_AGE"])
cert_checked = os.environ["CERT_CHECKED"] == "true"
cert_exp_soon = os.environ["CERT_EXPIRING_SOON"] == "true"
require_backup = os.environ["REQUIRE_BACKUP"] == "1"

free_bytes = 0
try:
    st = os.statvfs(state_dir)
    free_bytes = st.f_bavail * st.f_frsize
except OSError:
    pass
disk_low = free_bytes < min_disk

def size_of(name):
    p = os.path.join(state_dir, name)
    return os.path.getsize(p) if os.path.isfile(p) else 0

# Find newest backup manifest created_at across sidecar *.manifest.json and bundle subdir manifests.
newest_ts = None
for p in glob.glob(os.path.join(bdir, "*.manifest.json")) + glob.glob(os.path.join(bdir, "*", "manifest.json")):
    try:
        d = json.load(open(p, encoding="utf-8"))
        ts = d.get("created_at")
        dt = datetime.fromisoformat(ts.replace("Z", "+00:00")) if ts else None
        if dt and (newest_ts is None or dt > newest_ts):
            newest_ts = dt
    except Exception:
        continue
now = datetime.now(timezone.utc)
backup_age = (now - newest_ts).total_seconds() if newest_ts else None
backup_stale = backup_age is None or backup_age > max_bak_age

critical_reasons = []
warn_reasons = []
if not unit_active:
    critical_reasons.append("systemd unit headscale not active")
if not health.get("ok"):
    critical_reasons.append("HTTP /health failed or non-200/non-pass")
if not lp.get("ok"):
    if lp.get("loaded") is False:
        critical_reasons.append("POLICY NOT LOADED OR ALLOW-ALL ACTIVE (live policy check failed)")
    elif lp.get("matches_file") is False:
        critical_reasons.append("LIVE POLICY DRIFT (active policy differs from policy file on disk — rejected reload left stale disk file or live mismatch)")
    else:
        critical_reasons.append("live policy check failed (unreachable or error)")
if exec_main == 78:
    critical_reasons.append("headscale exited 78 (EX_CONFIG: rejected config/policy — do NOT blind-restart)")
if disk_low:
    critical_reasons.append(f"low disk space on state filesystem ({free_bytes} bytes free)")
if backup_stale:
    if require_backup or backup_age is not None:
        warn_reasons.append("backup missing or older than max age threshold" + ("" if backup_age is not None else " (no backup found)"))
if cert_exp_soon:
    warn_reasons.append(f"TLS certificate expires within {int(os.environ['CERT_MIN_SEC']) // 86400} days or TLS check failed")

severity = "critical" if critical_reasons else ("warning" if warn_reasons else "ok")
res = {
    "schema_version": "hs-probe/v1",
    "checked_at": now.isoformat().replace("+00:00", "Z"),
    "severity": severity,
    "ok": not critical_reasons and not warn_reasons,
    "critical_reasons": critical_reasons,
    "warn_reasons": warn_reasons,
    "systemd": {"unit_active": unit_active, "n_restarts": n_restarts, "exec_main_status": exec_main, "config_exit_78": exec_main == 78},
    "health": health,
    "policy": lp,
    "storage": {"free_bytes": free_bytes, "disk_low": disk_low, "db_bytes": size_of("db.sqlite"), "wal_bytes": size_of("db.sqlite-wal")},
    "backup": {"latest_created_at": newest_ts.isoformat().replace("+00:00", "Z") if newest_ts else None, "age_seconds": round(backup_age, 1) if backup_age is not None else None, "stale": backup_stale},
    "tls_cert": {"checked": cert_checked, "expiring_soon": cert_exp_soon},
}
text = json.dumps(res, indent=2, sort_keys=True) + "\n"
with open(out_path, "w", encoding="utf-8") as f:
    f.write(text)
PY

DEST="$EXPORT_DIR/probe.json"
cp "$TMP_OUT" "$DEST.tmp.$$"
chmod 0644 "$DEST.tmp.$$"
mv -Tf "$DEST.tmp.$$" "$DEST"
rm -f "$TMP_OUT"
trap - EXIT

cat "$DEST"
SEV="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["severity"])' "$DEST")"
[[ "$SEV" == "ok" ]]
