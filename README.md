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
  instance with a private profile, a loopback HTTP server, and a Cua Driver
  daemon on a private socket. Nothing is shared with the human session: no
  `:0`, no host `XAUTHORITY`, no host D-Bus, no host `$HOME`.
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
- **Audit**: an append-only JSONL audit per session (not hash-chained).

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
put the cua-driver 0.87.0 x86_64-linux release at
`vendor/cua-driver/cua-driver` (or pass
`--override-input cua-driver path:<dir>`); the build fails with a clear message
if it is missing.

## Quick start (same-UID, no root)

```sh
./bin/agentctl create --display 98 --cdp-port 9225 --http-port 18765
./bin/agentctl start
./bin/agentctl status
./bin/agentctl demo --out evidence/demo-session-98
./bin/agentctl stop          # keep the session dir
./bin/agentctl destroy       # stop + delete the session dir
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
| Chromium | fresh private `--user-data-dir`, CDP on 127.0.0.1:9225, minimal flags (`--no-sandbox --disable-dev-shm-usage --disable-gpu --no-first-run --no-default-browser-check`) |
| Cua Driver `serve` | private socket `/tmp/agentctl-session-98.sock`, private HOME/XDG, `--permission-mode standard --grant existing-profile` |

Environment for every child: `DISPLAY=:98`, `XAUTHORITY=<session>/Xauthority`,
`HOME=<session>/home`, private `XDG_*`, `TMPDIR=/tmp`, `CUA_DRIVER_TELEMETRY=0`.

## Demo path

1. `get_desktop_state` — desktop screenshot before
2. `list_windows` — find the session's Chromium window (pid, window_id)
3. `browser_prepare` with `strategy: {kind: existing_profile}`
4. `get_browser_state` — bind window -> `target_id` + tab
5. `browser_cdp Page.navigate` to `http://127.0.0.1:18765/index.html`
6. `get_window_state` (screenshot -> click context), then `click` / `type_text` /
   `click` in `delivery_mode: foreground` (real XTEST events)
7. `browser_cdp Runtime.evaluate` — verify `#name` value and `#result` text
8. window + desktop screenshots, ffmpeg x11grab screen recording -> mp4
9. `report.json` + `runtime/sessions/<id>/audit.jsonl`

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
| Semantic computer/browser actions + changed-state report | **Partially** — CUA driver `standard` mode with coordinate-based input and a `verify` step; no AT-SPI semantic controls (no accessibility tree: `NO_AT_BRIDGE=1`), no watch/serve. |
| Hidden workspace, foreground lease, `ask`/`show`/`hide`/`borrow`/`point` | **Not implemented** — the agent display is fully separate; there is no borrowing protocol yet. |
| Broker (`agentd`): registry, grants, policy, task ledger, per-task tokens | **Not implemented** — `agentctl` is the CLI/controller; there is no daemon, grant store, or per-task token. |
| Trusted approval UI in the human session | **Not implemented**. |
| cgroups, filesystem/network/device grants | **Not implemented**. |
| Hash-chained audit | **Not implemented** — `audit.jsonl` is plain append-only JSONL. |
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
   principal; cgroups and restricted filesystem/network grants remain.)*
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

- **Not yet in the full model**: cgroups, filesystem, network, and device
  grants, an approval UI, and a hash-chained audit. UID/GID separation *is*
  implemented (service-account mode, verified: `checks.child_uids_ok` true and
  every child pid reports the `agentctl` uid); the default mode is the
  same-UID fallback. `agentctl` implements `create`, `start`, `status`, `stop`,
  `destroy`, `list`, `demo`, `service-account-check`, `host create|list|show`,
  and `toolchain show|build`; the broader `agentos` CLI in the spec is a
  contract, not present here.
- **Bounded manifest**: a v3 bounded capability manifest is generated at
  `runtime/sessions/<id>/capability-manifest.json` and kept as a reviewed
  artifact. The prototype daemon runs in **standard** mode with an explicit
  `--grant existing-profile`, because (a) a bounded origin-scoped browser
  manifest refuses desktop input tools (`click`, `type_text`,
  `get_window_state`) and refuses `Runtime.evaluate`, and (b) the driver-owned
  isolated browser launch cannot discover the nix-store Chromium (no
  standard-path install). A separate bounded daemon with the artifact was
  probed and denied unlisted tools (`evidence/bounded-denial.txt`). See
  `spec/bounded-manifest.md` and `spec/SPEC.md` section 8.
- **CUA telemetry**: `CUA_DRIVER_TELEMETRY=0` is set for session children, and
  `cua-driver telemetry disable` was run for the private prototype homes
  (verified `Telemetry: disabled (source: persisted)`). The user-level
  `~/.cua-driver` installation itself still reports telemetry enabled.
- **Chromium + TMPDIR**: Chrome 147 aborts (Trace/breakpoint trap) when TMPDIR
  points inside the workspace; `/tmp` works. The controller sets `TMPDIR=/tmp`.
- **Window-manager dependency**: without xfwm4, Cua Driver foreground input is
  refused with `foreground_unavailable: focus left the guarded window`.
- **Click coordinates**: page CSS rects are offset from the window top by
  `outerHeight - innerHeight` (browser chrome, 143 px here); the demo translates
  page rects to window coordinates and passes a fresh screenshot context.
- **Socket path**: Unix socket paths must be under `SUN_LEN`, so the CUA socket
  is `/tmp/agentctl-<session>.sock` (the session dir path is too long).
- **No AT-SPI accessibility tree** (`NO_AT_BRIDGE=1`), so `get_window_state`
  returns no element tokens; input is coordinate-based.
- **Evidence directory ownership**: the capture writers (`import`, `ffmpeg`,
  the CUA daemon) run as the service account, so `cmd_demo` chowns the evidence
  dir to that account. A root-owned 0755 dir made every capture fail with
  `EACCES` while the browser steps still reported `ok`; the `missing_evidence`
  check now prevents that from passing silently.

## Evidence

The demo evidence directories are not committed (they contain large PNGs and
MP4s). Run the demo to produce them; `evidence/*.txt` notes are kept:

- `evidence/bounded-denial.txt` — bounded daemon status plus `Permission denied`
  for `health_report`, `click`, and `list_windows`.
- `evidence/service-account-preflight.txt` — provisioning check reports
  `MISSING`/`NEEDS_ROOT`; non-root `--apply`, `agentctl service-account-check`,
  and `create --service-account` exit 3; unprivileged `setpriv`/`runuser` probes
  fail with `Operation not permitted` / `may not be used by non-root users`.
- `evidence/prototype-checks.txt` — prototype behaviour checks.

A verified run produces `report.json` with `ok: true`, the CUA
`browser_prepare`/`get_browser_state`/`Page.navigate` steps, foreground `click`
and `type_text`, CDP verification of `{value: "Kira", result: "Hello Kira —
verified via CDP"}`, screenshots, and a screen recording. The service-account
run additionally has `service_account: "agentctl"` and `child_uids_ok: true`.
