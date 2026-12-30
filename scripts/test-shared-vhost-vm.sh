#!/usr/bin/env bash
# test-shared-vhost-vm.sh — run the shared-vhost tests against the QEMU test VM.
#
# Usage:
#   scripts/test-shared-vhost-vm.sh [--keep-running] [--vm-dir DIR]
#
# The QEMU test VM is a shared host resource; this script starts it (restoring
# the `nix-install` snapshot, which includes prosody/bubblewrap/nftables) if it
# is not already running, runs the VM-backed test classes
# (SharedVhostVmTests, Tier2VmTests, SharedVhostQuotaVmTests), and stops the
# VM again unless it was already running or --keep-running is given.
#
# Env: AGENTOS_TEST_VM_DIR (default /home/kirakira/vms/agent-native-os)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VM_DIR=${AGENTOS_TEST_VM_DIR:-/home/kirakira/vms/agent-native-os}
KEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --keep-running) KEEP=1; shift ;;
    --vm-dir) VM_DIR=${2:?missing value for --vm-dir}; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "test-shared-vhost-vm: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -x "$VM_DIR/ssh.sh" ] || { echo "test-shared-vhost-vm: no VM harness at $VM_DIR" >&2; exit 2; }

STARTED=0
if ! "$VM_DIR/ssh.sh" kirakira@127.0.0.1 'echo alive' >/dev/null 2>&1; then
  echo "starting VM ($VM_DIR) ..."
  "$VM_DIR/reset.sh" nix-install >/dev/null
  STARTED=1
  for _ in $(seq 1 30); do
    "$VM_DIR/ssh.sh" kirakira@127.0.0.1 'echo alive' >/dev/null 2>&1 && break
    sleep 2
  done
fi

RC=0
AGENTOS_TEST_VM_DIR="$VM_DIR" python3 -m unittest \
  src.test_agentctl_cell.SharedVhostVmTests \
  src.test_agentctl_cell.Tier2VmTests \
  src.test_agentctl_cell.SharedVhostQuotaVmTests || RC=$?

if [ "$STARTED" = 1 ] && [ "$KEEP" = 0 ]; then
  "$VM_DIR/stop.sh" >/dev/null 2>&1 || true
fi
exit "$RC"
