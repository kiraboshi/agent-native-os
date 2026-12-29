#!/usr/bin/env bash
# QEMU workspace-mount harness: boot a minimal Linux under QEMU (TCG, no KVM
# needed) with a 9p share for each configured mount, mount them in the guest,
# prove read-only mounts refuse writes and read-write mounts land on the host.
#
# usage: qemu_mount_test.sh --config CFG --image IMAGE [--work DIR]
#   CFG   sandbox config (kind=qemu) — its `mounts` drive the shares
#   IMAGE Alpine virt ISO (kernel + initramfs + modloop)
#   WORK  scratch dir for logs and the custom initramfs
#
# The guest is a tiny initramfs that loads the 9p modules and runs the
# mount commands from `config.py qemu-mounts`; no userland or SSH is needed.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
CFG=""; IMAGE=""; WORK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --config) CFG=$2; shift 2 ;;
    --image) IMAGE=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 2 ;;
  esac
done
[ -n "$CFG" ] && [ -n "$IMAGE" ] || { echo "usage: $0 --config CFG --image IMAGE [--work DIR]" >&2; exit 2; }
QEMU=${QEMU:-/home/kirakira/vms/agent-native-os/nix/qemu/bin/qemu-system-x86_64}
[ -x "$QEMU" ] || QEMU=$(command -v qemu-system-x86_64 || true)
[ -x "$QEMU" ] || { echo "qemu-system-x86_64 not found" >&2; exit 1; }
WORK=${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/qemu-mount.XXXXXX")}
mkdir -p "$WORK"
LOGS="$WORK/logs"; mkdir -p "$LOGS"

ISO_DIR="$WORK/iso"; mkdir -p "$ISO_DIR"
if [ ! -f "$ISO_DIR/boot/vmlinuz-virt" ]; then
  7z x -y -o"$ISO_DIR" "$IMAGE" >/dev/null
fi
INITRD_DIR="$WORK/initrd"; rm -rf "$INITRD_DIR"; mkdir -p "$INITRD_DIR"
(cd "$INITRD_DIR" && zcat "$ISO_DIR/boot/initramfs-virt" | cpio -id 2>/dev/null)
MODLOOP_DIR="$WORK/modloop"
if [ ! -d "$MODLOOP_DIR/modules" ]; then mkdir -p "$MODLOOP_DIR"; 7z x -y -o"$MODLOOP_DIR" "$ISO_DIR/boot/modloop-virt" >/dev/null; fi
KV=$(ls "$INITRD_DIR/lib/modules" | head -1)
MDIR="$MODLOOP_DIR/modules/$KV/kernel"
for m in fs/netfs/netfs.ko net/9p/9pnet.ko net/9p/9pnet_virtio.ko fs/9p/9p.ko; do
  install -D "$MDIR/$m" "$INITRD_DIR/lib/modules/$KV/kernel/$m"
done
for a in mount umount ls cat echo sleep poweroff mkdir insmod sh grep; do
  [ -e "$INITRD_DIR/bin/$a" ] || ln -sf busybox "$INITRD_DIR/bin/$a"
done

# 9p share for each mount: tag from qemu_tag(), path from the config
python3 - "$CFG" "$WORK/virtfs.args" "$HERE" <<'PY'
import sys, pathlib
sys.path.insert(0, sys.argv[3])
import config as c
cfg = c.SandboxConfig.from_file(sys.argv[1])
args = []
for m in cfg.mounts:
    args += ["-virtfs", f"local,path={m.host},mount_tag={c.qemu_tag(m)},security_model=none"
             + (",readonly=on" if m.mode == "ro" else "")]
pathlib.Path(sys.argv[2]).write_text("\0".join(args))
PY
mapfile -d '' -t VIRTFS_ARGS < "$WORK/virtfs.args"

cat > "$INITRD_DIR/init-mount" <<EOF
#!/bin/sh
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sys /sys 2>/dev/null
mount -t devtmpfs dev /dev 2>/dev/null
M=/lib/modules/$KV
for m in fs/netfs/netfs.ko net/9p/9pnet.ko net/9p/9pnet_virtio.ko fs/9p/9p.ko; do insmod \$M/kernel/\$m 2>/dev/null; done
EOF
python3 - "$CFG" "$HERE" >> "$INITRD_DIR/init-mount" <<'PY'
import sys, pathlib
sys.path.insert(0, sys.argv[2])
import config as c
cfg = c.SandboxConfig.from_file(sys.argv[1])
from shlex import quote as q
for i, cmd in enumerate(c.qemu_mount_commands(cfg)):
    tag = c.qemu_tag(cfg.mounts[i])
    guest = q(cfg.mounts[i].guest)
    print(f'echo "== mount {i} {tag} =="')
    print(cmd + '; echo "mount-rc=$?"')
    print(f'cat /proc/mounts | grep {tag} || true')
    print(f'echo "== ls {i} =="; ls -la {guest}; echo "ls-rc=$?"')
    print(f'echo "== read {i} =="; cat {guest}/marker.txt; echo "read-rc=$?"')
    print(f'echo "== write {i} =="; echo "guest-wrote-{i}" > {guest}/from-guest.txt; echo "write-rc=$?"')
print('echo "== done =="')
print('sleep 2; poweroff -f')
PY
chmod +x "$INITRD_DIR/init-mount"
(cd "$INITRD_DIR" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9 > "$WORK/initramfs.cpio.gz")

echo "$LOGS" > "$WORK/logdir"
timeout 90 "$QEMU" -machine q35 -accel tcg -cpu max -m 512 \
  -kernel "$ISO_DIR/boot/vmlinuz-virt" -initrd "$WORK/initramfs.cpio.gz" \
  -append "console=ttyS0 rdinit=/init-mount" \
  "${VIRTFS_ARGS[@]}" -display none \
  -serial "file:$LOGS/serial.log" -no-reboot >/dev/null 2>&1 || true
sed -n '/== mount 0/,$p' "$LOGS/serial.log" | sed 's/\x1b\[[0-9;]*m//g' | head -80
