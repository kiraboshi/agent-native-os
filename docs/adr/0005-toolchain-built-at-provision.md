---
type: adr
title: "ADR-0005: The toolchain is built at provision time, never at agent runtime"
description: Sessions receive an immutable Nix toolchain store path published by provisioning.
tags: [adr, toolchain, nix, provisioning, least-privilege]
status: accepted
date: 2026-12-30
---

# ADR-0005: The toolchain is built at provision time, never at agent runtime

**Status:** Accepted
**Date:** 2026-12-30
**Confidence:** firm
**Depends-on:** [ADR-0003](0003-isolation-tiers.md)
**Constraints-established:** `flake.nix`/`flake.lock` are the source of truth for the agent's programs; provisioning builds and publishes one immutable store path; sessions prepend it to `PATH` and never run `nix`; the vendored cua-driver binary is a path input outside the repo.
**Supersedes:** none

## Context

Agents ran with ambient tools and an interactive-shell PATH. That is not reproducible, lets sessions depend on the host profile, and would require agents to invoke `nix` (or have write access to a shared tree) to get tools.

## Decision

- The flake builds one `agent-toolchain` store path; provisioning publishes it to `$STAGE_DIR/current` and records the lock.
- `agentctl create` records the toolchain on the session; session children get `<toolchain>/bin` prepended to `PATH` and the read-only `/nix/store`.
- The agent never invokes `nix`; `revoke`/`destroy` drop the reference and GC reclaims the path.

## Consequences

- Tool additions are flake changes and a re-provision, reviewed as C4 when they touch the host.
- `agentctl toolchain show|build` is the operator interface.

## Constraints established

- No session-time `nix build` or host directory on `PATH`.
