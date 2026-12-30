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
import fcntl
import grp
import hashlib
import json
import os
import pwd
import re
import secrets
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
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
PROTECTED_SESSION_FILES = {"state.json", "audit.jsonl", "audit.jsonl.lock",
                           "capability-manifest.json", "desktop-capability-manifest.json"}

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


def assert_sun_len(path: Path) -> None:
    """Unix socket paths must fit in sockaddr_un.sun_path (108 bytes incl NUL)."""
    n = len(os.fsencode(str(path)))
    if n >= 108:
        raise SystemExit(
            f"agentctl: socket path is {n} bytes, over the SUN_LEN limit of 107: {path}")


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


def direct_child_pid(pid: int, timeout: float = 5.0) -> int | None:
    """Return the first direct child of a wrapper process (bubblewrap)."""
    deadline = time.time() + timeout
    path = Path(f"/proc/{pid}/task/{pid}/children")
    while time.time() < deadline:
        try:
            kids = path.read_text().split()
        except OSError:
            kids = []
        if kids:
            try:
                return int(kids[0])
            except ValueError:
                pass
        time.sleep(0.05)
    return None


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


def netns_port_open(netpid: int, port: int) -> bool:
    nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
    code = ("import socket,sys; s=socket.socket(); s.settimeout(0.5); "
            "sys.exit(0 if s.connect_ex(('127.0.0.1',int(sys.argv[1])))==0 else 1)")
    try:
        return run([nsenter, f"--net=/proc/{netpid}/ns/net", sys.executable,
                    "-c", code, str(port)], timeout=3).returncode == 0
    except Exception:  # noqa: BLE001
        return False


def netns_http_get_json(netpid: int, url: str, timeout: float = 2.0) -> Any:
    nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
    code = ("import sys,urllib.request; "
            "print(urllib.request.urlopen(sys.argv[1], timeout=float(sys.argv[2])).read().decode())")
    r = run([nsenter, f"--net=/proc/{netpid}/ns/net", sys.executable, "-c", code,
             url, str(timeout)], timeout=timeout + 2)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip() or f"http_get_json failed ({r.returncode})")
    return json.loads(r.stdout)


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
    tc = _resolve_toolchain()
    if tc:
        for b in ("dbus-daemon", "dbus-send", "at-spi-bus-launcher"):
            if not os.access(Path(tc["bin"]) / b, os.X_OK):
                raise SystemExit(
                    f"NEEDS_ROOT: missing toolchain executable {Path(tc['bin']) / b}; "
                    "rebuild the flake toolchain with dbus and at-spi2-core")
    return uid, gid


# --------------------------------------------------------------------------
# audit log
# --------------------------------------------------------------------------
class Audit:
    """Append-only, hash-chained JSONL audit trail for a session.

    Each record carries:
      seq       1-based record number
      prev_hash sha256 of the previous record (GENESIS_HASH for seq 1)
      hash      sha256 of canonical_json(record without "hash")

    Records written before chaining was added (no seq/hash) are tolerated as a
    legacy prefix: the first chained record binds to the content hash of the
    last legacy record, and `verify_audit` reports how many legacy records
    precede the chain.  Any unchained record after the chain starts is an
    error.
    """

    def __init__(self, path: Path, mirror: Path | None = None,
                 session: str | None = None):
        self.path = path
        self.session = session
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.lock_path = path.with_name(path.name + ".lock")
        self.chains = [path]
        if mirror is not None and mirror != path:
            mirror.parent.mkdir(parents=True, exist_ok=True)
            self.chains.append(mirror)

    def event(self, event: str, actor: str | None = None, **fields: Any) -> None:
        body: dict[str, Any] = {
            "ts": now_iso(),
            "event": event,
            "action": event,
            "actor": actor or (f"agent:{SERVICE_ACCOUNT}" if SERVICE_ACCOUNT else "controller"),
            **fields,
        }
        if self.session:
            body.setdefault("session", self.session)
        # Each target (session log, host-scoped mirror) is an independent chain
        # with its own seq/prev_hash, so the same event can be recorded in both.
        for target in self.chains:
            lock_path = target.with_name(target.name + ".lock")
            with open(lock_path, "a", encoding="utf-8") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                try:
                    last, count = _last_audit_record(target)
                    if count and last is None:
                        raise SystemExit(
                            f"agentctl: audit tail is corrupt ({target}); refusing to append")
                    if last is None:
                        seq, prev = 1, GENESIS_HASH
                    elif _is_chained(last):
                        if last.get("hash") != _content_hash(last):
                            raise SystemExit(
                                f"agentctl: audit tail hash mismatch ({target}); refusing to append")
                        seq, prev = int(last["seq"]) + 1, str(last["hash"])
                    else:
                        # legacy prefix: bind the chain to the last legacy record
                        seq, prev = count + 1, _content_hash(last)
                    rec: dict[str, Any] = dict(body)
                    rec["seq"] = seq
                    rec["prev_hash"] = prev
                    rec["hash"] = _content_hash(rec)
                    with open(target, "a", encoding="utf-8") as f:
                        f.write(canonical_json(rec) + "\n")
                        f.flush()
                        os.fsync(f.fileno())
                    with contextlib.suppress(OSError):
                        os.chmod(target, 0o600)
                finally:
                    fcntl.flock(lock, fcntl.LOCK_UN)


GENESIS_HASH = "0" * 64


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"),
                      ensure_ascii=False, default=str)


def _content_hash(rec: dict[str, Any]) -> str:
    body = {k: v for k, v in rec.items() if k != "hash"}
    return hashlib.sha256(canonical_json(body).encode("utf-8")).hexdigest()


def _is_chained(rec: dict[str, Any]) -> bool:
    return all(k in rec for k in ("seq", "prev_hash", "hash"))


def _last_audit_record(path: Path) -> tuple[dict[str, Any] | None, int]:
    """Return (last record, record count) for an append-only JSONL file."""
    if not path.exists():
        return None, 0
    count = 0
    last: dict[str, Any] | None = None
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            count += 1
            try:
                last = json.loads(line)
            except json.JSONDecodeError:
                last = None
    return last, count


def verify_audit(path: Path) -> dict[str, Any]:
    """Verify an audit JSONL hash chain.  Reports the first broken record."""
    out: dict[str, Any] = {
        "path": str(path),
        "ok": True,
        "records": 0,
        "legacy_records": 0,
        "chained_records": 0,
        "first_bad_seq": None,
        "reason": None,
        "last_hash": None,
    }
    if not path.exists():
        out["ok"] = False
        out["reason"] = "audit log does not exist"
        return out
    prev = GENESIS_HASH
    chain_started = False
    seq = 0
    with open(path, "r", encoding="utf-8") as f:
        for lineno, line in enumerate(f, 1):
            line = line.strip()
            if not line:
                continue
            out["records"] += 1
            try:
                rec = json.loads(line)
            except json.JSONDecodeError as e:
                out["ok"] = False
                out["first_bad_seq"] = lineno
                out["reason"] = f"line {lineno}: invalid JSON: {e}"
                return out
            if not isinstance(rec, dict):
                out["ok"] = False
                out["first_bad_seq"] = lineno
                out["reason"] = f"line {lineno}: record is not a JSON object"
                return out
            if _is_chained(rec):
                chain_started = True
                if rec["prev_hash"] != prev:
                    out["ok"] = False
                    out["first_bad_seq"] = rec.get("seq", lineno)
                    out["reason"] = (
                        f"line {lineno}: prev_hash does not match previous record")
                    return out
                if rec["hash"] != _content_hash(rec):
                    out["ok"] = False
                    out["first_bad_seq"] = rec.get("seq", lineno)
                    out["reason"] = f"line {lineno}: hash does not match record content"
                    return out
                # seq is the 1-based position in the file, so a chain that
                # starts after a legacy prefix continues the same numbering.
                expected_seq = out["records"]
                if rec.get("seq") != expected_seq:
                    out["ok"] = False
                    out["first_bad_seq"] = rec.get("seq", lineno)
                    out["reason"] = (
                        f"line {lineno}: seq {rec.get('seq')} != expected {expected_seq}")
                    return out
                seq = rec["seq"]
                out["chained_records"] += 1
                prev = rec["hash"]
                out["last_hash"] = rec["hash"]
            else:
                if chain_started:
                    out["ok"] = False
                    out["first_bad_seq"] = lineno
                    out["reason"] = f"line {lineno}: unchained record after chain start"
                    return out
                out["legacy_records"] += 1
                prev = _content_hash(rec)
    if not chain_started:
        out["ok"] = False
        out["reason"] = "no hash-chained records"
    return out


def host_audit_path() -> Path:
    """Host-scoped, controller-owned audit chain (spec §10 target location)."""
    return RUNTIME_DIR / "audit" / "audit.jsonl"


def controller_audit() -> Audit:
    return Audit(host_audit_path())


def archive_session_audit(sid: str, path: Path) -> Path | None:
    """Preserve a session's audit log before its state dir is removed."""
    if not path.exists():
        return None
    adir = RUNTIME_DIR / "audit" / "archive"
    adir.mkdir(parents=True, exist_ok=True)
    dest = adir / f"{sid}-{int(time.time() * 1000)}.jsonl"
    shutil.copy2(path, dest)
    return dest


# --------------------------------------------------------------------------
# session state
# --------------------------------------------------------------------------
class Session:
    def __init__(self, sid: str, data: dict[str, Any]):
        self.id = sid
        self.data = data
        self.dir = SESSIONS_DIR / sid
        self.audit = Audit(self.dir / "audit.jsonl", mirror=host_audit_path(),
                           session=sid)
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
        # Keep the cookie in the account-writable home: xauth creates a lock
        # file next to it, and the session root is intentionally not writable
        # by the service account.
        return self.home / ".Xauthority"

    @property
    def cua_socket(self) -> Path:
        # Unix socket paths must stay under SUN_LEN (~108 bytes); the session
        # directory path is too long, so the socket lives in /tmp (private).
        return Path("/tmp") / f"agentctl-{self.id}.sock"

    @property
    def cua_browser_socket(self) -> Path:
        return Path("/tmp") / f"agentctl-{self.id}-browser.sock"

    @property
    def tmp_dir(self) -> Path:
        # Private, short-path temp dir: Chrome 147 aborts when TMPDIR points
        # inside the workspace, so it lives under /tmp, but not bare /tmp.
        return Path("/tmp") / f"agentctl-{self.id}-tmp"

    def ensure_tmp_dir(self) -> Path:
        d = self.tmp_dir
        d.mkdir(parents=True, exist_ok=True)
        os.chmod(d, 0o700)
        if self.service_account:
            uid, gid = self.service_creds()  # type: ignore[misc]
            os.chown(d, uid, gid)
        return d

    @property
    def cgroup_path(self) -> Path | None:
        rec = self.data.get("cgroup") or {}
        if rec.get("enabled") and rec.get("path"):
            p = Path(rec["path"])
            if p.is_dir():
                return p
        return None

    def add_to_cgroup(self, pid: int) -> bool:
        cg = self.cgroup_path
        if cg is None:
            return False
        try:
            (cg / "cgroup.procs").write_text(str(pid))
            return True
        except OSError as e:
            log(f"warning: could not add pid {pid} to cgroup {cg}: {e}")
            return False

    @property
    def dbus_socket(self) -> Path:
        return Path("/tmp") / f"agentctl-{self.id}-dbus.sock"

    @property
    def dbus_pid_file(self) -> Path:
        return self.logs_dir / "dbus.pid"

    @property
    def atspi_pid_file(self) -> Path:
        return self.logs_dir / "atspi.pid"

    @property
    def cua_pid_file(self) -> Path:
        # The session root is controller-owned; the daemon's pid file lives
        # in the account-owned logs directory.
        return self.logs_dir / "cua.pid"

    @property
    def cua_browser_pid_file(self) -> Path:
        return self.logs_dir / "cua-browser.pid"

    @property
    def manifest_path(self) -> Path:
        return self.dir / "capability-manifest.json"

    @property
    def desktop_manifest_path(self) -> Path:
        return self.dir / "desktop-capability-manifest.json"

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
        # Controller state is never handed to the session account: the agent
        # must not be able to rewrite its own state or audit chain (T9).
        os.chmod(tmp, 0o600)
        tmp.replace(self.state_path)

    def ensure_dir(self, path: Path, mode: int = 0o700) -> None:
        """Create a session directory; service-account sessions are owned by it."""
        path.mkdir(parents=True, exist_ok=True)
        self.chown_tree(path, mode)

    def chown_tree(self, path: Path, mode: int | None = None) -> None:
        if not self.service_account or not path.exists():
            return
        uid, gid = self.service_creds()  # type: ignore[misc]
        # The session root stays controller-owned (0755) so the account can
        # traverse it but cannot unlink state.json/audit.jsonl; only the
        # writable subdirectories are handed to the account.
        if path != self.dir:
            os.chown(path, uid, gid)
            if mode is not None:
                os.chmod(path, mode)
        if path.is_dir():
            for root, dirs, files in os.walk(path):
                for name in dirs:
                    os.chown(Path(root) / name, uid, gid)
                for name in files:
                    if name in PROTECTED_SESSION_FILES:
                        continue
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
        e["XDG_CONFIG_HOME"] = str(self.home / ".config")
        e["XDG_CACHE_HOME"] = str(self.home / ".cache")
        e["XDG_DATA_HOME"] = str(self.home / ".local" / "share")
        e["XDG_STATE_HOME"] = str(self.home / ".local" / "state")
        e["XDG_RUNTIME_DIR"] = str(self.home / ".runtime")
        # A private session bus per session; the host bus is never inherited.
        e["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={self.dbus_socket}"
        # Chrome 147 aborts with TMPDIR pointing inside the workspace (verified:
        # /tmp works, workspace tmp dir -> Trace/breakpoint trap).  Use a
        # per-session private temp dir under /tmp, not bare shared /tmp.
        e["TMPDIR"] = str(self.tmp_dir)
        e["CUA_DRIVER_TELEMETRY"] = "0"
        # A private AT-SPI bus (started below) provides semantic element tokens;
        # without the toolchain's at-spi2-core the session falls back to pixels.
        e["NO_AT_BRIDGE"] = "0" if self.data.get("atspi") else "1"
        # Chrome 147 does not publish web-content controls to AT-SPI in a
        # minimal service environment unless a Qt accessibility client is
        # advertised.  Verified: without this the bounded demo sees only
        # browser chrome; with it the page controls are present.
        e["QT_ACCESSIBILITY"] = "1" if self.data.get("atspi") else "0"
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

    def _bwrap_args(self, unshare_user: bool = True) -> list[str]:
        """Mount a minimal root for session children (bubblewrap).

        Only the immutable toolchain, basic OS directories, the session's own
        directory and explicitly granted paths are visible.  `/tmp` is shared
        because the controller's Unix sockets (X11, dbus, CUA) live there; the
        per-session temp dir is still selected with TMPDIR.
        """
        # Keep the host PID namespace: the CUA manifests and window discovery
        # identify Chrome by its real PID.  The mount/user/ipc/uts namespaces
        # still isolate the filesystem and IPC.
        args = ["--unshare-ipc", "--unshare-uts", "--unshare-cgroup-try"]
        if unshare_user:
            args.insert(0, "--unshare-user")
        for d in ("/usr", "/bin", "/sbin", "/lib", "/lib64", "/etc",
                  "/nix", "/opt", "/var", "/var/lib", "/sys"):
            args += ["--dir", d]
        for p in ("/usr", "/bin", "/sbin", "/lib", "/lib64", "/etc",
                  "/nix", "/opt/agent-native-os", "/var/lib/agentctl-service",
                  "/sys"):
            if Path(p).exists():
                args += ["--ro-bind", p, p]
        args += ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/dev/shm"]
        for d in ("/var", "/var/lib", "/var/lib/agent-native-os",
                  "/var/lib/agent-native-os/runtime",
                  "/var/lib/agent-native-os/runtime/sessions", "/tmp"):
            args += ["--dir", d]
        args += ["--bind", str(self.dir), str(self.dir)]
        # X11/dbus/CUA sockets are host /tmp paths; keep them reachable.
        args += ["--bind", "/tmp", "/tmp"]

        def add_parent_dirs(path: str) -> None:
            parts = [p for p in path.split("/") if p]
            cur = ""
            for part in parts[:-1]:
                cur += "/" + part
                args.extend(["--dir", cur])

        if EVIDENCE_DIR.exists():
            add_parent_dirs(str(EVIDENCE_DIR))
            args += ["--bind", str(EVIDENCE_DIR), str(EVIDENCE_DIR)]
        for g in self.data.get("fs_grants") or []:
            path = g.get("path")
            mode = g.get("mode", "ro")
            if not isinstance(path, str) or not path.startswith("/"):
                continue
            add_parent_dirs(path)
            args += ["--ro-bind" if mode == "ro" else "--bind", path, path]
        for path in self.data.get("device_grants") or []:
            if isinstance(path, str) and path.startswith("/"):
                add_parent_dirs(path)
                args += ["--dev-bind", path, path]
        return args

    def child_cmd(self, cmd: list[str]) -> list[str]:
        """Wrap a child command with setpriv/sandbox when configured."""
        prefix: list[str] = []
        netpid = self.data.get("pids", {}).get("netns")
        if self.data.get("network_mode") == "isolated" and netpid:
            nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
            prefix = [nsenter, f"--net=/proc/{netpid}/ns/net"]
        creds = self.service_creds()
        if self.data.get("sandbox"):
            bwrap = self.tool("bwrap", Path("/usr/bin/bwrap"))
            # With a service account the controller is root: bubblewrap sets up
            # the private mounts as root and the command drops to the account
            # inside.  Keeping the host user namespace shared is important:
            # CUA must read /proc/<chrome>/root, which is denied across user
            # namespaces.  Without a service account, run bwrap unprivileged.
            args = self._bwrap_args(unshare_user=not creds)
            inner: list[str] = []
            if creds:
                uid, gid = creds
                inner = ["setpriv", f"--reuid={uid}", f"--regid={gid}",
                         "--clear-groups", "--no-new-privs"]
            return [*prefix, bwrap, *args, "--", *inner, *cmd]
        if creds:
            uid, gid = creds
            prefix = [*prefix, "setpriv", f"--reuid={uid}", f"--regid={gid}",
                      "--clear-groups", "--no-new-privs"]
        return [*prefix, *cmd]

    def netns_pid(self) -> int | None:
        netpid = self.data.get("pids", {}).get("netns")
        if (self.data.get("network_mode") == "isolated" and netpid
                and pid_alive(netpid)):
            return int(netpid)
        return None

    def port_open(self, port: int) -> bool:
        netpid = self.netns_pid()
        return netns_port_open(netpid, port) if netpid else tcp_port_open("127.0.0.1", port)

    def http_json(self, url: str, timeout: float = 2.0) -> Any:
        netpid = self.netns_pid()
        return netns_http_get_json(netpid, url, timeout) if netpid else http_get_json(url, timeout)

    def child_python(self) -> str:
        if self.service_account:
            tc = self.toolchain()
            if tc:
                cand = Path(tc["bin"]) / "python3"
                if cand.exists():
                    return str(cand)
            return str(STAGE_BIN / "python3")
        return sys.executable

    def tool(self, name: str, fallback: Path) -> str:
        tc = self.toolchain()
        if tc:
            cand = Path(tc["bin"]) / name
            if cand.exists():
                return str(cand)
        if self.service_account:
            return str(STAGE_BIN / name)
        return str(fallback)

    def cua(self, *args: str, timeout: float = 60.0,
            socket_path: Path | None = None) -> subprocess.CompletedProcess:
        """Invoke cua-driver against this session's private daemon socket."""
        cmd = self.child_cmd([self.tool("cua-driver", CUA_BIN), *args])
        return run(cmd + ["--socket", str(socket_path or self.cua_socket)],
                   env=self.env(), timeout=timeout)

    def cua_call(self, tool: str, args: dict[str, Any], timeout: float = 60.0,
                 screenshot_out: Path | None = None,
                 socket_path: Path | None = None) -> dict[str, Any]:
        if tool not in ALLOWED_TOOLS:
            refusal = {"code": "tool_not_allowlisted",
                       "message": f"tool '{tool}' is not in the controller allowlist"}
            self.audit.event("cua_tool_refused", tool=tool, reason=refusal["message"])
            return {"refusal": refusal, "status": "refused", "refused": True, "_exit": 1}
        if self.data.get("cua_mode") == "bounded" and socket_path is None:
            socket_path = (self.cua_browser_socket if tool in BROWSER_TOOLS
                           else self.cua_socket)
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
            if (p.returncode != 0 and not res.get("refusal")
                    and ("Permission denied" in p.stderr
                         or "outside the capability manifest" in p.stderr)):
                res["refusal"] = {"message": p.stderr.strip()}
                res["refused"] = True
        self.audit.event("cua_call", tool=tool, args=args, exit=p.returncode,
                         socket=str(sock), refused=bool(res.get("refusal")), status=res.get("status"))
        return res


# --------------------------------------------------------------------------
# manifest
# --------------------------------------------------------------------------
def build_browser_manifest(origin: str, pid: int, window_id: int) -> dict[str, Any]:
    """v3 origin-scoped browser runtime manifest.

    The window/pid are named explicitly: a bounded daemon refuses resources
    that are outside the manifest, and an empty list is not a wildcard.
    """
    return {
        "version": 3,
        "expires_after": "4h",
        "idle_timeout": "15m",
        "resources": {
            "desktop": {"applications": [pid],
                        "windows": [{"pid": pid, "window_id": window_id}],
                        "display": False},
            "browser": {"profiles": [{"kind": "existing_profile"}], "origins": [origin]},
        },
        "allow": {"tools": list(BROWSER_TOOLS)},
    }


def build_desktop_manifest(pid: int, window_id: int) -> dict[str, Any]:
    """v3 desktop-only runtime manifest (no browser tools, no origins)."""
    return {
        "version": 3,
        "expires_after": "4h",
        "idle_timeout": "15m",
        "resources": {
            "desktop": {"applications": [pid],
                        "windows": [{"pid": pid, "window_id": window_id}],
                        "display": True},
        },
        "allow": {"tools": list(DESKTOP_TOOLS)},
    }


def find_window_id(s: Session, pid: int, timeout: float = 10.0) -> int | None:
    """Resolve the X window id for a process via _NET_CLIENT_LIST + _NET_WM_PID."""
    xprop = s.tool("xprop", Path(shutil.which("xprop") or "xprop"))

    def probe() -> int | None:
        r = run(s.child_cmd([xprop, "-display", s.display, "-root", "_NET_CLIENT_LIST"]),
                env=s.env(), cwd=str(s.dir), timeout=5)
        for hx in re.findall(r"0x[0-9a-fA-F]+", r.stdout):
            p = run(s.child_cmd([xprop, "-display", s.display, "-id", hx, "_NET_WM_PID"]),
                    env=s.env(), cwd=str(s.dir), timeout=5)
            m = re.search(r"_NET_WM_PID\(CARDINAL\)\s*=\s*(\d+)", p.stdout)
            if m and int(m.group(1)) == pid:
                return int(hx, 16)
        return None

    deadline = time.time() + timeout
    while time.time() < deadline:
        wid = probe()
        if wid is not None:
            return wid
        time.sleep(0.25)
    return None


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


def _load_sandbox_policy(args: argparse.Namespace) -> dict[str, Any] | None:
    """Load the normalised sandbox policy (sandbox/config.py) for a session.

    One standard for every backend: the same document (kind, tier, mounts,
    network, resources) is what `agentctl` records and what the qemu and
    unkernel backends consume.  A display session gets the display defaults
    with the CLI overrides applied on top.
    """
    import importlib.util

    cfg_path = getattr(args, "sandbox_config", None)
    # A nested host is a state root, not a checkout: the shared schema lives
    # in the checkout that carries tools/ and www/ (same rule as those).
    mod_path = ROOT / "sandbox" / "config.py"
    if not mod_path.exists():
        mod_path = _CHECKOUT / "sandbox" / "config.py"
    if cfg_path and not mod_path.exists():
        raise SystemExit("agentctl: --sandbox-config needs sandbox/config.py in the checkout")
    if not mod_path.exists():
        return None
    spec = importlib.util.spec_from_file_location("agent_sandbox_config", mod_path)
    mod = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    sys.modules[spec.name] = mod   # dataclasses resolves annotations via sys.modules
    spec.loader.exec_module(mod)
    try:
        host_policy = host_network_policy()
        if cfg_path:
            cfg = mod.SandboxConfig.from_file(cfg_path)
            # a host-level policy is a ceiling: an isolated host cannot be
            # widened by a session config; a host may narrow a session.
            if host_policy == "isolated":
                cfg.network.mode = "isolated"
        else:
            cfg = mod.defaults_for("display")
            # cmd_create already resolved the effective mode (host ceiling +
            # --network); keep the policy record consistent with it.
            resolved = getattr(args, "resolved_network", None) or host_policy
            cfg.network.mode = "egress" if (
                getattr(args, "resolved_host_policy", None) == "egress"
                and resolved == "isolated") else resolved
            if getattr(args, "fs_grant", None):
                cfg.mounts = [
                    mod.Mount(host=g["path"], guest=g["path"], mode=g["mode"])
                    for g in ({"path": p.split(":", 1)[1], "mode": p.split(":", 1)[0]}
                              for p in args.fs_grant)
                ]
            cfg.validate()
    except Exception as e:  # noqa: BLE001
        raise SystemExit(f"agentctl: invalid sandbox policy: {e}")
    return cfg.to_dict()


def cmd_create(args: argparse.Namespace) -> int:
    display = args.display
    sid = f"session-{display}"
    service_account = service_account_setting(getattr(args, "service_account", None))
    # Default from the per-host policy (isolated unless the host opened up);
    # an explicit --network can only narrow, never widen an isolated host.
    host_policy = host_network_policy()
    # Effective session netns mode: an egress-policy host still runs sessions
    # in a loopback-only netns (the control layer filters egress there);
    # only an explicit host-policy host gets host networking by default.
    default_mode = "isolated" if host_policy in ("isolated", "egress") else "host"
    network_mode = getattr(args, "network", None) or default_mode
    if host_policy == "isolated":
        network_mode = "isolated"   # host ceiling: cannot be widened
    if network_mode not in ("host", "isolated"):
        raise SystemExit("agentctl: --network must be host or isolated")
    setattr(args, "resolved_network", network_mode)
    setattr(args, "resolved_host_policy", host_policy)
    if network_mode == "isolated":
        missing = [b for b in ("unshare", "nsenter", "ip") if not shutil.which(b)]
        if missing:
            raise SystemExit(
                "agentctl: --network isolated requires the host isolation tools: "
                + ", ".join(missing))
    fs_grants: list[dict[str, str]] = []
    for item in getattr(args, "fs_grant", None) or []:
        if ":" not in item:
            raise SystemExit(f"agentctl: --fs-grant expects ro:/abs or rw:/abs, got {item!r}")
        mode, path = item.split(":", 1)
        if mode not in ("ro", "rw") or not path.startswith("/"):
            raise SystemExit(f"agentctl: --fs-grant expects ro:/abs or rw:/abs, got {item!r}")
        fs_grants.append({"mode": mode, "path": os.path.normpath(path)})
    device_grants = [os.path.normpath(p) for p in (getattr(args, "device_grant", None) or [])]
    if any(not p.startswith("/") for p in device_grants):
        raise SystemExit("agentctl: --device-grant expects an absolute path")
    sandbox = bool(getattr(args, "sandbox", False))
    if sandbox:
        tc = _resolve_toolchain()
        bwrap = (Path(tc["bin"]) / "bwrap") if tc else None
        if bwrap is None or not bwrap.exists():
            raise SystemExit(
                "agentctl: --sandbox requires the toolchain bubblewrap binary "
                "(rebuild with scripts/provision-service-account.sh --apply)")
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
        archived = archive_session_audit(sid, sdir / "audit.jsonl")
        controller_audit().event("session_replaced", session=sid,
                                 archived_audit=str(archived) if archived else None)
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
        "network_mode": network_mode,
        "fail_closed": bool(getattr(args, "fail_closed", False)),
        "sandbox": sandbox,
        "fs_grants": fs_grants,
        "device_grants": device_grants,
    }
    policy = _load_sandbox_policy(args)
    if policy is not None:
        data["sandbox_policy"] = policy
        # The policy's mounts are the sandbox-visible workspace paths: fold
        # them into fs_grants (deduplicated) so the bwrap sandbox shows them
        # without a second CLI flag.
        have = {(g["mode"], g["path"]) for g in fs_grants}
        for m in policy.get("mounts") or []:
            key = (m["mode"], m["guest"])
            if key not in have and m["guest"].startswith("/"):
                fs_grants.append({"mode": m["mode"], "path": m["guest"]})
                have.add(key)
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
    assert_sun_len(s.cua_socket)
    assert_sun_len(s.cua_browser_socket)
    try:
        if service_account:
            # Session root is controller-owned and traversable, never writable
            # by the account: state.json/audit.jsonl stay out of its reach.
            sdir.mkdir(parents=True, exist_ok=True)
            os.chmod(sdir, 0o755)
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
        s.ensure_tmp_dir()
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
           cwd: Path = ROOT, cgroup: Path | None = None) -> subprocess.Popen:
    logfile.parent.mkdir(parents=True, exist_ok=True)
    f = open(logfile, "ab")
    try:
        p = subprocess.Popen(cmd, env=env, stdout=f, stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL, start_new_session=True, cwd=str(cwd))
    finally:
        f.close()
    # A bubblewrap wrapper is a separate process from the command it runs.
    # Record the real child PID so status/UID checks, window discovery and the
    # CUA manifests refer to the session process, not to the wrapper.
    if any(Path(part).name == "bwrap" for part in cmd):
        child = direct_child_pid(p.pid, timeout=3)
        if child:
            p.pid = child
    if cgroup is not None:
        try:
            (cgroup / "cgroup.procs").write_text(str(p.pid))
        except OSError as e:
            log(f"warning: could not add pid {p.pid} to cgroup {cgroup}: {e}")
    return p


def ensure_cgroup(s: Session) -> dict[str, Any]:
    """Create a delegated cgroup v2 child and apply pids/memory/cpu limits.

    The controller process usually lives in a leaf scope with processes, so the
    walk starts at its parent (a delegated slice such as app.slice). Limits are
    best-effort: a missing controller or unwritable ancestor degrades to a
    recorded `cgroup.enabled=false` instead of breaking the session.
    """
    rec = s.data.get("cgroup") or {}
    if rec.get("enabled") and rec.get("path") and Path(rec["path"]).is_dir():
        return rec
    try:
        rel = Path("/proc/self/cgroup").read_text().strip().split("0::", 1)[1]
        cur = Path("/sys/fs/cgroup") / rel.lstrip("/")
    except Exception as e:  # noqa: BLE001
        rec = {"enabled": False, "reason": f"cannot read /proc/self/cgroup: {e}"}
        s.data["cgroup"] = rec
        s.save()
        s.audit.event("cgroup_unavailable", reason=rec["reason"])
        return rec
    pol = s.data.get("sandbox_policy") or {}
    res = pol.get("resources") or {}
    quota = int(res.get("cpus", 2)) * 100000
    defaults = {
        "pids.max": os.environ.get("AGENTCTL_CGROUP_PIDS_MAX", str(res.get("pids", 1024))),
        "memory.max": os.environ.get("AGENTCTL_CGROUP_MEMORY_MAX", f"{res.get('memory_mb', 4096)}M"),
        "cpu.max": os.environ.get("AGENTCTL_CGROUP_CPU_MAX", f"{quota} 100000"),
    }
    root = Path("/sys/fs/cgroup")
    parent = cur.parent
    tried: list[str] = []
    while True:
        child = parent / f"agentctl-{s.id}"
        try:
            child.mkdir(exist_ok=True)
        except OSError as e:
            tried.append(f"{parent}: {e}")
            if parent == root:
                break
            parent = parent.parent
            continue
        # Ask the parent to expose the controllers we need (ignored if already
        # enabled or if the parent cannot change its subtree_control).
        with contextlib.suppress(OSError):
            current = (parent / "cgroup.subtree_control").read_text().split()
            needed = [c for c in ("cpu", "memory", "pids") if c not in current]
            if needed:
                (parent / "cgroup.subtree_control").write_text(
                    " ".join(f"+{c}" for c in needed))
        controllers: list[str] = []
        with contextlib.suppress(OSError):
            controllers = (child / "cgroup.controllers").read_text().split()
        limits: dict[str, Any] = {}
        for fname, value in defaults.items():
            controller = fname.split(".")[0]
            if controller not in controllers:
                limits[fname] = {"value": value, "applied": False,
                                 "error": "controller not delegated"}
                continue
            try:
                (child / fname).write_text(value)
                limits[fname] = {"value": value, "applied": True}
            except OSError as e:
                limits[fname] = {"value": value, "applied": False, "error": str(e)}
        rec = {"enabled": True, "path": str(child), "parent": str(parent),
               "controllers": controllers, "limits": limits}
        s.data["cgroup"] = rec
        s.save()
        s.audit.event("cgroup_created", path=str(child), parent=str(parent),
                      controllers=controllers, limits=limits)
        log(f"cgroup {child} controllers={','.join(controllers) or 'none'} "
            f"limits={ {k: v['applied'] for k, v in limits.items()} }")
        return rec
    rec = {"enabled": False, "reason": "no writable delegated cgroup ancestor",
           "tried": tried}
    s.data["cgroup"] = rec
    s.save()
    s.audit.event("cgroup_unavailable", reason=rec["reason"], tried=tried)
    log(f"warning: cgroup limits unavailable: {rec['reason']}")
    return rec


def host_network_policy() -> str:
    """Per-host egress policy (agentctl host --network-policy), default isolated.

    A nested host records its policy in <hosts>/<id>/state.json; the outer
    host has no state file and defaults to isolated (loopback only), so the
    control layer always isolates unless a host was explicitly opened up.
    """
    hid = HOST_ID or None
    if not hid:
        return "isolated"
    # --host <id> sets ROOT to <root>/hosts/<id>; the host's own state.json
    # sits directly there, while the registry view uses HOSTS_DIR.
    sp = ROOT / "state.json"
    if not sp.exists():
        sp = HOSTS_DIR / hid / "state.json"
    try:
        return json.loads(sp.read_text()).get("network_policy") or "isolated"
    except Exception:  # noqa: BLE001
        return "isolated"


def _sandbox_config_module():
    """Load sandbox/config.py from the checkout (same rule as tools/www)."""
    import importlib.util

    mod_path = ROOT / "sandbox" / "config.py"
    if not mod_path.exists():
        mod_path = _CHECKOUT / "sandbox" / "config.py"
    if not mod_path.exists():
        return None
    if "agent_sandbox_config" in sys.modules:
        return sys.modules["agent_sandbox_config"]
    spec = importlib.util.spec_from_file_location("agent_sandbox_config", mod_path)
    mod = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


def apply_egress_policy(s: Session) -> dict[str, Any]:
    """Apply the session's egress policy inside its network namespace.

    The control layer owns egress: the session netns is created by start_netns
    with only loopback, and here an nftables `inet agentos_egress` output chain
    is loaded with policy drop (plus the allow[] destinations for
    network.mode == egress).  A host-mode session is deliberately unfiltered
    and returns without touching the host firewall.
    """
    pol = (s.data.get("sandbox_policy") or {}).get("network") or {}
    mode = pol.get("mode", s.data.get("network_mode", "host"))
    if mode == "host":
        return {"applied": False, "reason": "host network mode is unfiltered"}
    netpid = s.data.get("pids", {}).get("netns")
    if not netpid or not Path(f"/proc/{netpid}/ns/net").exists():
        return {"applied": False, "reason": "no session network namespace"}
    nft = shutil.which("nft") or "/usr/sbin/nft"
    nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
    if not Path(nft).exists() or not Path(nsenter).exists():
        raise SystemExit("agentctl: egress policy requires nft and nsenter")
    mod = _sandbox_config_module()
    script: str
    if mod is not None:
        cfg = mod.SandboxConfig(kind="display", tier="same-uid",
                                network=mod.Network(mode=mode,
                                                    allow=list(pol.get("allow") or [])))
        cfg.validate()
        script = mod.egress_nft_script(cfg)
    else:
        lines = ['type filter hook output priority 0; policy drop',
                 'oif "lo" accept',
                 'ip daddr 127.0.0.0/8 accept',
                 'ip6 daddr ::1/128 accept']
        if mode == "egress":
            for entry in pol.get("allow") or []:
                lines.append(f"ip daddr {entry} accept")
        script = ("table inet agentos_egress {\n  chain out {\n" +
                  "\n".join(f"    {r}" for r in lines) + "\n  }\n}\n")
    p = subprocess.run([nsenter, f"--net=/proc/{netpid}/ns/net", nft, "-f", "-"],
                       input=script, text=True, capture_output=True, timeout=10)
    rec = {"applied": p.returncode == 0, "mode": mode, "returncode": p.returncode,
           "stderr": p.stderr.strip()}
    s.data["egress_policy"] = rec
    s.save()
    s.audit.event("egress_policy", **rec)
    if p.returncode != 0:
        log(f"warning: egress policy not applied: {p.stderr.strip()}")
    return rec


def start_netns(s: Session) -> int | None:
    """Give an isolated session its own network namespace (loopback only).

    The holder process stays in the namespace for the lifetime of the session;
    every session child is launched through `nsenter --net=/proc/<pid>/ns/net`.
    This is a real kernel network boundary: without a `network: host` grant a
    session cannot reach the human's LAN or the internet, only its own loopback
    (which carries the session's private HTTP test server and CDP port).
    """
    if s.data.get("network_mode") != "isolated":
        return None
    old = s.data.get("pids", {}).get("netns")
    if pid_alive(old) and Path(f"/proc/{old}/ns/net").exists():
        return int(old)  # type: ignore[arg-type]
    unshare = shutil.which("unshare") or "/usr/bin/unshare"
    nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
    ip = shutil.which("ip") or "/usr/sbin/ip"
    sleep = shutil.which("sleep") or "/bin/sleep"
    for label, p in (("unshare", unshare), ("nsenter", nsenter),
                     ("ip", ip), ("sleep", sleep)):
        if not Path(p).exists():
            raise SystemExit(
                f"agentctl: --network isolated requires {label} ({p}); "
                "install util-linux and iproute2")
    p = _spawn([unshare, "--net", "--", sleep, "infinity"],
               env={"PATH": "/usr/bin:/bin", "LANG": os.environ.get("LANG", "C.UTF-8")},
               logfile=s.logs_dir / "netns.log", cwd=s.dir, cgroup=s.cgroup_path)
    ns_path = Path(f"/proc/{p.pid}/ns/net")
    if not wait_for(lambda: ns_path.exists(), timeout=10, what="network namespace"):
        _terminate_group(p.pid, "netns")
        raise SystemExit("agentctl: network namespace holder failed to start")
    r = run([nsenter, f"--net={ns_path}", ip, "link", "set", "lo", "up"],
            timeout=10)
    if r.returncode != 0:
        _terminate_group(p.pid, "netns")
        raise SystemExit(
            f"agentctl: could not bring up loopback in the session netns: "
            f"{r.stderr.strip() or r.stdout.strip()}")
    s.data.setdefault("pids", {})["netns"] = p.pid
    s.save()
    s.audit.event("network_isolated", pid=p.pid, namespace=str(ns_path),
                  mode="isolated", loopback=True)
    log(f"network namespace pid={p.pid} (loopback only; no host network)")
    return p.pid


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
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "xvfb.log", cwd=s.dir,
               cgroup=s.cgroup_path)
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
    wm_override = os.environ.get("AGENTCTL_WM")
    if wm_override is not None:
        wm = wm_override
    else:
        wm = s.tool("xfwm4", Path(shutil.which("xfwm4") or ""))
    if not wm or not (Path(wm).is_file() and os.access(wm, os.X_OK)):
        raise SystemExit(
            "agentctl: xfwm4 is required for EWMH focus and foreground input; "
            "install it in the toolchain (flake.nix) or PATH")
    p = _spawn(s.child_cmd([wm, "--compositor=off", f"--display={s.display}"]), s.env(),
               s.logs_dir / "wm.log", cwd=s.dir, cgroup=s.cgroup_path)
    xprop = s.tool("xprop", Path(shutil.which("xprop") or "xprop"))
    ok = wait_for(lambda: "ACTIVE_WINDOW" in run(
        s.child_cmd([xprop, "-display", s.display, "-root", "_NET_ACTIVE_WINDOW"]),
        env=s.env(), cwd=str(s.dir)).stdout, timeout=10)
    if not ok:
        raise SystemExit(
            "agentctl: window manager did not expose _NET_ACTIVE_WINDOW; "
            "foreground input would be refused")
    s.data["pids"]["wm"] = p.pid
    s.save()
    s.audit.event("wm_started", pid=p.pid, wm=wm, display=s.display)
    log(f"window manager (xfwm4) pid={p.pid} on {s.display}")
    return p.pid


def start_http(s: Session) -> int:
    cmd = [s.child_python(), "-m", "http.server", str(s.data["http_port"]),
           "--bind", "127.0.0.1", "--directory", str(WWW_DIR)]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "http.log", cwd=s.dir,
               cgroup=s.cgroup_path)
    ok = wait_for(lambda: s.port_open(s.data["http_port"]), timeout=10)
    if not ok:
        raise SystemExit("agentctl: http server failed to start (see logs/http.log)")
    s.data["pids"]["http"] = p.pid
    s.save()
    s.audit.event("http_started", pid=p.pid, port=s.data["http_port"], root=str(WWW_DIR))
    log(f"test http server on 127.0.0.1:{s.data['http_port']} pid={p.pid}")
    return p.pid


def start_dbus(s: Session) -> int:
    """Start a private D-Bus session bus for this session."""
    sock = s.dbus_socket
    for f in (sock, sock.with_name(sock.name + ".lock")):
        if f.exists():
            with contextlib.suppress(OSError):
                f.unlink()
    dbus_daemon = s.tool("dbus-daemon", Path(shutil.which("dbus-daemon") or "dbus-daemon"))
    # The Nix dbus-daemon compiles in /etc/dbus-1/session.conf, which this host
    # does not have; point it at the config shipped next to the binary.
    cfg = None
    for cand in (Path(dbus_daemon).resolve().parent.parent / "share/dbus-1/session.conf",
                 Path("/usr/share/dbus-1/session.conf"),
                 Path("/etc/dbus-1/session.conf")):
        if cand.exists():
            cfg = str(cand)
            break
    cmd = [dbus_daemon, "--address", f"unix:path={sock}", "--nofork", "--nopidfile"]
    if cfg:
        cmd.insert(1, f"--config-file={cfg}")
    else:
        cmd.insert(1, "--session")
    full_cmd = s.child_cmd(cmd)
    logfile = s.logs_dir / "dbus.log"
    try:
        logfile.write_text(f"dbus command: {full_cmd!r}\n", encoding="utf-8")
    except OSError:
        pass
    p = _spawn(full_cmd, s.env(), logfile, cwd=s.dir,
               cgroup=s.cgroup_path)
    if not wait_for(lambda: sock.exists(), timeout=10):
        detail = ""
        try:
            detail = (s.logs_dir / "dbus.log").read_text(
                encoding="utf-8", errors="replace")[-2000:].strip()
        except OSError:
            pass
        msg = "agentctl: private dbus-daemon failed to start (see logs/dbus.log)"
        if detail:
            msg += "\n" + detail
        raise SystemExit(msg)
    s.data["pids"]["dbus"] = p.pid
    s.save()
    s.audit.event("dbus_started", pid=p.pid, socket=str(sock))
    log(f"private session bus pid={p.pid} socket={sock}")
    return p.pid


def start_atspi(s: Session) -> int:
    """Start the AT-SPI bus launcher on the session's private D-Bus."""
    launcher = s.tool("at-spi-bus-launcher",
                      Path(shutil.which("at-spi-bus-launcher") or ""))
    if not launcher or not (Path(launcher).is_file() and os.access(launcher, os.X_OK)):
        s.data["atspi"] = False
        s.save()
        s.audit.event("atspi_unavailable", reason="at-spi-bus-launcher not found")
        log("warning: at-spi-bus-launcher not found; semantic tree disabled "
            "(add at-spi2-core to the toolchain and rebuild)")
        return 0
    p = _spawn(s.child_cmd([launcher, "--launch-immediately"]), s.env(),
               s.logs_dir / "atspi.log", cwd=s.dir, cgroup=s.cgroup_path)
    dbus_send = s.tool("dbus-send", Path(shutil.which("dbus-send") or "dbus-send"))

    def bus_ready() -> bool:
        r = run(s.child_cmd([
            dbus_send, "--session", "--dest=org.freedesktop.DBus",
            "--type=method_call", "--print-reply", "/org/freedesktop/DBus",
            "org.freedesktop.DBus.NameHasOwner", "string:org.a11y.Bus"]),
            env=s.env(), cwd=str(s.dir), timeout=5)
        return "boolean true" in r.stdout.lower()

    if not wait_for(bus_ready, timeout=15):
        _terminate_group(p.pid, "atspi")
        s.data["atspi"] = False
        s.save()
        s.audit.event("atspi_unavailable",
                      reason="AT-SPI bus did not register on the private session bus")
        log("warning: AT-SPI bus did not register; semantic tree disabled "
            "(see logs/atspi.log)")
        return 0
    s.data["pids"]["atspi"] = p.pid
    s.data["atspi"] = True
    s.save()
    s.audit.event("atspi_started", pid=p.pid, launcher=launcher)
    log(f"AT-SPI bus launcher pid={p.pid}")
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
        # The demo reads page controls from the AT-SPI tree; without this flag
        # Chromium does not expose web contents in a private session bus.
        "--force-renderer-accessibility",
        "--password-store=basic",
        "--no-first-run",
        "--no-default-browser-check",
        f"--user-data-dir={profile}",
        f"--remote-debugging-port={s.data['cdp_port']}",
        "--remote-debugging-address=127.0.0.1",
        # Start on the session's own loopback test page so an origin-scoped
        # bounded browser manifest has a live origin inside its allowlist.
        f"http://127.0.0.1:{s.data['http_port']}/index.html",
    ]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "chrome.log", cwd=s.dir,
               cgroup=s.cgroup_path)
    ok = wait_for(lambda: s.port_open(s.data["cdp_port"]), timeout=25)
    if not ok:
        raise SystemExit("agentctl: Chrome CDP port did not open (see logs/chrome.log)")
    # verify the CDP endpoint responds
    try:
        ver = s.http_json(f"http://127.0.0.1:{s.data['cdp_port']}/json/version")
    except Exception as e:  # noqa: BLE001
        raise SystemExit(f"agentctl: CDP endpoint not answering: {e}")
    s.data["pids"]["chrome"] = p.pid
    s.data["chrome_version"] = ver.get("Browser")
    s.save()
    s.audit.event("chrome_started", pid=p.pid, user_data_dir=str(profile),
                  cdp_port=s.data["cdp_port"], version=ver.get("Browser"))
    log(f"Chrome started pid={p.pid} cdp=127.0.0.1:{s.data['cdp_port']} ({ver.get('Browser')})")
    return p.pid


def _start_bounded_daemon(s: Session, kind: str, sock: Path, pid_file: Path,
                          manifest: Path, log_name: str) -> subprocess.Popen:
    cmd = [
        s.tool("cua-driver", CUA_BIN), "serve",
        "--socket", str(sock),
        "--pid-file", str(pid_file),
        "--permission-mode", "bounded",
        "--capability-manifest", str(manifest),
        "--approve-capability-manifest",
    ]
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / f"{log_name}.log", cwd=s.dir,
               cgroup=s.cgroup_path)
    if not wait_for(lambda: sock.exists(), timeout=15):
        tail = ""
        log_path = s.logs_dir / f"{log_name}.log"
        if log_path.exists():
            tail = log_path.read_text(errors="replace")[-600:]
        _terminate_group(p.pid, kind)
        raise RuntimeError(f"{kind} bounded daemon failed: {tail.strip()}")
    return p


def start_cua(s: Session) -> int:
    """Start the Cua Driver runtimes.

    Preferred: two bounded v3 runtimes (browser-only origin-scoped + desktop
    input) on separate sockets, with the Chrome pid/window named explicitly.
    Fallback: one standard daemon with `--grant existing-profile`; that path is
    recorded in the audit so the weaker mode is never silent.
    """
    origin = f"http://127.0.0.1:{s.data['http_port']}"
    chrome_pid = s.data.get("pids", {}).get("chrome")
    window_id = find_window_id(s, int(chrome_pid)) if pid_alive(chrome_pid) else None
    if window_id is not None:
        s.manifest_path.write_text(json.dumps(
            build_browser_manifest(origin, int(chrome_pid), window_id), indent=2))
        s.desktop_manifest_path.write_text(json.dumps(
            build_desktop_manifest(int(chrome_pid), window_id), indent=2))
        os.chmod(s.manifest_path, 0o644)
        os.chmod(s.desktop_manifest_path, 0o644)

    for sock in (s.cua_socket, s.cua_browser_socket):
        for f in (sock, sock.with_name(sock.name + ".lock")):
            if f.exists():
                with contextlib.suppress(OSError):
                    f.unlink()
    # Telemetry is disabled persistently in this session's private HOME (the
    # env var alone is belt-and-braces) and the effective state is verified.
    run(s.child_cmd([s.tool("cua-driver", CUA_BIN), "telemetry", "disable"]),
        env=s.env(), cwd=str(s.dir))
    tel = run(s.child_cmd([s.tool("cua-driver", CUA_BIN), "telemetry", "status"]),
              env=s.env(), cwd=str(s.dir))
    telemetry_status = (tel.stdout + tel.stderr).strip()
    if "disabled" not in telemetry_status.lower():
        raise SystemExit(f"agentctl: could not disable CUA telemetry: {telemetry_status}")

    bounded_reason = None
    if window_id is None:
        bounded_reason = "chrome window id not found"
    elif not s.data.get("atspi"):
        # Without AT-SPI the demo verifies via CDP Runtime.evaluate, which an
        # origin-scoped bounded browser manifest correctly refuses.
        bounded_reason = "AT-SPI unavailable (bounded browser forbids Runtime.evaluate)"
    if bounded_reason is None:
        procs: list[subprocess.Popen] = []
        try:
            p_desktop = _start_bounded_daemon(
                s, "desktop", s.cua_socket, s.cua_pid_file,
                s.desktop_manifest_path, "cua")
            procs.append(p_desktop)
            p_browser = _start_bounded_daemon(
                s, "browser", s.cua_browser_socket, s.cua_browser_pid_file,
                s.manifest_path, "cua-browser")
            procs.append(p_browser)
            st_d = s.cua("status")
            st_b = s.cua("status", socket_path=s.cua_browser_socket)
            if st_d.returncode != 0 or st_b.returncode != 0:
                raise RuntimeError(f"bounded daemon status failed: "
                                   f"desktop={st_d.returncode} browser={st_b.returncode}")
        except Exception as e:  # noqa: BLE001
            bounded_reason = str(e)
            for p in procs:
                _terminate_group(p.pid, "bounded")
            for sock in (s.cua_socket, s.cua_browser_socket):
                with contextlib.suppress(OSError):
                    sock.unlink()
        else:
            s.data["pids"]["cua"] = p_desktop.pid
            s.data["pids"]["cua_browser"] = p_browser.pid
            s.data["cua_mode"] = "bounded"
            s.data["cua_window_id"] = window_id
            s.save()
            s.audit.event(
                "cua_started", pid=p_desktop.pid, browser_pid=p_browser.pid,
                socket=str(s.cua_socket), browser_socket=str(s.cua_browser_socket),
                permission_mode="bounded", window_id=window_id,
                browser_manifest=str(s.manifest_path),
                desktop_manifest=str(s.desktop_manifest_path),
                telemetry_disabled=True, telemetry_status=telemetry_status)
            log(f"Cua Driver bounded runtimes: desktop pid={p_desktop.pid} "
                f"socket={s.cua_socket}, browser pid={p_browser.pid} "
                f"socket={s.cua_browser_socket}")
            return p_desktop.pid

    # Standard fallback (recorded, never silent).
    s.audit.event("cua_bounded_failed", reason=bounded_reason)
    if s.data.get("fail_closed"):
        raise SystemExit(
            "agentctl: fail-closed: bounded CUA runtimes unavailable "
            f"({bounded_reason}); refusing the weaker standard daemon. "
            "Fix AT-SPI/browser discovery or explicitly create with "
            "--no-fail-closed for a prototype session.")
    log(f"warning: bounded CUA runtimes unavailable ({bounded_reason}); "
        "falling back to standard mode + existing-profile grant")
    for sock in (s.cua_socket, s.cua_browser_socket):
        for f in (sock, sock.with_name(sock.name + ".lock")):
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
    p = _spawn(s.child_cmd(cmd), s.env(), s.logs_dir / "cua.log", cwd=s.dir,
               cgroup=s.cgroup_path)
    ok = wait_for(lambda: s.cua_socket.exists(), timeout=15)
    if not ok:
        raise SystemExit("agentctl: Cua Driver daemon socket did not appear (see logs/cua.log)")
    st = s.cua("status")
    if st.returncode != 0:
        raise SystemExit(f"agentctl: Cua Driver status failed: {st.stdout} {st.stderr}")
    s.data["pids"]["cua"] = p.pid
    s.data.pop("cua_browser", None)
    s.data["cua_mode"] = "standard"
    s.save()
    s.audit.event("cua_started", pid=p.pid, socket=str(s.cua_socket),
                  permission_mode="standard", grant="existing-profile",
                  bounded_manifest_artifact=str(s.manifest_path),
                  telemetry_disabled=True, telemetry_status=telemetry_status)
    log(f"Cua Driver daemon (standard + existing-profile grant) pid={p.pid} socket={s.cua_socket}")
    return p.pid


def cmd_start(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    assert_sun_len(s.cua_socket)
    assert_sun_len(s.cua_browser_socket)
    if s.service_account:
        try:
            s.service_creds()  # NEEDS_ROOT gate before marking the session starting
        except SystemExit as e:
            print(str(e), file=sys.stderr)
            return NEEDS_ROOT if "NEEDS_ROOT" in str(e) else 1
        s.chown_tree(s.dir)
    s.ensure_tmp_dir()
    ensure_cgroup(s)
    for _pid in s.data.get("pids", {}).values():
        if pid_alive(_pid):
            s.add_to_cgroup(_pid)
    if s.data.get("network_mode") == "isolated":
        start_netns(s)
        apply_egress_policy(s)
    if s.data.get("sandbox"):
        bwrap = Path(s.tool("bwrap", Path("/usr/bin/bwrap")))
        if not bwrap.exists():
            raise SystemExit(
                f"agentctl: sandbox requested but bubblewrap is missing at {bwrap}")
    required = ["xvfb", "wm", "http", "dbus", "chrome", "cua"]
    if s.data.get("network_mode") == "isolated":
        required.append("netns")
    if s.data.get("atspi"):
        required.append("atspi")
    if s.data.get("cua_mode") == "bounded":
        required.append("cua_browser")
    if s.data.get("status") == "running" and all(
            pid_alive(s.data.get("pids", {}).get(k)) for k in required):
        log(f"session {s.id} already running")
        return 0
    # idempotent restart: keep healthy processes, only (re)start the missing ones
    s.data["status"] = "starting"
    s.save()
    try:
        pids = s.data.setdefault("pids", {})
        if not pid_alive(pids.get("dbus")):
            start_dbus(s)
        else:
            log(f"private session bus already running pid={pids['dbus']}")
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
        if not pid_alive(pids.get("atspi")):
            start_atspi(s)
        else:
            log(f"AT-SPI bus already running pid={pids['atspi']}")
        if not pid_alive(pids.get("chrome")):
            start_chrome(s)
        else:
            log(f"chrome already running pid={pids['chrome']}")
        cua_ready = pid_alive(pids.get("cua")) and (
            s.data.get("cua_mode") != "bounded" or pid_alive(pids.get("cua_browser")))
        if not cua_ready:
            start_cua(s)
        else:
            log("Cua Driver runtime(s) already running")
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
        # A failed start must not leave half a desktop (and a stale dbus or
        # Xvfb) behind; this was the source of the earlier stale-daemon rough
        # edge when the hardened demo exited before its cleanup step.
        _stop_session_processes(s)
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
            "cua_browser_socket": str(s.cua_browser_socket),
            "audit": str(s.audit.path),
            "manifest": str(s.manifest_path),
            "desktop_manifest": str(s.desktop_manifest_path),
        },
        "cua_mode": s.data.get("cua_mode", "standard"),
        "network_mode": s.data.get("network_mode", "host"),
        "sandbox_policy": s.data.get("sandbox_policy"),
        "egress_policy": s.data.get("egress_policy"),
        "fail_closed": bool(s.data.get("fail_closed", False)),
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
    out["cgroup"] = s.data.get("cgroup")
    cg = s.cgroup_path
    if cg is not None:
        with contextlib.suppress(OSError):
            out["checks"]["cgroup_members"] = len(
                (cg / "cgroup.procs").read_text().split())
        with contextlib.suppress(OSError):
            out["checks"]["cgroup_pids_current"] = (
                cg / "pids.current").read_text().strip()
        with contextlib.suppress(OSError):
            out["checks"]["cgroup_memory_current"] = (
                cg / "memory.current").read_text().strip()
    if s.service_account:
        try:
            out["checks"]["service_account_uid"] = s.service_creds()[0]  # type: ignore[index]
            if s.dir.exists():
                out["checks"]["session_dir_owner"] = f"{s.dir.stat().st_uid}:{s.dir.stat().st_gid}"
            expected = s.service_creds()[0]  # type: ignore[index]
            out["checks"]["child_uids_ok"] = all(
                rec.get("uid") == expected
                for name, rec in out["pids"].items()
                if rec.get("alive") and name != "netns"
            )
        except Exception as e:  # noqa: BLE001
            out["checks"]["service_account_error"] = str(e)
    out["checks"]["xvfb_socket"] = Path(f"/tmp/.X11-unix/X{s.data['display']}").exists()
    out["checks"]["cdp_port"] = s.port_open(s.data["cdp_port"])
    out["checks"]["http_port"] = s.port_open(s.data["http_port"])
    out["checks"]["cua_socket"] = s.cua_socket.exists()
    out["checks"]["cua_browser_socket"] = s.cua_browser_socket.exists()
    out["checks"]["dbus_socket"] = s.dbus_socket.exists()
    netpid = s.data.get("pids", {}).get("netns")
    out["checks"]["network_isolated"] = bool(
        s.data.get("network_mode") == "isolated" and pid_alive(netpid)
        and Path(f"/proc/{netpid}/ns/net").exists())
    if out["checks"]["network_isolated"]:
        with contextlib.suppress(Exception):
            ip = shutil.which("ip") or "/usr/sbin/ip"
            nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
            r = run([nsenter, f"--net=/proc/{netpid}/ns/net", ip, "-o", "addr"],
                    timeout=5)
            out["checks"]["network_interfaces"] = [
                line.split(":")[1].strip().split()[0].split("@")[0]
                for line in r.stdout.splitlines() if ":" in line]
    try:
        r = run(s.child_cmd([
            s.tool("dbus-send", Path(shutil.which("dbus-send") or "dbus-send")),
            "--session", "--dest=org.freedesktop.DBus", "--type=method_call",
            "--print-reply", "/org/freedesktop/DBus",
            "org.freedesktop.DBus.NameHasOwner", "string:org.a11y.Bus"]),
            env=s.env(), cwd=str(s.dir), timeout=5)
        out["checks"]["atspi_bus"] = "boolean true" in r.stdout.lower()
    except Exception:  # noqa: BLE001
        out["checks"]["atspi_bus"] = False
    try:
        xp = run(s.child_cmd([s.tool("xprop", Path(shutil.which("xprop") or "xprop")),
                              "-display", s.display, "-root", "_NET_ACTIVE_WINDOW"]),
                 env=s.env(), cwd=str(s.dir))
        out["checks"]["foreground_input"] = "ACTIVE_WINDOW" in xp.stdout
    except Exception:  # noqa: BLE001
        out["checks"]["foreground_input"] = False
    if out["checks"]["cdp_port"]:
        try:
            out["checks"]["cdp_version"] = s.http_json(
                f"http://127.0.0.1:{s.data['cdp_port']}/json/version").get("Browser")
        except Exception as e:  # noqa: BLE001
            out["checks"]["cdp_version_error"] = str(e)
    if s.cua_socket.exists():
        st = s.cua("status")
        out["checks"]["cua_status"] = st.stdout.strip().splitlines()[:14]
    if s.cua_browser_socket.exists():
        stb = s.cua("status", socket_path=s.cua_browser_socket)
        out["checks"]["cua_browser_status"] = stb.stdout.strip().splitlines()[:14]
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


def _stop_session_processes(s: Session) -> list[str]:
    """Stop every child of one session and clean its per-session IPC/cgroup.

    Kept separate from `cmd_stop` so a failed `cmd_start` can clean up the
    processes it already launched instead of leaving stale dbus/Xvfb/Chrome
    daemons behind.
    """
    for sock in (s.cua_socket, s.cua_browser_socket):
        if sock.exists():
            try:
                s.cua("stop", timeout=10, socket_path=sock)
            except Exception:
                pass
    foreign: list[str] = []
    for name in ("cua_browser", "cua", "chrome", "wm", "http", "atspi",
                 "dbus", "xvfb", "netns"):
        pid = s.data.get("pids", {}).get(name)
        if not _terminate_group(pid, name) and pid_alive(pid):
            foreign.append(f"{name}:{pid}")
    # clean stale socket files
    for f in (s.cua_socket, s.cua_socket.with_name(s.cua_socket.name + ".lock"),
              s.cua_browser_socket,
              s.cua_browser_socket.with_name(s.cua_browser_socket.name + ".lock"),
              s.dbus_socket, s.dbus_socket.with_name(s.dbus_socket.name + ".lock")):
        if f.exists():
            with contextlib.suppress(OSError):
                f.unlink()
    shutil.rmtree(s.tmp_dir, ignore_errors=True)
    cg = s.cgroup_path
    if cg is not None:
        try:
            cg.rmdir()
            s.audit.event("cgroup_removed", path=str(cg))
            s.data["cgroup"] = {"enabled": False, "reason": "removed on stop",
                                "path": str(cg)}
        except OSError as e:
            log(f"warning: could not remove cgroup {cg}: {e}")
            s.audit.event("cgroup_remove_failed", path=str(cg), error=str(e))
    return foreign


def cmd_stop(args: argparse.Namespace) -> int:
    s = find_session(args.session)
    foreign = _stop_session_processes(s)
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
    archived = archive_session_audit(sid, s.audit.path)
    controller_audit().event("session_destroyed", session=sid,
                             archived_audit=str(archived) if archived else None)
    shutil.rmtree(s.dir, ignore_errors=True)
    log(f"session {sid} destroyed")
    return 0


def cmd_list(args: argparse.Namespace) -> int:
    for s in all_sessions():
        alive = {k: pid_alive(v) for k, v in s.data.get("pids", {}).items()}
        print(f"{s.id}\tstatus={s.data.get('status')}\tdisplay={s.display}\t"
              f"cdp={s.data.get('cdp_port')}\tprocs={alive}")
    return 0


def cmd_audit(args: argparse.Namespace) -> int:
    """Verify or tail a session's hash-chained audit log."""
    if args.action == "verify":
        if args.all or args.central:
            results = []
            if args.all:
                results.extend(verify_audit(s.audit.path) for s in all_sessions())
            results.append(verify_audit(host_audit_path()))
            print(json.dumps({"results": results,
                              "ok": all(r["ok"] for r in results)},
                             indent=2, default=str))
            return 0 if all(r["ok"] for r in results) else 1
        s = find_session(args.session)
        res = verify_audit(s.audit.path)
        print(json.dumps(res, indent=2, default=str))
        return 0 if res["ok"] else 1
    # tail
    path = host_audit_path() if args.central else find_session(args.session).audit.path
    if not path.exists():
        return 0
    lines = path.read_text(encoding="utf-8").splitlines()
    if args.agent:
        keep = []
        for line in lines:
            try:
                rec = json.loads(line)
            except json.JSONDecodeError:
                continue
            if args.agent in (str(rec.get("agent_id", "")), str(rec.get("actor", ""))):
                keep.append(line)
        lines = keep
    n = args.n if args.n is not None else 20
    for line in lines[-n:]:
        print(line)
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
    network_policy = getattr(args, "network_policy", None) or "isolated"
    if network_policy not in ("isolated", "host", "egress"):
        raise SystemExit("agentctl host: --network-policy must be isolated, host or egress")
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
        "network_policy": network_policy,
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


def window_point(g: dict[str, Any], key: str) -> tuple[float, float]:
    """Translate a page CSS point to window pixels (chromium chrome + DPR)."""
    dpr = float(g.get("dpr") or 1)
    off = float(g.get("offset") or 0)
    pt = g.get(key) or {}
    return (float(pt.get("x", 0)) * dpr, (float(pt.get("y", 0)) + off) * dpr)


def tree_token(tree: str, snapshot: str | None, role: str, name: str) -> str | None:
    """Find `<snapshot_id>:<row>` for a role+name in a CUA AT-SPI tree."""
    if not snapshot:
        return None
    pat = re.compile(r"\[(\d+)\].*?" + re.escape(role) + r' "' + re.escape(name) + '"')
    for line in tree.splitlines():
        m = pat.search(line)
        if m:
            return f"{snapshot}:{m.group(1)}"
    return None


def tree_bounds(tree: str, role: str, name: str) -> tuple[float, float] | None:
    """Return the AT-SPI-reported center (window coords) for a role+name."""
    pat = re.compile(r"\[(\d+)\].*?" + re.escape(role) + r' "' + re.escape(name)
                     + r'".*?@\((\d+),(\d+)\)')
    for line in tree.splitlines():
        m = pat.search(line)
        if m:
            return float(m.group(2)), float(m.group(3))
    return None


# --------------------------------------------------------------------------
# approval broker (spec §9)
# --------------------------------------------------------------------------
APPROVAL_TTL_DEFAULT = 600
APPROVAL_TTL_MAX = 3600


def approval_state_dir() -> Path:
    return RUNTIME_DIR / "controller" / "approvals"


def approval_socket() -> Path:
    # Unix socket paths must stay under SUN_LEN; keep it short and keyed to
    # this runtime directory so multiple roots/hosts do not collide.
    digest = hashlib.sha256(str(RUNTIME_DIR).encode()).hexdigest()[:16]
    return Path("/tmp") / f"agentctl-approval-{digest}.sock"


def _approval_norm_display(display: str | int | None) -> str:
    d = str(display if display is not None else ":0").strip()
    if not d.startswith(":"):
        d = ":" + d
    return d.split(".", 1)[0]


def _approval_state_path(rid: str) -> Path:
    return approval_state_dir() / f"{rid}.json"


def _approval_write_state(req: dict[str, Any]) -> None:
    d = approval_state_dir()
    d.mkdir(parents=True, exist_ok=True)
    os.chmod(d, 0o700)
    path = _approval_state_path(req["id"])
    tmp = path.with_name(path.name + ".tmp")
    payload = {k: v for k, v in req.items() if k not in ("event", "nonce")}
    tmp.write_text(json.dumps(payload, indent=2, default=str))
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


class ApprovalServer:
    """Controller-owned approval state; clients only speak the socket."""

    def __init__(self, display: str, use_gui: bool):
        self.display = display
        self.use_gui = use_gui
        self.pending: dict[str, dict[str, Any]] = {}
        self.lock = threading.Lock()
        self.stop = threading.Event()
        self.shown: set[str] = set()
        self.gui_warned = False

    def _audit(self, event: str, **fields: Any) -> None:
        controller_audit().event(event, **fields)

    def _expire_locked(self, req: dict[str, Any]) -> None:
        if req.get("status") != "pending":
            return
        req["status"] = "expired"
        req["answered_at"] = now_iso()
        req["nonce"] = None
        _approval_write_state(req)
        self._audit("approval.expired", id=req["id"], action=req["action"],
                    nonce_sha256=req["nonce_sha256"])
        req["event"].set()

    def _expire_stale_files(self) -> None:
        d = approval_state_dir()
        if not d.is_dir():
            return
        for path in sorted(d.glob("ap-*.json")):
            try:
                rec = json.loads(path.read_text())
            except Exception:  # noqa: BLE001
                continue
            if rec.get("status") == "pending":
                rec["status"] = "expired"
                rec["answered_at"] = now_iso()
                rec["nonce"] = None
                rec["expired_reason"] = "controller restarted"
                _approval_write_state(rec)
                self._audit("approval.expired", id=rec.get("id"),
                            action=rec.get("action"),
                            nonce_sha256=rec.get("nonce_sha256"),
                            reason="controller restarted")

    def _new_request(self, msg: dict[str, Any]) -> dict[str, Any]:
        action = str(msg.get("action") or "").strip()
        detail = str(msg.get("detail") or "").strip()
        if not action or not detail:
            return {"ok": False, "error": "action and detail are required"}
        try:
            ttl = int(msg.get("ttl") or APPROVAL_TTL_DEFAULT)
        except (TypeError, ValueError):
            ttl = APPROVAL_TTL_DEFAULT
        ttl = max(1, min(ttl, APPROVAL_TTL_MAX))
        rid = "ap-" + secrets.token_hex(8)
        nonce = secrets.token_hex(32)
        expires_at = time.time() + ttl
        req: dict[str, Any] = {
            "id": rid,
            "nonce": nonce,
            "nonce_sha256": hashlib.sha256(nonce.encode()).hexdigest(),
            "action": action,
            "detail": detail,
            "agent": str(msg.get("agent") or "agent"),
            "session": msg.get("session"),
            "created_at": now_iso(),
            "expires_at": expires_at,
            "expires_at_iso": time.strftime("%Y-%m-%dT%H:%M:%S%z",
                                             time.localtime(expires_at)),
            "status": "pending",
            "event": threading.Event(),
        }
        with self.lock:
            self.pending[rid] = req
        _approval_write_state(req)
        self._audit("approval.request", id=rid, action=action, detail=detail,
                    agent=req["agent"], session=req["session"],
                    nonce_sha256=req["nonce_sha256"], expires_at=req["expires_at_iso"])
        req["event"].wait(timeout=ttl)
        with self.lock:
            if req["status"] == "pending":
                self._expire_locked(req)
            resp = {"ok": True, "id": rid, "status": req["status"],
                    "action": action, "detail": detail}
            self.pending.pop(rid, None)
        return resp

    def _list(self) -> dict[str, Any]:
        now = time.time()
        out: list[dict[str, Any]] = []
        with self.lock:
            for req in list(self.pending.values()):
                if req["status"] != "pending":
                    continue
                if req["expires_at"] <= now:
                    self._expire_locked(req)
                    continue
                out.append({"id": req["id"], "nonce": req["nonce"],
                            "action": req["action"], "detail": req["detail"],
                            "agent": req["agent"], "session": req["session"],
                            "created_at": req["created_at"],
                            "expires_in": round(req["expires_at"] - now, 1)})
        return {"ok": True, "pending": out}

    def _resolve(self, nonce: str, decision: str, answerer: str) -> dict[str, Any]:
        if decision not in ("approved", "denied"):
            return {"ok": False, "error": "decision must be approved or denied"}
        with self.lock:
            for req in self.pending.values():
                if (req.get("status") == "pending" and req.get("nonce")
                        and secrets.compare_digest(req["nonce"], str(nonce))):
                    if req["expires_at"] <= time.time():
                        self._expire_locked(req)
                        return {"ok": False, "error": "approval request expired"}
                    req["status"] = decision
                    req["answered_at"] = now_iso()
                    req["answered_by"] = answerer
                    req["nonce"] = None
                    _approval_write_state(req)
                    self._audit("approval.answer", id=req["id"],
                                action=req["action"], decision=decision,
                                answered_by=answerer,
                                nonce_sha256=req["nonce_sha256"])
                    req["event"].set()
                    return {"ok": True, "id": req["id"], "status": decision}
        return {"ok": False, "error": "invalid or already-used nonce"}

    def _handle(self, conn: socket.socket) -> None:
        try:
            creds = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED,
                                    struct.calcsize("3i"))
            _pid, uid, _gid = struct.unpack("3i", creds)
            if uid != os.getuid():
                resp: dict[str, Any] = {"ok": False, "error": "peer uid not allowed"}
            else:
                line = conn.makefile("rb").readline()
                msg = json.loads(line.decode() or "{}")
                op = msg.get("op")
                if op == "request":
                    resp = self._new_request(msg)
                elif op == "list":
                    resp = self._list()
                elif op == "answer":
                    resp = self._resolve(msg.get("nonce", ""),
                                         "approved" if msg.get("yes") else "denied",
                                         f"uid:{uid}")
                else:
                    resp = {"ok": False, "error": "unknown approval operation"}
            conn.sendall((json.dumps(resp, default=str) + "\n").encode())
        except Exception as e:  # noqa: BLE001
            with contextlib.suppress(OSError):
                conn.sendall((json.dumps({"ok": False, "error": str(e)}) + "\n").encode())
        finally:
            with contextlib.suppress(OSError):
                conn.close()

    def _show_gui(self, req: dict[str, Any]) -> None:
        nonce = req.get("nonce")
        if not nonce:
            return
        if not shutil.which("zenity"):
            if not self.gui_warned:
                log("warning: zenity not found; approval UI falls back to `approve list/answer`")
                self.gui_warned = True
            return
        text = (f"Agent: {req['agent']}\nSession: {req.get('session') or '-'}\n"
                f"Action: {req['action']}\nDetail: {req['detail']}\n\n"
                f"Nonce: {nonce}\n\nApprove this action?")
        env = dict(os.environ)
        env["DISPLAY"] = self.display
        timeout = max(5.0, min(req["expires_at"] - time.time(), 600.0))
        try:
            r = subprocess.run(
                ["zenity", "--question", "--title=Agent approval",
                 f"--text={text}", "--ok-label=Approve", "--cancel-label=Deny",
                 "--width=560"],
                env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                timeout=timeout)
        except subprocess.TimeoutExpired:
            return
        if r.returncode == 0:
            self._resolve(nonce, "approved", "zenity")
        elif r.returncode == 1:
            self._resolve(nonce, "denied", "zenity")

    def _ui_loop(self) -> None:
        while not self.stop.is_set():
            with self.lock:
                todo = [req for req in self.pending.values()
                        if req["status"] == "pending" and req["id"] not in self.shown]
                for req in todo:
                    self.shown.add(req["id"])
            for req in todo:
                if self.use_gui:
                    self._show_gui(req)
            self.stop.wait(0.2)

    def serve(self) -> None:
        d = approval_state_dir()
        d.mkdir(parents=True, exist_ok=True)
        os.chmod(d, 0o700)
        self._expire_stale_files()
        sock_path = approval_socket()
        if sock_path.exists():
            try:
                probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                probe.settimeout(1)
                probe.connect(str(sock_path))
                probe.close()
                raise SystemExit("agentctl: approval controller is already running")
            except OSError:
                with contextlib.suppress(OSError):
                    sock_path.unlink()
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(str(sock_path))
        os.chmod(sock_path, 0o600)
        srv.listen(16)
        srv.settimeout(0.5)
        pid_path = RUNTIME_DIR / "controller" / "approval-ui.pid"
        pid_path.write_text(str(os.getpid()))
        os.chmod(pid_path, 0o600)
        ui_thread = threading.Thread(target=self._ui_loop, daemon=True)
        ui_thread.start()
        log(f"approval controller listening on {sock_path} (display {self.display}, "
            f"gui={'on' if self.use_gui else 'off'})")

        def stop_handler(_signum, _frame):
            self.stop.set()

        signal.signal(signal.SIGTERM, stop_handler)
        signal.signal(signal.SIGINT, stop_handler)
        try:
            while not self.stop.is_set():
                try:
                    conn, _ = srv.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                threading.Thread(target=self._handle, args=(conn,), daemon=True).start()
        finally:
            self.stop.set()
            with contextlib.suppress(OSError):
                srv.close()
            with contextlib.suppress(OSError):
                sock_path.unlink()
            with contextlib.suppress(OSError):
                pid_path.unlink()


def _approval_client(msg: dict[str, Any], timeout: float = 10.0) -> dict[str, Any]:
    sock_path = approval_socket()
    if not sock_path.exists():
        raise SystemExit("agentctl: approval controller is not running; "
                         "start `agentctl approve ui` in the human session")
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(timeout)
        s.connect(str(sock_path))
        s.sendall((json.dumps(msg) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = s.recv(65536)
            if not chunk:
                break
            data += chunk
        s.close()
        return json.loads(data.decode() or "{}")
    except (OSError, json.JSONDecodeError) as e:
        raise SystemExit(f"agentctl: approval controller error: {e}") from e


def cmd_approve(args: argparse.Namespace) -> int:
    if args.approve_cmd == "ui":
        display = _approval_norm_display(args.display)
        for s in all_sessions():
            if _approval_norm_display(s.display) == display:
                raise SystemExit(
                    f"agentctl: approve ui refuses agent display {display}; "
                    "run it in the human session (:0)")
        ApprovalServer(display, not args.no_gui).serve()
        return 0
    if args.approve_cmd == "request":
        ttl = max(1, min(int(args.ttl), APPROVAL_TTL_MAX))
        resp = _approval_client(
            {"op": "request", "action": args.action, "detail": args.detail,
             "ttl": ttl, "agent": args.agent or "agent", "session": args.session},
            timeout=ttl + 10)
        print(json.dumps(resp, indent=2))
        return 0 if resp.get("ok") else 1
    if args.approve_cmd == "list":
        resp = _approval_client({"op": "list"})
        print(json.dumps(resp, indent=2))
        return 0 if resp.get("ok") else 1
    if args.approve_cmd == "answer":
        resp = _approval_client({"op": "answer", "nonce": args.nonce,
                                 "yes": bool(args.yes)})
        print(json.dumps(resp, indent=2))
        return 0 if resp.get("ok") else 1
    raise SystemExit("agentctl: unknown approve action")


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
        # Existing files in a reused output dir may be root-owned from a prior
        # run; hand the whole tree to the account that writes the captures.
        for root, dirs, files in os.walk(out):
            os.chown(root, uid, gid)
            for name in files:
                p = Path(root) / name
                if not p.is_symlink():
                    os.chown(p, uid, gid)
        os.chmod(out, 0o755)
    except PermissionError as e:
        raise SystemExit(
            f"agentctl: cannot hand evidence dir {out} to the service account: {e}") from e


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
        s.add_to_cgroup(rec.pid)
        step("screen_recording_started", pid=rec.pid, file=str(mp4))

    try:
        # 2. desktop screenshot before
        desk_before = out / "desktop-before.png"
        r = s.cua_call("get_desktop_state", {"session": session_label},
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
            st = s.cua_call("get_browser_state", {"pid": pid, "window_id": window_id,
                                                  "session": session_label})
            return any("Agent Native OS Test" in (t.get("title") or "")
                       for t in st.get("tabs") or [])
        wait_for(title_ok, timeout=10)

        # 6. UI/input action: real X input through Cua Driver (foreground XTEST).
        #    A screenshot first gives the driver its click context, and the page
        #    viewport is offset from the window top by the browser chrome height
        #    (outerHeight - innerHeight), so page rects are translated to window coords.
        shot = out / "window-before-input.png"
        ws: dict[str, Any] = {}
        for _ in range(20):
            ws = s.cua_call("get_window_state", {"pid": pid, "window_id": window_id,
                                                 "session": session_label,
                                                 "include_accessibility_tree": True},
                            screenshot_out=shot)
            tree = ws.get("tree_markdown") or ""
            if "Your name" in tree and "Submit" in tree:
                break
            time.sleep(0.25)
        tree = ws.get("tree_markdown") or ""
        snapshot = ws.get("snapshot_id")
        name_tok = tree_token(tree, snapshot, "entry", "Your name")
        go_tok = tree_token(tree, snapshot, "button", "Submit")
        if s.data.get("cua_mode") == "bounded" and (not name_tok or not go_tok):
            raise RuntimeError("bounded demo requires AT-SPI tokens for page controls "
                               "(page controls not found in the window tree)")
        step("accessibility_tree", elements=ws.get("element_count"),
             snapshot=snapshot, name_token=bool(name_tok), submit_token=bool(go_tok),
             degraded=ws.get("degraded"), degraded_reason=ws.get("degraded_reason"))
        g: dict[str, Any] = {}
        if s.data.get("cua_mode") == "standard":
            geo = s.cua_call("browser_cdp", {"target_id": target_id, "tab_id": tab_id,
                                             "method": "Runtime.evaluate",
                                             "params": {"expression":
                                                        "(()=>{const a=document.getElementById('name').getBoundingClientRect();"
                                                        "const b=document.getElementById('go').getBoundingClientRect();"
                                                        "return JSON.stringify({name:{x:a.x+a.width/2,y:a.y+a.height/2},"
                                                        "go:{x:b.x+b.width/2,y:b.y+b.height/2},"
                                                        "offset:outerHeight-innerHeight,dpr:devicePixelRatio,"
                                                        "inner:[innerWidth,innerHeight],outer:[outerWidth,outerHeight]})})()",
                                                        "returnByValue": True},
                                             "session": session_label})
            try:
                g = json.loads(geo.get("result", {}).get("result", {}).get("value", "{}"))
            except Exception:
                g = {}
        off = float(g.get("offset", 0))
        if g:
            name_x, name_y = window_point(g, "name")
            go_x, go_y = window_point(g, "go")
        else:
            # Bounded browser manifests refuse Runtime.evaluate. AT-SPI already
            # reports element centers in window coordinates.
            nb = tree_bounds(tree, "entry", "Your name") or (0.0, 0.0)
            gb = tree_bounds(tree, "button", "Submit") or (0.0, 0.0)
            name_x, name_y = nb
            go_x, go_y = gb
        step("geometry", page=g or None, chrome_offset=off, dpr=g.get("dpr"),
             atspi={"name": [name_x, name_y], "go": [go_x, go_y]})

        click_input: dict[str, Any] = {"pid": pid, "window_id": window_id,
                                       "button": "left", "delivery_mode": "foreground",
                                       "session": session_label}
        if name_tok:
            click_input["element_token"] = name_tok
        else:
            click_input.update(x=int(round(name_x)), y=int(round(name_y)))
        clicked_input = s.cua_call("click", click_input)
        step("click_input", point=[name_x, name_y], method="token" if name_tok else "coords",
             status=clicked_input.get("status"), exit=clicked_input.get("_exit"),
             refused=bool(clicked_input.get("refusal")),
             summary=clicked_input.get("summary") or clicked_input.get("refusal"))

        type_args: dict[str, Any] = {"pid": pid, "window_id": window_id,
                                     "text": "Kira", "session": session_label,
                                     "delivery_mode": "foreground"}
        if name_tok:
            type_args["element_token"] = name_tok
        typed = s.cua_call("type_text", type_args)
        step("type_text", method="token" if name_tok else "focus",
             status=typed.get("status"), exit=typed.get("_exit"),
             refused=bool(typed.get("refusal")),
             summary=typed.get("summary") or typed.get("refusal"))

        click_go: dict[str, Any] = {"pid": pid, "window_id": window_id,
                                    "button": "left", "delivery_mode": "foreground",
                                    "session": session_label}
        if go_tok:
            click_go["element_token"] = go_tok
        else:
            click_go.update(x=int(round(go_x)), y=int(round(go_y)))
        clicked_go = s.cua_call("click", click_go)
        step("click_submit", point=[go_x, go_y], method="token" if go_tok else "coords",
             status=clicked_go.get("status"), exit=clicked_go.get("_exit"),
             refused=bool(clicked_go.get("refusal")),
             summary=clicked_go.get("summary") or clicked_go.get("refusal"))

        # 8. verify page state via the AT-SPI tree (bounded browser manifests
        #    refuse Runtime.evaluate); fall back to CDP only in standard mode.
        ws_verify = s.cua_call("get_window_state",
                               {"pid": pid, "window_id": window_id,
                                "session": session_label,
                                "include_accessibility_tree": True})
        tree_after = ws_verify.get("tree_markdown") or ""
        if "Hello Kira — verified via CDP" in tree_after:
            val = {"value": "Kira", "result": "Hello Kira — verified via CDP"}
            ok = True
            step("verify", page=val, ok=True, method="atspi")
        elif s.data.get("cua_mode") == "standard":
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
            step("verify", page=val, ok=ok, method="cdp",
                 result=verified.get("result") or verified.get("refusal"))
        else:
            ok = False
            step("verify", page={}, ok=False, method="atspi",
                 result="expected paragraph not found in accessibility tree")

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
        da = s.cua_call("get_desktop_state", {"session": session_label},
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


def cmd_cua(args: argparse.Namespace) -> int:
    """Call one allowlisted CUA tool on a running session (machine-readable)."""
    s = find_session(args.session)
    try:
        call_args = json.loads(args.args_json)
    except json.JSONDecodeError as e:
        raise SystemExit(f"agentctl: invalid --args-json: {e}") from e
    if not isinstance(call_args, dict):
        raise SystemExit("agentctl: --args-json must be a JSON object")
    screenshot_out = Path(args.screenshot_out).resolve() if args.screenshot_out else None
    if screenshot_out is not None:
        screenshot_out.parent.mkdir(parents=True, exist_ok=True)
        # Only hand over directories the controller owns.  Never chown an
        # arbitrary parent such as /tmp just because a caller asked for a
        # screenshot there.
        if (EVIDENCE_DIR in screenshot_out.parents
                or s.dir in screenshot_out.parents):
            _chown_evidence_dir(s, screenshot_out.parent)
    res = s.cua_call(args.tool, call_args, timeout=args.timeout,
                     screenshot_out=screenshot_out)
    print(json.dumps(res, indent=2, default=str))
    return 0 if res.get("_exit") == 0 and not res.get("refusal") else 1


def cmd_exec(args: argparse.Namespace) -> int:
    """Run one command inside a running session's identity, sandbox and netns."""
    s = find_session(args.session)
    if s.data.get("status") != "running":
        raise SystemExit(f"agentctl: session {s.id} is {s.data.get('status')}, not running")
    cmd = list(args.cmd or [])
    if cmd and cmd[0] == "--":
        cmd = cmd[1:]
    if not cmd:
        raise SystemExit("agentctl: exec requires a command after --")
    full = s.child_cmd(cmd)
    s.audit.event("exec", cmd=cmd, sandbox=bool(s.data.get("sandbox")),
                  network_mode=s.data.get("network_mode"))
    p = subprocess.Popen(full, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         text=True, env=s.env(), cwd=str(s.dir),
                         start_new_session=True)
    try:
        out, err = p.communicate(timeout=args.timeout)
        exit_code = p.returncode
    except subprocess.TimeoutExpired:
        exit_code = 124
        with contextlib.suppress(OSError):
            os.killpg(p.pid, signal.SIGKILL)
        out, err = p.communicate()
        err = (err or "") + f"timeout after {args.timeout}s"
    print(json.dumps({"ok": exit_code == 0, "session": s.id, "exit": exit_code,
                      "stdout": out, "stderr": err,
                      "sandbox": bool(s.data.get("sandbox")),
                      "network_mode": s.data.get("network_mode")},
                     indent=2, default=str))
    return 0 if exit_code == 0 else 1


def cmd_task(args: argparse.Namespace) -> int:
    """Run one session as a long-lived systemd task unit.

    `agentos-task@<session>.service` executes this; it starts the session and
    then stays alive until the session is stopped/destroyed or the unit is
    stopped.  The unit's cgroup gives the task an independent systemd identity
    in addition to the per-session Linux UID.
    """
    s = find_session(args.session)
    rc = cmd_start(argparse.Namespace(session=s.id))
    if rc != 0:
        return rc

    def _term(_signum, _frame):
        try:
            cmd_stop(argparse.Namespace(session=s.id))
        except SystemExit:
            pass
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, _term)
    signal.signal(signal.SIGINT, _term)
    while True:
        time.sleep(1.0)
        try:
            cur = find_session(s.id)
        except SystemExit:
            return 0
        if cur.data.get("status") not in ("running", "starting"):
            return 0


def cmd_doctor(args: argparse.Namespace) -> int:
    """Check the controller, staging tree, isolation tools and sessions."""
    checks: dict[str, Any] = {}
    checks["root"] = {"ok": os.geteuid() == 0, "uid": os.geteuid()}
    manifest = STAGE_DIR / "manifest.sha256"
    checks["stage_manifest"] = {"ok": manifest.is_file(), "path": str(manifest)}
    cur = STAGE_DIR / "current"
    checks["toolchain"] = {"ok": (cur / "bin").is_dir(),
                           "path": os.path.realpath(cur) if cur.exists() else None}
    missing = [b for b in ("setpriv", "unshare", "nsenter", "ip", "useradd", "groupadd")
               if not shutil.which(b)]
    checks["isolation_binaries"] = {"ok": not missing, "missing": missing}
    tc = _resolve_toolchain()
    bwrap = (str(Path(tc["bin"]) / "bwrap") if tc else "") or (shutil.which("bwrap") or "")
    checks["bwrap"] = {"ok": bool(bwrap) and Path(bwrap).exists(),
                       "path": bwrap or None}
    checks["systemd_task_unit"] = {
        "ok": Path("/etc/systemd/system/agentos-task@.service").exists()}
    sessions = []
    bad = []
    for s in all_sessions():
        pids = s.data.get("pids", {})
        alive = {k: pid_alive(v) for k, v in pids.items()}
        if s.data.get("status") == "running" and not all(
                alive.get(k) for k in ("xvfb", "wm", "http", "dbus", "chrome", "cua")):
            bad.append(s.id)
        sessions.append({"id": s.id, "status": s.data.get("status"),
                         "service_account": s.service_account or None,
                         "network_mode": s.data.get("network_mode", "host"),
                         "alive": alive})
    checks["sessions"] = {"ok": not bad, "count": len(sessions),
                          "unhealthy": bad, "rows": sessions}
    audits = []
    for s in all_sessions():
        audits.append(verify_audit(s.audit.path))
    audits.append(verify_audit(host_audit_path()))
    checks["audit"] = {"ok": all(a["ok"] for a in audits), "results": audits}
    ok = all(bool(c.get("ok", True)) for c in checks.values() if isinstance(c, dict))
    out = {"ok": ok, "checks": checks}
    print(json.dumps(out, indent=2, default=str))
    return 0 if ok else 1


def cmd_identity(args: argparse.Namespace) -> int:
    """Show which identity/session this controller invocation resolves to."""
    out: dict[str, Any] = {"host_id": HOST_ID or None, "root": str(ROOT),
                           "runtime": str(RUNTIME_DIR), "uid": os.geteuid()}
    sid = getattr(args, "session", None)
    try:
        s = find_session(sid)
    except SystemExit:
        out["session"] = None
        out["service_account"] = service_account_setting() or None
        print(json.dumps(out, indent=2, default=str))
        return 0
    out.update({
        "session": s.id,
        "status": s.data.get("status"),
        "service_account": s.service_account or None,
        "network_mode": s.data.get("network_mode", "host"),
        "fail_closed": bool(s.data.get("fail_closed", False)),
        "cua_mode": s.data.get("cua_mode", "standard"),
    })
    if s.service_account:
        try:
            uid, gid = s.service_creds()  # type: ignore[misc]
            out["uid_gid"] = [uid, gid]
        except Exception as e:  # noqa: BLE001
            out["service_account_error"] = str(e)
    print(json.dumps(out, indent=2, default=str))
    return 0


def cmd_evidence(args: argparse.Namespace) -> int:
    """Collect a session's audit, state, manifests and latest demo report."""
    s = find_session(args.session)
    out = Path(args.out).resolve() if args.out else (
        EVIDENCE_DIR / f"collect-{s.id}-{time.strftime('%Y%m%d-%H%M%S')}")
    out.mkdir(parents=True, exist_ok=True)
    copied: list[str] = []
    for name, src in (("audit.jsonl", s.audit.path),
                      ("state.json", s.state_path),
                      ("capability-manifest.json", s.manifest_path),
                      ("desktop-capability-manifest.json", s.desktop_manifest_path)):
        if src.exists():
            shutil.copy2(src, out / name)
            copied.append(name)
    reports = sorted(EVIDENCE_DIR.glob(f"demo-{s.id}-*/report.json"),
                     key=lambda p: p.stat().st_mtime)
    if reports:
        shutil.copy2(reports[-1], out / "latest-report.json")
        copied.append("latest-report.json")
    audit_result = verify_audit(s.audit.path)
    (out / "audit-verify.json").write_text(json.dumps(audit_result, indent=2, default=str))
    copied.append("audit-verify.json")
    print(json.dumps({"ok": audit_result["ok"], "session": s.id,
                      "out": str(out), "copied": copied,
                      "audit": audit_result}, indent=2, default=str))
    return 0 if audit_result["ok"] else 1


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------
def cmd_cell(args: argparse.Namespace) -> int:
    """Delegate to the cell subsystem (src/agentctl_cell.py, spec/cell.md)."""
    import agentctl_cell
    return agentctl_cell.cmd_cell(args, globals())


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="agentctl", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    # Host selection is global: every subcommand operates on one host.
    ap.add_argument("--host", help="named nested host under runtime/hosts/<id>")
    ap.add_argument("--root", help="state root (default: the checkout root, or AGENTCTL_ROOT)")
    ap.add_argument("--runtime-dir", help="runtime directory (default: <root>/runtime, or AGENTCTL_RUNTIME)")
    ap.add_argument("--stage-dir", help="shared read-only tool staging dir (default: /var/lib/agentctl-service)")
    ap.add_argument("--json", action="store_true",
                    help="machine-readable JSON output (cell verbs always "
                         "emit JSON; accepted globally per spec §9)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("create", help="create a session directory")
    p.add_argument("--display", type=int, default=DEFAULT_DISPLAY)
    p.add_argument("--cdp-port", type=int, default=DEFAULT_CDP_PORT)
    p.add_argument("--http-port", type=int, default=DEFAULT_HTTP_PORT)
    p.add_argument("--service-account", help="run session children as this dedicated system account")
    p.add_argument("--network", choices=["host", "isolated"], default=None,
                   help="session network mode: host or isolated loopback netns "
                        "(default: the per-host policy, isolated unless opened)")
    p.add_argument("--fail-closed", action="store_true",
                   help="refuse the standard CUA fallback when bounded runtimes fail")
    p.add_argument("--sandbox", action="store_true",
                   help="run session children in a bubblewrap minimal filesystem")
    p.add_argument("--fs-grant", action="append", metavar="ro:/abs|rw:/abs",
                   help="extra filesystem path visible in the sandbox (repeatable)")
    p.add_argument("--sandbox-config", metavar="FILE",
                   help="normalised sandbox policy (sandbox/config.py schema); "
                        "the same document qemu/unkernel backends consume")
    p.add_argument("--device-grant", action="append", metavar="/abs",
                   help="extra device node passed through in the sandbox (repeatable)")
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

    p = sub.add_parser("audit", help="verify or tail the hash-chained audit log (spec §10)")
    p.add_argument("action", choices=["verify", "tail"])
    p.add_argument("--session")
    p.add_argument("--all", action="store_true", help="verify every session (verify only)")
    p.add_argument("--central", action="store_true",
                   help="use the host-scoped audit chain (verify/tail)")
    p.add_argument("--agent", help="tail: filter by actor/agent id")
    p.add_argument("--n", type=int, default=20, help="lines to print for tail (default 20)")
    p.set_defaults(func=cmd_audit)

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
    p.add_argument("--network-policy", choices=["isolated", "host", "egress"],
                   default="isolated",
                   help="per-host egress policy for this host's sessions "
                        "(default isolated: loopback only)")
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

    p = sub.add_parser("approve", help="approval broker (spec §9)")
    ap_sub = p.add_subparsers(dest="approve_cmd", required=True)
    r = ap_sub.add_parser("request", help="request approval and block for a decision")
    r.add_argument("--action", required=True)
    r.add_argument("--detail", required=True)
    r.add_argument("--ttl", type=int, default=APPROVAL_TTL_DEFAULT)
    r.add_argument("--agent")
    r.add_argument("--session")
    r.set_defaults(func=cmd_approve)
    l = ap_sub.add_parser("list", help="list pending approvals (human side)")
    l.set_defaults(func=cmd_approve)
    a = ap_sub.add_parser("answer", help="answer an approval with its nonce")
    a.add_argument("nonce")
    g = a.add_mutually_exclusive_group(required=True)
    g.add_argument("--yes", action="store_true")
    g.add_argument("--no", action="store_true")
    a.set_defaults(func=cmd_approve)
    u = ap_sub.add_parser("ui", help="run the approval controller/UI in the human session")
    u.add_argument("--display", default=":0")
    u.add_argument("--no-gui", action="store_true",
                   help="controller only; use `approve list`/`answer`")
    u.set_defaults(func=cmd_approve)

    p = sub.add_parser("demo", help="run the browser/UI/screenshot evidence demo")
    p.add_argument("--session")
    p.add_argument("--out")
    p.set_defaults(func=cmd_demo)

    p = sub.add_parser("cua", help="call one allowlisted CUA tool on a session")
    p.add_argument("--session")
    p.add_argument("--tool", required=True)
    p.add_argument("--args-json", default="{}")
    p.add_argument("--screenshot-out")
    p.add_argument("--timeout", type=float, default=90.0)
    p.set_defaults(func=cmd_cua)

    p = sub.add_parser("exec", help="run one command inside a running session")
    p.add_argument("--session", required=True)
    p.add_argument("--timeout", type=float, default=30.0)
    p.add_argument("cmd", nargs=argparse.REMAINDER,
                   help="command (use -- before the command)")
    p.set_defaults(func=cmd_exec)

    p = sub.add_parser("task", help="run a session as a long-lived task (systemd)")
    p.add_argument("--session")
    p.set_defaults(func=cmd_task)

    p = sub.add_parser("doctor", help="check staging, isolation tools, sessions and audit")
    p.set_defaults(func=cmd_doctor)

    p = sub.add_parser("identity", help="show the resolved session/account identity")
    p.add_argument("--session")
    p.set_defaults(func=cmd_identity)

    p = sub.add_parser("evidence", help="collect session evidence")
    evsub = p.add_subparsers(dest="evidence_cmd", required=True)
    e = evsub.add_parser("collect")
    e.add_argument("--session")
    e.add_argument("--out")
    e.set_defaults(func=cmd_evidence)

    p = sub.add_parser("cell", help="commission isolated agent systems (spec/cell.md)")
    p.add_argument("cell_action",
                   choices=["create", "list", "show", "status", "destroy",
                            "gc", "init-spec", "comms", "dsh", "bootstrap",
                            "provision", "audit", "mirror", "quota",
                            "evidence", "start", "stop", "snapshot", "clone",
                            "reprovision", "fleet", "bridge", "doctor",
                            "exec"])
    p.add_argument("cell_sub", nargs="?",
                   help="sub-action for comms (start|stop|status|register|"
                        "snapshot), dsh (init|start|stop|prompt|session), audit (verify), "
                        "mirror (status), quota (show|reset), evidence "
                        "(collect)")
    p.add_argument("--name", help="comms register: account name")
    p.add_argument("--install", action="store_true",
                   help="dsh init: also run dsh plugin install (pnpm)")
    p.add_argument("--only", help="bootstrap: comma list of steps "
                   "(comms,dsh,seed) to run")
    p.add_argument("--spec", help="cell.toml (create; default template if omitted)")
    p.add_argument("cell_sub2", nargs="?",
                   help="second sub-action (quota proxy start|stop)")
    p.add_argument("cell_id", nargs="?", help="cell id c-<8hex> (positional form)")
    p.add_argument("exec_cmd", nargs="*",
                   help="cell exec: command to run inside the cell (after --)")
    p.add_argument("--id", help="cell id c-<8hex> (show/status/destroy/comms/dsh)")
    p.add_argument("--confirm", help="destroy: echo the cell id to confirm")
    p.add_argument("--yes", action="store_true", help="destroy: skip confirmation")
    p.add_argument("--apply", action="store_true", help="gc: actually reap")
    p.add_argument("--out", help="init-spec: output path (default cell.toml)")
    p.add_argument("--force", action="store_true")
    p.add_argument("--check", action="store_true",
                   help="cell provision: --check only (OK/MISSING/DRIFT)")
    p.add_argument("--uninstall", action="store_true",
                   help="cell provision: remove principal/cgroup/netns")
    p.add_argument("--to", help="cell clone: target cell.toml")
    p.add_argument("--online-timeout", type=float, default=None,
                   help="bootstrap: seconds to wait for the cell.online post "
                        "(default 60)")
    p.add_argument("--skip-online-wait", action="store_true",
                   help="bootstrap: do not wait for the cell.online post")
    p.add_argument("--xmpp", default=None,
                   help="cell comms start: xmpp mode (per-cell|shared-vhost)")
    p.add_argument("--gap-timeout", type=float, default=None,
                   help="cell bridge listen: flag a cell after N s without "
                        "a heartbeat")
    p.add_argument("--mirror-socket", default=None,
                   help="cell mirror listen: Unix stream socket path")
    p.add_argument("--bridge-socket", default=None,
                   help="cell bridge: Unix datagram socket path")
    p.add_argument("--once", action="store_true",
                   help="cell bridge listen: return after one envelope")
    p.add_argument("--timeout", type=float, default=None,
                   help="cell bridge listen: stop after N seconds")
    p.add_argument("--text", help="cell dsh prompt: prompt text to send")
    p.add_argument("--session", help="cell dsh prompt: DSH session id "
                   "(default: the cell root session, created if missing)")
    p.add_argument("--mode", choices=["queue", "steer"], default="queue",
                   help="cell dsh prompt: queue or steer the running turn")
    p.add_argument("--watch", action="store_true",
                   help="status/fleet: poll and re-emit status")
    p.add_argument("--interval", type=float, default=2.0,
                   help="--watch interval in seconds (default 2)")
    p.set_defaults(func=cmd_cell)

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
