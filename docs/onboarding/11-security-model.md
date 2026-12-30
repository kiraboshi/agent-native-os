---
type: onboarding
title: Security model
description: Identity, authority, grants, isolation guarantees and their limits.
tags: [onboarding, security, isolation, grants, broker]
status: current
last_verified: 2026-12-30
---

# Security model

The laws are in the [constitution](../constitution.md) and the decisions in [ADR-0002](../adr/0002-broker-as-sole-authority.md) and [ADR-0003](../adr/0003-isolation-tiers.md). The isolation contract is owned by the [isolation reference](../reference/isolation.md).

## Identity

The human user, the controller, the `agentctl` service account, per-session `agentos-<uid>` accounts and cell accounts are separate Linux principals. An agent is a broker registry row behind a bearer token (stored as a SHA-256 hash). The socket checks `SO_PEERCRED`: admin operations require peer UID 0; a non-profile token may act only for its own agent id; the profile token (`~/.config/agent-native-os/token`) acts for any agent id and is shared by same-UID DSH sessions.

## Authority

- The broker is the only place agents, tokens, grants and quotas are created or changed.
- Grants (`fs` ro/rw, `device`, `network`) attenuate what a session reaches; they never create authority.
- A session cannot widen the network ceiling of its host.
- Clients pass `--agent-id` explicitly and read the JSON result; a transport `ok` is not an inner success.

## Isolation guarantees

| Tier | Guaranteed | Not guaranteed |
|---|---|---|
| same-UID | private display, profile, sockets, ports | anything against another same-UID process |
| service account | separate principal for session children | host kernel isolation |
| broker session | per-session UID, bwrap sandbox (no `/home`, `/root`), loopback-only netns, egress drop chain | sandboxing of arbitrary shell commands an agent runs outside the session |
| cell | cell account, netns, cgroup, seccomp, egress allowlist | — |

## Credentials and secrets

Credentials stay on the controller side: llmproxy holds provider keys (0600) and never passes them to cells; sessions get proxy keys. The toolchain and `/nix/store` are read-only. Mounts of system or private trees read-write are refused by the mount guard.

## Known limits

- Same-UID mode is not a security boundary.
- The profile token is shared across same-UID agents.
- Tokens are per agent, not per task.
- Device denial is not enforced by the kernel's device controller; device grants are additive mounts.
- Policy is coarse: admin is peer UID 0, with no per-action policy engine.
