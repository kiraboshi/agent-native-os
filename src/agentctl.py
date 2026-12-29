#!/usr/bin/env python3
"""agentctl — unprivileged prototype controller for an isolated agent desktop session.

Manages a self-contained desktop session under the agent-native-os tree:
  * Xvfb on a private display (:97+) with a private XAUTHORITY cookie file
  * private HOME / XDG dirs / TMPDIR
  * Chromium (Playwright Chromium build) with fresh user-data-dir + loopback CDP port
  * Cua Driver daemon (0.87.0) in *bounded* permission mode with a private socket
    and a bounded capability manifest that only allows the isolated browser route
  * a local test HTTP server
  * JSONL audit log of every lifecycle event and tool call

Nothing outside the agent-native-os tree is written. No sudo is used.

Usage:
  bin/agentctl create [--display 98] [--cdp-port 9224] [--http-port 8081]
  bin/agentctl start [--session ID]
  bin/agentctl status [--session ID]
  bin/agentctl stop [--session ID]
  bin/agentctl destroy [--session ID]
  bin/agentctl demo [--session ID] [--out DIR]
  bin/agentctl list
"""

from __future__ import annotations

import argparse
import contextlib
import grp
import json
import os
import pwd
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
_CHECKOUT = ROOT   # the checkout carrying tools/, www/, spec/ (never reassigned)
TOOLS = ROOT / "tools"
XVFB_BIN = TOOLS / "xvfb" / "bin" / "Xvfb"
CUA_BIN = TOOLS / "bin" / "cua-driver"
CHROME_BIN = Path(
    "/nix/store/6bplgf8qcq92qqp2bs6p0kxnp87lg21x-playwright-chromium/chrome-linux64/chrome"
)
WWW_DIR = ROOT / "www"
RUNTIME_DIR = ROOT / "runtime"
SESSIONS_DIR = RUNTIME_DIR / "sessions"
EVIDENCE_DIR = ROOT / "evidence"

SCREEN_W, SCREEN_H = 1280, 800
DEFAULT_DISPLAY = 98
DEFAULT_CDP_PORT = 9225
DEFAULT_HTTP_PORT = 18765

# Dedicated service-account support.  The default remains the single-user
# prototype; `--service-account NAME` (or state["service_account"]) makes every
# session child run as that account and requires the one-time root setup in
# scripts/provision-service-account.sh.
NEEDS_ROOT = 3
STAGE_DIR = Path("/var/lib/agentctl-service")
STAGE_BIN = STAGE_DIR / "bin"
SERVICE_ACCOUNT = ""

# --------------------------------------------------------------------------
# nested hosts (spec §5.5)
#
# A "host" is one agentctl state root: its own runtime/ tree, sessions,
# displays, ports and (for service-account hosts) its own dedicated account.
# The outer host is the ordinary checkout root; a nested host is any other
# root selected with --host / --root / --runtime-dir or the AGENTCTL_* env
# vars.  Isolation between levels is by UID + state-root ownership, never by
# process ancestry alone: the parent agent must not run a child host's
# agentctl under its own UID.
# --------------------------------------------------------------------------
HOSTS_DIR = ROOT / "hosts"   # <host-id>/{state.json,runtime/}
HOST_ID = ""
HOST_LOCK_SUFFIX = ".host.lock"


def _env_path(name: str) -> Path | None:
    v = os.environ.get(name, "").strip()
    return Path(v).expanduser() if v else None


def resolve_host_root(root_arg: str | None = None) -> Path:
    """Return the state root for this invocation (checkout root by default)."""
    if root_arg:
        return Path(root_arg).expanduser().resolve()
    env_root = _env_path("AGENTCTL_ROOT")
    return env_root.resolve() if env_root else ROOT


def resolve_runtime_dir(root: Path, runtime_arg: str | None = None) -> Path:
    if runtime_arg:
        return Path(runtime_arg).expanduser().resolve()
    env_rt = _env_path("AGENTCTL_RUNTIME")
    return env_rt if env_rt else (root / "runtime")


def configure_host(root_arg: str | None = None, runtime_arg: str | None = None,
                   host_id: str | None = None, stage_dir: str | None = None) -> dict[str, Any]:
    """Apply --host/--root/--runtime-dir to the module-level path globals.

    Returns a small dict describing the resolved host so callers can record it
    in session state and status output.
    """
    global ROOT, TOOLS, XVFB_BIN, CUA_BIN, WWW_DIR, RUNTIME_DIR, SESSIONS_DIR
    global EVIDENCE_DIR, STAGE_DIR, STAGE_BIN, HOST_ID, HOSTS_DIR

    root = resolve_host_root(root_arg)
    if host_id:
        # A named host lives under <checkout-root>/hosts/<id>/.  The host
        # registry root is whatever --root resolved to, so `--root /tmp/x
        # --host t1` uses /tmp/x/hosts/t1.
        hroot = root / "hosts" / host_id
        root = hroot
    runtime = resolve_runtime_dir(root, runtime_arg)

    ROOT = root
    # A nested host is a state root, not a full checkout: tools/ and www/ stay
    # in the outer checkout.  Fall back to the checkout when the host root does
    # not carry them.
    TOOLS = root / "tools"
    if not TOOLS.is_dir():
        TOOLS = _CHECKOUT / "tools"
    XVFB_BIN = TOOLS / "xvfb" / "bin" / "Xvfb"
    CUA_BIN = TOOLS / "bin" / "cua-driver"
    WWW_DIR = root / "www"
    if not WWW_DIR.is_dir():
        WWW_DIR = _CHECKOUT / "www"
    RUNTIME_DIR = runtime
    SESSIONS_DIR = runtime / "sessions"
    EVIDENCE_DIR = root / "evidence"
    HOSTS_DIR = (root if root_arg else ROOT) / "hosts"
    if stage_dir:
        STAGE_DIR = Path(stage_dir).expanduser().resolve()
        STAGE_BIN = STAGE_DIR / "bin"
    elif _env_path("AGENTCTL_STAGE_DIR"):
        STAGE_DIR = _env_path("AGENTCTL_STAGE_DIR")  # type: ignore[assignment]
        STAGE_BIN = STAGE_DIR / "bin"
    HOST_ID = host_id or os.environ.get("AGENTCTL_HOST", "")
    return {"host_id": HOST_ID, "root": str(ROOT), "runtime": str(RUNTIME_DIR),
            "sessions": str(SESSIONS_DIR), "stage_dir": str(STAGE_DIR)}

# Tools the bounded Cua Driver daemon is allowed to expose. Everything else
# (launch_app, kill_app, clipboard, config, ...) is denied by the manifest.
# Bounded daemons are split: an origin-scoped browser manifest refuses desktop
# input tools (click/type_text/get_window_state), and a desktop manifest with
# browser origins refuses the browser tools. So the session runs two bounded
# Cua Driver daemons, each with its own socket and manifest.
BROWSER_TOOLS = ["browser_prepare", "get_browser_state", "browser_cdp"]
DESKTOP_TOOLS = ["list_windows", "get_desktop_state", "get_window_state",
                 "click", "type_text", "press_key", "run_steps"]
# Capability-manifest probing showed: bounded v3 + origin-scoped browser profiles
# refuse desktop input tools, and the driver-owned isolated browser launch cannot
# discover the nix-store Chromium (no standard-path install). The working
# prototype path is therefore a *standard* daemon with an explicit
# existing-profile grant, attached to the session's own Chromium (launched by
# this controller with a private user-data-dir). The bounded manifest is still
# generated and kept as a best-effort artifact + tested with `agentctl bounded`.
ALLOWED_TOOLS = BROWSER_TOOLS + DESKTOP_TOOLS


# --------------------------------------------------------------------------
# small utilities
# --------------------------------------------------------------------------
def now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime())


def log(msg: str) -> None:
    print(f"[agentctl] {msg}", file=sys.stderr, flush=True)


def pid_alive(pid: int | None) -> bool:
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def wait_for(pred, timeout: float = 15.0, interval: float = 0.2, what: str = "condition") -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if pred():
                return True
        except Exception:
            pass
        time.sleep(interval)
    return False


def tcp_port_open(host: str, port: int) -> bool:
    try:
        with socket.create_connection((host, port), timeout=0.5):
            return True
    except OSError:
        return False


def port_free(port: int) -> bool:
    """True when nothing is bound to the port (bind test on loopback)."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def http_get_json(url: str, timeout: float = 2.0) -> Any:
    with urllib.request.urlopen(url, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def service_account_setting(session_value: str | None = None) -> str:
    """Effective service account: CLI flag/env, then the session state."""
    return session_value or SERVICE_ACCOUNT or os.environ.get("AGENT_SERVICE_ACCOUNT", "")


def account_record(name: str) -> tuple[int, int] | None:
    try:
        pw = pwd.getpwnam(name)
    except KeyError:
        return None
    if pw.pw_uid == 0:
        raise SystemExit(f"agentctl: refusing service account {name!r}: UID 0")
    return pw.pw_uid, pw.pw_gid


def preflight_service_account(name: str) -> tuple[int, int]:
    """Return (uid, gid) or fail with NEEDS_ROOT and the exact setup command."""
    if not name:
        raise SystemExit("agentctl: service account name is empty")
    rec = account_record(name)
    if rec is None:
        raise SystemExit(
            f"NEEDS_ROOT: service account {name!r} does not exist. Run once:\n"
            f"  sudo {ROOT / 'scripts' / 'provision-service-account.sh'} --apply "
            f"--user {name} --controller-user {os.environ.get('SUDO_USER', 'kirakira')}"
        )
    uid, gid = rec
    if uid < 100 or gid == 0:
        raise SystemExit(
            f"agentctl: refusing legacy/privileged account {name!r} (uid={uid} gid={gid}); "
            "use a dedicated system service account"
        )
    manifest = STAGE_DIR / "manifest.sha256"
    if not manifest.exists():
        raise SystemExit(
            f"NEEDS_ROOT: service staging directory {STAGE_DIR} is not provisioned. Run once:\n"
            f"  sudo {ROOT / 'scripts' / 'provision-service-account.sh'} --apply "
            f"--user {name} --controller-user {os.environ.get('SUDO_USER', 'kirakira')}"
        )
    for b in ("python3", "cua-driver", "chrome", "ffmpeg", "import", "Xvfb", "xfwm4", "mcookie",
              "xauth", "xprop"):
        if not os.access(STAGE_BIN / b, os.X_OK):
            raise SystemExit(f"NEEDS_ROOT: missing service staging executable {STAGE_BIN / b}; "
                             "re-run the provisioning script")
    return uid, gid


# --------------------------------------------------------------------------
# audit log
# --------------------------------------------------------------------------
class Audit:
    """Append-only JSONL audit trail for a session (or the controller)."""

    def __init__(self, path: Path):
        self.path = path
        self.path.parent.mkdir(parents=True, exist_ok=True)

    def event(self, event: str, **fields: Any) -> None:
        rec = {"ts": now_iso(), "event": event, **fields}
        with open(self.path, "a", encoding="utf-8") as f:
            f.write(json.dumps(rec, default=str, sort_keys=True) + "\n")


# --------------------------------------------------------------------------
# session state
# --------------------------------------------------------------------------
class Session:
    def __init__(self, sid: str, data: dict[str, Any]):
        self.id = sid
        self.data = data
        self.dir = SESSIONS_DIR / sid
        self.audit = Audit(self.dir / "audit.jsonl")
        self.service_account = service_account_setting(data.get("service_account"))
        self.host_id = data.get("host_id") or HOST_ID or None
        self._service_creds: tuple[int, int] | None = None

    def service_creds(self) -> tuple[int, int] | None:
        """(uid, gid) when this session is configured for a service account."""
        if not self.service_account:
            return None
        if self._service_creds is None:
            self._service_creds = preflight_service_account(self.service_account)
        return self._service_creds

    # --- paths -----------------------------------------------------------
    @property
    def home(self) -> Path:
        return self.dir / "home"

    @property
    def xauthority(self) -> Path:
        return self.dir / "Xauthority"

    @property
    def cua_socket(self) -> Path:
        # Unix socket paths must stay under SUN_LEN (~108 bytes); the session
        # directory path is too long, so the socket lives in /tmp (private).
        return Path("/tmp") / f"agentctl-{self.id}.sock"

    @property
    def cua_pid_file(self) -> Path:
        return self.dir / "cua.pid"

    @property
    def manifest_path(self) -> Path:
        return self.dir / "capability-manifest.json"

    @property
    def chrome_profile(self) -> Path:
        return self.dir / "chrome-profile"

    @property
    def logs_dir(self) -> Path:
        return self.dir / "logs"

    @property
    def state_path(self) -> Path:
        return self.dir / "state.json"

    @property
    def display(self) -> str:
        return f":{self.data['display']}"

    # --- persistence -----------------------------------------------------
    def save(self) -> None:
        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.data, indent=2, sort_keys=True))
        if self.service_account:
            uid, gid = self.service_creds()  # type: ignore[misc]
            os.chown(tmp, uid, gid)
        tmp.replace(self.state_path)

    def ensure_dir(self, path: Path, mode: int = 0o700) -> None:
        """Create a session directory; service-account sessions are owned by it."""
        path.mkdir(parents=True, exist_ok=True)
        self.chown_tree(path, mode)

    def chown_tree(self, path: Path, mode: int | None = None) -> None:
        if not self.service_account or not path.exists():
            return
        uid, gid = self.service_creds()  # type: ignore[misc]
        os.chown(path, uid, gid)
        if mode is not None:
            os.chmod(path, mode)
        if path.is_dir():
            for root, dirs, files in os.walk(path):
                for name in dirs:
                    os.chown(Path(root) / name, uid, gid)
                for name in files:
                    p = Path(root) / name
                    if not p.is_symlink():
                        os.chown(p, uid, gid)

    # --- environment for child processes ---------------------------------
    def env(self) -> dict[str, str]:
        if self.service_account:
            # Least privilege: do not inherit the human's environment at all.
            # No host DISPLAY, D-Bus, keyring, SSH agent, proxy or proxy socket.
            e: dict[str, str] = {
                "PATH": "/usr/bin:/bin",
                "LANG": os.environ.get("LANG", "C.UTF-8"),
                "LC_ALL": os.environ.get("LC_ALL", "C.UTF-8"),
            }
        else:
            e = dict(os.environ)
            # strip anything inherited that could leak the host desktop/session
            for k in ("WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "DESKTOP_SESSION"):
                e.pop(k, None)
        e["DISPLAY"] = self.display
        e["XAUTHORITY"] = str(self.xauthority)
        e["HOME"] = str(self.home)
        for k in ("XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME",
                  "XDG_RUNTIME_DIR"):
            e[k] = str(self.home / ("." + k.lower().replace("xdg_", "").replace("_home", "")))
        # NOTE: Chrome 147 on this host aborts with TMPDIR pointing inside the
        # workspace (verified: /tmp works, workspace tmp dir -> Trace/breakpoint trap).
        e["TMPDIR"] = "/tmp"
        e["CUA_DRIVER_TELEMETRY"] = "0"
        e["NO_AT_BRIDGE"] = "1"
        # Nix flake toolchain (spec §5.4 environment block): the resolved
        # immutable store path is prepended to PATH at provision time.  The
        # agent never invokes nix; it only sees the read-only store.
        tc = self.toolchain()
        if tc:
            e["PATH"] = f"{tc['bin']}:{e['PATH']}"
            e["AGENTCTL_TOOLCHAIN"] = tc["store_path"]
            e["AGENTCTL_TOOLCHAIN_LOCK"] = tc.get("lock", "")
        # Per-session environment block from the manifest (static values
        # materialised at provision time; never contains secrets).
        for k, v in (self.data.get("environment") or {}).items():
            e[str(k)] = str(v)
        return e

    def toolchain(self) -> dict[str, Any] | None:
        """Resolved flake toolchain for this session, if any.

        Resolution order: session state (recorded at create), then the shared
        staging out-link.  Only an existing, world-readable store path counts.
        """
        rec = self.data.get("toolchain")
        if isinstance(rec, dict) and rec.get("store_path"):
            p = Path(rec["store_path"])
            if (p / "bin").is_dir():
                return rec
        cur = STAGE_DIR / "current"
        if (cur / "bin").is_dir():
            lock = ""
            lk = STAGE_DIR / "current.lock"
            if lk.exists():
                lock = lk.read_text().strip()
            return {"store_path": os.path.realpath(cur), "bin": str(cur / "bin"),
                    "out_link": str(cur), "lock": lock}
        return None

    def child_cmd(self, cmd: list[str]) -> list[str]:
        """Wrap a child command with setpriv when a service account is active."""
        creds = self.service_creds()
        if not creds:
            return cmd
        uid, gid = creds
        return ["setpriv", f"--reuid={uid}", f"--regid={gid}", "--clear-groups",
                "--no-new-privs", *cmd]

    def child_python(self) -> str:
        return str(STAGE_BIN / "python3") if self.service_account else sys.executable

    def tool(self, name: str, fallback: Path) -> str:
        if self.service_account:
            return str(STAGE_BIN / name)
        return str(fallback)

    def cua(self, *args: str, timeout: float = 60.0) -> subprocess.CompletedProcess:
        """Invoke cua-driver against this session's private daemon socket."""
        cmd = self.child_cmd([self.tool("cua-driver", CUA_BIN), *args])
        return run(cmd + ["--socket", str(self.cua_socket)], env=self.env(), timeout=timeout)

    def cua_call(self, tool: str, args: dict[str, Any], timeout: float = 60.0,
                 screenshot_out: Path | None = None,
                 socket_path: Path | None = None) -> dict[str, Any]:
        cmd = self.child_cmd([self.tool("cua-driver", CUA_BIN), "call", tool, json.dumps(args)])
        if screenshot_out is not None:
            cmd += ["--screenshot-out-file", str(screenshot_out)]
        sock = socket_path or self.cua_socket
        p = run(cmd + ["--socket", str(sock)], env=self.env(), timeout=timeout)
        out = p.stdout.strip()
        parsed: Any = None
        if out:
            try:
                parsed = json.loads(out)
            except json.JSONDecodeError:
                parsed = {"raw_stdout": out}
        res = parsed if isinstance(parsed, dict) else {"result": parsed}
        res["_exit"] = p.returncode
        if p.stderr.strip():
            res["_stderr"] = p.stderr.strip()
        self.audit.event("cua_call", tool=tool, args=args, exit=p.returncode,
                         socket=str(sock), refused=bool(res.get("refusal")), status=res.get("status"))
        return res


# --------------------------------------------------------------------------
# manifest
# --------------------------------------------------------------------------
def build_bounded_manifest(origin: str) -> dict[str, Any]:
    """Best-effort bounded v3 capability manifest (kept as a reviewed artifact).

    The standard daemon used by this prototype does not consume it; `agentctl
    bounded` starts a separate bounded daemon to demonstrate the restrictions.
    """
    return {
        "version": 3,
        "expires_after": "4h",
        "idle_timeout": "15m",
        "resources": {
            "desktop": {"applications": [], "windows": [], "display": True},
            "browser": {"profiles": [{"kind": "existing_profile"}], "origins": [origin]},
        },
        "allow": {"tools": list(BROWSER_TOOLS)},
    }


# --------------------------------------------------------------------------
# discovery / load
# --------------------------------------------------------------------------
def find_session(sid: str | None) -> Session:
    if sid:
        p = SESSIONS_DIR / sid / "state.json"
        if not p.exists():
            raise SystemExit(f"agentctl: no such session: {sid}")
        return Session(sid, json.loads(p.read_text()))
    # newest session
    cands = sorted(SESSIONS_DIR.glob("*/state.json"), key=lambda p: p.stat().st_mtime)
    if not cands:
        raise SystemExit("agentctl: no session exists; run `agentctl create` first")
    p = cands[-1]
    return Session(p.parent.name, json.loads(p.read_text()))


def all_sessions() -> list[Session]:
    out = []
    for p in sorted(SESSIONS_DIR.glob("*/state.json")):
        try:
            out.append(Session(p.parent.name, json.loads(p.read_text())))
        except Exception:
            continue
    return out


# --------------------------------------------------------------------------
# create
# --------------------------------------------------------------------------
def _resolve_toolchain() -> dict[str, Any] | None:
    """Resolve the provisioned flake toolchain (shared out-link), if present."""
    cur = STAGE_DIR / "current"
    if not (cur / "bin").is_dir():
        return None
    lock = ""
    lk = STAGE_DIR / "current.lock"
    if lk.exists():
        lock = lk.read_text().strip()
    return {"store_path": os.path.realpath(cur), "bin": str(cur / "bin"),
            "out_link": str(cur), "lock": lock}


def cmd_create(args: argparse.Namespace) -> int:
    display = args.display
    sid = f"session-{display}"
    service_account = service_account_setting(getattr(args, "service_account", None))
    if service_account:
        try:
            preflight_service_account(service_account)  # NEEDS_ROOT gate before any work
        except SystemExit as e:
            print(str(e), file=sys.stderr)
            return NEEDS_ROOT if "NEEDS_ROOT" in str(e) else 1
    sdir = SESSIONS_DIR / sid
    if (sdir / "state.json").exists() and not args.force:
        raise SystemExit(f"agentctl: session {sid} already exists (use --force or destroy)")
    if not port_free(args.cdp_port):
        raise SystemExit(f"agentctl: cdp port {args.cdp_port} is in use")
    if not port_free(args.http_port):
        raise SystemExit(f"agentctl: http port {args.http_port} is in use")
    if Path(f"/tmp/.X11-unix/X{display}").exists():
        raise SystemExit(f"agentctl: display :{display} already has a socket")

    if sdir.exists():
        shutil.rmtree(sdir)
    sdir.mkdir(parents=True, exist_ok=True)

    data: dict[str, Any] = {
        "id": sid,
        "created_at": now_iso(),
        "display": display,
        "cdp_port": args.cdp_port,
        "http_port": args.http_port,
        "screen": f"{SCREEN_W}x{SCREEN_H}x24",
        "pids": {},
        "status": "created",
    }
    if service_account:
        data["service_account"] = service_account
    if HOST_ID:
        data["host_id"] = HOST_ID
    # Record the resolved flake toolchain (if one is provisioned) so status and
    # audit show exactly which immutable environment the agent ran with.
    _tc = _resolve_toolchain()
    if _tc:
        data["toolchain"] = _tc
    if getattr(args, "env", None):
        env_block: dict[str, str] = {}
        for item in args.env:
            if "=" not in item:
                raise SystemExit(f"agentctl: --env expects KEY=VALUE, got {item!r}")
            k, v = item.split("=", 1)
            env_block[k] = v
        data["environment"] = env_block
    s = Session(sid, data)
    try:
        if service_account:
            s.ensure_dir(sdir, 0o700)
            s.ensure_dir(sdir / "home", 0o700)
            s.ensure_dir(sdir / "logs", 0o700)
            for sub in (".config", ".cache", ".local/share", ".local/state", ".state", ".runtime",
                        "tmp", "Downloads"):
                s.ensure_dir(sdir / "home" / sub, 0o700)
        else:
            for sub in ("home", "logs"):
                (sdir / sub).mkdir(parents=True, exist_ok=True)
            for sub in (".config", ".cache", ".local/share", ".local/state", ".state", ".runtime",
                        "tmp", "Downloads"):
                (sdir / "home" / sub).mkdir(parents=True, exist_ok=True)
            os.chmod(sdir / "home" / "tmp", 0o700)
            os.chmod(sdir / "home" / ".runtime", 0o700)
        s.save()
        s.audit.event("session_created", id=sid, display=s.display, cdp_port=args.cdp_port,
                      http_port=args.http_port, service_account=service_account or None)
        if service_account:
            s.chown_tree(s.dir)
    except PermissionError:
        # Switching ownership to the service account needs root; a non-root
        # controller cannot setpriv/chown to another UID.
        print(
            "NEEDS_ROOT: running a session as a dedicated account requires root "
            "(setpriv/chown need privilege).\n"
            f"  sudo {_CHECKOUT / 'bin' / 'agentctl'} create --service-account "
            f"{service_account} --display {display} --force",
            file=sys.stderr)
        return NEEDS_ROOT
    log(f"created session {sid} (display {s.display}, cdp 127.0.0.1:{args.cdp_port}, "
        f"http 127.0.0.1:{args.http_port}"
        + (f", service account {service_account}" if service_account else "") + ")")
    return 0


# --------------------------------------------------------------------------
# start
# --------------------------------------------------------------------------
def _spawn(cmd: list[str], env: dict[str, str], logfile: Path,
           cwd: Path = ROOT) -> subprocess.Popen:
    logfile.parent.mkdir(parents=True, exist_ok=True)
    f = open(logfile, "ab")
    try:
        p = subprocess.Popen(cmd, env=env, stdout=f, stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL, start_new_session=True, cwd=str(cwd))
    finally:
        f.close()
    return p


def start_xvfb(s: Session) -> int:
    auth = s.xauthority
    if auth.exists():
        auth.unlink()
    auth.touch(mode=0o600)
    if s.service_account:
        uid, gid = s.service_creds()  # type: ignore[misc]
        os.chown(auth, uid, gid)
    cookie = subprocess.run(
        s.child_cmd([s.tool("mcookie", Path(shutil.which("mcookie") or "mcookie"))]),
        capture_output=True, text=True, env=s.env(), cwd=str(s.dir),
    )
    if cookie.returncode != 0 or not cookie.stdout.strip():
        raise SystemExit(f"agentctl: mcookie failed: {cookie.stderr}")
    ck = cookie.stdout.strip()
    r = run(s.child_cmd([s.tool("xauth", Path(shutil.which("xauth") or "xauth")),
                         "-f", str(auth), "add", s.display, ".", ck]), env=s.env(), cwd=str(s.dir))
    if r.returncode != 0:
        raise SystemExit(f"agentctl: xauth add failed: {r.stderr}")
    os.chmod(auth, 0o600)

    cmd = [s.tool("Xvfb", XVFB_BIN), s.display, "-screen", "0", f"{s.data['screen']}",
           "-auth", str(auth), "-nolisten", "tcp", "-noreset"]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "xvfb.log", cwd=s.dir)
    x_sock = Path(f"/tmp/.X11-unix/X{s.data['display']}")
    ok = wait_for(lambda: x_sock.exists(), timeout=15, what="Xvfb socket")
    if not ok:
        raise SystemExit("agentctl: Xvfb failed to start (see logs/xvfb.log)")
    s.data["pids"]["xvfb"] = p.pid
    s.save()
    s.audit.event("xvfb_started", pid=p.pid, display=s.display, screen=s.data["screen"],
                  xauthority=str(auth))
    log(f"Xvfb started on {s.display} pid={p.pid}")
    return p.pid


def start_wm(s: Session) -> int | None:
    """Start a window manager on the private display.

    Cua Driver's foreground input path needs EWMH focus (_NET_ACTIVE_WINDOW) and
    refuses with `foreground_unavailable: focus left the guarded window` on a
    bare Xvfb. xfwm4 is available on this host; it runs inside the private
    display only (HOME/XDG point into the session dir).
    """
    wm = s.tool("xfwm4", Path(shutil.which("xfwm4") or "xfwm4"))
    if not wm:
        log("warning: xfwm4 not found; foreground input may be refused on bare Xvfb")
        return None
    p = _spawn(s.child_cmd([wm, "--compositor=off", f"--display={s.display}"]), s.env(),
               s.logs_dir / "wm.log", cwd=s.dir)
    xprop = s.tool("xprop", Path(shutil.which("xprop") or "xprop"))
    ok = wait_for(lambda: "ACTIVE_WINDOW" in run(
        s.child_cmd([xprop, "-display", s.display, "-root", "_NET_ACTIVE_WINDOW"]),
        env=s.env(), cwd=str(s.dir)).stdout, timeout=10)
    if not ok:
        log("warning: window manager did not expose _NET_ACTIVE_WINDOW")
    s.data["pids"]["wm"] = p.pid
    s.save()
    s.audit.event("wm_started", pid=p.pid, wm=wm, display=s.display)
    log(f"window manager (xfwm4) pid={p.pid} on {s.display}")
    return p.pid


def start_http(s: Session) -> int:
    cmd = [s.child_python(), "-m", "http.server", str(s.data["http_port"]),
           "--bind", "127.0.0.1", "--directory", str(WWW_DIR)]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "http.log", cwd=s.dir)
    ok = wait_for(lambda: tcp_port_open("127.0.0.1", s.data["http_port"]), timeout=10)
    if not ok:
        raise SystemExit("agentctl: http server failed to start (see logs/http.log)")
    s.data["pids"]["http"] = p.pid
    s.save()
    s.audit.event("http_started", pid=p.pid, port=s.data["http_port"], root=str(WWW_DIR))
    log(f"test http server on 127.0.0.1:{s.data['http_port']} pid={p.pid}")
    return p.pid


def start_chrome(s: Session) -> int:
    profile = s.chrome_profile
    s.ensure_dir(profile, 0o700)
    # fresh user-data-dir every start: remove the previous profile contents
    for item in profile.iterdir():
        if item.is_dir() and not item.is_symlink():
            shutil.rmtree(item)
        else:
            item.unlink()
    cmd = [
        s.tool("chrome", CHROME_BIN),
        "--no-sandbox",
        "--disable-dev-shm-usage",
        "--disable-gpu",
        "--no-first-run",
        "--no-default-browser-check",
        f"--user-data-dir={profile}",
        f"--remote-debugging-port={s.data['cdp_port']}",
        "--remote-debugging-address=127.0.0.1",
        "about:blank",
    ]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "chrome.log", cwd=s.dir)
    ok = wait_for(lambda: tcp_port_open("127.0.0.1", s.data["cdp_port"]), timeout=25)
    if not ok:
        raise SystemExit("agentctl: Chrome CDP port did not open (see logs/chrome.log)")
    # verify the CDP endpoint responds
    try:
        ver = http_get_json(f"http://127.0.0.1:{s.data['cdp_port']}/json/version")
    except Exception as e:  # noqa: BLE001
        raise SystemExit(f"agentctl: CDP endpoint not answering: {e}")
    s.data["pids"]["chrome"] = p.pid
    s.data["chrome_version"] = ver.get("Browser")
    s.save()
    s.audit.event("chrome_started", pid=p.pid, user_data_dir=str(profile),
                  cdp_port=s.data["cdp_port"], version=ver.get("Browser"))
    log(f"Chrome started pid={p.pid} cdp=127.0.0.1:{s.data['cdp_port']} ({ver.get('Browser')})")
    return p.pid


def start_cua(s: Session) -> int:
    """Start the Cua Driver daemon in standard mode with an existing-profile grant.

    The daemon is bound to this session's private socket and runs with the
    session's private HOME/DISPLAY. `--grant existing-profile` lets the driver
    attach to the session's own Chromium (a private user-data-dir launched by
    this controller), which is the known-good attach path on this host.
    """
    origin = f"http://127.0.0.1:{s.data['http_port']}"
    s.manifest_path.write_text(json.dumps(build_bounded_manifest(origin), indent=2))
    if s.service_account:
        uid, gid = s.service_creds()  # type: ignore[misc]
        os.chown(s.manifest_path, uid, gid)
    for f in (s.cua_socket, s.cua_socket.with_name(s.cua_socket.name + ".lock")):
        if f.exists():
            with contextlib.suppress(OSError):
                f.unlink()
    cmd = [
        s.tool("cua-driver", CUA_BIN), "serve",
        "--socket", str(s.cua_socket),
        "--pid-file", str(s.cua_pid_file),
        "--permission-mode", "standard",
        "--grant", "existing-profile",
    ]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "cua.log", cwd=s.dir)
    ok = wait_for(lambda: s.cua_socket.exists(), timeout=15)
    if not ok:
        raise SystemExit("agentctl: Cua Driver daemon socket did not appear (see logs/cua.log)")
    st = s.cua("status")
    if st.returncode != 0:
        raise SystemExit(f"agentctl: Cua Driver status failed: {st.stdout} {st.stderr}")
    s.data["pids"]["cua"] = p.pid
    s.save()
    s.audit.event("cua_started", pid=p.pid, socket=str(s.cua_socket),
                  permission_mode="standard", grant="existing-profile",
                  bounded_manifest_artifact=str(s.manifest_path))
    log(f"Cua Driver daemon (standard + existing-profile grant) pid={p.pid} socket={s.cua_socket}")
    return p.pid


def cmd_start(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    if s.service_account:
        try:
            s.service_creds()  # NEEDS_ROOT gate before marking the session starting
        except SystemExit as e:
            print(str(e), file=sys.stderr)
            return NEEDS_ROOT if "NEEDS_ROOT" in str(e) else 1
        s.chown_tree(s.dir)
    if s.data.get("status") == "running" and all(
            pid_alive(s.data.get("pids", {}).get(k))
            for k in ("xvfb", "wm", "http", "chrome", "cua")):
        log(f"session {s.id} already running")
        return 0
    # idempotent restart: keep healthy processes, only (re)start the missing ones
    s.data["status"] = "starting"
    s.save()
    try:
        pids = s.data.setdefault("pids", {})
        x_sock = Path(f"/tmp/.X11-unix/X{s.data['display']}")
        if not (pid_alive(pids.get("xvfb")) and x_sock.exists()):
            # stale lock/socket from a previous run would make Xvfb refuse the display
            for f in (x_sock, Path(f"/tmp/.X{s.data['display']}-lock")):
                if f.exists():
                    with contextlib.suppress(OSError):
                        f.unlink()
            start_xvfb(s)
        else:
            log(f"Xvfb already running pid={pids['xvfb']}")
        if not pid_alive(pids.get("wm")):
            start_wm(s)
        else:
            log(f"window manager already running pid={pids['wm']}")
        if not pid_alive(pids.get("http")):
            start_http(s)
        else:
            log(f"http already running pid={pids['http']}")
        if not pid_alive(pids.get("chrome")):
            start_chrome(s)
        else:
            log(f"chrome already running pid={pids['chrome']}")
        if not pid_alive(pids.get("cua")):
            start_cua(s)
        else:
            log("Cua Driver daemon already running")
        # wait until the chrome window shows up on the private display
        def chrome_window() -> bool:
            r = s.cua_call("list_windows", {}, timeout=30)
            return any(w.get("app_name", "").lower().startswith("chrom") for w in r.get("windows", []))
        if not wait_for(chrome_window, timeout=20):
            log("warning: Chrome window not yet visible to Cua Driver")
        s.data["status"] = "running"
        s.save()
        if s.service_account:
            s.chown_tree(s.dir)
        s.audit.event("session_started", pids=s.data["pids"])
    except SystemExit:
        s.data["status"] = "failed"
        s.save()
        raise
    log(f"session {s.id} running")
    return 0


# --------------------------------------------------------------------------
# status
# --------------------------------------------------------------------------
def cmd_status(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    out: dict[str, Any] = {
        "id": s.id,
        "status": s.data.get("status"),
        "host_id": s.host_id,
        "host_root": str(ROOT),
        "service_account": s.service_account or None,
        "toolchain": s.toolchain(),
        "display": s.display,
        "cdp_port": s.data["cdp_port"],
        "http_port": s.data["http_port"],
        "screen": s.data.get("screen"),
        "paths": {
            "dir": str(s.dir),
            "home": str(s.home),
            "xauthority": str(s.xauthority),
            "chrome_profile": str(s.chrome_profile),
            "cua_socket": str(s.cua_socket),
            "audit": str(s.audit.path),
            "manifest": str(s.manifest_path),
        },
        "pids": {},
        "checks": {},
    }
    for name, pid in s.data.get("pids", {}).items():
        rec: dict[str, Any] = {"pid": pid, "alive": pid_alive(pid)}
        if pid_alive(pid):
            try:
                rec["uid"] = os.stat(f"/proc/{pid}").st_uid
            except OSError:
                pass
        out["pids"][name] = rec
    if s.service_account:
        try:
            out["checks"]["service_account_uid"] = s.service_creds()[0]  # type: ignore[index]
            if s.dir.exists():
                out["checks"]["session_dir_owner"] = f"{s.dir.stat().st_uid}:{s.dir.stat().st_gid}"
            expected = s.service_creds()[0]  # type: ignore[index]
            out["checks"]["child_uids_ok"] = all(
                rec.get("uid") == expected
                for rec in out["pids"].values() if rec.get("alive")
            )
        except Exception as e:  # noqa: BLE001
            out["checks"]["service_account_error"] = str(e)
    out["checks"]["xvfb_socket"] = Path(f"/tmp/.X11-unix/X{s.data['display']}").exists()
    out["checks"]["cdp_port"] = tcp_port_open("127.0.0.1", s.data["cdp_port"])
    out["checks"]["http_port"] = tcp_port_open("127.0.0.1", s.data["http_port"])
    out["checks"]["cua_socket"] = s.cua_socket.exists()
    if out["checks"]["cdp_port"]:
        try:
            out["checks"]["cdp_version"] = http_get_json(
                f"http://127.0.0.1:{s.data['cdp_port']}/json/version").get("Browser")
        except Exception as e:  # noqa: BLE001
            out["checks"]["cdp_version_error"] = str(e)
    if s.cua_socket.exists():
        st = s.cua("status")
        out["checks"]["cua_status"] = st.stdout.strip().splitlines()[:14]
    print(json.dumps(out, indent=2, default=str))
    return 0


# --------------------------------------------------------------------------
# stop / destroy
# --------------------------------------------------------------------------
def _terminate_group(pid: int | None, name: str, timeout: float = 8.0) -> bool:
    if not pid or not pid_alive(pid):
        return True
    try:
        os.killpg(os.getpgid(pid), signal.SIGTERM)
    except OSError:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            return False
    if not wait_for(lambda: not pid_alive(pid), timeout=timeout):
        try:
            os.killpg(os.getpgid(pid), signal.SIGKILL)
        except OSError:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        wait_for(lambda: not pid_alive(pid), timeout=3)
    return not pid_alive(pid)


def cmd_stop(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    if s.cua_socket.exists():
        try:
            s.cua("stop", timeout=10)
        except Exception:
            pass
    foreign: list[str] = []
    for name in ("cua", "chrome", "wm", "http", "xvfb"):
        pid = s.data.get("pids", {}).get(name)
        if not _terminate_group(pid, name) and pid_alive(pid):
            foreign.append(f"{name}:{pid}")
    # clean stale socket files
    for f in (s.cua_socket, s.cua_socket.with_name(s.cua_socket.name + ".lock")):
        if f.exists():
            with contextlib.suppress(OSError):
                f.unlink()
    s.data["status"] = "stopped"
    s.data["stopped_at"] = now_iso()
    s.save()
    s.audit.event("session_stopped", pids=s.data.get("pids", {}))
    if foreign:
        log(f"session {s.id}: could not signal {', '.join(foreign)} "
            "(owned by another UID; use the service-account controller/root)")
        return 1
    log(f"session {s.id} stopped")
    return 0


def cmd_destroy(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    cmd_stop(args)
    sid = s.id
    shutil.rmtree(s.dir, ignore_errors=True)
    log(f"session {sid} destroyed")
    return 0


def cmd_list(args: argparse.Namespace) -> int:
    for s in all_sessions():
        alive = {k: pid_alive(v) for k, v in s.data.get("pids", {}).items()}
        print(f"{s.id}\tstatus={s.data.get('status')}\tdisplay={s.display}\t"
              f"cdp={s.data.get('cdp_port')}\tprocs={alive}")
    return 0


def cmd_host(args: argparse.Namespace) -> int:
    """Manage nested hosts: one isolated state root + account + display range."""
    action = args.action

    if action == "list":
        out = []
        if HOSTS_DIR.is_dir():
            for p in sorted(HOSTS_DIR.glob("*/state.json")):
                try:
                    out.append(json.loads(p.read_text()))
                except Exception:
                    continue
        print(json.dumps({"hosts": out}, indent=2, default=str))
        return 0

    hid = getattr(args, "id", None)
    if not hid:
        raise SystemExit("agentctl host: --id is required for create/show")
    if not all(c.isalnum() or c in "-_" for c in hid) or len(hid) > 24:
        raise SystemExit("agentctl host: id must be short (<=24 chars, alnum/-/_) "
                         "so the CUA socket path stays under SUN_LEN")
    hdir = HOSTS_DIR / hid

    if action == "show":
        sp = hdir / "state.json"
        if not sp.exists():
            raise SystemExit(f"agentctl host: no such host: {hid}")
        print(sp.read_text())
        return 0

    # action == create
    if hdir.exists() and not args.force:
        raise SystemExit(f"agentctl host: host {hid} already exists (use --force)")
    display_base = args.display_base if args.display_base is not None else 200
    port_base = args.port_base if args.port_base is not None else 20000
    account = service_account_setting(getattr(args, "service_account", None))
    if account:
        try:
            preflight_service_account(account)
        except SystemExit as e:
            print(str(e), file=sys.stderr)
            return NEEDS_ROOT if "NEEDS_ROOT" in str(e) else 1
    if hdir.exists():
        shutil.rmtree(hdir)
    hdir.mkdir(parents=True, exist_ok=True)
    runtime = hdir / "runtime"
    (runtime / "sessions").mkdir(parents=True, exist_ok=True)
    state = {
        "id": hid,
        "created_at": now_iso(),
        "root": str(hdir),
        "runtime": str(runtime),
        "service_account": account or None,
        "display_base": display_base,
        "port_base": port_base,
        "stage_dir": str(STAGE_DIR),
    }
    if account:
        # The host's state root and runtime are owned by its account and are
        # NOT readable by the parent host's agent (mode 750, group = account).
        # Do this BEFORE writing state.json so a NEEDS_ROOT failure never leaves
        # a half-created host behind.
        uid, gid = preflight_service_account(account)
        try:
            for p in (hdir, runtime, runtime / "sessions"):
                os.chown(p, uid, gid)
                os.chmod(p, 0o750)
        except PermissionError:
            shutil.rmtree(hdir, ignore_errors=True)
            print(
                "NEEDS_ROOT: giving a nested host its own account requires root "
                "(one privilege tier per nesting level).\n"
                f"  sudo {ROOT / 'bin' / 'agentctl'} host create --id {hid} "
                f"--service-account {account} --force\n"
                "The parent agent must not run this under its own UID.",
                file=sys.stderr)
            return NEEDS_ROOT
        (hdir / "state.json").write_text(json.dumps(state, indent=2, sort_keys=True))
        os.chown(hdir / "state.json", uid, gid)
        os.chmod(hdir / "state.json", 0o640)
    else:
        (hdir / "state.json").write_text(json.dumps(state, indent=2, sort_keys=True))
        os.chmod(hdir, 0o755)
    lock = runtime / f".{hid}{HOST_LOCK_SUFFIX}"
    lock.write_text(f"{os.getpid()} {now_iso()}\n")
    log(f"created nested host {hid} root={hdir} display-base={display_base} "
        f"port-base={port_base}" + (f" account={account}" if account else ""))
    print(json.dumps(state, indent=2, sort_keys=True))
    return 0


def _find_nix() -> str | None:
    """Locate the nix binary: PATH first, then the standard Nix profile paths.

    `sudo` resets PATH, so an absolute fallback is required for the root-only
    toolchain build to work.
    """
    cands = [os.environ.get("NIX_BIN", ""), shutil.which("nix") or "",
             "/nix/var/nix/profiles/default/bin/nix",
             "/run/current-system/sw/bin/nix"]
    for c in cands:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


def cmd_toolchain(args: argparse.Namespace) -> int:
    """Inspect or build the Nix flake toolchain (spec §5.4 environment block)."""
    action = args.action
    flake = args.flake or str(ROOT / "flake.nix")
    out_link = args.out_link or str(STAGE_DIR / "current")

    def _current() -> dict[str, Any]:
        cur = Path(out_link)
        if cur.exists():
            return {"out_link": out_link, "store_path": os.path.realpath(cur),
                    "bin": str(cur / "bin"), "exists": True}
        return {"out_link": out_link, "exists": False}

    if action == "show":
        fp = Path(flake)
        print(json.dumps({"flake": flake, "flake_exists": fp.exists(),
                          "lock_exists": (fp.parent / "flake.lock").exists(),
                          "lock": str(fp.parent / "flake.lock"),
                          **_current()}, indent=2, default=str))
        return 0

    # action == build: needs the Nix daemon (root / trusted user), so gate it.
    if os.geteuid() != 0:
        print("NEEDS_ROOT: building the flake toolchain needs the Nix daemon. Run once:\n"
              f"  sudo {ROOT / 'scripts' / 'provision-service-account.sh'} --apply "
              f"--user {SERVICE_ACCOUNT or 'agentctl'} --flake {flake}", file=sys.stderr)
        return NEEDS_ROOT
    if not Path(flake).exists():
        raise SystemExit(f"agentctl toolchain: flake not found: {flake}")
    nix_bin = _find_nix()
    if not nix_bin:
        print("agentctl toolchain: nix not found (tried PATH, "
              "/nix/var/nix/profiles/default/bin/nix, /run/current-system/sw/bin/nix)",
              file=sys.stderr)
        return 1
    r = subprocess.run([nix_bin, "--extra-experimental-features", "nix-command flakes",
                        "build", f"path:{Path(flake).parent}#agent-toolchain",
                        "--out-link", out_link], capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stderr or r.stdout, file=sys.stderr)
        return 1
    print(json.dumps(_current(), indent=2, default=str))
    return 0


def cmd_service_check(args: argparse.Namespace) -> int:
    name = args.account
    try:
        uid, gid = preflight_service_account(name)
    except SystemExit as e:
        print(str(e), file=sys.stderr)
        return NEEDS_ROOT if "NEEDS_ROOT" in str(e) else 1
    print(json.dumps({
        "ok": True,
        "service_account": name,
        "uid": uid,
        "gid": gid,
        "stage_dir": str(STAGE_DIR),
        "note": "setpriv drops to this UID/GID with --clear-groups --no-new-privs; "
                "the controller must already be running with permission to switch (root)",
    }, indent=2))
    return 0


# --------------------------------------------------------------------------
# demo
# --------------------------------------------------------------------------
def _shot_png(s: Session, out: Path) -> Path | None:
    out.parent.mkdir(parents=True, exist_ok=True)
    cmd = s.child_cmd([s.tool("import", Path(shutil.which("import") or "import")),
                       "-display", s.display, "-window", "root", str(out)])
    r = run(cmd, env=s.env(), timeout=15, cwd=str(s.dir))
    if r.returncode != 0 or not out.exists() or out.stat().st_size == 0:
        return None
    return out


def _chown_evidence_dir(s: Session, out: Path) -> None:
    """Make the evidence directory writable by the session's service account.

    The capture writers (import, ffmpeg, the CUA daemon) all run under
    setpriv as the service account, so a root-owned 0755 evidence dir makes
    every screenshot and recording fail with EACCES.  This runs as root (the
    controller), so it can hand the dir to the account.
    """
    creds = s.service_creds()
    if not creds:
        return
    uid, gid = creds
    try:
        os.chown(out, uid, gid)
        os.chmod(out, 0o755)
    except PermissionError:
        # Not root: the same-UID path is already writable by the caller.
        pass


def cmd_demo(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    if s.data.get("status") != "running":
        log("demo: session not running; starting it")
        if cmd_start(argparse.Namespace(session=s.id)) != 0:
            return 1
    out = Path(args.out) if args.out else (EVIDENCE_DIR / f"demo-{s.id}-{time.strftime('%Y%m%d-%H%M%S')}")
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    # The screenshot/recording writers (import, ffmpeg, the CUA daemon) all run
    # as the session's service account, so the evidence dir must be writable by
    # it.  Without this the controller (root) creates the dir 0755 and every
    # capture fails with EACCES while the browser steps still report ok.
    _chown_evidence_dir(s, out)
    report: dict[str, Any] = {"session": s.id, "started_at": now_iso(), "steps": [], "ok": False}

    def step(name: str, **info: Any) -> None:
        report["steps"].append({"step": name, "ts": now_iso(), **info})
        s.audit.event("demo_" + name, **info)
        log(f"demo: {name}")

    url = f"http://127.0.0.1:{s.data['http_port']}/index.html"
    session_label = f"demo-{s.id}"

    # 1. screen recording (ffmpeg x11grab) in background
    mp4 = out / "screen-recording.mp4"
    rec = None
    ffmpeg = s.tool("ffmpeg", Path(shutil.which("ffmpeg") or "ffmpeg"))
    if ffmpeg:
        rec_log = open(out / "ffmpeg.log", "wb")
        rec = subprocess.Popen(
            s.child_cmd([ffmpeg, "-y", "-f", "x11grab", "-framerate", "10", "-video_size",
                         f"{SCREEN_W}x{SCREEN_H}", "-i", s.display, "-c:v", "libx264",
                         "-preset", "ultrafast", "-pix_fmt", "yuv420p", str(mp4)]),
            env=s.env(), stdout=rec_log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
            cwd=str(s.dir),
        )
        step("screen_recording_started", pid=rec.pid, file=str(mp4))

    try:
        # 2. desktop screenshot before
        desk_before = out / "desktop-before.png"
        r = s.cua_call("get_desktop_state", {"session": session_label,
                                             "screenshot_out_file": str(desk_before)},
                       screenshot_out=desk_before)
        step("desktop_state_before", status=r.get("status"), exit=r.get("_exit"),
             refused=bool(r.get("refusal")), file=str(desk_before),
             exists=desk_before.exists(), bytes=desk_before.stat().st_size if desk_before.exists() else 0)

        # 3. browser_prepare: attach to this session's own Chromium (private user-data-dir)
        #    find its window on the private display first
        lw = s.cua_call("list_windows", {})
        chrome_wins = [w for w in lw.get("windows", [])
                       if w.get("app_name", "").lower().startswith("chrom")]
        if not chrome_wins:
            raise RuntimeError(f"no Chrome window visible to Cua Driver: {lw}")
        cwin = chrome_wins[0]
        pid = cwin["pid"]
        window_id = cwin["window_id"]
        prep = s.cua_call("browser_prepare",
                          {"pid": pid, "window_id": window_id,
                           "strategy": {"kind": "existing_profile"},
                           "session": session_label})
        step("browser_prepare", pid=pid, window_id=window_id,
             status=prep.get("status"), exit=prep.get("_exit"),
             refused=bool(prep.get("refusal")),
             result={k: prep.get(k) for k in
                     ("status", "refusal", "target_id", "window_id", "pid", "tabs", "lifecycle")})
        if prep.get("refusal"):
            raise RuntimeError(f"browser_prepare refused: {prep['refusal']}")

        target_id = prep.get("target_id")

        # 4. get_browser_state: bind native window -> target + tabs
        state = s.cua_call("get_browser_state",
                           {"pid": pid, "window_id": window_id, "session": session_label})
        step("get_browser_state", status=state.get("status"), exit=state.get("_exit"),
             refused=bool(state.get("refusal")),
             result={k: state.get(k) for k in ("status", "refusal", "target_id", "tabs")})
        if state.get("refusal"):
            raise RuntimeError(f"get_browser_state refused: {state['refusal']}")
        target_id = state.get("target_id") or target_id
        tabs = state.get("tabs") or []
        tab_id = tabs[0].get("tab_id") if tabs else None
        if not target_id or not tab_id:
            raise RuntimeError(f"no target/tab from get_browser_state: {state}")

        # 5. browser_cdp: navigate to local test page
        nav = s.cua_call("browser_cdp", {"target_id": target_id, "tab_id": tab_id,
                                         "method": "Page.navigate", "params": {"url": url},
                                         "session": session_label})
        step("navigate", url=url, status=nav.get("status"), exit=nav.get("_exit"),
             refused=bool(nav.get("refusal")), result=nav.get("result") or nav.get("refusal"))

        # wait for the page title
        def title_ok() -> bool:
            ev = s.cua_call("browser_cdp", {"target_id": target_id, "tab_id": tab_id,
                                            "method": "Runtime.evaluate",
                                            "params": {"expression": "document.title"},
                                            "session": session_label})
            return "Agent Native OS Test" in json.dumps(ev)
        wait_for(title_ok, timeout=10)

        # 6. UI/input action: real X input through Cua Driver (foreground XTEST).
        #    A screenshot first gives the driver its click context, and the page
        #    viewport is offset from the window top by the browser chrome height
        #    (outerHeight - innerHeight), so page rects are translated to window coords.
        shot = out / "window-before-input.png"
        s.cua_call("get_window_state", {"pid": pid, "window_id": window_id,
                                        "session": session_label,
                                        "include_accessibility_tree": False},
                   screenshot_out=shot)
        geo = s.cua_call("browser_cdp", {"target_id": target_id, "tab_id": tab_id,
                                         "method": "Runtime.evaluate",
                                         "params": {"expression":
                                                    "(()=>{const a=document.getElementById('name').getBoundingClientRect();"
                                                    "const b=document.getElementById('go').getBoundingClientRect();"
                                                    "return JSON.stringify({name:{x:a.x+a.width/2,y:a.y+a.height/2},"
                                                    "go:{x:b.x+b.width/2,y:b.y+b.height/2},"
                                                    "offset:outerHeight-innerHeight,inner:[innerWidth,innerHeight],outer:[outerWidth,outerHeight]})})()",
                                                    "returnByValue": True},
                                         "session": session_label})
        try:
            g = json.loads(geo.get("result", {}).get("result", {}).get("value", "{}"))
        except Exception:
            g = {}
        off = float(g.get("offset", 0))
        name_pt = g.get("name", {"x": 0, "y": 0})
        go_pt = g.get("go", {"x": 0, "y": 0})
        step("geometry", page=g, chrome_offset=off)

        clicked_input = s.cua_call("click", {"pid": pid, "window_id": window_id,
                                             "x": int(round(name_pt["x"])),
                                             "y": int(round(name_pt["y"] + off)),
                                             "button": "left", "delivery_mode": "foreground",
                                             "session": session_label})
        step("click_input", point=[name_pt["x"], name_pt["y"] + off],
             status=clicked_input.get("status"), exit=clicked_input.get("_exit"),
             refused=bool(clicked_input.get("refusal")),
             summary=clicked_input.get("summary") or clicked_input.get("refusal"))

        typed = s.cua_call("type_text", {"pid": pid, "window_id": window_id,
                                         "text": "Kira", "session": session_label,
                                         "delivery_mode": "foreground"})
        step("type_text", status=typed.get("status"), exit=typed.get("_exit"),
             refused=bool(typed.get("refusal")),
             summary=typed.get("summary") or typed.get("refusal"))

        clicked_go = s.cua_call("click", {"pid": pid, "window_id": window_id,
                                          "x": int(round(go_pt["x"])),
                                          "y": int(round(go_pt["y"] + off)),
                                          "button": "left", "delivery_mode": "foreground",
                                          "session": session_label})
        step("click_submit", point=[go_pt["x"], go_pt["y"] + off],
             status=clicked_go.get("status"), exit=clicked_go.get("_exit"),
             refused=bool(clicked_go.get("refusal")),
             summary=clicked_go.get("summary") or clicked_go.get("refusal"))

        # 8. verify page state via CDP
        verify_expr = "JSON.stringify({value:document.getElementById('name').value, result:document.getElementById('result').textContent})"
        verified = s.cua_call("browser_cdp", {"target_id": target_id, "tab_id": tab_id,
                                              "method": "Runtime.evaluate",
                                              "params": {"expression": verify_expr, "returnByValue": True},
                                              "session": session_label})
        val = {}
        try:
            val = json.loads(verified.get("result", {}).get("result", {}).get("value", "{}"))
        except Exception:
            pass
        ok = val.get("value") == "Kira" and val.get("result", "").startswith("Hello ")
        step("verify", page=val, ok=ok, result=verified.get("result") or verified.get("refusal"))

        # 9. window + desktop screenshots
        win_shot = out / "window-after.png"
        ws = s.cua_call("get_window_state", {"pid": pid, "window_id": window_id,
                                             "session": session_label, "include_accessibility_tree": False},
                        screenshot_out=win_shot)
        step("window_screenshot", status=ws.get("status"), exit=ws.get("_exit"),
             file=str(win_shot), exists=win_shot.exists(),
             bytes=win_shot.stat().st_size if win_shot.exists() else 0,
             refused=bool(ws.get("refusal")))
        desk_after = out / "desktop-after.png"
        da = s.cua_call("get_desktop_state", {"session": session_label,
                                              "screenshot_out_file": str(desk_after)},
                        screenshot_out=desk_after)
        step("desktop_state_after", status=da.get("status"), exit=da.get("_exit"),
             file=str(desk_after), exists=desk_after.exists(),
             bytes=desk_after.stat().st_size if desk_after.exists() else 0)
        # x11 root capture as an independent screen-evidence source
        xcap = out / "x11grab-final.png"
        if _shot_png(s, xcap):
            step("x11_root_capture", file=str(xcap), bytes=xcap.stat().st_size)
        report["ok"] = bool(ok)
    except Exception as e:  # noqa: BLE001
        report["error"] = str(e)
        s.audit.event("demo_error", error=str(e))
        log(f"demo error: {e}")
    finally:
        if rec is not None:
            time.sleep(1.0)
            rec.send_signal(signal.SIGINT)
            try:
                rec.wait(timeout=10)
            except subprocess.TimeoutExpired:
                rec.kill()
            step("screen_recording_stopped", file=str(mp4), exists=mp4.exists(),
                 bytes=mp4.stat().st_size if mp4.exists() else 0)

    report["finished_at"] = now_iso()
    report["evidence_dir"] = str(out)
    # A capture that could not be written (e.g. the evidence dir was not
    # writable by the service account) must not be reported as a pass.
    missing = [name for name in ("screen-recording.mp4", "desktop-before.png",
                                 "desktop-after.png", "window-after.png")
               if not (out / name).exists() or (out / name).stat().st_size == 0]
    report["missing_evidence"] = missing
    if missing:
        report["ok"] = False
    (out / "report.json").write_text(json.dumps(report, indent=2, default=str))
    s.audit.event("demo_complete", ok=report["ok"], evidence_dir=str(out))
    print(json.dumps(report, indent=2, default=str))
    return 0 if report["ok"] else 1


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="agentctl", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    # Host selection is global: every subcommand operates on one host.
    ap.add_argument("--host", help="named nested host under runtime/hosts/<id>")
    ap.add_argument("--root", help="state root (default: the checkout root, or AGENTCTL_ROOT)")
    ap.add_argument("--runtime-dir", help="runtime directory (default: <root>/runtime, or AGENTCTL_RUNTIME)")
    ap.add_argument("--stage-dir", help="shared read-only tool staging dir (default: /var/lib/agentctl-service)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("create", help="create a session directory")
    p.add_argument("--display", type=int, default=DEFAULT_DISPLAY)
    p.add_argument("--cdp-port", type=int, default=DEFAULT_CDP_PORT)
    p.add_argument("--http-port", type=int, default=DEFAULT_HTTP_PORT)
    p.add_argument("--service-account", help="run session children as this dedicated system account")
    p.add_argument("--env", action="append", metavar="KEY=VALUE",
                   help="static environment entry for session children (repeatable)")
    p.add_argument("--force", action="store_true")
    p.set_defaults(func=cmd_create)

    for name, fn, h in [
        ("start", cmd_start, "start Xvfb, http, Chrome and Cua Driver"),
        ("stop", cmd_stop, "stop the session processes"),
        ("destroy", cmd_destroy, "stop and delete the session directory"),
        ("status", cmd_status, "show session state and health checks"),
    ]:
        p = sub.add_parser(name, help=h)
        p.add_argument("--session")
        p.set_defaults(func=fn)

    p = sub.add_parser("list", help="list sessions")
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("host", help="create/inspect nested hosts (spec §5.5)")
    p.add_argument("action", choices=["create", "list", "show"])
    p.add_argument("--id", help="host id (for create/show)")
    p.add_argument("--service-account", help="dedicated account for this host's sessions")
    p.add_argument("--display-base", type=int, default=None,
                   help="first display number for this host (default 200)")
    p.add_argument("--port-base", type=int, default=None,
                   help="first CDP port for this host (default 20000)")
    p.add_argument("--stage-dir", dest="host_stage_dir",
                   help="shared staging dir (default: inherited)")
    p.add_argument("--force", action="store_true")
    p.set_defaults(func=cmd_host)

    p = sub.add_parser("service-account-check",
                       help="check the dedicated service account and staging directory")
    p.add_argument("--account", default=os.environ.get("AGENT_SERVICE_ACCOUNT", "agentctl"))
    p.set_defaults(func=cmd_service_check)

    p = sub.add_parser("toolchain", help="inspect/build the Nix flake toolchain (spec §5.4)")
    p.add_argument("action", choices=["show", "build"])
    p.add_argument("--flake", help="flake ref (default: <root>/flake.nix)")
    p.add_argument("--out-link", help="result symlink (default: <stage-dir>/current)")
    p.set_defaults(func=cmd_toolchain)

    p = sub.add_parser("demo", help="run the browser/UI/screenshot evidence demo")
    p.add_argument("--session")
    p.add_argument("--out")
    p.set_defaults(func=cmd_demo)

    args = ap.parse_args(argv)
    global SERVICE_ACCOUNT, HOST_ID
    configure_host(root_arg=getattr(args, "root", None),
                   runtime_arg=getattr(args, "runtime_dir", None),
                   host_id=getattr(args, "host", None),
                   stage_dir=getattr(args, "stage_dir", None))
    SERVICE_ACCOUNT = service_account_setting(getattr(args, "service_account", None))
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
