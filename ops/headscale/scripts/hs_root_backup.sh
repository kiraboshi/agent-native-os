#!/usr/bin/env bash
# Root systemd-timer entrypoint for nightly Headscale online backups + off-box sync hook
# + non-secret inventory export for read-only agents.
#
# Reads root-only /etc/headscale-ops/backup.conf (or $HS_BACKUP_CONF override for tests):
#   HS_BACKUP_AGE_RECIPIENT="age1..."       (required — refuses to write unencrypted prod backups)
#   HS_BACKUP_OFFBOX_CMD="..."              (optional shell command run with BACKUP_ARCHIVE env to sync off-box)
#   HS_BACKUP_VERIFY_IDENTITY_FILE=""       (optional age identity for local decrypt+integrity verify; default
#                                            empty on prod so prod does not hold decryption keys — verify on staging)
#
# Writes:
#   /var/backups/headscale/<ts>.tar.age and <ts>.manifest.json
#   /var/lib/hs-ops-export/inventory.json (NO secrets, NO key material, NO raw node IPs)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPS_HOME="${HS_OPS_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
CONF="${HS_BACKUP_CONF:-/etc/headscale-ops/backup.conf}"
if [[ -f "$CONF" ]]; then
  # shellcheck disable=SC1090
  source "$CONF"
fi

OUT_DIR="${HS_BACKUP_OUT_DIR:-/var/backups/headscale}"
EXPORT_DIR="${HS_BACKUP_EXPORT_DIR:-/var/lib/hs-ops-export}"
STATE_DIR="${HS_BACKUP_STATE_DIR:-/var/lib/headscale}"
ETC_DIR="${HS_BACKUP_ETC_DIR:-/etc/headscale}"
if [[ -z "${HEADSCALE_BIN:-}" ]]; then
  if [[ -x /opt/headscale/current/headscale ]]; then
    HEADSCALE_BIN="/opt/headscale/current/headscale"
  else
    HEADSCALE_BIN="/usr/bin/headscale"
  fi
fi
BIN="$HEADSCALE_BIN"
RECIPIENT="${HS_BACKUP_AGE_RECIPIENT:-}"

if [[ -z "$RECIPIENT" ]]; then
  echo '{"ok":false,"error":"HS_BACKUP_AGE_RECIPIENT not configured — refusing unencrypted production backups"}' >&2
  exit 66
fi
if ! command -v age >/dev/null 2>&1; then
  echo '{"ok":false,"error":"age binary not installed on PATH (install age package)"}' >&2
  exit 66
fi

mkdir -p "$OUT_DIR" "$EXPORT_DIR" 2>/dev/null || true
chmod 0750 "$OUT_DIR" 2>/dev/null || true

EXTRA_STATE=()
for optional in "$STATE_DIR/derp_server_private.key" "${HS_BACKUP_EXTRA_DERP_PATHS_FILE:-}"; do
  [[ -n "$optional" && -f "$optional" ]] && EXTRA_STATE+=(--state-file "$optional")
done

CREATE_OUT="$(python3 "$OPS_HOME/scripts/hs_backup.py" create \
  --db "$STATE_DIR/db.sqlite" \
  --state-file "$STATE_DIR/noise_private.key" \
  --state-file "$ETC_DIR/config.yaml" \
  --state-file "$ETC_DIR/policy.hujson" \
  "${EXTRA_STATE[@]}" \
  --out-dir "$OUT_DIR" \
  --age-recipient "$RECIPIENT")" || { echo "$CREATE_OUT" >&2; exit 1; }

ARCHIVE="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["archive"])' "$CREATE_OUT")"
MANIFEST_FILE="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["manifest_file"])' "$CREATE_OUT")"
MANIFEST_SHA="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["manifest_sha256"])' "$CREATE_OUT")"

VERIFY_RESULT='{"skipped": true, "reason": "no local decryption identity on host — verify archive off-host"}'
if [[ -n "${HS_BACKUP_VERIFY_IDENTITY_FILE:-}" ]]; then
  VERIFY_OUT="$(python3 "$OPS_HOME/scripts/hs_backup.py" verify --archive "$ARCHIVE" --identity-file "$HS_BACKUP_VERIFY_IDENTITY_FILE" --source-db-to-avoid "$STATE_DIR/db.sqlite")" || {
    echo "$VERIFY_OUT" >&2
    exit 1
  }
  VERIFY_RESULT="$VERIFY_OUT"
fi

# Off-box sync hook (operator-provided command e.g. rclone copyto "$BACKUP_ARCHIVE" remote:path/...)
OFFBOX_STATUS="not-configured"
if [[ -n "${HS_BACKUP_OFFBOX_CMD:-}" ]]; then
  if BACKUP_ARCHIVE="$ARCHIVE" BACKUP_MANIFEST="$MANIFEST_FILE" bash -c "$HS_BACKUP_OFFBOX_CMD"; then
    OFFBOX_STATUS="synced"
  else
    OFFBOX_STATUS="sync-failed"
    echo "off-box sync failed for $ARCHIVE" >&2
    exit 1
  fi
fi

# Non-secret inventory export for read-only agents.
LIVE_NODES_JSON='null'
if [[ "${HS_BACKUP_SKIP_LIVE_INVENTORY:-0}" != "1" ]]; then
  LIVE_NODES_JSON="$(HEADSCALE_BIN="$BIN" "$OPS_HOME/scripts/hs_ctl.sh" --bin "$BIN" --config "$ETC_DIR/config.yaml" nodes-summary 2>/dev/null || echo '{"error":"nodes-summary failed"}')"
fi

CREATE_OUT="$CREATE_OUT" LIVE_NODES_JSON="$LIVE_NODES_JSON" VERIFY_RESULT="$VERIFY_RESULT" \
OFFBOX_STATUS="$OFFBOX_STATUS" ETC_DIR="$ETC_DIR" EXPORT_DIR="$EXPORT_DIR" HS_OPS_HOME="$OPS_HOME" python3 - <<'PY'
import json, os, sys
sys.path.insert(0, os.path.join(os.environ.get("HS_OPS_HOME", "/opt/headscale-ops"), "scripts"))
from yaml_subset import parse_yaml
c = json.loads(os.environ["CREATE_OUT"])
nodes = json.loads(os.environ["LIVE_NODES_JSON"])
ver = json.loads(os.environ["VERIFY_RESULT"])
cfg_path = os.path.join(os.environ["ETC_DIR"], "config.yaml")
cfg_safe = {}
try:
    cfg = parse_yaml(open(cfg_path, encoding="utf-8").read())
    cfg_safe = {
        "server_url": cfg.get("server_url"),
        "listen_addr": cfg.get("listen_addr"),
        "prefixes": cfg.get("prefixes"),
        "policy_mode": (cfg.get("policy") or {}).get("mode"),
        "policy_path": (cfg.get("policy") or {}).get("path"),
        "node_expiry": (cfg.get("node") or {}).get("expiry"),
        "derp_urls_count": len((cfg.get("derp") or {}).get("urls") or []),
        "derp_embedded_enabled": bool(((cfg.get("derp") or {}).get("server") or {}).get("enabled")),
    }
except Exception as exc:
    cfg_safe = {"parse_error": str(exc)}

export = {
    "schema_version": "hs-inventory/v1",
    "exported_at": c["manifest"]["created_at"],
    "backup": {
        "label": c["manifest"]["label"],
        "created_at": c["manifest"]["created_at"],
        "archive_basename": os.path.basename(c["archive"]),
        "manifest_sha256": c["manifest_sha256"],
        "db_table_counts": c["manifest"].get("table_counts", {}),
        "db_integrity_on_snapshot": c["manifest"].get("db_integrity"),
    },
    "verify": {"ok": ver.get("ok")} if isinstance(ver, dict) and "ok" in ver else ver,
    "offbox_status": os.environ["OFFBOX_STATUS"],
    "config_summary": cfg_safe,
    "nodes_summary": nodes,
}
dest = os.path.join(os.environ["EXPORT_DIR"], "inventory.json")
tmp = dest + ".tmp." + str(os.getpid())
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(export, f, indent=2, sort_keys=True)
os.chmod(tmp, 0o644)
os.replace(tmp, dest)
print(json.dumps({"ok": True, "archive": c["archive"], "manifest_sha256": c["manifest_sha256"], "offbox_status": os.environ["OFFBOX_STATUS"], "inventory_export": dest}, indent=2))
PY
