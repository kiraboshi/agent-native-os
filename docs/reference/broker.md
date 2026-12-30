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
**Last verified:** 2026-12-30 — checked against `src/agentosd.py`, `src/agentos.py`, `src/agentctl.py` (create/start/stop/destroy, audit), `systemd/agentosd.service`, `systemd/agentos-task@.service`, `scripts/provision-host.sh` and the broker quick start at `master` `8f99f7d`; not a live deployment check.
**Decision:** [ADR-0002](../adr/0002-broker-as-sole-authority.md).

Exact flags and defaults are owned by `src/agentos.py --help` and `src/agentosd.py`. The step-by-step quick start lives in the [README](../../README.md#quick-start-new-agent-broker).

## Responsibility

`agentosd` is the single authority for agents, tokens, grants and quotas ([ADR-0002](../adr/0002-broker-as-sole-authority.md)). It runs as a root systemd service on `/run/agent-native-os/broker.sock` (group `agentos`) with state in `<state-dir>/controller/state.db` (SQLite tables `agents`, `sessions`, `grants`). `agentos` is the JSON-over-socket client.

## Authentication and authority

- The socket checks `SO_PEERCRED`. Admin operations (`doctor`, `agent *`, `grant add|revoke`, and `grant list` without a token) require peer UID 0.
- Tokens are stored as SHA-256 hashes. A non-profile token acts only for its own agent id; the `profile` token acts for any agent id.
- Pass `--agent-id` explicitly: without it the broker falls back to the token's own id (`dsh-profile` for the profile token), so two agents would share a session.
- The profile token lives at `~/.config/agent-native-os/token` (override with `AGENTOS_TOKEN_FILE`; `AGENTOS_TOKEN` or `--token` also work) and is shared by same-UID DSH sessions — a known limit ([security model](../onboarding/11-security-model.md#known-limits)).

## Operations

| Group | Operations | Peer |
|---|---|---|
| Health | `health`, `identity [show\|init-personal]` (`init-personal` adds the `personal` profile agent, UID 0) | any |
| Admin | `doctor`, `agent add\|list\|remove`, `grant add\|list\|revoke`, `revoke` | UID 0 |
| Session | `session ensure\|create\|start\|stop\|destroy\|status\|list\|cua\|exec\|demo`, `browser cdp`, `exec` | owner agent |
| Task | `task create\|list\|show` (aliases for `session ensure`, `session list`, `session status`) | owner agent |

## Grants and quotas

- Grant kinds: `fs` (`--value PATH --mode ro|rw`), `device` (`--value /dev/...`), `network` (`--value host` or `isolated`). Grants are admin-only and passed by the controller to the session as bwrap bind mounts, device binds or network mode; `network isolated` matches the default (only `host` switches the session to host networking).
- Quotas: fleet `--max-sessions` (default 8, `AGENTOS_MAX_SESSIONS` in `/etc/agent-native-os/broker.env`) and per-agent `--max-sessions` (default 1 for role `agent`, 100 for `profile`).
- `session ensure` is idempotent: one session per agent id (if it exists, `ensure` returns it and starts it; `session create` returns it without starting).

## Session creation

`session ensure` creates the session (one `agentctl create --network isolated --fail-closed --sandbox` with the agent's grants; network is `host` only when a `network host` grant applies) and starts it through `agentos-task@<session>.service`, which runs `agentctl task --session <session>`. The broker allocates the `agentos-<uid>` account (UID/GID 20000–29999), display and ports. `session stop` stops the unit and keeps the account and state; `session destroy` removes the account, state directory and DB row; `agent remove --force` destroys the agent's sessions first.

## Results and audit

Every operation is audited to the central audit chain (`agentctl audit verify --central`); the broker's own `audit()` logs and continues if the write fails (`health` is not audited). Clients read the JSON result: the broker call can be `ok: true` while the wrapped command failed — check `result.ok` / `result.exit` (or `result._exit` for `session cua`) and `result.stdout` / `result.stderr`. `agentos` exits 1 when the broker call itself is `ok: false`.

## Related

[Controller](controller.md) · [Isolation](isolation.md) · [Diagram 001](../diagrams/001-broker-session-lifecycle.md) · [Provisioning runbook](operations/provisioning.md)
