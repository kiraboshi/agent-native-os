# dsh-cell-agentctl — agentctl cells from DSH

A DSH bundle that adds:

- a **`cell` tool** (model-facing) that drives the `agentctl cell` controller
  CLI and returns its JSON, and
- the **`agentctl-cell` runtime skill** describing when and how to use it.

It is a thin wrapper: the tool shells out to `agentctl cell ...` on the
controller, so DSH agents and the operator share one state root and one audit
chain. It never invents its own store or widens a cell's isolation.

## Install

```sh
dsh plugin --profile <profile> add <path-to>/dsh/plugins/dsh-cell-agentctl
```

The row is inserted by `cordis.patch.yml` as `tool-cell`; no base row is
disabled. Config (optional):

| key | default | meaning |
| --- | --- | --- |
| `agentctl` | `agentctl` on PATH | controller executable |
| `root` | — | controller state root (`--root`) |

## Tool actions

`list`, `status`, `show`, `prompt`, `dsh_session`, `exec`, `create`, `start`,
`stop`, `destroy`, `provision`, `bootstrap`, `quota_show`, `doctor`.

- `prompt` sends a prompt to the cell's DSH root session (the acknowledged
  parent→cell control path); the session is created if missing.
- `exec` runs one command inside the cell's isolation boundary (diagnostics).
- `destroy` requires `confirm` equal to the cell id.

## Known limits

- Requires `agentctl` on PATH (or `agentctl:` in config) with a reachable
  controller state root.
- Long-running lifecycle calls (`start`, `bootstrap`) run under a 120 s
  timeout; the CLI's JSON error is returned as text rather than thrown.
