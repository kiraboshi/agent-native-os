---
type: reference
title: Broker and client reference
description: Contract of agentosd and agentos - agents, tokens, grants, quotas, session units.
tags: [reference, broker, agentosd, agentos, grants, quotas]
status: current
last_verified: 2026-12-30
depends_on: [adr/0002-broker-as-sole-authority]
---

# Broker and client reference

**Status:** Current contract
**Last verified:** 2026-12-30 — against `src/agentosd.py`, `src/agentos.py`, `systemd/agentosd.service`, `systemd/agentos-task@.service` and the broker quick start at `master` `8f99f7d`; not a live deployment check.
**Decision:** [ADR-0002](../adr/0002-broker-as-sole-authority.md).

Exact flags and defaults are owned by `src/agentos.py --help` and `src/agentosd.py`. The step-by-step quick start lives in the [README](../../README.md#quick-start-new-agent-broker).

## Responsibility

`agentosd` is the single authority for agents, tokens, grants and quotas ([ADR-0002](../adr/0002-broker-as-sole-authority.md)). It runs as a root systemd service on `/run/agent-native-os/broker.sock` (group `agentos`) with state in `<state-dir>/controller/state.db` (SQLite tables `agents`, `sessions`, `grants`). `agentos` is the JSON-over-socket client.

## Authentication and authority

- The socket checks `SO_PEERCRED`. Admin operations require peer UID 0.
- Tokens are stored as SHA-256 hashes. A non-profile token acts only for its own agent id; the `profile` token acts for any agent id.
- Pass `--agent-id` explicitly: without it the broker falls back to the token's own id (`dsh-profile` for the profile token), so two agents would share a session.
- The profile token lives at `~/.config/agent-native-os/token` (or `AGENTOS_TOKEN_FILE`) and is shared by same-UID DSH sessions — a known limit ([security model](../onboarding/11-security-model.md#known-limits)).

## Operations

| Group | Operations | Peer |
|---|---|---|
| Health | `health`, `identity` | any |
| Admin | `doctor`, `agent add\|list\|remove`, `grant add\|list\|revoke`, `revoke` | UID 0 |
| Session | `session ensure\|create\|start\|stop\|destroy\|status\|list\|cua\|exec\|demo`, `browser cdp`, `exec` | owner agent |
| Task | `task create\|list\|show` | owner agent |

## Grants and quotas

- Grant kinds: `fs` (`--value PATH --mode ro|rw`), `device` (`--value /dev/...`), `network` (`--value host`). Grants are admin-only and passed by the controller to the session as bwrap bind mounts, device binds or network mode.
- Quotas: fleet `--max-sessions` (default 8, `AGENTOS_MAX_SESSIONS` in `/etc/agent-native-os/broker.env`) and per-agent `--max-sessions` (default 1 for role `agent`, 100 for `profile`).
- `session ensure` is idempotent: one session per agent id.

## Session creation

`session ensure` starts `agentos-task@<session>.service`, which runs `agentctl create --network isolated --fail-closed --sandbox` with the agent's grants. The broker allocates the `agentos-<uid>` account (UID/GID 20000–29999), display and ports. `session stop` stops the unit and keeps the account and state; `session destroy` removes the account, state directory and DB row; `agent remove --force` destroys the agent's sessions first.

## Results and audit

Every operation is audited to the central audit chain (`agentctl audit verify --central`). Clients read the JSON result: the broker call can be `ok: true` while the wrapped command failed — check `result.ok` / `result.exit` and `result.stdout` / `result.stderr`.

## Related

[Controller](controller.md) · [Isolation](isolation.md) · [Diagram 001](../diagrams/001-broker-session-lifecycle.md) · [Provisioning runbook](operations/provisioning.md)
