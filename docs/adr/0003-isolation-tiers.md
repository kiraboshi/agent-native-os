---
type: adr
title: "ADR-0003: Isolation is a Linux principal boundary; same-UID mode is fault containment"
description: Define the isolation tiers and what each one guarantees.
tags: [adr, isolation, security, principals, sandbox]
status: accepted
date: 2026-12-30
---

# ADR-0003: Isolation is a Linux principal boundary; same-UID mode is fault containment

**Status:** Accepted
**Date:** 2026-12-30
**Confidence:** firm
**Depends-on:** [ADR-0002](0002-broker-as-sole-authority.md)
**Constraints-established:** Same-UID mode is described only as fault containment; a session never shares the human's display, X authority, D-Bus, HOME or credentials; the broker path runs sessions under per-session accounts and units; nested hosts and cells add their own principal and state root; a missing service account fails closed (exit 3), never falls back to the human UID.
**Supersedes:** none

## Context

Early scripts ran the desktop session as the human user. A same-UID session gives a private display, profile and ports, but any same-UID process can still read the session state and reach the human's files and display cookie. The hardened mode (`setpriv` to a service account), the broker (per-session `agentos-<uid>` and systemd task unit), nested hosts and cells each add a boundary. Docs sometimes described them interchangeably.

## Decision

State the tiers and their guarantees:

| Tier | Principal | Guarantee |
|---|---|---|
| same-UID | the human user | fault containment and hygiene only |
| service account | `agentctl` account via `setpriv --no-new-privs` | separate Linux principal for session children |
| broker session | per-session `agentos-<uid>`, `agentos-task@` unit, bwrap + netns | separate principal, network isolation, sandboxed browser/CUA children |
| nested host | host's own state root, optional own account | one privilege tier per nesting level; host network policy is a ceiling |
| cell | cell account, netns, cgroup, seccomp, egress allowlist, comms fabric | commissioned isolated system |

## Consequences

- Documentation and `status`/`doctor` output name the tier in force.
- Same-UID mode stays available for development but is never presented as security.

## Constraints established

- Fail closed: a controller asked for a service account without root exits 3 (`NEEDS_ROOT`) with the exact command; no silent fallback.
- A session cannot widen the network ceiling of its host.
