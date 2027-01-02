# Agent Native OS

A desktop session controller for agents: it creates an isolated, per-session
desktop (private X display, window manager, browser, loopback ports, private
HOME), runs a demo workload in it, and captures verifiable evidence
(screenshots, a screen recording, and a JSON report).

The design goal is an **agent-native OS interface** — an agent that owns a
desktop session and acts on it through an explicit contract — rather than an
agent that shares the human's desktop and clicks blindly. This repository is
the **P0 prototype** of that interface: the session lifecycle, the isolation
primitives, the root broker (`agentosd`), the `agentos` client, and the
evidence harness. What is still target work is listed in [Roadmap](#roadmap).

## Quick start: new agent (broker)

Prerequisites: the host broker is provisioned (`sudo scripts/provision-host.sh --apply`), `agentos` is on `PATH` (or use `./bin/agentos` from a checkout), and the controller user is in the `agentos` group with a token at `~/.config/agent-native-os/token` (or `AGENTOS_TOKEN_FILE`).

```sh
agentos health                                  # broker up? prints ok, version, sessions/max_sessions
agentos --agent-id <your-id> identity           # who am I? agent_id, role, grants, sessions
agentos --agent-id <your-id> session ensure --label "my desktop"
# -> read JSON: session.id (e.g. session-203), status "running"; one session per agent id, ensure is idempotent
agentos --agent-id <your-id> session status     # omit --session for your agent's current session; or --session session-203
agentos --agent-id <your-id> session exec --session session-203 -- sh -c 'id; pwd'
agentos --agent-id <your-id> session destroy --session session-203   # free the UID, display, ports and DB row
```

- **Pass `--agent-id` explicitly** (a CLI flag, not just an env var). A profile token can act for any agent id; without it the broker falls back to the token's own id (`dsh-profile`), so two agents would share one session. Non-profile tokens may only act for their own id.
- **Read the JSON result.** `agentos` prints JSON and exits 0 when the broker request succeeded. `session exec` wraps the command: the broker call is `ok: true` even when the inner command failed — check `result.ok` / `result.exit` and read `result.stdout` / `result.stderr`. The same applies to `session cua` / `session demo` (`result.ok`). For scripts, pipe through `jq -e '.ok and (.result.ok // true)'`.
- **Safety limits.** Broker sessions are per-session UIDs with an isolated network namespace (loopback only) and a bubblewrap sandbox; no `/home`, no host display. Commands run in the session's own HOME (`/var/lib/agent-native-os/runtime/sessions/<sid>`), not your DSH workspace, unless an fs grant adds it. Grants (`fs` ro/rw, `device`, `network: host`) are admin-only (peer UID 0) — never widen isolation to get a task done; ask the human instead. The profile token is shared across same-UID agents. Use `agentos doctor` (admin) to check the broker, toolchain, socket, units and audit chain.
- **Agent tool path.** Inside DSH, use the `agent_desktop` tool (from the separate `@local/dsh-agent-native-os` bundle) rather than shelling out to `agentos` directly; it wraps `ensure`/`status`/`cua`/`demo`/`grant_list`/lifecycle and passes the DSH session id as the agent id. For confined shell execution see the `dsh-sandbox-agentos` plugin.
- **Testing without touching the live profile.** Use a scratch `DSH_HOME` inside your worktree (`.dsh-dev`) and a scratch profile (`--from-default-profile`); see the `dsh-agentos-integration` skill. Never install into `~/.dsh` as a side effect of a test, and destroy any broker session you created for a smoke test.

## What it does today

- **Per-session desktop**: Xvfb display, xfwm4 window manager, a Chromium
  instance with a private profile, a loopback HTTP server, a private D-Bus /
  optional AT-SPI bus, and two bounded Cua Driver runtimes (browser and
  desktop) on separate private sockets. Nothing is shared with the human
  session: no `:0`, no host `XAUTHORITY`, no host D-Bus, no host `$HOME`.
- **Two isolation tiers**:
  - *Same-UID (default, no root)* — session children run as the human. The
    private display, profile, socket and ports are fault containment and
    hygiene, not a security boundary.
  - *Service account (hardened, one root step)* — session children run under a
    dedicated `agentctl` system account via
    `setpriv --reuid --regid --clear-groups --no-new-privs`; the session state
    is owned by that account; the controller's private parent directories get
    traverse-only ACLs. The human and the agent are different Linux principals
    and cannot read each other's session state.
  - *Per-session identity (broker, root)* — `agentosd` creates one throwaway
    `agentos-<uid>` account (UID/GID 20000–29999) per session, starts the
    session through a systemd `agentos-task@<session>.service` unit, and
    deletes the account when the session is destroyed.
- **Root broker (`agentosd`) + client (`agentos`)**: a root systemd service on
  the Unix socket `/run/agent-native-os/broker.sock` (group `agentos`) owns
  agent registry + bearer tokens (SHA-256 hashes), per-session UID allocation,
  fleet and per-agent quotas, the grant store, and the task units. State is a
  SQLite DB at `<state-dir>/controller/state.db` (tables `agents`, `sessions`,
  `grants`). Agents talk to it through `agentos` (`health`, `doctor`,
  `identity`, `agent add|list|remove`, `grant add|list|revoke`,
  `session ensure|create|start|stop|destroy|status|list|cua|demo`); the
  `agentosd` socket checks `SO_PEERCRED`, so admin operations require peer
  UID 0 and an agent token can only see its own sessions and grants.
- **Sandboxed, network-isolated sessions**: broker-created sessions run the
  browser and CUA children inside a bubblewrap sandbox (private `/usr`, `/etc`,
  `/nix`, `/opt`, `/proc`, `/dev`, no `/home` or `/root`) and an unshared
  network namespace with only `lo` by default; `--fail-closed` makes a failed
  bounded CUA runtime a hard error. On `agentctl start`, an isolated session
  also loads an nftables `inet agentos_egress` output chain (policy drop,
  loopback allowed, `allow` list for `egress` mode) inside the session netns
  (`apply_egress_policy`); `host` mode is deliberately unfiltered. Filesystem
  (`ro`/`rw`), device, and `network: host` grants are stored by the broker and
  passed to the session as bwrap bind mounts / network mode.
- **Nested hosts**: an `agentctl` host is one state root with its own sessions,
  displays, ports, and optionally its own dedicated account — one privilege
  tier per nesting level.
- **Nix flake toolchain**: the agent's program environment is one immutable
  store path built from `flake.nix` / `flake.lock`, published at provision
  time, never at agent runtime.
- **Evidence**: every demo run produces screenshots, an x11grab screen
  recording, and a `report.json`; the demo refuses to report `ok: true` when
  any capture is missing.
- **Hash-chained audit**: every session audit record carries `seq`,
  `prev_hash`, and `hash`, and is mirrored to the controller-owned
  `runtime/audit/audit.jsonl`; `audit verify` recomputes the chain and reports
  the first broken record, and `audit tail` follows it.
- **Bounded Cua runtimes**: the preferred path runs two v3 bounded daemons
  (browser-only origin-scoped + desktop-only pid/window-scoped) on separate
  sockets. A standard-mode daemon with `--grant existing-profile` is only an
  audited fallback.
- **Cgroup limits**: a delegated cgroup v2 child applies `pids.max`,
  `memory.max`, and `cpu.max` to every session child; the path, controllers,
  and applied limits are recorded in state and audit.
- **Approval broker**: a controller-owned Unix-socket broker creates
  single-use nonces, enforces TTL and replay checks, and optionally displays a
  zenity prompt on the human `:0` session.
- **DSH integration**: `@local/dsh-agent-native-os` exposes an `agent_desktop`
  tool that forwards `ensure`/`status`/`cua`/`demo`/`grant_list` and the
  lifecycle actions to the broker, using the DSH agent session id as the agent
  id. It is a **separate workspace checkout** (a sibling directory
  `../dsh-agent-native-os`, not part of this repository); link it into a
  profile with `dsh plugin --profile <p> add ../dsh-agent-native-os`. This
  repository ships six Cordis bundles under `dsh/plugins/` with package
  manifests: `dsh-sandbox-agentos` (the `ctx.sandbox` provider),
  `dsh-sandbox-isolation-prompt` (the `sandbox-isolation` prompt section),
  `dsh-xmpp-wake`, `dsh-cell-agentctl` (a `cell` tool + `agentctl-cell` skill that
  drives the `agentctl cell` CLI), `dsh-knowledge` (knowledge tools), and
  `dsh-treasury` (the five `treasury_*` bank tools below).
- **Recursive Treasury bank (`treasuryd` + `@local/dsh-treasury`)**: a
  hardware-wallet-anchored full-reserve budget ledger (`src/treasury/`) where
  each agent principal owns a dedicated secp256k1 keypair and BIP-86 Taproot
  deposit address, parent agents allocate budgets to direct child accounts
  recursively, and external cash-outs require admin approval above a default
  zero auto limit. Includes `--chain-adapter {bitcoin,custom}` with the
  `ChainAdapter` Protocol and `CustomChainAdapter` (confirmed 8-decimal UTXO,
  BIP-340 Schnorr, Bech32m, Bitcoin Script CSV/CLTV profile on `bitcoind` regtest;
  CSV vault helpers built in, raw CLTV delegated to node consensus), a DSH tool
  bundle under `dsh/plugins/dsh-treasury/`, hardened `systemd/treasuryd.service`,
  and the canonical bank runbook [`docs/treasury-bank.md`](docs/treasury-bank.md).
  Canonical crypto/x402/wallet research, security gates, currency-spec worksheet
  (Appendix A), and the cross-track landing plan (section 16.5) are in
  [`docs/research/crypto-wallet-integration.md`](docs/research/crypto-wallet-integration.md).

## Layout

```
bin/agentctl                          CLI wrapper (OCaml ocaml/agentctl binary; Python fallback)
bin/agentos                           broker client CLI (python3 src/agentos.py)
bin/agentosd                          broker daemon (python3 src/agentosd.py)
ocaml/agentctl/                       controller (OCaml): lifecycle, CUA, audit, demo, cells, api-worker
src/agentctl.py                       Python fallback controller (same CLI; used when the OCaml binary is not built)
bin/treasuryd, bin/treasuryctl        treasury bank daemon and operator CLI wrappers
src/treasury/                         full-reserve ledger, chain adapter, PSBT signers, HTTP server
src/agentos.py                        broker client: JSON over the Unix socket
src/agentosd.py                       root broker: agents, grants, quotas, units
systemd/agentosd.service              broker service unit
systemd/agentos-task@.service         per-session task unit (Delegate=yes)
systemd/llmproxy.service              in-house LLM gateway service unit
ocaml/llmproxy/                       the LLM gateway (nix package: .#llmproxy)
flake.nix, flake.lock                 Nix flake: the agent toolchain (spec §5.4)
vendor/cua-driver/                    cua-driver flake input (binary NOT committed)
scripts/provision-service-account.sh  one-time root setup: account, staging, ACLs
scripts/provision-host.sh             one-time root setup: broker, units, token
scripts/run-demo.sh                   create -> start -> status -> demo (same-UID)
scripts/run-hardened-demo.sh          one-shot root: provision + toolchain + session
scripts/run-nested-host-demo.sh       one-shot root: UID-isolated nested host
www/index.html                        local test page used by the demo
spec/SPEC.md                          full design contract
spec/bounded-manifest.md              bounded capability manifest notes
docs/knowledge-system.md              knowledge system architecture (library + session memory)
docs/treasury-bank.md                 canonical bank/ChainAdapter design, threat model, regtest walkthrough, runbook
docs/research/crypto-wallet-integration.md  canonical crypto/x402/wallet research, security gates, Appendix A spec status, landing plan
evidence/*.txt                        small probe notes (kept in git)
runtime/                              per-session state (gitignored)
hosts/                                nested host roots (gitignored)
```

Not committed (see `.gitignore`): `runtime/`, `hosts/`, the demo evidence
outputs (`evidence/demo-*/` — screenshots, recordings, `report.json`), and the
prebuilt `vendor/cua-driver/cua-driver` binary. To build the flake toolchain,
put the cua-driver 0.87.0 x86_64-linux release and the minimal `flake.nix` in a
directory outside this git repo (for example `/tmp/cua-driver-input`) and pass
`--override-input cua-driver path:<dir>`. A path input inside the repo does not
see the gitignored binary. For the hardened script, use
`CUA_DRIVER_INPUT=<dir> sudo -E scripts/run-hardened-demo.sh`; the build fails
with a clear message if the binary is missing.

## Quick start (same-UID, no root)

```sh
./bin/agentctl create --display 98 --cdp-port 9225 --http-port 18765
./bin/agentctl start
./bin/agentctl status
./bin/agentctl demo --out evidence/demo-session-98
./bin/agentctl audit verify --session session-98
./bin/agentctl stop          # keep the session dir
./bin/agentctl destroy       # stop + delete the session dir
```

Approval requests need the controller running in the human session:

```sh
# human session (:0)
./bin/agentctl approve ui --display :0
# another terminal (agent side)
./bin/agentctl approve request --action cua.call --detail "click Submit" --ttl 600
# human terminal / UI
./bin/agentctl approve list
./bin/agentctl approve answer <nonce> --yes
```

`scripts/run-demo.sh` does create/start/status/demo in one shot; override the
isolated resources with `AGENT_DISPLAY`, `AGENT_CDP_PORT`, `AGENT_HTTP_PORT`,
and select a host/toolchain/env with `AGENT_HOST`, `AGENT_ROOT`, `AGENT_FLAKE`,
`AGENT_ENV`.

## Hardened mode: service account

Provisioning is one root step, idempotent:

```sh
sudo scripts/provision-service-account.sh --apply \
    --user agentctl --controller-user kirakira --flake ./flake.nix
sudo ./bin/agentctl service-account-check --account agentctl
sudo ./bin/agentctl create --service-account agentctl \
    --display 98 --cdp-port 9225 --http-port 18765
sudo ./bin/agentctl start
sudo ./bin/agentctl status   # every live pid has "uid": <agentctl uid>; checks.child_uids_ok true
sudo ./bin/agentctl demo --out evidence/demo-service-account
sudo ./bin/agentctl stop
```

`--apply` creates the `agentctl` system account (`/usr/sbin/nologin`, no
supplementary groups, no home), a root-owned `/var/lib/agentctl-service/bin`
staging tree (0755, no setuid), and traverse-only ACLs for the account on the
controller's private parent directories. The staging tree holds real copies of
the Nix-store tools, so the account never needs access to `~kirakira` or a Nix
profile. `--check` reports `OK` / `MISSING` / `DRIFT` and exits non-zero on
drift. `--uninstall` removes the account, staging tree and ACLs (it refuses to
delete the controller user).

The controller must be able to switch credentials (it starts `setpriv`), so
this mode is explicitly root-launched. It refuses to silently fall back to UID
1000: it exits 3 (`NEEDS_ROOT`) with the exact command when setup is missing.
An unprivileged controller cannot drop to another UID
(`setresuid failed: Operation not permitted`); a controller + root-owned
helper socket is possible later, but not implemented.

One-shot alternative (provisioning + full demo + verification):

```sh
sudo scripts/run-hardened-demo.sh
# options: AGENT_DISPLAY, AGENT_CDP_PORT, AGENT_HTTP_PORT,
#          AGENT_FLAKE (default ./flake.nix; "none" skips the toolchain),
#          AGENT_DEMO_OUT, AGENT_KEEP_RUNNING=1, AGENT_HOST, AGENT_SERVICE_ACCOUNT
```

If the default display/ports are already in use (e.g. a leftover session), the
script picks the next free ones and prints a `note:` line. Set `AGENT_DISPLAY`
/ `AGENT_CDP_PORT` / `AGENT_HTTP_PORT` explicitly to force a specific choice.
To free the default ones, stop the old session first:
`sudo ./bin/agentctl stop --session session-98`.

## Broker: `agentosd` + `agentos`

The hardened deployment path for agents is the root broker. One root step
installs the broker, the toolchain, the systemd units, and a profile token for
the controller user:

```sh
sudo scripts/provision-host.sh --apply
sudo scripts/provision-host.sh --check
```

`--apply` is idempotent: it copies this repo to `/opt/agent-native-os`, builds
the flake toolchain into `/var/lib/agentctl-service/current` (bwrap included),
creates the `agentos` group and adds the controller user, writes
`/etc/agent-native-os/broker.env`, installs `agentosd.service` and
`agentos-task@.service`, starts the broker on
`/run/agent-native-os/broker.sock`, creates/reuses the `dsh-profile` agent
token at `~/.config/agent-native-os/token`, and runs every check. `--check`
prints one `OK`/`MISSING`/`DRIFT` line per item; `--uninstall [--purge]`
removes the units, wrappers and (with `--purge`) the state directory.

Agents use the client (as the controller user or as an agent token):

```sh
agentos health
agentos doctor
agentos identity                      # with the profile token
agentos --agent-id <id> session ensure --label "my desktop"
agentos --agent-id <id> session status --session session-201
agentos --agent-id <id> session cua --session session-201 --tool list_windows --args-json '{}'
agentos --agent-id <id> session exec --session session-201 -- sh -c 'id; ls /home'
agentos --agent-id <id> browser cdp --session session-201 --method Page.navigate --params-json '{"url":"https://example.com"}'
agentos --agent-id <id> session demo --session session-201
agentos --agent-id <id> session record --session session-201 --duration 10 --out ./clip.mp4
agentos --agent-id <id> session stop --session session-201   # or: destroy
agentos --agent-id <id> session list
agentos task create --label "my desktop"    # task-shaped aliases
agentos task list
agentos task show --session session-201

# admin (peer UID 0 only):
agentos agent add --id <id> --role agent --label "..." --max-sessions 2
agentos agent list
agentos agent remove --id <id> --force
agentos grant add --agent-id <id> --kind fs --value /abs/path --mode ro
agentos grant add --agent-id <id> --kind device --value /dev/full
agentos grant add --agent-id <id> --kind network --value host
agentos grant list --agent-id <id>
agentos grant revoke --id <grant-id>
agentos revoke <agent-id>                 # revoke all of an agent's grants
agentos identity init-personal --name "Personal agent"
```

`session ensure` creates the agent's session if needed (one per agent id) and
starts it through `systemctl start agentos-task@<session>.service`; two quotas
are enforced: the fleet quota (broker `--max-sessions`, default 8, written to
`/etc/agent-native-os/broker.env` as `AGENTOS_MAX_SESSIONS` by
`scripts/provision-host.sh --max-sessions`) and a per-agent quota
(`agent add --max-sessions`, default 1 for the `agent` role, 100 for the
`profile` role). Session creation runs
`agentctl create --network isolated --fail-closed --sandbox` plus the agent's
grants; the broker allocates the `agentos-<uid>` account, display and ports.
`session stop` stops the unit and the session processes but keeps the account
and state; `session destroy` also removes the account, state directory and DB
row, and `agent remove --force` destroys that agent's sessions first.
The broker audits every operation to the central audit chain
(`agentctl audit verify --central`), and `agentos doctor` checks the state
dir, toolchain, binaries (including `bwrap`), socket, units, group, sessions,
audit chain and orphan session dirs.

### Recording session displays to video (`session record` / `agentctl record`)

One command on the host records a session's X display to a verified H.264 MP4
file — no root required on the client, no grants or display changes needed:

```sh
# Record your agent's current session for 10s (default), save to ./clip.mp4:
agentos --agent-id <your-id> session record --out ./clip.mp4

# Record a specific session or display for 5s at 60 fps:
agentos session record --session session-201 --duration 5 --fps 60 --out ./clip.mp4
agentos record --display 201 --duration 5 --out ./clip.mp4   # top-level alias

# Local controller CLI (runs as root on host; Python fallback and OCaml identical):
agentctl record --session session-201 --duration 10 --out /tmp/session-201.mp4
```

- **Targets and options:** `agentos session record` accepts `--session ID`,
  `--display N`, or `--agent-id ID` (or defaults to the calling agent's current
  session). `--duration` defaults to 10s (broker range 1..600s; controller range
  0.5..3600s), `--fps` 1..120 (default 30), `--size WxH` (default: session screen
  size), `--preset` (default `veryfast`), `--crf` (default 23), `--threads`
  (default 2), `--no-cursor`, and `--out PATH`. Omitting `--out` leaves the MP4
  at the broker archive path returned in `path` (under
  `<state>/evidence/record-<session>-<ts>/screen.mp4`). For local `agentctl record`,
  `--out` defaults to `<root>/evidence/record-<session>-<ts>/screen.mp4` and
  omitting `--session` records the newest session.
- **Output and exit codes:** both commands print JSON to stdout and exit 0 only
  when the recording was verified. Unlike `session exec`, broker `session.record`
  returns outer `ok: true` only when the recording succeeded (otherwise broker
  `ok: false` with an `error` message and client exit 1). The controller writes ffmpeg output to a
  controller-owned staging directory (`<session>/.recordings/...`, mode 0755,
  mounted inside the session sandbox; only the pre-created `capture.mp4` inode is
  handed to the service account, never the staging directories), checks ISO-BMFF `ftyp`/
  `moov`/`mdat` boxes and decodes every frame with `ffprobe -count_frames`
  (`nb_read_frames > 0`), then atomically renames to `--out` (mode `0644`) — a
  failed or 48-byte header-only capture never overwrites `--out`. `agentos`
  `--out` is a client-side copy of the broker-owned file (never a path passed to
  root `ffmpeg`), so a non-root user can write anywhere in their own home and
  cannot make the broker overwrite arbitrary root files. `result`/`frames`,
  `width`, `height`, `duration`, `bytes` and `path` (or `output` for local copy)
  are in the JSON; `session` also audits `record_start`/`record_complete` and the
  broker audits `broker_session_record`.
- **Why x11grab instead of OBS native XSHM / MIT-SHM:** every session child runs
  in its own `bwrap --unshare-ipc` with a private `/dev/shm`, while Xvfb has its
  own IPC namespace. MIT-SHM SysV segments do not cross IPC namespaces, so OBS's
  XSHM input gets `BadShmSeg` and silently records black video. FFmpeg's
  `x11grab` automatically falls back to non-SHM `xcb_get_image` (cheap: ~11–16%
  of one core just to grab at 60–120 fps at 1280x800; 30 fps `veryfast` encode is
  ~44% of one core with `-threads 2`). `-t` bounds capture inside ffmpeg, `'q'`
  over the inherited stdin pipe stops inner ffmpeg cleanly on early abort, and
  timeout escalates to SIGKILL of the whole process group, so stopping a capture
  never leaves an orphaned ffmpeg or an unfinalized MP4.
- **Audio:** broker sessions do not run a PulseAudio/PipeWire server today, so
  `record` produces video-only MP4s.
- **Streaming to OBS:** for a file-based OBS source, point a Media Source at the
  finished MP4 (or the archive path). For continuous live OBS ingest rather than
  bounded clips, run `ffmpeg -f x11grab ... -f mpegts` per connection behind a
  Unix-domain socket bridge inside the session and ingest in OBS via a Media
  Source with `input = "unix:///path/bridge.sock"`, `input_format = "mpegts"`,
  `is_local_file = false` (OBS `ffmpeg_source` links libavformat with `unix://`
  support; `ffmpeg_source` `input_format="x11grab"` is not built in nixpkgs OBS).
- **`demo` recording fix:** `demo`'s `screen-recording.mp4` now uses the same
  recorder helpers (toolchain-resolved realpath `ffmpeg`, `'q'` on stdin pipe +
  process-group kill instead of SIGINT to the bwrap wrapper PID, `-t 900` safety
  cap, service-account ownership of `out_dir` in OCaml too). A missing,
  zero-byte or unfinalized/undecodable MP4 now fails `demo` (`ok: false`, listed in
  `missing_evidence` or `invalid_evidence`) instead of passing on `st_size > 0`.

## Nested hosts

A *host* is one agentctl state root with its own `runtime/`, sessions,
displays, ports and (optionally) its own dedicated system account:

```sh
./bin/agentctl host create --id h2 --display-base 200 --port-base 20000
./bin/agentctl --host h2 create --display 200 --cdp-port 20000 --http-port 20001
./bin/agentctl --host h2 start
./bin/agentctl --host h2 status
./bin/agentctl host list
```

Global `--host H`, `--root DIR`, `--runtime-dir DIR` and `--stage-dir DIR`
select the host for any subcommand. Isolation is by **UID + state-root
ownership, not process ancestry**: the parent agent must not run a child
host's `agentctl` under its own UID. Giving a host its own `--service-account`
needs root (one privilege tier per nesting level) and exits 3 (`NEEDS_ROOT`)
with the exact command otherwise. Host ids are capped at 24 characters so the
CUA socket stays under `SUN_LEN`. Display and port ranges are per host, so
nested sessions do not collide. Audit and `revoke`/`destroy` stay host-local.
`$STAGE_DIR` and `/nix/store` are shared read-only. See spec §5.5.

One-shot root script for a UID-isolated nested host:

```sh
sudo scripts/run-nested-host-demo.sh
# options: AGENT_HOST (default nh1), AGENT_SERVICE_ACCOUNT (default agentctl),
#          AGENT_DISPLAY, AGENT_CDP_PORT, AGENT_HTTP_PORT, AGENT_DEMO_OUT,
#          AGENT_KEEP_RUNNING=1, AGENT_FLAKE
```

## Nix flake toolchain

`flake.nix` + `flake.lock` are the source of truth for the agent's program
environment. The flake builds **one immutable store path**
(`agent-toolchain`) whose `bin/` is a symlink farm of every tool a session may
run: python3, ffmpeg, import, Xvfb, xfwm4, mcookie, xauth, xdpyinfo, xprop,
chrome, cua-driver. `cua-driver` is not in nixpkgs, so it is vendored under
`vendor/cua-driver/` and declared as a path flake input; its digest is in
`flake.lock`.

The controller **builds at provision time, never at agent runtime**:

```sh
nix flake check --no-build                 # evaluates (no build needed)
sudo scripts/provision-service-account.sh --apply \
    --user agentctl --controller-user kirakira --flake ./flake.nix
sudo ./bin/agentctl toolchain show         # prints store path + lock
sudo ./bin/agentctl toolchain build        # root-only: nix build -> $STAGE_DIR/current
```

`--flake` publishes `$STAGE_DIR/current` and records the resolved store path
in `$STAGE_DIR/current.lock`. At `create`, the controller records it in session
state (`toolchain`) and `Session.env()` prepends `<toolchain>/bin` to `PATH`,
sets `AGENTCTL_TOOLCHAIN` / `AGENTCTL_TOOLCHAIN_LOCK`, and merges any
`--env KEY=VALUE` block from the manifest. The agent never invokes `nix` and
only sees the read-only `/nix/store` — this keeps least privilege and
controller-owned tools intact. `agentctl status` reports the toolchain in use.
`revoke`/`destroy` drop the reference; GC reclaims the store path.

## unkernel sandbox spike (wasm Linux)

A lightweight third tier next to the display session and QEMU: a Linux 7.x
kernel compiled to WebAssembly (`pithings/unkernel`) runs in the host's Node
process. `sandbox/` holds the shared configuration document
(`sandbox/config.py`: one JSON schema for `display`, `qemu` and `unkernel`
backends) and the spike multiplexer (`sandbox/unkernel_mux.mjs`), which boots
N kernels in one process and runs them inline on one thread or in workers.

```sh
nix build .#unkernel-js .#unkernel-alpine --out-link result-unkernel
UNKERNEL_CACHE_DIR=$PWD/.cache ./result-unkernel/bin/unkernel-mux \
    --distro ./result-unkernel-alpine --config sandbox.json --count 4 --json
```

`flake.nix` pins the npm package and the Alpine image by hash and exposes
`sandbox-config` (defaults for the three backends). The config is backend
neutral: `memory_mb`, `cpus`, `mounts` (`host`, `guest`, `ro`/`rw`), `network`
(`none`/`host`/`egress`) and `ports` map to unkernel `memoryMiB`/`cpus`/9p
mounts/`directBackend`/`vm.connect`, to qemu `-m`/`-smp`/`-virtfs`/`-netdev`
(`sandbox/config.py qemu-argv`), and to the display session's netns/loopback
bind plan (`sandbox/config.py display-plan`). The wasm tier is experimental:
aarch64 guest only, no GPU/display, no host x86-64 binaries.

The DSH system prompt lists these tiers so the model can choose one:
`dsh/plugins/dsh-sandbox-isolation-prompt/` is a small bundle that registers a
static `sandbox-isolation` prompt section — unkernel (wasm Linux) as the
lightweight process OS for typical execution and test environments, QEMU for
full-VM work, the display tier for GUI/browser work, and host only when
explicitly required. Install it with `plugin_manager {action:
"install_bundle", target: "<path>"}` (or Plugins > Add plugin); the section is
rebuilt after compaction like every other prompt section.

Workspace mounts (`mounts: [{host, guest, mode: ro|rw}]`, `mode` defaults to
`rw`; `ro` is opt-in) work on both isolation backends.  **Never share a host
program/runtime tree read-write with a guest**: the guest can mutate it (an
in-guest `npm install` against a mounted DSH runtime pruned a host native
module once).  `config.py validate()` and `unkernel_mux.mjs` refuse an `rw`
mount whose host path is under a system tree (`/bin`, `/sbin`, `/usr`, `/lib*`,
`/etc`, `/boot`, `/dev`, `/proc`, `/sys`, `/run`, `/var`, `/opt`, `/nix`) or a
per-user private tree (`~/.config`, `~/.local`, `~/.ssh`, `~/.gnupg`, `~/.dsh`,
`~/.cache`, `~/.npm`, … — credentials and tool state, not workspaces); `ro` is
allowed only for reading.  Guest programs should be fresh, self-contained
installs — pinned through Nix — not host directories.  User data workspaces
(under `/home`, `/tmp`, a checkout) are allowed `rw`:

- unkernel: `nodeFs(host)` mounted at `guest` over 9p; `ro` is enforced by
  the 9p server (guest sees `ro`, writes get `EROFS`).
- qemu: one `-virtfs local,path=host,mount_tag=ws-<hash>,security_model=none[,readonly=on]`
  per mount; the guest mounts it with `mount -t 9p -o trans=virtio,version=9p2000.L[,ro] ws-<hash> guest`
  (`sandbox/config.py qemu-mounts` prints the commands; 9p is the default
  because every distro kernel carries it, including Debian's).

End-to-end check (unkernel inline + worker, and QEMU 9p under TCG):

```sh
nix build .#mount-e2e .#unkernel-js .#unkernel-alpine --out-link result-mount
UNKERNEL_CACHE_DIR=$PWD/.cache ./result-mount/bin/agent-sandbox-mount-e2e \
    --unkernel-mux ./result-mount/bin/unkernel-mux \
    --distro ./result-mount/unkernel-alpine --qemu-image alpine-virt.iso --count 2
```

It proves a read-only workspace is readable and refuses writes without changing
the host file, and a read-write workspace (including a nested host/guest path
with spaces) delivers the guest's write to the host. QEMU needs no KVM (TCG is
used); the guest is a minimal initramfs with the 9p modules from the Alpine ISO.

Resource and network policy are normalised in the same document:
`resources: {memory_mb, cpus, pids, disk_mb}` and
`network: {mode: isolated|none|host|egress, allow}` (`isolated`/`none` are the
same loopback-only policy; `loopback` is accepted as an alias).  Each backend
materialises them through one mapper: `sandbox/config.py policy FILE` prints the
cgroup v2 limits (`memory.max`/`cpu.max`/`pids.max`), the network plan, and the
backend argv/options; `unkernel_options()` / `cgroup_limits()` /
`network_plan()` are the same functions `agentctl` uses.  `agentctl create
--sandbox-config FILE` records the policy on the session (`state.json` and
`status` show `sandbox_policy`), derives the session cgroup limits from
`resources` unless the `AGENTCTL_CGROUP_*` env vars override them, and folds
the policy's mounts into the session's sandbox fs grants.

Disk quota: `resources.disk_mb` maps to a fixed-size writable workspace disk
for the QEMU tier (`qemu_argv` adds `-drive file=workspace-<name>.qcow2` and
`qemu_disk_create_argv` creates it with `qemu-img create ... <N>M`; the guest
gets `ENOSPC` at that size).  The e2e driver creates an 8 MiB quota disk,
`mke2fs`es it in the guest, writes a 1 KiB file (ok) and a 16 MiB file
(fails, `big-rc=1`, `/mnt/disk` 100% full).  The cgroup v2 limits are the
display tier's quota.

Egress policy is owned by the control layer: an isolated session's network
namespace starts with only loopback and an nftables `inet agentos_egress`
output chain with policy drop (`egress_rules()` / `egress_nft_script()` in
`sandbox/config.py`).  `network.mode == "egress"` opens only `network.allow`
(IP/CIDR or resolvable host names, resolved to /32 rules); `host` is the
deliberately unfiltered mode.  `agentctl start` applies the policy inside the
session netns (`apply_egress_policy`), records it as `egress_policy` and audits
it.  Per-host policy: `agentctl host create --network-policy
isolated|host|egress` is stored on the host and is the default for sessions on
that host; an isolated host is a ceiling (a session cannot widen it), and the
outer host defaults to isolated.  The e2e loads the generated rules in a
user+net namespace and proves loopback still connects while an external
destination is unreachable (`EGRESS POLICY OK`).

## Session processes

| process | role |
|---|---|
| Xvfb `:98` (`tools/xvfb/bin/Xvfb`) | private display 1280x800x24, `-auth <session>/Xauthority -nolisten tcp` (no `-ac`) |
| xfwm4 | window manager on the private display; Cua Driver's foreground input needs EWMH focus (`_NET_ACTIVE_WINDOW`), which a bare Xvfb does not provide |
| `python3 -m http.server 18765` | serves `www/` on 127.0.0.1 only |
| private D-Bus `dbus-daemon` | socket `/tmp/agentctl-<session>-dbus.sock`; every child gets `DBUS_SESSION_BUS_ADDRESS` |
| AT-SPI bus launcher | `at-spi-bus-launcher --launch-immediately` on the private bus; optional (degrades with `atspi_unavailable`) |
| Chromium | fresh private `--user-data-dir`, CDP on 127.0.0.1:9225, minimal flags (`--no-sandbox --disable-dev-shm-usage --disable-gpu --no-first-run --no-default-browser-check --password-store=basic`) |
| Cua Driver `serve` (browser) | bounded v3 manifest, socket `/tmp/agentctl-<session>-browser.sock`, browser tools only, origin-scoped |
| Cua Driver `serve` (desktop) | bounded v3 manifest, socket `/tmp/agentctl-<session>.sock`, desktop tools only, pid/window-scoped |

Environment for every child: `DISPLAY=:98`, `XAUTHORITY=<session>/Xauthority`,
`HOME=<session>/home`, private `XDG_*`, `DBUS_SESSION_BUS_ADDRESS` pointing at
the private bus, `TMPDIR=/tmp/agentctl-<session>-tmp` (0700, removed on stop),
`CUA_DRIVER_TELEMETRY=0`, and `NO_AT_BRIDGE` unset while the private AT-SPI bus
is available. Every child pid is added to the session cgroup
`agentctl-<session>` when a delegated cgroup v2 parent is writable.

## Demo path

1. `get_desktop_state` — desktop screenshot before
2. `list_windows` — find the session's Chromium window (pid, window_id)
3. `browser_prepare` with `strategy: {kind: existing_profile}`
4. `get_browser_state` — bind window -> `target_id` + tab
5. `browser_cdp Page.navigate` to `http://127.0.0.1:18765/index.html`
6. `get_window_state` (screenshot -> AT-SPI element tokens), then token-based
   `click` / `type_text` / `click` (coordinate fallback only if tokens are
   unavailable in standard mode)
7. verify `#name` and `#result` from the AT-SPI tree in bounded mode; in the
   audited standard fallback only, `browser_cdp Runtime.evaluate` is used
8. window + desktop screenshots, ffmpeg x11grab screen recording -> mp4
9. `report.json` + `runtime/sessions/<id>/audit.jsonl` + controller audit mirror

The report is `ok: true` only if the browser steps verified **and** the four
capture artifacts exist and are non-empty (`missing_evidence` lists anything
absent).

## Why this exists: the machine vs Omarchy

Before this project, a host-level analysis compared the machine it runs on
(Debian 13 + XFCE 4.20/X11 + standalone Nix/Home Manager + an agent fleet
installed as ordinary applications) with [Omarchy](https://omarchy.org/)
4.6, an Arch-based distribution that ships an agent-native interface. The
short version:

> An agent-native interface is three contracts, not just a launcher:
> **agent → OS** (a stable way to inspect and act on windows, controls,
> browsers, files, settings, services, packages), **OS → agent** (events,
> shared context, tasks, ownership, crash/update triggers), and
> **human ↔ agent** (presence, approvals, task history, foreground borrowing,
> handoff). Omarchy implements these mostly as product features. A stock Linux
> desktop has fragments of the first and nothing of the other two.

### The comparison

| Design axis | The machine (before this project) | Omarchy 4.6 | Reading |
|---|---|---|---|
| **Base and ownership** | Debian apt + standalone Nix/Home Manager + third-party apt/AppImages/local runtimes. Four update channels. | Arch/pacman base with a package-owned system area, user configuration in `~/.config`, and the Omarchy CLI/shell-plugin model. | Keep Debian. What is missing is an **ownership-aware action layer**, not another package manager. |
| **Shell** | XFCE/X11, xfwm4, XFCE panels, rofi, kitty quake; floating, four workspaces. | Hyprland + a long-lived Quickshell QML shell with pluggable bars, panels, overlays, and tiling. | The agent interface can be shell-agnostic. Quickshell 0.3.0 is available from trixie-backports and supports X11; Hyprland 0.55.2 is also available. Whether to migrate is a separate decision. |
| **Agent presence** | Applications in windows or terminals. No default, roster, panel, shared skills, usage, or local-model surface. | Curated agent roster, default-agent selection, Agents panel for accounts/usage/pay-as-you-go/local/tailnet models, shared `~/.agents/AGENTS.md` and skills. | The entire human-facing product layer is absent. |
| **Agent → OS action surface** | Shell plus raw X11/AT-SPI tools. No stable API, no semantic controls, no common browser interface. | `omarchy agent computer` and browser commands: semantic controls, screenshots, keyboard/mouse, read/watch/serve, change reports, dedicated browser profile. | This is the main build. The AT-SPI bus gives you a starting point. |
| **Workspace and handoff** | Every agent shares `:0`. No hidden desktop, no explicit foreground mode, no `ask`/`show`/`hide`/`borrow`/`point`. | Hidden agent desktop with its own pointer/keyboard; fallback hidden workspace; explicit foreground borrowing; ask/show/borrow/point/do. | Needs more than a workspace: needs an input/display separation protocol. |
| **Authority** | No per-agent identity or grants; agents have ambient user authority. Password-protected sudo is good; X11 access and autologin are not. | Agent safety is encoded in skills and CLI conventions; agents are auto-approved. No enforceable per-agent OS authority. Separate desktop is not a security boundary. | Both are weak. Do not copy Omarchy's ambient-authority model. |
| **Events and observability** | Per-app histories, session logs, systemd journal; no shared action ledger, no crash-to-agent path. | Each agent keeps its own session; systemd-coredump can hand crashes to the default agent; no universal action ledger. | Add event sources and a task/action ledger. Enable systemd-coredump or an equivalent handler. |
| **Change and rollback** | Nix generation rollback for Home Manager-managed files; mutable xfconf drift; system apt and `/etc` outside it; no root snapshots. | Package/user-config separation and guard-style backups; no general OS transaction system. | Home Manager is a real foundation, but only for the user layer. System changes need preview, approval, verification, and backup. |

Omarchy specifics above are from its [manual](https://omarchy.org/manual/),
[AI integration page](https://omarchy.org/manual/ai/),
[shell-plugin documentation](https://omarchy.org/manual/shell-plugins/), and
[4.6 release notes](https://omarchy.org/news/2026/12/omarchy-4-6/).

### What the comparison means

Two machine-specific consequences:

- **X11 is an automation gift and a mediation liability.** The same global
  access that makes window inspection and input synthesis easy means an agent
  on `:0` can also click an approval dialog or observe the user's screen. A
  broker UI on `:0` would be security theater against an agent that still has
  the display cookie. Isolation must come before exposing powerful actions.
- **Nix makes configuration ownership richer, and therefore more
  complicated.** `.zshrc` and several other files are symlinks into the
  immutable Nix store; XFCE panel state is mutable xfconf. An agent asked to
  change a setting must know whether to edit the flake and rebuild, use
  `xfconf-query` with backup, use apt with elevation, or modify an unmanaged
  app config. Changing the symlink directly is the wrong operation.

Root being password-protected protects the system package layer, not user data
or desktop control: `.ssh`, browser profiles, agent credentials, home files and
the entire display are reachable by any same-UID agent.

### Target architecture

The central object should be an OS-owned broker, not another agent app:

```text
HUMAN XFCE SESSION :0
  task/agent panel · rofi · notifications · trusted approval UI
             │
             ▼
        agentd  [registry · grants · policy · task ledger]
             │  Unix socket + per-task token; no ambient host display access
             ▼
   AGENT TASK  per-task systemd unit
     Xvfb/Xephyr :N · own Xauthority · own Chromium profile
     private D-Bus · restricted home/workspace
     no :0, no host XAUTHORITY, no host session bus, no raw $HOME

agentd providers:
  X11/EWMH + AT-SPI + XTEST (agent display; human display only by lease)
  xfconf/xrandr · systemd/journal · files · dpkg/apt · Nix/Home Manager
  Chromium CDP · local inference endpoints · browser profile
```

- **Two trust tiers.** A same-UID broker plus `bwrap` can give useful
  isolation if all sanctioned agents launch through it (no `:0`, no host
  `XAUTHORITY`). For an actual enforcement boundary, run agent tasks under a
  separate Linux principal — this repository's service-account mode is that
  second tier.
- **Per-task identity.** Each task runs in its own unit/cgroup; that unit name
  plus an agent ID becomes the ledger identity.
- **One capability registry** (target, not yet implemented). The intended
  shape is a single source that generates the agent CLI and machine-readable
  metadata (`agentctl commands --json`, `agentctl capabilities --json`,
  `agentctl call <capability> --input ...`); none of these commands exist
  today — `agentctl --help` lists the real subcommands and `agentos --help`
  the broker client.
- **Semantic actions first.** AT-SPI for named controls; screenshots and XTEST
  only as fallback. Return a **changed-state report** after every action.
- **A dedicated agent display.** Own Xauthority, own Chromium profile, own
  session bus. Human display access is an explicit, revocable lease.
- **Trusted approval UI.** It must live in the human session, outside the
  agent's display. Privileged actions still go through the human and
  polkit/sudo; do not put the agent user in the `sudo` group or grant
  NOPASSWD.
- **Ownership-aware changes.** Classify each write as Nix/HM-managed,
  xfconf-mutable, apt/dpkg-managed, or unmanaged application state, and apply
  through the correct mechanism.
- **Shared context and events.** Make shared `AGENTS.md` and skills
  HM-managed; add a crash hook and journal/D-Bus/systemd subscriptions.

**Stack decision:** keep Debian + Nix/Home Manager, keep XFCE for now, build
the broker first. Copy Omarchy's **contracts** (self-describing command
surface, shared skills, hidden agent workspace, semantic controls,
control-level change reports, explicit handoff, crash routing, clear
package/user ownership); do not copy its ambient-authority model.

## How this repository maps to that analysis

This prototype covers the first two steps of the build order in the analysis —
**the dedicated agent display** and **the separate Linux principal** — plus a
first broker: per-session UIDs, a grant store, quotas, task units, and a
client CLI.

| Analysis element | Status here |
|---|---|
| Dedicated agent display (own Xvfb, Xauthority, Chromium profile, private bus) | **Implemented** — `agentctl create/start`; no `:0`, no host `XAUTHORITY`, no host session bus, no host `$HOME`. |
| Separate Linux principal (two trust tiers) | **Implemented (hardened mode + broker)** — `agentctl` account via `setpriv --reuid --regid --clear-groups --no-new-privs`; broker-created sessions additionally get a per-session `agentos-<uid>` account (20000–29999) and a `agentos-task@<session>.service` unit; per-session ownership; traverse-only ACLs; one tier per nested host. |
| Program environment under Nix (toolchain discovery, no interactive-shell PATH dependency) | **Implemented** — `flake.nix` toolchain published to `$STAGE_DIR/current` and prepended to session `PATH`. |
| Semantic computer/browser actions + changed-state report | **Partially** — bounded CUA runtimes use AT-SPI element tokens on a private bus and verify the result from the accessibility tree; coordinate input remains only as a fallback. Watch/serve and a full changed-state report are not implemented. |
| Hidden workspace, foreground lease, `ask`/`show`/`hide`/`borrow`/`point` | **Not implemented** — the agent display is fully separate; there is no borrowing protocol yet. |
| Broker (`agentd`): registry, grants, policy, task ledger, per-task tokens | **Partially implemented** — `agentosd` is a root systemd service with a SQLite state DB (`agents`, `sessions`, `grants`), bearer-token agent auth (SHA-256 hashes, `SO_PEERCRED`), UID allocation, fleet/per-agent quotas, fs/network/device grants, and systemd task units. Policy is still coarse (admin = peer UID 0, no per-action policy engine); there is no separate task ledger beyond the audit chain, and tokens are per agent, not per task. |
| Trusted approval UI in the human session | **Implemented (same-UID prototype)** — controller-owned socket, ≥256-bit single-use nonce, TTL, replay rejection, optional zenity prompt on `:0`; the same-UID fallback cannot prevent a same-UID agent from connecting to the controller socket. |
| cgroups, filesystem/network/device grants | **Partially implemented** — cgroup v2 `pids.max`/`memory.max`/`cpu.max` (the task unit sets `Delegate=yes` and accounting so `cpu` is delegated; graceful fallback is recorded); browser origins are scoped by the bounded manifest; broker grants give fs `ro`/`rw` bind mounts and device `--dev-bind` inside the bwrap sandbox, and network `isolated` (unshared netns, `lo` only) by default or `host` by grant. An isolated session's netns also gets an nftables `inet agentos_egress` output chain (policy drop) applied by `agentctl start`; `network.mode == egress` opens only the `allow` list. The kernel still exposes no `devices` cgroup controller, so device *denial* is not enforced — device grants are additive mounts only. |
| Hash-chained audit | **Implemented** — per-session `seq`/`prev_hash`/`hash` chain, mirrored controller chain, `audit verify`/`audit tail`. |
| Ownership-aware changes (Nix/apt/xfconf) | **Not implemented** — `agentctl` never edits system or user config. |
| Roster, default agent, task panel, shared skills, usage surfaces | **Not implemented** — this is the product layer, out of P0 scope. |

## Roadmap

1. **Foundation — read-only broker.** *(Started: `agentosd` is a root service
   with agent registry, token auth, identity, doctor, and an audit chain.)*
   Shared agent context and the tool environment under Home Manager; a
   versioned capability registry, ownership lookup, and a read-only provider
   set remain.
2. **Workspace — isolation.** Per-task unit with its own principal, display,
   private session bus, restricted home, separate browser profile. Success
   criterion: an agent can read and screenshot its own display but cannot
   touch the human desktop. *(This repository implements the display, the
   principal, cgroup limits, the bwrap sandbox, and fs/network/device grants;
   per-task identities and the foreground lease remain.)*
3. **Authority and action.** Trusted approval UI, per-agent and per-task
   grants, a revocable foreground lease, an append-only action ledger, then
   the Linux computer/browser contract: windows, controls,
   read/press/type/key/click/scroll, screenshots, watch/serve, change reports,
   secret/clipboard refusal.
4. **Product layer and changes.** Roster/default agent, task/agent panel,
   shared skills, usage and local-model surfaces, crash/update events, and
   Nix/apt change planning with backups and verification.
5. **Optional shell migration.** Quickshell bar/agent panel on X11 first; a
   separate Hyprland session only if tiling/workspace semantics matter (test
   NVIDIA/Optimus before adopting). The broker and contracts stay independent
   of the shell.

## Notes and limitations

- **Cell runtime prerequisites (operator-installed)**: the `agentctl cell`
  stack needs packages the base OS image may not ship — `prosody` +
  `prosodyctl` (XMPP, used by both per-cell and shared-vhost modes), the
  `msgboard` source (host install or `MSGBOARD_SOURCE`), `bubblewrap` (tier-1
  sandbox) and `nftables` (egress allowlist). Run `agentctl cell doctor` to
  check them; it exits non-zero when a required dependency is missing. The
  shared-vhost Prosody daemon is started by
  `agentctl cell comms shared-vhost start` (with `run_as_root = true` for the
  root-run controller), the OCaml `llmproxy` gateway binary (the per-cell
  quota proxy; `nix build .#llmproxy` puts it at `result-llmproxy`, or it is
  installed at `/var/lib/agentctl-service/llmproxy/bin/llmproxy` by
  `provision-service-account.sh`), and its per-VirtualHost quota module lives
  in `spec/prosody-modules/mod_cell_quota.lua`. The VM-backed tests run against
  the QEMU test VM (which carries prosody/bubblewrap/nftables in its
  `nix-install` snapshot): `SharedVhostVmTests` (shared-vhost end-to-end +
  `cell doctor`), `Tier2VmTests` (root-only `cell provision`: account/netns/
  cgroup, isolation record with seccomp/hidepid, egress allowlist, comms
  start in the sandbox) and `SharedVhostQuotaVmTests` (in-daemon quota module:
  account refusal + byte timer). `scripts/test-shared-vhost-vm.sh` starts the
  VM if needed, runs all three classes, and stops it again (set
  `AGENTOS_TEST_VM_DIR` to point at another VM harness; the classes skip when
  no reachable VM is present).

- **Not yet in the full model**: per-task identities (tokens are per agent),
  the foreground lease / `ask`/`show`/`hide`/`borrow`/`point`, a policy engine
  finer than "admin = peer UID 0", a separate task/action ledger, and the
  product layer. Implemented now: UID/GID separation (service-account mode and
  per-session `agentos-<uid>` accounts; verified `checks.child_uids_ok` true
  and every child pid reports the session account uid), the `agentosd` broker
  with SQLite state and grants, and the `agentos` CLI (`health`, `doctor`,
  `identity`, `agent add|list|remove`, `grant add|list|revoke`, `revoke`,
  `exec`, `browser cdp`, `task create|list|show`, and `session
  ensure|create|start|stop|destroy|status|list|cua|exec|demo`). `agentctl` still
  implements `create`, `start`, `status`, `stop`, `destroy`, `list`, `demo`,
  `audit verify|tail`, `approve request|list|answer|ui`, `cua`, `exec`, `task`,
  `doctor`, `identity`, `evidence`, `service-account-check`,
  `host create|list|show`, `toolchain show|build`, and `cell` (see
  `agentctl --help`); the default no-root mode is still the same-UID fallback.
- **Broker token sharing**: the DSH profile token lives in the controller
  user's `~/.config/agent-native-os/token`, so DSH agent sessions running as
  the same Unix user share one token. The broker still gives each agent id its
  own session, UID, display, and port range, and per-agent tokens exist for
  other callers, but same-UID DSH sessions are not isolated from each other's
  files or token.
- **Broker sandbox scope**: the bubblewrap sandbox and network namespace cover
  the browser and CUA children started by `agentctl` (the desktop the agent
  acts on); they do not sandbox arbitrary shell commands a DSH agent runs
  outside `agent_desktop`. The sandbox bind-mounts the session dir, `/tmp`, the
  evidence dir, and the granted paths; it has no `/home` or `/root`.
- **Device grants are additive only**: this kernel exposes no `devices` cgroup
  controller, so a session is not *denied* other devices; a device grant
  `--dev-bind`s the path into the sandbox. Treat device grants as explicit
  exposure, not as a restriction.
- **Approval boundary (same-UID prototype)**: the controller socket is 0600
  and checks `SO_PEERCRED`, and the nonce is ≥256 bits, single-use, TTL-bound,
  and never returned by `approve request`. The `zenity` prompt path is intended
  for the human `:0` session but was not opened on the human desktop during
  validation; the CLI `list`/`answer` path was verified. A same-UID agent can
  still connect to the controller socket and read controller files, so this is
  not yet a human/agent security boundary; separate UIDs/socket groups are P1.
- **Cgroups**: the controller creates a delegated cgroup v2 child and applies
  `pids.max=1024`, `memory.max=4G`, `cpu.max=200000 100000` by default
  (`AGENTCTL_CGROUP_PIDS_MAX`, `AGENTCTL_CGROUP_MEMORY_MAX`,
  `AGENTCTL_CGROUP_CPU_MAX` override them). Missing controllers or an
  unwritable ancestor degrade to `cgroup.enabled=false` with an audit record.
  In the broker path the task unit sets `Delegate=yes` plus CPU/memory/tasks
  accounting, so `cpu`, `memory`, and `pids` are all delegated and applied
  (verified in the guest: all three limits `applied: true`). The kernel still
  has no `devices` controller. Network policy is the per-session network
  namespace (loopback only) plus the `agentos_egress` nftables output chain
  loaded inside that netns at `agentctl start` (`egress` mode opens only the
  `allow` list), unless a `network: host` grant is added. Browser origins are scoped by the bounded manifest.
- **Bounded manifest**: two v3 bounded capability manifests are generated at
  `runtime/sessions/<id>/capability-manifest.json` (browser) and
  `desktop-capability-manifest.json` (desktop), on separate sockets. The
  browser runtime refuses `Runtime.evaluate` and out-of-origin navigation; the
  desktop runtime refuses browser tools. The demo succeeds in bounded mode
  using AT-SPI tokens and tree verification (`evidence/bounded-refusals.txt`).
  The driver-owned isolated browser launch still cannot discover the Nix-store
  Chromium, so the browser runtime attaches to the controller-launched private
  profile. If AT-SPI or the window id is unavailable, or a bounded runtime
  fails, the controller records `cua_bounded_failed` and falls back to a
  standard daemon with `--grant existing-profile`; that fallback is never
  silent. See `spec/bounded-manifest.md` and `spec/SPEC.md` section 8.
- **CUA telemetry**: `CUA_DRIVER_TELEMETRY=0` is set for session children, and
  `cua-driver telemetry disable` was run for the private prototype homes
  (verified `Telemetry: disabled (source: persisted)`). The user-level
  `~/.cua-driver` installation itself still reports telemetry enabled.
- **Chromium + TMPDIR**: Chrome 147 aborts (Trace/breakpoint trap) when TMPDIR
  points inside the workspace. The controller sets
  `TMPDIR=/tmp/agentctl-<session>-tmp` (0700, removed on stop), which is under
  `/tmp` and was exercised by the bounded demo.
- **Window-manager dependency**: without xfwm4, Cua Driver foreground input is
  refused with `foreground_unavailable: focus left the guarded window`.
- **Click coordinates**: bounded mode prefers AT-SPI element tokens. The
  coordinate fallback still accounts for the page-CSS-to-window offset
  (`outerHeight - innerHeight`, 143 px here) and passes a fresh screenshot
  context.
- **Socket paths**: Unix socket paths must stay under `SUN_LEN`; the controller
  uses `/tmp/agentctl-<session>.sock` (desktop CUA),
  `/tmp/agentctl-<session>-browser.sock`, `/tmp/agentctl-<session>-dbus.sock`,
  and `/tmp/agentctl-approval-<hash>.sock`.
- **AT-SPI**: a private D-Bus and `at-spi-bus-launcher` are started per session;
  `get_window_state` returns element tokens and the demo clicks/types by token.
  AT-SPI is optional: if the launcher is unavailable the controller records
  `atspi_unavailable`, leaves `NO_AT_BRIDGE=1` in child env, and uses the
  audited standard-mode fallback.
- **Evidence directory ownership**: the capture writers (`import`, `ffmpeg`,
  the CUA daemon) run as the service account, so `cmd_demo` chowns the evidence
  tree to that account. A root-owned 0755 dir made every capture fail with
  `EACCES` while the browser steps still reported `ok`; the `missing_evidence`
  check now prevents that from passing silently. The hardened demo was rerun
  after the bounded/cgroup/broker changes (`report.json` `ok: true`, 15 steps,
  `missing_evidence: []`, `child_uids_ok: true`), and the broker `session demo`
  produced the same on an isolated+sandboxed session.
- **Verification environment**: broker, grants, isolation, demo, and DSH plugin
  behaviour were verified end to end in a QEMU Debian 13 guest (4 vCPU, 8 GiB,
  XFCE on `:0`, Nix 2.36.1) provisioned with `scripts/provision-host.sh
  --apply`, not on this host's live desktop.

## Test VM (QEMU)

Use the host-local QEMU test VM for isolated tests instead of this machine's
live desktop. The VM lives outside this repository, at:

    /home/kirakira/vms/agent-native-os

It is Debian 13 (trixie) + XFCE 4.20 under QEMU/KVM (4 vCPU, 8 GiB RAM,
40 GiB qcow2 disk), with QEMU, OpenSSH and cloud-utils provided under `nix/`.
See `/home/kirakira/vms/agent-native-os/README.md` for the VM's own notes.

Access:

- Root SSH: `/home/kirakira/vms/agent-native-os/ssh.sh` (key `ssh/id_ed25519`,
  `127.0.0.1:2222`)
- User SSH: `/home/kirakira/vms/agent-native-os/ssh.sh kirakira@127.0.0.1`
  (`kirakira` has passwordless sudo)
- VNC: `vnc://127.0.0.1:5901` (no password; bound to localhost only)
- Guest display: Xorg `:0`, 1920x1080, XFCE autologin as `kirakira`
- Guest checkout: `/opt/agent-native-os` (no `.git`; copy the working tree there)

Lifecycle:

    cd /home/kirakira/vms/agent-native-os
    ./start.sh              # start QEMU in the background
    ./status.sh             # QEMU + SSH + LightDM/Xorg summary
    ./stop.sh               # graceful poweroff, kill fallback
    ./reset.sh              # stop, restore clean-baseline snapshot, start
    ./reset.sh nix-install  # restore Nix + agent-native-os snapshot, start
    ./demo.sh               # rerun the hardened service-account demo as guest root

Snapshots (qcow2 internal snapshots, managed with `qemu-img snapshot`; see
`reset.sh`):

- `clean-baseline` — pristine Debian + XFCE, before Nix and the repo (default
  for `./reset.sh`).
- `nix-install` — Nix 2.36.1, `agent-native-os`, and the pinned Playwright
  Chromium closure, with no demo service account or evidence. The flake's
  pinned Chromium store path is imported from the host store and is not
  produced by the guest flake itself; after restoring `clean-baseline` it must
  be imported again before the demo runs.

Creating a fresh VM:

1. Download Debian 13's `debian-13-genericcloud-amd64.qcow2` into `images/`;
   `images/SHA512SUMS` lists its checksum.
2. Copy it to `disk/agent-native-os.qcow2` and resize the disk to 40 GiB:
   `qemu-img resize disk/agent-native-os.qcow2 40G`.
3. Edit `seed/user-data` (cloud-init: SSH keys, users, XFCE/LightDM, test
   packages) and rebuild the seed ISO:
   `nix/cloud-utils/bin/cloud-localds seed/seed.iso seed/user-data seed/meta-data`.
4. Run `./start.sh` (the QEMU command line is in `start.sh`). First boot runs
   cloud-init and installs XFCE and the test tools.

Notes: VNC and SSH are bound to localhost; do not expose them. The VM is not a
system service. Guest networking is QEMU user-mode NAT: outbound internet works,
inbound only through the `127.0.0.1:2222` SSH forward.

## Evidence

The demo evidence directories are not committed (they contain large PNGs and
MP4s). Run the demo to produce them; `evidence/*.txt` notes are kept:

- `evidence/bounded-denial.txt` — bounded daemon status plus `Permission denied`
  for `health_report`, `click`, and `list_windows`.
- `evidence/bounded-refusals.txt` — two-runtime bounded session: browser
  `Runtime.evaluate` and out-of-origin `Page.navigate` refusals, wrong-runtime
  tool refusals, and a controller allowlist refusal.
- `evidence/service-account-preflight.txt` — provisioning check reports
  `MISSING`/`NEEDS_ROOT`; non-root `--apply`, `agentctl service-account-check`,
  and `create --service-account` exit 3; unprivileged `setpriv`/`runuser` probes
  fail with `Operation not permitted` / `may not be used by non-root users`.
- `evidence/prototype-checks.txt` — prototype behaviour checks.

A verified bounded run produces `report.json` with `ok: true`, the CUA
`browser_prepare`/`get_browser_state`/`Page.navigate` steps, token-based
`click`/`type_text`, AT-SPI verification of `{value: "Kira", result: "Hello
Kira — verified via CDP"}`, screenshots, and a screen recording. A standard
fallback run uses `Runtime.evaluate` for verification and records the fallback
in state/audit. The service-account run additionally has
`service_account: "agentctl"` and `child_uids_ok: true`.
