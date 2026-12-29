#!/usr/bin/env bash
# run-hardened-demo.sh — one-shot root script for the hardened path.
#
# All paths are resolved to absolute paths from this script's own location, so
# the script works from any current directory and never relies on relative
# paths (a relative FLAKE_REF or DEMO_OUT would otherwise resolve against the
# caller's cwd, which differs under sudo).
#
# Runs, in order:
#   1. provisioning (account + staging tree + ACLs + runtime perms)
#   2. the Nix flake toolchain build  -> /var/lib/agentctl-service/current
#   3. service-account preflight check
#   4. a session as the dedicated account (create -> start -> status -> demo -> stop)
#   5. verification of the result
#
# Run as root (from anywhere):
#   sudo /home/kirakira/Documents/deepseek-harness/default-workspace/agent-native-os/scripts/run-hardened-demo.sh
#
# Options (environment):
#   AGENT_SERVICE_ACCOUNT  service account name          (default: agentctl)
#   AGENT_CONTROLLER_USER  human/controller user         (default: $SUDO_USER or kirakira)
#   AGENT_DISPLAY          display number                (default: 98)
#   AGENT_CDP_PORT         CDP port                      (default: 9225)
#   AGENT_HTTP_PORT        http port                     (default: 18765)
#   AGENT_FLAKE            flake ref (default: <repo>/flake.nix; "none" skips)
#   CUA_DRIVER_INPUT       dir with cua-driver + flake.nix for --override-input
#   AGENT_DEMO_OUT         evidence output dir           (default: <repo>/evidence/demo-service-account)
#   AGENT_KEEP_RUNNING=1   do not stop the session at the end
#   AGENT_HOST             run the session inside a named nested host
#
# Exit codes: 0 success, 1 failure, 3 NEEDS_ROOT (not root).
set -euo pipefail

# Absolute repo root, independent of the caller's cwd and of sudo's cwd.
SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
SCRIPT_DIR=$(dirname -- "$SCRIPT_PATH")
REPO_ROOT=$(readlink -f -- "$SCRIPT_DIR/..")
AGENTCTL="$REPO_ROOT/bin/agentctl"
PROVISION="$REPO_ROOT/scripts/provision-service-account.sh"
STAGE_DIR=/var/lib/agentctl-service

# sudo resets PATH, so make sure nix is reachable for the toolchain build.
# The scripts also look up absolute paths themselves; this keeps any
# subprocess that inherits PATH working too.
NIX_PROFILE_BIN=/nix/var/nix/profiles/default/bin
if [ -d "$NIX_PROFILE_BIN" ]; then
  case ":$PATH:" in
    *":$NIX_PROFILE_BIN:"*) ;;
    *) PATH="$NIX_PROFILE_BIN:$PATH" ;;
  esac
  export PATH
fi

SERVICE_USER=${AGENT_SERVICE_ACCOUNT:-agentctl}
CONTROLLER_USER=${AGENT_CONTROLLER_USER:-${SUDO_USER:-kirakira}}
DISPLAY_NUM=${AGENT_DISPLAY:-98}
CDP_PORT=${AGENT_CDP_PORT:-9225}
HTTP_PORT=${AGENT_HTTP_PORT:-18765}

# If the requested display/ports are already taken (e.g. a leftover session),
# pick the next free ones instead of aborting.  Explicit AGENT_DISPLAY etc.
# still win when they are free; the chosen values are printed.
port_in_use() { (exec 3<>/dev/tcp/127.0.0.1/"$1") 2>/dev/null && return 0 || return 1; }

pick_display() {
  local d=$1
  while [ -e "/tmp/.X11-unix/X$d" ]; do d=$((d + 1)); done
  echo "$d"
}
pick_port() {
  local p=$1
  while port_in_use "$p"; do p=$((p + 1)); done
  echo "$p"
}

if [ -z "${AGENT_DISPLAY:-}" ] && [ -e "/tmp/.X11-unix/X$DISPLAY_NUM" ]; then
  DISPLAY_NUM=$(pick_display $((DISPLAY_NUM + 1)))
  echo "note: display :$((DISPLAY_NUM - 1)) in use, using :$DISPLAY_NUM"
fi
if [ -z "${AGENT_CDP_PORT:-}" ] && port_in_use "$CDP_PORT"; then
  CDP_PORT=$(pick_port $((CDP_PORT + 1)))
  echo "note: cdp port $((CDP_PORT - 1)) in use, using $CDP_PORT"
fi
if [ -z "${AGENT_HTTP_PORT:-}" ] && port_in_use "$HTTP_PORT"; then
  HTTP_PORT=$(pick_port $((HTTP_PORT + 1)))
  echo "note: http port $((HTTP_PORT - 1)) in use, using $HTTP_PORT"
fi

# Resolve an optional path argument to an absolute path.  Empty or "none"
# stay empty.  A relative value is resolved against the caller's cwd if that
# target (or its parent) exists there; otherwise against the repo root.  So
# `AGENT_FLAKE=./flake.nix` works from anywhere, and `AGENT_DEMO_OUT=./out`
# still means ./out relative to where the user ran the command.
abs_path() {
  local v=$1
  [ -n "$v" ] || { echo ""; return 0; }
  if [ "$v" = "none" ]; then echo "none"; return 0; fi
  case "$v" in
    /*) readlink -m -- "$v" ;;
    *)  if [ -e "$PWD/$v" ]; then
          readlink -m -- "$PWD/$v"
        elif [ -e "$REPO_ROOT/$v" ]; then
          readlink -m -- "$REPO_ROOT/$v"
        else
          readlink -m -- "$PWD/$v"
        fi ;;
  esac
}

FLAKE_REF=$(abs_path "${AGENT_FLAKE:-$REPO_ROOT/flake.nix}")
DEMO_OUT=$(abs_path "${AGENT_DEMO_OUT:-$REPO_ROOT/evidence/demo-service-account}")
HOST=${AGENT_HOST:-}

say()  { printf '\n=== %s ===\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

if [ "$(id -u)" -ne 0 ]; then
  echo "NEEDS_ROOT: run this script with root privileges:" >&2
  echo "  sudo $SCRIPT_PATH" >&2
  exit 3
fi

# Always leave a controller-readable copy of the run output.  The demo is
# normally launched through sudo from a terminal; relying on the caller's
# shell redirection made failed runs invisible when the output stayed on the
# terminal.
LOG_FILE=${AGENT_DEMO_LOG:-/tmp/hardened-demo.log}
if [ -d /tmp ] && [ -w /tmp ]; then
  rm -f -- "$LOG_FILE"
  : > "$LOG_FILE"
  chmod 0644 "$LOG_FILE" 2>/dev/null || true
  exec > >(tee "$LOG_FILE") 2>&1
  printf 'log: %s\n' "$LOG_FILE"
fi
printf 'repo: %s\n' "$REPO_ROOT"
printf 'commit: %s\n' "$(git -C "$REPO_ROOT" -c safe.directory="$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"

GLOBAL=()
[ -n "$HOST" ] && GLOBAL=(--host "$HOST")

# A failure anywhere after `start` must still stop the session.  Without this
# trap an early exit left the private dbus/Xvfb/Chrome children behind.
cleanup_session() {
  local rc=$?
  if [ "${AGENT_KEEP_RUNNING:-0}" != "1" ]; then
    "$AGENTCTL" "${GLOBAL[@]}" stop --session "session-$DISPLAY_NUM" >/dev/null 2>&1 || true
  fi
  return "$rc"
}
trap cleanup_session EXIT

# ---------------------------------------------------------------------------
say "1/5 provisioning ($SERVICE_USER, controller $CONTROLLER_USER)"
# ---------------------------------------------------------------------------
PROV_ARGS=(--apply --user "$SERVICE_USER" --controller-user "$CONTROLLER_USER")
if [ "$FLAKE_REF" != "none" ] && [ -n "$FLAKE_REF" ]; then
  PROV_ARGS+=(--flake "$FLAKE_REF")
fi
"$PROVISION" "${PROV_ARGS[@]}"

# ---------------------------------------------------------------------------
say "2/5 toolchain"
# ---------------------------------------------------------------------------
if [ "$FLAKE_REF" != "none" ] && [ -n "$FLAKE_REF" ]; then
  "$AGENTCTL" "${GLOBAL[@]}" toolchain show
else
  echo "skipped (AGENT_FLAKE=none)"
fi

# ---------------------------------------------------------------------------
say "3/5 service-account preflight"
# ---------------------------------------------------------------------------
"$AGENTCTL" "${GLOBAL[@]}" service-account-check --account "$SERVICE_USER"

# ---------------------------------------------------------------------------
say "4/5 hardened session (create -> start -> status -> demo)"
# ---------------------------------------------------------------------------
"$AGENTCTL" "${GLOBAL[@]}" create \
  --service-account "$SERVICE_USER" \
  --display "$DISPLAY_NUM" --cdp-port "$CDP_PORT" --http-port "$HTTP_PORT" --force
"$AGENTCTL" "${GLOBAL[@]}" start
"$AGENTCTL" "${GLOBAL[@]}" status
mkdir -p "$DEMO_OUT"
# The screenshot/recording writers run as the service account, so the evidence
# dir must be writable by it (the controller runs as root and creates it 0755).
chown "$SERVICE_USER" "$DEMO_OUT" 2>/dev/null || true
chmod 0755 "$DEMO_OUT" 2>/dev/null || true
"$AGENTCTL" "${GLOBAL[@]}" demo --out "$DEMO_OUT"

# Capture the running status BEFORE stopping: the verify step checks that every
# live child pid ran as the service account, and after `stop` nothing is alive.
STATUS_JSON=$("$AGENTCTL" "${GLOBAL[@]}" status --session "session-$DISPLAY_NUM" 2>/dev/null || true)

if [ "${AGENT_KEEP_RUNNING:-0}" != "1" ]; then
  "$AGENTCTL" "${GLOBAL[@]}" stop
fi

# ---------------------------------------------------------------------------
say "5/5 verify"
# ---------------------------------------------------------------------------
REPORT="$DEMO_OUT/report.json"
[ -f "$REPORT" ] || fail "no report.json at $REPORT"
if command -v python3 >/dev/null 2>&1; then
  python3 - "$REPORT" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
ok = bool(r.get("ok"))
print("report ok:", ok)
sys.exit(0 if ok else 1)
PY
else
  grep -q '"ok": true' "$REPORT" || fail "report.json does not say ok: true"
fi

# Every live pid must run as the service account, not the human.  The status
# JSON is passed as an argument: a heredoc occupies stdin, so reading sys.stdin
# inside the python block would read the script text instead.
if command -v python3 >/dev/null 2>&1 && [ -n "$STATUS_JSON" ]; then
  python3 - "$SERVICE_USER" "$STATUS_JSON" <<'PY'
import json, sys
want = sys.argv[1]
s = json.loads(sys.argv[2])
sa = s.get("service_account")
print("service_account:", sa)
print("child_uids_ok:", s.get("checks", {}).get("child_uids_ok"))
if sa != want:
    sys.exit("session is not running as %s" % want)
if s.get("checks", {}).get("child_uids_ok") is False:
    sys.exit("some child pids are not running as %s" % want)
PY
fi

echo
echo "DONE: hardened demo ok."
echo "  repo:      $REPO_ROOT"
echo "  evidence:  $DEMO_OUT"
echo "  stage dir: $STAGE_DIR"
