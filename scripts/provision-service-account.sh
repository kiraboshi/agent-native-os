#!/usr/bin/env bash
# provision-service-account.sh — one-time root setup for the agentctl service account.
#
# The agentctl controller is unprivileged. This helper is the only component that
# needs root; it creates the least-privilege account used by session child
# processes, a root-owned staging directory with public tool copies, and ACLs
# that let the service account traverse the controller workspace without reading
# the human's files.
#
# Usage:
#   scripts/provision-service-account.sh --check [--user agentctl]
#   sudo scripts/provision-service-account.sh --apply [--user agentctl] [--controller-user kirakira]
#   sudo scripts/provision-service-account.sh --uninstall [--user agentctl]
#   sudo scripts/provision-service-account.sh --run-demo [--user agentctl] [--controller-user kirakira]
#
# Exit codes: 0 success/healthy, 1 failure, 3 NEEDS_ROOT (--apply/--uninstall).
set -euo pipefail

DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SERVICE_USER=agentctl
CONTROLLER_USER=${SUDO_USER:-kirakira}
STAGE_DIR=/var/lib/agentctl-service
SHELL_BIN=/usr/sbin/nologin
ACTION=""
EXPECTED_STAGE_SHA=""
FLAKE_REF=""
CUA_DRIVER_INPUT=${CUA_DRIVER_INPUT:-}

usage() {
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --check|--apply|--uninstall|--run-demo) ACTION=${1#--}; shift ;;
    --user) SERVICE_USER=${2:?missing value for --user}; shift 2 ;;
    --controller-user) CONTROLLER_USER=${2:?missing value for --controller-user}; shift 2 ;;
    --flake) FLAKE_REF=${2:?missing value for --flake}; shift 2 ;;
    --help|-h) usage ;;
    *) echo "provision-service-account: unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$ACTION" ] || usage
if ! [[ "$SERVICE_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
  echo "provision-service-account: invalid service account name: $SERVICE_USER" >&2
  exit 1
fi

ACCOUNT_UID=$(getent passwd "$SERVICE_USER" 2>/dev/null | awk -F: '{print $3}' || true)
ACCOUNT_GID=$(getent passwd "$SERVICE_USER" 2>/dev/null | awk -F: '{print $4}' || true)
GROUP_UID=$(getent group "$SERVICE_USER" 2>/dev/null | awk -F: '{print $3}' || true)

if [ "$ACTION" = "apply" ] || [ "$ACTION" = "uninstall" ] || [ "$ACTION" = "run-demo" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "NEEDS_ROOT: run this once with root privileges:"
    echo "  sudo $0 --$ACTION --user $SERVICE_USER --controller-user $CONTROLLER_USER"
    exit 3
  fi
fi

# Resolve Nix-store binaries to their real paths so the service account does not
# need access to the human's home or profile symlink.  sudo resets PATH, so do
# not rely on the human's Nix profile being on PATH; look in the known store
# paths as a fallback.
# Resolve a tool to a real path.  The explicit candidates are tried FIRST so
# that the result does not depend on the caller's PATH: `--apply` runs under
# sudo (PATH=/usr/bin:/bin) while `--check` runs as the human (PATH includes
# ~/.nix-profile/bin), and the staging manifest must hash identically in both.
resolve_tool() {
  local name=$1
  shift
  local p
  for p in "$@"; do
    if [ -e "$p" ] && [ -x "$p" ]; then
      readlink -f "$p"
      return 0
    fi
  done
  if p=$(command -v "$name" 2>/dev/null) && [ -x "$p" ]; then
    readlink -f "$p"
    return 0
  fi
  return 1
}

NIX_PYTHON=$(resolve_tool python3 /nix/store/iwgb3qmp184kpf926zhsdsg2n9f5s846-python3-3.14.7/bin/python3.14 /nix/store/*python3-3.14*/bin/python3.14 /usr/bin/python3 || true)
NIX_CUA=$(resolve_tool cua-driver /home/kirakira/.cua-driver/packages/releases/0.87.0-x86_64-unknown-linux-gnu/cua-driver "$DIR/vendor/cua-driver/cua-driver" "$DIR/tools/bin/cua-driver" || true)
NIX_CHROME=$(resolve_tool chromium /nix/store/6bplgf8qcq92qqp2bs6p0kxnp87lg21x-playwright-chromium/chrome-linux64/chrome "$DIR/tools/bin/chromium" || true)
NIX_FFMPEG=$(resolve_tool ffmpeg /nix/store/lr7ffwnkia73hf7bsca46saynfyn9221-ffmpeg-full-8.1.2-bin/bin/ffmpeg /nix/store/*ffmpeg-full*/bin/ffmpeg /usr/bin/ffmpeg || true)
NIX_IMPORT=$(resolve_tool import /nix/store/irnr8lky602v33p8042qp8y3xxa9lg61-imagemagick-7.1.2-29/bin/import /nix/store/*imagemagick*/bin/import /usr/bin/import || true)
NIX_XVFB=$(resolve_tool Xvfb /nix/store/kajsl807qr75sf52mlx1x5gsslkmcvh0-xvfb-21.1.24/bin/Xvfb /nix/store/*xvfb*/bin/Xvfb "$DIR/tools/xvfb/bin/Xvfb" /usr/bin/Xvfb || true)
XFWM4=$(resolve_tool xfwm4 /usr/bin/xfwm4 || true)
X11_BINS=""
for b in mcookie xauth xdpyinfo xprop; do
  p=$(resolve_tool "$b" "/usr/bin/$b" || true)
  [ -n "$p" ] && X11_BINS="$X11_BINS $b=$p"
done

# The root-owned staging tree mirrors only public tool copies. The controller
# invokes them via --bin-dir; there are no setuid helpers and no writable files.
stage_sha() {
  local p
  {
    printf 'python=%s\ncua=%s\nchrome=%s\nffmpeg=%s\nimport=%s\nxvfb=%s\nxfwm4=%s\n' \
      "$NIX_PYTHON" "$NIX_CUA" "$NIX_CHROME" "$NIX_FFMPEG" "$NIX_IMPORT" "$NIX_XVFB" "$XFWM4"
    printf 'x11=%s\n' "$X11_BINS"
  } | sha256sum | awk '{print $1}'
}

# The controller checks this file before it will run children as the account.
EXPECTED_STAGE_SHA=$(stage_sha)

stage_copy() {
  local src=$1 dst=$2 mode=$3
  if [ -z "$src" ] || [ ! -x "$src" ]; then
    echo "provision-service-account: required executable not found: $src" >&2
    return 1
  fi
  install -o root -g root -m "$mode" "$src" "$dst"
}

apply_stage() {
  local missing=0
  for pair in "python3=$NIX_PYTHON" "cua-driver=$NIX_CUA" "chrome=$NIX_CHROME" \
              "ffmpeg=$NIX_FFMPEG" "import=$NIX_IMPORT" "Xvfb=$NIX_XVFB" \
              "xfwm4=$XFWM4"; do
    name=${pair%%=*}; src=${pair#*=}
    if [ -z "$src" ] || [ ! -x "$src" ]; then
      echo "provision-service-account: required executable not found: $name ($src)" >&2
      missing=1
    fi
  done
  for pair in $X11_BINS; do
    name=${pair%%=*}; src=${pair#*=}
    if [ -z "$src" ] || [ ! -x "$src" ]; then
      echo "provision-service-account: required executable not found: $name ($src)" >&2
      missing=1
    fi
  done
  if [ "$missing" -ne 0 ]; then
    echo "provision-service-account: refusing to stage with missing tools" >&2
    return 1
  fi
  install -d -o root -g root -m 0755 "$STAGE_DIR" "$STAGE_DIR/bin"
  stage_copy "$NIX_PYTHON" "$STAGE_DIR/bin/python3" 0755
  stage_copy "$NIX_CUA" "$STAGE_DIR/bin/cua-driver" 0755
  stage_copy "$NIX_CHROME" "$STAGE_DIR/bin/chrome" 0755
  stage_copy "$NIX_FFMPEG" "$STAGE_DIR/bin/ffmpeg" 0755
  stage_copy "$NIX_IMPORT" "$STAGE_DIR/bin/import" 0755
  stage_copy "$NIX_XVFB" "$STAGE_DIR/bin/Xvfb" 0755
  stage_copy "$XFWM4" "$STAGE_DIR/bin/xfwm4" 0755
  for pair in $X11_BINS; do
    name=${pair%%=*}; src=${pair#*=}
    stage_copy "$src" "$STAGE_DIR/bin/$name" 0755
  done
  printf '%s\n' "$EXPECTED_STAGE_SHA" > "$STAGE_DIR/manifest.sha256.tmp"
  chown root:root "$STAGE_DIR/manifest.sha256.tmp"
  chmod 0755 "$STAGE_DIR/manifest.sha256.tmp"
  mv -f "$STAGE_DIR/manifest.sha256.tmp" "$STAGE_DIR/manifest.sha256"
}

# Build the Nix flake toolchain and publish it as the shared out-link.  The
# build runs here (root, with daemon access) so the agent never invokes nix.
apply_flake() {
  [ -n "$FLAKE_REF" ] || return 0
  # sudo resets PATH, so locate nix by absolute path as well as via PATH.
  local nix_bin=""
  for cand in "${NIX_BIN:-}" "$(command -v nix 2>/dev/null || true)" \
              /nix/var/nix/profiles/default/bin/nix \
              /run/current-system/sw/bin/nix \
              /nix/var/nix/profiles/per-user/"${SUDO_USER:-$USER}"/profile/bin/nix; do
    if [ -n "$cand" ] && [ -x "$cand" ]; then nix_bin=$cand; break; fi
  done
  if [ -z "$nix_bin" ]; then
    echo "provision-service-account: --flake given but nix was not found" >&2
    echo "  tried PATH, /nix/var/nix/profiles/default/bin/nix and /run/current-system/sw/bin/nix" >&2
    return 1
  fi
  local flake=$FLAKE_REF
  [ -f "$flake" ] || flake="path:${flake}"
  local nix_args=(build "$flake#agent-toolchain" --out-link "$STAGE_DIR/current")
  # Auto-discover the prebuilt driver so a normal checkout does not require
  # the caller to export CUA_DRIVER_INPUT.  Prefer the repo's vendored input;
  # fall back to tools/bin and materialise the tiny path flake around it.
  local cua_tmp=""
  if [ -z "$CUA_DRIVER_INPUT" ]; then
    if [ -f "$DIR/vendor/cua-driver/cua-driver" ]; then
      CUA_DRIVER_INPUT="$DIR/vendor/cua-driver"
    elif [ -e "$DIR/tools/bin/cua-driver" ]; then
      cua_tmp=$(mktemp -d)
      cp -L "$DIR/tools/bin/cua-driver" "$cua_tmp/cua-driver"
      printf '{ outputs = { self }: { outPath = ./.; }; }\n' > "$cua_tmp/flake.nix"
      CUA_DRIVER_INPUT="$cua_tmp"
    fi
  fi
  if [ -n "$CUA_DRIVER_INPUT" ]; then
    if [ ! -f "$CUA_DRIVER_INPUT/cua-driver" ]; then
      echo "provision-service-account: CUA_DRIVER_INPUT=$CUA_DRIVER_INPUT has no cua-driver binary" >&2
      if [ -n "$cua_tmp" ]; then rm -rf "$cua_tmp"; fi
      return 1
    fi
    nix_args+=(--override-input cua-driver "path:$CUA_DRIVER_INPUT")
  fi
  install -d -o root -g root -m 0755 "$STAGE_DIR"
  if "$nix_bin" --extra-experimental-features 'nix-command flakes' \
       "${nix_args[@]}"; then
    local real
    real=$(readlink -f "$STAGE_DIR/current")
    printf '%s\n' "$real" > "$STAGE_DIR/current.lock"
    chown root:root "$STAGE_DIR/current.lock"
    chmod 0644 "$STAGE_DIR/current.lock"
    echo "APPLIED toolchain $real (recorded in $STAGE_DIR/current.lock)"
    if [ -n "$cua_tmp" ]; then rm -rf "$cua_tmp"; fi
    # The llmproxy gateway binary, published next to the toolchain.
    if "$nix_bin" --extra-experimental-features 'nix-command flakes' \
         build "$flake#llmproxy" --out-link "$STAGE_DIR/llmproxy"; then
      local lp
      lp=$(readlink -f "$STAGE_DIR/llmproxy")
      echo "APPLIED llmproxy $lp"
    else
      echo "provision-service-account: nix build failed for $flake#llmproxy" >&2
      return 1
    fi
    # The knowledge service binary and its pg_textsearch PostgreSQL 17, staged
    # for scripts/provision-knowledge.sh (spec/knowledge §2.5).
    local kp
    for kp in agentkb agentkb-postgres; do
      local dest
      dest=$STAGE_DIR/$(if [ "$kp" = agentkb-postgres ]; then echo agentpg; else echo agentkb; fi)
      if "$nix_bin" --extra-experimental-features 'nix-command flakes' \
           build "$flake#$kp" --out-link "$dest"; then
        echo "APPLIED $kp $(readlink -f "$dest")"
      else
        echo "provision-service-account: nix build failed for $flake#$kp" >&2
        return 1
      fi
    done
  else
    echo "provision-service-account: nix build failed for $flake#agent-toolchain" >&2
    if [ -n "$cua_tmp" ]; then rm -rf "$cua_tmp"; fi
    return 1
  fi
}

# Grant the service account traversal only on the controller's private parents,
# never read/list access. The session directories themselves are owned by the
# service account after the controller creates them.
set_traverse_acl() {
  local path=$1
  [ -d "$path" ] || return 0
  if command -v setfacl >/dev/null 2>&1; then
    setfacl -m "u:${SERVICE_USER}:x" "$path"
  fi
}

apply_account() {
  if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --shell "$SHELL_BIN" \
      --comment "agentctl service account" "$SERVICE_USER"
  fi
  local uid gid
  uid=$(getent passwd "$SERVICE_USER" | awk -F: '{print $3}')
  gid=$(getent passwd "$SERVICE_USER" | awk -F: '{print $4}')
  if [ "$uid" -eq 0 ] || [ "$uid" -lt 100 ] || [ "$gid" -eq 0 ]; then
    echo "provision-service-account: refusing privileged/legacy UID or GID for $SERVICE_USER (uid=$uid gid=$gid)" >&2
    exit 1
  fi
  # Explicitly keep the account out of login and privileged groups.
  usermod --shell "$SHELL_BIN" --home /nonexistent "$SERVICE_USER"
  usermod --groups "" "$SERVICE_USER"
  # Password stays locked/empty (shadow ! or *), never set here.
  usermod --expiredate "" "$SERVICE_USER" >/dev/null 2>&1 || true
}

apply_acls() {
  # Parents of the controller workspace: search-only for the service account.
  set_traverse_acl "$(dirname "$DIR")"
  set_traverse_acl "$(dirname "$(dirname "$DIR")")"
  set_traverse_acl "$(dirname "$(dirname "$(dirname "$DIR")")")"
  set_traverse_acl "$(dirname "$(dirname "$(dirname "$(dirname "$DIR")")")")"
  set_traverse_acl "$DIR"
  # The service account needs to read the project source and www files.
  if command -v setfacl >/dev/null 2>&1; then
    setfacl -R -m "u:${SERVICE_USER}:rX" "$DIR/bin" "$DIR/src" "$DIR/www" "$DIR/spec" 2>/dev/null || true
  fi
}

check_account() {
  local fail=0
  if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    echo "MISSING  service account $SERVICE_USER (run --apply with root)"
    return 1
  fi
  local uid gid shell home groups base
  uid=$(getent passwd "$SERVICE_USER" | awk -F: '{print $3}')
  gid=$(getent passwd "$SERVICE_USER" | awk -F: '{print $4}')
  shell=$(getent passwd "$SERVICE_USER" | awk -F: '{print $7}')
  home=$(getent passwd "$SERVICE_USER" | awk -F: '{print $6}')
  groups=$(id -nG "$SERVICE_USER" 2>/dev/null || true)
  echo "OK       service account $SERVICE_USER uid=$uid gid=$gid shell=$shell home=$home groups=[$groups]"
  if [ "$uid" -eq 0 ] || [ "$uid" -lt 100 ] || [ "$gid" -eq 0 ]; then
    echo "DRIFT    $SERVICE_USER has privileged/legacy UID or GID"; fail=1
  fi
  if [ "$shell" != "$SHELL_BIN" ]; then
    echo "DRIFT    shell is $shell (expected $SHELL_BIN)"; fail=1
  fi
  if [ "$home" != "/nonexistent" ]; then
    echo "DRIFT    home is $home (expected /nonexistent)"; fail=1
  fi
  base=${groups%% *}
  if [ "$base" != "$SERVICE_USER" ] || [[ " $groups " == *" sudo "* ]] || [[ " $groups " == *" admin "* ]]; then
    echo "DRIFT    supplementary groups are [$groups] (expected only $SERVICE_USER)"; fail=1
  fi
  return $fail
}

check_stage() {
  local fail=0
  if [ ! -d "$STAGE_DIR/bin" ]; then
    echo "MISSING  staging directory $STAGE_DIR/bin (run --apply with root)"
    return 1
  fi
  if [ ! -f "$STAGE_DIR/manifest.sha256" ] || [ "$(cat "$STAGE_DIR/manifest.sha256" 2>/dev/null)" != "$EXPECTED_STAGE_SHA" ]; then
    echo "DRIFT    staging manifest does not match current Nix tool paths (re-run --apply)"
    fail=1
  else
    echo "OK       staging manifest matches current Nix tool paths"
  fi
  local bad=0
  while IFS= read -r -d '' p; do
    local owner mode
    owner=$(stat -c '%U:%G' "$p")
    mode=$(stat -c '%a' "$p")
    if [ "$owner" != "root:root" ] || [ "$mode" != "755" ]; then
      echo "DRIFT    $p is $owner mode $mode (expected root:root 755)"; bad=1
    fi
  done < <(find "$STAGE_DIR" -type f -print0)
  if [ "$bad" -eq 0 ]; then
    echo "OK       all staging files are root:root 755 (no setuid)"
  else
    fail=1
  fi
  for b in python3 cua-driver chrome ffmpeg import Xvfb xfwm4 mcookie xauth xdpyinfo xprop; do
    [ -x "$STAGE_DIR/bin/$b" ] || { echo "MISSING  $STAGE_DIR/bin/$b"; fail=1; }
  done
  return $fail
}

check_acls() {
  if ! command -v getfacl >/dev/null 2>&1; then
    echo "MISSING  getfacl (cannot verify ACLs)"
    return 1
  fi
  local path fail=0
  for path in "$(dirname "$DIR")" "$(dirname "$(dirname "$DIR")")" \
              "$(dirname "$(dirname "$(dirname "$DIR")")")" "$(dirname "$(dirname "$(dirname "$(dirname "$DIR")")")")" "$DIR"; do
    [ -d "$path" ] || continue
    if getfacl -p "$path" 2>/dev/null | grep -Eq "^user:${SERVICE_USER}:[-x]*x$"; then
      echo "OK       $path has traverse ACL for $SERVICE_USER"
    else
      echo "MISSING  traverse ACL for $SERVICE_USER on $path"; fail=1
    fi
  done
  return $fail
}

check_runtime_perms() {
  if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    echo "MISSING  service-account runtime permissions (account not created)"
    return 1
  fi
  local fail=0
  if [ -d "$DIR/runtime" ]; then
    local owner mode
    owner=$(stat -c '%U:%G' "$DIR/runtime")
    mode=$(stat -c '%a' "$DIR/runtime")
    if [ "$owner" != "root:${SERVICE_USER}" ] || [ "$mode" != "750" ]; then
      echo "DRIFT    $DIR/runtime is $owner mode $mode (expected root:${SERVICE_USER} 750)"
      fail=1
    else
      echo "OK       $DIR/runtime is root:${SERVICE_USER} 750"
    fi
  fi
  if [ -d "$DIR/runtime/sessions" ]; then
    local owner mode
    owner=$(stat -c '%U:%G' "$DIR/runtime/sessions")
    mode=$(stat -c '%a' "$DIR/runtime/sessions")
    if [ "$owner" != "root:${SERVICE_USER}" ] || [ "$mode" != "750" ]; then
      echo "DRIFT    $DIR/runtime/sessions is $owner mode $mode (expected root:${SERVICE_USER} 750)"
      fail=1
    else
      echo "OK       $DIR/runtime/sessions is root:${SERVICE_USER} 750"
    fi
  fi
  return $fail
}

case "$ACTION" in
  apply)
    apply_account
    apply_stage
    apply_flake
    apply_acls
    install -d -m 0750 "$DIR/runtime" "$DIR/runtime/sessions"
    chmod 0750 "$DIR/runtime" "$DIR/runtime/sessions"
    chown "root:${SERVICE_USER}" "$DIR/runtime" "$DIR/runtime/sessions" 2>/dev/null || true
    echo "APPLIED service account $SERVICE_USER and staging $STAGE_DIR"
    echo "Controller: sudo ./bin/agentctl create --service-account $SERVICE_USER ...; sudo ./bin/agentctl start"
    ;;
  check)
    fail=0
    check_account || fail=1
    check_stage || fail=1
    check_acls || fail=1
    check_runtime_perms || fail=1
    if [ "$fail" -ne 0 ]; then
      echo "NEEDS_ROOT: run 'sudo $0 --apply --user $SERVICE_USER --controller-user $CONTROLLER_USER' once"
      exit 1
    fi
    echo "OK       service account $SERVICE_USER is ready"
    ;;
  uninstall)
    # Stop/remove the staging tree and ACLs; remove the account only if it is not
    # the human's login account.
    if id "$SERVICE_USER" >/dev/null 2>&1; then
      if [ "$SERVICE_USER" = "$CONTROLLER_USER" ]; then
        echo "provision-service-account: refusing to delete controller user $CONTROLLER_USER" >&2
        exit 1
      fi
      userdel "$SERVICE_USER" || true
    fi
    rm -rf -- "$STAGE_DIR"
    chown "${CONTROLLER_USER}:${CONTROLLER_USER}" "$DIR/runtime" "$DIR/runtime/sessions" 2>/dev/null || true
    chmod 0775 "$DIR/runtime" "$DIR/runtime/sessions" 2>/dev/null || true
    if command -v setfacl >/dev/null 2>&1; then
      for path in "$(dirname "$DIR")" "$(dirname "$(dirname "$DIR")")" \
                  "$(dirname "$(dirname "$(dirname "$DIR")")")" "$(dirname "$(dirname "$(dirname "$(dirname "$DIR")")")")" "$DIR"; do
        [ -d "$path" ] || continue
        setfacl -x "u:${SERVICE_USER}" "$path" 2>/dev/null || true
      done
      setfacl -R -x "u:${SERVICE_USER}" "$DIR/bin" "$DIR/src" "$DIR/www" "$DIR/spec" 2>/dev/null || true
    fi
    echo "UNINSTALLED service account $SERVICE_USER and staging $STAGE_DIR"
    ;;
  run-demo)
    # Convenience: provision once, then run the full hardened demo as root.
    # Every child is explicitly dropped to $SERVICE_USER by agentctl/setpriv.
    apply_account
    apply_stage
    apply_flake
    apply_acls
    install -d -m 0750 "$DIR/runtime" "$DIR/runtime/sessions"
    chmod 0750 "$DIR/runtime" "$DIR/runtime/sessions"
    chown "root:${SERVICE_USER}" "$DIR/runtime" "$DIR/runtime/sessions" 2>/dev/null || true
    echo "APPLIED service account $SERVICE_USER and staging $STAGE_DIR"
    "$DIR/bin/agentctl" service-account-check --account "$SERVICE_USER"
    "$DIR/bin/agentctl" create --service-account "$SERVICE_USER" \
      --display "${AGENT_DISPLAY:-98}" --cdp-port "${AGENT_CDP_PORT:-9225}" \
      --http-port "${AGENT_HTTP_PORT:-18765}" --force
    "$DIR/bin/agentctl" start
    "$DIR/bin/agentctl" status
    "$DIR/bin/agentctl" demo --out "${AGENT_DEMO_OUT:-$DIR/evidence/demo-service-account}"
    "$DIR/bin/agentctl" stop
    ;;
esac
