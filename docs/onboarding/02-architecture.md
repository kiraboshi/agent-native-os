---
type: onboarding
title: Architecture overview
description: Services, principals, isolation tiers and repository layout.
tags: [onboarding, architecture]
status: current
last_verified: 2026-12-30
---

# Architecture overview

The durable responsibilities are owned by [platform architecture](../platform-architecture.md); this page explains the shape.

## Services

| Unit | Role | Reference |
|---|---|---|
| `agentosd.service` | Broker on `/run/agent-native-os/broker.sock` | [Broker](../reference/broker.md) |
| `agentos-task@.service` | Per-session task unit (`Delegate=yes`), runs the session under its account | [Broker](../reference/broker.md) |
| `llmproxy.service` | User unit for the LLM gateway on `127.0.0.1:18080` | [llmproxy](../reference/llmproxy.md) |
| `agentkb.service`, `agentkb-memory-sync.*`, `agentkb-backup.*` | Knowledge service and its jobs | [Knowledge](../reference/knowledge-system.md) |
| `agentpg.service` | PostgreSQL for the knowledge service | [Knowledge](../reference/knowledge-system.md) |

## Principals and isolation

| Tier | Principal | Notes |
|---|---|---|
| same-UID | human user | fault containment only |
| service account | `agentctl` account | `setpriv --no-new-privs`, traverse-only ACLs |
| broker session | per-session `agentos-<uid>` (20000–29999) | bwrap sandbox, isolated netns, egress chain |
| nested host | host state root, optional own account | network policy ceiling |
| cell | cell account | netns, cgroup, seccomp, egress allowlist, XMPP comms |

See [isolation reference](../reference/isolation.md) and [diagram 002](../diagrams/002-isolation-tiers.md).

## Repository layout

| Path | Role |
|---|---|
| `bin/`, `src/` | Controller, broker, client, cell modules and tests |
| `sandbox/` | Policy document and unkernel spike |
| `dsh/` | DSH plugins, cell profile, fleet roles |
| `ocaml/llmproxy/`, `ocaml/agentkb/` | OCaml services |
| `systemd/` | Service and task units |
| `scripts/` | Provisioning, demo and test scripts |
| `spec/` | Target design contracts |
| `docs/` | Governing documents, references, ADRs, plans, notes |
| `skills/`, `.agents/skills/` | Agent skills |

## Request path

An agent calls `agentos` (or `agent_desktop`) → broker checks token and peer, allocates/returns its session → systemd starts `agentos-task@<session>` → controller creates or starts the session with the agent's grants → the agent acts on its own display through bounded CUA runtimes. [Diagram 001](../diagrams/001-broker-session-lifecycle.md).
