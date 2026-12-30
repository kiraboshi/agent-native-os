---
type: note
title: Agent registry as declared intended state
description: Prototype schema and reconciler for declaring which agents/teams should exist and comparing that against installed state; channels are independent.
tags: [agentctl, registry, reconciler, drift, comms, xmpp, msgboard]
status: implemented (OCaml agentctl, read-write reconciler)
---

# Agent registry as declared intended state

The registry is a **declaration of intended state**: which agents and teams
should exist, with which preset, identity, channels and wake path. A read-only
reconciler compares the declaration with what is installed, configured and
operational, and reports drift. It is meant to catch gaps like "the maintenance
team declares a plugin-team owner, but no plugin-team agent is installed"
before a handoff fails.

Companion note: [agent-channels-decoupling.md](agent-channels-decoupling.md)
describes how comms channels (msgboard, XMPP) are declared and run
independently. This note uses that model.

## Where it lives

- The reconciler is a module in the OCaml `agentctl` package
  (`ocaml/agentctl/lib/registry*.ml`), registered as
  `agentctl registry check` once the top-level CLI lives in OCaml. It is not
  written in Python; the Python controller is being migrated to OCaml
  (`docs/notes/agentctl-ocaml-migration.md`).
- The declaration file is versioned in this repo: `registry/agents.json`.
  JSON, not YAML, because `yojson` is already an `agentctl` dependency and the
  package has no YAML library.
- `check` and `plan` are read-only. `apply` is the read-write reconciler: it
  creates missing msgboard principals, XMPP accounts, wake tasks and installs
  declared bundles into the profile (via `dsh plugin add`). It never deletes
  anything without an explicit prune and never prints credentials.

## Schema (v1)

```json
{
  "version": 1,
  "teams": {
    "maintenance": {
      "bundle": "maintenance-team",
      "owners_of": ["dsh-maintenance"]
    },
    "plugin-team": {
      "bundle": "plugin-team",
      "owners_of": ["plugin-packages"]
    }
  },
  "agents": [
    {
      "id": "maintenance-lead",
      "team": "maintenance",
      "status": "installed",
      "preset": "maintenance-lead",
      "bundle": "maintenance-team",
      "owns": ["dsh-maintenance"],
      "channels": {
        "msgboard": { "principal": "maintenance-lead" },
        "xmpp": {
          "account": "maintenance-lead@localhost",
          "wake": { "task": "XMPP wake (maintenance-lead)" }
        }
      }
    },
    {
      "id": "plugin-maintainer",
      "team": "plugin-team",
      "status": "placeholder",
      "preset": "plugin-maintainer",
      "bundle": "plugin-team",
      "owns": ["plugin-packages"],
      "channels": {
        "msgboard": { "principal": "plugin-maintainer" },
        "xmpp": {
          "account": "plugin-maintainer@localhost",
          "wake": { "task": "XMPP wake (plugin-maintainer)" }
        }
      }
    }
  ]
}
```

Fields:

| Field | Meaning |
|---|---|
| `id` | Agent name, unique in the file. |
| `team` | Key in `teams`; informational for the report. |
| `status` | `installed` (expected to exist) or `placeholder` (declared owner that is **not yet installed**; its failures are the expected drift). |
| `preset` | DSH preset id the agent runs with. |
| `bundle` | DSH bundle / plugin package that provides the preset. |
| `owns` | Areas the agent is responsible for (advisory; matches team `owners_of`). |
| `channels` | Optional, per-channel identity. Each channel is independent (see below). |

Channels are a map of channel name → declaration. A channel that is not
declared is **not checked** and reported as `not_declared`; it is not a
failure. Known channels:

- `msgboard`: `principal` (msgboard principal name).
- `xmpp`: `account` (JID) and optional `wake` (`{ "task": "<schedule task title>" }`
  or `{ "instance": "<xmpp-wake instance id>" }`).

A wake path may also be declared at the agent level as `wake: {"schedule": "<task id>"}`
for agents that are woken by something other than XMPP.

## Checks and semantics

Each check reports `PASS`, `FAIL` or `UNKNOWN`, with evidence (a file path and
line, or a command and its exit code). Presence is a `WARN` and never changes
the exit code.

Per agent:

| Layer | Check | PASS when | Evidence |
|---|---|---|---|
| preset | `preset.installed` | The preset id appears in the profile's `--dump-config` output or the profile's preset list. | `dsh --profile web --dump-config` output, exit code. |
| bundle | `bundle.listed` | The bundle is in `dsh.profile.bundles` of the profile config. | profile `cordis.patch.yml`, line. |
| profile | `profile.clean` | `dsh --profile web --dump-config` exits 0 with no config errors. | command and exit code. |
| msgboard | `msgboard.principal` | The principal exists and is not disabled. | msgboard `GET /v1/principals` (HTTP status); no token in output. |
| xmpp | `xmpp.account` | The account exists. | `~/.config/agent-xmpp/accounts.json` (key present), or `prosodyctl` in a cell. |
| wake | `wake.active` | The declared wake path exists and is active: schedule task enabled, or xmpp-wake instance present. | `~/.dsh/storages/schedule.json`, line; or xmpp-wake state. |
| session | `session.exists` | A session directory for the agent exists. | `~/.dsh/sessions/<...>` path. |
| presence | `presence.online` | **WARN only.** The principal or account is currently connected. | msgboard `/v1/presence`, XMPP roster. |

Rules:

- A channel that is not declared is reported as `not_declared` (informational,
  not a failure). Channels are never required to co-exist.
- A `placeholder` agent's `FAIL`s are reported normally; the report marks the
  agent `expected_missing: true` so the maintenance check can tell intended
  drift from accidental drift.
- A check that cannot be performed (no API, missing tool, no token) is
  `UNKNOWN`, not `FAIL`. Example: there is no preset-list API other than
  `--dump-config`.
- Exit code: `0` if no `FAIL`; non-zero if any `FAIL`. `WARN` and `UNKNOWN`
  do not change the exit code.

## Output

The report is JSON, sorted deterministically (agents by id, checks in a fixed
order) so it can be diffed across runs:

```json
{
  "registry": "registry/agents.json",
  "registry_version": 1,
  "generated_at": null,
  "summary": { "pass": 9, "fail": 6, "unknown": 1, "warn": 0 },
  "agents": [
    {
      "id": "plugin-maintainer",
      "team": "plugin-team",
      "status": "placeholder",
      "expected_missing": true,
      "checks": [
        { "layer": "preset", "check": "preset.installed", "result": "FAIL",
          "evidence": "dsh --profile web --dump-config: preset id not present (exit 0)" },
        { "layer": "msgboard", "check": "msgboard.principal", "result": "FAIL",
          "evidence": "GET /v1/principals: plugin-maintainer absent (HTTP 200)" }
      ]
    }
  ]
}
```

`generated_at` is left `null` by default so the report stays diff-stable; pass
`--timestamp` to include it. A short human table is printed when `--json` is
not given.

## How to run

```
agentctl registry check [--registry registry/agents.json] [--cell <cell-id>] [--root <dir>] [--json]
agentctl registry plan  [--registry registry/agents.json] [--cell <cell-id>] [--json]
agentctl registry apply [--registry registry/agents.json] [--cell <cell-id>] [--dry-run] [--json]
```

- Without `--cell`, checks read the host's surfaces (read-only).
- With `--cell`, the cell's own comms and DSH state are used where present;
  each check's evidence names its source as `host` or `cell`.
- Never prints or stores credentials (msgboard tokens, XMPP passwords,
  `~/.dsh/.credentials.yaml`).

## Known limits

- **Presets are not sandboxes.** A declared preset says which DSH preset the
  agent should use; it does not isolate the agent. Isolation is the cell/OS
  boundary's job.
- **Presence is transient.** Online/offline is a `WARN` and is not intended
  state.
- **Capability ownership is advisory.** `owns` and `owners_of` describe who is
  responsible for an area; the reconciler does not enforce that the owner
  actually has the capability.
- **No preset-list API.** Preset installation is inferred from
  `--dump-config` and the profile's preset configuration.
- **A placeholder is supposed to fail.** Its failures are the test case for
  the reconciler; the maintenance check should report them as intended drift
  until the agent is installed and its `status` changes to `installed`.

## Implemented scope

- `registry/agents.json` with the maintenance team (maintenance-lead,
  operator, verifier as declared by the maintenance-team bundle) and a
  `plugin-team` entry with a `plugin-maintainer` placeholder.
- `agentctl registry check|plan|apply` in the OCaml `agentctl`
  (`ocaml/agentctl/lib/registry.ml`), with JSON and table output, `--cell`
  scoping and `--dry-run`.
- `apply` creates missing msgboard principals (invite via the board API),
  XMPP accounts (`prosodyctl` + 0600 account store), wake tasks (rrule task in
  the DSH schedule storage) and installs declared bundles (`dsh plugin add`).
- Tests: `test_dsl_registry`, `test_dsl_parity`, `test_registry_apply` (wake
  task idempotency, msgboard invite against a local mock, no token in output).
- A dry-run demonstration inside an `agentctl` cell showing one passing
  maintenance agent and the failing `plugin-team` placeholder.
