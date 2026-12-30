---
type: constitution
title: Agent Native OS Constitution
description: Binding development standard - the small set of kernel laws every feature must compile into.
tags: [constitution, governance, architecture, invariants]
status: current
---

# Agent Native OS Constitution

**Status:** Binding development standard
**Date:** 2026-12-30
**Application:** [Documentation policy](DOCUMENTATION.md) owns artifact authority and maintenance; [development governance](reference/development-governance.md) owns change classes, review and closure. They implement this constitution without changing its laws or amendment standard.

This constitution defines the standard by which changes to Agent Native OS are evaluated. It exists to keep the system coherent as it grows.

The repository is allowed to become large. It is not allowed to become incoherent.

## North Star

Every platform feature must compile into the same small set of primitives, and every important decision must be explainable through those primitives.

Product-specific behaviour may exist at the edge. Inside the system, behaviour must normalise into shared primitives for **identity, authority, isolation, allocation, execution, audit and explanation**.

## Load-Bearing Primitives

Only these concepts carry durable meaning:

- **principal** — the human user, a session account (`agentos-<uid>`), the controller, the service account, an agent id behind a broker token
- **agent** — a registered caller (id, role, token hash, quota) in the broker registry
- **session** — one agent-owned desktop: display, ports, private HOME, private D-Bus, cgroup
- **cell** — a commissioned isolated agent system (its own netns, comms fabric, DSH profile, quota)
- **host** — one controller state root (nested host) with its own sessions, displays and ports
- **grant** — an explicit fs (`ro`/`rw`), device or network (`isolated`/`host`/`egress`) capability, stored by the broker
- **sandbox policy** — the backend-neutral document (`sandbox/config.py`): resources, mounts, network, ports
- **toolchain** — the immutable Nix store path published at provision time
- **backend** — display, QEMU, unkernel (wasm Linux)
- **gateway** — llmproxy: provider registry, proxy keys, quotas, ledger
- **audit record** — a hash-chained event (`seq`, `prev_hash`, `hash`)
- **evidence** — a revision- and environment-bound observation (report, probe note)
- **document** — a library page with OKF front matter

Everything else is metadata, presentation, adapter behaviour or a compiled form of these. A new primitive is justified only when it cannot be represented cleanly by the existing kernel and when it simplifies the whole system rather than one feature.

## Core Laws

### 1. One principal boundary

Isolation is a Linux principal boundary (UID, state-root ownership, namespaces), not a convention. A session, host or cell never inherits the human's `:0`, `$HOME`, X authority, D-Bus or credentials. Same-UID mode is fault containment only and is always described as such.

### 2. One broker authority

The broker (`agentosd`) is the single authority for agents, tokens, grants and quotas. Routes, scripts, plugins and cells do not create parallel authority: grants are admin-only (peer UID 0), a token acts only for its own agent id unless it is the profile token, and a session cannot widen the network ceiling of its host.

### 3. One policy document

Sandbox resources, mounts, network and ports live in one backend-neutral document (`sandbox/config.py`). Display, QEMU and unkernel materialise that document through the same functions. Hardcoded per-backend limits or port tables outside it are debt.

### 4. One allocation path

Displays, ports, UIDs and names are allocated by one allocator (`alloc.db`, the broker's UID range) and recorded. A new session, host or cell type does not invent its own numbering.

### 5. One execution path

Agent work reaches a desktop or guest through the same contract (`agentos` / `agent_desktop` → broker → task unit → `agentctl`), and through the same bounded CUA runtimes. Plugins, skills and workflows are adapters over that path, not shortcuts around it.

### 6. One toolchain

Programs come from the provisioned Nix toolchain, built at provision time and never at agent runtime. Guest programs are fresh, self-contained installs, never host directories mounted read-write.

### 7. One audit trail

Every material decision and action is auditable and explainable: session and cell lifecycle, grant changes, approvals, egress policy application, tool calls, quota decisions and evidence runs. If a path cannot explain who did what, to which session, under which grant, the path is incomplete.

### 8. No fallback authority

Fallbacks must not change semantics. Acceptable: retrying a call, reading a cache of the same canonical state. Unacceptable: falling back to the human UID when the service account is missing, sharing `:0` when a private display fails, running unsandboxed when the sandbox fails (unless the run is explicitly the audited standard fallback), applying grants from a non-admin caller, skipping the quota proxy. The system fails closed or fails explicitly, naming the missing primitive.

## Compilation Story Requirement

Every material feature answers, before it is considered complete:

- What principals can act?
- What sessions, cells, hosts or resources are created or referenced?
- What broker grants and quota checks apply?
- What sandbox policy (resources, mounts, network, ports) does it compile to, on which backends?
- What registry or capability entries does it consume or provide?
- Which execution path does it use (broker, task unit, `agentctl`, CUA, llmproxy)?
- What audit records, evidence or reports does it emit?
- What would `status`, `doctor`, `audit verify` or a report show for it?

## Explanation Standard

Explain output is architectural instrumentation, not only UX. `agentos identity`, `agentos doctor`, `agentctl status` (grants, policy, toolchain, egress), `audit tail` and evidence reports must identify the caller, target session, grant or policy in force, the final decision and, when denied, the reason. When implementation and explanation disagree, implementation is suspect.

## Validation Standard

Invariants are machine-checked wherever practical: policy unit tests (`sandbox/config.py validate`, `qemu-argv`, `display-plan`, `policy`), controller tests (`src/test_agentctl_*.py`), cell tests, the QEMU VM test classes, plugin tests (`node --test`) and the documentation check (`scripts/check-docs.py`). Tests cover allow and deny paths. A feature without negative tests is under-tested. A claim is proved only by a run whose revision, environment and time are recorded.

## ADR Standard

ADRs are constraint documents, not only history. Every implemented ADR states: the primitive path it establishes, the constraints it imposes, the code paths it affects, the bypasses it forbids, the validation that preserves it, and anything it supersedes or narrows. When a new decision conflicts with an existing ADR, the old one is superseded, amended or explicitly narrowed; silent divergence is not acceptable. Changing this constitution requires an ADR that says which rule changes, why, which primitives are affected, which bypasses become allowed or forbidden, and how validation preserves coherence.

## Review Standard

Reviewers ask: does this add a second identity or authority path? Does it bypass the broker, the policy document, the allocator or the audit chain? Does it treat same-UID hygiene as security? Does it hardcode per-backend limits or ports? Does it add a primitive where metadata would do? Does it introduce a fallback that changes semantics? Can the decision be explained? If any answer is unclear, the change is incomplete.

## Failure Bias

When coherence cannot be preserved, fail closed or fail explicitly. A clear error naming the missing account, grant, policy, toolchain or audit path is better than a best-effort fallback.

## Precedence

This constitution is the standard for evaluating future work. ADRs define specific decisions; the constitution defines the coherence rules they satisfy. Implemented behaviour does not outrank the constitution because it exists: code that violates these rules is legacy debt until a later ADR re-justifies the exception.

## Acceptance Rule

A change is acceptable only when the same request — from the `agentos` CLI, the `agent_desktop` tool, a plugin, a cell or a workflow — resolves through the same primitives and produces the same identity, authority, isolation, audit and explain semantics.
