# Agent Native OS — desktop session prototype (P0 subset)

Agent desktop session controller + evidence harness. State lives under this
directory. The hardened (service-account) mode needs one root provisioning step;
the default mode needs none.

Two modes, both implemented:

- **Service-account mode (hardened, needs one root step).** Every session
  child runs under a dedicated `agentctl` account via
  `setpriv --reuid --regid --clear-groups --no-new-privs`, its state dir is
  owned by that account, and the controller's private parent directories are
  granted traverse-only ACLs. A nested host can own its own account
  (`host create --service-account`), giving one privilege tier per nesting
  level. This is real UID isolation: the human and the agent are different
  accounts and neither can read the other's session state.
- **Default mode (no root step).** All processes run as the human (UID 1000);
  the private display, Xauthority, profile, socket, and loopback ports are
  hygiene/fault-containment, not an OS security boundary. Use this for a
  quick local run or when you cannot elevate.

Still target work in `spec/SPEC.md` (not implemented in either mode): cgroups,
filesystem/network/device grants, an approval UI, and hash-chained audit.

## Layout

```
bin/agentctl              CLI wrapper (python3 src/agentctl.py)
scripts/run-demo.sh       create -> start -> status -> demo
scripts/provision-service-account.sh  one-time root setup for the service account
src/agentctl.py           controller (lifecycle, CUA calls, audit, demo)
flake.nix, flake.lock     Nix flake: immutable agent toolchain (spec §5.4)
vendor/cua-driver/        flake input for cua-driver (binary NOT committed, see below)
hosts/<id>/               nested hosts: state root + runtime/ (spec §5.5)
www/index.html            local test page
spec/                     notes on the bounded manifest + isolation model
evidence/demo-session-98/ primary verified run: screenshots, screen recording, report.json
evidence/demo-session-99/ independent-display rerun (ok: true)
evidence/bounded-denial.txt  bounded Cua daemon refusal probe
runtime/sessions/<id>/    per-session state.json, audit.jsonl, logs/, home/, Xauthority, chrome-profile/
```

**Not committed** (see `.gitignore`): `runtime/`, `hosts/`, the demo evidence
outputs (`evidence/demo-*/`, i.e. screenshots, recordings, `report.json`), and
the prebuilt `vendor/cua-driver/cua-driver` binary. The small probe notes
(`evidence/*.txt`) are kept. To build the flake toolchain, put the cua-driver
0.87.0 x86_64-linux release at `vendor/cua-driver/cua-driver` (or pass
`--override-input cua-driver path:<dir>`); the build fails with a clear message
if it is missing.

## Quick start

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
`AGENT_ENV` (see below).

### Nix flake toolchain (program environment)

`flake.nix` + `flake.lock` are the source of truth for the agent's program
environment. The flake builds **one immutable store path** (`agent-toolchain`)
whose `bin/` is a symlink farm of every tool a session may run (python3,
ffmpeg, import, Xvfb, xfwm4, mcookie, xauth, xdpyinfo, xprop, chrome,
cua-driver). `cua-driver` is not in nixpkgs, so it is vendored under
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

`--flake` publishes `$STAGE_DIR/current` and records the resolved store path in
`$STAGE_DIR/current.lock`. At `create`, the controller records it in session
state (`toolchain`) and `Session.env()` prepends `<toolchain>/bin` to `PATH`,
sets `AGENTCTL_TOOLCHAIN` / `AGENTCTL_TOOLCHAIN_LOCK`, and merges any
`--env KEY=VALUE` block from the manifest. The agent never invokes `nix` and
only sees the read-only `/nix/store` — this keeps I9 (least privilege) and T12
(controller-owned tools) intact. `agentctl status` reports the toolchain in
use. `revoke`/`destroy` drop the reference; GC reclaims the store path.

### Nested hosts (agentctl inside an agentctl host)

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

### Dedicated service account (hardened mode, needs one root step)

The hardened path runs session children as a dedicated system account and
drops the human environment (no host `DISPLAY`, D-Bus, SSH agent, proxy, etc.).
The controller must itself have permission to switch credentials; because it
starts `setpriv`, that means running it as root after provisioning. It refuses
to silently fall back to UID 1000 and returns exit code 3 (`NEEDS_ROOT`) with
the exact command when setup is missing.

```sh
sudo scripts/provision-service-account.sh --apply --user agentctl --controller-user kirakira
sudo ./bin/agentctl service-account-check --account agentctl
sudo ./bin/agentctl create --service-account agentctl --display 98 --cdp-port 9225 --http-port 18765
sudo ./bin/agentctl start
sudo ./bin/agentctl status   # every live pid has "uid": <agentctl uid>; checks.child_uids_ok true
sudo ./bin/agentctl demo --out evidence/demo-service-account
sudo ./bin/agentctl stop
```

Or do provisioning plus the full demo in one root command:

```sh
sudo scripts/provision-service-account.sh --run-demo --user agentctl --controller-user kirakira
```

`scripts/run-hardened-demo.sh` is the one-shot root script that does the whole
hardened path and verifies it: provisioning (account + staging + ACLs), the
Nix flake toolchain build (`--flake`), service-account preflight, a session as
the dedicated account (create -> start -> status -> demo -> stop), and checks
that `report.json` says `ok: true` and every live child pid runs as the service
account.

```sh
sudo ./scripts/run-hardened-demo.sh
# options: AGENT_DISPLAY, AGENT_CDP_PORT, AGENT_HTTP_PORT,
#          AGENT_FLAKE (default ./flake.nix; "none" skips the toolchain),
#          AGENT_DEMO_OUT, AGENT_KEEP_RUNNING=1, AGENT_HOST, AGENT_SERVICE_ACCOUNT
```

If the default display/ports are already in use (e.g. a leftover session), the
script picks the next free ones and prints a `note:` line. Set `AGENT_DISPLAY`
/ `AGENT_CDP_PORT` / `AGENT_HTTP_PORT` explicitly to force a specific choice.
To free the default ones, stop the old session first:
`sudo ./bin/agentctl stop --session session-98`.

`--apply` is idempotent and creates: the `agentctl` system account
(`/usr/sbin/nologin`, no supplementary groups, no home), a root-owned
`/var/lib/agentctl-service/bin` staging tree (0755, no setuid), and traverse-only
ACLs for the account on the controller's private parent directories. The
staging tree contains real copies of the Nix-store tools so the account never
needs read access to `~kirakira` or a Nix profile. `--check` reports `OK` /
`MISSING` / `DRIFT` and exits non-zero if anything is missing. `--uninstall`
removes the account, staging tree, and ACLs (it refuses to delete the
controller user). `--flake <ref>` additionally builds the flake toolchain into
`$STAGE_DIR/current` (see "Nix flake toolchain" above).

Note: `setpriv` is only usable by the controller when it has privilege to
switch credentials. An unprivileged controller cannot use `setpriv` to drop
to another UID (`setresuid failed: Operation not permitted`), so this mode is
explicitly root-launched rather than pretending the ordinary user can do it.
An alternative unprivileged controller + root-owned helper/socket is possible
later, but is not implemented here.

## Session processes (all private to the session)

| process | role |
|---|---|
| Xvfb `:98` (`tools/xvfb/bin/Xvfb`) | private display 1280x800x24, `-auth <session>/Xauthority -nolisten tcp` (no `-ac`) |
| xfwm4 | window manager on the private display; Cua Driver's foreground input needs EWMH focus (`_NET_ACTIVE_WINDOW`), which a bare Xvfb does not provide |
| `python3 -m http.server 18765` | serves `www/` on 127.0.0.1 only |
| Chromium (`/nix/store/...-playwright-chromium/.../chrome`) | fresh private `--user-data-dir`, CDP on 127.0.0.1:9225, minimal flags (`--no-sandbox --disable-dev-shm-usage --disable-gpu --no-first-run --no-default-browser-check`) |
| Cua Driver `tools/bin/cua-driver serve` | private socket `/tmp/agentctl-session-98.sock`, private HOME/XDG, `--permission-mode standard --grant existing-profile` |

Environment for every child: `DISPLAY=:98`, `XAUTHORITY=<session>/Xauthority`,
`HOME=<session>/home`, private `XDG_*`, `TMPDIR=/tmp`, `CUA_DRIVER_TELEMETRY=0`.

## Known-good demo path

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

## Notes / limitations (verified on this host)

- **Not yet in the spec's full model**: cgroups, filesystem, network, and device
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
- **Socket path**: Unix socket paths must be under SUN_LEN, so the CUA socket is
  `/tmp/agentctl-<session>.sock` (the session dir path is too long).
- No AT-SPI accessibility tree (`NO_AT_BRIDGE=1`), so `get_window_state` returns
  no element tokens; input is coordinate-based.

## Evidence

- `evidence/demo-session-98/report.json` — `ok: true`; includes the CUA
  `browser_prepare`/`get_browser_state`/`Page.navigate`, foreground `click` and
  `type_text` steps, CDP verification of `{value: "Kira", result: "Hello Kira —
  verified via CDP"}`, screenshots, and the 3.2 s screen recording.
- `evidence/demo-session-99/report.json` — `ok: true` on an independent display
  and ports, confirming the flow is not tied to one session.
- `evidence/bounded-denial.txt` — bounded daemon status plus `Permission denied`
  for `health_report`, `click`, and `list_windows`.
- `evidence/service-account-preflight.txt` — provisioning check reports
  `MISSING`/`NEEDS_ROOT`; non-root `--apply`, `agentctl service-account-check`,
  and `create --service-account` exit 3; unprivileged `setpriv`/`runuser` probes
  fail with `Operation not permitted` / `may not be used by non-root users`.
- `evidence/demo-regression-98/report.json` — `ok: true` after the
  service-account code changes (default same-UID path), with screenshots and a
  2.2 s recording.
- `runtime/sessions/session-98/audit.jsonl` — append-only JSONL audit for the
  primary run (plain JSONL, not hash-chained).
