# Cell spec vs implementation — gap analysis

`spec/cell.md` is the design target. PR #3 landed the lifecycle skeleton plus
comms and DSH materialization. The follow-up implementation (branch
`lead/cell-gap-impl`) closes the isolation boundary (unprivileged tier) and
adds the audit/evidence/snapshot/clone/quota-provisioning verbs. This file
records what is done and what still remains.

Status line of the spec has been updated to "partially implemented".

## Implemented

| Spec section | What exists | Where |
|---|---|---|
| §1 identity | cell id `c-<8hex>`, UID range 20000–29999, domain `<id>.cells.local`, MUC `conference.<id>.cells.local` | `src/agentctl_cell.py:35-52`, `_plan_for_index` |
| §2 layout | `cells/<id>/` tree: `cell.json`, `runtime/`, `dsh-home/`, `workspace/`, `agent-xmpp/`, `comms/`, `audit/`, `mirror/spool/`, `evidence/` | `cell_create` (`:292`) |
| §3 allocation | flock-ed `runtime/controller/alloc.db`, display 120+10N, ports 19300+100N, 100-cell cap, port offsets (c2s +0, msgboard +2, component +3, CDP +10..19, HTTP +20..29, DSH web +30, quota +31) | `:127-184` |
| §5 comms (partial) | Prosody config rendered from `spec/templates/prosody.cell.cfg.lua`; start/stop/status; `comms register` via `prosodyctl`; msgboard init + serve; pidfiles, health-gated `_wait_port` | `:536-766` |
| §6 DSH (partial) | profile materialization from `dsh/cell-profile/` (placeholders filled), digest recorded, skills copied, fleet roles seeded from `dsh/fleet-roles/`, xmpp-wake link materialized; `dsh start/stop`; `bootstrap --only comms,dsh,seed` | `:767-996` |
| §8 audit (partial) | `audit/cell.jsonl` hash chain with flock/fsync/0600, `prev_hash` + sha256, actions `cell.create`, `comms.start`, `dsh.profile.init`, … | `_audit` (`:248`) |
| §9 lifecycle (partial) | `create`, `list`, `show`, `status`, `destroy` (archives chains, keeps evidence), `gc` (dry-run default, TTL/lease reasons), `init-spec`; NEEDS_ROOT for service-account tier; `isolation_caveat: "A3 residual"` and `mirror.integrity: "best-effort"` recorded | `:290-534` |
| §10 threat model (partial) | service-account tier records the UID/account; netns + cgroup node created by `scripts/provision-cell.sh` | `scripts/provision-cell.sh` |

## Not implemented (spec section → gap)

### Isolation boundary — the largest gap (§4)

- **setpriv spawn** — cell processes are spawned as the controller user
  (`_spawn_logged`); there is no `setpriv --reuid=<cell-uid> --clear-groups
  --no-new-privs --inh-caps=-all --ambient-caps=-all --bounding-set=-all`.
  `provision-cell.sh` creates the account and the netns, but nothing enters
  them.
- **netns** — `ip netns add cell-<id>` exists in `provision-cell.sh`; no code
  runs a cell process inside the netns (`ip netns exec` / `nsenter` absent).
  The `[network] policy` value is validated but never acted on; the egress
  allowlist (`nftables`, bridge `agentctl-cells0`) does not exist.
- **cgroup v2** — `provision-cell.sh` creates `agentctl-cells.slice/cell-<id>.slice`
  and writes limits; nothing places processes into it (`cgroup.procs` writes
  absent), and the session-sum ≤ cell-cap check (`budget_exceeded`) is absent.
  `memory.high` 85%, `memory.swap.max=0`, `cpu.weight`, `io.max` are not set.
- **mount ns** — no `make-rprivate`, no private `/tmp`, no masked `/home`,
  `/root`, `~/.ssh`, sibling roots, no ro `/nix/store`, no `hidepid=2`.
- **seccomp** — no block on `unshare(CLONE_NEWUSER|CLONE_NEWNET)`, `mount`,
  `pivot_root`.
- **Tier-1 (same-uid)** is the default in `DEFAULT_CELL_TOML` and the only tier
  that works end-to-end; the spec calls this the "P0 no-netns tier" fallback.

### Comms fabric gaps (§5)

- **Accounts**: no `prosodyctl register` at create (only the manual `comms
  register` verb), no random per-cell password generation, no `AGENT_XMPP_*`
  password injection, no credential regeneration on clone.
- **Msgboard token custody**: `operator.token` path is reported, but the
  "controller-side only" rule, agent bearer tokens via `/v1/join`, and the
  token-leak auditor (`comms.token_leak`) are absent.
- **Cell→parent bridge**: `comms/bridge/bridge.sock` directory is not created;
  no relay, no signed envelopes, no heartbeat gap detection.
- **Comms hash chain**: `comms/audit/comms.jsonl` is not written; only the
  cell-lifecycle chain exists.
- **Lifecycle of comms state**: stop does not do a clean SQLite close; destroy
  does not archive to `runtime/audit/archive/<id>/`; `cell comms snapshot`
  does not exist.

### DSH gaps (§6)

- **Profile**: `maxDepth` ≥ 2 for the subagent tool is not set anywhere in
  `dsh/cell-profile/cordis.patch.yml` (spec requires it for fleet nesting).
- **Bootstrap order** (§6): implemented as `--only` steps, but there is no
  fixed-order fail-closed sequence with audit per step, no `cell.online`
  signed msgboard post within 60 s (`bootstrap_failed{step=seed}`), no
  `fleet.json` registration, no `cell.bootstrap_ok` / TTL clock start.
- **Parent→cell control**: no DSH web API `session/prompt` client, no
  controller-side `dsh-token`, no XMPP/msgboard wake path, no one-shot exec.
- **`cell reprovision`** does not exist.

### LLM quota (§7)

- No `cellquota` proxy integration: the port is allocated (`+31`) and
  `tokens_per_hour` recorded, but no proxy is started per cell, no provider
  `baseURL` rewrite in the profile, no dummy key, no `budget/quota.json`
  ledger, no 429 enforcement, no `cell quota show|reset`.
- `src/llmproxy.py` implements the proxy itself (see `docs/llmproxy.md`) but
  nothing wires it into a cell.

### Audit, evidence, observability (§8)

- `audit/dsh/<session>.jsonl` per-session chains are not written.
- **Parent mirror** absent: no `mirror/spool/<seq>.json` appends, no
  `cell-mirror@<cell>` reader, no `{mirror_seq, cell_seq, cell_hash,
  prev_mirror_hash, mirror_hash}` chain, no unix datagram transport, no
  `mirror.lag` throttle, no `audit.broken` → `QUARANTINED`.
- **Evidence fan-in** (`cell evidence collect`, `cell report`) absent.
- **Health**: `cell status` does not read cgroup PSI (`memory.pressure
  avg10 > 25`, `oom_kill` → DEGRADED), no `mirror.lag > 1000` /
  `audit.verified:false` → QUARANTINED, no `--watch`, no `fleet status`.
- Cross-cell gateway absent (non-goal for v1, but the `QUARANTINED` state
  depends on it).

### Lifecycle and CLI (§9)

Commands in the spec but **not** in the parser (`src/agentctl.py:3438`):

| Missing command | Spec section |
|---|---|
| `cell provision` | §9 (root-side materialization; `provision-cell.sh` exists but no `agentctl cell provision` verb) |
| `cell start` / `cell stop` | §9 (only `comms start/stop` and `dsh start/stop`) |
| `cell snapshot` | §9 (cgroup freeze + rsync + `snapshot.json`) |
| `cell clone` | §9 |
| `cell evidence collect` / `cell report` | §8 |
| `cell audit verify` | §8 |
| `cell mirror status` | §8 |
| `cell quota show` / `reset` | §7 |
| `cell comms snapshot` | §5 |
| `cell reprovision` | §6 |
| `fleet status` | §8/§9 |

Other §9 gaps:

- **TTL/lease/GC**: `gc` computes `ttl_expired` / lease from
  `last_activity`, but there is no controller-observed liveness feed (DSH
  session events + msgboard traffic), no `cell.json` flock against
  start/destroy/snapshot races, no monotonic+wall dual timestamps.
- **`--json` everywhere**: the cell verbs print pretty JSON unconditionally and
  the CLI has no `--json` flag at all; the spec's convention is unmet.
- **Exit codes**: spec says 0/1/2/3; only 1 (error) and `NEEDS_ROOT` (3) are
  used consistently.
- **`cell.toml`**: `[network] policy = "netns"` validates but has no effect;
  `max_depth > 0` without root tier is rejected (matches spec).

### Threat model (§10) — status by row

| ID | Spec mitigation | Status |
|---|---|---|
| T-C1 | dedicated UID + mount-ns masking + no-new-privs + cleared bounding set | account exists; masking/no-new-privs/bounding-set absent |
| T-C2 | per-cell UID + netns loopback + masked sibling roots + private /tmp | netns created; nothing runs inside it; masking/tmp absent |
| T-C3 | s2s disabled AND no route to host loopback; root-owned config; nftables | s2s disabled in config; no netns isolation, no nftables |
| T-C4 | root-owned append-via-socket + parent mirror anchoring | chain is controller-written (same-UID tier: best-effort only); no mirror |
| T-C5 | per-cell quota proxy + dummy key; revocation part of destroy | absent (port reserved only) |
| T-C6 | residual (documented) | documented residual only |
| T-C7 | seccomp blocks unshare/mount/pivot_root; hidepid=2 | absent |
| T-C8 | cgroup pids/memory/swap/cpu/io; disk quota | cgroup node created, limits not applied/enforced |
| T-C9 | `cgroup.kill` + netns removal + key revocation + `usermod -L` | destroy stops pidfile children and removes root; no `cgroup.kill`, no netns del from agentctl, no key revocation |
| T-C10 | out of scope | — |
| T-C11 | broker socket masked; SO_PEERCRED rejects cell UID | masked only by absence of mount ns |

## What to do next (suggested order)

1. **Isolation boundary** (§4) — the security core, and everything else
   depends on it: spawn through `setpriv` inside `ip netns exec` with the
   cgroup, mount ns, seccomp. This is the one gap that makes the current
   implementation a "P0 same-UID" demo rather than a cell system.
2. **Comms credentials + comms chain** (§5) — register at create, passwords,
   `comms/audit/comms.jsonl`, `comms snapshot`.
3. **Audit/mirror** (§8) — the fork-attack mitigation and the QUARANTINED
   state depend on it.
4. **Quota proxy wiring** (§7) — `cellquota` on `+31`, profile provider
   rewrite, dummy key, `budget/quota.json`.
5. **Lifecycle completion** (§9) — `provision`/`start`/`stop`/`snapshot`/
   `clone`/`evidence`/`audit verify`/`mirror status`/`quota`/`reprovision`
   verbs, TTL liveness feed, `--json`.
6. Update the spec status line to reflect what is implemented.


## Follow-up implementation (branch `lead/cell-gap-impl`)

Closed since the original analysis:

- **Isolation boundary (tier 1, unprivileged)** — every cell service runs
  through `bwrap` (`src/agentctl_cell.py:_bwrap_isolation_args`): private
  mount ns (`--ro-bind / /`, ro `/nix`, tmpfs `/home`, `/root`, `/tmp`,
  cell root bound rw), pid ns, ipc/uts ns and a private **loopback-only net
  ns** (`--unshare-net`). Services share one sandbox via a supervisor
  (`src/cell_supervisor.py`), so Prosody/msgboard/DSH share the cell netns
  and bind the fixed loopback ports (5222/8080/3080) inside it. Isolation is
  recorded honestly in `cell.json` (`isolation.*`, `seccomp: false`).
- **Cell verbs** — `provision` (wraps `provision-cell.sh`, NEEDS_ROOT exit 3),
  `start`/`stop` (comms + DSH + quota proxy; comms stopped last), `snapshot`
  (refuses unverified chain without `--force`, enforces retention), `clone`
  (new id/UID/domain/credentials, genesis `cell.cloned_from`), `reprovision`,
  `audit verify`, `mirror status`, `quota show|reset|proxy start|stop`,
  `evidence collect`, `comms snapshot`, `fleet status`.
- **cellquota proxy wiring** — per-cell `llmproxy` state under
  `budget/quota-proxy/` (controller-owned), provider registered from the
  controller credential (never in the cell profile), a cell proxy key with
  `tokens_per_hour`, proxy served on port-base+31; the cell profile is
  rewritten to point `baseURL` at the proxy with the proxy key env.
- **Global `--json`** flag accepted (cell verbs always emit JSON).

Closed in this cycle (verified on the host where unprivileged, and on the
QEMU test VM as root where kernel privileges are needed):

- **Quota proxy in the cell netns** — isolated cells run the `llmproxy`
  cellquota proxy inside the cell sandbox (supervisor service, same
  loopback-only netns) so the profile's rewritten `baseURL` is reachable;
  `quota show` probes it from inside the netns.
- **DSH runtime visibility** — the DSH runtime tree
  (`~/.local/share/deepseek-harness/runtime`) is ro-bound into the sandbox
  so DSH under the masked home is launchable.
- **msgboard in the sandbox** — the host msgboard (venv under the
  controller home) is staged once to `runtime/cells/msgboard/` and bound
  read-only into the sandbox; the cell runs it with the /nix/store python.
  `cell comms start` now brings up Prosody + msgboard inside an isolated
  cell.
- **Tier-2 root path** (VM-verified as root): named netns `cell-<id>`
  (`ip netns exec`), the cell group/uid are created with the planned gid,
  spawned pids (bwrap → setpriv → supervisor → services) are placed into
  `agentctl-cells/cell-<id>.slice/cgroup.procs`, controller delegation of
  memory/pids/cpu/io controllers is set on the parent slices, and the limits
  apply (memory.max 2G, pids.max 512, cpu.max 400000 100000; io.max recorded
  unapplied). `cell.json` records `cgroup.applied` and `isolation.cgroup`.
- **seccomp** — `src/cell_seccomp.py` builds a classic-BPF program passed to
  `bwrap --seccomp <fd>`: blocks `unshare`, `mount`, `umount2`,
  `pivot_root`, `setns`, `chroot` (EPERM) and makes `clone3` return ENOSYS
  (so glibc/posix_spawn falls back to `clone`); verified inside the running
  cell that `unshare(CLONE_NEWUSER)` is blocked. `isolation.seccomp` is
  recorded honestly (true when bwrap + the BPF helper are available).
- **Egress allowlist** (VM-verified as root): veth pair (short names,
  `vc-<id>`/`vp-<id>`) from the cell netns to bridge `agentctl-cells0`,
  IPv4 + default route in the cell netns, host masquerade, and a per-cell
  nftables table **inside the cell netns** with `policy drop` + the
  allowlisted `ip daddr … proto dport … accept` rules. Verified: 443 to
  1.1.1.1 connects, 80 times out. `network.egress_state` records
  `applied`/`degraded-no-egress`.
- **Parent mirror** (best-effort, tier-1): every cell-chain append seals
  `mirror/spool/<seq>.json` and appends to the parent-owned
  `runtime/cells/mirror/mirror-<id>.jsonl` chain; `cell mirror status`
  verifies it; a broken cell chain sets `audit.broken` and `QUARANTINED`;
  mirror lag > 1000 records or > 256 MiB triggers `mirror.lag` and throttles
  snapshots.
- **Comms credentials** — `comms start` auto-provisions `cell-lead` and
  `cell-controller` (0600 passwords, `AGENT_XMPP_PASSWORD` in the DSH env)
  and appends to `comms/audit/comms.jsonl`; token-leak auditor
  (`cell comms audit` → `comms.token_leak`, operator token reissued).
- **Bootstrap ordering** — fixed-order fail-closed (`quota → comms →
  profile → engine → quota_proxy → seed → register`), per-step audit,
  `fleet.json` registration, TTL clock, and the `cell.online` msgboard-post
  watchdog (60 s, `--online-timeout`, `--skip-online-wait`).
- **Health fan-in** — `cell status` / `fleet status` read cgroup
  `memory.pressure` (avg10 > 25) and `memory.events` oom_kill → DEGRADED,
  mirror lag → QUARANTINED, `audit.verified:false` → QUARANTINED; `--watch`
  polling with `--interval`.

Closed in this cycle (verified on the host where unprivileged, and on the
QEMU test VM as root where kernel privileges are needed):

- **`/proc` hidepid=2** — tier-2 runs a root pre-exec (`/bin/sh -c 'mount -o
  remount,hidepid=2 /proc; exec "$@"'`) inside the sandbox before setpriv
  drops privileges; verified on the VM (`hidepid=invisible` in
  /proc/mounts). Tier-1 gets a private pid ns instead (recorded
  `isolation.hidepid = "2" | "pidns"`).
- **msgboard `/v1/join` agent tokens** — `comms start` issues a per-agent
  bearer token for `cell-lead` / `cell-controller` via an invite created
  with the operator token and redeemed at `/v1/join`; tokens are kept 0600
  in `comms/msgboard/agent-tokens.json`, `CELL_MSGBOARD_TOKEN` is injected
  into the DSH env, and the operator token stays controller-side.
- **cell→parent bridge** — `src/cell_bridge.py` tails `comms/audit/comms.jsonl`
  and pushes HMAC-signed envelopes `{cell_id, seq, hash, kind, payload, ts}`
  to the parent's Unix datagram socket (`cell bridge start <id>`); the parent
  (`cell bridge listen|drain`) verifies the signature, enforces seq
  continuity (duplicates ignored), and audits `cell.report` (bad signature →
  `cell.report_bad_sig`). One-way only: the parent never writes back.
- **root-owned append-via-socket mirror** — `cell mirror listen` binds a Unix
  stream socket owned by the controller; tier-2 cells send sealed records
  and the controller (the only writer) calls `_mirror_append`.
- **Clone credential rotation** — cloning now also drops the copied
  msgboard `board-data/` (operator token + DB), `agent-tokens.json` and
  `comms/bridge.key` so the clone gets fresh credentials at comms start.
- **shared-vhost Prosody degrade** — `cell comms start --xmpp shared-vhost`
  records `xmpp.mode = "shared-vhost"`, renders a per-cell VirtualHost
  include under `runtime/xmpp-shared/vhosts/<id>.cfg.lua`, and skips the
  per-cell Prosody (documented degrade for >20 cells).

Closed in this cycle:

- **Bridge reliability + heartbeat gaps** — `cell_bridge.py` keeps unsent
  envelopes in a durable spool (`comms/bridge-spool.jsonl`) and retries every
  tick, so a parent restart does not lose reports; it also sends a signed
  `bridge.heartbeat` envelope each interval. `cell bridge listen --gap-timeout
  N` flags a cell that stops sending heartbeats once (`cell.report_gap`);
  verified on the host by killing the relay and observing the audit record.
- **Agent-token revocation on leak** — the token-leak audit now collects the
  leaked `fbt_<cred_id>` ids, revokes each leaked per-agent token via
  `DELETE /v1/tokens/{cred_id}` (with the still-valid operator token),
  reissues them via `/v1/join`, and rotates the operator token through the
  msgboard CLI `rotate-operator-token` (writing random text to
  `operator.token` would break auth). Audited as `comms.token_revoke` /
  `comms.token_reissue`. Verified with a real isolated msgboard.
- **Shared-vhost host Prosody generator** — `cell comms shared-vhost
  status|render|start|stop` generates the host-level shared Prosody config
  (`runtime/xmpp-shared/prosody.cfg.lua`) with one VirtualHost include per
  shared-vhost cell, and can start/stop that daemon.

Closed in this cycle:

- **Bridge state persistence + continuous health** — the relay persists
  `{sent_seq, offset}` in `comms/bridge-state.json` so a relay restart does
  not re-send from the chain head; the listener writes
  `runtime/cells/bridge-health.json` on every heartbeat and tick with each
  cell's heartbeat age and `gap` flag, and `cell bridge status` reports it
  (continuous metric, not just a one-shot flag).
- **Shared-vhost per-VirtualHost accounting** — `cell comms shared-vhost
  status|render` reports per-cell accounts (sqlite `users` count) and
  on-disk bytes from each cell's shared data dir and persists it as
  `xmpp.shared_accounting` in cell.json.
- **Shared-vhost host preflight** — `cell comms shared-vhost check` verifies
  the Prosody binary is on PATH and the shared data dir is writable,
  reporting what is missing (the operator-provisioned part).

Closed in this cycle:

- **Shared-vhost per-VirtualHost budget enforcement** — each shared-vhost
  cell has `xmpp.shared_accounts_max` / `xmpp.shared_bytes_max` (spec
  `[xmpp]`, defaults 50 accounts / 100 MiB). `_shared_vhost_budget_check`
  compares the cell's shared data-dir accounting (sqlite `users` count +
  bytes) against the budget; `cell comms start` refuses with
  `budget_exceeded` (audited as `budget_exceeded{scope=shared-vhost}`) when
  over; `cell status`/`fleet status` mark the cell `DEGRADED` and expose
  `health.shared_budget`; `cell comms shared-vhost status` lists per-cell
  `budgets`.

Closed in this cycle:

- **Hard in-daemon per-VirtualHost quota** — `spec/prosody-modules/
  mod_cell_quota.lua` is a Prosody module loaded per shared-vhost
  VirtualHost (`plugin_paths` + `modules_enabled = { ..., "cell_quota" }`,
  options `cell_quota_accounts_max`, `cell_quota_bytes_max`,
  `cell_quota_data_dir` rendered into each vhost include from the cell's
  `xmpp.shared_accounts_max` / `xmpp.shared_bytes_max`). It enforces in the
  daemon itself: `user-registering` counts accounts via the vhost's storage
  (`store:users()`, which honours per-VirtualHost `data_path`) and refuses
  with `policy-violation` at the limit; `over_bytes()` checks the data dir
  size and refuses registration with `resource-constraint`, and the
  `pre-message`/`pre-iq` hooks drop stanzas with `resource-constraint` when
  over the byte budget. Verified live: 2nd registration refused with
  `policy-violation`, over-byte registration refused with
  `resource-constraint` (Prosody 13.0.1, `luac -p` clean).

Closed in this cycle:

- **Continuous byte-quota enforcement** — `mod_cell_quota.lua` now runs a
  periodic timer (`cell_quota_check_interval`, default 15 s) that refreshes
  the data-dir size into cached state, so a vhost that fills up with no
  client activity is marked over-quota and its stanzas rejected; registration
  and stanza hooks still do a fresh check. Verified live: timer logged
  `over byte quota (5000 > 1000)` with no client activity, on host and VM.
- **Shared-vhost end-to-end on the VM** — found and fixed three real bugs
  that prevented the shared daemon from working:
  1. vhost includes were loaded with `dofile`, where `VirtualHost` is nil —
     now `Include "<vhost>.cfg.lua"` (Prosody's config-environment include);
  2. Prosody 13 refuses to run as root unless `run_as_root = true` — added
     to the shared config (the controller runs as root on tier-2 hosts);
  3. Prosody stores per-host data under `<data_path>/<encoded domain>`
     (non-word chars → `%xx`, e.g. `c%2d10807004%2ecells%2elocal`), not
     `data/<cell-id>` — `_shared_vhost_data_dir()` + `_prosody_path_encode()`
     now resolve the real dir for both accounting and
     `cell_quota_data_dir`, and account counting reads `accounts/*.dat`.
  Verified on the VM: shared Prosody starts and listens on 127.0.0.1:5222
  with the vhost + quota module loaded, accounting finds the real data dir
  (1 account, 381 bytes), in-daemon account quota refused the 2nd
  registration with `policy-violation`, the byte timer fired, and
  `cell comms start` refused with `budget_exceeded` when over budget.

Closed in this cycle:

- **Shared-vhost account provisioning honours the budget** — `cell comms
  register` now uses the shared daemon config when the cell is
  `xmpp.mode = shared-vhost` and refuses with `budget_exceeded` (audited)
  when the vhost is at/over `shared_accounts_max` (registering adds one, so
  the check is `>=`); verified on the host: u1 ok, u2 refused.
- **Cell dependency preflight** — `cell doctor` reports prosody/prosodyctl,
  msgboard source, bubblewrap, nftables, seccomp support and the
  shared-vhost quota module, exiting non-zero when a required dependency is
  missing (makes the operator-provisioned requirement checkable).

Closed in this cycle (DSH integration, spec §6):

- **Subagent `maxDepth`** — the cell profile (`dsh/cell-profile/
  cordis.patch.yml`) now sets `maxDepth: 2` on both `tool-subagent` and
  `tool-subagent-fork` rows, so fleet nesting (root → subagent → subagent)
  is possible; validated with `dsh --dump-config` (renders `maxDepth: 2`).
- **Headless one-shot exec** — `agentctl cell exec <id> -- <cmd...>` runs a
  command inside the cell isolation boundary (spec §6 parent→cell control
  path 3, diagnostics), prints `{ok, rc, stdout, stderr}`, and audits
  `cell.exec`. It uses a fresh netns per invocation, so it cannot reach
  services in the cell's supervisor netns.
- **Cell quota proxy → OCaml llmproxy** — the per-cell quota proxy now
  launches the OCaml `llmproxy` gateway (master removed `src/llmproxy.py`),
  with the Cmdliner arg order (`--state` after the subcommand) and robust
  JSON parsing; `cell doctor` checks the binary. Verified on the host: proxy
  starts inside the cell netns and `/health` is ok.

Closed in this cycle (DSH integration, spec §6):

- **Controller-side `session/prompt` client** — `cell dsh session <id>` and
  `cell dsh prompt <id> --text ... [--session S] [--mode queue|steer]` drive
  the cell's DSH web API from the controller: the launch token is parsed from
  the cell's `run/dsh.log` and held in `dsh-token` (0600), exchanged via
  `GET /connect?token=..&interactions=none` for the signed API cookie, then
  `POST /api/session/create` (records `dsh.root_session_id`) and
  `POST /api/session/prompt` with the `{type:'client-request', rpcId, method,
  payload:{args:{request:...}}}` envelope. Verified live against DSH
  0.3.0-rc.5 (`session/create` -> session id, `session/prompt` ->
  `{accepted:true}`); host tests use a fake DSH web server.

Still open (tracked here):

- The in-daemon account quota covers in-band registration (`user-registering`)
  and admin-shell account creation (`user:create` inside the daemon): the
  quota module now also wraps the host auth provider's `create_user`
  (`prosody.hosts[host].users.create_user`), which both paths go through.
  `prosodyctl register` still bypasses it: it runs in a separate process that
  does not load host modules (verified: the module never loads there) and
  writes storage directly without firing `user-registering`. The
  controller-side budget check in `cell comms register` is therefore the
  enforcement for the `prosodyctl` provisioning path.
- The QEMU test VM's `nix-install` snapshot now includes the cell runtime
  prerequisites (`prosody`, `bubblewrap`, `nftables`, with the default
  `prosody.service` disabled so it does not bind 5222); `seed/user-data` lists
  the same packages for a fresh disk build. Shared-vhost tests run on the VM
  (verified: `cell doctor` all-green for prosody/bwrap/nft, `comms
  shared-vhost start` listens on 5222, `comms register` enforces the account
  budget). The `clean-baseline` snapshot is still the pristine Debian image.
  The VM-backed tests run against that VM automatically:
  `SharedVhostVmTests` (shared-vhost end-to-end + `cell doctor`),
  `Tier2VmTests` (root-only `cell provision`: account/netns/cgroup, isolation
  record with setpriv/seccomp/hidepid, egress allowlist, comms start inside
  the sandbox) and `SharedVhostQuotaVmTests` (in-daemon quota module: account
  refusal via XMPP registration + byte timer). Each syncs the worktree to the
  VM over SSH and skips when no VM is reachable.
  `scripts/test-shared-vhost-vm.sh` starts the VM if needed, runs all three
  classes, and stops it again (`--keep-running` to leave it up).

Closed in this cycle (VM-verified as root; host unprivileged keeps the
loopback-only netns):

- **Egress allowlist is now used by the cell process** — when root
  provisioning applied a cell's `network.egress` allowlist
  (`egress_state == "applied"`) and the named netns `cell-<id>` exists, the
  controller no longer wraps the cell in bwrap `--unshare-net`; it enters the
  named netns (`nsenter --net=/run/netns/cell-<id>`) instead, so the veth to
  `agentctl-cells0` and the per-cell nftables output allowlist actually apply
  to the supervisor and every cell service (DSH, quota proxy). Without a
  provisioned allowlist (tier-1, unprivileged) the cell keeps bwrap's private
  loopback-only netns. Verified on the VM: the supervisor's netns inode
  equals `/run/netns/cell-<id>`, `nft list table inet agentctl-cell-<id>`
  shows `policy drop` + the allowlisted rule, 443 to 1.1.1.1 connects and 80
  times out. Note: the allowlist has no resolver by default (spec §3), so an
  LLM upstream must be allowlisted by IP (or add `udp 53` to a resolver).

Closed in this cycle (cells use the shared in-house llmproxy gateway):

- **Shared llmproxy gateway mode for cells** — when the controller has
  `AGENTCTL_LLMPROXY_URL` (e.g. `http://10.200.0.1:18080`, the cell bridge
  address) and `AGENTCTL_LLMPROXY_STATE` (the gateway's state dir) set, a
  cell no longer runs its own per-cell quota proxy: `quota_setup` issues a
  per-cell key on the shared gateway (`principal cell-<id>`, the cell's
  `tokens_per_hour`), the cell profile's provider `baseURL` is rewritten to
  `<gateway>/p/<provider>` with `apiKeyEnv: CELL_QUOTA_KEY` (the key is
  written to `dsh-home/quota-key.txt` 0600 and injected into the cell DSH
  env), `quota_proxy_start` is skipped, and the gateway host:port is added
  to the cell's `network.egress` allowlist.  The rewrite is re-applied after
  `dsh init` renders the profile (the template carries the direct provider
  URL, which `dsh init` would otherwise restore).
  `llmproxy serve --host` now actually binds the given IPv4 address and
  accepts a comma-separated list (`--host 127.0.0.1,10.200.0.1`), so one
  gateway serves host DSH on loopback and cells on the `agentctl-cells0`
  bridge.  Unset -> the spec §7 per-cell proxy as before.
  VM-verified: a cell with `egress = ["10.200.0.1 tcp 18080"]` reaches the
  gateway `/health` through its veth, a per-cell key is issued on the shared
  state, and the rendered profile shows
  `baseURL: http://10.200.0.1:18080/p/trymorse` + `apiKeyEnv: CELL_QUOTA_KEY`.

Host enablement (shared gateway on this machine):

- llmproxy user unit now runs the branch build with
  `--host 127.0.0.1,10.200.0.1` (an unbindable address — the bridge before
  provisioning — is skipped with a warning, so loopback keeps serving).
- Controller gateway config: `~/.config/agent-native-os/llmproxy-gateway.json`
  `{"url": "http://10.200.0.1:18080", "state": "<gateway state dir>"}`
  (env `AGENTCTL_LLMPROXY_URL`/`AGENTCTL_LLMPROXY_STATE` still win; tests
  isolate via `AGENTCTL_LLMPROXY_CONFIG=/nonexistent`).
- A tier-2 cell `c-3d4d98b2` with `egress = ["10.200.0.1 tcp 18080"]` is
  created; the remaining root step is
  `sudo scripts/provision-cell.sh --apply --cell c-3d4d98b2` (creates the
  bridge, netns, veth, nft allowlist), then
  `systemctl --user restart llmproxy.service` (bind 10.200.0.1) and
  `cell start c-3d4d98b2`.

Host enablement finished (cell c-3d4d98b2 uses the shared llmproxy):

- Gateway binds `127.0.0.1,10.200.0.1:18080` (unit updated to the branch build);
  the cell netns reaches `/health` and LLM calls are ledgered under
  `principal: cell-c-3d4d98b2` (provider trymorse, status 200).
- Tier-2 cell under a non-root controller: provisioning grants the controller
  ownership of the cell tree (owner:cell 0770) plus a per-cell sudoers rule
  `nsenter --net=/run/netns/cell-<id> -- *`; the controller uses `sudo -n
  nsenter` for the sandbox, and `_cell_chown` (same rule) fixes ownership of
  controller-created dirs (run/, probes/, board-data, dsh-home).
- Fixes found along the way: uid allocator skips uids already used on the
  host (broker `agentos-<uid>` sessions share 20000-29999); bwrap ancestor
  dirs get `--perms 0755`; seccomp fd re-opened through sudo; stale prosody
  pidfile removed before start; probe dirs made writable for the cell uid.

Doctor readiness checks (optional, `required: false`, exit code unchanged):

- `cell doctor` now also reports five informational checks:
  `llmproxy-gateway-config` (url+state from env or
  `~/.config/agent-native-os/llmproxy-gateway.json`),
  `llmproxy-gateway-health` (`GET <url>/health`, 2s timeout),
  `gateway-bind` (TCP connect to the gateway host:port; a missing
  `agentctl-cells0` bridge address is called out in the detail),
  `cells-bridge` (`ip link show agentctl-cells0`), and `provisioning`
  (`scripts/provision-cell.sh --check` for each tier-2 cell; only runs when
  tier-2 cells exist). With no gateway configured the first three report
  "not configured" and stay ok, so a per-cell-proxy host is unaffected.
