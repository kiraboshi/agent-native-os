---
type: reference
title: Sandbox policy and backends
description: The backend-neutral sandbox document (sandbox/config.py) and how display, QEMU and unkernel materialise it.
tags: [reference, sandbox, policy, qemu, unkernel, mounts, network, egress]
status: current
last_verified: 2026-12-30
depends_on: [adr/0004-sandbox-policy-one-document]
---

# Sandbox policy and backends

**Status:** Current contract
**Last verified:** 2026-12-30 — checked against `sandbox/config.py` (keys, mount guard, `qemu-argv`, `qemu-mounts`, `qemu_disk_create_argv`, `unkernel_options`, `display-plan`, `policy`, `cgroup_limits`, `network_plan`, `egress_rules`, `egress_nft_script`), `sandbox/unkernel_mux.mjs`, `flake.nix`, `src/agentctl.py` (`cmd_create`, `_load_sandbox_policy`, `ensure_cgroup`, `apply_egress_policy`, `start_netns`, `host_network_policy`) and README "unkernel sandbox spike" at `master` `8f99f7d`; the wasm tier remains experimental and live e2e results are not re-run here.
**Decision:** [ADR-0004](../adr/0004-sandbox-policy-one-document.md).

Exact keys, defaults and functions are owned by `sandbox/config.py` (`--help`, `validate`, `policy FILE`). The spike notes are in [spec/unkernel-sandbox-research.md](../../spec/unkernel-sandbox-research.md).

## The document

One JSON document describes a sandbox:

| Key | Meaning |
|---|---|
| `resources` | `memory_mb`, `cpus`, `pids`, `disk_mb` |
| `mounts` | `[{host, guest, mode}]`, `mode` `ro`/`rw`, default `rw`; `ro` is opt-in and host-enforced |
| `network` | `{mode, allow}`; `isolated`, `none` or `loopback` (alias of `isolated`) = loopback-only, `egress` = only `allow`, `host` = unfiltered. See [Network modes](#network-modes) |
| `ports` | backend-neutral port list |

## Materialisation

| Function | Backend |
|---|---|
| `cgroup_limits()` | cgroup v2 `memory.max`/`cpu.max`/`pids.max` for the display tier |
| `display-plan` | display session netns mode, bind-mount and loopback-port plan |
| `qemu-argv`, `qemu-mounts`, `qemu_disk_create_argv` | QEMU `-m`, `-smp`, `-virtfs`, `-netdev`, workspace qcow2 disk |
| `unkernel_options()` | unkernel `memoryMiB`, `cpus`, 9p mounts, `net` `none`/`host` (`unkernel_mux.mjs` maps `host` to `directBackend()`) |
| `network_plan()`, `egress_rules()`, `egress_nft_script()` | network mode and nftables `inet agentos_egress` output chain (`out`, policy drop) |
| `policy FILE` | prints limits, network plan and backend argv for a document |

`agentctl create --sandbox-config FILE` records the policy on the session (`state.json`, `status` shows `sandbox_policy`) and derives cgroup limits from `resources` unless `AGENTCTL_CGROUP_PIDS_MAX`, `AGENTCTL_CGROUP_MEMORY_MAX` or `AGENTCTL_CGROUP_CPU_MAX` override them.

## Mount guard

`config.py validate()` and `unkernel_mux.mjs` refuse an `rw` mount whose host path is under a system tree (`/bin`, `/sbin`, `/usr`, `/lib*`, `/etc`, `/boot`, `/dev`, `/proc`, `/sys`, `/run`, `/var`, `/opt`, `/nix`) or a per-user private tree (`~/.config`, `~/.local`, `~/.ssh`, `~/.gnupg`, `~/.dsh`, `~/.cache`, `~/.npm`, …). `ro` is allowed for reading. User data workspaces (under `/home`, `/tmp`, a checkout) may be `rw`. Guest programs are fresh, self-contained Nix-built installs, never host directories.

Mounts: unkernel uses `nodeFs(host)` over 9p (`ro` enforced by the 9p server); QEMU uses `-virtfs local,...,security_model=none[,readonly=on]` and the guest mounts with `mount -t 9p -o trans=virtio,version=9p2000.L[,ro]`.

## Disk quota

`resources.disk_mb` maps to a fixed-size QEMU workspace disk (`-drive file=workspace-<name>.qcow2`); the guest gets `ENOSPC` at that size.

## Network modes

`sandbox/config.py` accepts four mode names and normalises `loopback` to `isolated`. Each backend reads the mode through `network_plan()`; `agentctl create` and `agentctl start` use a separate session mode, `network_mode`, which only accepts `host` or `isolated` (`--network must be host or isolated`).

| `network.mode` | `network_plan()` | QEMU | unkernel | display session via `agentctl` |
|---|---|---|---|---|
| `isolated` | loopback-only | `-nic none` | no net device | `start` creates the session netns (`start_netns`), runs `apply_egress_policy`, then the egress chain |
| `none` | loopback-only | `-nic none` | no net device | **not started by `agentctl`**: see below |
| `loopback` | same as `isolated` (alias) | `-nic none` | no net device | **not started by `agentctl`**: see below |
| `egress` | filtered egress | user-mode NIC + host-side filter | policy backend | only from the host policy (an `egress` host): loopback netns plus the `allow` chain |
| `host` | host network | host networking | host network | only from the host policy (a `host` host) or `--network host` on a non-`isolated` host: no netns, unfiltered |

### `network: none` on the display tier

`none` means "loopback only" in the shared document, and QEMU and unkernel both implement it (no NIC, no net device). A display session created by `agentctl` gets a network namespace only when its session `network_mode` is `isolated`, and `network_mode` comes from `--network` or the host policy, not from the policy document:

- `agentctl create --network` accepts only `host` or `isolated`; `none` and `loopback` are not valid values there (`--network must be host or isolated`).
- `agentctl create --sandbox-config FILE` records the document's `network.mode` as `sandbox_policy`, but the session's `network_mode` still comes from `--network` or the host policy (default `isolated` when the host policy is `isolated` or `egress`, `host` on a `host`-policy host; a session config cannot widen an `isolated` host).
- `agentctl start` runs `start_netns` and `apply_egress_policy` only when `network_mode == "isolated"`. `apply_egress_policy` reads the mode from `sandbox_policy.network.mode`: with `network_mode` `isolated` and a policy mode of `none` the session does get its loopback netns and the drop chain; with `network_mode` `host` and a policy mode of `none` the policy is not enforced, and the session runs with host networking (only `network.mode == "host"` skips filtering; no other mode is checked on that path).

So for a display session, use `isolated` (or let the host policy default apply) to get the loopback netns. `none` takes effect for display sessions only in `display-plan` (which reports `network: "none"` as an unshared netns with `lo` only — the plan the controller would apply) and in the QEMU and unkernel backends, which read the document directly.

## Egress ownership

Egress policy is owned by the control layer: `agentctl start` applies it inside the session netns (`apply_egress_policy`), records it as `egress_policy` and audits it. Host policy: `agentctl host create --network-policy isolated|host|egress`; an isolated host is a ceiling (an `egress` host keeps sessions in a loopback netns).

## Backends

| Backend | Maturity |
|---|---|
| display (bwrap + netns) | production path for broker sessions |
| QEMU | full VM; TCG (`-cpu max`) works without KVM; test VM for privileged checks |
| unkernel (wasm Linux) | experimental: aarch64 guest only, no GPU/display, no host x86-64 binaries |

## Related

[Isolation](isolation.md) · [Controller](controller.md) · [Testing](testing.md) · [ADR-0004](../adr/0004-sandbox-policy-one-document.md)
