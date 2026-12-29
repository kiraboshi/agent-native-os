# Agent Native OS

A desktop session controller for agents: it creates an isolated, per-session
desktop (private X display, window manager, browser, loopback ports, private
HOME), runs a demo workload in it, and captures verifiable evidence
(screenshots, a screen recording, and a JSON report).

The design goal is an **agent-native OS interface** — an agent that owns a
desktop session and acts on it through an explicit contract — rather than an
agent that shares the human's desktop and clicks blindly. This repository is
the **P0 prototype** of that interface: the session lifecycle, the isolation
primitives, and the evidence harness. What is still target work is listed in
[Roadmap](#roadmap).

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

## Layout

```
bin/agentctl                          CLI wrapper (python3 src/agentctl.py)
src/agentctl.py                       controller: lifecycle, CUA calls, audit, demo
flake.nix, flake.lock                 Nix flake: the agent toolchain (spec §5.4)
vendor/cua-driver/                    cua-driver flake input (binary NOT committed)
scripts/provision-service-account.sh  one-time root setup: account, staging, ACLs
scripts/run-demo.sh                   create -> start -> status -> demo (same-UID)
scripts/run-hardened-demo.sh          one-shot root: provision + toolchain + session
scripts/run-nested-host-demo.sh       one-shot root: UID-isolated nested host
www/index.html                        local test page used by the demo
spec/SPEC.md                          full design contract
spec/bounded-manifest.md              bounded capability manifest notes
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
- **One capability registry.** Generate both the agent CLI and machine-readable
  metadata from the same source: `agentctl commands --json`,
  `agentctl capabilities --json`, `agentctl call <capability> --input ...`.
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

This prototype is the first two steps of the build order in the analysis:
**the dedicated agent display** and **the separate Linux principal**.

| Analysis element | Status here |
|---|---|
| Dedicated agent display (own Xvfb, Xauthority, Chromium profile, private bus) | **Implemented** — `agentctl create/start`; no `:0`, no host `XAUTHORITY`, no host session bus, no host `$HOME`. |
| Separate Linux principal (two trust tiers) | **Implemented (hardened mode)** — `agentctl` account via `setpriv --reuid --regid --clear-groups --no-new-privs`; per-session ownership; traverse-only ACLs; one tier per nested host. |
| Program environment under Nix (toolchain discovery, no interactive-shell PATH dependency) | **Implemented** — `flake.nix` toolchain published to `$STAGE_DIR/current` and prepended to session `PATH`. |
| Semantic computer/browser actions + changed-state report | **Partially** — bounded CUA runtimes use AT-SPI element tokens on a private bus and verify the result from the accessibility tree; coordinate input remains only as a fallback. Watch/serve and a full changed-state report are not implemented. |
| Hidden workspace, foreground lease, `ask`/`show`/`hide`/`borrow`/`point` | **Not implemented** — the agent display is fully separate; there is no borrowing protocol yet. |
| Broker (`agentd`): registry, grants, policy, task ledger, per-task tokens | **Not implemented** — `agentctl` is the CLI/controller; there is no daemon, grant store, or per-task token. |
| Trusted approval UI in the human session | **Implemented (same-UID prototype)** — controller-owned socket, ≥256-bit single-use nonce, TTL, replay rejection, optional zenity prompt on `:0`; the same-UID fallback cannot prevent a same-UID agent from connecting to the controller socket. |
| cgroups, filesystem/network/device grants | **Partially** — cgroup v2 `pids.max`/`memory.max`/`cpu.max` with graceful fallback; browser origins are scoped by the bounded manifest. No general fs/net grant store, no device grants (this host has no `devices` controller), and no nftables/netns rules. |
| Hash-chained audit | **Implemented** — per-session `seq`/`prev_hash`/`hash` chain, mirrored controller chain, `audit verify`/`audit tail`. |
| Ownership-aware changes (Nix/apt/xfconf) | **Not implemented** — `agentctl` never edits system or user config. |
| Roster, default agent, task panel, shared skills, usage surfaces | **Not implemented** — this is the product layer, out of P0 scope. |

## Roadmap

1. **Foundation — read-only broker.** Shared agent context and the tool
   environment under Home Manager; `agentd` as a user service with a
   versioned capability registry, ownership lookup, and a read-only provider
   set.
2. **Workspace — isolation.** Per-task unit with its own principal, display,
   private session bus, restricted home, separate browser profile. Success
   criterion: an agent can read and screenshot its own display but cannot
   touch the human desktop. *(This repository implements the display and the
   principal and cgroup limits; restricted filesystem/network grants remain.)*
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

- **Not yet in the full model**: a general filesystem/network/device grant
  store, per-task identities, and the broader `agentos` CLI. UID/GID
  separation *is* implemented (service-account mode, verified:
  `checks.child_uids_ok` true and every child pid reports the `agentctl` uid);
  the default mode is the same-UID fallback. `agentctl` implements `create`,
  `start`, `status`, `stop`, `destroy`, `list`, `demo`, `audit verify|tail`,
  `approve request|list|answer|ui`, `service-account-check`,
  `host create|list|show`, and `toolchain show|build`.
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
  This host exposes only `cpu`, `memory`, and `pids` in the delegated slice;
  there is no `devices` controller, so device grants are not enforceable here,
  and there is no nftables/netns network policy. Browser origins are scoped by
  the bounded manifest instead.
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
  check now prevents that from passing silently. The root-run evidence in
  `evidence/demo-service-account/` predates the bounded/cgroup changes and
  needs one root rerun of `scripts/run-hardened-demo.sh` for final verification.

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
