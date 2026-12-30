---
type: adr
title: "ADR-0002: The broker is the sole authority for agents, tokens, grants and quotas"
description: Record the broker as the single authority for identity and grants, with admin limited to peer UID 0.
tags: [adr, broker, authority, tokens, grants]
status: accepted
date: 2026-12-30
---

# ADR-0002: The broker is the sole authority for agents, tokens, grants and quotas

**Status:** Accepted
**Date:** 2026-12-30
**Confidence:** firm
**Depends-on:** none
**Constraints-established:** Agents, tokens, grants and quotas live in the broker (`agentosd`) state; admin operations require peer UID 0; a token acts for its own agent id unless it is the profile token; clients, plugins and cells do not create parallel authority paths.
**Supersedes:** none

## Context

The broker (`src/agentosd.py`) was introduced to give each agent its own session under its own Linux principal, with a grant store and quotas. The client (`agentos`), the DSH `agent_desktop` tool, the sandbox plugin and cells all call it. Nothing documented why the broker, rather than each caller, holds authority, or what a token may do.

## Decision

The broker is the single authority for agents, tokens, grants and quotas:

- the socket checks `SO_PEERCRED`; admin operations (`agent add|remove`, `grant add|revoke`, `doctor`) require peer UID 0;
- agent tokens are stored as SHA-256 hashes; a non-profile token may act only for its own agent id, the profile token may act for any agent id and is shared across same-UID DSH sessions (a known limitation);
- grants (`fs` ro/rw, `device`, `network`) are admin-only and passed to sessions by the controller;
- quotas are enforced by the broker (fleet and per-agent);
- callers pass `--agent-id` explicitly and read the JSON result; a transport `ok` is not an inner success.

## Consequences

- Every new client (plugin, cell, workflow) is an adapter over the same operations.
- A same-UID DSH session shares the profile token; per-agent isolation of tokens is future work.

## Constraints established

- No component may accept grants or create sessions without the broker path.
- The broker's operations are the contract owned by [the broker reference](../reference/broker.md).
