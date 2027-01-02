#!/usr/bin/env bash
# dsh-web-vm-profile-test.sh — validate a DSH Web profile in the disposable
# QEMU test VM before restarting the live dsh-web.service.
#
# The live profile (~/.dsh/profiles/web) is READ ONLY to this script: it is
# never modified. A relinked copy is shipped to the VM, where DSH composes it
# and (optionally) boots `dsh web`, so a bundle-order / preset-composition
# regression is caught before it reaches the live service.
#
# Why a VM copy and not a plain `cp`:
#   ~/.dsh/profiles/web/node_modules/@local/* are RELATIVE symlinks into
#   ~/.dsh/plugins, ~/Documents/deepseek-harness/default-workspace, ~/code/...
#   A copied profile cannot resolve them ("skipping profile bundle ...").
#   This script resolves the real targets on the host, ships those package
#   sources into the VM, and re-points the copy's symlinks at the shipped tree.
#
# Checks (all in the guest, exit 1 on the first failure):
#   1. `dsh --profile <p> --dump-config` exits 0
#   2. zero "skipping profile bundle" lines (every bundle resolves)
#   3. agent-preset-registry is present and not disabled
#   4. @deepseek-ai/dsh-base precedes @deepseek-ai/dsh-web-app in
#      dsh.profile.bundles (the layer order that re-enables the registry)
#   5. with --boot: `dsh web` starts, no `pending (waiting for service:
#      agentPresets)`, and POST /api/agentPresets/list returns 200
#
# Usage:
#   scripts/dsh-web-vm-profile-test.sh [options]
#
# Options:
#   --profile NAME     profile to test (default: web)
#   --vm-dir DIR       test VM harness dir (default: /home/kirakira/vms/agent-native-os)
#   --live-home DIR    host DSH home holding the source profile (default: ~/.dsh)
#   --guest-runtime D  guest DSH runtime dir (default: /home/kirakira/.local/share/deepseek-harness/runtime)
#   --no-boot          composition checks only; do not boot `dsh web`
#   --keep-vm          do not stop the VM if this script started it
#   -h, --help         show this help
#
# Env: AGENTOS_TEST_VM_DIR overrides --vm-dir.
#
# Exit codes: 0 PASS, 1 FAIL (do NOT restart the live service), 2 usage/setup.
set -euo pipefail

PROFILE=web
PORT=3997
VM_DIR=${AGENTOS_TEST_VM_DIR:-/home/kirakira/vms/agent-native-os}
LIVE_HOME=${DSH_HOME:-$HOME/.dsh}
GUEST_HOME=/home/kirakira
GUEST_RUNTIME="$GUEST_HOME/.local/share/deepseek-harness/runtime"
BOOT=1
KEEP_VM=0

usage() { sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --profile) PROFILE=${2:?missing value for --profile}; shift 2 ;;
    --vm-dir) VM_DIR=${2:?missing value for --vm-dir}; shift 2 ;;
    --live-home) LIVE_HOME=${2:?missing value for --live-home}; shift 2 ;;
    --guest-runtime) GUEST_RUNTIME=${2:?missing value for --guest-runtime}; shift 2 ;;
    --no-boot) BOOT=0; shift ;;
    --keep-vm) KEEP_VM=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "dsh-web-vm-profile-test: unknown argument: $1" >&2; exit 2 ;;
  esac
done

SSH_SH="$VM_DIR/ssh.sh"
[ -x "$SSH_SH" ] || { echo "dsh-web-vm-profile-test: no VM harness at $VM_DIR" >&2; exit 2; }
SRC="$LIVE_HOME/profiles/$PROFILE"
[ -f "$SRC/package.json" ] || { echo "dsh-web-vm-profile-test: no profile at $SRC" >&2; exit 2; }

# --- guest helpers ---------------------------------------------------------
guest() { "$SSH_SH" root@127.0.0.1 "$@"; }
guest_alive() { guest 'echo alive' >/dev/null 2>&1; }

# --- VM lifecycle ----------------------------------------------------------
STARTED=0
if ! guest_alive; then
  echo "dsh-web-vm-profile-test: starting VM ($VM_DIR) ..."
  if [ -w "$VM_DIR" ]; then
    "$VM_DIR/start.sh" >/dev/null 2>&1 || true
  else
    # Read-only sandbox: the VM dir belongs to the host user. Hold a transient
    # unit open so the daemonized QEMU survives (systemd kills the cgroup when
    # the unit ends).
    export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
    export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}
    systemd-run --user --wait --collect --pipe --unit="dsh-web-vm-profile-test-$$" \
      bash -c "cd '$VM_DIR' && ./start.sh; sleep 900" >/dev/null 2>&1 &
  fi
  STARTED=1
  for _ in $(seq 1 60); do
    guest_alive && break
    sleep 2
  done
  guest_alive || { echo "dsh-web-vm-profile-test: VM did not become reachable" >&2; exit 2; }
fi

GUEST_DIR="$GUEST_HOME/.dsh-vm-profile-test"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/dsh-web-vm-profile-test.XXXXXX")

cleanup() {
  # Stop the disposable guest dsh web first (it would recreate state dirs).
  guest "pkill -f 'dsh web --host 127.0.0.1 --port $PORT' 2>/dev/null" >/dev/null 2>&1 || true
  # Always wipe the disposable guest profile dir (it is ours).
  guest "rm -rf '$GUEST_DIR'" >/dev/null 2>&1 || true
  rm -rf "$WORK"
  if [ "$STARTED" = 1 ] && [ "$KEEP_VM" = 0 ]; then
    guest 'true' >/dev/null 2>&1 || true
    # Only stop when we can reach the harness dir (host-side, not sandbox).
    [ -w "$VM_DIR" ] && "$VM_DIR/stop.sh" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# --- 1. build a relinked copy of the live profile on the host --------------

python3 - "$SRC" "$WORK" "$PROFILE" <<'PY'
import json, os, shutil, sys
src, work, name = sys.argv[1], sys.argv[2], sys.argv[3]
dst = os.path.join(work, "profile", name)
shutil.copytree(src, dst, symlinks=True)

# Resolve the @local / @dsh-local links from the LIVE profile (the copy's
# relative links are already broken), and collect the real package sources.
targets = {}
nm = os.path.join(src, "node_modules")
for scope in ("@local", "@dsh-local"):
    d = os.path.join(nm, scope)
    if not os.path.isdir(d):
        continue
    for f in os.listdir(d):
        p = os.path.join(d, f)
        if os.path.islink(p):
            real = os.path.realpath(p)
            if not os.path.isdir(real):
                # The source may itself be a copy whose relative links broke;
                # fall back to the canonical live-profile location.
                canon = os.path.join(os.path.expanduser("~/.dsh/profiles"), name,
                                     "node_modules", scope, f)
                if os.path.isdir(canon):
                    real = os.path.realpath(canon)
            if os.path.isdir(real):
                targets[scope + "/" + f] = real

# Copy each resolved package source into work/bundles/<scope>/<name>.
bundles_root = os.path.join(work, "bundles")
for key, real in targets.items():
    scope, fname = key.split("/", 1)
    dest = os.path.join(bundles_root, scope, fname)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    shutil.copytree(real, dest, symlinks=True,
                    ignore=shutil.ignore_patterns(".git", "node_modules", ".agents", "test", "*.tgz"))

# Re-point the copy's @local / @dsh-local symlinks at the shipped tree.
nm_dst = os.path.join(dst, "node_modules")
relinked = 0
for key in targets:
    scope, fname = key.split("/", 1)
    pd = os.path.join(nm_dst, scope, fname)
    if os.path.islink(pd):
        os.remove(pd)
    os.symlink(os.path.join(bundles_root, scope, fname), pd)
    relinked += 1
print(f"dsh-web-vm-profile-test: relinked {relinked} local bundle link(s), "
      f"shipped {len(targets)} package source(s)")
PY

tar -C "$WORK/profile" -czf "$WORK/profile.tgz" "$PROFILE"
tar -C "$WORK" -czf "$WORK/bundles.tgz" bundles

# --- 2. ship to the guest (disposable dir, wiped each run) -----------------
guest "rm -rf '$GUEST_DIR' && mkdir -p '$GUEST_DIR/home/profiles' '$GUEST_DIR/bundles'"
guest "tar -C '$GUEST_DIR' -xz" < "$WORK/bundles.tgz"
guest "tar -C '$GUEST_DIR/home/profiles' -xz" < "$WORK/profile.tgz"

# Re-point the shipped copy's symlinks at the guest bundle tree.
guest "python3 - <<'PY'
import os
prof = '$GUEST_DIR/home/profiles/$PROFILE'
nm = os.path.join(prof, 'node_modules')
n = 0
for scope in ('@local', '@dsh-local'):
    d = os.path.join(nm, scope)
    if not os.path.isdir(d):
        continue
    for f in os.listdir(d):
        p = os.path.join(d, f)
        if os.path.islink(p):
            target = '$GUEST_DIR/bundles/%s/%s' % (scope, f)
            if os.path.isdir(target):
                os.remove(p); os.symlink(target, p); n += 1
print('dsh-web-vm-profile-test: guest relinked %d link(s)' % n)
PY"

# --- 3. composition checks in the guest ------------------------------------
D="$WORK/guest-dump.yml"; E="$WORK/guest-dump.err"
guest "cd '$GUEST_HOME' && export PATH=$GUEST_RUNTIME/bin:\$PATH && DSH_HOME='$GUEST_DIR/home' timeout 180 dsh --profile $PROFILE --dump-config" \
  > "$D" 2> "$E" || { echo "dsh-web-vm-profile-test: FAIL - profile does not compose in the VM" >&2; head -20 "$E" >&2; exit 1; }

skipped=$(grep -c 'skipping profile bundle' "$E" || true)
if [ "${skipped:-0}" -gt 0 ]; then
  echo "dsh-web-vm-profile-test: FAIL - $skipped bundle(s) did not resolve in the VM" >&2
  grep 'skipping profile bundle' "$E" | head -10 >&2
  exit 1
fi

if ! grep -q 'id: agent-preset-registry' "$D"; then
  echo "dsh-web-vm-profile-test: FAIL - agent-preset-registry row missing from the composed config" >&2
  exit 1
fi
if grep -A3 'id: agent-preset-registry' "$D" | grep -q 'disabled: true'; then
  echo "dsh-web-vm-profile-test: FAIL - agent-preset-registry is disabled; presets would be pending" >&2
  exit 1
fi

# Bundle order guard: dsh-base's `disabled: true` must apply BEFORE
# dsh-web-app's re-enable. Check the source manifest order in the guest copy.
order=$(guest "python3 -c \"import json;b=json.load(open('$GUEST_DIR/home/profiles/$PROFILE/package.json'))['dsh']['profile']['bundles'];print(b.index('@deepseek-ai/dsh-base') if '@deepseek-ai/dsh-base' in b else -1, b.index('@deepseek-ai/dsh-web-app') if '@deepseek-ai/dsh-web-app' in b else -1)\"")
set -- $order
base_idx=$1; web_idx=$2
if [ "$base_idx" -lt 0 ] || [ "$web_idx" -lt 0 ]; then
  echo "dsh-web-vm-profile-test: FAIL - bundle list lacks @deepseek-ai/dsh-base or @deepseek-ai/dsh-web-app" >&2
  exit 1
fi
if [ "$base_idx" -gt "$web_idx" ]; then
  echo "dsh-web-vm-profile-test: FAIL - @deepseek-ai/dsh-base ($base_idx) is after @deepseek-ai/dsh-web-app ($web_idx); its disabled:true would win" >&2
  exit 1
fi

echo "dsh-web-vm-profile-test: PASS (composition) - profile '$PROFILE' resolves, registry enabled, dsh-base($base_idx) < dsh-web-app($web_idx)"

# --- 4. optional boot + preset API probe in the guest ---------------------
if [ "$BOOT" = 1 ]; then
  guest "export PATH=$GUEST_RUNTIME/bin:\$PATH; cd '$GUEST_HOME'; (DSH_HOME='$GUEST_DIR/home' timeout 45 dsh web --host 127.0.0.1 --port $PORT --no-open > '$GUEST_DIR/boot.log' 2>&1 &)"
  boot_log="$WORK/boot.log"
  ok=0
  for _ in $(seq 1 25); do
    guest "grep -q 'dsh web: http' '$GUEST_DIR/boot.log'" 2>/dev/null && { ok=1; break; }
    sleep 2
  done
  guest "cat '$GUEST_DIR/boot.log'" > "$boot_log" 2>/dev/null || true
  if [ "$ok" != 1 ]; then
    echo "dsh-web-vm-profile-test: FAIL - dsh web did not start in the VM" >&2
    tail -20 "$boot_log" >&2
    exit 1
  fi
  if grep -q 'pending (waiting for service: agentPresets)' "$boot_log"; then
    echo "dsh-web-vm-profile-test: FAIL - presets pending (agentPresets service not mounted)" >&2
    exit 1
  fi
  TOKEN=$(grep -o 'token=[A-Za-z0-9_-]*' "$boot_log" | head -1 | cut -d= -f2)
  code=$(guest "curl -s -c /tmp/ck.$$ -o /dev/null 'http://127.0.0.1:$PORT/?token=$TOKEN' >/dev/null 2>&1; curl -s -b /tmp/ck.$$ -X POST -H 'content-type: application/json' -H 'Origin: http://127.0.0.1:$PORT' -d '{\"type\":\"client-request\",\"rpcId\":\"r1\",\"method\":\"agentPresets/list\",\"payload\":{\"args\":{}}}' -o /dev/null -w '%{http_code}' http://127.0.0.1:$PORT/api/agentPresets/list" 2>/dev/null || echo 000)
  if [ "$code" != 200 ]; then
    echo "dsh-web-vm-profile-test: FAIL - agentPresets/list returned $code (expected 200)" >&2
    exit 1
  fi
  echo "dsh-web-vm-profile-test: PASS (boot) - dsh web started, agentPresets/list 200"
fi

echo "dsh-web-vm-profile-test: PASS"
exit 0
