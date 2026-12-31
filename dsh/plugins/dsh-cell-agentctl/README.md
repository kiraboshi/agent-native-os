# dsh-cell-agentctl — agentctl cells from DSH

A DSH bundle that adds:

- a **`cell` tool** (model-facing) that calls the controller's cell API and
  returns its JSON, and
- the **`agentctl-cell` runtime skill** describing when and how to use it.

It calls the controller's cell API directly through one long-lived JSON-lines
worker — either the OCaml `agentctl api-worker` binary (`binary` config) or the
Python `src/agentctl_cell_api.py` worker — no `agentctl` CLI subprocess per
call. DSH agents and the operator share one state root and one audit chain;
the tool never invents its own store or widens a cell's isolation.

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
| `binary` | `$AGENTCTL_BIN`, else the built OCaml binary in this checkout if present | OCaml `agentctl` binary; when set, uses `agentctl api-worker`. With no explicit worker config the plugin prefers the OCaml binary (`result-agentctl/bin/agentctl` or `ocaml/agentctl/_build/default/bin/main.exe`) and falls back to the Python worker |
| `root` | — | controller state root |

## Tool actions

`list`, `status`, `show`, `prompt`, `dsh_session`, `exec`, `create`, `start`,
`stop`, `destroy`, `provision`, `bootstrap`, `quota_show`, `doctor`.

- `prompt` sends a prompt to the cell's DSH root session (the acknowledged
  parent→cell control path); the session is created if missing.
- `exec` runs one command inside the cell's isolation boundary (diagnostics).
- `destroy` requires `confirm` equal to the cell id.
- `provision` with `check` / `apply` / `uninstall` wraps
  `scripts/provision-cell.sh`; `apply`/`uninstall` need root, so the tool
  reports `NEEDS_ROOT` and the operator runs the printed `sudo` command.

## Tiers, gateway and provisioning

- **tier-1 (same-uid)**: no root; loopback-only network, no egress.
- **tier-2 (service-account)**: needs root provisioning — account, netns,
  `agentctl-cells0` bridge + veth, nft egress allowlist, per-cell sudoers rule
  for `sudo -n nsenter`. Before `start` on a tier-2 cell, run `provision`
  `check`; on `NEEDS_ROOT` the operator runs
  `sudo <checkout>/scripts/provision-cell.sh --apply --cell <id>`, restarts
  `llmproxy.service` if the gateway must bind the bridge address, then the
  agent runs `start`, `dsh init` (re-applies the quota rewrite) and `dsh start`.
- **Shared llmproxy gateway**: config
  `~/.config/agent-native-os/llmproxy-gateway.json`
  (`{"url": ..., "state": ...}`; env `AGENTCTL_LLMPROXY_URL` /
  `AGENTCTL_LLMPROXY_STATE` win). The gateway binds
  `--host 127.0.0.1,10.200.0.1`; a cell with egress
  `"10.200.0.1 tcp 18080"` gets profile baseURL `<gateway>/p/<provider>` and
  `apiKeyEnv CELL_QUOTA_KEY`; calls are ledgered under principal `cell-<id>`.
- **Teardown**: `destroy`, then
  `sudo scripts/provision-cell.sh --uninstall --cell <id>`.
- Runbook: `docs/notes/cells-llmproxy-runbook.md`.

## Known limits

- Requires the repo checkout (for `src/agentctl_cell_api.py` and its
  `agentctl_cell`/`agentctl` modules) and a reachable controller state root.
- Tier-2 (service-account) cells require root provisioning
  (`scripts/provision-cell.sh --apply --cell <id>`) before `start`; the tool
  cannot do that step itself and returns `NEEDS_ROOT` instead. Uninstall can
  be partial if cell processes or the account are still in use.
- Long-running lifecycle calls (`start`, `bootstrap`) run under a 120 s
  timeout; a failing action returns `{ok:false,error}` as JSON text rather than
  throwing.
