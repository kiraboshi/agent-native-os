---
type: adr
title: "ADR-0004: One backend-neutral sandbox policy document"
description: Resources, mounts, network and ports live in sandbox/config.py and are materialised by every backend through the same functions.
tags: [adr, sandbox, policy, qemu, unkernel, mounts]
status: accepted
date: 2026-12-30
---

# ADR-0004: One backend-neutral sandbox policy document

**Status:** Accepted
**Date:** 2026-12-30
**Confidence:** firm
**Depends-on:** [ADR-0003](0003-isolation-tiers.md)
**Constraints-established:** `sandbox/config.py` is the one document for resources, mounts, network and ports; display, QEMU and unkernel materialise it through shared functions; read-write mounts of system trees or per-user private trees are refused; guest programs are fresh Nix-built installs, not host directories; egress policy is owned by the control layer.
**Supersedes:** none

## Context

Three sandbox backends exist: the display session (bwrap + netns), QEMU and unkernel (wasm Linux). Each has its own limits, mount mechanism and network model. Without one policy document, limits and allowlists drift per backend and agents choose inconsistent tiers. A previous incident showed a read-write mount of a host runtime tree lets a guest prune host native modules.

## Decision

- One JSON document (`resources`, `mounts`, `network`, `ports`) is validated by `config.py validate()` and materialised by `qemu_argv`, `qemu_mounts`, `unkernel_options`, `display-plan`, `policy` and `cgroup_limits`.
- The mount guard refuses `rw` mounts under system trees (`/bin`, `/sbin`, `/usr`, `/lib*`, `/etc`, `/boot`, `/dev`, `/proc`, `/sys`, `/run`, `/var`, `/opt`, `/nix`) and per-user private trees (`~/.config`, `~/.local`, `~/.ssh`, `~/.gnupg`, `~/.dsh`, `~/.cache`, `~/.npm`, …); `ro` is allowed for reading.
- `agentctl create --sandbox-config FILE` records the policy on the session and derives cgroup limits from it.
- An isolated session's netns starts loopback-only with an nftables `agentos_egress` drop chain; `egress` opens only the `allow` list; `host` is deliberately unfiltered.

## Consequences

- Adding a backend means implementing the same mapper functions, not a new policy format.
- The mount guard is code plus tests; the policy document is owned by [the sandbox reference](../reference/sandbox.md).

## Constraints established

- Per-backend limits outside `sandbox/config.py` are debt.
- The egress policy is applied by the control layer, not by guests.
