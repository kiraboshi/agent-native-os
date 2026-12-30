---
name: dsh-agentos-integration
description: "Extend DeepSeek Harness (DSH) so its capabilities fit agent-native-os — sandbox, shell, filesystem, execution hosts, tools, and skills — through profile bundles rather than harness source changes. Covers choosing the right seam, the bundle shape (disable the base row, insert the provider), peer-dependency resolution for harness packages, fail-closed error routing, the agentos broker contract, and the isolated worktree/scratch-home test loop. Use when adding or changing a DSH plugin or bundle in this repo, wiring agentos into DSH, or deciding which seam a new capability should replace."
type: guide
title: dsh-agentos-integration skill
tags: [skill, dsh-agentos-integration]
status: current
last_verified: 2026-12-30
---

# DSH ↔ agent-native-os integration

This repo extends DSH through **bundles** — profile patch layers and plugin
packages — not by editing the harness. `dsh-doc` owns the DSH facts (Cordis,
bundle manifest, templates, upgrades); this skill is the opinionated view for
agent-native-os: which seam to take, how to shape the bundle, and how to test
it without touching the live profile.

## Rules

1. **Prefer seams; never patch harness source.** Every DSH capability is a
   Cordis service. Replace a provider by disabling its row in
   `cordis.patch.yml` and inserting yours. Verified on `ctx.sandbox`:
   `dsh-base` mounts `@deepseek-ai/dsh-sandbox-local` on the `sandbox` row;
   `dsh/plugins/dsh-sandbox-agentos` disables that row and inserts its provider.
2. **One seam per plugin.** A plugin that provides `sandbox` does not also
   register tools, prompt sections, or skills. Leave consumers
   (`bash-sandbox`, `fs-sandbox`, `tool-bash`) untouched so they keep working
   for every provider.
3. **Fail closed.** A provider that cannot reach its backend throws the
   harness `SandboxUnavailableError` (`SANDBOX_UNAVAILABLE`) — never falls back
   to running the command unconfined. `dsh-tool-bash` routes on
   `error.code` and offers the standard escalation hint.
4. **No side effects on the live profile while testing.** Use a scratch
   `DSH_HOME` inside the worktree (recipe below). Only the user installs into
   a real profile.
5. **One worktree + branch per task; PRs only** (repo `AGENTS.md`).

## Which seam

| Need | Seam | Notes |
| --- | --- | --- |
| Confine a command in the same host world (argv wrapping) | `ctx.sandbox` | `confine(argv, policy)` → `ConfinedArgv`; verified with the agentos broker |
| Run a command in a different machine/session | `ctx.shell` / `ctx.fs` (exec-host) | whole-environment isolation, not just confinement |
| Remote/guest execution handles | `ctx.execHosts` | experimental; providers contribute handles and transports |
| Add a model-facing capability | `ctx.tools.register()` | tool plugin; `dsh-tool-bash` shows the pattern |
| Add a skill | `.agents/skills/<name>/SKILL.md` in the repo, or `ctx.skills.register()` in a bundle | repo skills are discovered from the project root; runtime skills via `ctx.skills.register({name, description, content})` (the `dsh-cua` precedent) |
| Policy / approval / config | `ctx.sandboxPolicy`, `ctx.approval`, plugin `Config` | put tunables in the plugin `Config` so the user's patch layer survives upgrades |

Seam map: the running installation's `docs/capability-seams.md` (generated)
lists every `seam`/`core` service and its known providers and consumers.

## Bundle shape (verified)

```
dsh/plugins/<name>/
  package.json        # @local/<name>, type: module, engines.dsh, dsh.bundle.patch
  cordis.patch.yml    # disable base row + insert provider
  index.js            # ESM: export name, apply(ctx, config)
  README.md           # install, contract, known limits
  icon.svg
  test/*.test.js      # node --test; no DSH/broker needed
```

`cordis.patch.yml` cannot rename a row (`name` asserts the existing name);
disable and insert instead:

```yaml
- id: sandbox
  name: '@deepseek-ai/dsh-sandbox-local'
  disabled: true
- insert:
    - id: sandbox-agentos
      name: '@local/dsh-sandbox-agentos'
      config: {}
```

Register the service with `ctx.provide('<service>', provider)`; Cordis throws
if the service is already registered, which is why the base row must be
disabled. Consumers are structural — they call methods, not `instanceof`.

## Harness packages from a linked bundle

A linked bundle cannot `import '@deepseek-ai/dsh-sandbox'` unless it declares
the peer. DSH's runtime resolver routes the import to the installation copy
through the linked-directory peer lookup:

```json
"peerDependencies": { "@deepseek-ai/dsh-sandbox": "0.3.0-rc.5" }
```

Verified: with the peer declared, a linked bundle resolved the real
`SandboxUnavailableError`/`SandboxProvider` classes; without DSH's resolver
(plain `node --test`) keep a same-shaped fallback carrying the same `code`.

## Agentos broker contract

- The DSH session id is the broker **agent id** (same mapping as
  `dsh-agent-native-os`).
- `confine()` lazily runs `agentos session ensure` (idempotent, one broker
  session per agent id), then returns
  `agentos --agent-id <dsh session id> exec --session <sid> --timeout <secs> -- <argv...>`.
  Pass the agent id as a **CLI flag**, not env: the confined executor spawns
  the argv with its own environment snapshot.
- Broker socket: `AGENTOS_BROKER_SOCKET`, else `/run/agent-native-os/broker.sock`,
  else `~/.config/agent-native-os/broker.sock`. Token:
  `AGENTOS_TOKEN_FILE` or `~/.config/agent-native-os/token`. The `profile` role
  can act for any agent id; admin ops need peer UID 0.
- `session.exec` returns JSON wrapping the command result; the broker CLI exits
  0 even when the inner command fails. `workdir` is not honored inside the
  session and the DSH workspace is not mounted unless an fs grant exists.
- Limits to record, not hide: shared profile token across same-UID sessions,
  `fs-sandbox` writes still on the host, desktop session per DSH session.

## Isolated test loop (verified)

Everything happens inside the task worktree; the live `~/.dsh` stays untouched
(it may even be read-only in the agent sandbox).

```sh
WT=<repo>/.agents/worktrees/<agent>-<task>
mkdir -p "$WT/.dsh-dev/runtime" && chmod 700 "$WT/.dsh-dev/runtime"
# scratch profile in a scratch DSH home
DSH_HOME="$WT/.dsh-dev" dsh --profile scratch --from-default-profile headless --dump-config >/dev/null
# pnpm under a restricted sandbox: writable runtime dir + writable store
printf 'storeDir: %s\n' "$WT/.dsh-dev/pnpm-store" >> "$WT/.dsh-dev/profiles/scratch/pnpm-workspace.yaml"
XDG_RUNTIME_DIR="$WT/.dsh-dev/runtime" DSH_HOME="$WT/.dsh-dev" \
  dsh plugin --profile scratch add "$WT/dsh/plugins/<name>"
DSH_HOME="$WT/.dsh-dev" dsh --profile scratch --dump-config   # check rows
```

- pnpm 12 puts operation locks in `XDG_RUNTIME_DIR`; if `/tmp` is blocked,
  point it at a writable dir. Its default store may be read-only — set
  `storeDir:` in the scratch profile's `pnpm-workspace.yaml`.
- One-off composition checks: `dsh --profile <p> --patch <overlay.yml> --dump-config`.
- Unit tests: `node --test` in the plugin (fallback error class, no broker).
- Live smoke: boot headless in the scratch home; then **destroy the test
  broker session** (`agentos --agent-id <sid> session destroy`) and delete the
  scratch home.
- Never install into the live profile or `~/.dsh` as a side effect of testing.

## Checklist for a new provider bundle

- [ ] Seam chosen from the table; consumers untouched.
- [ ] `cordis.patch.yml` disables the base row and inserts the provider.
- [ ] `package.json`: `dsh.bundle.patch`, `engines.dsh`, peers for harness imports.
- [ ] Errors fail closed with the harness error class/code.
- [ ] Unit tests pass; isolated `--dump-config` shows the expected rows.
- [ ] Live smoke in the scratch home; test session destroyed.
- [ ] README: install, contract, known limits.
- [ ] Commit in the worktree; push; PR to `master`; clean up after merge.
