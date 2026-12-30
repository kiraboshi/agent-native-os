# dsh-cell-agentctl — agentctl cells from DSH

A DSH bundle that adds:

- a **`cell` tool** (model-facing) that calls the controller's cell API and
  returns its JSON, and
- the **`agentctl-cell` runtime skill** describing when and how to use it.

It calls the controller's Python cell API directly (`agentctl_cell.cell_api`)
through one long-lived JSON-lines worker (`src/agentctl_cell_api.py`) — no
`agentctl` CLI subprocess per call. DSH agents and the operator share one state
root and one audit chain; the tool never invents its own store or widens a
cell's isolation.

## Install

```sh
dsh plugin --profile <profile> add <path-to>/dsh/plugins/dsh-cell-agentctl
```

The row is inserted by `cordis.patch.yml` as `tool-cell`; no base row is
disabled. Config (optional):

| key | default | meaning |
| --- | --- | --- |
| `python` | `python3` | interpreter for the API worker |
| `apiScript` | this repo's `src/agentctl_cell_api.py` | API worker script |
| `root` | — | controller state root |

## Tool actions

`list`, `status`, `show`, `prompt`, `dsh_session`, `exec`, `create`, `start`,
`stop`, `destroy`, `provision`, `bootstrap`, `quota_show`, `doctor`.

- `prompt` sends a prompt to the cell's DSH root session (the acknowledged
  parent→cell control path); the session is created if missing.
- `exec` runs one command inside the cell's isolation boundary (diagnostics).
- `destroy` requires `confirm` equal to the cell id.

## Known limits

- Requires the repo checkout (for `src/agentctl_cell_api.py` and its
  `agentctl_cell`/`agentctl` modules) and a reachable controller state root.
- Long-running lifecycle calls (`start`, `bootstrap`) run under a 120 s
  timeout; a failing action returns `{ok:false,error}` as JSON text rather than
  throwing.
