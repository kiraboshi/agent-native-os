---
type: guide
title: Agent instructions
description: Repository working instructions - git workflow, broker quick start, testing safety and documentation obligations.
tags: [agents, instructions, workflow, testing]
status: current
last_verified: 2026-12-30
---

# Agent instructions

Use these instructions for direct work in this checkout. For what governs a change, read
[CONTEXT.md](CONTEXT.md); the [constitution](docs/constitution.md) and the
[documentation framework](docs/DOCUMENTATION.md) are the binding standards, and
[development governance](docs/reference/development-governance.md) defines change classes and closure.

## Git workflow: one isolated worktree and branch per task

`master` is integration-only. Never commit or push directly to `master` from an
agent workspace or a shared checkout. Every task lands through a pull request.

1. Start from a fresh `origin/master`:

       git fetch origin

2. Create an isolated worktree on a new branch for your task — one worktree and
   one branch per task/agent. Do not reuse another agent's worktree or branch,
   and do not switch branches in a shared checkout.

   - With DSH's worktree tools (`Change requests & worktrees` enabled):

         enter_worktree({ name: "<agent>-<task>" })

     This creates the checkout under `.agents/worktrees/<name>` and enters it.
   - Otherwise:

         git worktree add .agents/worktrees/<agent>-<task> -b <agent>/<task> origin/master

3. Do all edits, builds and tests inside that worktree, and commit there.

4. Push the branch and open a PR against `master`:

       git push -u origin <agent>/<task>
       gh pr create --base master --fill

   Never push `master` directly, and never force-push a shared branch.

5. If `origin/master` moves, rebase your branch inside your worktree:

       git fetch origin && git rebase origin/master

   Resolve conflicts there, then update the PR.

6. After the PR merges, clean up: `exit_worktree()` if you entered with the DSH
   tool, otherwise `git worktree remove .agents/worktrees/<name>` and
   `git branch -d <agent>/<task>`. Delete the remote branch if it remains.

Notes:

- The main checkout stays on `master` and clean; use it only to fetch/pull and
  to create or remove worktrees.
- `.agents/worktrees/` is the worktree pool and is ignored by Git.
- Branch names use `<agent>/<short-task>`, for example `lead/agents-md-worktree-rule`
  or `cell/comms-fabric`.
- Multiple agents may share this repository. Run `git worktree list` and
  `git fetch origin` before starting, and claim your branch name so two agents
  do not collide.
- Never edit files in another agent's worktree or checkout; coordinate with the
  owning agent instead (a session message or a PR comment).
- The same rule applies to any other clone of this repository: before starting
  work, move to a worktree and branch as above; never work on `master` in a
  clone other agents use.

## Quick start: new agent (broker)

Prerequisites: the host broker is provisioned (`sudo scripts/provision-host.sh --apply`), `agentos` is on `PATH` (or use `./bin/agentos` from a checkout), and the controller user is in the `agentos` group with a token at `~/.config/agent-native-os/token` (or `AGENTOS_TOKEN_FILE`).

```sh
agentos health                                  # broker up? prints ok, version, sessions/max_sessions
agentos --agent-id <your-id> identity           # who am I? agent_id, role, grants, sessions
agentos --agent-id <your-id> session ensure --label "my desktop"
# -> read JSON: session.id (e.g. session-203), status "running"; one session per agent id, ensure is idempotent
agentos --agent-id <your-id> session status     # omit --session for your agent's current session; or --session session-203
agentos --agent-id <your-id> session exec --session session-203 -- sh -c 'id; pwd'
agentos --agent-id <your-id> session destroy --session session-203   # free the UID, display, ports and DB row
```

- **Pass `--agent-id` explicitly** (a CLI flag, not just an env var). A profile token can act for any agent id; without it the broker falls back to the token's own id (`dsh-profile`), so two agents would share one session. Non-profile tokens may only act for their own id.
- **Read the JSON result.** `agentos` prints JSON and exits 0 when the broker request succeeded. `session exec` wraps the command: the broker call is `ok: true` even when the inner command failed — check `result.ok` / `result.exit` and read `result.stdout` / `result.stderr`. The same applies to `session cua` / `session demo` (`result.ok`). For scripts, pipe through `jq -e '.ok and (.result.ok // true)'`.
- **Safety limits.** Broker sessions are per-session UIDs with an isolated network namespace (loopback only) and a bubblewrap sandbox; no `/home`, no host display. Commands run in the session's own HOME (`/var/lib/agent-native-os/runtime/sessions/<sid>`), not your DSH workspace, unless an fs grant adds it. Grants (`fs` ro/rw, `device`, `network: host`) are admin-only (peer UID 0) — never widen isolation to get a task done; ask the human instead. The profile token is shared across same-UID agents. Use `agentos doctor` (admin) to check the broker, toolchain, socket, units and audit chain.
- **Agent tool path.** Inside DSH, use the `agent_desktop` tool (from the separate
  `@local/dsh-agent-native-os` bundle) rather than shelling out to `agentos`
  directly; it wraps `ensure`/`status`/`cua`/`demo`/`grant_list`/lifecycle and
  passes the DSH session id as the agent id. For confined shell execution use the
  `dsh-sandbox-agentos` bundle in this repo (`dsh/plugins/dsh-sandbox-agentos`;
  install with `dsh plugin --profile <p> add <path>`).
- **Testing without touching the live profile.** Use a scratch `DSH_HOME` inside
  your worktree (`.dsh-dev`) and a scratch profile (`--from-default-profile`);
  see the `dsh-agentos-integration` skill. Never install into `~/.dsh` as a side
  effect of a test, and destroy any broker session you created for a smoke test.

## Isolated testing

For tests that need a clean, disposable machine (provisioning, hardened demos,
desktop/browser checks), use the host-local QEMU test VM instead of this
machine's live desktop. Its location, access, lifecycle and fresh-build steps
are in the "Test VM (QEMU)" section of `README.md`.

## Documentation obligations

- Reconcile affected documents in the same change: the owning reference in `docs/reference/`, onboarding and
  diagrams that project it, `CONTEXT.md` routes, an ADR (`docs/adr/`, plus its index row) for a decision,
  and any skill that describes the contract.
- Give every maintained Markdown file OKF front matter (`type`, `title`, `description`, `tags`, `status`;
  `last_verified` where it describes implementation) as defined in the documentation framework.
- Run `python3 scripts/check-docs.py` before opening a PR. A structural pass is not approval; a successful
  agent turn is not closure.
