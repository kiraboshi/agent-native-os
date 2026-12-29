# Agent-Native OS Interface — Implementation Specification

Status: draft v0.2 (2026-12-29)
Target host: Debian GNU/Linux 13 (trixie) 13.8, X11/XFCE session on display `:0`, user `kirakira` (UID 1000, GID 1001).
Scope: `agent-native-os/` prototype on this host.

## 0. Prototype status (what is actually implemented and verified)

The `agent-native-os/` tree is a **single-user P0 prototype** plus this specification for the
full P0/P1 product. It is not yet a multi-user or kernel-isolated agent OS. The verified
prototype consists of:

- `bin/agentctl` (`src/agentctl.py`): `create`, `start`, `status`, `stop`, `destroy`, `list`,
  `demo`, `audit verify|tail`, `approve request|list|answer|ui`,
  `service-account-check`, `host create|list|show`, and `toolchain show|build`. A session starts
  a private Xvfb display with a per-session `Xauthority` (0600) and `-nolisten tcp`, an `xfwm4`
  window manager, a loopback-only static HTTP server, Chromium with a private
  `--user-data-dir` and loopback CDP, a private D-Bus, an optional AT-SPI bus, and **two bounded
  v3 Cua Driver 0.87.0 runtimes** (browser-only + desktop-only) on separate sockets. Child
  environments use the session display, `XAUTHORITY`, `HOME`, private `XDG_*`, private D-Bus,
  and `TMPDIR=/tmp/agentctl-<session>-tmp` (0700, removed on stop); host `WAYLAND_DISPLAY` and
  `DBUS_SESSION_BUS_ADDRESS` are removed. A delegated cgroup v2 child applies `pids.max`,
  `memory.max`, and `cpu.max` to all session children when available.
- `scripts/run-demo.sh` and `agentctl demo`: one end-to-end task. In bounded mode the demo
  navigates the local page through the browser runtime, uses AT-SPI element tokens for
  `click`/`type_text` on the desktop runtime, verifies the page from the accessibility tree, and
  writes screenshots, an ffmpeg x11grab screen recording, and `report.json`. The standard-mode
  fallback (used only when bounded startup is impossible, and recorded as
  `cua_bounded_failed`) verifies via `browser_cdp Runtime.evaluate`.
- Hash-chained audit: every session record has `seq`/`prev_hash`/`hash`; the same records are
  mirrored to the controller-owned `runtime/audit/audit.jsonl`; `audit verify` recomputes both
  chains and `audit tail` follows them.
- Approval broker: a controller-owned Unix socket with `SO_PEERCRED`, ≥256-bit single-use
  nonces, TTL (default 600 s), replay rejection, and an optional zenity prompt on the human
  `:0` session.
- Evidence: `evidence/demo-session-98/` and `evidence/demo-session-99/` (earlier standard-mode
  runs, `ok: true`), `evidence/demo-service-account/` (root service-account run),
  `evidence/bounded-denial.txt`, and `evidence/bounded-refusals.txt` (two-runtime bounded
  refusals).

**Important limitations of the implemented prototype (do not overclaim):**

1. The default mode runs all processes as the human UID 1000 and is **not OS isolation**; a
   same-UID process can read session files, Xauthority, and audit files and can signal or
   attach to the processes. The private display/Xauthority/profile/sockets/loopback ports and
   cgroup limits are fault containment and hygiene, not a security boundary against a hostile
   same-UID agent (A3/T13 remain open). The hardened service-account mode is implemented; a
   root run exists in `evidence/demo-service-account/`, but it predates the bounded/cgroup
   changes and needs a root rerun for final verification.
2. The bounded Cua runtimes are the preferred and verified path. The browser runtime attaches
   to the controller-launched private-profile Chromium because the driver-owned isolated
   browser launch cannot discover the Nix-store Chromium. An origin-scoped browser manifest
   deliberately refuses `Runtime.evaluate`, so verification uses AT-SPI; if AT-SPI, the window
   id, or bounded startup fails, the controller records `cua_bounded_failed` and falls back to
   a standard daemon with `--grant existing-profile`. The fallback is never silent.
3. The `agentctl` CLI still has no `doctor`, `identity`, `grant`/`revoke`, `evidence collect`,
   or browser/CDP proxy subcommands. There is no SQLite state DB, no general
   filesystem/network/device grant store, no nftables/netns policy, and no
   `scripts/provision-host.sh`. This host exposes only `cpu`, `memory`, and `pids` in the
   delegated cgroup slice; there is no `devices` controller. Those are contract items below,
   not delivered features.
4. Service-account hardening is provisioned on this host (`agentctl` uid 997, root-owned
   `/var/lib/agentctl-service`). `scripts/provision-service-account.sh` creates the account,
   staging tree, and traverse-only ACLs; `agentctl create --service-account agentctl` runs
   every session child via `setpriv --reuid --regid --clear-groups --no-new-privs`, with a
   minimal environment, and chowns session state to the account. The controller must run as
   root to switch credentials; the unprivileged controller exits 3 (`NEEDS_ROOT`) and never
   falls back to UID 1000. Dedicated per-task UIDs 20000–29999, a systemd template unit, and a
   root-owned controller service are still design only.

All MUST/SHOULD/MAY statements below describe the target contract for the full product; P0
items marked "prototype" are the subset directly exercised by `agentctl` today.

This document is the implementation contract for the full product. Where it says
MUST/SHOULD/MAY, RFC 2119 semantics apply. Every requirement is tagged `[P0]` (unprivileged
prototype on this host), `[P1]` (requires one-time root setup), or `[P2]` (optional / later).

---

## 1. Host facts (verified 2026-12-29)

| Fact | Evidence |
|---|---|
| OS | `/etc/os-release`: Debian GNU/Linux 13 (trixie), VERSION_ID=13 |
| Human identity | `id`: `uid=1000(kirakira) gid=1001(kirakira)`, groups include `27(sudo)`, `1000(autologin)` |
| Display | X11/XFCE on `:0` (`/tmp/.X11-unix/X0`, `xfce4-session` pid 1194, `xfce4-panel`, `xfwm4` present) |
| No passwordless sudo | `sudo -n true` → `sudo: a password is required` |
| No system Xvfb/Chromium | `dpkg -l xvfb chromium` → neither installed; `which chromium` empty |
| Xvfb (local) | `tools/xvfb -> /nix/store/kajsl807qr75sf52mlx1x5gsslkmcvh0-xvfb-21.1.24`, `Xvfb` binary |
| Xvfb (historical probe) | an early manual probe ran `Xvfb :97 -screen 0 1280x800x24 -nolisten tcp -ac` (note `-ac` = no access control; the prototype must not use `-ac`). That probe is no longer running; the controller starts its own private display. |
| Cua Driver | `tools/bin/cua-driver -> ~/.cua-driver/packages/current/cua-driver`, `--version` → `cua-driver 0.87.0`; supports `serve --socket`, `--permission-mode`, `--grant existing-profile`; MCP tools include `browser_cdp` ("Send one policy-filtered CDP command to an exactly bound tab"), `browser_prepare`, `get_browser_state`, `launch_app`, `list_windows`, `get_desktop_state`, etc. |
| Cua daemon state (historical probe) | an early probe ran `cua-driver serve --socket agent-native-os/runtime/cua-97.sock --pid-file /tmp/cua97.pid --permission-mode standard --grant existing-profile`; `status` over that socket reported "not running" (pid-file/socket state mismatch; treated as a probe, not a guarantee). The controller now uses a fresh per-session socket and checks `cua-driver status` before marking a session running. |
| Playwright Chromium | `/nix/store/6bplgf8qcq92qqp2bs6p0kxnp87lg21x-playwright-chromium/chrome-linux64/chrome` (wrapped as `.chrome-wrapped`); the controller launches it with a per-session `--user-data-dir`, `--remote-debugging-port=9225`, `--remote-debugging-address=127.0.0.1`, `--no-sandbox`, `--disable-dev-shm-usage`, `--disable-gpu`, and `--no-first-run --no-default-browser-check` |
| Other tools | `xdotool` (Nix: `/nix/store/nwz0i5qzplymm81n1yc82r23swbf9yj8-xdotool-.../bin/xdotool`), `/usr/bin/xfwm4`, `/usr/bin/dbus-run-session`; `Xephyr` not found on PATH |

These facts are inputs, not invariants: the CLI `doctor` command MUST re-probe them at runtime and
record the result in evidence.

---

## 2. Design overview

Three identity classes:

1. **Human (kirakira, UID 1000)** — owns the host session on `:0` and the approval UI. The human's
   X display and session D-Bus are *never* an agent target.
2. **Personal agent (persistent)** — a long-lived agent identity that the human may grant
   standing access to specific resources. It runs as UID 1000 (prototype) or as a dedicated Linux
   user (P1). It does not get a separate display; it borrows a delegated task's display when acting.
3. **Delegated task identity** — an ephemeral identity with its own Linux UID/GID (P1) or, in the
   prototype, a private directory + env namespace owned by UID 1000, its own X11 display
   (Xvfb/Xephyr + WM), Xauthority, D-Bus session bus, systemd manager/cgroup (P1), Cua Driver
   daemon with a bounded manifest, browser with an isolated profile, and optional
   device/network/filesystem grants. Revocable and destroyable.

A **trusted host-side controller** (`agentosd`, or the CLI acting as controller in P0) is the only
component allowed to create, revoke and destroy identities and to mediate approvals. Agents never
call kernel/user-management APIs directly; they call the controller's CLI/IPC surface, which
enforces the invariants below.

Data flow:

```
human (kirakira, :0) ── approval UI (Tk/GTK on :0, separate from agent displays)
        │ approve/deny
        ▼
controller (agentosd / CLI) ── state DB, policy, audit log
        │ spawn/exec/revoke/destroy
        ▼
delegated task identity: Xvfb :N + XAUTHORITY, WM, dbus-daemon, cua-driver daemon (manifest),
                         browser (CDP 127.0.0.1:port, isolated profile), systemd user manager (P1)
```

---

## 3. Threat model

### 3.1 Assets
- Human session on `:0`: X11 input, clipboard, screenshots, XFCE session D-Bus, keyring, browser
  profile, files under `~`.
- Host filesystem and kernel: anything reachable by UID 1000 in the prototype.
- Credentials: SSH keys, `~/.config`, tokens, the Nix store (read-only), DSH runtime.
- Integrity of approvals: an agent must not be able to self-approve, replay, or suppress an
  approval prompt.
- Audit log integrity.

### 3.2 Adversaries
- **A1 Malicious/buggy agent**: executes arbitrary commands inside its own identity, tries to
  reach `:0`, other agents' displays/sockets/files, the network beyond grants, or the approval UI.
- **A2 Prompt-injected browser content**: web page content instructing the agent to exfiltrate,
  navigate to ungranted origins, or call CDP commands outside the allowlist.
- **A3 Hostile local process under the same UID** (P0 only): can read the controller's files and
  the agent's state, connect to its sockets. *P0 cannot defend against A3; P1 (separate UIDs +
  `SO_PEERCRED`/file modes) is required.*
- **A4 Network attacker**: reaches exposed ports (CDP, Cua socket, D-Bus TCP). Mitigation:
  bind `127.0.0.1` only, `-nolisten tcp` for X, D-Bus over unix socket only, per-agent socket
  directories mode 0700, Xauthority cookie per display.
- **A5 Compromised approval UI / controller**: out of scope for P0; controller is trusted
  host-side by design.

### 3.3 Threats and mitigations
| ID | Threat | Mitigation | Scope |
|---|---|---|---|
| T1 | Agent uses `DISPLAY=:0` and injects input into the human session | Controller strips/injects env; every exec sets `DISPLAY=:<N>` and `XAUTHORITY=<agent>/xauth`; audit check flags any agent process with `DISPLAY=:0`; `-ac` is forbidden | P0 |
| T2 | Agent reads `~/.Xauthority` of `:0` | Xvfb started with `-auth <agent>/xauth` and `-nolisten tcp`; no copy of host Xauthority into agent dirs | P0 |
| T3 | Agent accesses another agent's display/socket/state | Per-agent `runtime/<id>/` mode 0700, unique display number allocated from a locked range, sockets in agent dir; P1 adds UID isolation and `xhost -` | P0 (best effort) / P1 |
| T4 | Agent starts a Cua daemon without bounds or reuses the host daemon | Only controller may start `cua-driver serve` with `--socket <agent>/cua.sock`, `--permission-mode`, `--grant` manifest; host daemon on `runtime/cua-97.sock` is never exposed to agents | P0 |
| T5 | Browser reaches arbitrary origins or CDP commands | Browser profile is a fresh `--user-data-dir=<agent>/chrome`; CDP bound to `127.0.0.1:<port>` with `--remote-debugging-port`; controller wraps CDP with origin allowlist and command allowlist via `browser_cdp` policy or own proxy; `--no-sandbox` is a prototype-only concession and must be flagged in evidence | P0 |
| T6 | Agent escapes filesystem grants | `bwrap`/mount namespace or, in P0, explicit `cwd` + `--fs-allow` path checks in the controller plus audit of open files; P1 uses UID + ACLs/namespaces | P0/P1 |
| T7 | Agent uses ungranted network | P0: per-agent env `http_proxy`/`no_proxy` and controller check on `connect()` via `strace` in audit mode; P1: cgroup v2 + nftables/network namespace | P0/P1 |
| T8 | Agent self-approves or approves via `:0` XTEST | Approval UI runs in human session only, controller is the only writer of approval state, agent never receives approval-UI socket; approval decisions require a per-prompt nonce generated by controller and displayed to human; `:0` is never an agent display | P0 |
| T9 | Agent kills controller / tampers with state | Controller PID and state files owned by UID 1000 in P0 (A3 residual); P1: controller runs as root or dedicated user, agents cannot signal it; audit log append-only with hash chain, mirrored to a controller-only path | P1 (hash chain P0) |
| T10 | Agent consumes host resources (fork bomb, memory) | Per-agent systemd scope with `MemoryMax`/`TasksMax`/`CPUQuota` (P1); P0: `ulimit` via wrapper and watchdog | P1/P0 |
| T11 | Agent leaks data through clipboard | Cua clipboard tools are only enabled if manifest grants `clipboard`; default manifest excludes `clipboard_read`/`clipboard_write`; clipboard is per-display (Xvfb has its own selection owner) | P0 |
| T12 | Agent updates/installs Cua or browser binaries | Tool directories are controller-owned, read-only to agent (`chmod -R a-w` in P0; P1 owned by root); `cua-driver update` disabled by manifest/policy | P0/P1 |
| T13 | Agent enumerates host processes / `/proc` of other users | P1: hidepid or separate UID; P0 residual A3 | P1 |
| T14 | Agent survives revoke | `destroy` kills process group, scope (P1), removes sockets, profile, state, xauth; `revoke` disables grants and kills daemon; no autostart entries for agents | P0 |

### 3.4 Out of scope
Kernel exploits, side channels, physical access, supply-chain compromise of Nix store, human
misuse of the approval UI.

---

## 4. Invariants

I1. **Human display isolation** `[P0]`: No agent process runs with `DISPLAY=:0` or without an
    `XAUTHORITY` pointing into its own `runtime/<agent-id>/xauth`. The controller MUST refuse to
    spawn with `:0` and MUST audit after spawn.
I2. **Exclusive X access** `[P0]`: Each agent display is started with `-auth <xauth> -nolisten tcp`;
    `-ac` is forbidden; Xauthority cookie is 32 random bytes hex, mode 0600, unique per agent.
I3. **Display allocation** `[P0]`: Display numbers come from a controller lock file; an agent
    cannot choose a display already present in `/tmp/.X11-unix/X<N>` or in the state DB.
I4. **One daemon per agent** `[P0]`: Each agent has at most one `cua-driver serve` process bound to
    its own socket; the controller is the only launcher.
I5. **Manifest bounds** `[P0]`: The Cua tool set exposed to an agent is exactly the manifest
    allowlist; `cua-driver call <tool>` is wrapped by the controller, which rejects tools not in
    the manifest before contacting the daemon.
I6. **CDP policy** `[P0]`: Only `127.0.0.1` CDP endpoints; only the agent's own browser port;
    only allowlisted origins and CDP methods; every `browser_cdp` call is logged with
    method+params digest.
I7. **Approval integrity** `[P0]`: Only the controller writes approval state; approvals are
    single-use nonces; an agent cannot connect to the approval UI socket (socket in human-only
    dir, mode 0700, peer UID checked).
I8. **State isolation** `[P0/P1]`: All mutable agent state under `runtime/<agent-id>/`; nothing
    written under `~/.config`, `~/.local`, or the Nix store by agent processes.
I9. **Least privilege** `[P0]`: Default manifest = no filesystem outside agent dir, no network,
    no clipboard, no device; every extra capability is an explicit grant recorded in the DB.
I10. **Revoke is immediate** `[P0]`: `revoke` stops the Cua daemon, browser, WM, Xvfb, D-Bus, and
    invalidates all tokens within 2 s; subsequent exec calls fail with `EPERM`.
I11. **Destroy is complete** `[P0]`: `destroy` removes `runtime/<agent-id>/` and state rows after
    revoke; evidence snapshots are kept (section 10).
I12. **Audit completeness** `[P0]`: Every state-changing operation and every agent tool call
    produces an append-only JSONL record with hash chain.
I13. **No silent privilege escalation** `[P0/P1]`: Any operation requiring root is reported as
    `NEEDS_ROOT` with the exact command to run; the CLI never attempts `sudo` automatically.
I14. **Reversibility** `[P1]`: Root setup is a single idempotent script `provision-host.sh`
    with `--check`, `--apply`, `--uninstall`.

---

## 5. Resource and API contract

### 5.1 On-disk layout
```
agent-native-os/
  spec/SPEC.md
  bin/agentos                 # CLI entry (executable)
  src/agentos/                # implementation (Python 3, stdlib preferred)
  scripts/                    # helpers: start_display.sh, start_browser.sh, provision-host.sh
  runtime/
    controller/               # state DB (sqlite), lock files, approvals socket (0700)
    <agent-id>/               # per delegated task identity (0700)
      meta.json               # id, class, uid, display, created, grants, status
      xauth                   # mode 0600
      xvfb.pid, wm.pid, dbus.pid, cua.pid, chrome.pid
      cua.sock                # Cua Driver daemon socket
      dbus                    # D-Bus socket
      chrome/                 # isolated browser profile
      home/                   # HOME for agent processes
      tmp/                    # TMPDIR
    audit/audit.jsonl         # hash-chained records
    evidence/<run-id>/        # captured evidence
  tools/                      # symlinks to Nix store / local Cua Driver (read-only)
```

### 5.2 State DB (sqlite `runtime/controller/state.db`)
**Contract target; the current prototype uses per-session JSON (`runtime/sessions/<id>/state.json`)
instead and has no SQLite DB.**
Tables: `agents(id PK, class TEXT CHECK(class IN ('personal','task')), uid INT, display INT,
status TEXT CHECK(status IN ('active','revoked','destroyed')), created_at, updated_at, manifest
JSON)`, `grants(agent_id, kind TEXT CHECK(kind IN ('fs','net','device','clipboard','approval')),
target TEXT, mode TEXT, granted_by TEXT, granted_at, expires_at, revoked_at)`, `approvals(id,
nonce, agent_id, action, detail, status, decided_by, decided_at)`,
`audit(seq INTEGER PRIMARY KEY, ts, actor, agent_id, action, detail JSON, prev_hash, hash)`.

### 5.3 CLI surface (`bin/agentos`)
**Contract target; the current prototype implements `bin/agentctl` with only `create`, `start`,
`status`, `stop`, `destroy`, `list`, and `demo` (see section 0).**
All commands exit 0 on success, 1 on failure, 2 on usage, 3 on `NEEDS_ROOT`. All accept `--json`.

| Command | Purpose | Key flags |
|---|---|---|
| `doctor` | Probe host facts (section 1) and tool availability; write evidence | `--json` |
| `identity init-personal` | Create the persistent personal agent identity | `--name`, `--manifest <file>` |
| `identity show <id>` | Show identity, grants, status | `--json` |
| `grant <id> --fs PATH [--rw\|--ro]` / `--net HOST:PORT` / `--device PATH` / `--clipboard` | Add a grant (records approval if policy requires) | `--expires` |
| `revoke <id> [--grant-id G]` | Revoke one grant or all (kills daemon/browser/X within 2 s) | |
| `destroy <id>` | Revoke then remove runtime state; keep audit/evidence | `--keep-evidence` default |
| `task create` | Create delegated task identity; allocate display; start Xvfb, WM, D-Bus | `--manifest`, `--display auto`, `--no-browser` |
| `task list` / `task show <id>` | List/inspect | `--json` |
| `exec <id> -- CMD...` | Run a command inside identity env (strips host DISPLAY; checks fs/net grants) | `--timeout` |
| `cua start <id>` / `cua stop <id>` / `cua call <id> TOOL [JSON]` | Controller-managed Cua daemon and manifest-filtered tool calls | `--socket` internal |
| `browser start <id>` / `browser stop <id>` / `browser cdp <id> METHOD [PARAMS]` | Isolated Chromium + policy CDP proxy | `--port auto` |
| `approve request <id> --action A --detail D` | Create approval prompt on human `:0` UI | |
| `approve list` / `approve answer <nonce> --yes\|--no` | Human side (reads from human session only) | |
| `audit tail [--agent ID]` / `audit verify` | Read/verify hash chain | |
| `evidence collect <id> --out DIR` | Snapshot ps, env, displays, sockets, manifest, CDP policy, logs | |
| `host create --id H` | Create a nested host (state root + account + display/port range) | `--service-account`, `--display-base`, `--port-base`, `--force` |
| `host list` / `host show --id H` | List/inspect nested hosts | `--json` |
| `toolchain show` / `toolchain build` | Inspect/build the Nix flake toolchain (build needs root) | `--flake`, `--out-link` |

Example:
```
bin/agentos doctor --json
bin/agentos task create --manifest manifests/task-default.json
bin/agentos exec <id> -- xterm
bin/agentos browser cdp <id> Page.navigate '{"url":"https://example.com"}'
bin/agentos revoke <id>
bin/agentos destroy <id>
```

### 5.4 Manifest schema (`manifests/*.json`)
```json
{
  "version": 1,
  "cua": {"tools": ["list_windows","get_window_state","click","type_text","press_key"],
          "deny": ["clipboard_read","clipboard_write","kill_app","launch_app"]},
  "browser": {"enabled": true, "origins": ["https://example.com"], "cdp_methods": ["Page.navigate","Page.captureScreenshot","Runtime.evaluate"]},
  "fs": [{"path": "/home/kirakira/Documents/agent-native-os/runtime/<id>/home", "mode": "rw"}],
  "net": [],
  "devices": [],
  "clipboard": false,
  "environment": {
    "flake": "path:./flake.nix#agent-toolchain",
    "lock": "<sha256 of flake.lock>",
    "extraPackages": [],
    "env": {"MY_VAR": "static value"}
  }
}
```
Defaults: deny everything not listed. `cua.deny` always wins over `cua.tools`.

`environment` (optional) is the program-environment contract:
- `flake` names the flake output providing the toolchain; `lock` pins the resolved
  `flake.lock` digest. The controller **builds at provision time** (root, with the Nix
  daemon) into a shared out-link `$STAGE_DIR/current` and records the immutable store path
  in session state (`toolchain`) and in `agentctl status`.
- `env` is a static KEY=VALUE map materialised into the child environment at create time.
  It is recorded in `state.json` and must never contain secrets (the store is world-readable).
- The agent never invokes `nix`; it only sees a read-only `/nix/store` path prepended to
  `PATH`. This preserves I9 (least privilege) and T12 (controller-owned tools).
- `revoke`/`destroy` drop the reference; GC reclaims the store path.

### 5.5 Nested hosts
A *host* is one agentctl state root: its own `runtime/` tree, sessions, displays, ports,
audit logs, and — for service-account hosts — its own dedicated system account.

- **Isolation is by UID + state-root ownership, not by process ancestry.** A parent agent
  must never run a child host's `agentctl` under its own UID; that grants no isolation.
  The nested host runs under a dedicated account and its `runtime/` is owned
  `owner:account` mode `750` (traverse-only `--x` ACLs on the parent path chain).
- **One privilege tier per nesting level.** `setpriv --reuid` needs root or `CAP_SETUID`,
  so level N's root creates level N+1's account and state root. A non-root parent cannot
  create an isolated child.
- **Shared read-only staging is safe.** `$STAGE_DIR` (`/var/lib/agentctl-service`) and
  `/nix/store` are root-owned, immutable and manifest-verified; every host verifies the
  same manifest. Do not parameterise staging per host.
- **Namespaced resources.** `agentctl host create --id H --display-base N --port-base M`
  allocates disjoint display numbers and ports for the host. CUA sockets are
  `/tmp/agentctl-<session>.sock` and must stay under `SUN_LEN` (~108 bytes), so host ids
  are capped at 24 characters.
- **Host-local lifecycle.** `revoke`/`destroy` are host-local. A parent that needs a merged
  audit reads children's `runtime/sessions/<id>/audit.jsonl`; every record is hash-chained and
  mirrored to the host's `runtime/audit/audit.jsonl` (section 10).
- **CLI.** Global `--host H`, `--root DIR`, `--runtime-dir DIR`, `--stage-dir DIR` select the
  host for any subcommand; `agentctl host create|list|show` manages the registry under
  `<root>/hosts/<id>/`.

---

## 6. Systemd / user provisioning contract

### 6.1 P0 (unprivileged, no root)
- No systemd units are installed by the CLI. Per-agent processes are managed by the controller
  with pid files + process groups. It also creates a delegated cgroup v2 child under the
  nearest writable ancestor (on this host:
  `/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice/agentctl-<session>`),
  writes `pids.max`, `memory.max`, and `cpu.max`, and adds every session child pid. The path,
  available controllers, and per-limit applied/error status are recorded in `state.json` and
  the audit chain; `status` reports membership/current usage, and `stop` removes the cgroup.
  Defaults are `pids.max=1024`, `memory.max=4G`, `cpu.max=200000 100000`, overridable with
  `AGENTCTL_CGROUP_PIDS_MAX`, `AGENTCTL_CGROUP_MEMORY_MAX`, `AGENTCTL_CGROUP_CPU_MAX`.
- If no delegated ancestor is writable, or a controller is not exposed, the controller degrades
  to `cgroup.enabled=false` (or an unapplied limit) with an audit record instead of failing the
  session. This host exposes `cpu`, `memory`, and `pids` but no `devices` controller, so device
  grants cannot be enforced here.
- `systemd-run --user --scope` remains optional future work; it is not used by the prototype.

### 6.2 P1 (one-time root setup, `scripts/provision-host.sh`)
Requires the human to run once with `sudo` (no passwordless sudo on this host; the script MUST
prompt interactively and never be invoked by the CLI automatically). It MUST be idempotent and
support `--check`, `--apply`, `--uninstall`.
Actions:
1. Create `agentos` system user/group; create agent UID range `20000–29999` via
   `useradd` on demand or a template user `agentos-task` with `subuid`/`subgid`.
2. Install systemd template unit `agentos-task@.service` (User=`%i` or `agentos-task` with
   `User=agentos-task`, `RuntimeDirectory=agentos/%i`, `Delegate=yes`, `MemoryMax=2G`,
   `TasksMax=512`, `CPUQuota=200%`, `NoNewPrivileges=yes`, `ProtectSystem=strict`,
   `ProtectHome=tmpfs`, `PrivateTmp=yes`, `RestrictNamespaces=yes`, `SystemCallFilter=@system-service`,
   `IPAddressDeny=any` by default).
3. Install `agentos-controller.service` running as root (or dedicated `agentos` user) so agents
   cannot signal it; approvals socket owned by `kirakira` group with peer-credential checks.
4. Optional: Xephyr setuid/setgid wrapper for nested display (`/usr/local/libexec/agentos-xephyr`)
   if `Xephyr` is not available (not found on PATH in this probe).
5. Install polkit rule / sudoers entry only if needed for `systemctl start agentos-task@<id>`;
   prefer controller running as root over sudoers for agents.
6. Network isolation: cgroup v2 + nftables rules matching `agentos-task` cgroup, or network
   namespace via systemd `PrivateNetwork=`; filesystem grants via bind mounts in unit.
`--check` MUST print a table of each action as `OK`/`MISSING`/`DRIFT` and exit non-zero if
anything is missing.

---

## 7. Browser CDP contract

1. Launch: `tools/bin/chrome` wrapper resolves to
   `/nix/store/6bplgf8qcq92qqp2bs6p0kxnp87lg21x-playwright-chromium/chrome-linux64/chrome`, with
   `--user-data-dir=<agent>/chrome --remote-debugging-port=<port> --remote-debugging-address=127.0.0.1
   --no-first-run --no-default-browser-check --disable-dev-shm-usage --no-sandbox` (the last is a
   prototype-only concession; flag in evidence and document P1 removal with `chrome-sandbox`
   setuid or userns).
2. Port allocation: controller picks a free 127.0.0.1 port in `9300–9399`, records it in
   `meta.json`; refuses if port is already owned by another agent.
3. Readiness: poll `http://127.0.0.1:<port>/json/version` up to 10 s; fail with clear error.
4. CDP proxy: `browser cdp <id> METHOD [PARAMS]` MUST validate:
   - target is a tab/page in the agent's browser (`/json/list`), not the browser target unless
     method in allowlist (`Browser.getVersion` only);
   - `METHOD` ∈ manifest `browser.cdp_methods` (default: `Page.navigate`,
     `Page.captureScreenshot`, `Page.getLayoutMetrics`, `Runtime.evaluate` with `expression`
     limited to non-network side-effect-free expressions unless granted);
   - `Page.navigate` URL host ∈ `browser.origins`;
   - params contain no `file://`, `chrome://`, `devtools://`, or `javascript:` URLs;
   - response and request logged with method, param digest, status.
5. Isolation: profile dir fresh per agent; `--incognito` not required because profile is
   per-agent; cookies/storage never shared; browser killed on revoke/destroy.
6. Cua `browser_cdp` (in Cua 0.87.0) is policy-filtered by the daemon; the controller STILL
   applies the allowlist in its wrapper because daemon policy is per-daemon, not per-call.

---

## 8. Cua Driver contract

- Binary: `tools/bin/cua-driver` (0.87.0).
- **Service-account mode:** when a session has `--service-account NAME`, the controller
  starts all children through `setpriv --reuid=<uid> --regid=<gid> --clear-groups
  --no-new-privs`, uses the root-owned staged copies under `/var/lib/agentctl-service/bin`,
  and passes only a minimal environment (`PATH`, locale, session display/XAUTHORITY/HOME/XDG,
  private `TMPDIR=/tmp/agentctl-<session>-tmp`, private D-Bus, `CUA_DRIVER_TELEMETRY=0`; only
  `NO_AT_BRIDGE=1` when the private AT-SPI bus is unavailable). Session directories,
  Xauthority, manifests, and sockets are owned by the service account. The account has a
  nologin shell and no supplementary groups. This requires the one-time root provisioning in
  `scripts/provision-service-account.sh`; without it the controller exits 3 (`NEEDS_ROOT`) and
  does not fall back to the human UID.
- **Target contract: bounded daemon.** The controller MUST start Cua Driver with
  `--permission-mode bounded --capability-manifest <manifest> --approve-capability-manifest`,
  where the v3 manifest has `expires_after` and `idle_timeout`, an explicit `allow.tools` list,
  and scoped `resources`. Deny-by-default is enforced by the daemon; the controller also keeps
  its own allowlist check. A browser-origin-scoped manifest refuses `Runtime.evaluate`,
  `Runtime.callFunctionOn`, and `Page.navigateToHistoryEntry`; it also cannot allow desktop
  tools (`click`, `type_text`, `get_window_state`, `get_desktop_state`). Therefore the target
  runs **two separate runtimes**: a browser-only bounded runtime with
  `resources.browser.origins` and `resources.desktop.display: false`, and a desktop-only bounded
  runtime whose manifest has `resources.desktop.display: true` and no browser origins. They
  never share a manifest or a socket.
- **Implemented prototype:** the controller starts the two bounded runtimes described above
  (desktop manifest at `desktop-capability-manifest.json`, browser manifest at
  `capability-manifest.json`) and routes `BROWSER_TOOLS` to the browser socket and the desktop
  tools to the desktop socket. The controller enforces its own `ALLOWED_TOOLS` check before
  dispatch and records a refused tool as `cua_tool_refused`. The browser runtime attaches to
  the controller-launched private-profile Chromium (`existing_profile`) because the
  driver-owned isolated browser launch cannot discover the Nix-store Chromium; an
  origin-scoped browser manifest also refuses `Runtime.evaluate`. The demo therefore uses
  AT-SPI tokens and tree verification. If AT-SPI is unavailable, the window id cannot be
  resolved, or either bounded runtime fails to start, the controller records
  `cua_bounded_failed` and falls back to a single standard daemon with
  `--grant existing-profile`; the fallback is recorded in state and audit.
- The session sockets are `/tmp/agentctl-<session>.sock` (desktop) and
  `/tmp/agentctl-<session>-browser.sock` (browser); Unix socket paths must stay below
  `SUN_LEN`.
- Tool calls: the controller invokes `cua-driver call --socket <socket> TOOL JSON`, routes by
  tool class, and appends every call (including refusals) to the session audit chain. Screenshot
  output uses the CLI `--screenshot-out-file` flag so the bounded manifest does not need a
  filesystem path grant.
- `cua-driver update`, `autostart`, and `telemetry` are not exposed to agents. The prototype
  sets `CUA_DRIVER_TELEMETRY=0` and runs `cua-driver telemetry disable` for its private homes
  (verified `Telemetry: disabled (source: persisted)`).
- Host daemon sockets are human-scoped and MUST NOT be passed to any agent.
- Tool calls: `agentos cua call <id> TOOL JSON` → controller checks manifest → invokes
  `cua-driver call --socket <agent>/cua.sock TOOL JSON` → logs request/response digest → returns
  output. Screenshots go to `<agent>/evidence/` and are referenced by path.
- `cua-driver update`, `autostart`, `telemetry` are not exposed to agents; telemetry is disabled
  via config/env (`CUA_DRIVER_TELEMETRY=off` or `cua-driver config` per daemon home).
- Host daemon (`runtime/cua-97.sock`) is human-scoped and MUST NOT be passed to any agent.

---

## 9. Approval UI contract

**Implemented prototype** (`agentctl approve request|list|answer|ui`).
- `approve ui` runs the controller/UI in the human session on `:0` (default) and refuses a
  display that belongs to an agent session. It listens on a short 0600 Unix socket
  (`/tmp/agentctl-approval-<runtime-hash>.sock`) and checks `SO_PEERCRED`. The optional zenity
  prompt shows the action, detail, agent, session, and nonce; `--no-gui` leaves the controller
  running for terminal `list`/`answer`. The zenity path was not opened on the human desktop
  during validation; the CLI path was verified.
- The controller creates a request with a ≥256-bit single-use nonce (never returned by
  `approve request`), action, detail, agent id, session, and expiry (default 600 s, maximum
  3600 s). It persists only the nonce hash, writes `approval.request`/`approval.answer`/
  `approval.expired` to the hash-chained controller audit, and rejects wrong, expired, or
  replayed nonces. Requests pending across a controller restart are marked expired.
- Agents request approval only through the socket (`approve request`); the broker is the only
  writer of approval state. In the same-UID fallback a malicious agent can still connect to
  the socket and read controller files, so a true agent/human boundary requires a separate
  UID/socket group (P1).

---

## 10. Audit and evidence

**Implemented prototype.** Every session writes a hash-chained JSONL file at
`runtime/sessions/<id>/audit.jsonl`, mirrored to the controller-owned
`runtime/audit/audit.jsonl`. Each record is appended under `flock`, `fsync`ed, and written with
mode 0600; a legacy unchained prefix is bound into the chain, and a bad tail refuses further
appends. `audit verify [--session|--all|--central]` recomputes the chain and reports the first
broken seq; `audit tail [--agent]` follows it. Destroy/force-create archives the session chain
to `runtime/audit/archive/` and records `session_destroyed`.

Record shape (JSONL, append-only, `runtime/audit/audit.jsonl`):
```json
{"seq":42,"ts":"2026-12-29T11:55:00+11:00","actor":"kirakira|agent:<id>|controller",
 "agent_id":"t-...","action":"task.create|exec|cua.call|browser.cdp|grant.add|revoke|destroy|approval",
 "detail":{"cmd":["..."],"tool":"click","method":"Page.navigate","params_sha256":"..."},
 "prev_hash":"<hex>","hash":"sha256(canonical_json(record_without_hash))"}
```
`audit verify` recomputes the chain and reports first broken seq.

Evidence (`evidence collect <id>`):
- `ps -eo pid,ppid,uid,gid,args` filtered to agent PIDs and their display/socket;
- `/tmp/.X11-unix` listing, `xauth -f <xauth> list` (cookie value redacted);
- `ss -ltnp` for the agent's ports and `ss -xl` for its sockets;
- manifest, grants, meta.json, approval history;
- `cua-driver list-tools` for the agent socket and the filtered allowlist diff;
- `curl /json/version` and `/json/list` of the agent browser;
- `DISPLAY` and `XAUTHORITY` of each agent PID from `/proc/<pid>/environ`;
- cgroup membership (`/proc/<pid>/cgroup`) when scopes exist.

---

## 11. P0 vs P1 split

This table is the target split. The implemented prototype covers the P0 items listed in
section 0 (hash-chained audit, cgroup limits, bounded Cua runtimes, approval broker, private
D-Bus/AT-SPI, and the service-account mode); general grant enforcement, per-task identities,
`doctor`, and a root-owned controller remain contract work.

| Capability | P0 (unprivileged, this host) | P1 (root one-time setup) |
|---|---|---|
| Identity storage | dirs under `runtime/<id>`, mode 0700; dedicated service-account mode implemented and provisioned (`agentctl` uid 997); root rerun pending | separate Linux UID/GID per task, `subuid` range |
| X display | Xvfb from Nix store, `:N` from 90–99, `-auth` cookie, `-nolisten tcp` | same + Xephyr option via wrapper; `xhost -` enforced |
| Window manager | `xfwm4` on agent display | same in unit |
| D-Bus | private `dbus-daemon` socket `/tmp/agentctl-<session>-dbus.sock` plus optional AT-SPI bus launcher; `DBUS_SESSION_BUS_ADDRESS` injected | same, plus `systemd --user` per UID |
| systemd manager/cgroup | delegated cgroup v2 child with `pids.max`/`memory.max`/`cpu.max`, recorded in state/audit; graceful fallback | template unit + dedicated user manager per task UID |
| Cua Driver | two bounded v3 runtimes (browser-only + desktop-only) on separate sockets; audited standard fallback if bounded startup is impossible | same bounded manifest, root-owned binary, no update |
| Browser | Playwright Chromium from Nix, `--no-sandbox`, isolated profile, loopback CDP + proxy | sandbox enabled, cgroup network policy |
| Filesystem grants | private `HOME`/`TMPDIR`, session-owned paths, evidence-dir chown; no general grant store | bind mounts, `ProtectHome=tmpfs` |
| Network grants | browser origins scoped by the bounded manifest; no general net grant/proxy | cgroup/nftables or netns |
| Device grants | **not enforced** — this host has no delegated `devices` controller | `DeviceAllow=` in unit |
| Revoke/destroy | kill pids/process groups, remove state | `systemctl stop`, UID lock, cleanup |
| Approval UI | implemented prototype: controller socket + SO_PEERCRED, single-use nonce, TTL, optional zenity on `:0`; same-UID boundary caveat | controller as root, separate UID/socket group |
| Audit | implemented: hash-chained session log + mirrored controller chain, `audit verify`/`tail` | root-owned controller service |
| Threat A3 (same-UID process) | **not defended in the default path**; service-account mode drops children to a dedicated UID (implemented and provisioned; root rerun pending) | defended by UID separation |
| Root provisioning | `scripts/provision-service-account.sh --apply`; `doctor` still missing | `provision-host.sh --apply` |

---

## 12. Acceptance criteria

**Current status:** the prototype has verified (section 0) private Xvfb with
`-auth`/`-nolisten tcp` and no `-ac`, a private Chromium profile and loopback CDP, two bounded
Cua runtimes with AT-SPI token input, cgroup limits, a hash-chained audit chain, and the
approval broker. The numbered criteria below remain the full-product acceptance contract and
use the `agentos`/`task` CLI names; `doctor`, `identity`, `grant`/`revoke`, and `evidence
collect` are still missing, and a root rerun of the hardened demo is pending. Those items are
**not yet met** as written.

P0 (must pass on this host without root):
1. `agentos doctor --json` exits 0 and reports: Debian 13, X11 `:0`, no passwordless sudo, no
   apt Xvfb/Chromium, Xvfb Nix path, Cua Driver 0.87.0, Playwright Chromium path.
2. `task create` allocates a display ≠ 0 (e.g. 97/98), starts Xvfb with `-auth` + `-nolisten tcp`,
   WM, D-Bus; `ps` shows Xvfb args without `-ac`; `/proc/<pid>/environ` of every agent process
   has `DISPLAY=:<N>` and `XAUTHORITY` under `runtime/<id>/`, never `:0`.
3. `cua start` starts a daemon bound to `runtime/<id>/cua.sock`; `cua call` for a tool in the
   manifest succeeds (e.g. `list_windows`), a tool not in the manifest is rejected by the
   controller with a clear error and an audit record; the host daemon socket is never referenced.
4. `browser start` starts Chromium with isolated `--user-data-dir` and loopback-only CDP;
   `browser cdp` allows an allowlisted method+origin and rejects a non-allowlisted origin and
   `file://`; rejection is audited.
5. `approve request` creates a nonce; answering with the wrong nonce fails; correct nonce
   succeeds once and is rejected on replay.
6. `revoke` terminates the agent's Xvfb, WM, D-Bus, Cua daemon and browser within 2 s; subsequent
   `exec`/`cua call`/`browser cdp` fail with `EPERM`; audit records the revoke.
7. `destroy` removes `runtime/<id>/` and DB rows while audit/evidence remain; `audit verify`
   passes before and after.
8. `evidence collect` produces all files listed in section 10.
9. Negative checks: attempting to create an agent with `--display 0` fails; a manifest without
   grants denies fs/net/clipboard by default; `sudo` is never invoked by the CLI.

P1 (requires root once):
10. `provision-host.sh --check` reports `MISSING`; after `--apply` it reports `OK`; re-run is
    idempotent; `--uninstall` restores.
11. Each task runs under its own UID and `agentos-task@<id>.service`; `ps -o uid` shows the
    dedicated UID; cgroup path under the unit.
12. Agent process cannot read `~kirakira` files (permission denied) and cannot open `:0`
    (`xdotool`/Xlib connect fails with no auth).
13. `MemoryMax`/`TasksMax`/network denial verified via a deliberate allocation/connection attempt.

---

## 13. Non-goals
- Replacing the human session on `:0` or moving XFCE into a container.
- Kernel-level isolation of the prototype (P0 residual risks A3 and T13 are documented).
- GPU/audio device virtualization beyond explicit path grants.
- Automatic root elevation: the CLI never runs `sudo`.
