---
type: spec
title: Cells — on-disk layout and state model
description: Per-cell state root, directory tree, cell.json schema, port and display allocation.
tags: [spec, cell, layout, state]
status: proposed
last_verified: 2026-12-30
---

# Cells — on-disk layout and state model (SPEC §5.1/5.2 extension)

Dimension: per-cell state root, directory tree, cell.json schema, relationship to
`hosts/` and `runtime/`, port/display allocation, permission modes. Follows
`agentctl.py` conventions (`HOSTS_DIR = ROOT/"hosts"`, `SESSIONS_DIR = RUNTIME/"sessions"`,
`STAGE_DIR = /var/lib/agentctl-service`, `PROTECTED_SESSION_FILES`, `assert_sun_len`).

## 1. Placement: a cell is a host, not a new tree

A cell reuses the nested-host mechanism (SPEC §5.5, `HOSTS_DIR`): one state root per cell,
registered under `cells/<cell-id>/` as a sibling of `hosts/`. We do not nest cells inside
`hosts/`: hosts are agentctl state roots managed by a parent tier; cells are commissioned,
independently lifecycled systems. The relationship is structural, not additive:

- `hosts/<id>/` — an agentctl *state root* owned by one privilege tier (SPEC §5.5). Unchanged.
- `cells/<id>/` — a host state root **plus** the comms fabric data, DSH profile, cgroup
  budget record, and lifecycle metadata that make it a commissionable agent system.
  Inside, the agentctl-facing subtree is byte-identical to a host root (`state.json`,
  `runtime/sessions/...`), so all existing `--root`/`--runtime-dir` resolution
  (`configure_host`, src/agentctl.py:123) works on a cell root unmodified:
  `agentctl --root cells/<id> ...` is the only invocation form.

Cell ids: `[a-z][a-z0-9-]{0,23}` (24-char cap, same as host ids, because cell sockets live
in `/tmp/agentctl-cell-<id>-*.sock` and must satisfy `assert_sun_len`).

## 2. Annotated tree

```
agent-native-os/
  cells/
    registry.json              # controller-owned, 0600: id → {root, uid, tier, status}
    <cell-id>/                 # CELL STATE ROOT — owner: cell UID (tier-1) or root:cell (tier-2), 0750
      cell.json                # cell metadata (§3); 0640 root:cell, in PROTECTED set
      state.json               # host-style state root record (SPEC §5.5); 0640
      runtime/                 # agentctl runtime tree; 0700 cell UID
        controller/            # state.db (P1 sqlite), lock files; 0700
          cell.lock            # flock for display/port allocation (I3)
          approval.sock -> /tmp/agentctl-cell-<id>-approval.sock   # 0600, SO_PEERCRED
        sessions/<sid>/        # per delegated task identity; 0700 (SPEC §5.1)
          state.json, audit.jsonl, audit.jsonl.lock     # PROTECTED_SESSION_FILES, 0600
          capability-manifest.json, desktop-capability-manifest.json
          xauth (0600), xvfb.pid, wm.pid, dbus.pid, cua.pid, chrome.pid
          chrome/              # isolated browser profile; 0700
          home/                # HOME for session children; 0700
          tmp/                 # TMPDIR; 0700, removed on stop
        audit/
          audit.jsonl          # cell-mirrored hash chain; 0600, append-under-flock
          archive/             # session_destroyed archives
      dsh/                     # DSH profile root (DSH_PROFILE_DIR); 0700 cell UID
        config.json            # profile config; credentials never world-readable
        agents/
          roles/<role>.md      # durable subagent roles
          instances/<id>/{meta.json,config.md}
        plugins/ skills/ credentials/   # 0700; credentials/ files 0600
      comms/                   # the cell's private comms fabric; 0750 cell:cell
        prosody/
          prosody.cfg.lua      # VirtualHost "<cell-id>.cells.local"; 0640
          data/                # Prosody storage (roster, offline, MAM); 0700 prosody-run-uid
        msgboard/
          board.db             # msgboard sqlite; 0660 cell group
          attachments/         # 0700
      budget/
        cgroup.json            # applied limits + cgroup path + per-limit status; 0640
      evidence/<run-id>/       # commission/run evidence snapshots; 0750, kept on destroy
      audit/
        cell.jsonl             # cell-lifecycle hash chain (create/start/stop/destroy,
                               # budget changes, fabric restarts); 0600, controller-owned
```

Shared, never per-cell: `tools/` (Nix store symlinks), `www/`, `$STAGE_DIR`
(`/var/lib/agentctl-service`) — root-owned, immutable, manifest-verified (SPEC §5.5). A cell
root that lacks `tools/`/`www/` falls back to the checkout, exactly as nested hosts do.

## 3. cell.json schema

```json
{
  "version": 1,
  "id": "cell-alpha",
  "class": "cell",
  "tier": 2,                        // nesting level; one privilege tier per level (§5.5)
  "uid": 20001, "gid": 20001,       // dedicated Linux principal (tier≥1); 1000/1001 = P0 same-UID
  "service_account": "cell-alpha",  // setpriv target; empty in same-UID mode
  "status": "commissioned|starting|running|stopping|stopped|revoked|destroyed",
  "created_at": "...", "updated_at": "...",
  "root": "cells/cell-alpha",       // relative to checkout root
  "display_base": 120,              // allocated range [display_base, display_base+9]
  "port_base": 19300,               // allocated range [port_base, port_base+99]
  "xmpp": {
    "domain": "cell-alpha.cells.local",
    "host": "127.0.0.1", "c2s_port": 15222,   // per-cell, from port range
    "prosody_pid_file": "comms/prosody/prosody.pid"
  },
  "msgboard": {"db": "comms/msgboard/board.db"},
  "dsh": {"profile_dir": "dsh", "engine": "dsh"},
  "cgroup": {
    "path": "/sys/fs/cgroup/user.slice/.../agentctl-cell-cell-alpha",
    "pids_max": 4096, "memory_max": "8G", "cpu_max": "400000 100000",
    "applied": {"pids": true, "memory": true, "cpu": true, "devices": false}
  },
  "audit": {"chain": "audit/cell.jsonl", "head_hash": "<hex>"},
  "parent": {"host": "", "cell": null},       // commissioning parent; null at tier 1
  "manifest": "manifests/cell-default.json",  // capability manifest template
  "toolchain": "/nix/store/...-agent-toolchain"  // immutable store path (SPEC §5.4)
}
```

Rules: `cell.json` is written only by the controller (root at tier≥1), mode 0640
`root:<cell-gid>`; it joins the `PROTECTED_SESSION_FILES` set so cell children can traverse
the dir but never modify or unlink it (src/agentctl.py:76,654). `uid/gid/display_base/
port_base/xmpp.domain` are immutable after create; changing them is destroy+create.
`status` transitions are hash-chained into `audit/cell.jsonl`.

## 4. Port and display allocation

Per-cell disjoint ranges, recorded in `cell.json` and `cells/registry.json`, allocated under
`runtime/controller/cell.lock` (flock, I3):

- **Displays**: 10 per cell from `display_base` (default base 120, step 10: cell *n* gets
  120+10n). Refuse if any of `/tmp/.X11-unix/X<n>` in range exists and is not ours.
- **Ports**: 100 per cell from `port_base` (default 19300, step 100). Sub-assignments:
  `port_base+0` XMPP c2s, `+1` XMPP s2s (unused, bound but refused), `+2` msgboard HTTP
  (loopback only), `+10..+19` session CDP, `+20..+29` session loopback HTTP. All bound to
  127.0.0.1 only; cross-cell port ownership is refused at create/start.
- **Sockets**: `/tmp/agentctl-cell-<id>-{approval,prosody-c2s}.sock` and per-session
  `/tmp/agentctl-cell-<id>-<sid>[-browser|-dbus].sock`; every path passed through
  `assert_sun_len` (id+sid budget: 24+16 chars leaves ≥40 bytes headroom).

## 5. Permission model (0700 vs traverse-only)

| Path | Mode | Owner | Why |
|---|---|---|---|
| `cells/<id>/` | 0750 | root:cell (tier≥1) / cell:cell (P0) | parent controller traverses; cell reads own root |
| `cell.json`, `state.json`, manifests | 0640 | root:cell | cell reads, cannot write/unlink (PROTECTED set) |
| `runtime/`, `runtime/sessions/<sid>/` | 0700 | cell UID | I8 state isolation; A3 boundary at tier≥1 |
| `xauth`, `*.sock`, `state.json`, `audit.jsonl` | 0600 | cell UID | I2/I7; cookie and nonce secrecy |
| `runtime/audit/`, `audit/cell.jsonl` | 0600 append-under-flock | controller/cell | I12; bad tail refuses appends |
| `dsh/` | 0700 | cell UID | DSH profile contains credentials; never traverse-only for outsiders |
| `comms/prosody/data/` | 0700 | prosody run UID (cell UID in P0) | roster/MAM is cell-private |
| `comms/msgboard/` | 0750, db 0660 | cell:cell | cell subagents share the board via group |
| `evidence/` | 0750 | root:cell | survives destroy (I11); world cannot list |
| parent path chain (`cells/`, checkout) | 0711 (`--x` ACL) | root | traverse-only, per provision-service-account.sh convention |

Traverse-only ACLs (`setfacl -m u:<cell>:--x`) are applied to every directory on the path
from `/` to `cells/<id>/` that the cell does not own, matching the existing staging-tree
convention; the cell can resolve its root but cannot enumerate siblings.

## 6. Failure modes

- **Range exhaustion**: registry full → `cell create` exits 1 with `no free display/port
  range`; never reuses a range whose cell is not `destroyed`.
- **Partial create**: any failure after UID allocation rolls back the range, chown, and
  registry row; a `NEEDS_ROOT` (exit 3) at tier≥1 leaves *nothing* behind (host-create
  convention, src/agentctl.py:1851).
- **Port/display collision at start**: re-probed under `cell.lock`; a foreign
  `/tmp/.X11-unix/X<n>` or bound port aborts start with a clear error + audit record, never
  a silent renumber.
- **Cgroup degradation**: missing delegated controller → `cgroup.applied.<ctl>=false` in
  `cell.json` + audit record, cell still starts (SPEC §6.1); `devices` absent on this host,
  so device grants are refused outright.
- **SUN_LEN overflow**: id+sid too long → `assert_sun_len` SystemExit before any bind.
- **Fabric death**: Prosody crash does not stop sessions; `cell status` reports
  `xmpp: down`, restart is controller-only and audited (`fabric.restart`).
- **Destroy**: revoke sessions → stop DSH → stop Prosody/msgboard → remove `runtime/`,
  `dsh/`, `comms/` → archive chains to `runtime/audit/archive/` → keep `evidence/` and
  `audit/cell.jsonl` (I11); registry row marked `destroyed`, range freed.
