#!/usr/bin/env bash
# provision-knowledge.sh — root setup for the agentos knowledge service
# (agentkb) and its PostgreSQL 17 + pg_textsearch cluster (spec/knowledge
# §2.5.4).
#
# Usage:
#   sudo scripts/provision-knowledge.sh --apply [options]
#   scripts/provision-knowledge.sh --check [options]
#   sudo scripts/provision-knowledge.sh --uninstall [options]
#
# Options:
#   --stage-dir DIR      shared toolchain staging dir (default /var/lib/agentctl-service)
#   --state-dir DIR      broker state/runtime dir (default /var/lib/agent-native-os)
#   --config-dir DIR     config dir (default /etc/agent-native-os)
#   --backup-dir DIR     backup dir (default /var/backups/agentkb)
#   --controller-user U  human user that gets the admin token (default $SUDO_USER or kirakira)
#   --flake REF          flake to build agentkb / agentkb-postgres from
#                        (default: the repo's flake.nix when present)
#   --no-systemd         do not install/start systemd units (test hosts)
#   --no-build           skip the nix builds; use binaries already in the stage dir
#   --no-token           do not mint the human admin token
#   --purge              with --uninstall, also delete the data dirs (cluster, backups)
#
# Idempotent: rerunning --apply reuses the cluster, role, database, env file and
# token (a token is minted only when none was recorded). Exit codes: 0 success /
# healthy, 1 failure, 3 NEEDS_ROOT (--apply / --uninstall).
set -euo pipefail

SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
SCRIPT_DIR=$(dirname -- "$SCRIPT_PATH")
REPO=$(readlink -f -- "$SCRIPT_DIR/..")
ACTION=""
STAGE_DIR=/var/lib/agentctl-service
STATE_DIR=/var/lib/agent-native-os
CONFIG_DIR=/etc/agent-native-os
BACKUP_DIR=/var/backups/agentkb
CONTROLLER_USER=${SUDO_USER:-kirakira}
FLAKE_REF=""
USE_SYSTEMD=1
DO_BUILD=1
DO_TOKEN=1
PURGE=0

PG_USER=agentpg
KB_USER=agentkb
KB_GROUP=agentos
KB_DB=agentkb
KB_SCHEMA=agentos_knowledge
SOCKET_DIR=/run/agent-native-os/knowledge
PG_SOCKET_DIR=/run/agent-native-os/pg
PG_DATA=$STATE_DIR/pg/data
KB_STATE=$STATE_DIR/knowledge
KB_SOCKET=$SOCKET_DIR/knowledge.sock
ENV_FILE=$CONFIG_DIR/agentkb.env
TOKEN_FILE=$CONFIG_DIR/agentkb-admin.token
PG_BIN=$STAGE_DIR/agentpg/bin
KB_BIN=$STAGE_DIR/agentkb/bin

usage() {
  sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apply|--check|--uninstall) ACTION=${1#--}; shift ;;
    --stage-dir) STAGE_DIR=${2:?missing value for --stage-dir}; shift 2 ;;
    --state-dir) STATE_DIR=${2:?missing value for --state-dir}; shift 2 ;;
    --config-dir) CONFIG_DIR=${2:?missing value for --config-dir}; shift 2 ;;
    --backup-dir) BACKUP_DIR=${2:?missing value for --backup-dir}; shift 2 ;;
    --controller-user) CONTROLLER_USER=${2:?missing value for --controller-user}; shift 2 ;;
    --flake) FLAKE_REF=${2:?missing value for --flake}; shift 2 ;;
    --no-systemd) USE_SYSTEMD=0; shift ;;
    --no-build) DO_BUILD=0; shift ;;
    --no-token) DO_TOKEN=0; shift ;;
    --purge) PURGE=1; shift ;;
    --help|-h) usage ;;
    *) echo "provision-knowledge: unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$ACTION" ] || usage

STAGE_DIR=$(readlink -m -- "$STAGE_DIR")
STATE_DIR=$(readlink -m -- "$STATE_DIR")
CONFIG_DIR=$(readlink -m -- "$CONFIG_DIR")
BACKUP_DIR=$(readlink -m -- "$BACKUP_DIR")
PG_DATA=$STATE_DIR/pg/data
KB_STATE=$STATE_DIR/knowledge
PG_BIN=$STAGE_DIR/agentpg/bin
KB_BIN=$STAGE_DIR/agentkb/bin
ENV_FILE=$CONFIG_DIR/agentkb.env
TOKEN_FILE=$CONFIG_DIR/agentkb-admin.token

if [ "$ACTION" != "check" ] && [ "$(id -u)" -ne 0 ]; then
  echo "NEEDS_ROOT: run with root privileges: sudo $0 --$ACTION" >&2
  exit 3
fi

say() { printf '\n=== %s ===\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

if [ -z "$FLAKE_REF" ] && [ -f "$REPO/flake.nix" ]; then
  FLAKE_REF="$REPO/flake.nix"
fi

# ---------------------------------------------------------------- accounts

apply_accounts() {
  say "accounts"
  if ! getent group "$KB_GROUP" >/dev/null 2>&1; then
    groupadd --system "$KB_GROUP"
  fi
  if ! getent passwd "$PG_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$PG_USER"
  fi
  if ! getent passwd "$KB_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin -g "$KB_GROUP" "$KB_USER"
  fi
  # agentkb only has the agentos supplementary group (nologin, no home).
  usermod -g "$KB_GROUP" "$KB_USER"
}

# ---------------------------------------------------------------- build + stage

stage_package() {
  local attr=$1 dest=$2
  [ -n "$FLAKE_REF" ] || fail "no flake to build $attr from (pass --flake REF or --no-build)"
  have nix || fail "nix is required to build $attr"
  local out
  out=$(nix build --no-link --print-out-paths "$FLAKE_REF#$attr" 2>/dev/null) || fail "nix build $FLAKE_REF#$attr failed"
  install -d -o root -g root -m 0755 "$dest"
  cp -a "$out/." "$dest/"
  chmod -R a+rX "$dest"
}

apply_build() {
  say "build and stage"
  if [ "$DO_BUILD" = 1 ]; then
    stage_package agentkb "$STAGE_DIR/agentkb"
    stage_package agentkb-postgres "$STAGE_DIR/agentpg"
  fi
  [ -x "$KB_BIN/agentkb" ] || fail "missing $KB_BIN/agentkb (build with --apply without --no-build)"
  [ -x "$PG_BIN/postgres" ] || fail "missing $PG_BIN/postgres (build with --apply without --no-build)"
}

# ---------------------------------------------------------------- cluster

apply_state() {
  say "state directories"
  install -d -o root -g root -m 0755 "$STATE_DIR"
  install -d -o "$PG_USER" -g "$PG_USER" -m 0700 "$STATE_DIR/pg"
  install -d -o "$KB_USER" -g "$KB_GROUP" -m 0700 "$KB_STATE"
  install -d -o "$PG_USER" -g "$PG_USER" -m 0700 "$BACKUP_DIR"
  install -d -o root -g root -m 0755 "$CONFIG_DIR"
}

apply_cluster() {
  say "PostgreSQL cluster"
  if [ ! -f "$PG_DATA/PG_VERSION" ]; then
    install -d -o "$PG_USER" -g "$PG_USER" -m 0700 "$PG_DATA"
    if ! runuser -u "$PG_USER" -- "$PG_BIN/initdb" -D "$PG_DATA" --auth=peer --username="$PG_USER" -E UTF8 --no-locale >/dev/null; then
      fail "initdb failed"
    fi
  fi
  # pg_hba: local peer for the cluster owner and for the agentkb role.
  cat > "$PG_DATA/pg_hba.conf" <<'EOF'
# agentkb cluster (scripts/provision-knowledge.sh)
local   all             all                                     peer
local   agentkb         agentkb                                 peer
host    all             all             127.0.0.1/32            scram-sha-256
EOF
  chown "$PG_USER:$PG_USER" "$PG_DATA/pg_hba.conf"
  chmod 0600 "$PG_DATA/pg_hba.conf"
  # Socket directory: created by agentpg.service (RuntimeDirectory); add an
  # ACL entry for agentkb so it can connect over the socket when the unit
  # creates it. Done again in --check/--apply after the unit starts.
  if [ -d "$PG_SOCKET_DIR" ]; then
    chmod 0750 "$PG_SOCKET_DIR"
    setfacl -m u:"$KB_USER":rx "$PG_SOCKET_DIR" 2>/dev/null || true
  fi
}

start_cluster() {
  [ "$USE_SYSTEMD" = 1 ] || return 0
  have systemctl || fail "systemctl not found; use --no-systemd for a test host"
  systemctl daemon-reload
  systemctl enable agentpg.service >/dev/null 2>&1 || true
  systemctl restart agentpg.service
  local n
  for n in $(seq 1 60); do
    [ -S "$PG_SOCKET_DIR/.s.PGSQL.5432" ] && break
    sleep 0.25
  done
  [ -S "$PG_SOCKET_DIR/.s.PGSQL.5432" ] || fail "agentpg socket did not appear"
  if [ -d "$PG_SOCKET_DIR" ]; then
    setfacl -m u:"$KB_USER":rx "$PG_SOCKET_DIR" 2>/dev/null || true
  fi
}

# Run psql as agentpg over the socket, in the agentkb database.
psql_pg() {
  runuser -u "$PG_USER" -- "$PG_BIN/psql" -h "$PG_SOCKET_DIR" -U "$PG_USER" -d "$1" -Atqc "$2"
}

apply_database() {
  say "database, role, schema, extension"
  if [ "$(psql_pg postgres "SELECT 1 FROM pg_database WHERE datname='$KB_DB'")" != "1" ]; then
    runuser -u "$PG_USER" -- "$PG_BIN/createdb" -h "$PG_SOCKET_DIR" -U "$PG_USER" "$KB_DB" >/dev/null
  fi
  if [ "$(psql_pg "$KB_DB" "SELECT 1 FROM pg_roles WHERE rolname='$KB_USER'")" != "1" ]; then
    psql_pg "$KB_DB" "CREATE ROLE $KB_USER LOGIN" >/dev/null
  fi
  psql_pg "$KB_DB" "CREATE SCHEMA IF NOT EXISTS $KB_SCHEMA AUTHORIZATION $KB_USER" >/dev/null
  psql_pg "$KB_DB" "CREATE EXTENSION IF NOT EXISTS pg_textsearch" >/dev/null
  # The extension objects live in the public schema; let agentkb use them.
  psql_pg "$KB_DB" "GRANT USAGE ON SCHEMA public TO $KB_USER" >/dev/null
}

apply_env() {
  say "environment file"
  cat > "$ENV_FILE" <<EOF
AGENTKB_DATABASE_URL=postgresql:///$KB_DB?host=$PG_SOCKET_DIR
AGENTKB_SCHEMA=$KB_SCHEMA
AGENTKB_STATE_DIR=$KB_STATE
AGENTKB_BIND=$KB_SOCKET
EOF
  chmod 0644 "$ENV_FILE"
}

# ---------------------------------------------------------------- migrate

kb_as_service() {
  # Run agentkb as the service user with the env file applied.
  local args=()
  while IFS= read -r line; do
    case "$line" in AGENTKB_*=*) args+=("$line") ;; esac
  done < "$ENV_FILE"
  runuser -u "$KB_USER" -- env "${args[@]}" "$KB_BIN/agentkb" "$@"
}

apply_migrate() {
  say "migrate"
  kb_as_service migrate >/dev/null || fail "agentkb migrate failed"
}

# ---------------------------------------------------------------- units

install_unit() {
  local src=$1 dest=$2
  sed -e "s|/opt/agent-native-os|$REPO|g" \
      -e "s|/var/lib/agent-native-os|$STATE_DIR|g" \
      -e "s|/var/lib/agentctl-service|$STAGE_DIR|g" \
      "$src" > "$dest"
  chmod 0644 "$dest"
}

apply_units() {
  [ "$USE_SYSTEMD" = 1 ] || return 0
  have systemctl || fail "systemctl not found; use --no-systemd for a test host"
  say "systemd units"
  install_unit "$REPO/systemd/agentpg.service" /etc/systemd/system/agentpg.service
  install_unit "$REPO/systemd/agentkb.service" /etc/systemd/system/agentkb.service
  install_unit "$REPO/systemd/agentkb-backup.service" /etc/systemd/system/agentkb-backup.service
  install_unit "$REPO/systemd/agentkb-backup.timer" /etc/systemd/system/agentkb-backup.timer
  systemctl daemon-reload
  systemctl enable agentpg.service agentkb.service agentkb-backup.timer >/dev/null 2>&1 || true
}

systemctl_restart_kb() {
  [ "$USE_SYSTEMD" = 1 ] || return 0
  say "start agentkb"
  systemctl restart agentkb.service
  systemctl start agentkb-backup.timer
  local n
  for n in $(seq 1 60); do
    [ -S "$KB_SOCKET" ] && break
    sleep 0.25
  done
  [ -S "$KB_SOCKET" ] || fail "agentkb socket did not appear at $KB_SOCKET"
}

# ---------------------------------------------------------------- admin token

apply_token() {
  [ "$DO_TOKEN" = 1 ] || return 0
  say "human admin token"
  local principal="human:$CONTROLLER_USER"
  # A principal row must exist before its token can authenticate
  # (Service.authenticate checks get_principal); agentkb has no principal CLI,
  # so the provisioning script seeds the human principal directly, as the DB
  # owner (spec §2.5.4 step 4 runs schema DDL as agentpg).
  psql_pg "$KB_DB" "INSERT INTO $KB_SCHEMA.knowledge_principal (id, kind, unix_uid, role) \
    VALUES ('$principal', 'human', NULL, 'admin') \
    ON CONFLICT (id) DO UPDATE SET kind = EXCLUDED.kind, role = EXCLUDED.role, updated_at = now()" >/dev/null
  if [ -s "$TOKEN_FILE" ]; then
    echo "reusing recorded admin token ($TOKEN_FILE); the database stores only its hash"
    return 0
  fi
  # `agentkb token mint` needs an existing admin:tokens token (AGENTKB_TOKEN),
  # and a fresh database has none. Mint the first token the same way the
  # binary does: sk-kb- + 64 hex chars, sha256 stored in knowledge_token.
  local raw hash id
  raw="sk-kb-$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
  hash=$(printf '%s' "$raw" | sha256sum | awk '{print $1}')
  id=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n' | sed -e 's/^\(........\)\(....\)\(....\)\(....\)\(............\)$/\1-\2-\3-\4-\5/')
  psql_pg "$KB_DB" "INSERT INTO $KB_SCHEMA.knowledge_token \
      (id, token_hash, principal_id, capabilities, created_by) \
    VALUES ('$id'::uuid, '$hash', '$principal', ARRAY['admin','read'], 'provision-knowledge')" >/dev/null
  umask 077
  printf '%s\n' "$raw" > "$TOKEN_FILE"
  chmod 0600 "$TOKEN_FILE"
  echo "minted the human admin token (printed once; the database stores only its hash):"
  cat "$TOKEN_FILE"
  echo
  echo "store it in the controller user's credentials (e.g. AGENTKB_TOKEN for CLI use);"
  echo "it is not written to agentkb.env or any DSH profile."
}

# ---------------------------------------------------------------- check

check() {
  local bad=0
  ck() { if "$@" >/dev/null 2>&1; then echo "ok   $*"; else echo "FAIL $*"; bad=1; fi; }
  say "check"
  [ -x "$KB_BIN/agentkb" ] && echo "ok   $KB_BIN/agentkb" || { echo "FAIL missing $KB_BIN/agentkb"; bad=1; }
  [ -x "$PG_BIN/postgres" ] && echo "ok   $PG_BIN/postgres" || { echo "FAIL missing $PG_BIN/postgres"; bad=1; }
  [ -f "$PG_DATA/PG_VERSION" ] && echo "ok   cluster $PG_DATA" || { echo "FAIL missing cluster $PG_DATA"; bad=1; }
  [ -S "$KB_SOCKET" ] && echo "ok   socket $KB_SOCKET" || { echo "FAIL missing socket $KB_SOCKET"; bad=1; }
  if [ -f "$ENV_FILE" ]; then echo "ok   env $ENV_FILE"; else echo "FAIL missing $ENV_FILE"; bad=1; fi
  if [ "$USE_SYSTEMD" = 1 ] && have systemctl; then
    for u in agentpg.service agentkb.service agentkb-backup.timer; do
      if systemctl is-enabled --quiet "$u" 2>/dev/null; then echo "ok   $u enabled"; else echo "FAIL $u not enabled"; bad=1; fi
    done
    if systemctl is-active --quiet agentkb.service 2>/dev/null; then echo "ok   agentkb.service active"; else echo "FAIL agentkb.service not active"; bad=1; fi
  fi
  if [ -x "$KB_BIN/agentkb" ] && [ -f "$ENV_FILE" ] && [ -S "$KB_SOCKET" ]; then
    if kb_as_service doctor >/dev/null 2>&1; then echo "ok   agentkb doctor"; else echo "FAIL agentkb doctor"; bad=1; fi
  fi
  if [ -S "$PG_SOCKET_DIR/.s.PGSQL.5432" ]; then
    local ext ver
    ext=$(psql_pg "$KB_DB" "SELECT extversion FROM pg_extension WHERE extname='pg_textsearch'" 2>/dev/null || true)
    if [ -n "$ext" ]; then echo "ok   pg_textsearch $ext"; else echo "FAIL pg_textsearch extension missing"; bad=1; fi
    ver=$(psql_pg "$KB_DB" "SELECT value FROM $KB_SCHEMA.schema_meta WHERE key='schema_version'" 2>/dev/null || true)
    if [ -n "$ver" ]; then echo "ok   schema $KB_SCHEMA at version $ver"; else echo "FAIL schema $KB_SCHEMA not migrated"; bad=1; fi
  else
    echo "FAIL pg socket $PG_SOCKET_DIR/.s.PGSQL.5432 missing"; bad=1
  fi
  return "$bad"
}

# ---------------------------------------------------------------- uninstall

uninstall() {
  say "uninstall"
  if [ "$USE_SYSTEMD" = 1 ] && have systemctl; then
    systemctl disable --now agentkb-backup.timer agentkb.service agentpg.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/agentkb.service /etc/systemd/system/agentpg.service \
          /etc/systemd/system/agentkb-backup.service /etc/systemd/system/agentkb-backup.timer
    systemctl daemon-reload || true
  fi
  rm -f "$ENV_FILE" "$TOKEN_FILE"
  rm -rf "$STAGE_DIR/agentkb" "$STAGE_DIR/agentpg"
  if [ "$PURGE" = 1 ]; then
    rm -rf "$KB_STATE" "$STATE_DIR/pg" "$BACKUP_DIR"
  fi
  echo "uninstalled (data kept unless --purge)"
}

# ---------------------------------------------------------------- main

case "$ACTION" in
  apply)
    apply_accounts
    apply_state
    apply_build
    apply_cluster
    apply_units
    start_cluster
    apply_database
    apply_env
    apply_migrate
    apply_token
    systemctl_restart_kb
    check || fail "post-apply check failed"
    ;;
  check)
    check
    ;;
  uninstall)
    uninstall
    ;;
esac
