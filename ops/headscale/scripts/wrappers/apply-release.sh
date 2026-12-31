#!/usr/bin/env bash
# Reference root wrapper for binary release upgrades/rollbacks (install root:root 0755 at
# /usr/local/libexec/hs-ops/apply-release.sh).
#
# Safety model:
#   - Exclusive flock deployment lock across entire run.
#   - Verifies staged binary SHA-256 + reports version == manifest.target_version.
#   - Verifies pre-change backup manifest SHA-256 and checks backup freshness (<1h for upgrades).
#   - Runs offline config preflight on staged config BEFORE stopping service:
#       0.30 -> `headscale check all <cfg>` (offline, no DB writes);
#       0.29 -> isolated temp-dir configtest via hs_config_lint binary preflight.
#   - Dry approval verify first (does not burn run_id on bad hashes); then marks run_id
#     consumed under deployment lock immediately before service stop/mutation.
#   - Atomic symlink flip of /opt/headscale/current + config/policy atomic install.
#   - Auto rollback of symlink/config ONLY when same-series patch/rollback with no DB schema
#     migration expected. On minor upgrades (0.29 <-> 0.30) NEVER auto-restores DB or boots
#     old binary against migrated DB: stops unit, preserves forensic state, returns
#     manual_rollback_required=true for human-gated rollback with fresh signature.

set -euo pipefail

TEST_ROOT=""
MANIFEST=""
SIG=""
STAGED_BINARY=""
BACKUP_MANIFEST=""
CONFIG_FILE=""
POLICY_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --manifest) MANIFEST="$2"; shift 2 ;;
    --signature) SIG="$2"; shift 2 ;;
    --staged-binary) STAGED_BINARY="$2"; shift 2 ;;
    --backup-manifest) BACKUP_MANIFEST="$2"; shift 2 ;;
    --config-file) CONFIG_FILE="$2"; shift 2 ;;
    --policy-file) POLICY_FILE="$2"; shift 2 ;;
    --test-root) TEST_ROOT="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done

if [[ -z "$MANIFEST" || -z "$SIG" || -z "$STAGED_BINARY" || -z "$BACKUP_MANIFEST" ]]; then
  echo "required: --manifest, --signature, --staged-binary, --backup-manifest" >&2
  exit 64
fi


# Two-way privilege invariant (prevents sudo abuse via --test-root stubs as root, and prevents
# unprivileged runs from ever touching real /etc/headscale):
if [[ -n "$TEST_ROOT" ]]; then
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    echo "refusing --test-root when running as root (test mode is strictly unprivileged)" >&2
    exit 64
  fi
  TEST_UID="$(stat -c '%u' "$TEST_ROOT" 2>/dev/null || echo -1)"
  if [[ "$TEST_UID" != "$(id -u)" ]]; then
    echo "--test-root directory must be owned by the invoking test user" >&2
    exit 64
  fi
else
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "production wrapper must run as root (via approved sudo rule); non-root runs require --test-root" >&2
    exit 64
  fi
fi

PYTHON_BIN="${PYTHON_BIN:-python3}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_OPS_SCRIPTS="/opt/headscale-ops/scripts"

R="$TEST_ROOT"
if [[ -n "$R" ]]; then
  if [[ -z "$R" || "$R" == "/" ]]; then echo "unsafe --test-root" >&2; exit 64; fi
  STRICT_ARGS=(--no-strict-perms)
  CONFIG_DIR="$R/etc/headscale"
  OPT_DIR="$R/opt/headscale"
  LEDGER="$R/var/lib/headscale-ops/approval-ledger.jsonl"
  LOCK_FILE="$R/run/lock/headscale-deploy.lock"
  CONF_FILE="$R/etc/headscale-ops/wrapper.conf"
  MACHINE_ID_ARG="--machine-id-file $R/etc/machine-id"
  SYSTEMCTL_CMD="$R/bin/systemctl-fake"
else
  STRICT_ARGS=()
  CONFIG_DIR="/etc/headscale"
  OPT_DIR="/opt/headscale"
  LEDGER="/var/lib/headscale-ops/approval-ledger.jsonl"
  LOCK_FILE="/run/lock/headscale-deploy.lock"
  CONF_FILE="/etc/headscale-ops/wrapper.conf"
  MACHINE_ID_ARG=""
  SYSTEMCTL_CMD="systemctl"
fi

OPS_SCRIPTS="${HS_OPS_HOME:+$HS_OPS_HOME/scripts}"
if [[ -z "$OPS_SCRIPTS" ]]; then OPS_SCRIPTS="$DEFAULT_OPS_SCRIPTS"; fi
if [[ ! -f "$OPS_SCRIPTS/approval_gate.py" && -f "$SCRIPT_DIR/../approval_gate.py" ]]; then
  OPS_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
fi

if [[ ! -f "$CONF_FILE" ]]; then
  echo "missing root wrapper config: $CONF_FILE" >&2
  exit 66
fi
# shellcheck disable=SC1090
source "$CONF_FILE"
: "${HS_PUBKEY_SHA256:?HS_PUBKEY_SHA256 missing in wrapper.conf}"
PUBKEY_FILE="${HS_PUBKEY_PATH:-/etc/headscale-ops/human.pub}"
if [[ -n "$R" && "$PUBKEY_FILE" == /* && ! -f "$PUBKEY_FILE" && -f "$R$PUBKEY_FILE" ]]; then
  PUBKEY_FILE="$R$PUBKEY_FILE"
fi

mkdir -p "$(dirname "$LOCK_FILE")" 2>/dev/null || true
exec 9>"$LOCK_FILE"
flock -n 9 || { echo "another headscale deployment is in progress" >&2; exit 75; }

for f in "$MANIFEST" "$SIG" "$STAGED_BINARY" "$BACKUP_MANIFEST" "$PUBKEY_FILE"; do
  if [[ ! -f "$f" ]]; then echo "missing required file: $f" >&2; exit 66; fi
done

emit_fail() {
  $PYTHON_BIN -c 'import json,sys; print(json.dumps({"ok":False,"stage":sys.argv[1],"detail":sys.argv[2][-2500:]}, indent=2))' "$1" "$2"
  exit 1
}

# Verify operation is upgrade or rollback and extract metadata.
read -r OP TARGET_VER POL_SHA CFG_SHA < <($PYTHON_BIN - "$MANIFEST" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print(m.get("operation"), m.get("target_version"), m.get("policy_sha256") or "-", m.get("config_sha256") or "-")
PY
)
if [[ "$OP" != "upgrade" && "$OP" != "rollback" ]]; then
  emit_fail "operation-mismatch" "apply-release.sh handles upgrade/rollback only, got $OP"
fi

# Confirm staged binary's own version matches manifest.target_version exactly (e.g. v0.29.10 vs v0.30.0).
STAGED_VER_JSON="$(timeout 15 "$STAGED_BINARY" version -o json 2>&1)" || emit_fail "staged-binary-version" "$STAGED_VER_JSON"
MATCH_TV="$($PYTHON_BIN -c '
import json, sys
s = sys.argv[1]
i, j = s.find("{"), s.rfind("}")
d = json.loads(s[i:j+1])
v = str(d.get("version") or d.get("Version") or "")
print("yes" if v == sys.argv[2] else "no:" + v)
' "$STAGED_VER_JSON" "$TARGET_VER")"
if [[ "$MATCH_TV" != "yes" ]]; then
  emit_fail "staged-version-mismatch" "staged binary reports different version than manifest target_version ($MATCH_TV vs $TARGET_VER)"
fi

# Target series derived from target version (e.g. v0.29.10 -> 0.29, v0.30.0 -> 0.30); fail closed on unknown series.
TARGET_SERIES="$($PYTHON_BIN -c 'import re,sys; m=re.match(r"^v?(\d+\.\d+)\.", sys.argv[1]); print(m.group(1) if m else "unknown")' "$TARGET_VER")"
if [[ "$TARGET_SERIES" != "0.29" && "$TARGET_SERIES" != "0.30" ]]; then
  emit_fail "unsupported-target-series" "target_version $TARGET_VER is not a verified 0.29/0.30 series — rehearse and update hs_ctl.sh first"
fi

# Backup freshness check for upgrades (< 1 hour) using manifest.created_at.
$PYTHON_BIN - "$BACKUP_MANIFEST" <<'PY' || emit_fail "backup-stale-or-invalid" "backup manifest failed freshness (<3600s) or schema check"
import json, sys
from datetime import datetime, timezone
m = json.load(open(sys.argv[1]))
if m.get("schema_version") != "hs-backup/v1":
    raise SystemExit(1)
created = datetime.fromisoformat(m["created_at"].replace("Z", "+00:00"))
age = (datetime.now(timezone.utc) - created).total_seconds()
if age < 0 or age > 3600:
    raise SystemExit(1)
PY

# Optional policy/config hash bindings + preflight before consuming approval.
if [[ -n "$POLICY_FILE" && "$POL_SHA" != "-" ]]; then
  PRE_PL="$($PYTHON_BIN "$OPS_SCRIPTS/hs_policy_lint.py" "$POLICY_FILE" --strict-warnings 2>&1)" || emit_fail "policy-lint" "$PRE_PL"
fi
if [[ -n "$CONFIG_FILE" ]]; then
  if [[ -z "$CFG_SHA" || "$CFG_SHA" == "-" ]]; then
    emit_fail "config-sha-missing" "pass config_sha256 in manifest when applying --config-file"
  fi
  ACTUAL_CFG_SHA="$(sha256sum "$CONFIG_FILE" | cut -d' ' -f1)"
  if [[ "$ACTUAL_CFG_SHA" != "$CFG_SHA" ]]; then
    emit_fail "config-sha256-mismatch" "config file sha256 does not match signed manifest config_sha256"
  fi
  # Static config lint (allow HTTP in test-root mode only).
  LINT_EXTRA=()
  [[ -n "$R" ]] && LINT_EXTRA+=(--allow-http)
  PRE_CFG="$($PYTHON_BIN "$OPS_SCRIPTS/hs_config_lint.py" "$CONFIG_FILE" --target "$TARGET_SERIES" --binary "$STAGED_BINARY" "${LINT_EXTRA[@]}" 2>&1)" || emit_fail "config-lint-and-preflight" "$PRE_CFG"
fi

# Build optional verify args array cleanly.
EXTRA_VERIFY=()
if [[ -n "$POLICY_FILE" && "$POL_SHA" != "-" ]]; then EXTRA_VERIFY+=(--policy-file "$POLICY_FILE"); fi

DRY="$($PYTHON_BIN "$OPS_SCRIPTS/approval_gate.py" verify \
  --manifest "$MANIFEST" --signature "$SIG" \
  --pubkey "$PUBKEY_FILE" --pubkey-sha256 "$HS_PUBKEY_SHA256" \
  --binary-file "$STAGED_BINARY" \
  --backup-manifest-file "$BACKUP_MANIFEST" \
  "${EXTRA_VERIFY[@]}" \
  --ledger "$LEDGER" "${STRICT_ARGS[@]}" \
  $MACHINE_ID_ARG 2>&1)" || emit_fail "approval-dry-verify" "$DRY"

# Save local previous config/policy copies for same-series safe rollback.
mkdir -p "$CONFIG_DIR"
RUN_ID="$($PYTHON_BIN -c 'import json,sys; print(json.load(open(sys.argv[1]))["run_id"])' "$MANIFEST")"
PREV_CFG_BAK="$CONFIG_DIR/.config.prev-$RUN_ID.yaml"
PREV_POL_BAK="$CONFIG_DIR/.policy.prev-$RUN_ID.hujson"
[[ -f "$CONFIG_DIR/config.yaml" ]] && cp -p "$CONFIG_DIR/config.yaml" "$PREV_CFG_BAK"
[[ -f "$CONFIG_DIR/policy.hujson" ]] && cp -p "$CONFIG_DIR/policy.hujson" "$PREV_POL_BAK"

# Determine current series before stopping (for minor-upgrade irreversibility guard).
OLD_CFG_LINK="$OPT_DIR/current"
OLD_TARGET="$(readlink -f "$OLD_CFG_LINK" 2>/dev/null || true)"
CUR_SERIES="unknown"
if [[ -n "$OLD_TARGET" && -x "$OLD_TARGET/headscale" ]]; then
  OV="$(timeout 10 "$OLD_TARGET/headscale" version -o json 2>/dev/null || true)"
  CUR_SERIES="$($PYTHON_BIN -c 'import json,re,sys; s=sys.argv[1]; i=s.find("{"); j=s.rfind("}"); v="" ;
try:
  d=json.loads(s[i:j+1]) if i>=0 else {}; v=str(d.get("version") or d.get("Version") or "")
except Exception: pass
m=re.search(r"v?(\d+\.\d+)\.", v); print(m.group(1) if m else "unknown")' "$OV")"
fi
if [[ -n "$R" && -f "$R/etc/headscale/current-series" ]]; then
  CUR_SERIES="$(cat "$R/etc/headscale/current-series")"
fi
MINOR_JUMP=false
if [[ "$CUR_SERIES" != "unknown" && "$CUR_SERIES" != "$TARGET_SERIES" ]]; then MINOR_JUMP=true; fi


if [[ "$OP" == "rollback" && "$MINOR_JUMP" == "true" ]]; then
  emit_fail "cross-series-rollback-refused" "cross-series rollback cannot be done by binary flip on a migrated DB: restore pre-migration DB snapshot first per runbooks/upgrade.md (never run old binary on newer schema)"
fi
if [[ "$MINOR_JUMP" == "true" && -z "$CONFIG_FILE" ]]; then
  emit_fail "config-required-for-minor-upgrade" "minor series change ($CUR_SERIES -> $TARGET_SERIES) requires explicit migrated --config-file validated by preflight"
fi

# Consume run_id now (all dry prechecks passed).

# CONSUME run_id under exclusive deployment lock right before service mutation.
$PYTHON_BIN "$OPS_SCRIPTS/approval_gate.py" verify \
  --manifest "$MANIFEST" --signature "$SIG" \
  --pubkey "$PUBKEY_FILE" --pubkey-sha256 "$HS_PUBKEY_SHA256" \
  --binary-file "$STAGED_BINARY" \
  --backup-manifest-file "$BACKUP_MANIFEST" \
  "${EXTRA_VERIFY[@]}" \
  --ledger "$LEDGER" --mark-consumed "${STRICT_ARGS[@]}" \
  $MACHINE_ID_ARG >/dev/null

DEST_BIN="$OPT_DIR/releases/$TARGET_VER/headscale"
mkdir -p "$(dirname "$DEST_BIN")"
if [[ "$(readlink -f "$STAGED_BINARY")" != "$(readlink -f "$DEST_BIN")" ]]; then
  install -m 0755 "$STAGED_BINARY" "$DEST_BIN.tmp.$$"
  mv -Tf "$DEST_BIN.tmp.$$" "$DEST_BIN"
fi
chmod 0755 "$DEST_BIN"
chown -R root:root "$OPT_DIR/releases/$TARGET_VER" 2>/dev/null || true

$SYSTEMCTL_CMD stop headscale >/dev/null 2>&1 || true

# Atomic symlink flip
TMP_LINK="$OPT_DIR/.current.new.$$"
ln -s "$OPT_DIR/releases/$TARGET_VER" "$TMP_LINK"
mv -Tf "$TMP_LINK" "$OPT_DIR/current"

if [[ -n "$CONFIG_FILE" ]]; then
  TMP_C="$CONFIG_DIR/.config.new.$$"
  install -m 0644 "$CONFIG_FILE" "$TMP_C"
  mv -Tf "$TMP_C" "$CONFIG_DIR/config.yaml"
fi
if [[ -n "$POLICY_FILE" && "$POL_SHA" != "-" ]]; then
  TMP_P="$CONFIG_DIR/.policy.new.$$"
  install -m 0644 "$POLICY_FILE" "$TMP_P"
  mv -Tf "$TMP_P" "$CONFIG_DIR/policy.hujson"
fi

$SYSTEMCTL_CMD start headscale >/dev/null 2>&1 || true

smoke() {
  if [[ -n "$R" ]]; then
    if [[ -x "$R/bin/smoke-test" ]]; then "$R/bin/smoke-test"; return $?; fi
    return 0
  fi
  "$OPS_SCRIPTS/hs_ctl.sh" --config "$CONFIG_DIR/config.yaml" health >/dev/null || return 1
  "$OPS_SCRIPTS/hs_ctl.sh" --config "$CONFIG_DIR/config.yaml" live-policy-check --file "$CONFIG_DIR/policy.hujson" >/dev/null || return 1
  return 0
}

if smoke; then
  $PYTHON_BIN -c 'import json,sys; print(json.dumps({"ok":True,"applied":True,"target_version":sys.argv[1],"minor_jump":sys.argv[2]=="true","run_id":sys.argv[3]}, indent=2))' "$TARGET_VER" "$MINOR_JUMP" "$RUN_ID"
  exit 0
fi

# Smoke failed: never auto-restore DB, never auto-boot old binary onto potentially migrated DB after minor jump.
if [[ "$MINOR_JUMP" == "true" ]]; then
  $SYSTEMCTL_CMD stop headscale >/dev/null 2>&1 || true
  $PYTHON_BIN -c 'import json,sys; print(json.dumps({"ok":False,"applied":True,"smoke_ok":False,"manual_rollback_required":True,"minor_jump":True,"run_id":sys.argv[1],"reason":"minor upgrade smoke failed — service left STOPPED. Do NOT flip old binary onto migrated DB. Restore pre-migration DB snapshot + old binary only with a NEW human-signed rollback manifest after human accepts RPO loss.","backup_manifest":sys.argv[2]}, indent=2))' "$RUN_ID" "$BACKUP_MANIFEST"
  exit 1
fi

# Same-series failure (no minor schema jump): restore previous binary symlink + previous config/policy files, restart.
TMP_LINK="$OPT_DIR/.current.rollback.$$"
if [[ -n "$OLD_TARGET" ]]; then
  ln -s "$OLD_TARGET" "$TMP_LINK"
  mv -Tf "$TMP_LINK" "$OPT_DIR/current"
fi
[[ -f "$PREV_CFG_BAK" ]] && cp -p "$PREV_CFG_BAK" "$CONFIG_DIR/config.yaml"
[[ -f "$PREV_POL_BAK" ]] && cp -p "$PREV_POL_BAK" "$CONFIG_DIR/policy.hujson"
$SYSTEMCTL_CMD start headscale >/dev/null 2>&1 || true
RB_OK=false
if smoke; then RB_OK=true; fi
$PYTHON_BIN -c 'import json,sys; print(json.dumps({"ok":False,"applied":False,"smoke_ok":False,"same_series_rollback_ok":sys.argv[1]=="true","run_id":sys.argv[2]}, indent=2))' "$RB_OK" "$RUN_ID"
exit 1
