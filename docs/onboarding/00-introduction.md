---
type: onboarding
title: Introduction
description: What Agent Native OS is and how its parts relate.
tags: [onboarding, introduction, broker, session, sandbox]
status: current
last_verified: 2026-12-30
---

# Introduction

Agent Native OS is an **agent-native OS interface**: an agent owns an isolated desktop session and acts on it through an explicit contract, instead of sharing the human's desktop. Three contracts make up the interface: agent → OS (inspect and act on windows, controls, browsers, files, services), OS → agent (events, ownership, crash and update triggers) and human ↔ agent (presence, approvals, handoff). This repository is the P0 prototype of the first contract and the authority model behind it.

## The parts

- **Broker** (`agentosd` + `agentos`): agents, tokens, grants, quotas, per-session Linux accounts, systemd task units. It is the only authority. [Reference](../reference/broker.md).
- **Controller** (`agentctl`): creates and runs a session — private Xvfb display, window manager, Chromium, private D-Bus, bounded CUA runtimes — and owns approvals, audit and evidence. [Reference](../reference/controller.md).
- **Sandbox**: one policy document materialised by three backends (display, QEMU, unkernel). [Reference](../reference/sandbox.md).
- **Cells**: commissioned isolated agent systems with their own network, comms fabric and quota. [Cell spec](../../spec/cell.md), [gap analysis](../notes/cell-spec-gap.md).
- **llmproxy**: the in-house LLM gateway and per-cell quota proxy. [Reference](../reference/llmproxy.md).
- **Knowledge system**: the library and session-memory service behind the DSH knowledge plugin. [Reference](../reference/knowledge-system.md).

## Two planes

The control plane (broker and controller) owns identity, authority and lifecycle. The execution plane (sessions, sandbox backends, cells, gateway) does work under the authority the control plane created. A session never inherits the human's display, HOME or credentials; same-UID mode is fault containment, not a security boundary.

## Reading on

[Glossary](01-glossary.md) → [Architecture](02-architecture.md) → [Security model](11-security-model.md) → [ADR domain map](08-adr-index.md).
