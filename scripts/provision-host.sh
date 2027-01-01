#!/usr/bin/env bash
# provision-host.sh — install the agent-native-os broker and DSH tooling on a host.
#
# Usage:
#   sudo scripts/provision-host.sh --apply [options]
#   sudo scripts/provision-host.sh --check [options]
#   sudo scripts/provision-host.sh --uninstall [options]
#
# Options:
#   --home DIR             installed code dir (default /opt/agent-native-os)
#   --state-dir DIR        broker state/runtime dir (default /var/lib/agent-native-os)
#   --stage-dir DIR        shared toolchain staging dir (default /var/lib/agentctl-service)
#   --controller-user USER human/DSH user to add to the agentos group (default $SUDO_USER or kirakira)
#   --max-sessions N       fleet session quota (default 8)
#   --display-base N       first X display (default 200)
#   --port-base N          first CDP port (default 20000)
#   --profile-id ID        DSH profile token id (default dsh-profile)
#   --no-systemd           do not install/start systemd units (test hosts)
#   --purge                with --uninstall, also delete the state dir (not the stage)
#
# The script is idempotent.  --check verifies the installed pieces and exits
# non-zero if any required check fails.
set -euo pipefail

SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
SCRIPT_DIR=$(dirname -- "$SCRIPT_PATH")
REPO=$(readlink -f -- "$SCRIPT_DIR/..")
ACTION=""
HOME_DIR=/opt/agent-native-os
STATE_DIR=/var/lib/agent-native-os
STAGE_DIR=/var/lib/agentctl-service
CONFIG_DIR=/etc/agent-native-os
CONTROLLER_USER=${SUDO_USER:-kirakira}
MAX_SESSIONS=8
DISPLAY_BASE=200
PORT_BASE=20000
PROFILE_ID=dsh-profile
USE_SYSTEMD=1
PURGE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --apply|--check|--uninstall) ACTION=${1#--}; shift ;;
    --home) HOME_DIR=${2:?missing value for --home}; shift 2 ;;
    --state-dir) STATE_DIR=${2:?missing value for --state-dir}; shift 2 ;;
    --stage-dir) STAGE_DIR=${2:?missing value for --stage-dir}; shift 2 ;;
    --controller-user) CONTROLLER_USER=${2:?missing value for --controller-user}; shift 2 ;;
    --max-sessions) MAX_SESSIONS=${2:?missing value for --max-sessions}; shift 2 ;;
    --display-base) DISPLAY_BASE=${2:?missing value for --display-base}; shift 2 ;;
    --port-base) PORT_BASE=${2:?missing value for --port-base}; shift 2 ;;
    --profile-id) PROFILE_ID=${2:?missing value for --profile-id}; shift 2 ;;
    --no-systemd) USE_SYSTEMD=0; shift ;;
    --purge) PURGE=1; shift ;;
    --help|-h) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "provision-host: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -n "$ACTION" ] || { echo "provision-host: choose --apply, --check or --uninstall" >&2; exit 2; }
HOME_DIR=$(readlink -m -- "$HOME_DIR")
STATE_DIR=$(readlink -m -- "$STATE_DIR")
STAGE_DIR=$(readlink -m -- "$STAGE_DIR")

if [ "$ACTION" != "check" ] && [ "$(id -u)" -ne 0 ]; then
  echo "NEEDS_ROOT: run with root privileges: sudo $0 --$ACTION" >&2
  exit 3
fi

say() { printf '\n=== %s ===\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

controller_home() {
  local h
  h=$(getent passwd "$CONTROLLER_USER" 2>/dev/null | awk -F: '{print $6}')
  if [ -n "$h" ]; then echo "$h"; fi
}

install_code() {
  if [ "$(readlink -f -- "$REPO")" = "$HOME_DIR" ]; then
    return 0
  fi
  install -d -o root -g root -m 0755 "$HOME_DIR"
  # Copy the release tree, never the mutable runtime or evidence.
  tar -C "$REPO" \
    --exclude=.git --exclude=runtime --exclude=hosts \
    --exclude='evidence/demo-*' --exclude='evidence/collect-*' \
    --exclude='evidence/record-*' \
    --exclude='*.pyc' --exclude='__pycache__' \
    --owner=root --group=root -cf - . | tar -C "$HOME_DIR" -xf -
  chmod 0755 "$HOME_DIR" "$HOME_DIR/bin" "$HOME_DIR/src" "$HOME_DIR/scripts"
  chmod 0644 "$HOME_DIR/src"/*.py
  chmod 0755 "$HOME_DIR/bin/agentctl" "$HOME_DIR/bin/agentos" "$HOME_DIR/bin/agentosd"
  chmod 0755 "$HOME_DIR/scripts"/*.sh
}

install_wrappers() {
  install -d -m 0755 /usr/local/bin
  for name in agentctl agentos agentosd; do
    cat > "/usr/local/bin/$name" <<EOF
#!/bin/sh
exec /usr/bin/python3 "$HOME_DIR/src/$name.py" "\$@"
EOF
    chmod 0755 "/usr/local/bin/$name"
  done
}

apply_config() {
  install -d -o root -g root -m 0755 "$CONFIG_DIR"
  cat > "$CONFIG_DIR/broker.env" <<EOF
AGENTOS_HOME=$HOME_DIR
AGENTOS_STATE_DIR=$STATE_DIR
AGENTOS_STAGE_DIR=$STAGE_DIR
AGENTOS_SOCKET=/run/agent-native-os/broker.sock
AGENTOS_MAX_SESSIONS=$MAX_SESSIONS
AGENTOS_CONTROLLER_USER=$CONTROLLER_USER
AGENTOS_DISPLAY_BASE=$DISPLAY_BASE
AGENTOS_PORT_BASE=$PORT_BASE
AGENTOS_UID_MIN=20000
AGENTOS_UID_MAX=29999
EOF
  chmod 0644 "$CONFIG_DIR/broker.env"
}

apply_group() {
  if ! getent group agentos >/dev/null 2>&1; then
    groupadd --system agentos
  fi
  if getent passwd "$CONTROLLER_USER" >/dev/null 2>&1; then
    usermod -aG agentos "$CONTROLLER_USER"
  fi
}

apply_state() {
  install -d -o root -g root -m 0755 "$STATE_DIR"
  install -d -o root -g root -m 0711 "$STATE_DIR/runtime" "$STATE_DIR/runtime/sessions"
  install -d -o root -g root -m 0700 "$STATE_DIR/controller"
  install -d -o root -g root -m 0755 "$STATE_DIR/evidence"
  # llmproxy keeps its own controller-owned state (providers, keys, ledger).
  install -d -o root -g root -m 0700 "$STATE_DIR/llmproxy"
}

apply_toolchain() {
  local args=(--apply --user agentctl --controller-user "$CONTROLLER_USER")
  if [ -f "$HOME_DIR/flake.nix" ]; then
    args+=(--flake "$HOME_DIR/flake.nix")
  fi
  "$HOME_DIR/scripts/provision-service-account.sh" "${args[@]}"
}

install_unit() {
  local src=$1 dest=$2
  sed -e "s|/opt/agent-native-os|$HOME_DIR|g" \
      -e "s|/var/lib/agent-native-os|$STATE_DIR|g" \
      -e "s|/var/lib/agentctl-service|$STAGE_DIR|g" \
      "$src" > "$dest"
  chmod 0644 "$dest"
}

apply_units() {
  [ "$USE_SYSTEMD" = 1 ] || return 0
  have systemctl || fail "systemctl not found; use --no-systemd for a test host"
  install_unit "$HOME_DIR/systemd/agentosd.service" /etc/systemd/system/agentosd.service
  install_unit "$HOME_DIR/systemd/agentos-task@.service" /etc/systemd/system/agentos-task@.service
  install_unit "$HOME_DIR/systemd/llmproxy.service" /etc/systemd/system/llmproxy.service
  # knowledge service (spec/knowledge §2.5): agentpg + agentkb units. The
  # database, accounts and environment file are created by
  # scripts/provision-knowledge.sh --apply (idempotent), which is invoked
  # before these units are started.
  for u in agentpg.service agentkb.service agentkb-backup.service agentkb-backup.timer; do
    if [ -f "$HOME_DIR/systemd/$u" ]; then
      install_unit "$HOME_DIR/systemd/$u" "/etc/systemd/system/$u"
    fi
  done
  if [ -f "$HOME_DIR/scripts/provision-knowledge.sh" ] && [ "$(id -u)" -eq 0 ]; then
    "$HOME_DIR/scripts/provision-knowledge.sh" --apply >/dev/null || say "knowledge provisioning reported a problem (see its output)"
  fi
  systemctl daemon-reload
  systemctl enable agentosd.service
  systemctl restart agentosd.service
  local n
  for n in $(seq 1 50); do
    [ -S /run/agent-native-os/broker.sock ] && break
    sleep 0.2
  done
  [ -S /run/agent-native-os/broker.sock ] || fail "broker socket did not appear"
  systemctl is-active --quiet agentosd.service || fail "agentosd.service is not active"
  # llmproxy: the in-house LLM gateway (nix-built binary from the stage dir).
  systemctl enable llmproxy.service
  systemctl restart llmproxy.service
}

apply_token() {
  local h tok
  h=$(controller_home)
  [ -n "$h" ] || { echo "provision-host: controller user $CONTROLLER_USER has no home; skipping DSH token" >&2; return 0; }
  install -d -o "$CONTROLLER_USER" -g "$(id -gn "$CONTROLLER_USER")" -m 0700 "$h/.config/agent-native-os"
  tokfile="$h/.config/agent-native-os/token"
  if [ -s "$tokfile" ]; then
    tok=$(cat "$tokfile")
    if "$HOME_DIR/bin/agentos" --token "$tok" --agent-id "$PROFILE_ID" identity >/dev/null 2>&1; then
      echo "reused DSH profile token ($PROFILE_ID)"
      return 0
    fi
  fi
  tok=$("$HOME_DIR/bin/agentos" agent add --id "$PROFILE_ID" --role profile \
        --label "DSH fleet profile" --max-sessions "$MAX_SESSIONS" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')
  umask 077
  printf '%s\n' "$tok" > "$tokfile"
  chown "$CONTROLLER_USER:$(id -gn "$CONTROLLER_USER")" "$tokfile"
  chmod 0600 "$tokfile"
  echo "installed DSH profile token at $tokfile"
}

check_all() {
  local failed=0
  check_one() {
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "OK   $label"; else echo "FAIL $label"; failed=1; fi
  }
  check_one "code dir $HOME_DIR" test -x "$HOME_DIR/bin/agentos"
  check_one "stage manifest $STAGE_DIR/manifest.sha256" test -f "$STAGE_DIR/manifest.sha256"
  check_one "toolchain $STAGE_DIR/current" test -d "$STAGE_DIR/current/bin"
  check_one "agentos group" getent group agentos
  if getent passwd "$CONTROLLER_USER" >/dev/null 2>&1; then
    if id -nG "$CONTROLLER_USER" | grep -qw agentos; then
      echo "OK   controller $CONTROLLER_USER in agentos"
    else
      echo "FAIL controller $CONTROLLER_USER in agentos"; failed=1
    fi
  fi
  check_one "broker socket /run/agent-native-os/broker.sock" test -S /run/agent-native-os/broker.sock
  if [ "$USE_SYSTEMD" = 1 ] && have systemctl; then
    check_one "agentosd.service active" systemctl is-active --quiet agentosd.service
    check_one "agentos-task@.service installed" test -f /etc/systemd/system/agentos-task@.service
    check_one "llmproxy.service installed" test -f /etc/systemd/system/llmproxy.service
    check_one "llmproxy.service active" systemctl is-active --quiet llmproxy.service
    if [ -f /etc/systemd/system/agentkb.service ]; then
      check_one "agentkb.service installed" test -f /etc/systemd/system/agentkb.service
      check_one "agentkb.service active" systemctl is-active --quiet agentkb.service
      check_one "agentpg.service active" systemctl is-active --quiet agentpg.service
    fi
  fi
  check_one "broker health" "$HOME_DIR/bin/agentos" health
  if [ "$(id -u)" -eq 0 ]; then
    check_one "controller doctor" "$HOME_DIR/bin/agentos" doctor
  fi
  local h
  h=$(controller_home)
  if [ -n "$h" ]; then
    check_one "DSH token file $h/.config/agent-native-os/token" test -s "$h/.config/agent-native-os/token"
  fi
  [ "$failed" -eq 0 ] || return 1
  return 0
}

case "$ACTION" in
  apply)
    say "code"
    install_code
    install_wrappers
    say "configuration"
    apply_config
    apply_group
    apply_state
    say "toolchain"
    apply_toolchain
    say "systemd units"
    apply_units
    say "DSH profile token"
    apply_token
    say "check"
    check_all
    echo "DONE: host provisioned."
    ;;
  check)
    check_all
    ;;
  uninstall)
    if have systemctl; then
      systemctl disable --now agentosd.service >/dev/null 2>&1 || true
      # Stop any task units; the broker normally stops them, but a crashed
      # broker can leave a unit behind.
      while read -r u; do
        [ -n "$u" ] && systemctl stop "$u" >/dev/null 2>&1 || true
      done < <(systemctl list-units --all --type=service --no-legend 'agentos-task@*.service' \
               | awk '{print $1}')
      rm -f /etc/systemd/system/agentosd.service /etc/systemd/system/agentos-task@.service
      systemctl daemon-reload
      systemctl reset-failed >/dev/null 2>&1 || true
    fi
    rm -f /usr/local/bin/agentctl /usr/local/bin/agentos /usr/local/bin/agentosd
    rm -f "$CONFIG_DIR/broker.env"
    rmdir "$CONFIG_DIR" 2>/dev/null || true
    if [ "$PURGE" = 1 ]; then
      rm -rf "$STATE_DIR"
    fi
    if getent group agentos >/dev/null 2>&1; then
      gpasswd -d "$CONTROLLER_USER" agentos >/dev/null 2>&1 || true
      groupdel agentos 2>/dev/null || true
    fi
    echo "DONE: host uninstalled (state dir kept unless --purge)."
    ;;
esac
