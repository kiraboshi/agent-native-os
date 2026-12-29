#!/bin/sh
# Standalone vertical-slice demo: create -> start -> status -> demo -> report.
# Uses its own display/ports by default so it never touches a manual :97 test.
#
# Optional environment:
#   AGENT_DISPLAY, AGENT_CDP_PORT, AGENT_HTTP_PORT   isolated resources
#   AGENT_SERVICE_ACCOUNT   run session children as this system account (root)
#   AGENT_HOST              nested host id (see `agentctl host create`)
#   AGENT_ROOT              state root (default: this checkout)
#   AGENT_FLAKE             flake ref for the toolchain; built as root when set
#   AGENT_ENV               space-separated KEY=VALUE pairs for session children
#
# Examples:
#   scripts/run-demo.sh
#   AGENT_HOST=h2 AGENT_DISPLAY=200 scripts/run-demo.sh
#   AGENT_FLAKE=./flake.nix sudo -E scripts/run-demo.sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# sudo resets PATH: make the standard Nix profile reachable for `--flake`.
NIX_PROFILE_BIN=/nix/var/nix/profiles/default/bin
if [ -d "$NIX_PROFILE_BIN" ]; then
  case ":$PATH:" in
    *":$NIX_PROFILE_BIN:"*) ;;
    *) PATH="$NIX_PROFILE_BIN:$PATH" ;;
  esac
  export PATH
fi
DISPLAY_NUM=${AGENT_DISPLAY:-98}
CDP_PORT=${AGENT_CDP_PORT:-9225}
HTTP_PORT=${AGENT_HTTP_PORT:-18765}
OUT=${1:-}

# Global host flags, applied to every agentctl invocation below.
GLOBAL=""
[ -n "${AGENT_HOST:-}" ] && GLOBAL="$GLOBAL --host $AGENT_HOST"
[ -n "${AGENT_ROOT:-}" ] && GLOBAL="$GLOBAL --root $AGENT_ROOT"

# Toolchain: build at provision time (needs root + the Nix daemon), never at
# agent runtime.  `--flake` makes provisioning publish $STAGE_DIR/current.
if [ -n "${AGENT_FLAKE:-}" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "run-demo: AGENT_FLAKE needs root (Nix daemon); run: sudo -E $0" >&2
    exit 3
  fi
  "$DIR/scripts/provision-service-account.sh" --apply \
    --user "${AGENT_SERVICE_ACCOUNT:-agentctl}" \
    --controller-user "${SUDO_USER:-kirakira}" \
    --flake "$AGENT_FLAKE"
fi

# Build the create argv once so optional flags stay readable.
CREATE="$DIR/bin/agentctl"
[ -n "$GLOBAL" ] && CREATE="$CREATE $GLOBAL"
CREATE="$CREATE create --display $DISPLAY_NUM --cdp-port $CDP_PORT --http-port $HTTP_PORT --force"
[ -n "${AGENT_SERVICE_ACCOUNT:-}" ] && CREATE="$CREATE --service-account $AGENT_SERVICE_ACCOUNT"
if [ -n "${AGENT_ENV:-}" ]; then
  for pair in $AGENT_ENV; do
    CREATE="$CREATE --env $pair"
  done
fi
# shellcheck disable=SC2086
$CREATE
# shellcheck disable=SC2086
"$DIR/bin/agentctl" $GLOBAL start
# shellcheck disable=SC2086
"$DIR/bin/agentctl" $GLOBAL status
if [ -n "$OUT" ]; then
  # shellcheck disable=SC2086
  "$DIR/bin/agentctl" $GLOBAL demo --out "$OUT"
else
  # shellcheck disable=SC2086
  "$DIR/bin/agentctl" $GLOBAL demo
fi
