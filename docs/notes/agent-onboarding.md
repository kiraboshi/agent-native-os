---
type: note
title: Agent onboarding notes (broker sessions)
description: Verified facts for a new DSH agent that needs a desktop session from the broker.
tags: [agentos, broker, onboarding, dsh, sessions]
links:
  agentos: [doc:docs/notes/agent-onboarding]
last_verified: 2026-12-30
status: current
---

# Agent onboarding notes (broker sessions)

Short, verified facts for a new DSH agent that needs a desktop session. The
same quick start lives in `README.md` and `AGENTS.md`.

## What was verified (2026-12-30, this host, broker running)

- `agentos health` → `{"ok": true, "service": "agentosd", "version": "0.1.0", "sessions": N, "max_sessions": 8}`.
- `agentos identity` (no `--agent-id`) → `agent_id: "dsh-profile"`, `role: "profile"`,
  `max_sessions: 8`; `agentos identity --agent-id test-id` → `agent_id: "test-id"`
  with `profile_id: "dsh-profile"`. A profile token acts for any agent id; the
  agent id is a top-level CLI flag (`agentos --agent-id <id> ...`) or a
  subcommand flag (`session ensure|status|exec --agent-id`).
- `agentos --agent-id <id> session ensure --label ...` creates and starts the
  session through `systemctl start agentos-task@<sid>.service`, returns
  `{"ok": true, "session": {id, status: "running", ...}}`. One session per agent
  id; `ensure` is idempotent.
- `agentos --agent-id <id> session status` (no `--session`) reports the agent's
  session; `--session <sid>` reports a specific one.
- `agentos --agent-id <id> session exec --session <sid> -- sh -c 'echo hi; exit 3'`
  printed `{"ok": true, "result": {"ok": false, "exit": 3, "stdout": "hi\n", ...}}`
  and **exited 0**: check `result.ok` / `result.exit`, not the CLI exit code.
- `agentos --agent-id <id> session destroy --session <sid>` removed the
  session (UID, display, ports, DB row).
- `agentos session exec` takes `--session` then `-- <cmd...>` (also
  `agentos exec --session`). `session ensure|status|exec|...` also accept
  `--agent-id` as a subcommand option; the top-level `--agent-id` before the
  subcommand is the general form used above.
- `agentctl commands --json` and `agentctl capabilities --json` exit 2 (invalid
  choice): those commands do not exist. `agentctl --help` lists the real set.
- `@local/dsh-agent-native-os` (the `agent_desktop` tool) is a separate
  workspace checkout at `../dsh-agent-native-os`, not part of this repository.
  This repo ships `dsh/plugins/dsh-sandbox-agentos`,
  `dsh/plugins/dsh-sandbox-isolation-prompt` and `dsh/plugins/dsh-xmpp-wake`.
- `sandbox/config.py` unit tests: `python3 -m unittest discover -s sandbox -p 'test_*.py'`
  → 18 tests OK.

## Quotas and network

- Fleet quota: broker `--max-sessions` (default 8), written to
  `/etc/agent-native-os/broker.env` as `AGENTOS_MAX_SESSIONS` by
  `scripts/provision-host.sh --max-sessions`.
- Per-agent quota: `agent add --max-sessions` (default 1 for role `agent`, 100
  for role `profile`).
- Isolated sessions get an unshared netns with only `lo`, plus (display tier)
  the nftables `inet agentos_egress` output chain loaded at `agentctl start`
  (code path: `apply_egress_policy`; not re-verified live in this pass —
  `/var/lib/agent-native-os/runtime` is root-only for this user). `network: host`
  grants are admin-only (peer UID 0).

## Discoverability of the skills

DSH's skill-filesystem provider scans `<projectRoot>/.agents/skills` (project
root = nearest ancestor with `.git`) and `<DSH_HOME>/skills` (default
`~/.dsh/skills`), and watches them. Both skills (`dsh-agentos-integration`,
`sandbox-isolation`) live in this repo's `.agents/skills/`, so they appear in
the catalog for any DSH session whose workspace is inside this repository
(including worktrees under `.agents/worktrees/<name>`). Sessions in other
workspaces do not see them; install a copy/symlink into `~/.dsh/skills/<name>/SKILL.md`
or configure `customSkillDirs` in the profile — the user does this, tests must
not touch the live `~/.dsh`.

## Scratch-home test loop

See `.agents/skills/dsh-agentos-integration/SKILL.md` ("Isolated test loop"):
`DSH_HOME=<worktree>/.dsh-dev`, `dsh --profile scratch --from-default-profile
headless --dump-config`, `dsh plugin --profile scratch add <path>`, and destroy
any broker session created for the smoke test.
