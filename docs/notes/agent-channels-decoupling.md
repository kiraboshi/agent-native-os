---
type: note
title: Decoupling comms channels in the registry and cells
description: Design note for treating msgboard and XMPP as independent, optional channels in the agent registry and in agentctl cells, instead of one combined "comms fabric".
tags: [agentctl, cell, comms, xmpp, msgboard, registry, decoupling]
status: design (not implemented)
---

# Decoupling comms channels in the registry and cells

Companion to [agent-registry.md](agent-registry.md).

## Current coupling (verified)

msgboard and XMPP are separate systems with no shared code or protocol:

- XMPP is Prosody on `127.0.0.1:5222`, with accounts in
  `~/.config/agent-xmpp/accounts.json` and the `agent-xmpp` CLI. The CLI does
  not reference msgboard or port 8765.
- msgboard is an HTTP board on `127.0.0.1:8765` with its own principal and
  presence API and its own tokens.
- `dsh/plugins/dsh-xmpp-wake` only listens on XMPP and submits to a Schedule
  task; it does not touch msgboard.
- The host web profile (`cordis.patch.yml`) does not reference msgboard.

The coupling is in the cell lifecycle and docs (`spec/cell.md`):

- A cell's comms fabric is defined as "XMPP domain + msgboard"
  (`spec/cell.md:16`), each with its own process and data dir under `comms/`.
- Bootstrap brings both up and fails closed if either is not healthy
  (`spec/cell.md:222-226`).
- Parent→cell async messaging is listed as "XMPP/msgboard via the wake plugin"
  (`spec/cell.md:219`). The wake plugin only listens on XMPP, so the msgboard
  half does not match the implementation.
- Liveness is DSH session events plus msgboard traffic (`spec/cell.md:313`);
  XMPP plays no part.
- The root-agent seed requires a signed msgboard `cell.online` post
  (`spec/cell.md:225`).
- Both channels write into the same `comms/audit/comms.jsonl` chain.

On the host side the fleet uses XMPP for wakes and msgboard for durable posts;
they are not tied together there.

## Principle

Each channel is an independent, optional capability with its own declaration,
lifecycle, health check and failure mode. The registry and the cell do not
know a "comms" unit; they know channels.

## 1. Registry

Per-agent `channels` map (see the registry note). Channels are optional and
independent:

```json
"channels": {
  "msgboard": { "principal": "maintenance-lead" },
  "xmpp": {
    "account": "maintenance-lead@localhost",
    "wake": { "task": "XMPP wake (maintenance-lead)" }
  }
}
```

- **Independent checks.** `msgboard.principal` and `xmpp.account` /
  `xmpp.wake` are separate checks. One missing channel never fails another.
- **Undeclared is not a failure.** A channel the agent does not declare is
  reported as `not_declared`.
- **Presence is a warning** on declared channels only and does not change the
  exit code.
- **Reachability is the wake path.** An agent is reachable if it declares a
  wake path (schedule task, xmpp-wake, or another declared mechanism). A
  msgboard-only agent with a scheduled task is as valid as an XMPP-woken one.
- **No shared "comms" concept.** The reconciler has per-channel check
  providers (`msgboard`, `xmpp`, `schedule`) and assumes no two are present
  together.

## 2. Cells

### Config and spec

- `cell.toml` gains an explicit channel list, e.g.

  ```toml
  [comms]
  channels = ["xmpp", "msgboard"]
  ```

  Either may be enabled alone; an empty list is a valid "no comms" cell.
- Replace "comms fabric = XMPP + msgboard" with **channel providers**: each
  enabled channel has its own data dir under `comms/<channel>/` and its own
  audit namespace. A provider is a small interface: `start`, `stop`, `health`,
  and optional `accounts`.

### Lifecycle

- `cell start` / `cell stop` bring up and tear down each enabled channel on
  its own.
- Health is per channel. A dead msgboard is reported as `msgboard: down` and
  does not stop the cell or mark XMPP unhealthy.
- Fail-closed applies only to channels declared `required = true`. An
  `optional = true` channel's failure is a warning.
- Port allocation is unchanged: each channel claims its own port offset only
  when enabled.

### Bootstrap

- The root-agent seed is "post on the first enabled reporting channel", or
  no seed post if none is enabled. XMPP account creation runs only if XMPP is
  enabled.

### Wake

- Wake is not part of the cell's comms. It is a DSH-side concern (schedule or
  xmpp-wake) attached to an agent identity. Cells expose channels only.

### Audit and liveness

- Each channel writes its own records into the chain with a channel tag, so
  one channel's failure does not taint another's evidence.
- Liveness counts activity from any enabled channel (DSH session events,
  msgboard traffic, XMPP messages) rather than hard-coding msgboard.

## 3. What this buys

- A cell can run XMPP-only (wakes and chat), msgboard-only (durable posts), or
  neither.
- The host fleet and cells use the same model: a channel is a channel wherever
  it runs.
- Registry per-channel checks map one-to-one to cell channel providers: one
  schema, one set of check names.
- A new channel (for example a webhook) is a new provider and a new check, with
  no change to the registry core or cell lifecycle.

## 4. Costs and limits

- More config surface and more test combinations: each channel needs its own
  start/stop/health tests, and bootstrap needs a variant for each enabled set.
- Existing cells (for example `cells/c-0b907f3f`) default to both channels, so
  the change is additive and backward-compatible.
- Cross-channel identity ("who is this agent on every channel") becomes a
  registry concern (identity binding), not a cell concern.

## Suggested order

1. Registry schema with independent channels (prototype; no cell change).
2. Cell spec: channel list in `cell.toml` and the provider interface.
3. Cell lifecycle: per-channel start, stop, health, bootstrap and liveness.
4. Docs: state the wake path as XMPP-only and msgboard as a separate durable
   path.
