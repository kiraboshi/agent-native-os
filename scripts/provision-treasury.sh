#!/bin/sh
# provision-treasury.sh — dry-run by default; pass --apply as root to provision host.
# Creates ONLY the treasuryd service account, directories, encrypted systemd
# master-key credential, RPC cookie copy and systemd unit. It never overwrites
# existing credentials/cookies and never mints or prints any account token.
set -eu

APPLY=0
RPC_COOKIE_SRC=""
REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
NETWORK=regtest

usage() {
  cat <<'USAGE'
Usage: scripts/provision-treasury.sh [--check] [--apply] [--rpc-cookie-file PATH] [--network regtest|main]
  --check   Print planned actions and verify prerequisites (default; non-root safe, writes nothing).
  --apply   Actually provision host (requires root).
  --rpc-cookie-file PATH  bitcoind .cookie file to copy to /etc/agent-native-os/treasury/rpc.cookie.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    --check) APPLY=0; shift ;;
    --rpc-cookie-file) RPC_COOKIE_SRC=${2:?missing path}; shift 2 ;;
    --network) NETWORK=${2:?missing network}; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown flag: $1" >&2; usage >&2; exit 2 ;;
  esac
done

CRED_PATH="/etc/credstore.encrypted/treasury_master_key"
COOKIE_DST="/etc/agent-native-os/treasury/rpc.cookie"

echo "treasuryd provisioning plan (apply=$APPLY, network=$NETWORK):"
echo "  - system group/user: agentos-treasury (system, nologin shell, state home /var/lib/agent-native-os/treasury)"
echo "  - state dir: /var/lib/agent-native-os/treasury (0700 agentos-treasury:agentos-treasury)"
echo "  - config dir: /etc/agent-native-os/treasury (0750 root:agentos-treasury)"
echo "  - encrypted systemd credential: $CRED_PATH (systemd-creds encrypt, never overwritten)"
if [ -n "$RPC_COOKIE_SRC" ]; then
  echo "  - RPC cookie: $RPC_COOKIE_SRC -> $COOKIE_DST (0640 root:agentos-treasury; never overwritten)"
fi
echo "  - unit: systemd/treasuryd.service -> /etc/systemd/system/treasuryd.service"
echo "  - Python runtime: /usr/bin/python3 (must provide 'cryptography' module)"

/usr/bin/python3 -c "from cryptography.hazmat.primitives.ciphers.aead import AESGCM; import sqlite3; print('  - crypto/sqlite preflight OK')"

if [ "$APPLY" -eq 0 ]; then
  echo "Dry run complete. Re-run with --apply as root to apply."
  exit 0
fi

if [ "$(id -u)" != "0" ]; then
  echo "error: --apply must run as root" >&2
  exit 1
fi
if ! command -v systemd-creds >/dev/null 2>&1; then
  echo "error: systemd-creds is required for LoadCredentialEncrypted" >&2
  exit 1
fi

getent group agentos-treasury >/dev/null 2>&1 || groupadd --system agentos-treasury
id -u agentos-treasury >/dev/null 2>&1 || \
  useradd --system --gid agentos-treasury --home /var/lib/agent-native-os/treasury \
    --shell /usr/sbin/nologin --comment "agent-native-os treasuryd" agentos-treasury

install -d -m 0700 -o agentos-treasury -g agentos-treasury /var/lib/agent-native-os/treasury
install -d -m 0750 -o root -g agentos-treasury /etc/agent-native-os/treasury
install -d -m 0755 -o root -g root /etc/credstore.encrypted

if [ -n "$RPC_COOKIE_SRC" ] && [ ! -f "$COOKIE_DST" ]; then
  install -m 0640 -o root -g agentos-treasury "$RPC_COOKIE_SRC" "$COOKIE_DST"
fi

if [ ! -f "$CRED_PATH" ]; then
  TMPKEY=$(mktemp)
  trap 'rm -f "$TMPKEY"' EXIT HUP INT TERM
  chmod 0600 "$TMPKEY"
  /usr/bin/python3 -c "import secrets; print(secrets.token_hex(32))" > "$TMPKEY"
  systemd-creds encrypt --name=treasury_master_key "$TMPKEY" "$CRED_PATH"
  rm -f "$TMPKEY"
  trap - EXIT HUP INT TERM
fi

install -m 0644 "$REPO_DIR/systemd/treasuryd.service" /etc/systemd/system/treasuryd.service
# Ensure unprivileged service user can read Python modules and execute wrappers
# even if checkout was created under a strict 0077 umask.
chmod 0755 "$REPO_DIR/src/treasuryd.py" "$REPO_DIR/bin/treasuryd" "$REPO_DIR/bin/treasuryctl"
chmod 0755 "$REPO_DIR/src" "$REPO_DIR/src/treasury"
find "$REPO_DIR/src/treasury" -maxdepth 1 -name '*.py' -exec chmod 0644 {} +
systemctl daemon-reload
echo "Provisioning complete (daemon NOT started). Review systemd/treasuryd.service network/rpc flags, then:"
echo "  sudo systemctl enable --now treasuryd"
