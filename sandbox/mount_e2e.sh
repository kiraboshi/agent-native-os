#!/usr/bin/env bash
# End-to-end workspace-mount test for both isolation backends.
#
#   unkernel: N wasm kernels (inline and worker mode) mount a read-only and a
#             read-write workspace over 9p and prove read/read-only/write.
#   qemu:     a minimal Linux under QEMU (TCG) mounts the same two workspaces
#             with -virtfs (9p) and proves read/read-only/write.
#
# usage: mount_e2e.sh --unkernel-mux BIN --distro ALPINE_EROFS \
#                     --qemu-image ALPINE_ISO [--count N] [--work DIR]
#
# Requires: node (in BIN's shebang), python3, 7z, qemu-system-x86_64 (QEMU env).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# When this script is copied into the Nix store on its own, the sibling
# qemu_mount_test.sh is not next to it; the wrapper exports SANDBOX_SCRIPT_DIR.
SANDBOX_SCRIPT_DIR=${SANDBOX_SCRIPT_DIR:-$HERE}
MUX=""; DISTRO=""; ISO=""; COUNT=2; WORK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --unkernel-mux) MUX=$2; shift 2 ;;
    --distro) DISTRO=$2; shift 2 ;;
    --qemu-image) ISO=$2; shift 2 ;;
    --count) COUNT=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 2 ;;
  esac
done
[ -n "$MUX" ] && [ -n "$DISTRO" ] && [ -n "$ISO" ] || {
  echo "usage: $0 --unkernel-mux BIN --distro EROFS --qemu-image ISO [--count N] [--work DIR]" >&2; exit 2; }
WORK=${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/mount-e2e.XXXXXX")}
mkdir -p "$WORK/ro" "$WORK/rw"
STAMP=$(date +%s)
echo "hello-ro $STAMP" > "$WORK/ro/marker.txt"
echo "hello-rw $STAMP" > "$WORK/rw/marker.txt"

# A nested workspace path with spaces: both the host directory and the guest
# mount point contain spaces and more than one level.
mkdir -p "$WORK/host with space/nested workspace" "$WORK/rw/nested workspace"
echo "hello-nested $STAMP" > "$WORK/host with space/nested workspace/marker.txt"
echo "hello-nested-rw $STAMP" > "$WORK/rw/nested workspace/marker.txt"

python3 - "$WORK" "$COUNT" <<'PY'
import json, sys, pathlib
w = pathlib.Path(sys.argv[1])
base = {"tier": "wasm", "memory_mb": 512, "cpus": 1, "network": {"mode": "none"},
        "mounts": [
            {"host": str(w / "ro"), "guest": "/mnt/ro", "mode": "ro"},
            {"host": str(w / "rw"), "guest": "/mnt/rw"},
            {"host": str(w / "host with space" / "nested workspace"),
             "guest": "/mnt/with space/nested workspace", "mode": "rw"},
        ]}
(w / "unkernel.json").write_text(json.dumps({**base, "name": "e2e-unkernel", "kind": "unkernel"}, indent=2))
(w / "qemu.json").write_text(json.dumps({**base, "name": "e2e-qemu", "kind": "qemu", "tier": "vm"}, indent=2))
PY

echo "=== qemu disk quota (8 MiB) ==="
"$SANDBOX_SCRIPT_DIR/qemu_mount_test.sh" --config "$WORK/qemu.json" --image "$ISO" \
  --work "$WORK/qemu-disk" --disk-quota 8 | tee "$WORK/qemu-disk.txt" \
  | grep -E "^== |mkfs-rc|mount-rc|small-rc|big-rc|/mnt/disk" || true
grep -q "mkfs-rc=0" "$WORK/qemu-disk.txt"
grep -q "mount-rc=0" "$WORK/qemu-disk.txt"
grep -q "small-rc=0" "$WORK/qemu-disk.txt"
grep -q "big-rc=1" "$WORK/qemu-disk.txt"
grep -q "== disk quota 8M ==" "$WORK/qemu-disk.txt"

echo "=== unkernel (inline, $COUNT kernels) ==="
"$MUX" --distro "$DISTRO" --config "$WORK/unkernel.json" --count "$COUNT" --json > "$WORK/unkernel-inline.json"
python3 - "$WORK/unkernel-inline.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(f"ok={d['ok']} kernels={len(d['kernels'])} boot={d['bootMs']}ms exec={d['execMs']}ms rss={d['rssMiB']}MiB")
for m in d.get("mounts", []):
    print(f"  {m['guest']} ({m['mode']}): readable={m['readable']} writeAccepted={m['writeAccepted']}")
sys.exit(0 if d["ok"] else 1)
PY

echo "=== unkernel (worker, 1 kernel) ==="
"$MUX" --distro "$DISTRO" --config "$WORK/unkernel.json" --count 1 --workers --json > "$WORK/unkernel-worker.json"
python3 - "$WORK/unkernel-worker.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(f"ok={d['ok']} transport={d['transport']} boot={d['bootMs']}ms exec={d['execMs']}ms rss={d['rssMiB']}MiB")
for m in d.get("mounts", []):
    print(f"  {m['guest']} ({m['mode']}): readable={m['readable']} writeAccepted={m['writeAccepted']}")
sys.exit(0 if d["ok"] else 1)
PY

echo "=== qemu (9p, TCG) ==="
"$SANDBOX_SCRIPT_DIR/qemu_mount_test.sh" --config "$WORK/qemu.json" --image "$ISO" --work "$WORK/qemu" \
  | tee "$WORK/qemu-mounts.txt" | grep -E "^== |mount-rc|read-rc|write-rc|^hello-|Read-only|done" || true
grep -q "write 0" "$WORK/qemu-mounts.txt" && grep -q "Read-only file system" "$WORK/qemu-mounts.txt"
grep -q "write-rc=0" "$WORK/qemu-mounts.txt"
grep -q "== mount 2" "$WORK/qemu-mounts.txt"
grep -q "hello-nested" "$WORK/qemu-mounts.txt"

echo "=== egress policy (control-layer nft rules in a userns netns) ==="
python3 - "$WORK" "$HERE" <<'PY'
import subprocess, sys, pathlib
work = pathlib.Path(sys.argv[1]); here = pathlib.Path(sys.argv[2])
# In the Nix wrapper the script is copied into the store; the sibling
# sandbox/ dir is exported as SANDBOX_SCRIPT_DIR.
import os
sys.path.insert(0, os.environ.get("SANDBOX_SCRIPT_DIR", str(here)))
import config
cfg = config.SandboxConfig(kind="display", tier="same-uid",
                           network=config.Network("isolated"))
cfg.validate()
(work / "egress.nft").write_text(config.egress_nft_script(cfg))
inner = r"""
import socket, threading
srv=socket.socket(); srv.bind(("127.0.0.1",0)); srv.listen(1); port=srv.getsockname()[1]
t=threading.Thread(target=lambda: srv.accept(), daemon=True); t.start()
c=socket.socket(); c.settimeout(1)
try:
    c.connect(("127.0.0.1",port)); print("loopback-connect-ok")
except Exception as e:
    print("loopback-blocked", type(e).__name__); raise SystemExit(1)
s=socket.socket(); s.settimeout(1)
try:
    s.connect(("1.1.1.1",80)); print("egress-open"); raise SystemExit(1)
except OSError:
    print("egress-blocked")
"""
(work / "egress_check.py").write_text(inner)
test = (
    "ip link set lo up; "
    f"nft -f {work/'egress.nft'} || exit 7; "
    'nft list chain inet agentos_egress out | grep -q "policy drop" || exit 8; '
    'nft list chain inet agentos_egress out | grep -q "127.0.0.0/8" || exit 9; '
    f"python3 {work/'egress_check.py'}"
)
r = subprocess.run(["unshare", "-rn", "sh", "-c", test], capture_output=True, text=True)
print(r.stdout.strip())
if r.returncode != 0:
    print(r.stderr.strip(), file=sys.stderr)
    raise SystemExit(r.returncode)
PY
echo "EGRESS POLICY OK"

echo "=== host filesystem after guests ==="
RO_UNCHANGED=$([ "$(cat "$WORK/ro/marker.txt")" = "hello-ro $STAMP" ] && [ ! -e "$WORK/ro/from-guest.txt" ] && echo yes || echo no)
RW_WRITTEN=$([ -f "$WORK/rw/from-guest.txt" ] && echo yes || echo no)
NESTED_WRITTEN=$([ -f "$WORK/host with space/nested workspace/from-guest.txt" ] && echo yes || echo no)
echo "ro-workspace-unchanged=$RO_UNCHANGED rw-workspace-written-by-guest=$RW_WRITTEN nested-workspace-written-by-guest=$NESTED_WRITTEN"
[ "$RO_UNCHANGED" = yes ] && [ "$RW_WRITTEN" = yes ] && [ "$NESTED_WRITTEN" = yes ]
echo "MOUNT E2E OK ($WORK)"
