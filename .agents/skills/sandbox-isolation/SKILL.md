---
name: sandbox-isolation
description: "Choose and use the workspace sandbox isolation tiers: unkernel (wasm Linux) for typical execution and test environments, QEMU for full VMs, the display tier for GUI/browser work, and host only when explicitly required. Covers the shared sandbox policy (resources, mounts, network/egress), the mount guard, and the rule that guest programs are fresh Nix-built installs, not host directories. Use when running untrusted commands or tests, configuring a sandbox, or deciding which isolation tier fits a task."
---

# Sandbox isolation

The workspace has several isolation tiers that share one sandbox policy
document (`sandbox/config.py`: kind, tier, resources, mounts, network, ports,
env). Prefer the lightest tier that fits the job.

## Tiers

| tier | use when | notes |
| --- | --- | --- |
| **unkernel (wasm Linux)** | typical command execution and test environments | default for ordinary shell work and tests: fast boot, low memory, wasm Linux kernel inside the host Node process, 9p workspace mounts (ro/rw) |
| **QEMU** | needs a real kernel, device emulation, its own disk image (disk quota, boot-time behavior) | full VM; `-virtfs` 9p mounts; TCG works without KVM |
| **display tier** | GUI/browser work | per-agent UID, X display, Chromium; the agent's private desktop session |
| **host** | no isolation; only when the task explicitly requires the host | never assume host access from inside an isolated tier |

## Shared policy

`sandbox/config.py` is the one document every backend consumes:

- `resources: {memory_mb, cpus, pids, disk_mb}` — cgroup v2 limits for the
  display tier; QEMU `-m`/`-smp`; unkernel `memoryMiB`/`cpus`; `disk_mb` is a
  fixed-size qcow2 workspace disk for QEMU.
- `mounts: [{host, guest, mode: ro|rw}]` — `mode` defaults to `rw`; `ro` is
  opt-in and host-enforced (9p `readOnly` / QEMU `readonly=on`).
- `network: {mode: isolated|none|host|egress, allow}` — `isolated`/`none` are
  loopback only; `egress` opens only the `allow` list; `host` is deliberately
  unfiltered. `agentctl start` applies the nftables `agentos_egress` output
  chain inside the session netns; per-host policy is
  `agentctl host create --network-policy isolated|host|egress` (isolated is a
  ceiling).

`python3 sandbox/config.py validate FILE`, `policy FILE`, `qemu-argv FILE`,
`qemu-mounts FILE`, `unkernel_options()` and `display_plan()` materialise the
same document for each backend.

## Mount rule (important)

Never share a host program/runtime tree or a private config/state tree with a
guest read-write — the guest can mutate it. An in-guest `npm install` against
a mounted host DSH runtime once pruned a host native module (Koffi) and left
arm64 packages in the host runtime.

- The mount guard (`config.py validate()` and `sandbox/unkernel_mux.mjs`)
  refuses an `rw` mount whose host path is under a system tree (`/bin`,
  `/sbin`, `/usr`, `/lib*`, `/etc`, `/boot`, `/dev`, `/proc`, `/sys`, `/run`,
  `/var`, `/opt`, `/nix`) or a per-user private tree (`~/.config`, `~/.local`,
  `~/.ssh`, `~/.gnupg`, `~/.dsh`, `~/.cache`, `~/.npm`, `~/.pnpm-store`, …).
- `ro` of a system tree is allowed only for reading/inspection.
- User data workspaces under `/home/<user>`, `/tmp`, or a checkout are allowed
  `rw` — that is what mounts are for.
- Guest programs must be **fresh, self-contained installs pinned through Nix**
  (a store path with its own closure, or a guest-side install), never a host
  directory. Do not mount the host runtime; if the guest must read the CLI,
  mount it `ro`.

## Quick checks

```sh
python3 sandbox/config.py validate my-sandbox.json     # schema + mount guard
python3 sandbox/config.py policy my-sandbox.json       # cgroup/net/backend plan
python3 sandbox/config.py qemu-mounts my-sandbox.json  # guest 9p mount lines
```

See `README.md` "unkernel sandbox spike" and `spec/unkernel-sandbox-research.md`
for the full design and e2e results; knowledge note `guest-host-program-sharing`
records the mount lesson.
