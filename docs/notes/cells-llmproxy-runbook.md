---
type: doc
title: Cells + shared llmproxy — runbook
description: Step-by-step guide for agents and operators to create, start, verify and tear down an agentctl cell whose LLM calls go through the shared llmproxy gateway.
tags: [cells, llmproxy, gateway, provisioning, runbook]
links:
  gateway: [doc:llmproxy]
  gap: [doc:notes/cell-spec-gap]
---

# Cells + shared llmproxy — runbook

This is the practical path for **cells using the shared in-house llmproxy
gateway**. It covers the two tiers, the one root step an operator must run,
the gateway configuration, how to verify an LLM call went through the gateway,
and how to tear a cell down cleanly.

Related docs: [`docs/llmproxy.md`](../llmproxy.md) (gateway itself),
[`docs/notes/cell-spec-gap.md`](cell-spec-gap.md) (what is implemented vs spec).

## TL;DR for agents

1. `cell doctor` — optional checks tell you whether the gateway/bridge is
   configured; required checks must be green.
2. Create a tier-2 cell with egress to the gateway (see "Create").
3. `cell provision` check → if `NEEDS_ROOT`, **ask the operator** to run the
   printed `sudo … provision-cell.sh --apply --cell <id>` command (never run
   sudo yourself).
4. Operator restarts `llmproxy.service` if the gateway must bind `10.200.0.1`.
5. `cell start`, then `cell dsh init` and `cell dsh start`.
6. Verify: `cell prompt` the cell, then look for a ledger record with
   `principal: cell-<id>` in the gateway ledger.
7. Teardown: `cell destroy`, then the operator runs
   `sudo … provision-cell.sh --uninstall --cell <id>`.

## Tiers

| tier | `[account] tier` | needs root | network | egress |
|---|---|---|---|---|
| 1 | `same-uid` | no | loopback-only (bwrap netns) | none |
| 2 | `service-account` | **yes** (provisioning) | named netns `cell-<id>` | optional allowlist |

Only **tier-2** can have an egress allowlist, so only tier-2 can reach the
gateway on `10.200.0.1:18080`. A tier-1 cell uses the per-cell quota proxy
(`http://127.0.0.1:<port>/v1`) as before.

## Gateway configuration (controller side)

The controller reads the gateway location from:

- env `AGENTCTL_LLMPROXY_URL` / `AGENTCTL_LLMPROXY_STATE` (win), or
- `~/.config/agent-native-os/llmproxy-gateway.json`:

```json
{
  "url": "http://10.200.0.1:18080",
  "state": "/home/kirakira/code/agent-native-os/.llmproxy-state-ocaml"
}
```

When configured, cells stop running a per-cell quota proxy: `quota_setup`
issues a per-cell key on the shared gateway (`principal cell-<id>`), the cell
profile's provider `baseURL` is rewritten to `<gateway>/p/<provider>` with
`apiKeyEnv: CELL_QUOTA_KEY`, and the gateway host:port is added to the cell's
`network.egress` allowlist. When unset, the per-cell proxy is used.

The gateway itself must bind the bridge address:

```
llmproxy serve --host 127.0.0.1,10.200.0.1 --port 18080 --workers 8
```

`--host` takes a comma-separated list; an address that cannot be bound (the
bridge before provisioning) is skipped with a warning, so loopback keeps
serving. See `systemd/llmproxy.service` and `docs/llmproxy.md`.

## Create a tier-2 cell with gateway egress

Spec (`cell.toml`):

```toml
version = 1
[account]
tier = "service-account"
[resources]
memory_max = "2G"
pids_max = 512
[network]
policy = "loopback-only"
egress = ["10.200.0.1 tcp 18080"]
[lifecycle]
ttl = "8h"
lease = "30m"
```

```
agentctl cell create --spec cell-gw.toml
# -> NEEDS_ROOT: service-account cells need the provisioning step:
#    sudo <checkout>/scripts/provision-cell.sh --apply --cell <id>
```

The cell is created (status `created`) but cannot start until provisioning.

## The one root step (operator)

```
sudo <checkout>/scripts/provision-cell.sh --apply --cell <id>
```

What it does (idempotent):

- creates the account `agentctl-cell-<id>` (uid/gid in 20000–29999, skipping
  uids already used on the host — broker `agentos-<uid>` sessions share the
  range);
- makes the controller user the owner of the cell tree (`owner:cell 0770`,
  `cell.json` 0660, `run/` 0770) so a non-root controller can operate it;
- creates the named netns `cell-<id>`, the bridge `agentctl-cells0`
  (10.200.0.1/16), the veth pair and the nftables allowlist for the egress
  entries;
- installs `/etc/sudoers.d/agentctl-cell-<id>` allowing the controller user
  `nsenter --net=/run/netns/cell-<id> -- *` (this is how the non-root
  controller enters the cell's netns for the sandbox).

Then, if the gateway was started before the bridge existed, restart it so it
binds `10.200.0.1`:

```
systemctl --user restart llmproxy.service
```

Verify: `ss -ltn | grep 18080` should show both `127.0.0.1:18080` and
`10.200.0.1:18080`; `agentctl cell provision <id> --check` should be OK, and
its `controller_access` block should show `ok: true` and `sudo_nsenter_ok:
true`.

## Start and verify

```
agentctl cell start <id>      # comms + (shared gateway: no per-cell proxy) + DSH
agentctl cell dsh init <id>   # renders the profile; re-applies the quota rewrite
agentctl cell dsh start <id>
```

`cell start` on an unprovisioned tier-2 cell now fails early with a structured
`needs_root` error (and the exact sudo command) instead of failing deep inside
comms. `cell dsh init` re-applies the profile rewrite, because rendering the
template would otherwise restore the direct provider URL.

Verify the LLM call goes through the gateway:

1. `agentctl cell dsh prompt <id> --text "Reply with the single word: pong"`
   (or the `cell` tool `prompt` action).
2. Check the gateway ledger
   (`<state>/ledger.jsonl`): a new record with `principal: cell-<id>`,
   `provider`, `status: 200`, `total_tokens`, `request_id`.
3. The cell's session transcript shows the assistant reply.

From inside the cell netns, `curl http://10.200.0.1:18080/health` should
answer (the controller can run this through the scoped sudo rule, or use
`cell exec`).

## Teardown

```
agentctl cell stop <id>          # stop DSH, comms
agentctl cell destroy <id> --confirm <id> --force
sudo <checkout>/scripts/provision-cell.sh --uninstall --cell <id>
```

`--uninstall` removes the sudoers rule, nft table, veth/netns, cgroup, the
cell account (it first removes the controller user from the cell group so
`userdel` succeeds), and the bridge `agentctl-cells0` **only when no other
cell netns remains**. Leftover processes owned by the cell account are
reported as a warning (not killed) — stop the cell first.

Known sharp edges (learned on a real host):

- leftover root `bwrap`/prosody/DSH processes owned by the cell account block
  `userdel`; kill them (as root) and re-run the uninstall;
- leftover cell-owned directories (uid 20003, mode 0700) block a non-root
  `rm -rf` of the cell tree; remove them as root;
- the gateway socket stays bound to `10.200.0.1:18080` after the bridge is
  removed; it works again when a new egress cell re-creates the bridge with
  the same address (no restart needed).

## Troubleshooting

| symptom | cause | fix |
|---|---|---|
| `cell start` → `needs_root` | tier-2 cell not provisioned / controller lacks access | run the printed `sudo … provision-cell.sh --apply --cell <id>` |
| `cell provision --check` → DRIFT / controller_access ok=false | ownership or sudoers rule missing | re-run `provision-cell.sh --apply --cell <id>` |
| gateway `/health` unreachable from a cell | gateway not bound to `10.200.0.1`, or bridge missing | restart `llmproxy.service`; check `ip link show agentctl-cells0` |
| `bwrap: Can't find source path … Permission denied` | controller-owned cell tree is not traversable | re-run provisioning (owner:cell 0770) |
| prosody "Another Prosody instance … quitting" | stale pidfile from an old pid namespace | removed automatically on start; if not, delete `comms/prosody/prosody.pid` |
| `userdel … is currently used by process N` | leftover cell process | kill the pid as root, retry uninstall |

## What changed in the code (for reference)

- `src/agentctl_cell.py`: shared-gateway mode (`_llmproxy_gateway_*`,
  `_ensure_gateway_egress`), egress netns (`_egress_netns_ready`,
  `_netns_enter_argv` with `sudo -n` fallback), tier-2 controller access
  checks (`_tier2_controller_access`, `_tier2_access_gate`), `cell doctor`
  gateway checks (`_gateway_doctor_checks`), uid allocator skipping host-used
  uids, `_cell_chown` via the scoped sudo rule.
- `scripts/provision-cell.sh`: controller-owned layout, sudoers rule,
  uninstall hardening (group membership, bridge cleanup), `--check` accepts
  both layouts.
- `ocaml/llmproxy`: `--host` binds a comma-separated IPv4 list, skipping an
  unbindable address.
- `dsh/plugins/dsh-cell-agentctl`: the `agentctl-cell` skill and README now
  document tiers, the shared gateway and the provisioning flow.
