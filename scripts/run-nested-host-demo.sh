#!/usr/bin/env bash
# run-nested-host-demo.sh — one-shot root script for a UID-isolated nested host.
#
# Creates (or reuses) a nested agentctl host that owns a dedicated service
# account, runs a session inside it as that account, exercises the demo, and
# verifies the result.  All paths are absolute, derived from this script's
# location, so it works from any cwd.
#
# Run as root:
#   sudo ./scripts/run-nested-host-demo.sh
#
# Options (environment):
#   AGENT_HOST             host id                       (default: nh1)
#   AGENT_SERVICE_ACCOUNT  service account name         (default: agentctl)
#   AGENT_DISPLAY          display number               (default: host display_base)
#   AGENT_CDP_PORT         CDP port                     (default: host port_base)
#   AGENT_HTTP_PORT        http port                    (default: host port_base + 1)
#   AGENT_DEMO_OUT         evidence dir                 (default: <repo>/evidence/demo-<host>)
#   AGENT_KEEP_RUNNING=1   leave the session running
#   AGENT_FLAKE            flake ref; builds the toolchain first (default: none)
#
# Exit codes: 0 success, 1 failure, 3 NEEDS_ROOT (not root).
set -euo pipefail

SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
SCRIPT_DIR=$(dirname -- "$SCRIPT_PATH")
REPO_ROOT=$(readlink -f -- "$SCRIPT_DIR/..")
AGENTCTL="$REPO_ROOT/bin/agentctl"

NIX_PROFILE_BIN=/nix/var/nix/profiles/default/bin
if [ -d "$NIX_PROFILE_BIN" ]; then
  case ":$PATH:" in
    *":$NIX_PROFILE_BIN:"*) ;;
    *) PATH="$NIX_PROFILE_BIN:$PATH" ;;
  esac
  export PATH
fi

HOST_ID=${AGENT_HOST:-nh1}
SERVICE_USER=${AGENT_SERVICE_ACCOUNT:-agentctl}
DEMO_OUT=${AGENT_DEMO_OUT:-$REPO_ROOT/evidence/demo-$HOST_ID}
FLAKE_REF=${AGENT_FLAKE:-}

say()  { printf '\n=== %s ===\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

if [ "$(id -u)" -ne 0 ]; then
  echo "NEEDS_ROOT: run this script with root privileges:" >&2
  echo "  sudo $SCRIPT_PATH" >&2
  exit 3
fi

# Optional: build the flake toolchain into $STAGE_DIR/current first.
if [ -n "$FLAKE_REF" ]; then
  say "toolchain build ($FLAKE_REF)"
  "$REPO_ROOT/scripts/provision-service-account.sh" --apply \
    --user "$SERVICE_USER" --flake "$FLAKE_REF"
fi

# 1. The host: a state root owned by the service account, so the parent agent
#    cannot read or write it (mode 750, group = account).
say "1/4 nested host ($HOST_ID, account $SERVICE_USER)"
if "$AGENTCTL" host show --id "$HOST_ID" >/dev/null 2>&1; then
  echo "host $HOST_ID already exists; reusing (service account is fixed at create time)"
else
  "$AGENTCTL" host create --id "$HOST_ID" --service-account "$SERVICE_USER" \
    --display-base "${AGENT_DISPLAY:-220}" --port-base "${AGENT_CDP_PORT:-22000}"
fi
"$AGENTCTL" host show --id "$HOST_ID"

# 2. Resolve the host's display/port base from its state.
STATE="$REPO_ROOT/hosts/$HOST_ID/state.json"
[ -f "$STATE" ] || fail "host state not found: $STATE"
read -r DISPLAY_NUM CDP_PORT HTTP_PORT < <(python3 - "$STATE" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
d = s.get("display_base", 220)
p = s.get("port_base", 22000)
print(d, p, p + 1)
PY
)
DISPLAY_NUM=${AGENT_DISPLAY:-$DISPLAY_NUM}
CDP_PORT=${AGENT_CDP_PORT:-$CDP_PORT}
HTTP_PORT=${AGENT_HTTP_PORT:-$HTTP_PORT}
echo "using display :$DISPLAY_NUM cdp $CDP_PORT http $HTTP_PORT"

# 3. Session as the dedicated account, inside the host.
say "2/4 create + start (session as $SERVICE_USER)"
"$AGENTCTL" --host "$HOST_ID" create \
  --service-account "$SERVICE_USER" \
  --display "$DISPLAY_NUM" --cdp-port "$CDP_PORT" --http-port "$HTTP_PORT" --force
"$AGENTCTL" --host "$HOST_ID" start
"$AGENTCTL" --host "$HOST_ID" status

# 4. Demo + verification.
say "3/4 demo"
mkdir -p "$DEMO_OUT"
chown "$SERVICE_USER" "$DEMO_OUT" 2>/dev/null || true
chmod 0755 "$DEMO_OUT" 2>/dev/null || true
"$AGENTCTL" --host "$HOST_ID" demo --out "$DEMO_OUT"

STATUS_JSON=$("$AGENTCTL" --host "$HOST_ID" status --session "session-$DISPLAY_NUM" 2>/dev/null || true)

if [ "${AGENT_KEEP_RUNNING:-0}" != "1" ]; then
  "$AGENTCTL" --host "$HOST_ID" stop
fi

say "4/4 verify"
REPORT="$DEMO_OUT/report.json"
[ -f "$REPORT" ] || fail "no report.json at $REPORT"
python3 - "$REPORT" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
print("report ok:", r.get("ok"))
print("missing_evidence:", r.get("missing_evidence"))
sys.exit(0 if r.get("ok") else 1)
PY

if [ -n "$STATUS_JSON" ]; then
  python3 - "$SERVICE_USER" "$STATUS_JSON" <<'PY'
import json, sys
want = sys.argv[1]
s = json.loads(sys.argv[2])
sa = s.get("service_account")
print("service_account:", sa)
print("child_uids_ok:", s.get("checks", {}).get("child_uids_ok"))
print("toolchain:", (s.get("toolchain") or {}).get("store_path"))
if sa != want:
    sys.exit("session is not running as %s" % want)
if s.get("checks", {}).get("child_uids_ok") is False:
    sys.exit("some child pids are not running as %s" % want)
PY
fi

echo
echo "DONE: nested host $HOST_ID ran with UID isolation."
echo "  host root: $REPO_ROOT/hosts/$HOST_ID"
echo "  evidence:  $DEMO_OUT"
