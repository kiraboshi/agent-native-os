---
type: reference
title: Session controller reference
description: Contract of agentctl - session lifecycle, isolation modes, approvals, toolchain, audit, evidence, cells.
tags: [reference, agentctl, session, approvals, audit, toolchain]
status: current
last_verified: 2026-12-30
depends_on: [adr/0003-isolation-tiers, adr/0005-toolchain-built-at-provision]
---

# Session controller reference

**Status:** Current contract
**Last verified:** 2026-12-30 — against `src/agentctl.py`, `src/agentctl_cell.py` and the README sections at `master` `8f99f7d`; not a live check.
**Decisions:** [ADR-0003](../adr/0003-isolation-tiers.md), [ADR-0005](../adr/0005-toolchain-built-at-provision.md).

Exact commands and flags are owned by `agentctl --help`. Procedures are in the [README](../../README.md) quick starts; the target design is [spec/SPEC.md](../../spec/SPEC.md).

## Responsibility

`agentctl` (Python, `src/agentctl.py`) creates, starts, stops and destroys sessions and owns everything a session needs: the private display stack, approvals, audit, evidence, the toolchain and nested hosts. `src/agentctl_cell.py` implements cells.

## Session lifecycle

`create` → `start` → `status` → `stop` (keeps the session directory) → `destroy` (stop and delete). A session never uses `:0`: `create` refuses a display that already has a socket. [Diagram 001](../diagrams/001-broker-session-lifecycle.md).

## Isolation modes

| Mode | How | Guarantee |
|---|---|---|
| same-UID (default) | runs as the human user | fault containment only |
| `--service-account ACCOUNT` | `setpriv --reuid --regid --clear-groups --no-new-privs` | separate principal; needs root; exits 3 (`NEEDS_ROOT`) with the exact command when setup is missing |
| broker-created | per-session account via `agentos-task@` unit | separate principal, bwrap sandbox, isolated netns |

See [isolation reference](isolation.md).

## What a session contains

Xvfb with a per-session `Xauthority` (`-nolisten tcp`), xfwm4, a loopback HTTP server, Chromium with a private profile and loopback CDP, a private D-Bus (optional AT-SPI bus), and two bounded Cua Driver v3 runtimes (browser-only origin-scoped, desktop-only pid/window-scoped) on separate sockets. Children get the session's display, `XAUTHORITY`, `HOME`, `XDG_*`, D-Bus and `TMPDIR`; host `WAYLAND_DISPLAY` and `DBUS_SESSION_BUS_ADDRESS` are removed. A delegated cgroup v2 child applies `pids.max`, `memory.max` and `cpu.max` when available. The bounded manifest design is in [spec/bounded-manifest.md](../../spec/bounded-manifest.md).

## Approvals

`approve ui` (human session), `approve request --action --detail --ttl`, `approve list`, `approve answer <nonce> --yes`. The approval broker is a controller-owned Unix socket with `SO_PEERCRED`, single-use ≥256-bit nonces, TTL and replay rejection, with an optional zenity prompt on `:0`. The same-UID fallback cannot stop a same-UID agent from connecting to the controller socket.

## Toolchain

`toolchain show|build`. Provisioning publishes the flake toolchain to `$STAGE_DIR/current`; `create` records it on the session and prepends `<toolchain>/bin` to `PATH`. Agents never run `nix` ([ADR-0005](../adr/0005-toolchain-built-at-provision.md)).

## Hosts

`host create|list|show`; global `--host H`, `--root DIR`, `--runtime-dir DIR`, `--stage-dir DIR`. Isolation is by UID and state-root ownership, not process ancestry. Host ids are capped at 24 characters so the CUA socket path stays under `SUN_LEN`. Display and port ranges are per host; audit and `revoke`/`destroy` are host-local; `$STAGE_DIR` and `/nix/store` are shared read-only. A host's network policy (`isolated|host|egress`) is the ceiling for its sessions.

## Audit and evidence

Every session record carries `seq`, `prev_hash` and `hash`, mirrored to the controller-owned `runtime/audit/audit.jsonl`; `audit verify [--central]` recomputes the chain and reports the first broken record; `audit tail` follows it. `demo` writes screenshots, a recording and `report.json`; the report is `ok: true` only when the browser steps verified and all capture artifacts exist and are non-empty. See the [evidence runbook](operations/evidence.md).

## Related

[Broker](broker.md) · [Sandbox](sandbox.md) · [Testing](testing.md) · [Cell gap analysis](../notes/cell-spec-gap.md)
