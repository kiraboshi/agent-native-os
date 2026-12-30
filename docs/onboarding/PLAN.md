---
type: onboarding
title: Onboarding reading path
description: The canonical reading order for a new contributor or agent.
tags: [onboarding, reading-path]
status: current
last_verified: 2026-12-30
---

# Onboarding Reading Path

**Status:** Current onboarding map
**Last verified:** 2026-12-30 — reading routes and local links.

This is the unguided hand-off path. For a bounded change, use [CONTEXT.md](../../CONTEXT.md) to select only the relevant governing set.

## 1. Required first pass

| Step | Document | Purpose |
|---|---|---|
| 1 | [00-introduction](00-introduction.md) | What Agent Native OS is, the three pillars, the two planes |
| 2 | [01-glossary](01-glossary.md) | Shared vocabulary |
| 3 | [02-architecture](02-architecture.md) | Services, principals, isolation tiers, layout |
| 4 | [11-security-model](11-security-model.md) | Identity, authority, grants, isolation guarantees |
| 5 | [08-adr-index](08-adr-index.md) | Domain map of decisions |
| 6 | [README](../../README.md) | Quick start and current capabilities |

Before implementation, read the [constitution](../constitution.md) and [development governance](../reference/development-governance.md).

## 2. Domain deep dives

| Area | Documents |
|---|---|
| Broker and client | [broker reference](../reference/broker.md) |
| Session controller | [controller reference](../reference/controller.md) |
| Isolation tiers | [isolation reference](../reference/isolation.md) |
| Sandbox policy and backends | [sandbox reference](../reference/sandbox.md) |
| Cells | [gap analysis](../notes/cell-spec-gap.md), [cell spec](../../spec/cell.md) |
| llmproxy | [llmproxy reference](../reference/llmproxy.md) |
| Knowledge system | [knowledge reference](../reference/knowledge-system.md) |
| DSH plugins and skills | [DSH integration reference](../reference/dsh-integration.md) |
| Testing | [testing reference](../reference/testing.md) |
| Provisioning and evidence | [provisioning](../reference/operations/provisioning.md), [evidence](../reference/operations/evidence.md) |

## 3. Visual contracts

| Diagram | Governs |
|---|---|
| [001 — broker session lifecycle](../diagrams/001-broker-session-lifecycle.md) | Client → broker → task unit → controller → session |
| [002 — isolation tiers](../diagrams/002-isolation-tiers.md) | Principals, namespaces, sandbox and mounts per tier |

## 4. Authority rules

Apply the [documentation policy](../DOCUMENTATION.md#authority-and-responsibility). Onboarding explains structure; owning references and accepted decisions govern contracts. Newer prose or implemented behaviour does not automatically outrank a constraint.

## 5. Working in the repository

Git workflow (worktree per task, PR only), the broker quick start and testing rules are in [AGENTS.md](../../AGENTS.md).
