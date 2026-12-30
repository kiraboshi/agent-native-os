---
type: reference
title: DSH integration — plugins, bundles and skills
description: How DSH plugins and skills adapt DSH to the broker, sandbox and knowledge service without adding authority.
tags: [reference, dsh, plugins, skills, agent_desktop]
status: current
last_verified: 2026-12-30
---

# DSH integration — plugins, bundles and skills

**Status:** Current contract
**Last verified:** 2026-12-30 — plugin roles, test commands and skill/role/profile locations checked against `dsh/plugins/*/README.md` and `index.js`, `dsh/plugins/*/test/`, `dsh/cell-profile/`, `dsh/fleet-roles/`, `skills/`, `.agents/skills/` and `scripts/sync-skills.sh` at `master` `8f99f7d`.
**Decision:** [ADR-0002](../adr/0002-broker-as-sole-authority.md) — plugins are adapters over the broker contract.

Exact installation commands and plugin options are owned by each plugin's `README.md` and by DSH.

## Plugins in this repository

| Plugin | Role |
|---|---|
| `dsh/plugins/dsh-sandbox-agentos` | `ctx.sandbox` provider (prototype): confined shell execution through the broker (`agentos … exec` in the calling DSH session's broker session) |
| `dsh/plugins/dsh-sandbox-isolation-prompt` | static `sandbox-isolation` prompt section listing the tiers |
| `dsh/plugins/dsh-xmpp-wake` | event-driven wakes from the local XMPP fleet |
| `dsh/plugins/dsh-knowledge` | mounts `agentkb` as tools, skill, prompt section and memory wake |

The `agent_desktop` tool comes from the separate `@local/dsh-agent-native-os` bundle (a sibling checkout, not part of this repository); it wraps `ensure`/`status`/`cua`/`demo`/`grant_list`/lifecycle and passes the DSH session id as the agent id.

## Skills

- `.agents/skills/` — `dsh-agentos-integration` (scratch DSH profiles and test discipline), `ocaml-typesystem`, `sandbox-isolation`.
- `skills/knowledge/` — the knowledge skill (single source; `scripts/sync-skills.sh` installs it into the DSH, Codex, Pi and Omp skill roots); `dsh/plugins/dsh-knowledge/skills/knowledge/` is the plugin's copy.
- `dsh/fleet-roles/cell-lead.md` — role text seeded into cells.
- `dsh/cell-profile/` — the DSH profile patch and bundle list materialised into a cell.

Skills are independently consumed; a change to a contract they describe reconciles them in the same change ([development governance](development-governance.md#2-artifact-obligations)).

## Testing

Plugin tests run with `node --test` from the plugin directory (`npm test` in `dsh-knowledge`, `dsh-sandbox-agentos` and `dsh-xmpp-wake`; `dsh-sandbox-isolation-prompt` has no test directory). Never install into `~/.dsh` as a side effect of a test; use a scratch `DSH_HOME` inside the worktree.
