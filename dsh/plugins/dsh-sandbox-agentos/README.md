---
type: guide
title: dsh-sandbox-agentos
description: DSH plugin: ctx.sandbox provider for confined shell execution.
tags: [dsh, plugin, sandbox]
status: current
last_verified: 2026-12-30
---

# Agentos sandbox provider for DSH (prototype)

`@local/dsh-sandbox-agentos` swaps the DSH `ctx.sandbox` provider from the
local bwrap/Landlock runner to the **agentosd broker**. Confined shell commands
then run inside the calling DSH session's agentos session: a per-session Linux
UID (`agentos-<uid>`), bubblewrap mount sandbox, and an isolated network
namespace (loopback only).

## How it plugs in

DSH's `dsh-base` bundle mounts `@deepseek-ai/dsh-sandbox-local` on the
`sandbox` row, and `dsh-bash-sandbox` consumes `ctx.sandbox.confine()`.
Cordis allows one provider per service, so the bundle patch:

1. disables the base `sandbox` row (`@deepseek-ai/dsh-sandbox-local`);
2. inserts this plugin, which calls `ctx.provide('sandbox', provider)`.

`sandbox-policy`, `bash-sandbox` and `fs-sandbox` stay unchanged.

## What `confine()` does

For a call carrying `policy.sessionId` (the DSH session id, which is also the
broker agent id):

1. `agentos session ensure` — creates and starts that agent's broker session
   lazily on first use (one session per agent id, broker-enforced).
2. Returns the argv
   `agentos --agent-id <dsh session id> exec --session <sid> --timeout <secs> -- <argv...>`.
   The agent id is a CLI flag rather than an environment variable because the
   confined executor spawns the argv with its own environment snapshot.

Every broker failure throws `SandboxUnavailableError` (`SANDBOX_UNAVAILABLE`):
the bash tool reports the refusal and the command **never runs unconfined**.
The broker's bwrap/setpriv/nsenter wrapper (`agentctl exec`) provides the
actual isolation.

## Prerequisites

- The host broker from `agent-native-os` is provisioned
  (`/run/agent-native-os/broker.sock`, `~/.config/agent-native-os/token`,
  `agentos` on `PATH`).
- The DSH process is in the `agentos` group or otherwise able to open the
  broker socket.
- The DSH session id is passed to the broker as the agent id; the profile
  token must be allowed to create sessions for it (the broker's `profile`
  role can).

## Install (prototype)

Add this directory as a bundle to a profile, e.g.:

```sh
dsh plugin --profile <p> add /path/to/dsh/plugins/dsh-sandbox-agentos
```

The bundle patch applies after `dsh-base`, so the `sandbox` row is disabled
and the agentos provider is inserted.

## Error class and the peer dependency

The provider throws the harness's real `SandboxUnavailableError`
(`SANDBOX_UNAVAILABLE`) so `dsh-tool-bash` routes it like any other missing
runner (and offers the standard escalation hint).  That class comes from
`@deepseek-ai/dsh-sandbox`, declared as a `peerDependencies` entry:

```json
"peerDependencies": { "@deepseek-ai/dsh-sandbox": "0.3.0-rc.5" }
```

A linked bundle that declares the peer resolves the import to the runtime's
installation copy through DSH's linked-directory peer lookup.  Without DSH's
runtime resolver (plain `node --test`), the plugin falls back to a
same-shaped local error carrying `code: 'SANDBOX_UNAVAILABLE'`.

Verified on DSH 0.3.0-rc.5: a headless run with the bundle linked into the
profile reported `name: SandboxUnavailableError`, `code: SANDBOX_UNAVAILABLE`
for a bogus broker socket; the model's `danger-full-access` retry was refused
(`SANDBOX_ESCALATION_UNAVAILABLE`).

## Known limits (prototype)

- **Workspace is not mounted into the broker session.** The session has its
  own HOME and working directory
  (`/var/lib/agent-native-os/runtime/sessions/<sid>`); the DSH workspace is
  not visible unless an fs grant is added. `workdir` is not honored inside
  the session.
- **Shared profile token.** Same-UID DSH sessions share
  `~/.config/agent-native-os/token` (see the agentos README); per-session
  tokens are a broker-side follow-up.
- **`fs-sandbox` writes still happen on the host.** Only shell execution is
  routed through the broker in this prototype; file mutations are not
  broker-confined.
- **Only one broker session per DSH session id.** The broker enforces this;
  `session.ensure` is idempotent.
- **`fs-sandbox`/`bash-sandbox` behavior is unchanged**; the provider only
  changes what argv `confine()` returns and what enforcement/denial facts it
  reports.
