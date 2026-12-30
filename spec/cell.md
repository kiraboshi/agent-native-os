---
type: spec
title: Cells — Commissionable Isolated Agent Systems
description: Target design for cells; implementation status in the status line and the gap analysis.
tags: [spec, cell, isolation, comms, quota]
status: proposed
last_verified: 2026-12-30
---

# Cells — Commissionable Isolated Agent Systems

Status: partially implemented — lifecycle skeleton, isolation boundary
(bwrap mount/pid/net namespaces, loopback-only netns, private /tmp, masked
`/home`/`/root`, ro `/nix`), comms fabric, DSH profile materialization,
cellquota proxy wiring, hash chains + audit verify, evidence/snapshot/clone,
and the provision/start/stop/snapshot/clone/audit/mirror/quota/evidence/
reprovision/fleet verbs are in `src/agentctl_cell.py`; see
`docs/notes/cell-spec-gap.md` for what remains (root-side cgroup limits,
seccomp, parent mirror, egress allowlist). Extends `spec/SPEC.md`;
section references like §5.5 point there. Verified DSH facts are against
DSH 0.4.0-rc.1.

A **cell** is a fully isolated agent system, commissionable in one call:
one state root + one Linux principal + its own comms fabric (its own Prosody
XMPP domain + msgboard) + its own DSH instance managing its own subagent
fleet + one cgroup budget + one audit chain + one lifecycle.

**DSH is the agent engine at every level; agentctl provides only the OS
boundary** (setpriv, netns, cgroup, mount ns, port/display allocation).
agentctl never touches DSH internals beyond env, profile materialization,
and home provisioning.

## 0. What DSH gives natively vs what the OS must provide

Native (free): profile/env separation (`DSH_HOME`/`DSH_PROFILE`/cwd),
per-workspace `.dsh/agents` fleet state (roles + instances), `send_message`
bus, scheduled tasks, bundle/patch plugin policy, skill discovery from
`$DSH_HOME/skills`, web API for external control.

Configured per cell (mechanical, controller-owned files): profile
`package.json` + `cordis.patch.yml` from a template, XMPP env block,
xmpp-wake instance (`createTask: true` — avoids the targetSessionId
chicken-and-egg), subagent tool `maxDepth` ≥ 2, port/display allocation,
`DSH_HOME` ownership 0700, web-API token custody.

Impossible without OS support (agentctl's job): UID isolation (DSH
subagents are in-process — intra-cell fleet isolation is trust, not a
boundary), cgroup containment (must wrap the DSH root process), network
scoping (netns/nftables), read-only enforcement of the profile bundle list,
cross-process `send_message` (architectural — use the cell's web API or
XMPP instead).

## 1. Definition and identity

A cell IS a host state root (§5.5) with three additions: a per-cell service
account, a network namespace, and a comms fabric. It reuses
`configure_host --root` resolution unchanged and lives at `cells/<id>/` as
a **sibling** of `hosts/`, not inside it. `agentctl --root cells/<id>` is
the only invocation form; `tools/`, `www/`, `$STAGE_DIR` stay shared
root-owned read-only.

- Cell id: `c-<8hex>` (≤24 chars total for SUN_LEN), allocated at create.
- Principal: `agentctl-cell-<id>`, system account (`/usr/sbin/nologin`, no
  supplementary groups, no home), UID from 20000–29999, provisioned by
  `scripts/provision-cell.sh --apply --cell <id>` (sibling of
  `provision-service-account.sh`; same idempotent `--check`/`--apply`/
  `--uninstall` contract; `--uninstall` refuses while the cell cgroup or
  any cell process exists). UIDs are not recycled until `gc` confirms no
  process/cgroup references them.
- XMPP domain: `<id>.cells.local` — non-DNS, internal-only; JIDs
  `<agent>@<id>.cells.local`; MUC `<channel>@conference.<id>.cells.local`
  (channels `general`, `tasks`, `alerts` mirror fleet conventions).
- Nesting: one privilege tier per level (§5.5). `max_depth` in the spec;
  a non-root cell principal can never provision a service-account child.

## 2. On-disk layout

```
cells/
  registry.json                  # controller-owned: id → root, ranges, uid
  <id>/
    cell.json                    # controller-owned 0640 root:cell (PROTECTED_SESSION_FILES)
    state.json                   # host state (§5.5)
    runtime/                     # §5.1 verbatim: controller/, sessions/<sid>/, audit/
    dsh-home/                    # DSH_HOME (0700, cell UID)
      profiles/cell/             # package.json + cordis.patch.yml (from template)
      skills/agent-xmpp/         # copied at create
      sessions/  credentials/
    workspace/                   # cell cwd; .dsh/agents/{roles,instances}/
    agent-xmpp/                  # AGENT_XMPP_CONFIG_DIR: accounts.json (0600)
    comms/
      prosody/prosody.cfg.lua    # generated, 0640; data/ 0700; prosody.pid
      msgboard/board-data/       # board.db + blobs (0700); operator.token 0600 controller-side
      audit/comms.jsonl          # hash-chained comms mirror
      bridge/bridge.sock         # cell→parent one-way socket (0600, parent-owned)
    budget/cgroup.json           # requested vs applied limits
    audit/cell.jsonl             # cell-lifecycle chain
    audit/dsh/<session>.jsonl    # one chain per DSH session
    mirror/spool/                # append-only spool for the parent mirror
    evidence/                    # survives destroy (0750)
```

`cell.json`: `version, id, tier (same-uid|service-account), uid/gid,
service_account, status, root, display_base, port_base,
xmpp{domain,c2s_port}, msgboard, dsh{profile,port,root_session_id},
cgroup{path,pids_max,memory_max,cpu_max,applied{}},
audit{chain,head_hash}, mirror{integrity}, isolation_caveat, parent,
spec_digest, expires_at, last_activity`. `uid/gid`, ranges, and domain are
immutable after create. Modes: cell root 0750 root:cell; `runtime/`,
`dsh-home/`, `comms/prosody/data` 0700 cell UID; xauth/sockets/audit 0600;
traverse-only `--x` ACLs on the parent path chain (provisioning
convention). Evidence survives destroy.

## 3. Allocation

Single flock-ed registry `runtime/controller/alloc.db`; live-socket probing
(`/tmp/.X11-unix`, `ss -ltn`) in addition to registry rows closes stale-row
collisions. Per cell: 10 displays + 100 ports from deterministic bases
(display 120+10N, ports 19300+100N; +0 c2s, +2 msgboard, +10..19 CDP,
+20..29 session HTTP, +30 DSH web, +31 quota proxy). Range width 100 →
hard cap 100 cells (a feature). No s2s ports — cells never federate.
Exhaustion → exit 1; collision re-probed under lock, never silent renumber.

## 4. Isolation boundary

Process spawn (every cell process: DSH, subagents, Xvfb, Chromium,
cua-driver, Prosody, msgboard):

```
setpriv --reuid=<cell-uid> --regid=<cell-gid> --clear-groups --no-new-privs \
        --inh-caps=-all --ambient-caps=-all --bounding-set=-all --reset-env ...
```

The bounding-set clearing extends the hardened-mode invocation: a cell must
not retain CAP_SETUID/CAP_SYS_ADMIN, closing the "cell spawns its own
setpriv tier" hole in the one-tier-per-level rule.

**Network**: per-cell named netns `cell-<id>`; default loopback-only — `lo`
up, no veth. All cell services bind 127.0.0.1 *inside the netns*, so
sibling/host services are unreachable even at identical ports (a real
upgrade over §3.2 A4's bind-127.0.0.1). Explicit egress only via veth to
host bridge `agentctl-cells0` + root-owned atomic nftables allowlist
(`ip daddr … tcp dport … accept` / `reject admin-prohibited`); no resolver
by default. slirp4netns rejected (no per-destination policy, same-UID
attack surface). netns failure → create fails hard; **no silent shared-net
fallback**.

**cgroup v2**: `agentctl-cells.slice/cell-<id>.slice/session-<sid>`;
kernel roll-up makes cell budgets unforgeable; controller enforces
sessions-sum ≤ cell cap (`budget_exceeded` on violation). Defaults: cell
8G / 4 cores / 4096 pids; session 4G / 2 cores / 1024. `memory.high` = 85%
(throttle before OOM), `memory.swap.max=0`, `cpu.weight` fair share,
`io.max` where exposed (this host: no `io`/`devices` — recorded unapplied
per §6.1 degrade contract). Limits not writable from inside the cell.

**Mount ns**: `make-rprivate /`; private tmpfs `/tmp`; masked `/home`,
`/root`, `~/.ssh`, `~/.config`, sibling cell roots; `/nix/store` +
`$STAGE_DIR` ro; cell root bind rw at `/cell`; `/proc` remounted
`hidepid=2` (upgrades T13 from residual to enforced). Seccomp blocks
`unshare(CLONE_NEWUSER|CLONE_NEWNET)`, `mount`, `pivot_root` — the main new
escape hatch on Debian 13 (unprivileged userns).

## 5. Comms fabric

**One Prosody process per cell** (not VirtualHost-per-cell on a shared
daemon): a shared process keeps all cells' MAM/roster/offline state under
one UID and one lifecycle — the A3 problem one layer up. Config generated
at create from `spec/templates/prosody.cell.cfg.lua` (re-render + diff =
drift check): `daemonize=false`, `interfaces={"127.0.0.1"}` (netns
loopback), `c2s_ports={5222}`, `s2s_ports={}`, `modules_disabled =
{"register","s2s"}`, MAM 30 d expiry, MUC component, internal component
port 5347 for the comms auditor. Inside netns all cells use the same fixed
ports; the P0 no-netns tier uses port-base offsets with bind-checks.

**Accounts**: no in-band registration; controller-only
`prosodyctl register`, random per-cell passwords (0600 in agent homes,
injected via `AGENT_XMPP_*` env), digests in audit, never passwords.
Cloning regenerates all credentials.

**Msgboard**: one process per cell, staged binary read-only, only
`board-data/` cell-writable; `operator.token` controller-side only (same
rule as approval nonces, I7); agent bearer tokens via `/v1/join`. Auditor
scans for token-shaped strings → `comms.token_leak` + revoke/reissue.
Blob retention 30 d or disk quota (cgroup doesn't bound disk).

**Cell→parent reporting**: one-way Unix-socket bridge, comms hash chain as
the WAL. s2s rejected — it inverts the isolation direction (a cell reports
up; the parent must not get a protocol path in). Cell-side relay tails
`comms.jsonl`, pushes signed envelopes `{cell_id, seq, hash, kind,
payload}`; parent validates the chain, audits `cell.report`, never writes
back. Parent→cell tasking goes through the existing approval broker /
controller-mediated drop dir, never a live channel. Bridge down → relay
buffers; parent detects heartbeat gaps.

**Lifecycle of comms state**: stop preserves everything (clean SQLite
close); destroy archives to `runtime/audit/archive/<id>/` (I11); clone
requires stopped source (SQLite/MAM not copy-safe live) and re-renders
identity (new domain, new credentials, chain genesis
`cell.cloned_from{source, source_audit_hash}`); `cell comms snapshot`
exports roster/MAM high-watermark JSON to evidence.

## 6. DSH profile and fleet conventions

One DSH process per cell (must be the `web` profile — headless has no
durable sessions, no wake plugin, no cross-session messaging), launched as
a supervised session child:

```
setpriv … env DSH_HOME=/cell/dsh-home DSH_PROFILE=cell \
    AGENT_XMPP_HOST=127.0.0.1 AGENT_XMPP_PORT=<c2s> \
    AGENT_XMPP_DOMAIN=<id>.cells.local \
    AGENT_XMPP_MUC_DOMAIN=conference.<id>.cells.local \
    AGENT_XMPP_CONFIG_DIR=/cell/agent-xmpp \
    dsh --profile cell --port <port-base+30>     # cwd=/cell/workspace
```

Profile template at `dsh/cell-profile/{package.json,cordis.patch.yml}`
(bundle list = plugin policy; absent plugins don't exist in the cell),
materialized at create, pnpm install at provision time never at runtime
(T12). Fleet roles seeded from `dsh/fleet-roles/*.md` into
`workspace/.dsh/agents/roles/`; instances via `spawn_configured_agent`.
Subagent tool `maxDepth` raised ≥2 in the profile or fleet nesting is
impossible. Skills copied into `dsh-home/skills/`.

**Parent→cell control** (send_message is intra-process only): 1) cell DSH
web API `session/prompt` with token held controller-side
(`runtime/cells/<id>/dsh-token` 0600) — the only synchronous acknowledged
path; 2) XMPP/msgboard via the wake plugin (async); 3) headless one-shot
exec for diagnostics.

**Bootstrap (fixed order, each step audited, fail-closed)**:
1. comms up (Prosody + msgboard health-checked);
2. DSH profile init (digest recorded);
3. root agent seed — first action must be a signed msgboard post
   `cell.online` within 60 s, else `bootstrap_failed{step=seed}`;
4. fleet registration in `fleet.json`; `cell.bootstrap_ok`; TTL clock
   starts.

DSH upgrade with `engines.dsh` mismatch breaks every cell profile at once →
`agentctl cell reprovision` regenerates profiles.

## 7. LLM quota

Enforcement point is a per-cell `cellquota` proxy on loopback
(port-base+31): DSH routes model calls through per-profile provider
`baseURL`, so the cell profile points every provider at the proxy; the
**real API key lives only in proxy config** (0600, controller-owned), the
cell profile holds a dummy key. Unbypassable even in the same-UID tier; in
tier 2 the netns allowlist makes the proxy the only egress route. Meters
`usage.*_tokens` from SSE streams; debits a hash-chained ledger
`budget/quota.json`; `--max-tokens-per-hour`, `--max-cost-usd-per-day`,
`--max-concurrent-requests`; 429 on exhaustion. In-agent enforcement
rejected (mutable, curl-bypassable). Quota-exhausted cells stop, not
destroy (forensics); `cell quota reset` is audited. Residual: client
disconnect mid-stream under-counts by one in-flight request; T-C6 prompt
exfiltration over allowed egress remains documented residual risk.

## 8. Audit, evidence, observability

Per-cell hash-chained JSONL (§10 mechanics verbatim: flock/fsync/0600,
bad-tail refusal, closed action vocabulary, digests not payloads):
`audit/cell.jsonl` (controller), `audit/dsh/<session>.jsonl` (per DSH
session), `comms/audit/comms.jsonl` (XMPP/msgboard). Audit append failure
blocks the action (fail-closed).

**Fork-attack mitigation**: a cell UID can rewrite its whole chain with
valid hashes, so (a) audit files are root:cell 0640 appended only via a
controller-owned socket, and (b) the parent mirror anchors heads. Mirror:
cell appends sealed records to `mirror/spool/<seq>.json` (append-only);
parent-side `cell-mirror@<cell>` is the only spool reader and only writer
of the parent-owned mirror chain `{mirror_seq, cell_seq, cell_hash,
prev_mirror_hash, mirror_hash}`, re-verifying as it appends. Transport:
unix datagram socket (write-only dir perms, no readback) preferred; FIFO
for tier-1. Spool >10k records/256 MiB → `mirror.lag`, throttle new
sessions, never drop. Gap/mismatch → `audit.broken` + cell `QUARANTINED`.
Tier-1 same-UID cells: `mirror_integrity: best-effort` in every
status/report.

**Evidence fan-in**: `cell evidence collect` aggregates session reports,
screenshots, recordings (opt-in), comms digests, system state into
`evidence/<report-id>/report.json` with audit heads, mirror head, and
per-artifact sha256 cross-referenced to audit seq; the report itself is
chained and mirrored.

**Health**: `cell status` / `fleet status` combine DSH sessions, XMPP/
msgboard activity, cgroup PSI (`memory.pressure avg10 > 25` or oom_kill →
`DEGRADED`; `mirror.lag > 1000` or `audit.verified:false` → `QUARANTINED`).
Cells cannot query each other's status. Cross-cell traffic, if ever
enabled, transits a parent-run gateway logging allow and deny identically
(digests only; denied payloads 24 h quarantine 0600); gateway down →
cross-cell sends fail-closed, local comms continue.

## 9. Lifecycle and CLI

`agentctl cell <verb>`, §5.3 conventions: exit 0/1/2/3, `--json`
everywhere, NEEDS_ROOT prints the exact `sudo scripts/provision-cell.sh …`
line, never auto-sudo, never silently degrades tier.

| Command | Purpose |
|---|---|
| `cell create --spec cell.toml` | Validate, allocate id/UID/ranges, write `cell.json` (`created`); no processes |
| `cell provision <id>` | Root-side principal/cgroup/netns materialization; `--check` OK/MISSING/DRIFT |
| `cell bootstrap <id>` | §6 sequence; `--only comms\|dsh\|seed\|register` resumes |
| `cell start/stop <id>` | Resume/freeze; stop drains 5 s, comms stopped last; `--suspend-ttl` (≤25% cumulative) |
| `cell status <id>` / `fleet status` | §8 fan-in; `--watch` |
| `cell evidence collect` / `cell report` | §8; `--full`, `--record` |
| `cell snapshot <id>` | cgroup freeze + rsync + `snapshot.json`; refuses unverified chain without `--force` |
| `cell clone <id> --to spec.toml` | New id/UID/domain/credentials; genesis `cell.cloned_from` |
| `cell destroy <id>` | `cgroup.kill` → revoke comms+API key → `userdel` → archive chains → remove root; keeps evidence |
| `cell gc` | Reap TTL/lease-expired, orphans; dry-run default, `--apply`; every reap audited |
| `cell audit verify` / `cell mirror status` / `cell quota show\|reset` / `cell comms snapshot` | §8/§7/§5 |

`cell.toml`: `version, [account] tier/name, [resources]
display_base/port_base/pids_max/memory_max/cpu_max/max_depth, [network]
policy=netns + egress allowlist, [comms] stack/xmpp_domain, [dsh]
profile/root_agent_role/fleet_size_max/model_quota, [lifecycle] ttl/lease/
snapshot_retention/on_ttl_expiry`. Validation: port outside range,
`max_depth>0` without root tier, range collision, `ttl<lease` →
`spec_invalid`.

**TTL/lease/GC**: TTL is hard wall-clock from `bootstrap_ok`; lease is
controller-observed liveness (DSH session events + msgboard traffic — a
hostile cell cannot renew itself, mirroring I7). GC reaps with reason
codes; flock `cell.json` against start/destroy/snapshot races; clock skew
handled by monotonic + wall timestamps both audited.

## 10. Threat model delta

New adversary **A6: commissioned cell turned hostile** (escape to host,
attack siblings, tamper audit, run up model bills, exfiltrate via comms).

| ID | Threat | Mitigation |
|---|---|---|
| T-C1 | Cell reaches host files / `:0` | Dedicated UID + mount-ns masking + no-new-privs + cleared bounding set |
| T-C2 | Cell attacks sibling | Per-cell UID + per-cell netns loopback + masked sibling roots + private /tmp |
| T-C3 | Comms-fabric escape (federate/dial out) | s2s disabled AND no route to host loopback; root-owned config; nftables allowlist |
| T-C4 | Audit tampering from inside | Root-owned append-via-socket + parent mirror head anchoring |
| T-C5 | Model-bill shared fate | Per-cell quota proxy + dummy key in cell; revocation part of destroy |
| T-C6 | Exfiltration via allowed egress | Residual; per-cell keys (attribution), prompt-digest audit, approval for non-LLM egress |
| T-C7 | Userns/remount escape | Seccomp blocks unshare/mount/pivot_root; hidepid=2 |
| T-C8 | DoS (fork/memory/disk) | Cell cgroup pids/memory/swap=0/cpu/io; disk quota on state root |
| T-C9 | Survives revoke | `cgroup.kill` (atomic, no pid race) + netns removal + key revocation + `usermod -L` |
| T-C10 | Kernel exploit | Out of scope (§3.4); blast radius now one cell UID+netns+cgroup |
| T-C11 | Broker socket probed from cell | Masked in mount ns; SO_PEERCRED rejects cell UID |

A3 (same-UID) is closed inside service-account cells; A4 strengthened
(per-netns loopback). Tier-1 cells record `isolation_caveat: "A3 residual"`
in `cell.json` and every status output — never silently.

## 11. Capacity and failure modes

Headless cell ≈0.5 GB (Prosody 40–80 MB + DSH 300–600 MB + proxies);
+1 desktop session ≈1.5–2.5 GB (Chromium dominates). On a 32 GB/8-core
host: ~30 headless cells fit; 30 desktop cells do not. Policy: cells
default headless; desktop is a separate grant, max 4 concurrent host-wide;
past ~20 cells consider shared-vhost Prosody (`--xmpp shared-vhost`) as a
documented degrade; `LimitNOFILE=262144`; CPU 15× oversubscribe OK
(LLM-latency-bound). `cgroup.procs` is the liveness source of truth (not
pidfiles); boot-time watchdog reconciles and reaps zombies
(`cell_zombie_reaped`).

Key failure modes: NEEDS_ROOT exit 3 (no fallback); UID/range exhaustion;
partial create → full rollback; netns failure → hard fail; nftables partial
apply → atomic rollback + `degraded-no-egress`; missing cgroup controllers
→ recorded unapplied (§6.1); Prosody crash ≠ session stop; stale pidfile →
status cross-checks pid→uid→cgroup; clone from running cell refused;
mirror backpressure throttles, never drops; `cgroup.kill` absent (old
kernel) → SIGKILL enumeration with documented pid-reuse race; DSH boot
failure (untraversable DSH_HOME) → `dsh_boot_failed`; DSH upgrade engines
mismatch → `cell reprovision`.

## 12. Non-goals (v1)

VM-backed cells (only for third-party untrusted code); live bidirectional
cross-cell comms (gateway is audit-logged, opt-in, never s2s); intra-cell
security boundaries between fleet agents (in-process DSH subagents are
trust, not isolation); device grants (no `devices` controller on this
host).
