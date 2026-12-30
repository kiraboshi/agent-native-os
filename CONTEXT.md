---
type: architecture
title: Agent Native OS — Project Context
description: Compact routing map from a change boundary to its governing decision, contract and source.
tags: [context, navigation, governance]
status: current
last_verified: 2026-12-30
---

# Agent Native OS — Project Context

**Status:** Current navigation and constraint summary
**Last verified:** 2026-12-30 — entry points, authority routes and selected source boundaries against `master` at `8f99f7d`; not a platform health assessment.

Agent Native OS gives agents an isolated, per-session desktop they own and act on through an explicit contract. The broker and controller own identity, authority and lifecycle; sandbox backends, cells and llmproxy do the work under that authority. This file is the minimum routing context for a change, not a duplicate specification or inventory.

## Architectural Invariants

Read the [constitution](docs/constitution.md) before changing behaviour. Its rules govern identity, broker authority, the one policy document, allocation, execution, the toolchain, audit and explicit failure. Scopes and grants constrain authority; they do not create it. Existing implementation does not override those rules.

The [architecture](docs/platform-architecture.md) owns durable direction and responsibility boundaries. The [documentation framework](docs/DOCUMENTATION.md) defines artifact authority; the [development governance framework](docs/reference/development-governance.md) defines change classes, review and closure.

## Active Constraints from ADRs

| Boundary | Constraint to preserve | Decision route |
|---|---|---|
| Documentation | Documentation is context engineering with one owner per claim; the library indexes the registered path (`docs/` by default; whole repo is the ADR-0006 target); every page carries OKF front matter; `scripts/check-docs.py` enforces structure | [ADR-0001](docs/adr/0001-documentation-as-context-architecture.md), [policy](docs/DOCUMENTATION.md) |
| Authority | The broker is the sole authority for agents, tokens, grants and quotas; admin is peer UID 0; a token acts for its own agent id unless it is the profile token | [ADR-0002](docs/adr/0002-broker-as-sole-authority.md), [broker reference](docs/reference/broker.md) |
| Isolation | Isolation is a Linux principal boundary; same-UID mode is fault containment only and never described as security | [ADR-0003](docs/adr/0003-isolation-tiers.md), [isolation reference](docs/reference/isolation.md) |
| Sandbox policy | Resources, mounts, network and ports are one backend-neutral document; the mount guard refuses read-write mounts of system or private trees | [ADR-0004](docs/adr/0004-sandbox-policy-one-document.md), [sandbox reference](docs/reference/sandbox.md) |
| Toolchain | Programs come from the Nix toolchain built at provision time; agents never run `nix` | [ADR-0005](docs/adr/0005-toolchain-built-at-provision.md), [controller reference](docs/reference/controller.md) |
| Knowledge | The knowledge library is the authority within its scope; session memory is provisional history | [ADR-0006](docs/adr/0006-okf-front-matter-for-library.md), [knowledge reference](docs/reference/knowledge-system.md) |

Proposed or draft material ([`spec/knowledge/`](spec/knowledge/SPEC.md), [cell gap](docs/notes/cell-spec-gap.md), plans) is context for judgment until accepted through the governing process. Existing source does not accept a proposal.

## Component Map

| Responsibility | First reading | Source boundary |
|---|---|---|
| Broker: agents, tokens, grants, quotas, UID allocation, task units | [Broker reference](docs/reference/broker.md) | `src/agentosd.py`, `src/agentos.py`, `systemd/agentosd.service`, `systemd/agentos-task@.service` |
| Session lifecycle, approvals, audit, evidence, toolchain | [Controller reference](docs/reference/controller.md) | `src/agentctl.py`, `bin/agentctl` |
| Isolation tiers and trust model | [Isolation reference](docs/reference/isolation.md) | `src/agentctl.py`, `scripts/provision-*.sh` |
| Sandbox policy and backends | [Sandbox reference](docs/reference/sandbox.md) | `sandbox/config.py`, `sandbox/unkernel_mux.mjs`, `flake.nix` |
| Cells | [Gap analysis](docs/notes/cell-spec-gap.md), [cell spec](spec/cell.md) | `src/agentctl_cell.py`, `src/cell_*.py`, `spec/templates/`, `spec/prosody-modules/` |
| llmproxy gateway | [llmproxy reference](docs/reference/llmproxy.md) | `ocaml/llmproxy/`, `systemd/llmproxy.service` |
| Knowledge system | [Knowledge reference](docs/reference/knowledge-system.md) | `ocaml/agentkb/`, `dsh/plugins/dsh-knowledge/`, `scripts/provision-knowledge.sh` |
| DSH plugins and skills | [DSH integration reference](docs/reference/dsh-integration.md) | `dsh/plugins/`, `dsh/cell-profile/`, `dsh/fleet-roles/`, `skills/` |
| Verification | [Testing reference](docs/reference/testing.md) | `src/test_*.py`, `sandbox/`, QEMU VM tests, `dsh/plugins/*/test/`, `ocaml/agentkb/test/` |

## Key Interfaces

| Change touches | Read the contract and visual model |
|---|---|
| Broker operations, grants, tokens, quotas | [Broker reference](docs/reference/broker.md), [broker sequence](docs/diagrams/001-broker-session-lifecycle.md) |
| Session creation, start, stop, destroy | [Controller reference](docs/reference/controller.md), [isolation tiers](docs/diagrams/002-isolation-tiers.md) |
| Sandbox policy, mounts, network, egress | [Sandbox reference](docs/reference/sandbox.md) |
| Provisioning, systemd units, host setup | [Provisioning runbook](docs/reference/operations/provisioning.md) |
| Evidence, demo runs, audit verification | [Evidence runbook](docs/reference/operations/evidence.md) |
| Test VM, running tests | [Testing reference](docs/reference/testing.md) |
| Knowledge library, OKF front matter | [Documentation policy](docs/DOCUMENTATION.md#front-matter), [knowledge reference](docs/reference/knowledge-system.md) |
| Any documentation change | [Documentation policy](docs/DOCUMENTATION.md), then `python3 scripts/check-docs.py` |

## Current Build State

Build state is evidence, not a static summary. Inspect source and tests at the revision under review. `spec/` documents carry their own implementation status; [the cell gap analysis](docs/notes/cell-spec-gap.md) and [the knowledge system verification section](docs/reference/knowledge-system.md#verification) record the latest observed state with dates. A test result, a merged PR and a live observation establish different facts; record revision, environment, time and gaps.

## Decision Context

The [ADR domain map](docs/onboarding/08-adr-index.md) supports recall; the [ADR index](docs/adr/README.md) owns status. New decisions are added as `docs/adr/NNNN-*.md` with the next number and an index row in the same change. For a new contributor, the [onboarding reading path](docs/onboarding/PLAN.md) gives a first pass. For repository working instructions (git workflow, toolchain, safety) use [AGENTS.md](AGENTS.md).
