#!/usr/bin/env bash
# Reference root wrapper for policy-only changes (install root:root 0755 at
# /usr/local/libexec/hs-ops/apply-policy.sh).
#
# - Holds exclusive deployment lock (flock) for the entire run.
# - Runs static lint + non-mutating live prechecks BEFORE consuming approval run_id.
# - Verifies human Ed25519 signature via approval_gate.py, then marks run_id consumed
#   under deployment lock right before first mutation (failed applies cannot be blindly
#   retried with the same manifest — human must inspect and re-sign).
# - Atomic policy install + reload + live-policy-check; auto-restores previous policy
#   FILE (safe — not a DB restore) if reload fails or live policy mismatches.
#
# Usage (production — run via sudo by hsops-operator only):
#   apply-policy.sh --manifest <m.json> --signature <m.sig> --staged-policy <policy.hujson>
#
# Test mode (NEVER allowed when target root is /): --test-root <dir> maps all target
# paths under <dir> and uses <dir>/bin/systemctl-fake / <dir>/bin/health-probe-fake.

set -euo pipefail

TEST_ROOT=""
MANIFEST=""
SIG=""
STAGED_POLICY=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --manifest) MANIFEST="$2"; shift 2 ;;
    --signature) SIG="$2"; shift 2 ;;
    --staged-policy) STAGED_POLICY="$2"; shift 2 ;;
    --test-root) TEST_ROOT="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done

if [[ -z "$MANIFEST" || -z "$SIG" || -z "$STAGED_POLICY" ]]; then
  echo "required: --manifest, --signature, --staged-policy" >&2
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
# In installed layout wrapper lives in /usr/local/libexec/hs-ops and HS_OPS_HOME points to /opt/headscale-ops/scripts.
DEFAULT_OPS_SCRIPTS="/opt/headscale-ops/scripts"

R="$TEST_ROOT"
if [[ -n "$TEST_ROOT" ]]; then
  if [[ -z "$R" || "$R" == "/" ]]; then echo "unsafe --test-root" >&2; exit 64; fi
  STRICT_ARGS=(--no-strict-perms)
  CONFIG_DIR="$R/etc/headscale"
  LEDGER="$R/var/lib/headscale-ops/approval-ledger.jsonl"
  LOCK_FILE="$R/run/lock/headscale-deploy.lock"
  CONF_FILE="$R/etc/headscale-ops/wrapper.conf"
  MACHINE_ID_ARG="--machine-id-file $R/etc/machine-id"
  SYSTEMCTL_CMD="$R/bin/systemctl-fake"
  RELOAD_VIA_POLICY_RELOAD=0
else
  STRICT_ARGS=()
  CONFIG_DIR="/etc/headscale"
  LEDGER="/var/lib/headscale-ops/approval-ledger.jsonl"
  LOCK_FILE="/run/lock/headscale-deploy.lock"
  CONF_FILE="/etc/headscale-ops/wrapper.conf"
  MACHINE_ID_ARG=""
  SYSTEMCTL_CMD="systemctl"
fi

# HS_OPS_HOME may come from wrapper.conf or env (tests pass HS_OPS_HOME=repo ops/headscale dir).
OPS_SCRIPTS="${HS_OPS_HOME:+$HS_OPS_HOME/scripts}"
if [[ -z "$OPS_SCRIPTS" ]]; then OPS_SCRIPTS="$DEFAULT_OPS_SCRIPTS"; fi
# When running from source checkout, wrapper scripts/ parent dir is script parent:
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

ACTIVE_CFG="$CONFIG_DIR/config.yaml"
ACTIVE_POLICY="$CONFIG_DIR/policy.hujson"

mkdir -p "$(dirname "$LOCK_FILE")" 2>/dev/null || true
exec 9>"$LOCK_FILE"
flock -n 9 || { echo "another headscale deployment is in progress" >&2; exit 75; }

for f in "$MANIFEST" "$SIG" "$STAGED_POLICY" "$PUBKEY_FILE" "$ACTIVE_POLICY"; do
  if [[ ! -f "$f" ]]; then echo "missing required file: $f" >&2; exit 66; fi
done

mkdir -p "$CONFIG_DIR" 2>/dev/null || true

emit_fail() {
  python3 -c 'import json,sys; print(json.dumps({"ok":False,"stage":sys.argv[1],"detail":sys.argv[2][-2000:]}, indent=2))' "$1" "$2"
  exit 1
}

# 1. Static lint (never allow allow-all overrides).
STATIC_OUT="$($PYTHON_BIN "$OPS_SCRIPTS/hs_policy_lint.py" "$STAGED_POLICY" --strict-warnings 2>&1)" || emit_fail "static-lint" "$STATIC_OUT"

# 2. Detect target series from active config or running server via hs_ctl.
SERIES="$("$OPS_SCRIPTS/hs_ctl.sh" --config "$ACTIVE_CFG" series 2>/dev/null || true)"
if [[ "$SERIES" != "0.29" && "$SERIES" != "0.30" ]]; then
  # In --test-root allow HS_SERVER_SERIES env to specify series for staging smoke tests.
  SERIES="${HS_SERVER_SERIES:-}"
fi
if [[ "$SERIES" != "0.29" && "$SERIES" != "0.30" ]]; then
  emit_fail "series-detect" "could not determine series 0.29/0.30 — failing closed"
fi

# 3. Non-mutating prechecks against live users/nodes BEFORE approval consumption.
if [[ -z "$R" ]]; then
  if [[ "$SERIES" == "0.29" ]]; then
    PRE="$("$OPS_SCRIPTS/hs_ctl.sh" --config "$ACTIVE_CFG" policy-check "$STAGED_POLICY" 2>&1)" || emit_fail "0.29-live-policy-check" "$PRE"
  else
    PRE1="$("$OPS_SCRIPTS/hs_ctl.sh" --config "$ACTIVE_CFG" policy-check "$STAGED_POLICY" 2>&1)" || emit_fail "0.30-offline-policy-check" "$PRE1"
    PRE2="$("$OPS_SCRIPTS/hs_ctl.sh" --config "$ACTIVE_CFG" policy-dry-run "$STAGED_POLICY" 2>&1)" || emit_fail "0.30-live-policy-dry-run" "$PRE2"
  fi
fi

# 4. Dry approval verification (does NOT consume run_id yet — all dry checks pass first).
APPROVAL_DRY="$($PYTHON_BIN "$OPS_SCRIPTS/approval_gate.py" verify \
  --manifest "$MANIFEST" --signature "$SIG" \
  --pubkey "$PUBKEY_FILE" --pubkey-sha256 "$HS_PUBKEY_SHA256" \
  --policy-file "$STAGED_POLICY" \
  --ledger "$LEDGER" "${STRICT_ARGS[@]}" \
  $MACHINE_ID_ARG 2>&1)" || emit_fail "approval-dry-verify" "$APPROVAL_DRY"

# Confirm operation == policy-sync before consuming.
OP="$($PYTHON_BIN -c 'import json,sys; print(json.load(open(sys.argv[1]))["operation"])' "$MANIFEST")"
if [[ "$OP" != "policy-sync" ]]; then
  emit_fail "operation-mismatch" "apply-policy.sh requires operation=policy-sync, got $OP"
fi

# 5. Under exclusive deployment lock: mark run_id consumed atomically immediately before mutation.
$PYTHON_BIN "$OPS_SCRIPTS/approval_gate.py" verify \
  --manifest "$MANIFEST" --signature "$SIG" \
  --pubkey "$PUBKEY_FILE" --pubkey-sha256 "$HS_PUBKEY_SHA256" \
  --policy-file "$STAGED_POLICY" \
  --ledger "$LEDGER" --mark-consumed "${STRICT_ARGS[@]}" \
  $MACHINE_ID_ARG >/dev/null

RUN_ID="$($PYTHON_BIN -c 'import json,sys; print(json.load(open(sys.argv[1]))["run_id"])' "$MANIFEST")"
PREV_BACKUP="$CONFIG_DIR/.policy.prev-$RUN_ID.hujson"
install -m 0600 "$ACTIVE_POLICY" "$PREV_BACKUP"

reload_and_verify() {
  if [[ -n "$R" ]]; then
    "$SYSTEMCTL_CMD" reload headscale >/dev/null 2>&1 || true
    if [[ -x "$R/bin/policy-smoke" ]]; then "$R/bin/policy-smoke"; return $?; fi
    return 0
  fi
  if [[ "$SERIES" == "0.30" ]]; then
    timeout 15 "${HEADSCALE_BIN:-$( [ -x /opt/headscale/current/headscale ] && echo /opt/headscale/current/headscale || echo /usr/bin/headscale )}" -c "$ACTIVE_CFG" policy reload >/dev/null 2>&1 || "$SYSTEMCTL_CMD" reload headscale
  else
    "$SYSTEMCTL_CMD" reload headscale
  fi
  "$OPS_SCRIPTS/hs_ctl.sh" --config "$ACTIVE_CFG" live-policy-check --file "$ACTIVE_POLICY" >/dev/null
}

# 6. Atomic install (write temp in same dir then mv -T).
TMP_NEW="$CONFIG_DIR/.policy.new.$$"
install -m 0644 "$STAGED_POLICY" "$TMP_NEW"
chown root:headscale "$TMP_NEW" 2>/dev/null || true
mv -Tf "$TMP_NEW" "$ACTIVE_POLICY"

if reload_and_verify; then
  python3 -c 'import json,sys; print(json.dumps({"ok":True,"applied":True,"policy_sha256":sys.argv[1],"run_id":sys.argv[2]}, indent=2))' \
    "$($PYTHON_BIN -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$ACTIVE_POLICY")" "$RUN_ID"
  exit 0
fi

# Rollback policy FILE (safe: previous known policy, not a DB snapshot) and reload.
cp "$PREV_BACKUP" "$TMP_NEW"
mv -Tf "$TMP_NEW" "$ACTIVE_POLICY"
ROLLBACK_OK=false
if reload_and_verify; then ROLLBACK_OK=true; fi
python3 -c 'import json,sys; print(json.dumps({"ok":False,"applied":False,"rolled_back_policy_file":sys.argv[1]=="true","run_id":sys.argv[2],"note":"policy file restored from previous version; verifier must confirm live policy"}, indent=2))' "$ROLLBACK_OK" "$RUN_ID"
exit 1
