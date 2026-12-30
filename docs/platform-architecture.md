---
type: architecture
title: Platform Architecture
description: Durable direction and responsibility boundaries of Agent Native OS.
tags: [architecture, broker, session, sandbox, cells, llmproxy]
status: current
last_verified: 2026-12-30
---

# Platform Architecture

**Status:** Current architecture intent and responsibility boundaries
**Last verified:** 2026-12-30 — responsibility and decision routing against `master` at `8f99f7d`; no live deployment assessment. Source inventories, commands and ports belong to their owners.

The [constitution](constitution.md) supplies binding coherence laws and accepted [ADRs](adr/README.md) supply specific decisions. Precise contracts live in `docs/reference/`. The [original design specification](../spec/SPEC.md) remains the target design for the session controller.

## 1. Vision

An **agent-native OS interface**: an agent owns an isolated desktop session and acts on it through an explicit contract, rather than sharing the human's desktop and clicking blindly. The design goal is three contracts — agent → OS (a stable way to inspect and act), OS → agent (events, ownership, crash and update triggers) and human ↔ agent (presence, approvals, handoff). The repository is the P0 prototype of the first contract plus the broker authority for it.

## 2. Two Planes

- **Control plane** — the broker (`agentosd`) and controller (`agentctl`): agent registry, tokens, grants, quotas, allocation (UID, display, port), the systemd task units and the audit chain. The controller also owns approvals, provisioning and the toolchain.
- **Execution plane** — the per-session desktop (Xvfb, xfwm4, Chromium, private D-Bus, bounded CUA runtimes), the sandbox backends (display bubblewrap + netns, QEMU, unkernel), cells and the llmproxy gateway.

Work enters the execution plane only through the broker or the controller, under a principal the control plane created. Runtime placement (same UID, service account, per-session `agentos-<uid>`, cell account) is not an authority shortcut.

## 3. Pillars

- **Broker (`agentosd` + `agentos`)** — the single authority: agents, tokens, grants, quotas, UID allocation, task units. [Reference](reference/broker.md).
- **Controller (`agentctl`)** — session lifecycle, isolation tiers, approvals, toolchain, audit, evidence. [Reference](reference/controller.md).
- **Sandbox** — one policy document (`sandbox/config.py`) materialised by three backends. [Reference](reference/sandbox.md).
- **Cells** — commissioned isolated agent systems with their own netns, comms fabric, DSH profile and quota. Target design: [cell spec](../spec/cell.md); status: [gap analysis](notes/cell-spec-gap.md).
- **llmproxy** — the in-house LLM gateway and per-cell quota proxy. [Reference](reference/llmproxy.md).
- **Knowledge system (`agentkb`)** — the library and session-memory service behind the `dsh-knowledge` plugin. [Reference](reference/knowledge-system.md).

## 4. Primitives

The [constitution's primitive set](constitution.md#load-bearing-primitives) is authoritative.

### 4.1 Identity and authority

The human user, the controller, the `agentctl` service account, per-session `agentos-<uid>` accounts and cell accounts are distinct Linux principals. Agents are broker registry rows behind tokens; admin operations require peer UID 0. Grants attenuate what a session may reach; they never create authority outside the broker. [ADR-0002](adr/0002-broker-as-sole-authority.md).

### 4.2 Isolation

Isolation tiers are a spectrum with stated guarantees: same-UID (fault containment, no root), service account (a separate principal), broker session (per-session UID + systemd task unit), nested host and cell (own UID, state root, netns and egress policy). Same-UID mode is never described as a security boundary. [ADR-0003](adr/0003-isolation-tiers.md), [Reference](reference/isolation.md).

### 4.3 Sandbox policy and backends

Resources, mounts, network and ports are one backend-neutral document. Display, QEMU and unkernel materialise it through shared functions; the mount guard refuses read-write mounts of system or private trees. [ADR-0004](adr/0004-sandbox-policy-one-document.md), [Reference](reference/sandbox.md).

### 4.4 Evidence and audit

Every session and cell keeps a hash-chained audit; demo runs produce screenshots, a recording and a report that refuses `ok: true` when evidence is missing. Evidence notes in `evidence/` are dated and host-bound. [Reference](reference/operations/evidence.md).

### 4.5 Toolchain

The Nix flake builds one immutable toolchain store path published at provision time; agents never run `nix`. [ADR-0005](adr/0005-toolchain-built-at-provision.md).

### 4.6 DSH integration

Plugins under `dsh/plugins/` adapt DSH to the broker and sandbox (`agent_desktop` tool, `dsh-sandbox-agentos`, isolation prompt, xmpp wake, knowledge). They are adapters over the same contract and authority; they add no authority of their own. [Reference](reference/dsh-integration.md).

### 4.7 Knowledge

`docs/` is the project library indexed by the knowledge service at the default branch; session memory is provisional history, never authority. Every maintained page carries OKF front matter. [ADR-0006](adr/0006-okf-front-matter-for-library.md), [Reference](reference/knowledge-system.md).

## 5. Infrastructure

- Host services: `agentosd.service` (broker), `agentos-task@.service` (per-session task unit), `llmproxy.service`, `agentpg.service` and the `agentkb*` units.
- State: `<state-dir>/controller/state.db` (SQLite), per-session state under `runtime/` or `/var/lib/agent-native-os/runtime/`, cell state under `cells/`, host state under `hosts/`.
- Provisioning: `scripts/provision-host.sh`, `provision-service-account.sh`, `provision-cell.sh`, `provision-knowledge.sh`.

Exact units, env vars and paths are owned by `systemd/` and the scripts. Acceptance concerns an exact target, revision and observation, not a source-level claim that something is deployed.

## 6. Cross-Cutting Concerns

- **Security** — [isolation reference](reference/isolation.md), [ADR-0002](adr/0002-broker-as-sole-authority.md).
- **Observability** — audit chains, `agentos doctor`, `agentctl status`, evidence reports.
- **Testing** — [testing reference](reference/testing.md): hermetic unit tests, policy tests, plugin tests, QEMU VM test classes, evidence runs.
- **Documentation** — [documentation policy](DOCUMENTATION.md).

## 7. Further Reading

- [CONTEXT.md](../CONTEXT.md): choose the governing boundary and evidence route for a change.
- [Onboarding reading path](onboarding/PLAN.md).
- [ADR index](adr/README.md) and [domain map](onboarding/08-adr-index.md).
- [README](../README.md): overview and quick start.
- [Original design specification](../spec/SPEC.md): target design.
