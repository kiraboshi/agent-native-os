---
type: research
title: unkernel sandbox spike — notes
description: Spike notes on mounts, resources and network across unkernel and QEMU.
tags: [research, unkernel, qemu, mounts]
status: current
last_verified: 2026-12-30
---

## Workspace mounts (spike follow-up, 2026-12-29)

Both isolation backends now mount a host directory into the guest from the same
`mounts` config (`{host, guest, mode: ro|rw}`).

- **unkernel**: `nodeFs(host)` at `guest` over 9p; `ro` is a mount-spec option
  (`{fs: nodeFs(host), readOnly: true}` — not a `nodeFs` option) and the 9p
  server returns `EROFS`; the guest sees the mount as `ro`.
- **qemu**: `-virtfs local,path=host,mount_tag=ws-<hash>,security_model=none`
  plus `,readonly=on` for `ro`; guest command
  `mount -t 9p -o trans=virtio,version=9p2000.L[,ro] ws-<hash> guest`
  (`sandbox/config.py qemu-mounts`). 9p was chosen over virtiofs because the
  Debian test VM kernel has `CONFIG_NET_9P` unset but `CONFIG_VIRTIO_FS=y`, and
  every distro kernel carries 9p; virtiofs also needs `virtiofsd` and a
  shared-memory backend for vhost-user, and the `virtiofsd --readonly` flag was
  not effective in the sandbox (writes still succeeded), while QEMU's
  `readonly=on` on `-virtfs`/`-fsdev` is enforced on the host side and returned
  `Read-only file system` in the guest.

End-to-end verification on this host (2026-12-29): Nix-built
`agent-sandbox-mount-e2e` ran 2 unkernel kernels inline (135 ms boot, 544 ms
exec, 224 MiB RSS) and 1 in worker mode (131 ms boot, 330 ms exec, 193 MiB),
plus QEMU 11.1.2 (TCG, Alpine 6.18 kernel, custom initramfs with 9p modules).
Read-only workspace: readable, write refused (`Read-only file system`), host
file unchanged. Read-write workspace: guest write appeared on the host
(`from-guest.txt`, `guest-wrote-1`). `ro-workspace-unchanged=yes
rw-workspace-written-by-guest=yes`, `MOUNT E2E OK`.

## Policy normalisation + writable-by-default mounts (2026-12-29, later)

- `mounts[].mode` now defaults to `rw` (both config and unkernel mux); `ro` is
  opt-in and still host-enforced.
- Nested workspace paths with spaces were tested end to end on both backends:
  host `/…/host with space/nested workspace` ↔ guest
  `/mnt/with space/nested workspace`. Guest mount paths are shell-quoted in
  `qemu_mount_commands()` and in the unkernel mount checks.
- Resource policy is normalised as `resources: {memory_mb, cpus, pids, disk_mb}`
  (top-level `cpus`/`memory_mb` remain aliases) and network policy as
  `network: {mode: isolated|none|host|egress, allow}` (`loopback` accepted as an
  alias of `isolated`). One mapper materialises them for every backend:
  `sandbox/config.py policy FILE` prints cgroup v2 limits
  (`memory.max`/`cpu.max`/`pids.max`), the network plan, and qemu argv /
  unkernel options. `agentctl create --sandbox-config FILE` records the policy
  in `state.json` (`sandbox_policy`), derives cgroup defaults from `resources`,
  and folds policy mounts into `fs_grants`.
- Tests: 15 config/policy unit tests + 4 agentctl policy-loader tests pass;
  Nix-built `agent-sandbox-mount-e2e` with 3 mounts (ro, rw, nested-space rw)
  on 2 unkernel kernels inline (195 ms boot / 777 ms exec / 224 MiB) and 1
  worker (172 ms / 450 ms / 221 MiB), plus QEMU 9p TCG: all mounts rc=0, ro
  write refused, rw and nested writes appeared on the host (`guest-wrote-1`,
  `guest-wrote-2`), `MOUNT E2E OK`.

## Disk quota + per-host egress policy (2026-12-29, evening)

- **Disk quota**: `resources.disk_mb` now maps to a fixed-size QEMU workspace
  disk (`qemu_argv` adds `-drive file=workspace-<name>.qcow2`,
  `qemu_disk_create_argv` = `qemu-img create -f qcow2 ... <N>M`). E2E: 8 MiB
  quota disk, `mke2fs` in the guest, 1 KiB write ok, 16 MiB write fails
  (`big-rc=1`, `/mnt/disk` 100% full, ext4 ENOSPC). `qemu_mount_test.sh
  --disk-quota N` builds a guest initramfs with e2fsprogs from the Alpine ISO.
- **Egress policy**: `sandbox/config.py` `egress_rules()` / `egress_nft_script()`
  produce an nftables `inet agentos_egress` output chain (policy drop, loopback
  accept, optional allow[] IP/CIDR/host-name rules). `agentctl start` applies it
  inside the session netns (`apply_egress_policy`, recorded + audited), and
  `agentctl host create --network-policy isolated|host|egress` sets the
  per-host default (isolated is a ceiling; outer host defaults to isolated).
  Verified: rules load with `nft -f` in a userns netns, loopback connect works,
  external connect blocked (`loopback-connect-ok`, `egress-blocked`,
  `EGRESS POLICY OK`); `apply_egress_policy` returned `applied: True` inside a
  shared userns+netns.
- Full Nix-built `agent-sandbox-mount-e2e` passes with all sections: disk
  quota, unkernel inline (220 ms boot / 644 ms exec / 227 MiB), unkernel worker
  (124 ms / 318 ms / 202 MiB), QEMU 9p ro/rw/nested-space, egress policy,
  host filesystem checks (`MOUNT E2E OK`). Unit tests: 17 config/policy + 5
  agentctl policy-loader pass; `nix flake check --no-build` passes.
