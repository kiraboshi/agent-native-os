#!/usr/bin/env python3
"""agentctl cell — commissionable isolated agent systems (spec/cell.md).

A cell is a host state root (spec/SPEC.md §5.5) plus a per-cell service
account, a network namespace, and its own comms fabric (Prosody XMPP domain
+ msgboard) and DSH instance. DSH is the agent engine inside every cell;
agentctl provides only the OS boundary.

This module implements the lifecycle skeleton: create/list/show/status/
destroy/gc with the allocation registry and cell.json contract. provision
(netns/cgroup/account), comms, and DSH bootstrap land in later stages.
Imported lazily by agentctl.py's cmd_cell; shared helpers come in via `G`
(the agentctl module globals).
"""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import time
import tomllib
from pathlib import Path
from typing import Any

G: dict[str, Any] = {}  # agentctl module globals, injected by cmd_cell

# --- allocation plan (spec/cell.md §3) -------------------------------------
CELLS_DIRNAME = "cells"
CELL_ID_RE = r"^c-[0-9a-f]{8}$"
DISPLAY_BASE = 120       # 10 displays per cell, step 10
DISPLAY_STEP = 10
PORT_BASE = 19300        # 100 ports per cell, step 100
PORT_STEP = 100
MAX_CELLS = 100
UID_BASE = 20000         # Linux UID range 20000-29999 (SPEC §6.2)

# port offsets within a cell's 100-port block
PORT_C2S = 0             # Prosody client connections
PORT_MSGBOARD = 2
PORT_CDP0 = 10           # 10..19 session CDP
PORT_HTTP0 = 20          # 20..29 session HTTP
PORT_DSH_WEB = 30
PORT_QUOTA = 31
PORT_COMPONENT = 3        # Prosody internal component (comms auditor)

DEFAULT_CELL_TOML = """\
version = 1

[account]
tier = "same-uid"              # "same-uid" (P0) | "service-account" (P1, needs root)

[resources]
pids_max = 4096
memory_max = "8G"
cpu_max = "400000 100000"
max_depth = 1

[network]
policy = "loopback-only"       # "none" | "netns" | "loopback-only"
egress = []

[comms]
stack = "prosody+msgboard"

[dsh]
profile = "cell"
root_agent_role = "cell-lead"
fleet_size_max = 8
tokens_per_hour = 2000000
concurrent_sessions = 4

[lifecycle]
ttl = "8h"
lease = "30m"
snapshot_retention = 3
on_ttl_expiry = "snapshot-destroy"   # "destroy" | "snapshot-destroy" | "stop"
"""


# --- small helpers ----------------------------------------------------------

def _root() -> Path:
    return G["resolve_host_root"]()


def _cells_dir() -> Path:
    return _root() / CELLS_DIRNAME


def _now() -> str:
    return G["now_iso"]()


def _log(msg: str) -> None:
    G["log"](msg)


def _needs_root() -> int:
    return G["NEEDS_ROOT"]


def _err(msg: str, code: str = "cell_error", rc: int = 1) -> int:
    print(json.dumps({"ok": False, "error": {"code": code, "message": msg}}),
          file=sys.stderr)
    return rc


def _parse_duration(s: str) -> int:
    """'8h' / '30m' / '90s' / '2d' -> seconds."""
    s = str(s).strip()
    mult = {"s": 1, "m": 60, "h": 3600, "d": 86400}
    if s and s[-1] in mult and s[:-1].isdigit():
        return int(s[:-1]) * mult[s[-1]]
    if s.isdigit():
        return int(s)
    raise ValueError(f"bad duration: {s!r}")


# --- allocation registry (spec/cell.md §3) ----------------------------------

def _alloc_path() -> Path:
    rt = G["resolve_runtime_dir"](_root())
    rt.mkdir(parents=True, exist_ok=True)
    return rt / "controller" / "alloc.json"


def _alloc_locked(fn):
    """Run fn(registry: dict) under an exclusive flock; persist on success."""
    path = _alloc_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    lock = path.with_suffix(".lock")
    with open(lock, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        reg: dict[str, Any] = {"version": 1, "cells": {}}
        if path.exists():
            try:
                reg = json.loads(path.read_text())
            except Exception:
                pass
        out = fn(reg)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(reg, indent=2, sort_keys=True))
        os.replace(tmp, path)
        return out


def _alloc_index(reg: dict, cell_id: str | None) -> int:
    """Lowest free cell index 0..MAX_CELLS-1 (or the index of cell_id)."""
    used = {c["index"] for c in reg["cells"].values()}
    if cell_id and cell_id in reg["cells"]:
        return reg["cells"][cell_id]["index"]
    for i in range(MAX_CELLS):
        if i not in used:
            return i
    raise SystemExit("agentctl cell: allocation exhausted (100-cell cap)")


def _plan_for_index(idx: int) -> dict[str, Any]:
    db = DISPLAY_BASE + DISPLAY_STEP * idx
    pb = PORT_BASE + PORT_STEP * idx
    return {
        "index": idx,
        "display_base": db,
        "port_base": pb,
        "ports": {
            "xmpp_c2s": pb + PORT_C2S,
            "msgboard": pb + PORT_MSGBOARD,
            "cdp_base": pb + PORT_CDP0,
            "http_base": pb + PORT_HTTP0,
            "dsh_web": pb + PORT_DSH_WEB,
            "quota": pb + PORT_QUOTA,
        },
        "uid": UID_BASE + idx,
    }


# --- spec handling ----------------------------------------------------------

def _load_spec(spec_path: str | None) -> dict[str, Any]:
    try:
        text = Path(spec_path).read_text() if spec_path else DEFAULT_CELL_TOML
    except OSError as e:
        raise SystemExit(f"agentctl cell: cannot read spec: {e}")
    try:
        spec = tomllib.loads(text)
    except tomllib.TOMLDecodeError as e:
        raise SystemExit(f"agentctl cell: spec_invalid: {e}")
    if spec.get("version") != 1:
        raise SystemExit("agentctl cell: spec_invalid: version must be 1")
    return spec


def _validate_spec(spec: dict[str, Any]) -> list[str]:
    """Return list of validation errors (empty = ok)."""
    errs: list[str] = []
    acc = spec.get("account", {})
    if acc.get("tier", "same-uid") not in ("same-uid", "service-account"):
        errs.append("account.tier must be same-uid|service-account")
    net = spec.get("network", {})
    if net.get("policy", "loopback-only") not in ("none", "netns", "loopback-only"):
        errs.append("network.policy must be none|netns|loopback-only")
    life = spec.get("lifecycle", {})
    try:
        ttl = _parse_duration(life.get("ttl", "8h"))
        lease = _parse_duration(life.get("lease", "30m"))
        if ttl < lease:
            errs.append("lifecycle.ttl must be >= lifecycle.lease")
    except ValueError as e:
        errs.append(str(e))
    res = spec.get("resources", {})
    if int(res.get("max_depth", 1)) > 0 and acc.get("tier", "same-uid") == "same-uid":
        # same-uid cells may host children only in same-uid mode; note, not error
        pass
    if life.get("on_ttl_expiry", "snapshot-destroy") not in (
            "destroy", "snapshot-destroy", "stop"):
        errs.append("lifecycle.on_ttl_expiry must be destroy|snapshot-destroy|stop")
    return errs


# --- cell.json --------------------------------------------------------------

def _cell_dir(cell_id: str) -> Path:
    return _cells_dir() / cell_id


def _read_cell(cell_id: str) -> dict[str, Any]:
    p = _cell_dir(cell_id) / "cell.json"
    if not p.exists():
        raise SystemExit(f"agentctl cell: no such cell: {cell_id}")
    return json.loads(p.read_text())


def _write_cell(cell_id: str, cell: dict[str, Any]) -> None:
    p = _cell_dir(cell_id) / "cell.json"
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(cell, indent=2, sort_keys=True))
    os.replace(tmp, p)


def _audit(cell_id: str, action: str, detail: dict[str, Any]) -> None:
    """Append to the cell-lifecycle hash chain (spec/cell.md §8)."""
    cdir = _cell_dir(cell_id)
    adir = cdir / "audit"
    adir.mkdir(parents=True, exist_ok=True)
    chain = adir / "cell.jsonl"
    prev_hash = ""
    seq = 0
    if chain.exists():
        last = b""
        with open(chain, "rb") as f:
            for line in f:
                if line.strip():
                    last = line
        if last:
            try:
                rec = json.loads(last)
                prev_hash = rec.get("hash", "")
                seq = int(rec.get("seq", 0))
            except Exception:
                pass
    rec = {
        "seq": seq + 1,
        "ts": _now(),
        "cell_id": cell_id,
        "actor": "cell-controller",
        "action": action,
        "detail": detail,
        "prev_hash": prev_hash,
    }
    blob = json.dumps(rec, sort_keys=True, separators=(",", ":")).encode()
    rec["hash"] = hashlib.sha256(blob).hexdigest()
    lock = chain.with_suffix(".lock")
    with open(lock, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        with open(chain, "a") as f:
            f.write(json.dumps(rec, sort_keys=True) + "\n")
            f.flush()
            os.fsync(f.fileno())
    os.chmod(chain, 0o600)


# --- lifecycle verbs --------------------------------------------------------

def cell_create(args) -> int:
    spec = _load_spec(getattr(args, "spec", None))
    errs = _validate_spec(spec)
    if errs:
        return _err("; ".join(errs), "spec_invalid")

    tier = spec.get("account", {}).get("tier", "same-uid")
    cell_id = "c-" + secrets.token_hex(4)
    cdir = _cell_dir(cell_id)

    # allocate index + plan under the registry lock
    def _alloc(reg):
        idx = _alloc_index(reg, None)
        plan = _plan_for_index(idx)
        reg["cells"][cell_id] = {"index": idx, "created_at": _now()}
        return plan

    try:
        plan = _alloc_locked(_alloc)
    except SystemExit as e:
        return _err(str(e), "alloc_exhausted")

    # build the state root (roll back fully on any failure)
    try:
        (cdir / "runtime" / "sessions").mkdir(parents=True)
        (cdir / "runtime" / "controller").mkdir(parents=True)
        (cdir / "dsh-home" / "profiles").mkdir(parents=True)
        (cdir / "dsh-home" / "skills").mkdir(parents=True)
        (cdir / "workspace" / ".dsh" / "agents" / "roles").mkdir(parents=True)
        (cdir / "workspace" / ".dsh" / "agents" / "instances").mkdir(parents=True)
        (cdir / "agent-xmpp").mkdir()
        (cdir / "comms" / "prosody" / "data").mkdir(parents=True)
        (cdir / "comms" / "msgboard" / "board-data").mkdir(parents=True)
        (cdir / "comms" / "audit").mkdir()
        (cdir / "comms" / "bridge").mkdir()
        (cdir / "budget").mkdir()
        (cdir / "mirror" / "spool").mkdir(parents=True)
        (cdir / "evidence").mkdir()
    except Exception as e:
        shutil.rmtree(cdir, ignore_errors=True)
        return _err(f"state root creation failed: {e}", "create_failed")

    domain = f"{cell_id}.cells.local"
    life = spec.get("lifecycle", {})
    cell = {
        "version": 1,
        "id": cell_id,
        "tier": tier,
        "uid": plan["uid"] if tier == "service-account" else os.geteuid(),
        "gid": plan["uid"] if tier == "service-account" else os.getegid(),
        "service_account": (f"agentctl-cell-{cell_id}"
                            if tier == "service-account" else None),
        "status": "created",
        "root": str(cdir),
        "created_at": _now(),
        "index": plan["index"],
        "display_base": plan["display_base"],
        "port_base": plan["port_base"],
        "ports": plan["ports"],
        "xmpp": {"domain": domain, "c2s_port": plan["ports"]["xmpp_c2s"],
                 "muc_domain": f"conference.{domain}"},
        "msgboard": {"port": plan["ports"]["msgboard"]},
        "dsh": {"profile": spec.get("dsh", {}).get("profile", "cell"),
                "web_port": plan["ports"]["dsh_web"],
                "root_agent_role": spec.get("dsh", {}).get(
                    "root_agent_role", "cell-lead"),
                "root_session_id": None},
        "network": {"policy": spec.get("network", {}).get(
            "policy", "loopback-only"),
            "egress": spec.get("network", {}).get("egress", [])},
        "cgroup": {"path": f"agentctl-cells.slice/cell-{cell_id}.slice",
                   "pids_max": spec.get("resources", {}).get("pids_max", 4096),
                   "memory_max": spec.get("resources", {}).get(
                       "memory_max", "8G"),
                   "cpu_max": spec.get("resources", {}).get(
                       "cpu_max", "400000 100000"),
                   "applied": {}},
        "quota": {"tokens_per_hour": spec.get("dsh", {}).get(
                      "tokens_per_hour", 2000000),
                  "port": plan["ports"]["quota"]},
        "lifecycle": {"ttl": life.get("ttl", "8h"),
                      "lease": life.get("lease", "30m"),
                      "on_ttl_expiry": life.get("on_ttl_expiry",
                                                "snapshot-destroy"),
                      "snapshot_retention": life.get("snapshot_retention", 3),
                      "expires_at": None,
                      "last_activity": None},
        "audit": {"chain": "audit/cell.jsonl", "head_hash": None},
        "mirror": {"integrity": ("best-effort" if tier == "same-uid"
                                 else "enforced")},
        "isolation_caveat": ("A3 residual" if tier == "same-uid" else None),
        "spec": spec,
        "spec_digest": hashlib.sha256(
            json.dumps(spec, sort_keys=True).encode()).hexdigest(),
    }
    _write_cell(cell_id, cell)
    _audit(cell_id, "cell.create", {"tier": tier, "index": plan["index"],
                                    "domain": domain,
                                    "spec_digest": cell["spec_digest"]})

    if tier == "service-account" and os.geteuid() != 0:
        # tree exists, but principal/cgroup/netns need the root step (I13)
        print("NEEDS_ROOT: service-account cells need the provisioning step:\n"
              f"  sudo {G['ROOT'] / 'scripts' / 'provision-cell.sh'} --apply "
              f"--cell {cell_id}\n"
              "Then: agentctl cell provision {cell_id} --check",
              file=sys.stderr)
        print(json.dumps(cell, indent=2, sort_keys=True))
        return _needs_root()

    _log(f"created cell {cell_id} tier={tier} domain={domain} "
         f"ports={plan['port_base']}+ displays={plan['display_base']}+")
    print(json.dumps(cell, indent=2, sort_keys=True))
    return 0


def cell_list(_args) -> int:
    out = []
    d = _cells_dir()
    if d.is_dir():
        for p in sorted(d.glob("*/cell.json")):
            try:
                c = json.loads(p.read_text())
                out.append({k: c.get(k) for k in (
                    "id", "tier", "status", "created_at", "index",
                    "port_base", "display_base")})
            except Exception:
                continue
    print(json.dumps({"cells": out}, indent=2, sort_keys=True))
    return 0


def cell_show(args) -> int:
    print(json.dumps(_read_cell(args.id), indent=2, sort_keys=True))
    return 0


def cell_status(args) -> int:
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    live: dict[str, Any] = {"dsh_pid": None, "prosody_pid": None,
                            "msgboard_pid": None}
    for name, key in (("dsh", "dsh_pid"), ("prosody", "prosody_pid")):
        for cand in (cdir / "run" / f"{name}.pid",
                     cdir / "comms" / "prosody" / "prosody.pid"):
            if cand.exists():
                try:
                    pid = int(cand.read_text().strip())
                    os.kill(pid, 0)
                    live[key] = pid
                except Exception:
                    live[key] = None
                break
    state = cell["status"]
    if state == "active" and not any(v for v in live.values()):
        state = "DEGRADED"
    out = {"cell_id": args.id, "state": state, "live": live,
           "tier": cell["tier"], "mirror_integrity": cell["mirror"]["integrity"],
           "isolation_caveat": cell.get("isolation_caveat"),
           "ports": cell["ports"], "xmpp_domain": cell["xmpp"]["domain"]}
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0


def cell_destroy(args) -> int:
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    if not getattr(args, "yes", False):
        if getattr(args, "confirm", None) != args.id:
            return _err(f"destroy needs --confirm {args.id} (or --json --yes)",
                        "confirm_required", 2)
    # stop any live children (same-uid tier: our own processes)
    for pidfile in cdir.rglob("*.pid"):
        try:
            pid = int(pidfile.read_text().strip())
            os.kill(pid, 15)
        except Exception:
            continue
    # archive the audit chains, keep evidence (I11)
    arch = G["RUNTIME_DIR"] / "audit" / "archive"
    arch.mkdir(parents=True, exist_ok=True)
    adir = cdir / "audit"
    if adir.is_dir():
        for chain in adir.rglob("*.jsonl"):
            dst = arch / f"cell-{args.id}-{chain.name}"
            shutil.copy2(chain, dst)
    shutil.rmtree(cdir, ignore_errors=True)

    def _free(reg):
        reg["cells"].pop(args.id, None)
    _alloc_locked(_free)
    _log(f"destroyed cell {args.id} (chains archived to {arch})")
    print(json.dumps({"ok": True, "destroyed": args.id,
                      "evidence_kept": True}, indent=2))
    return 0


def cell_gc(args) -> int:
    """Reap TTL/lease-expired cells and orphan registry rows (dry-run default)."""
    import datetime
    now = datetime.datetime.now().astimezone()
    reaps: list[dict[str, str]] = []
    d = _cells_dir()
    if d.is_dir():
        for p in sorted(d.glob("*/cell.json")):
            try:
                cell = json.loads(p.read_text())
            except Exception:
                continue
            reason = None
            exp = cell.get("lifecycle", {}).get("expires_at")
            if exp:
                try:
                    if now >= datetime.datetime.fromisoformat(exp):
                        reason = "ttl_expired"
                    # lease: last_activity older than lease
                except ValueError:
                    pass
            if cell.get("status") == "bootstrap_failed":
                reason = reason or "bootstrap_failed"
            if reason:
                reaps.append({"cell": cell["id"], "reason": reason})
    apply_ = getattr(args, "apply", False)
    if apply_:
        for r in reaps:
            class _A:
                id = r["cell"]; confirm = r["cell"]; yes = True
            cell_destroy(_A())
    print(json.dumps({"dry_run": not apply_, "reap": reaps}, indent=2))
    return 0


def cell_init_spec(args) -> int:
    """Write the default cell.toml template."""
    out = Path(getattr(args, "out", None) or "cell.toml")
    if out.exists() and not getattr(args, "force", False):
        return _err(f"{out} exists (use --force)", "exists")
    out.write_text(DEFAULT_CELL_TOML)
    print(json.dumps({"ok": True, "spec": str(out)}))
    return 0


# --- entry ------------------------------------------------------------------

# --- comms fabric (spec/cell.md §5) -----------------------------------------

def _prosody_bin() -> str:
    b = shutil.which("prosody")
    if not b:
        raise SystemExit("agentctl cell: prosody not found on PATH")
    return b


def _prosodyctl_bin() -> str:
    b = shutil.which("prosodyctl")
    if not b:
        raise SystemExit("agentctl cell: prosodyctl not found on PATH")
    return b


def _msgboard_bin() -> str | None:
    env = os.environ.get("AGENTCTL_MSGBOARD_BIN", "").strip()
    if env and os.access(env, os.X_OK):
        return env
    cands = [
        Path.home() / "Documents/deepseek-harness/default-workspace/fleet/"
        "fireworks-deepseek/msgboard/venv/bin/msgboard",
        Path.home() / ".local/bin/msgboard",
    ]
    for c in cands:
        if c.exists() and os.access(c, os.X_OK):
            return str(c)
    return shutil.which("msgboard")


def _render_prosody_cfg(cell: dict[str, Any]) -> Path:
    cdir = _cell_dir(cell["id"])
    tpl = (G["ROOT"] / "spec" / "templates" / "prosody.cell.cfg.lua").read_text()
    domain = cell["xmpp"]["domain"]
    cfg = (tpl
           .replace("{{CELL_ID}}", cell["id"])
           .replace("{{DOMAIN}}", domain)
           .replace("{{DATA_DIR}}", str(cdir / "comms" / "prosody" / "data"))
           .replace("{{PIDFILE}}", str(cdir / "comms" / "prosody" / "prosody.pid"))
           .replace("{{C2S_PORT}}", str(cell["ports"]["xmpp_c2s"]))
           .replace("{{COMPONENT_PORT}}", str(cell["port_base"] + PORT_COMPONENT)))
    out = cdir / "comms" / "prosody" / "prosody.cfg.lua"
    out.write_text(cfg)
    return out


def _port_open(port: int, host: str = "127.0.0.1", timeout: float = 0.5) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def _spawn_logged(argv: list[str], log_path: Path, pidfile: Path,
                   env: dict[str, str] | None = None) -> int:
    """Start a detached child, record its pid, return it."""
    log_path.parent.mkdir(parents=True, exist_ok=True)
    lf = open(log_path, "ab")
    p = subprocess.Popen(argv, stdout=lf, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, start_new_session=True,
                         env=env)
    pidfile.parent.mkdir(parents=True, exist_ok=True)
    pidfile.write_text(f"{p.pid}\n")
    return p.pid


def _wait_port(port: int, secs: float = 10.0) -> bool:
    deadline = time.time() + secs
    while time.time() < deadline:
        if _port_open(port):
            return True
        time.sleep(0.25)
    return False


def comms_start(args) -> int:
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    if cell["status"] not in ("created", "stopped", "active"):
        return _err(f"cell is {cell['status']}; cannot start comms",
                    "bad_state")
    started: dict[str, Any] = {}

    # --- Prosody ---
    cfg = _render_prosody_cfg(cell)
    c2s = cell["ports"]["xmpp_c2s"]
    if _port_open(c2s):
        return _err(f"port {c2s} already in use; refusing (stale process?)",
                    "port_in_use")
    pid = _spawn_logged([_prosody_bin(), "--config", str(cfg), "-F"],
                        cdir / "comms" / "prosody" / "prosody.out.log",
                        cdir / "comms" / "prosody" / "prosody.pid")
    if not _wait_port(c2s, 15):
        return _err(f"prosody (pid {pid}) did not open {c2s} in 15s; "
                    f"see comms/prosody/prosody.out.log", "comms_failed")
    started["prosody"] = {"pid": pid, "c2s_port": c2s,
                          "domain": cell["xmpp"]["domain"]}

    # --- msgboard ---
    mb = _msgboard_bin()
    if mb:
        mport = cell["ports"]["msgboard"]
        data = cdir / "comms" / "msgboard" / "board-data"
        if _port_open(mport):
            return _err(f"port {mport} already in use", "port_in_use")
        if not (data / "board.db").exists():
            r = subprocess.run([mb, "init", "--data-dir", str(data)],
                               capture_output=True, text=True, timeout=60)
            if r.returncode != 0:
                return _err(f"msgboard init failed: {r.stderr.strip()}",
                            "comms_failed")
        mpid = _spawn_logged([mb, "serve", "--data-dir", str(data),
                              "--host", "127.0.0.1", "--port", str(mport)],
                             cdir / "comms" / "msgboard" / "msgboard.log",
                             cdir / "comms" / "msgboard" / "msgboard.pid")
        if not _wait_port(mport, 15):
            return _err(f"msgboard (pid {mpid}) did not open {mport}",
                        "comms_failed")
        started["msgboard"] = {"pid": mpid, "port": mport,
                               "operator_token": str(data / "operator.token")}
    else:
        started["msgboard"] = {"skipped": "msgboard binary not found "
                               "(set AGENTCTL_MSGBOARD_BIN)"}

    cell["status"] = "active"
    cell["lifecycle"]["last_activity"] = _now()
    _write_cell(args.id, cell)
    _audit(args.id, "comms.start", started)
    print(json.dumps({"ok": True, "cell": args.id, "started": started},
                     indent=2))
    return 0


def comms_stop(args) -> int:
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    stopped = []
    for name, pidfile in (
            ("prosody", cdir / "comms" / "prosody" / "prosody.pid"),
            ("msgboard", cdir / "comms" / "msgboard" / "msgboard.pid")):
        if not pidfile.exists():
            continue
        try:
            pid = int(pidfile.read_text().strip())
            os.kill(pid, 15)
            for _ in range(40):
                try:
                    os.kill(pid, 0)
                except OSError:
                    break
                time.sleep(0.25)
            try:
                os.kill(pid, 0)
                os.kill(pid, 9)
            except OSError:
                pass
            stopped.append({"name": name, "pid": pid})
        except Exception:
            continue
        finally:
            pidfile.unlink(missing_ok=True)
    if cell["status"] == "active":
        cell["status"] = "stopped"
        _write_cell(args.id, cell)
    _audit(args.id, "comms.stop", {"stopped": stopped})
    print(json.dumps({"ok": True, "cell": args.id, "stopped": stopped},
                     indent=2))
    return 0


def comms_status(args) -> int:
    cell = _read_cell(args.id)
    out = {"cell": args.id,
           "prosody": {"port": cell["ports"]["xmpp_c2s"],
                       "open": _port_open(cell["ports"]["xmpp_c2s"])},
           "msgboard": {"port": cell["ports"]["msgboard"],
                        "open": _port_open(cell["ports"]["msgboard"])}}
    if out["msgboard"]["open"]:
        try:
            import urllib.request
            with urllib.request.urlopen(
                    f"http://127.0.0.1:{cell['ports']['msgboard']}/v1/health",
                    timeout=3) as r:
                out["msgboard"]["health"] = json.loads(r.read())
        except Exception as e:
            out["msgboard"]["health_error"] = str(e)
    print(json.dumps(out, indent=2))
    return 0


def comms_register(args) -> int:
    """Provision an XMPP account via prosodyctl (controller-only path)."""
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    cfg = cdir / "comms" / "prosody" / "prosody.cfg.lua"
    if not cfg.exists():
        return _err("comms not rendered yet; run cell comms start first",
                    "bad_state")
    name = getattr(args, "name", None)
    if not name:
        return _err("--name required", "usage", 2)
    password = secrets.token_urlsafe(18)
    env = dict(os.environ, PROSODY_CONFIG=str(cfg))
    r = subprocess.run([_prosodyctl_bin(), "register", name,
                        cell["xmpp"]["domain"], password],
                       capture_output=True, text=True, env=env, timeout=30)
    if r.returncode != 0:
        return _err(f"prosodyctl register failed: "
                    f"{(r.stderr or r.stdout).strip()}", "comms_failed")
    acct_dir = cdir / "agent-xmpp"
    acct_dir.mkdir(exist_ok=True)
    accts = {}
    acct_file = acct_dir / "accounts.json"
    if acct_file.exists():
        try:
            accts = json.loads(acct_file.read_text())
        except Exception:
            accts = {}
    accts[name] = {"jid": f"{name}@{cell['xmpp']['domain']}",
                   "password": password}
    acct_file.write_text(json.dumps(accts, indent=2))
    os.chmod(acct_file, 0o600)
    _audit(args.id, "comms.account.create",
           {"jid": accts[name]["jid"],
            "password_sha256": hashlib.sha256(password.encode()).hexdigest()})
    print(json.dumps({"ok": True, "jid": accts[name]["jid"]}))
    return 0


# --- DSH engine (spec/cell.md §6) -------------------------------------------

def _dsh_bin() -> str:
    # The ~/.local/bin/dsh wrapper resolves the runtime via $HOME, which we
    # override per cell — resolve the real runtime binary from the real home.
    rt = Path.home() / ".local/share/deepseek-harness/runtime/bin/dsh"
    if rt.exists() and os.access(rt, os.X_OK):
        return str(rt)
    b = shutil.which("dsh")
    if not b:
        raise SystemExit("agentctl cell: dsh not found on PATH")
    return b


def _read_credential(key: str) -> str | None:
    """Read a key from the controller-side DSH credential store.

    Never written into the cell profile; injected into the DSH process env
    at launch (spec/cell.md §7: real keys live controller-side).
    """
    cred = Path.home() / ".dsh" / ".credentials.yaml"
    try:
        for line in cred.read_text().splitlines():
            m = re.match(rf"^\s*{re.escape(key)}\s*:\s*(\S+)\s*$", line)
            if m:
                return m.group(1)
    except OSError:
        pass
    return os.environ.get(key)


def dsh_init(args) -> int:
    """Materialize the cell DSH profile, skills, and fleet roles."""
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    repo = G["ROOT"]
    domain = cell["xmpp"]["domain"]

    prof_tpl = repo / "dsh" / "cell-profile"
    prof_dir = cdir / "dsh-home" / "profiles" / cell["dsh"]["profile"]
    prof_dir.mkdir(parents=True, exist_ok=True)

    wake_link = repo / "dsh" / "plugins" / "dsh-xmpp-wake"
    knowledge_link = repo / "dsh" / "plugins" / "dsh-knowledge"
    pkg = ((prof_tpl / "package.json").read_text()
           .replace("{{XMPP_WAKE_LINK}}", str(wake_link))
           .replace("{{KNOWLEDGE_LINK}}", str(knowledge_link)))
    (prof_dir / "package.json").write_text(pkg)

    patch = ((prof_tpl / "cordis.patch.yml").read_text()
             .replace("{{CELL_ID}}", args.id)
             .replace("{{DOMAIN}}", domain)
             .replace("{{MUC_DOMAIN}}", cell["xmpp"]["muc_domain"])
             .replace("{{XMPP_PORT}}", str(cell["ports"]["xmpp_c2s"]))
             .replace("{{MSGBOARD_PORT}}", str(cell["ports"]["msgboard"]))
             .replace("{{ROOT_ROLE}}", cell["dsh"]["root_agent_role"]))
    (prof_dir / "cordis.patch.yml").write_text(patch)

    # skills (documentation layer; enforcement is the profile bundle list)
    src_skill = Path.home() / ".dsh" / "skills" / "agent-xmpp"
    dst_skill = cdir / "dsh-home" / "skills" / "agent-xmpp"
    if src_skill.is_dir() and not dst_skill.exists():
        shutil.copytree(src_skill, dst_skill)

    # fleet roles into the cell workspace
    roles_src = repo / "dsh" / "fleet-roles"
    roles_dst = cdir / "workspace" / ".dsh" / "agents" / "roles"
    roles_dst.mkdir(parents=True, exist_ok=True)
    for role in roles_src.glob("*.md"):
        text = (role.read_text()
                .replace("{{DOMAIN}}", domain)
                .replace("{{MUC_DOMAIN}}", cell["xmpp"]["muc_domain"])
                .replace("{{MSGBOARD_PORT}}", str(cell["ports"]["msgboard"])))
        (roles_dst / role.name).write_text(text)

    digest = hashlib.sha256(
        (pkg + patch).encode()).hexdigest()
    cell["dsh"]["profile_digest"] = digest

    # link:-only deps need no registry: materialize the symlink directly so
    # the profile boots even where pnpm cannot run (sandboxed/ROFS hosts).
    # Full `dsh plugin install` (--install) remains the provision-time path.
    nm = prof_dir / "node_modules" / "@local"
    nm.mkdir(parents=True, exist_ok=True)
    link = nm / "dsh-xmpp-wake"
    if not link.exists():
        os.symlink(wake_link, link)
    klink = nm / "dsh-knowledge"
    if not klink.exists():
        os.symlink(knowledge_link, klink)

    cell["dsh"]["profile_digest"] = digest
    _write_cell(args.id, cell)
    _audit(args.id, "dsh.profile.init", {"profile": cell["dsh"]["profile"],
                                         "digest": digest})
    out = {"ok": True, "profile_dir": str(prof_dir), "digest": digest}
    if getattr(args, "install", False):
        r = subprocess.run([_dsh_bin(), "plugin", "--profile",
                            cell["dsh"]["profile"], "install"],
                           cwd=cdir / "dsh-home",
                           env=dict(os.environ,
                                    DSH_HOME=str(cdir / "dsh-home"),
                                    npm_config_store_dir=str(
                                        cdir / "dsh-home" / ".pnpm-store")),
                           capture_output=True, text=True, timeout=600)
        out["install_rc"] = r.returncode
        out["install_tail"] = (r.stdout + r.stderr).strip()[-500:]
        if r.returncode != 0:
            print(json.dumps(out, indent=2))
            return 1
    print(json.dumps(out, indent=2))
    return 0


def _cell_env(cell: dict[str, Any]) -> dict[str, str]:
    cdir = _cell_dir(cell["id"])
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(cdir / "workspace"),
        "DSH_HOME": str(cdir / "dsh-home"),
        "DSH_PROFILE": cell["dsh"]["profile"],
        "AGENT_XMPP_HOST": "127.0.0.1",
        "AGENT_XMPP_PORT": str(cell["ports"]["xmpp_c2s"]),
        "AGENT_XMPP_DOMAIN": cell["xmpp"]["domain"],
        "AGENT_XMPP_MUC_DOMAIN": cell["xmpp"]["muc_domain"],
        "AGENT_XMPP_CONFIG_DIR": str(cdir / "agent-xmpp"),
        "AGENT_XMPP_NAME": "cell-lead",
        "CELL_ID": cell["id"],
        "CELL_MSGBOARD_URL": f"http://127.0.0.1:{cell['ports']['msgboard']}",
    }
    key = _read_credential("TRYMORSE_API_KEY")
    if key:
        env["TRYMORSE_API_KEY"] = key
    return env


def dsh_start(args) -> int:
    cell = _read_cell(args.id)
    cdir = _cell_dir(args.id)
    port = cell["ports"]["dsh_web"]
    if _port_open(port):
        return _err(f"port {port} already in use", "port_in_use")
    run = cdir / "run"
    run.mkdir(exist_ok=True)
    pid = _spawn_logged(
        [_dsh_bin(), "--profile", cell["dsh"]["profile"],
         "--port", str(port), "--no-open"],
        cdir / "run" / "dsh.log", run / "dsh.pid",
        env=_cell_env(cell))
    if not _wait_port(port, 30):
        return _err(f"dsh (pid {pid}) did not open {port} in 30s; "
                    f"see run/dsh.log", "dsh_boot_failed")
    cell["dsh"]["pid"] = pid
    _write_cell(args.id, cell)
    _audit(args.id, "dsh.start", {"pid": pid, "port": port})
    print(json.dumps({"ok": True, "pid": pid, "port": port}))
    return 0


def dsh_stop(args) -> int:
    cell = _read_cell(args.id)
    pidfile = _cell_dir(args.id) / "run" / "dsh.pid"
    stopped = None
    if pidfile.exists():
        try:
            pid = int(pidfile.read_text().strip())
            os.kill(pid, 15)
            for _ in range(40):
                try:
                    os.kill(pid, 0)
                except OSError:
                    break
                time.sleep(0.25)
            stopped = pid
        except Exception:
            pass
        finally:
            pidfile.unlink(missing_ok=True)
    _audit(args.id, "dsh.stop", {"pid": stopped})
    print(json.dumps({"ok": True, "stopped": stopped}))
    return 0


def cell_bootstrap(args) -> int:
    """Fixed order (spec/cell.md §6): comms -> profile -> engine -> seed."""
    steps = getattr(args, "only", None)
    only = set(steps.split(",")) if steps else None

    def want(step):
        return only is None or step in only

    if want("comms"):
        rc = comms_start(args)
        if rc != 0:
            _audit(args.id, "cell.bootstrap_failed", {"step": "comms"})
            return rc
    if want("dsh"):
        rc = dsh_init(args)
        if rc != 0:
            _audit(args.id, "cell.bootstrap_failed", {"step": "dsh"})
            return rc
        rc = dsh_start(args)
        if rc != 0:
            _audit(args.id, "cell.bootstrap_failed", {"step": "dsh"})
            return rc
    if want("seed"):
        # Post the seed task to the cell's #tasks channel; the xmpp-wake
        # plugin (createTask: true) turns it into the root agent's first
        # task. The root agent must post cell.online within 60 s.
        cell = _read_cell(args.id)
        cdir = _cell_dir(args.id)
        env = dict(os.environ,
                   AGENT_XMPP_HOST="127.0.0.1",
                   AGENT_XMPP_PORT=str(cell["ports"]["xmpp_c2s"]),
                   AGENT_XMPP_DOMAIN=cell["xmpp"]["domain"],
                   AGENT_XMPP_CONFIG_DIR=str(cdir / "agent-xmpp"),
                   AGENT_XMPP_NAME="cell-controller")
        seed = (f"cell {args.id} bootstrap: read your cell-lead role in "
                f".dsh/agents/roles/, then post cell.online to the msgboard")
        r = subprocess.run(["agent-xmpp", "--as", "cell-controller",
                            "send", "tasks", seed],
                           capture_output=True, text=True, env=env, timeout=60)
        if r.returncode != 0:
            _audit(args.id, "cell.bootstrap_failed",
                   {"step": "seed", "error": (r.stderr or r.stdout)[-300:]})
            return _err(f"seed post failed: {(r.stderr or r.stdout)[-300:]}",
                        "bootstrap_failed")
        _audit(args.id, "cell.bootstrap_ok", {"seed": "posted to #tasks"})
    cell = _read_cell(args.id)
    cell["status"] = "active"
    cell["lifecycle"]["last_activity"] = _now()
    _write_cell(args.id, cell)
    print(json.dumps({"ok": True, "cell": args.id, "status": "active"}))
    return 0


def cmd_cell(args, g: dict[str, Any]) -> int:
    global G
    G = g
    action = args.cell_action
    if action == "create":
        return cell_create(args)
    if action == "list":
        return cell_list(args)
    if action == "show":
        return cell_show(args)
    if action == "status":
        return cell_status(args)
    if action == "destroy":
        return cell_destroy(args)
    if action == "gc":
        return cell_gc(args)
    if action == "init-spec":
        return cell_init_spec(args)
    if action == "comms":
        sub = getattr(args, "cell_sub", None)
        if sub == "start":
            return comms_start(args)
        if sub == "stop":
            return comms_stop(args)
        if sub == "status":
            return comms_status(args)
        if sub == "register":
            return comms_register(args)
        raise SystemExit("agentctl cell comms: start|stop|status|register")
    if action == "dsh":
        sub = getattr(args, "cell_sub", None)
        if sub == "init":
            return dsh_init(args)
        if sub == "start":
            return dsh_start(args)
        if sub == "stop":
            return dsh_stop(args)
        raise SystemExit("agentctl cell dsh: init|start|stop")
    if action == "bootstrap":
        return cell_bootstrap(args)
    raise SystemExit(f"agentctl cell: unknown action {action}")
