#!/usr/bin/env python3
"""agentosd — root-owned broker for deploying agent-native-os to many agents.

The broker is deliberately small and boring: it owns the registry, per-agent
tokens, the per-session Linux UID allocation, the fleet quota, and the systemd
task units.  Actual desktop work is still done by the controller binary
(`bin/agentctl` — the OCaml `agentctl`, falling back to `src/agentctl.py`);
the broker only starts it with the right identity and state root.

Transport: newline-delimited JSON over a root-owned Unix socket.  Agent
operations authenticate with a bearer token whose SHA-256 is in SQLite; admin
operations (agent/grant management, doctor) additionally require the peer UID
to be 0.  The broker is intended to be run by systemd as `agentosd.service`.
"""

from __future__ import annotations

import argparse
import contextlib
import grp
import hashlib
import json
import math
import os
import pwd
import re
import secrets
import shutil
import signal
import socket
import sqlite3
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent


def _resolve_agentctl_bin(home: Path) -> list[str]:
    """The agentctl controller command: OCaml binary preferred, Python fallback."""
    env_bin = os.environ.get("AGENTCTL_BIN", "")
    if env_bin and os.access(env_bin, os.X_OK):
        return [env_bin]
    for cand in (home / "bin" / "agentctl",
                 home / "result-agentctl" / "bin" / "agentctl",
                 home / "ocaml" / "agentctl" / "_build" / "default" / "bin" / "main.exe"):
        if os.access(cand, os.X_OK):
            return [str(cand)]
    return [sys.executable, str(home / "src" / "agentctl.py")]

DEFAULT_HOME = HERE.parent
DEFAULT_STATE = Path("/var/lib/agent-native-os")
DEFAULT_STAGE = Path("/var/lib/agentctl-service")
DEFAULT_SOCKET = Path("/run/agent-native-os/broker.sock")
DEFAULT_DISPLAY_BASE = 200
DEFAULT_PORT_BASE = 20000
DEFAULT_UID_MIN = 20000
DEFAULT_UID_MAX = 29999
DEFAULT_MAX_SESSIONS = 8
BROKER_VERSION = "0.1.0"


def now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime())


def log(msg: str) -> None:
    print(f"[agentosd] {msg}", file=sys.stderr, flush=True)


class BrokerError(Exception):
    """An error that is safe to return to a client."""


class BrokerDB:
    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.path = path
        self.conn = sqlite3.connect(str(path), check_same_thread=False)
        self.conn.row_factory = sqlite3.Row
        self.lock = threading.RLock()
        self._init()

    def _init(self) -> None:
        with self.lock:
            self.conn.executescript(
                """
                PRAGMA journal_mode=WAL;
                PRAGMA foreign_keys=ON;
                CREATE TABLE IF NOT EXISTS agents (
                    id TEXT PRIMARY KEY,
                    label TEXT NOT NULL DEFAULT '',
                    role TEXT NOT NULL DEFAULT 'agent',
                    token_hash TEXT NOT NULL UNIQUE,
                    created_at TEXT NOT NULL,
                    last_seen TEXT,
                    enabled INTEGER NOT NULL DEFAULT 1,
                    max_sessions INTEGER NOT NULL DEFAULT 1
                );
                CREATE TABLE IF NOT EXISTS sessions (
                    id TEXT PRIMARY KEY,
                    agent_id TEXT NOT NULL,
                    profile_id TEXT,
                    display INTEGER NOT NULL,
                    cdp_port INTEGER NOT NULL,
                    http_port INTEGER NOT NULL,
                    account TEXT NOT NULL,
                    uid INTEGER NOT NULL,
                    gid INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    systemd_unit TEXT,
                    network_mode TEXT,
                    data TEXT
                );
                CREATE TABLE IF NOT EXISTS grants (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    agent_id TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    value TEXT NOT NULL,
                    mode TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    revoked_at TEXT
                );
                CREATE INDEX IF NOT EXISTS idx_sessions_agent ON sessions(agent_id);
                CREATE INDEX IF NOT EXISTS idx_grants_agent ON grants(agent_id);
                """
            )
            cols = {r["name"] for r in self.conn.execute("PRAGMA table_info(sessions)")}
            if "label" not in cols:
                self.conn.execute(
                    "ALTER TABLE sessions ADD COLUMN label TEXT NOT NULL DEFAULT ''")
            self.conn.commit()

    def close(self) -> None:
        with self.lock:
            self.conn.close()

    def one(self, sql: str, params: tuple[Any, ...] = ()) -> dict[str, Any] | None:
        with self.lock:
            row = self.conn.execute(sql, params).fetchone()
            return dict(row) if row else None

    def all(self, sql: str, params: tuple[Any, ...] = ()) -> list[dict[str, Any]]:
        with self.lock:
            return [dict(r) for r in self.conn.execute(sql, params).fetchall()]

    def execute(self, sql: str, params: tuple[Any, ...] = ()) -> None:
        with self.lock:
            self.conn.execute(sql, params)
            self.conn.commit()


class Broker:
    def __init__(self, args: argparse.Namespace):
        self.args = args
        self.home = Path(args.home).resolve()
        self.state = Path(args.state_dir).resolve()
        self.runtime = self.state / "runtime"
        self.sessions_dir = self.runtime / "sessions"
        self.evidence_dir = self.state / "evidence"
        self.stage = Path(args.stage_dir).resolve()
        self.socket_path = Path(args.socket).resolve()
        self.display_base = args.display_base
        self.port_base = args.port_base
        self.uid_min = args.uid_min
        self.uid_max = args.uid_max
        self.max_sessions = args.max_sessions
        self.use_systemd = bool(args.systemd)
        self.agentctl_cmd = _resolve_agentctl_bin(self.home)
        self.agentctl_bin = self.agentctl_cmd[0]
        self.db = BrokerDB(self.state / "controller" / "state.db")
        self.lock = threading.RLock()
        self.stop_event = threading.Event()
        self.server_sock: socket.socket | None = None
        self.group_gid: int | None = None
        with contextlib.suppress(KeyError):
            self.group_gid = grp.getgrnam("agentos").gr_gid
        # The controller user owns the socket (group agentos).  A DSH process
        # started before the user joined the agentos group can still connect;
        # a fresh login is not required after provisioning.
        self.controller_user = getattr(args, "controller_user", "") or ""
        self.controller_uid: int | None = None
        if self.controller_user:
            with contextlib.suppress(KeyError):
                self.controller_uid = pwd.getpwnam(self.controller_user).pw_uid

        for p in (self.state, self.runtime, self.sessions_dir, self.evidence_dir,
                  self.state / "controller", self.socket_path.parent):
            p.mkdir(parents=True, exist_ok=True)
        os.chmod(self.state, 0o755)
        os.chmod(self.runtime, 0o711)
        os.chmod(self.sessions_dir, 0o711)
        os.chmod(self.state / "controller", 0o700)
        os.chmod(self.evidence_dir, 0o755)
        self.socket_path.parent.mkdir(parents=True, exist_ok=True)
        os.chmod(self.socket_path.parent, 0o755)

        # The controller binary writes the host-scoped audit chain.

    # ------------------------------------------------------------------ util
    def audit(self, event: str, **fields: Any) -> None:
        try:
            self._run_agentctl(["audit", "append", "--event", event,
                                "--fields", json.dumps(fields, default=str)], timeout=30)
        except Exception as e:  # noqa: BLE001
            log(f"audit failed for {event}: {e}")

    def _run_agentctl(self, args: list[str], timeout: float = 120.0,
                      check: bool = True,
                      timeout_grace: float = 10.0) -> subprocess.CompletedProcess:
        cmd = [*self.agentctl_cmd,
               "--root", str(self.state), "--runtime-dir", str(self.runtime),
               "--stage-dir", str(self.stage), *args]
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, start_new_session=True)
        try:
            out, err = p.communicate(timeout=timeout)
            r = subprocess.CompletedProcess(cmd, p.returncode, out, err)
        except subprocess.TimeoutExpired as e:
            # Give the controller a SIGINT grace window so `record`/`demo` signal
            # handlers can stop inner ffmpeg ('q' + process group kill) and clean
            # staging before we SIGKILL the whole controller group.
            with contextlib.suppress(OSError):
                p.send_signal(signal.SIGINT)
            try:
                p.communicate(timeout=timeout_grace)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(OSError):
                    os.killpg(p.pid, signal.SIGKILL)
                with contextlib.suppress(OSError):
                    p.kill()
                p.communicate()
            raise BrokerError(f"agentctl {' '.join(args[:2])} timed out after {timeout}s") from e
        if check and r.returncode != 0:
            detail = (r.stderr or r.stdout or "").strip()
            raise BrokerError(f"agentctl {' '.join(args[:2])} failed ({r.returncode}): {detail[-2000:]}")
        return r

    def _json_agentctl(self, args: list[str], timeout: float = 120.0,
                       check: bool = True) -> dict[str, Any]:
        r = self._run_agentctl(args, timeout=timeout, check=check)
        out = r.stdout.strip()
        try:
            val = json.loads(out)
        except json.JSONDecodeError as e:
            raise BrokerError(f"agentctl returned non-JSON output: {out[:500]}") from e
        if not isinstance(val, dict):
            raise BrokerError("agentctl returned a non-object JSON value")
        return val

    def _port_free(self, port: int) -> bool:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                s.bind(("127.0.0.1", port))
                return True
            except OSError:
                return False

    def _active_sessions(self) -> list[dict[str, Any]]:
        return self.db.all("SELECT * FROM sessions")

    def _display_free(self, display: int) -> bool:
        if Path(f"/tmp/.X11-unix/X{display}").exists():
            return False
        if Path(f"/tmp/.X{display}-lock").exists():
            return False
        for row in self._active_sessions():
            if int(row["display"]) == display:
                return False
        return True

    def _allocate(self) -> tuple[int, int, int, int, int, str]:
        used = {(int(r["display"]), int(r["cdp_port"]), int(r["http_port"]))
                for r in self._active_sessions()}
        for offset in range(0, 100):
            display = self.display_base + offset
            cdp = self.port_base + offset * 2
            http = cdp + 1
            if (display, cdp, http) in used:
                continue
            if not self._display_free(display):
                continue
            if not self._port_free(cdp) or not self._port_free(http):
                continue
            uid = self._allocate_uid()
            account = f"agentos-{uid}"
            return display, cdp, http, uid, uid, account
        raise BrokerError("no free display/port/UID slot in the configured range")

    def _allocate_uid(self) -> int:
        used = {int(r["uid"]) for r in self._active_sessions()}
        for uid in range(self.uid_min, self.uid_max + 1):
            if uid in used:
                continue
            try:
                pwd.getpwuid(uid)
                continue
            except KeyError:
                pass
            try:
                grp.getgrgid(uid)
                continue
            except KeyError:
                pass
            name = f"agentos-{uid}"
            try:
                pwd.getpwnam(name)
                continue
            except KeyError:
                pass
            return uid
        raise BrokerError("no free UID in the per-session range")

    def _create_account(self, uid: int, account: str) -> None:
        useradd = shutil.which("useradd") or "/usr/sbin/useradd"
        groupadd = shutil.which("groupadd") or "/usr/sbin/groupadd"
        if not Path(useradd).exists() or not Path(groupadd).exists():
            raise BrokerError("useradd/groupadd not found; cannot create per-session UID")
        g = subprocess.run([groupadd, "-g", str(uid), account],
                           capture_output=True, text=True)
        if g.returncode != 0 and "already exists" not in (g.stderr or ""):
            raise BrokerError(f"groupadd failed: {g.stderr.strip()}")
        u = subprocess.run([useradd, "-M", "-u", str(uid), "-g", str(uid),
                            "-d", "/nonexistent", "-s", "/usr/sbin/nologin",
                            "-c", "agent-native-os session", account],
                           capture_output=True, text=True)
        if u.returncode != 0 and "already exists" not in (u.stderr or ""):
            raise BrokerError(f"useradd failed: {u.stderr.strip()}")
        self.audit("broker_account_created", uid=uid, account=account)

    def _delete_account(self, uid: int, account: str) -> None:
        for cmd in (["userdel", account], ["groupdel", account]):
            exe = shutil.which(cmd[0]) or f"/usr/sbin/{cmd[0]}"
            if Path(exe).exists():
                with contextlib.suppress(Exception):
                    subprocess.run([exe, *cmd[1:]], capture_output=True, text=True)
        self.audit("broker_account_removed", uid=uid, account=account)

    def _grants_for(self, agent_id: str, profile_id: str | None) -> list[dict[str, Any]]:
        ids = {"*", agent_id}
        if profile_id:
            ids.add(profile_id)
        marks = ",".join("?" for _ in ids)
        return self.db.all(
            f"SELECT * FROM grants WHERE revoked_at IS NULL AND agent_id IN ({marks})",
            tuple(ids))

    def _network_mode(self, grants: list[dict[str, Any]]) -> str:
        for g in grants:
            if g["kind"] == "network" and g["value"] == "host":
                return "host"
        return "isolated"

    # --------------------------------------------------------------- agents
    def agent_add(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        if peer_uid != 0:
            raise BrokerError("admin operation requires peer UID 0")
        aid = str(req.get("id") or "").strip()
        if not aid or len(aid) > 64 or not all(c.isalnum() or c in "._-*" for c in aid):
            raise BrokerError("agent id must be 1-64 chars of [A-Za-z0-9._-] (or *)")
        role = str(req.get("role") or "agent")
        if role not in ("agent", "profile"):
            raise BrokerError("role must be agent or profile")
        label = str(req.get("label") or "")
        try:
            max_sessions = int(req.get("max_sessions") or (1 if role == "agent" else 100))
        except (TypeError, ValueError) as e:
            raise BrokerError("max_sessions must be an integer") from e
        if max_sessions < 1:
            raise BrokerError("max_sessions must be >= 1")
        token = secrets.token_urlsafe(32)
        th = hashlib.sha256(token.encode()).hexdigest()
        now = now_iso()
        existing = self.db.one("SELECT * FROM agents WHERE id=?", (aid,))
        if existing:
            self.db.execute(
                "UPDATE agents SET label=?, role=?, token_hash=?, enabled=1, max_sessions=? WHERE id=?",
                (label or existing["label"], role, th, max_sessions, aid))
        else:
            self.db.execute(
                "INSERT INTO agents(id,label,role,token_hash,created_at,enabled,max_sessions) "
                "VALUES(?,?,?,?,?,1,?)", (aid, label, role, th, now, max_sessions))
        self.audit("broker_agent_added", agent_id=aid, role=role, max_sessions=max_sessions,
                   rotated=bool(existing))
        return {"ok": True, "agent_id": aid, "role": role, "token": token,
                "max_sessions": max_sessions, "rotated": bool(existing)}

    def agent_list(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        if peer_uid != 0:
            raise BrokerError("admin operation requires peer UID 0")
        rows = self.db.all(
            "SELECT id,label,role,created_at,last_seen,enabled,max_sessions FROM agents ORDER BY id")
        return {"ok": True, "agents": rows}

    def agent_remove(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        if peer_uid != 0:
            raise BrokerError("admin operation requires peer UID 0")
        aid = str(req.get("id") or "")
        active = self.db.all("SELECT * FROM sessions WHERE agent_id=? OR profile_id=?", (aid, aid))
        if active and not req.get("force"):
            raise BrokerError(f"agent {aid} has active sessions; destroy them or pass force")
        if active and req.get("force"):
            # Removing an agent must not orphan its desktops: stop the
            # systemd task, release the session account and delete the row.
            synthetic = {"id": aid, "role": "profile"}
            for row in active:
                self.session_destroy({"session": row["id"]}, synthetic)
        self.db.execute("DELETE FROM grants WHERE agent_id=?", (aid,))
        self.db.execute("DELETE FROM agents WHERE id=?", (aid,))
        self.audit("broker_agent_removed", agent_id=aid, force=bool(req.get("force")))
        return {"ok": True, "agent_id": aid}

    def authenticate(self, req: dict[str, Any]) -> dict[str, Any]:
        token = str(req.get("token") or "")
        if not token:
            raise BrokerError("missing agent token")
        th = hashlib.sha256(token.encode()).hexdigest()
        row = self.db.one("SELECT * FROM agents WHERE token_hash=? AND enabled=1", (th,))
        if not row:
            raise BrokerError("invalid or disabled agent token")
        self.db.execute("UPDATE agents SET last_seen=? WHERE id=?", (now_iso(), row["id"]))
        return row

    # ------------------------------------------------------------- sessions
    def _row(self, sid: str) -> dict[str, Any]:
        row = self.db.one("SELECT * FROM sessions WHERE id=?", (sid,))
        if not row:
            raise BrokerError(f"no such session: {sid}")
        return row

    def _check_owner(self, agent: dict[str, Any], row: dict[str, Any]) -> None:
        if agent["role"] == "profile":
            return
        if row["agent_id"] != agent["id"]:
            raise BrokerError("session belongs to another agent")

    def _session_for_agent(self, agent_id: str) -> dict[str, Any] | None:
        return self.db.one("SELECT * FROM sessions WHERE agent_id=? ORDER BY created_at DESC LIMIT 1",
                           (agent_id,))

    def session_create(self, req: dict[str, Any], agent: dict[str, Any],
                       start: bool = False) -> dict[str, Any]:
        agent_id = str(req.get("agent_id") or agent["id"])
        if agent["role"] != "profile" and agent_id != agent["id"]:
            raise BrokerError("agent token cannot create a session for another agent")
        with self.lock:
            existing = self._session_for_agent(agent_id)
            if existing:
                label = str(req.get("label") or "")
                if label and label != existing.get("label"):
                    self.db.execute("UPDATE sessions SET label=?, updated_at=? WHERE id=?",
                                    (label, now_iso(), existing["id"]))
                    existing = self._row(existing["id"])
                if start:
                    return self.session_start(req, agent)
                return {"ok": True, "existing": True, "session": self._session_info(existing)}
            total = self.db.one("SELECT COUNT(*) AS n FROM sessions") or {"n": 0}
            if int(total["n"]) >= self.max_sessions:
                raise BrokerError(f"fleet session quota reached ({self.max_sessions})")
            per_agent = int(agent.get("max_sessions") or 1)
            count = self.db.one("SELECT COUNT(*) AS n FROM sessions WHERE agent_id=?",
                                (agent_id,)) or {"n": 0}
            if int(count["n"]) >= per_agent:
                raise BrokerError(f"agent session quota reached ({per_agent})")
            grants = self._grants_for(agent_id, agent["id"] if agent["role"] == "profile" else None)
            network = self._network_mode(grants)
            label = str(req.get("label") or "")
            display, cdp, http, uid, gid, account = self._allocate()
            try:
                self._create_account(uid, account)
                args = ["create", "--display", str(display), "--cdp-port", str(cdp),
                        "--http-port", str(http), "--service-account", account,
                        "--network", network, "--fail-closed", "--sandbox", "--force"]
                for g in grants:
                    if g["kind"] == "fs":
                        args += ["--fs-grant", f"{g['mode']}:{g['value']}"]
                    elif g["kind"] == "device":
                        args += ["--device-grant", g["value"]]
                for k, v in (req.get("env") or {}).items():
                    if not isinstance(k, str) or not isinstance(v, str):
                        raise BrokerError("env must be a string-to-string object")
                    args += ["--env", f"{k}={v}"]
                self._run_agentctl(args, timeout=60)
                sid = f"session-{display}"
                now = now_iso()
                self.db.execute(
                    "INSERT INTO sessions(id,agent_id,profile_id,display,cdp_port,http_port,account,"
                    "uid,gid,status,created_at,updated_at,systemd_unit,network_mode,label,data) "
                    "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (sid, agent_id, agent["id"] if agent["role"] == "profile" else None,
                     display, cdp, http, account, uid, gid, "created", now, now,
                     f"agentos-task@{sid}.service", network, label,
                     json.dumps({"grants": grants})))
            except Exception:
                self._delete_account(uid, account)
                raise
            self.audit("broker_session_created", session=sid, agent_id=agent_id,
                       profile_id=agent["id"], uid=uid, display=display,
                       network=network, grants=len(grants))
            row = self._row(sid)
            if start:
                return self.session_start({"session": sid}, agent)
            return {"ok": True, "session": self._session_info(row)}

    def _session_info(self, row: dict[str, Any]) -> dict[str, Any]:
        info = {k: row[k] for k in ("id", "agent_id", "display", "cdp_port", "http_port",
                                    "account", "uid", "gid", "status", "created_at",
                                    "updated_at", "systemd_unit", "network_mode", "label")}
        try:
            info["data"] = json.loads(row.get("data") or "{}")
        except Exception:  # noqa: BLE001
            info["data"] = {}
        return info

    def session_ensure(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        return self.session_create(req, agent, start=True)

    def session_start(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        if not sid:
            row = self._session_for_agent(str(req.get("agent_id") or agent["id"]))
            if not row:
                raise BrokerError("no session for agent; create one first")
        else:
            row = self._row(sid)
        self._check_owner(agent, row)
        sid = row["id"]
        unit = row.get("systemd_unit") or f"agentos-task@{sid}.service"
        template = Path("/etc/systemd/system/agentos-task@.service")
        with self.lock:
            if self.use_systemd and template.exists():
                r = subprocess.run(["systemctl", "start", unit], capture_output=True, text=True)
                if r.returncode != 0:
                    raise BrokerError(f"systemctl start {unit} failed: {r.stderr.strip()}")
                deadline = time.time() + 120
                last: dict[str, Any] | None = None
                while time.time() < deadline:
                    try:
                        st = self._json_agentctl(["status", "--session", sid], timeout=30)
                        last = st
                        if st.get("status") == "running":
                            break
                    except BrokerError:
                        pass
                    time.sleep(0.5)
                else:
                    detail = ""
                    with contextlib.suppress(Exception):
                        j = subprocess.run(["journalctl", "-u", unit, "-n", "40", "--no-pager"],
                                           capture_output=True, text=True, timeout=10)
                        detail = j.stdout[-2000:]
                    with contextlib.suppress(Exception):
                        subprocess.run(["systemctl", "stop", unit], capture_output=True, timeout=30)
                    raise BrokerError(f"session {sid} did not become running; {detail}")
            else:
                self._run_agentctl(["start", "--session", sid], timeout=120)
            self.db.execute("UPDATE sessions SET status='running', updated_at=? WHERE id=?",
                            (now_iso(), sid))
            self.audit("broker_session_started", session=sid, agent_id=row["agent_id"])
            row = self._row(sid)
            return {"ok": True, "session": self._session_info(row)}

    def session_stop(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        row = self._row(sid) if sid else self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)
        sid = row["id"]
        unit = row.get("systemd_unit") or f"agentos-task@{sid}.service"
        with self.lock:
            with contextlib.suppress(BrokerError):
                self._run_agentctl(["stop", "--session", sid], timeout=60)
            if self.use_systemd and Path("/etc/systemd/system/agentos-task@.service").exists():
                with contextlib.suppress(Exception):
                    subprocess.run(["systemctl", "stop", unit], capture_output=True, timeout=60)
            self.db.execute("UPDATE sessions SET status='stopped', updated_at=? WHERE id=?",
                            (now_iso(), sid))
            self.audit("broker_session_stopped", session=sid, agent_id=row["agent_id"])
            return {"ok": True, "session": self._session_info(self._row(sid))}

    def session_destroy(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        row = self._row(sid) if sid else self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)
        sid = row["id"]
        unit = row.get("systemd_unit") or f"agentos-task@{sid}.service"
        with self.lock:
            with contextlib.suppress(BrokerError):
                self._run_agentctl(["stop", "--session", sid], timeout=60)
            if self.use_systemd and Path("/etc/systemd/system/agentos-task@.service").exists():
                with contextlib.suppress(Exception):
                    subprocess.run(["systemctl", "stop", unit], capture_output=True, timeout=60)
                with contextlib.suppress(Exception):
                    subprocess.run(["systemctl", "reset-failed", unit], capture_output=True, timeout=10)
            with contextlib.suppress(BrokerError):
                self._run_agentctl(["destroy", "--session", sid], timeout=60)
            self.db.execute("DELETE FROM sessions WHERE id=?", (sid,))
            self._delete_account(int(row["uid"]), row["account"])
            self.audit("broker_session_destroyed", session=sid, agent_id=row["agent_id"],
                       uid=row["uid"])
            return {"ok": True, "session": sid, "destroyed": True}

    def session_status(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        row = self._row(sid) if sid else self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)
        try:
            st = self._json_agentctl(["status", "--session", row["id"]], timeout=30)
        except BrokerError as e:
            st = {"status": row["status"], "error": str(e)}
        st["broker"] = self._session_info(row)
        if self.use_systemd:
            with contextlib.suppress(Exception):
                r = subprocess.run(["systemctl", "is-active",
                                    row.get("systemd_unit") or f"agentos-task@{row['id']}.service"],
                                   capture_output=True, text=True, timeout=10)
                st["broker"]["systemd_active"] = r.stdout.strip()
        return {"ok": True, "status": st}

    def session_list(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        if agent["role"] == "profile" and req.get("agent_id"):
            rows = self.db.all("SELECT * FROM sessions WHERE agent_id=? ORDER BY created_at DESC",
                               (str(req["agent_id"]),))
        elif agent["role"] == "profile":
            rows = self.db.all("SELECT * FROM sessions ORDER BY created_at DESC")
        else:
            rows = self.db.all("SELECT * FROM sessions WHERE agent_id=? ORDER BY created_at DESC",
                               (agent["id"],))
        return {"ok": True, "sessions": [self._session_info(r) for r in rows]}

    def session_cua(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        row = self._row(sid) if sid else self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)
        tool = str(req.get("tool") or "")
        if not tool:
            raise BrokerError("tool is required")
        args = req.get("args") or {}
        if not isinstance(args, dict):
            raise BrokerError("args must be an object")
        cmd = ["cua", "--session", row["id"], "--tool", tool, "--args-json", json.dumps(args)]
        res = self._json_agentctl(cmd, timeout=float(req.get("timeout") or 90))
        self.audit("broker_session_cua", session=row["id"], agent_id=row["agent_id"],
                   tool=tool, exit=res.get("_exit"), refused=bool(res.get("refusal")))
        return {"ok": True, "result": res, "session": row["id"]}

    def session_demo(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        row = self._row(sid) if sid else self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)
        out = self.evidence_dir / f"demo-{row['id']}-{time.strftime('%Y%m%d-%H%M%S')}"
        res = self._json_agentctl(["demo", "--session", row["id"], "--out", str(out)],
                                  timeout=float(req.get("timeout") or 240))
        self.audit("broker_session_demo", session=row["id"], agent_id=row["agent_id"],
                   ok=res.get("ok"), evidence_dir=str(out))
        return {"ok": True, "result": res, "evidence_dir": str(out), "session": row["id"]}

    def session_exec(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        sid = str(req.get("session") or "")
        row = self._row(sid) if sid else self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)
        cmd = req.get("cmd")
        if (not isinstance(cmd, list) or not cmd
                or not all(isinstance(c, str) and c for c in cmd)):
            raise BrokerError("cmd must be a non-empty list of strings")
        timeout = float(req.get("timeout") or 30)
        res = self._json_agentctl(["exec", "--session", row["id"], "--timeout",
                                  str(timeout), "--", *cmd], timeout=timeout + 15,
                                 check=False)
        self.audit("broker_session_exec", session=row["id"], agent_id=row["agent_id"],
                   cmd=cmd, exit=res.get("exit"))
        return {"ok": True, "result": res, "session": row["id"]}

    def session_record(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        """Record a session's X display to a broker-owned MP4 under evidence/.

        Authorization and ownership match session_exec/session_demo.  Output
        paths are computed broker-side under self.evidence_dir (never a caller
        supplied path handed to root `ffmpeg` or chown), and the controller
        records with an internal `-t` bound plus process-group cleanup.
        """
        sid = str(req.get("session") or "")
        if sid:
            row = self._row(sid)
        elif req.get("display") is not None and req.get("display") != "":
            try:
                disp = int(req["display"])
            except (TypeError, ValueError) as e:
                raise BrokerError("display must be an integer") from e
            row = self.db.one("SELECT * FROM sessions WHERE display=?", (disp,))
            if not row:
                raise BrokerError(f"no session on display :{disp}")
        else:
            row = self._session_for_agent(str(req.get("agent_id") or agent["id"]))
        if not row:
            raise BrokerError("no session")
        self._check_owner(agent, row)

        try:
            raw_d = req.get("duration")
            duration = 10.0 if raw_d is None else float(raw_d)
            raw_fps = req.get("fps")
            fps = 30 if raw_fps is None else int(raw_fps)
            raw_crf = req.get("crf")
            crf = 23 if raw_crf is None else int(raw_crf)
            raw_th = req.get("threads")
            threads = 2 if raw_th is None else int(raw_th)
        except (TypeError, ValueError) as e:
            raise BrokerError(f"invalid numeric recording parameter: {e}") from e
        if not math.isfinite(duration) or not (1.0 <= duration <= 600.0):
            raise BrokerError("duration must be in 1..600 seconds")
        if not (1 <= fps <= 120):
            raise BrokerError("fps must be in 1..120")
        if not (0 <= crf <= 51):
            raise BrokerError("crf must be in 0..51")
        if not (1 <= threads <= 16):
            raise BrokerError("threads must be in 1..16")
        presets = {"ultrafast", "superfast", "veryfast", "faster", "fast",
                   "medium", "slow", "slower", "veryslow"}
        preset = str(req.get("preset") or "veryfast")
        if preset not in presets:
            raise BrokerError(f"preset must be one of {', '.join(sorted(presets))}")
        size = req.get("size")
        if size is not None and size != "":
            m = re.fullmatch(r"(\d{1,5})x(\d{1,5})", str(size))
            if not m or not (64 <= int(m.group(1)) <= 7680 and 64 <= int(m.group(2)) <= 7680):
                raise BrokerError(f"invalid size {size!r}: expected WxH in 64..7680")
            size = f"{int(m.group(1))}x{int(m.group(2))}"
        else:
            size = None

        # Unique directory even for two concurrent recordings of the same session.
        out_dir = self.evidence_dir / (
            f"record-{row['id']}-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(3)}")
        out_dir.mkdir(parents=True, exist_ok=False)
        os.chmod(out_dir, 0o755)
        out_mp4 = out_dir / "screen.mp4"

        args = ["record", "--session", row["id"],
                "--duration", str(duration), "--fps", str(fps),
                "--preset", preset, "--crf", str(crf), "--threads", str(threads),
                "--out", str(out_mp4)]
        if size:
            args += ["--size", size]
        if req.get("draw_mouse") is False:
            args += ["--no-cursor"]

        # Always exceeds controller's worst-case budget
        # (dur + 15s wait + 10s stop grace + max(60, dur + 20)s verify + copy),
        # with >=45s headroom, plus SIGINT grace on broker timeout.
        try:
            res = self._json_agentctl(args, timeout=duration * 2.0 + 150.0, check=False)
        except Exception:
            # Keep partial failure logs out of the way but remove empty dir so
            # failed preflight runs do not litter evidence/.
            with contextlib.suppress(OSError):
                out_dir.rmdir()
            raise
        if not res.get("ok"):
            tail = str(res.get("ffmpeg_log_tail") or res.get("error") or "").strip()[-1000:]
            with contextlib.suppress(OSError):
                out_dir.rmdir()
            raise BrokerError(f"session record failed for {row['id']}: {tail}")
        # The client (running as the unprivileged controller user) copies the
        # broker archive file locally to its own --out.  Never trust a controller
        # reported path outside the broker-chosen directory.
        reported = Path(str(res.get("path") or out_mp4))
        try:
            resolved = reported.resolve()
            if not resolved.is_relative_to(out_dir.resolve()):
                raise BrokerError(f"controller reported recording path outside archive dir: {resolved}")
        except OSError as e:
            raise BrokerError(f"cannot resolve reported recording path: {e}") from e
        out_mp4 = reported
        with contextlib.suppress(OSError):
            os.chmod(out_mp4, 0o644)
        self.audit("broker_session_record", session=row["id"], agent_id=row["agent_id"],
                   duration=duration, path=str(out_mp4), bytes=res.get("bytes"))
        return {"ok": True, "result": res, "session": row["id"],
                "evidence_dir": str(out_dir), "path": str(out_mp4)}

    def identity(self, req: dict[str, Any], agent: dict[str, Any]) -> dict[str, Any]:
        aid = str(req.get("agent_id") or agent["id"])
        if agent["role"] != "profile" and aid != agent["id"]:
            raise BrokerError("agent token cannot inspect another agent")
        rows = self.db.all("SELECT * FROM sessions WHERE agent_id=?", (aid,))
        grants = self._grants_for(aid, agent["id"] if agent["role"] == "profile" else None)
        return {"ok": True, "agent_id": aid, "profile_id": agent["id"],
                "role": agent["role"], "max_sessions": agent["max_sessions"],
                "sessions": [self._session_info(r) for r in rows],
                "grants": grants}

    # --------------------------------------------------------------- grants
    def grant_add(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        if peer_uid != 0:
            raise BrokerError("admin operation requires peer UID 0")
        aid = str(req.get("agent_id") or "*")
        kind = str(req.get("kind") or "")
        value = str(req.get("value") or "")
        mode = str(req.get("mode") or "")
        if kind not in ("fs", "network", "device"):
            raise BrokerError("kind must be fs, network, or device")
        if kind == "network" and value not in ("host", "isolated"):
            raise BrokerError("network value must be host or isolated")
        if kind in ("fs", "device") and not value.startswith("/"):
            raise BrokerError("fs/device value must be an absolute path")
        if kind == "fs" and mode not in ("ro", "rw"):
            raise BrokerError("fs mode must be ro or rw")
        if kind == "network":
            mode = value
        if kind == "device":
            mode = "rw"
        now = now_iso()
        cur = self.db.conn.execute(
            "INSERT INTO grants(agent_id,kind,value,mode,created_at) VALUES(?,?,?,?,?)",
            (aid, kind, value, mode, now))
        self.db.conn.commit()
        gid = cur.lastrowid
        self.audit("broker_grant_added", grant_id=gid, agent_id=aid, kind=kind,
                   value=value, mode=mode)
        return {"ok": True, "grant": {"id": gid, "agent_id": aid, "kind": kind,
                                       "value": value, "mode": mode, "created_at": now}}

    def grant_list(self, req: dict[str, Any], agent: dict[str, Any] | None,
                   peer_uid: int) -> dict[str, Any]:
        if agent is None:
            if peer_uid != 0:
                raise BrokerError("admin operation requires peer UID 0")
            rows = self.db.all("SELECT * FROM grants WHERE revoked_at IS NULL ORDER BY id")
        else:
            aid = str(req.get("agent_id") or agent["id"])
            if agent["role"] != "profile" and aid != agent["id"]:
                raise BrokerError("agent token cannot list another agent's grants")
            ids = {"*", aid}
            if agent["role"] == "profile":
                ids.add(agent["id"])
            marks = ",".join("?" for _ in ids)
            rows = self.db.all(
                f"SELECT * FROM grants WHERE revoked_at IS NULL AND agent_id IN ({marks}) ORDER BY id",
                tuple(ids))
        return {"ok": True, "grants": rows}

    def grant_revoke(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        if peer_uid != 0:
            raise BrokerError("admin operation requires peer UID 0")
        gid = req.get("id")
        if gid is None:
            aid = str(req.get("agent_id") or "")
            if not aid:
                raise BrokerError("grant id or agent_id is required")
            rows = self.db.all(
                "SELECT id FROM grants WHERE agent_id=? AND revoked_at IS NULL", (aid,))
            now = now_iso()
            for r in rows:
                self.db.execute("UPDATE grants SET revoked_at=? WHERE id=?", (now, r["id"]))
            self.audit("broker_grants_revoked", agent_id=aid,
                       grant_ids=[r["id"] for r in rows])
            return {"ok": True, "agent_id": aid, "revoked": [r["id"] for r in rows]}
        self.db.execute("UPDATE grants SET revoked_at=? WHERE id=? AND revoked_at IS NULL",
                        (now_iso(), int(gid)))
        self.audit("broker_grant_revoked", grant_id=int(gid))
        return {"ok": True, "grant_id": int(gid)}

    # --------------------------------------------------------------- doctor
    def doctor(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        if peer_uid != 0:
            raise BrokerError("admin operation requires peer UID 0")
        checks: dict[str, Any] = {}
        checks["state_dir"] = {"ok": self.state.is_dir(), "path": str(self.state)}
        checks["agentctl_py"] = {"ok": os.access(self.agentctl_bin, os.X_OK), "path": str(self.agentctl_bin)}
        stage_manifest = self.stage / "manifest.sha256"
        checks["stage_manifest"] = {"ok": stage_manifest.is_file(), "path": str(stage_manifest)}
        current = self.stage / "current"
        checks["toolchain"] = {"ok": (current / "bin").is_dir(),
                               "path": os.path.realpath(current) if current.exists() else None}
        missing = [b for b in ("unshare", "nsenter", "useradd", "groupadd")
                   if not shutil.which(b)]
        if not (current / "bin" / "bwrap").exists():
            missing.append("bwrap")
        checks["binaries"] = {"ok": not missing, "missing": missing}
        checks["socket"] = {"ok": self.socket_path.exists(), "path": str(self.socket_path)}
        checks["systemd"] = {"ok": Path("/etc/systemd/system/agentos-task@.service").exists(),
                             "task_unit": Path("/etc/systemd/system/agentos-task@.service").exists()}
        checks["group_agentos"] = {"ok": self.group_gid is not None,
                                   "gid": self.group_gid}
        rows = self._active_sessions()
        checks["sessions"] = {"count": len(rows), "max": self.max_sessions,
                              "rows": [self._session_info(r) for r in rows]}
        audit: dict[str, Any] = {}
        try:
            av = self._json_agentctl(["audit", "verify", "--central"], timeout=30, check=False)
            results = av.get("results") or []
            audit = results[0] if results else {}
        except Exception as e:  # noqa: BLE001
            audit = {"ok": False, "reason": str(e)}
        checks["audit"] = {"ok": audit.get("ok"), "records": audit.get("records"),
                           "reason": audit.get("reason")}
        orphan = []
        if self.sessions_dir.is_dir():
            known = {r["id"] for r in rows}
            for p in sorted(self.sessions_dir.iterdir()):
                if p.is_dir() and p.name not in known:
                    orphan.append(p.name)
        checks["orphan_session_dirs"] = orphan
        ok = all(bool(c.get("ok", True)) for c in checks.values()
                 if isinstance(c, dict)) and not orphan
        return {"ok": ok, "checks": checks, "version": BROKER_VERSION}

    # -------------------------------------------------------------- dispatch
    def dispatch(self, req: dict[str, Any], peer_uid: int) -> dict[str, Any]:
        op = str(req.get("op") or "")
        if op == "health":
            return {"ok": True, "service": "agentosd", "version": BROKER_VERSION,
                    "sessions": len(self._active_sessions()), "max_sessions": self.max_sessions}
        if op == "agent.add":
            return self.agent_add(req, peer_uid)
        if op == "agent.list":
            return self.agent_list(req, peer_uid)
        if op == "agent.remove":
            return self.agent_remove(req, peer_uid)
        if op == "grant.add":
            return self.grant_add(req, peer_uid)
        if op == "grant.revoke":
            return self.grant_revoke(req, peer_uid)
        if op == "grant.list":
            if req.get("token"):
                agent = self.authenticate(req)
                return self.grant_list(req, agent, peer_uid)
            return self.grant_list(req, None, peer_uid)
        if op == "doctor":
            return self.doctor(req, peer_uid)
        if op not in ("session.ensure", "session.create", "session.start", "session.stop",
                      "session.destroy", "session.status", "session.list", "session.cua",
                      "session.demo", "session.exec", "session.record", "identity"):
            raise BrokerError(f"unknown operation: {op}")
        agent = self.authenticate(req)
        if op == "session.ensure":
            return self.session_ensure(req, agent)
        if op == "session.create":
            return self.session_create(req, agent)
        if op == "session.start":
            return self.session_start(req, agent)
        if op == "session.stop":
            return self.session_stop(req, agent)
        if op == "session.destroy":
            return self.session_destroy(req, agent)
        if op == "session.status":
            return self.session_status(req, agent)
        if op == "session.list":
            return self.session_list(req, agent)
        if op == "session.cua":
            return self.session_cua(req, agent)
        if op == "session.demo":
            return self.session_demo(req, agent)
        if op == "session.exec":
            return self.session_exec(req, agent)
        if op == "session.record":
            return self.session_record(req, agent)
        if op == "identity":
            return self.identity(req, agent)
        raise BrokerError(f"unhandled operation: {op}")

    # --------------------------------------------------------------- server
    def _handle(self, conn: socket.socket) -> None:
        try:
            conn.settimeout(30)
            creds = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED,
                                    struct.calcsize("3i"))
            _pid, uid, _gid = struct.unpack("3i", creds)
            data = b""
            while not data.endswith(b"\n"):
                chunk = conn.recv(65536)
                if not chunk:
                    break
                data += chunk
                if len(data) > 2 * 1024 * 1024:
                    raise BrokerError("request too large")
            if not data.strip():
                raise BrokerError("empty request")
            req = json.loads(data.decode("utf-8"))
            if not isinstance(req, dict):
                raise BrokerError("request must be a JSON object")
            resp = self.dispatch(req, uid)
        except BrokerError as e:
            resp = {"ok": False, "error": str(e)}
        except Exception as e:  # noqa: BLE001
            log(f"internal error: {e!r}")
            resp = {"ok": False, "error": f"internal error: {e}"}
        with contextlib.suppress(OSError):
            conn.sendall((json.dumps(resp, default=str) + "\n").encode())
        with contextlib.suppress(OSError):
            conn.close()

    def serve(self) -> None:
        if self.socket_path.exists():
            probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            probe.settimeout(1)
            try:
                probe.connect(str(self.socket_path))
                probe.close()
                raise SystemExit(f"agentosd: broker already listening on {self.socket_path}")
            except OSError:
                with contextlib.suppress(OSError):
                    self.socket_path.unlink()
            finally:
                with contextlib.suppress(OSError):
                    probe.close()
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(str(self.socket_path))
        owner = self.controller_uid if self.controller_uid is not None else 0
        group = self.group_gid if self.group_gid is not None else -1
        os.chown(self.socket_path, owner, group)
        os.chmod(self.socket_path, 0o660)
        srv.listen(64)
        srv.settimeout(0.5)
        self.server_sock = srv
        pid_path = self.state / "controller" / "broker.pid"
        pid_path.write_text(str(os.getpid()))
        os.chmod(pid_path, 0o600)
        self.audit("broker_started", pid=os.getpid(), version=BROKER_VERSION,
                   state_dir=str(self.state), socket=str(self.socket_path),
                   max_sessions=self.max_sessions, uid_range=[self.uid_min, self.uid_max])
        log(f"listening on {self.socket_path} state={self.state} "
            f"max_sessions={self.max_sessions} group_gid={self.group_gid}")

        def stop_handler(_signum, _frame):
            self.stop_event.set()

        signal.signal(signal.SIGTERM, stop_handler)
        signal.signal(signal.SIGINT, stop_handler)
        try:
            while not self.stop_event.is_set():
                try:
                    conn, _ = srv.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                threading.Thread(target=self._handle, args=(conn,), daemon=True).start()
        finally:
            self.stop_event.set()
            with contextlib.suppress(OSError):
                srv.close()
            with contextlib.suppress(OSError):
                self.socket_path.unlink()
            with contextlib.suppress(OSError):
                pid_path.unlink()
            self.audit("broker_stopped", pid=os.getpid())
            self.db.close()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="agentosd", description=__doc__)
    ap.add_argument("--home", default=os.environ.get("AGENTOS_HOME", str(DEFAULT_HOME)))
    ap.add_argument("--state-dir", default=os.environ.get("AGENTOS_STATE_DIR", str(DEFAULT_STATE)))
    ap.add_argument("--stage-dir", default=os.environ.get("AGENTOS_STAGE_DIR", str(DEFAULT_STAGE)))
    ap.add_argument("--socket", default=os.environ.get("AGENTOS_SOCKET", str(DEFAULT_SOCKET)))
    ap.add_argument("--display-base", type=int,
                    default=int(os.environ.get("AGENTOS_DISPLAY_BASE", str(DEFAULT_DISPLAY_BASE))))
    ap.add_argument("--port-base", type=int,
                    default=int(os.environ.get("AGENTOS_PORT_BASE", str(DEFAULT_PORT_BASE))))
    ap.add_argument("--uid-min", type=int,
                    default=int(os.environ.get("AGENTOS_UID_MIN", str(DEFAULT_UID_MIN))))
    ap.add_argument("--uid-max", type=int,
                    default=int(os.environ.get("AGENTOS_UID_MAX", str(DEFAULT_UID_MAX))))
    ap.add_argument("--max-sessions", type=int,
                    default=int(os.environ.get("AGENTOS_MAX_SESSIONS", str(DEFAULT_MAX_SESSIONS))))
    ap.add_argument("--controller-user",
                    default=os.environ.get("AGENTOS_CONTROLLER_USER", ""))
    ap.add_argument("--no-systemd", dest="systemd", action="store_false",
                    help="start sessions directly instead of using agentos-task@.service")
    ap.add_argument("--systemd", dest="systemd", action="store_true", default=True)
    args = ap.parse_args(argv)
    broker = Broker(args)
    broker.serve()
    return 0


if __name__ == "__main__":
    sys.exit(main())
