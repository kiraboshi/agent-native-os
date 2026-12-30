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
import hmac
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

[xmpp]
mode = "per-cell"              # "per-cell" | "shared-vhost" (documented degrade)
shared_accounts_max = 50       # shared-vhost per-VirtualHost budget (accounts)
shared_bytes_max = 104857600   # shared-vhost per-VirtualHost budget (bytes)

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


def _checkout_root() -> Path:
    """The checkout carrying spec/templates, dsh/, scripts/ (never --root)."""
    return G["_CHECKOUT"]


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


def _cell_uid_free(uid: int, taken: set[int]) -> bool:
    """True when the uid/gid slot is unused on the system and by cells."""
    if uid in taken:
        return False
    try:
        import pwd
        pwd.getpwuid(uid)
        return False
    except KeyError:
        pass
    except Exception:
        pass
    try:
        import grp
        grp.getgrgid(uid)
        return False
    except KeyError:
        pass
    except Exception:
        pass
    return True


def _registry_uids(reg: dict) -> set[int]:
    """uids already claimed by cells in the allocation registry."""
    out: set[int] = set()
    for cid in (reg.get("cells") or {}):
        try:
            c = json.loads((_cell_dir(cid) / "cell.json").read_text())
            if c.get("tier") == "service-account":
                out.add(int(c.get("uid")))
        except Exception:
            pass
    return out


def _allocate_cell_uid(idx: int, taken: set[int] | None = None) -> int:
    """Lowest free UID in 20000-29999 (prefer UID_BASE+idx when free).

    The broker's per-session accounts (agentos-<uid>) share the same range,
    so a cell's planned uid must be checked against the system, not just
    `UID_BASE + index` (which collides with an existing agentos-<uid>).
    """
    taken = taken or set()
    pref = UID_BASE + idx
    if _cell_uid_free(pref, taken):
        return pref
    for uid in range(UID_BASE, UID_BASE + MAX_CELLS * 10):
        if _cell_uid_free(uid, taken):
            return uid
    raise SystemExit("agentctl cell: no free uid in 20000-29999")


def _plan_for_index(idx: int, taken_uids: set[int] | None = None) -> dict[str, Any]:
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
        "uid": _allocate_cell_uid(idx, taken_uids),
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
    try:
        _mirror_append(cell_id, rec)
    except Exception:
        pass


# --- lifecycle verbs --------------------------------------------------------

def _apply_spec_to_cell(cell: dict[str, Any], spec: dict[str, Any],
                        plan: dict[str, Any]) -> None:
    """Set the spec-derived configuration fields on a cell dict.

    Used by `cell clone --to spec.toml` so the target spec's tier, resource
    limits, network policy, quota and lifecycle settings are applied to the
    clone instead of silently inheriting the source cell's.
    """
    tier = spec.get("account", {}).get("tier", "same-uid")
    life = spec.get("lifecycle", {})
    cell["tier"] = tier
    cell["uid"] = plan["uid"] if tier == "service-account" else os.geteuid()
    cell["gid"] = plan["uid"] if tier == "service-account" else os.getegid()
    cell["service_account"] = (f"agentctl-cell-{cell['id']}"
                               if tier == "service-account" else None)
    cell["cgroup"] = {
        "path": f"agentctl-cells.slice/cell-{cell['id']}.slice",
        "pids_max": spec.get("resources", {}).get("pids_max", 4096),
        "memory_max": spec.get("resources", {}).get("memory_max", "8G"),
        "cpu_max": spec.get("resources", {}).get("cpu_max", "400000 100000"),
        "applied": {},
    }
    cell["network"] = {
        "policy": spec.get("network", {}).get("policy", "loopback-only"),
        "egress": spec.get("network", {}).get("egress", []),
    }
    cell["quota"] = {"tokens_per_hour": spec.get("dsh", {}).get(
        "tokens_per_hour", 2000000), "port": plan["ports"]["quota"]}
    cell["lifecycle"] = {
        "ttl": life.get("ttl", "8h"), "lease": life.get("lease", "30m"),
        "on_ttl_expiry": life.get("on_ttl_expiry", "snapshot-destroy"),
        "snapshot_retention": life.get("snapshot_retention", 3),
        "expires_at": None, "last_activity": None,
    }
    cell["dsh"]["profile"] = spec.get("dsh", {}).get("profile", "cell")
    cell["dsh"]["root_agent_role"] = spec.get("dsh", {}).get(
        "root_agent_role", "cell-lead")
    cell["mirror"] = {"integrity": ("best-effort" if tier == "same-uid"
                                    else "enforced")}
    cell["isolation_caveat"] = "A3 residual" if tier == "same-uid" else None
    cell["spec"] = spec
    cell["spec_digest"] = hashlib.sha256(
        json.dumps(spec, sort_keys=True).encode()).hexdigest()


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
        taken = _registry_uids(reg)
        plan = _plan_for_index(idx, taken)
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
                 "muc_domain": f"conference.{domain}",
                 "mode": spec.get("xmpp", {}).get("mode", "per-cell"),
                 "shared_accounts_max": spec.get("xmpp", {}).get(
                     "shared_accounts_max", 50),
                 "shared_bytes_max": spec.get("xmpp", {}).get(
                     "shared_bytes_max", 100 * 1024 * 1024)},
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
              f"  sudo {_checkout_root() / 'scripts' / 'provision-cell.sh'} --apply "
              f"--cell {cell_id}\n"
              "Then: agentctl cell provision {cell_id} --check",
              file=sys.stderr)
        print(json.dumps(cell, indent=2, sort_keys=True))
        return _needs_root()

    _log(f"created cell {cell_id} tier={tier} domain={domain} "
         f"ports={plan['port_base']}+ displays={plan['display_base']}+")
    print(json.dumps(cell, indent=2, sort_keys=True))
    return 0


_CID_RE = re.compile(CELL_ID_RE)


def _sub(args, default: str | None = None) -> str | None:
    """Sub-action for verbs that take `cell <verb> <sub> [id]`.

    When the positional after the verb is a cell id (e.g. `cell audit
    verify c-…` puts `verify` in cell_sub and the id in cell_id), return the
    default sub-action for the id-less form.
    """
    sub = getattr(args, "cell_sub", None)
    if sub and not _CID_RE.match(str(sub)):
        return sub
    return default


def _cid(args) -> str:
    for cand in (getattr(args, "id", None), getattr(args, "cell_id", None),
                 getattr(args, "cell_sub2", None),
                 getattr(args, "cell_sub", None)):
        if cand and _CID_RE.match(str(cand)):
            return str(cand)
    raise SystemExit("agentctl cell: cell id required")


def cell_show(args) -> int:
    print(json.dumps(_read_cell(_cid(args)), indent=2, sort_keys=True))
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





def _cell_health(cell: dict[str, Any]) -> dict[str, Any]:
    """Observe cell health (spec §8): cgroup PSI/oom_kill + mirror lag."""
    out: dict[str, Any] = {"memory_pressure_avg10": 0.0, "oom_kill": 0,
                           "mirror_lag": 0, "cgroup_available": False}
    cg = _cell_cgroup_path(cell)
    if cg is not None and cg.is_dir():
        out["cgroup_available"] = True
        try:
            for line in (cg / "memory.pressure").read_text().splitlines():
                if line.startswith("some "):
                    for tok in line.split()[1:]:
                        if tok.startswith("avg10="):
                            out["memory_pressure_avg10"] = float(
                                tok.split("=", 1)[1])
        except OSError:
            pass
        try:
            for line in (cg / "memory.events").read_text().splitlines():
                if line.startswith("oom_kill "):
                    out["oom_kill"] = int(line.split()[1])
        except OSError:
            pass
    cdir = _cell_dir(cell["id"])
    spool = cdir / "mirror" / "spool"
    if spool.is_dir():
        try:
            seqs = sorted(int(p.stem) for p in spool.glob("*.json")
                          if p.stem.isdigit())
            if seqs:
                out["mirror_lag"] = max(0, seqs[-1] - len(seqs))
        except Exception:
            pass
    # shared-vhost per-VirtualHost budget (spec §4 degrade)
    if (cell.get("xmpp") or {}).get("mode") == "shared-vhost":
        out["shared_budget"] = _shared_vhost_budget_check(cell)
    return out


def cell_status(args) -> int:
    if getattr(args, "watch", False):
        interval = float(getattr(args, "interval", 2.0) or 2.0)
        try:
            while True:
                rc = cell_status(_StatusOnce(args))
                sys.stdout.flush()
                time.sleep(interval)
        except KeyboardInterrupt:
            return 0
    return _cell_status_once(args)


class _StatusOnce:
    """A copy of args with --watch cleared (for the polling loop)."""

    def __init__(self, args):
        self._a = args

    def __getattr__(self, name):
        if name == "watch":
            return False
        return getattr(self._a, name)


def _cell_status_once(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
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
    # Health fan-in (spec §8): cgroup PSI / oom_kill, mirror lag, audit.
    health = _cell_health(cell)
    state = cell["status"]
    if (cell.get("audit") or {}).get("verified") is False:
        state = "QUARANTINED"
    elif health["mirror_lag"] > 1000:
        state = "QUARANTINED"
    elif state == "active" and (not any(v for v in live.values())
                                or health["memory_pressure_avg10"] > 25
                                or health["oom_kill"] > 0
                                or not (health.get("shared_budget")
                                        or {"ok": True})["ok"]):
        state = "DEGRADED"
    out = {"cell_id": cid, "state": state, "live": live,
           "tier": cell["tier"], "mirror_integrity": cell["mirror"]["integrity"],
           "isolation_caveat": cell.get("isolation_caveat"),
           "isolation": cell.get("isolation"),
           "cgroup": cell.get("cgroup"),
           "health": health,
           "ports": cell["ports"], "xmpp_domain": cell["xmpp"]["domain"],
           "budget": _session_budget_check(cell, 1)}
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0


def cell_destroy(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    if not getattr(args, "yes", False):
        if getattr(args, "confirm", None) != cid:
            return _err(f"destroy needs --confirm {cid} (or --json --yes)",
                        "confirm_required", 2)
    # stop the cell's supervisor (its children share its sandbox), then any
    # stray legacy pidfiles.
    _stop_supervisor(cdir)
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
            dst = arch / f"cell-{cid}-{chain.name}"
            shutil.copy2(chain, dst)
    shutil.rmtree(cdir, ignore_errors=True)

    def _free(reg):
        reg["cells"].pop(cid, None)
    _alloc_locked(_free)
    _log(f"destroyed cell {cid} (chains archived to {arch})")
    print(json.dumps({"ok": True, "destroyed": cid,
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


def _msgboard_bin(cell: dict[str, Any] | None = None) -> str | None:
    """Locate the msgboard binary.

    Inside an isolated cell the binary must be reachable from the sandbox
    (the cell's /home is masked), so a candidate under the controller's home
    only counts for the non-isolated tier; the explicit
    AGENTCTL_MSGBOARD_BIN override is always honoured.
    """
    env = os.environ.get("AGENTCTL_MSGBOARD_BIN", "").strip()
    if env and os.access(env, os.X_OK):
        return env
    isolated = cell is not None and _isolation_active(cell)
    cands = [
        Path.home() / "Documents/deepseek-harness/default-workspace/fleet/"
        "fireworks-deepseek/msgboard/venv/bin/msgboard",
        Path.home() / ".local/bin/msgboard",
    ]
    for c in cands:
        if isolated and str(c).startswith(str(Path.home())):
            continue
        if c.exists() and os.access(c, os.X_OK):
            return str(c)
    w = shutil.which("msgboard")
    if w and isolated and w.startswith(str(Path.home())):
        return None
    return w


def _msgboard_source() -> tuple[Path, Path] | None:
    """(src_dir, site_packages) of the host msgboard install, if present."""
    base = (Path.home() / "Documents/deepseek-harness/default-workspace/fleet/"
            "fireworks-deepseek/msgboard")
    repo_src = base / "repo" / "src"
    venv = base / "venv" / "lib"
    if not repo_src.is_dir():
        return None
    for sp in venv.glob("python*/site-packages"):
        if sp.is_dir():
            return repo_src, sp
    return None


def _msgboard_stage_dir() -> Path:
    d = G["RUNTIME_DIR"] / "cells" / "msgboard"
    d.mkdir(parents=True, exist_ok=True)
    return d


def _stage_msgboard() -> Path | None:
    """Stage msgboard (src + site-packages) into a sandbox-visible dir.

    The host msgboard lives in a venv under the controller's home, which an
    isolated cell's mount namespace masks. Copy the package + deps once to
    `runtime/cells/msgboard/` (controller-owned, outside the cell root) so
    the cell can run it with the /nix/store python.
    """
    src = _msgboard_source()
    if src is None:
        return None
    src_dir, sp = src
    stage = _msgboard_stage_dir()
    marker = stage / ".staged"
    if marker.exists() and (stage / "src" / "msgboard").is_dir():
        return stage
    for name, from_dir in (("src", src_dir), ("sp", sp)):
        dst = stage / name
        if dst.exists():
            shutil.rmtree(dst, ignore_errors=True)
        try:
            shutil.copytree(from_dir, dst)
        except Exception:
            return None
    marker.write_text(_now())
    return stage


def _sandbox_python314() -> str | None:
    """A python 3.14 interpreter under /nix/store (bound into the sandbox)."""
    prof = Path("/nix/var/nix/profiles/default/bin/python3.14")
    for cand in (Path.home() / ".nix-profile/bin/python3.14", prof):
        try:
            real = cand.resolve()
        except OSError:
            continue
        if real.exists() and str(real).startswith("/nix/store/"):
            return str(real)
    hits = sorted(Path("/nix/store").glob("*python3-3.14*/bin/python3.14"))
    return str(hits[0]) if hits else None


def _msgboard_argv(cell: dict[str, Any]) -> list[str] | None:
    """argv that runs msgboard for this cell (sandbox-aware).

    Isolated cells run the staged package with a /nix/store python; the
    non-isolated tier uses the venv binary directly.
    """
    isolated = _isolation_active(cell)
    if isolated:
        stage = _stage_msgboard()
        py = _sandbox_python314()
        if stage is not None and py is not None:
            boot = (f"import sys; sys.path[:0] = [{str(stage / 'src')!r}, "
                    f"{str(stage / 'sp')!r}]; "
                    "from msgboard.cli import main; raise SystemExit(main())")
            return [py, "-c", boot]
        return None
    mb = _msgboard_bin(cell)
    return [mb] if mb else None


def _prosody_path_encode(s: str) -> str:
    """Prosody's datamanager path_encode: every non-word char -> %xx."""
    out = []
    for ch in s:
        if ch.isalnum() or ch == "_":
            out.append(ch)
        else:
            out.append(f"%{ord(ch):02x}")
    return "".join(out)


def _shared_vhost_data_dir(cell: dict[str, Any]) -> Path:
    """Prosody 13 stores per-host data under <global data_path>/<encoded host>.

    Per-VirtualHost `data_path` is not honoured by Prosody (the storage layer
    uses the global data_path and appends the encoded VirtualHost domain), so
    the shared-vhost data dir for a cell is data/<encoded domain>.
    """
    dom = (cell.get("xmpp") or {}).get("domain") or ""
    return _shared_xmpp_dir() / "data" / _prosody_path_encode(dom)


def _shared_xmpp_dir() -> Path:
    d = G["RUNTIME_DIR"] / "xmpp-shared"
    d.mkdir(parents=True, exist_ok=True)
    return d


def _render_shared_vhost_cfg(cell: dict[str, Any]) -> Path:
    """Render a shared-vhost Prosody snippet for this cell (spec §4 degrade).

    Past ~20 cells a shared Prosody daemon with one VirtualHost per cell is a
    documented degrade: the shared daemon keeps MAM/roster per VirtualHost.
    The cell records `xmpp.mode = "shared-vhost"`; the shared daemon is
    host-level (`runtime/xmpp-shared/`) and started by the controller once.
    """
    dom = cell["xmpp"]["domain"]
    shared = _shared_xmpp_dir()
    xmpp = cell.get("xmpp") or {}
    acc_max = int(xmpp.get("shared_accounts_max", 50) or 0)
    bytes_max = int(xmpp.get("shared_bytes_max", 100 * 1024 * 1024) or 0)
    data_dir = _shared_vhost_data_dir(cell)
    data_dir.mkdir(parents=True, exist_ok=True)
    inc = shared / "vhosts" / f"{cell['id']}.cfg.lua"
    inc.parent.mkdir(parents=True, exist_ok=True)
    inc.write_text(
        f'VirtualHost "{dom}"\n'
        f'  data_path = "{data_dir}"\n'
        f'  modules_enabled = {{ "roster", "saslauth", "mam", "offline", '
        f'"cell_quota" }}\n'
        f'  modules_disabled = {{ "s2s" }}\n'
        f'  cell_quota_accounts_max = {acc_max}\n'
        f'  cell_quota_bytes_max = {bytes_max}\n'
        f'  cell_quota_data_dir = "{data_dir}"\n'
        f'Component "conference.{dom}" "muc"\n'
        f'  name = "Cell {cell["id"]} conferences"\n')
    return inc


def _shared_vhost_cells() -> list[dict[str, Any]]:
    """All cells currently configured for the shared-vhost Prosody."""
    out: list[dict[str, Any]] = []
    d = _cells_dir()
    if d.is_dir():
        for p in sorted(d.glob("*/cell.json")):
            try:
                c = json.loads(p.read_text())
            except Exception:
                continue
            if (c.get("xmpp") or {}).get("mode") == "shared-vhost":
                out.append(c)
    return out


def render_shared_prosody_cfg() -> Path:
    """Generate the host-level shared Prosody config (spec §4 degrade).

    One daemon, one VirtualHost per shared-vhost cell, each cell's identity
    in its own data dir. The controller owns the config; a cell's own
    Prosody is not started in shared-vhost mode.
    """
    shared = _shared_xmpp_dir()
    cells = _shared_vhost_cells()
    lines = [
        "-- Shared-vhost Prosody config (agentctl cell comms shared-vhost).",
        "-- One daemon; one VirtualHost per cell. Generated, never hand-edited.",
        "daemonize = false",
        "run_as_root = true",  # controller runs as root on tier-2 hosts
        f'plugin_paths = {{ "{_checkout_root() / "spec" / "prosody-modules"}" }}',
        f'pidfile = "{shared / "prosody.pid"}"',
        f'data_path = "{shared / "data"}"',
        'interfaces = { "127.0.0.1" }',
        "c2s_ports = { 5222 }",
        "s2s_ports = {}",
        'allow_unencrypted_plain_auth = true',
        "c2s_require_encryption = false",
        'modules_enabled = { "roster", "saslauth", "mam", "offline" }',
        'modules_disabled = { "s2s" }',
        f'log = {{ info = "{shared / "prosody.log"}" }}',
        "",
    ]
    for c in cells:
        inc = _render_shared_vhost_cfg(c)
        lines.append(f'Include "{inc}"')
    cfg = shared / "prosody.cfg.lua"
    cfg.write_text("\n".join(lines) + "\n")
    return cfg


def _shared_vhost_accounting(cell: dict[str, Any]) -> dict[str, Any]:
    """Per-VirtualHost resource accounting for the shared Prosody degrade.

    The shared daemon keeps each cell's accounts/MAM in its own data dir; we
    report account count and on-disk bytes per cell so the controller can
    enforce budgets even in the shared-vhost mode (spec §4 degrade).
    """
    shared = _shared_xmpp_dir()
    ddir = _shared_vhost_data_dir(cell)
    out: dict[str, Any] = {"cell": cell["id"], "data_dir": str(ddir),
                           "accounts": 0, "bytes": 0}
    if not ddir.is_dir():
        return out
    total = 0
    for p in ddir.rglob("*"):
        try:
            if p.is_file():
                total += p.stat().st_size
        except OSError:
            continue
    out["bytes"] = total
    # Prosody 13 stores accounts as <data>/<encoded host>/accounts/<user>.dat
    acc_dir = ddir / "accounts"
    if acc_dir.is_dir():
        out["accounts"] = sum(1 for p in acc_dir.glob("*.dat")
                              if p.is_file())
    return out


def _shared_vhost_budget_check(cell: dict[str, Any]) -> dict[str, Any]:
    """Per-VirtualHost budget check for the shared-vhost Prosody degrade.

    Compares the cell's shared data dir accounting (accounts, bytes) against
    the cell's `xmpp.shared_accounts_max` / `xmpp.shared_bytes_max` budget.
    Returns {"ok", "reason": "budget_exceeded"|None, ...}; the caller decides
    whether to enforce (refuse start) or just record (degrade contract).
    """
    rec = _shared_vhost_accounting(cell)
    xmpp = cell.get("xmpp") or {}
    acc_max = int(xmpp.get("shared_accounts_max", 50) or 0)
    bytes_max = int(xmpp.get("shared_bytes_max", 100 * 1024 * 1024) or 0)
    over = []
    if acc_max and rec["accounts"] > acc_max:
        over.append("accounts")
    if bytes_max and rec["bytes"] > bytes_max:
        over.append("bytes")
    ok = not over
    return {"ok": ok, "reason": None if ok else "budget_exceeded",
            "over": over, "accounts": rec["accounts"],
            "accounts_max": acc_max, "bytes": rec["bytes"],
            "bytes_max": bytes_max}


def _shared_vhost_record_accounting(cells: list[dict[str, Any]]) -> None:
    """Persist per-cell shared-vhost accounting + budget check into cell.json."""
    for c in cells:
        rec = _shared_vhost_accounting(c)
        try:
            c.setdefault("xmpp", {})["shared_accounting"] = rec
            c["xmpp"]["shared_budget"] = _shared_vhost_budget_check(c)
            _write_cell(c["id"], c)
        except Exception:
            pass


def comms_shared_vhost(args) -> int:
    """`cell comms shared-vhost [status|render|start|stop]` — the host-level
    shared Prosody daemon used by cells in `xmpp.mode = shared-vhost`."""
    sub = getattr(args, "cell_sub2", None) or "status"
    shared = _shared_xmpp_dir()
    cells = _shared_vhost_cells()
    cfg = render_shared_prosody_cfg()
    if sub in ("status", "render"):
        _shared_vhost_record_accounting(cells)
        print(json.dumps({"config": str(cfg),
                          "cells": [c["id"] for c in cells],
                          "count": len(cells),
                          "accounting": [
                              _shared_vhost_accounting(c) for c in cells],
                          "budgets": [
                              _shared_vhost_budget_check(c) for c in cells]},
                         indent=2))
        return 0
    if sub == "start":
        pidf = shared / "prosody.pid"
        if pidf.exists():
            try:
                os.kill(int(pidf.read_text().strip()), 0)
                print(json.dumps({"ok": True, "already_running": True}))
                return 0
            except Exception:
                pass
        p = subprocess.Popen([_prosody_bin(), "--config", str(cfg), "-F"],
                             stdout=open(shared / "prosody.out.log", "ab"),
                             stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL,
                             start_new_session=True)
        pidf.write_text(f"{p.pid}\n")
        print(json.dumps({"ok": True, "pid": p.pid, "config": str(cfg)}))
        return 0
    if sub == "check":
        missing = []
        prosody = None
        try:
            prosody = _prosody_bin()
        except Exception:
            prosody = None
        if not prosody:
            missing.append("prosody binary not found on PATH")
        try:
            (shared / "data").mkdir(parents=True, exist_ok=True)
            test = shared / "data" / ".write-test"
            test.write_text("ok")
            test.unlink()
        except OSError as e:
            missing.append(f"shared data dir not writable: {e}")
        print(json.dumps({"ok": not missing, "prosody": prosody,
                          "config": str(cfg), "shared_dir": str(shared),
                          "cells": [c["id"] for c in cells],
                          "missing": missing}, indent=2))
        return 0 if not missing else 1
    if sub == "stop":
        pidf = shared / "prosody.pid"
        if pidf.exists():
            try:
                os.kill(int(pidf.read_text().strip()), 15)
            except Exception:
                pass
            pidf.unlink(missing_ok=True)
        print(json.dumps({"ok": True, "stopped": True}))
        return 0
    raise SystemExit("agentctl cell comms shared-vhost: status|render|check|start|stop")


def _render_prosody_cfg(cell: dict[str, Any], isolated: bool | None = None) -> Path:
    cdir = _cell_dir(cell["id"])
    if isolated is None:
        isolated = _isolation_active(cell)
    if (cell.get("xmpp") or {}).get("mode") == "shared-vhost":
        return _render_shared_vhost_cfg(cell)
    tpl = (_checkout_root() / "spec" / "templates" /
           "prosody.cell.cfg.lua").read_text()
    domain = cell["xmpp"]["domain"]
    c2s = (PORT_C2S + 5222) if isolated else cell["ports"]["xmpp_c2s"]
    comp = (PORT_COMPONENT + 5347) if isolated else (
        cell["port_base"] + PORT_COMPONENT)
    cfg = (tpl
           .replace("{{CELL_ID}}", cell["id"])
           .replace("{{DOMAIN}}", domain)
           .replace("{{DATA_DIR}}", str(cdir / "comms" / "prosody" / "data"))
           .replace("{{PIDFILE}}", str(cdir / "comms" / "prosody" / "prosody.pid"))
           .replace("{{C2S_PORT}}", str(c2s))
           .replace("{{COMPONENT_PORT}}", str(comp)))
    out = cdir / "comms" / "prosody" / "prosody.cfg.lua"
    out.write_text(cfg)
    return out


def _port_open(port: int, host: str = "127.0.0.1", timeout: float = 0.5) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


# --- isolation boundary (spec/cell.md §4) -----------------------------------

# Directories never visible inside a cell's mount namespace. A cell sees the
# immutable OS + toolchain (`/usr`, `/bin`, `/nix`, …) read-only, its own root
# read-write at the same path, and a private tmpfs `/tmp`.
CELL_MASK_DIRS = ("/home", "/root")


def _setpriv_args(uid: int, gid: int) -> list[str]:
    """Spec §4 principal drop: dedicated UID/GID, no groups, no new privs,
    all capability sets cleared (closes the 'cell spawns its own setpriv'
    hole in the one-tier-per-level rule)."""
    return [
        "setpriv", f"--reuid={uid}", f"--regid={gid}", "--clear-groups",
        "--no-new-privs", "--inh-caps=-all", "--ambient-caps=-all",
        "--bounding-set=-all", "--",
    ]


def _cell_netns_path(cell: dict[str, Any]) -> Path:
    """The root-provisioned named netns for the cell (provision-cell.sh)."""
    return Path("/run/netns") / f"cell-{cell['id']}"


def _egress_netns_ready(cell: dict[str, Any]) -> bool:
    """True when the cell has an allowlisted egress path to join.

    `network.egress` entries are materialised by the root-owned
    provision-cell.sh (veth to bridge agentctl-cells0 + per-cell nftables
    output allowlist inside the named netns cell-<id>).  The cell process
    only uses that netns when the allowlist was actually applied AND the
    named netns exists.  Without root (the tier-1 default) there is no
    named netns: the cell keeps bwrap's private loopback-only netns.
    """
    net = cell.get("network") or {}
    if not net.get("egress"):
        return False
    if net.get("egress_state") != "applied":
        return False
    return _cell_netns_path(cell).exists()


def _netns_enter_argv(cell: dict[str, Any], argv: list[str]) -> list[str]:
    """Run argv inside the cell's root-provisioned named netns.

    A non-root controller cannot setns into a root-owned netns; the root
    provisioning step installs a per-cell sudoers rule for exactly
    `nsenter --net=/run/netns/cell-<id> -- *`, so the controller invokes it
    through `sudo -n` when it is not root.
    """
    nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
    enter = [nsenter, f"--net={_cell_netns_path(cell)}", "--", *argv]
    if os.geteuid() != 0 and shutil.which("sudo"):
        return ["sudo", "-n", *enter]
    return enter


def _bwrap_isolation_args(cell: dict[str, Any]) -> list[str]:
    """bubblewrap arguments for a cell process: private mount, pid, ipc, uts
    and network namespaces.

    * `--unshare-net` gives the cell its own loopback-only network stack
      (new netns: `lo` up, no route to host loopback, siblings unreachable
      even at identical ports). This is the tier-1 (same-UID) realisation of
      the named netns `cell-<id>`; the tier-2 (service-account) principal
      enters the root-created named netns via `nsenter` instead.
    * `--unshare-user` is only used when unprivileged (no root to create a
      mount namespace directly); the cell then runs as the controller UID.
    * `--unshare-pid` hides the host process table and gives the cell a
      reaping init.
    * `--ro-bind / /` mounts the OS/toolchain read-only; `/home` and `/root`
      are masked with empty tmpfs; `/tmp` is a private tmpfs; the cell root
      is bound read-write at its own path.
    """
    cdir = str(_cell_dir(cell["id"]))
    # When the process will be entered through the scoped `sudo -n nsenter`
    # rule (egress netns), it actually runs as root: do not add a user
    # namespace (a userns root could not traverse the controller's home).
    via_sudo = (os.geteuid() != 0 and _egress_netns_ready(cell)
                and shutil.which("sudo") is not None)
    unprivileged = os.geteuid() != 0 and not via_sudo
    # NOTE: no --die-with-parent: the supervisor must outlive the short-lived
    # agentctl invocation that started it (it is stopped explicitly via its
    # pidfile / `cell stop` / `cell destroy`).
    # With a provisioned egress allowlist the process joins the named netns
    # cell-<id> (veth + nft allowlist) instead of a fresh loopback-only one.
    args = ["--unshare-pid", "--unshare-ipc", "--unshare-uts"]
    if not _egress_netns_ready(cell):
        args.append("--unshare-net")
    args.append("--new-session")
    if unprivileged:
        args.insert(0, "--unshare-user")
    args += ["--ro-bind", "/", "/"]
    if Path("/nix").exists():
        args += ["--ro-bind", "/nix", "/nix"]
    for d in CELL_MASK_DIRS:
        args += ["--tmpfs", d]
    args += ["--tmpfs", "/tmp", "--proc", "/proc", "--dev", "/dev"]
    # The cell's controller scripts (supervisor, tools) live in the checkout,
    # which may sit under a masked /home; expose it read-only.
    ck = str(_checkout_root())
    cur = ""
    for part in [p for p in ck.split("/") if p][:-1]:
        cur += "/" + part
        args += ["--perms", "0755", "--dir", cur]
    args += ["--ro-bind", ck, ck]
    # The DSH runtime (node + dsh + its node_modules) may live under the
    # masked home; expose the runtime tree read-only so the cell can launch
    # DSH from it (spec §6: DSH is the engine at every level).
    rt = _dsh_runtime_dir()
    if rt is not None:
        rts = str(rt)
        cur = ""
        for part in [p for p in rts.split("/") if p][:-1]:
            cur += "/" + part
            args += ["--perms", "0755", "--dir", cur]
        args += ["--ro-bind", rts, rts]
    # The staged msgboard package may live under a masked path (e.g. a test
    # root under /tmp, or the controller's home); bind it read-only so the
    # cell can run it.
    stage = _msgboard_stage_dir()
    if stage.is_dir():
        sts = str(stage)
        cur = ""
        for part in [p for p in sts.split("/") if p][:-1]:
            cur += "/" + part
            args += ["--perms", "0755", "--dir", cur]
        args += ["--ro-bind", sts, sts]
    # The cell root is bound rw at its own path. Its ancestors (cells/, the
    # checkout, the user's home) may be masked above, so recreate the chain
    # as empty dirs first (bwrap creates missing parents of a bind target).
    parts = [p for p in cdir.split("/") if p]
    cur = ""
    for part in parts[:-1]:
        cur += "/" + part
        args += ["--perms", "0755", "--dir", cur]
    args += ["--bind", cdir, cdir]
    return args


def _seccomp_supported() -> bool:
    """True when bwrap + the BPF helper are available (seccomp can apply)."""
    if not shutil.which("bwrap"):
        return False
    try:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import cell_seccomp  # noqa: F401
        return len(cell_seccomp.build_program()) > 0
    except Exception:
        return False


# --- tier-2 controller access (diagnosis before start) ----------------------

def _cell_sudoers_path(cell_id: str) -> Path:
    """Per-cell sudoers rule installed by provision-cell.sh (root-owned)."""
    return Path("/etc/sudoers.d") / f"agentctl-cell-{cell_id}"


def _cell_provision_cmd(cell_id: str) -> str:
    """The exact root command that fixes tier-2 controller access."""
    return (f"sudo {_checkout_root() / 'scripts' / 'provision-cell.sh'} "
            f"--apply --cell {cell_id}")


def _tier2_controller_access(cell: dict[str, Any]) -> dict[str, Any]:
    """Cheap (no sudo) tier-2 controller-access check.

    A non-root controller can only drive a tier-2 (service-account) cell when
    the root provisioning step has (a) made the controller user the owner of
    the cell tree (so the controller can read/write cell.json and the run/
    control channel) and (b) installed the per-cell sudoers rule allowing
    `nsenter --net=/run/netns/cell-<id> -- *`.  Both are checked with a stat
    and an existence test; nothing is executed.
    """
    cid = cell["id"]
    cdir = _cell_dir(cid)
    me = os.geteuid()
    owner: int | None = None
    try:
        owner = os.stat(cdir).st_uid
    except OSError:
        owner = None
    owns_tree = owner == me
    sudoers = _cell_sudoers_path(cid)
    try:
        sudoers_exists = sudoers.exists()
        # a rule that exists but cannot be read (mode 0440, other user) is
        # still present; only an unreadable *and* missing file is absent.
        sudoers_readable = sudoers_exists and os.access(sudoers, os.R_OK)
    except OSError:
        sudoers_exists = False
        sudoers_readable = False
    missing: list[str] = []
    if not owns_tree:
        missing.append("tree_owner")
    if not sudoers_exists:
        missing.append("sudoers_rule")
    return {
        "required": cell.get("tier") == "service-account" and me != 0,
        "controller_uid": me,
        "cell_dir": str(cdir),
        "tree_owner_uid": owner,
        "owns_tree": owns_tree,
        "sudoers_path": str(sudoers),
        "sudoers_rule": sudoers_exists,
        "sudoers_readable": sudoers_readable,
        "missing": missing,
        "ok": not missing,
    }


def _tier2_access_error(cell: dict[str, Any], verb: str) -> str | None:
    """Message for a tier-2 access gap, or None when access is sufficient.

    Cheap precheck before `cell start` / `cell bootstrap`: a non-root
    controller needs the root provisioning step to have made it the owner of
    the cell tree and installed the per-cell sudoers rule. Without that the
    failure would otherwise surface deep inside comms start.
    """
    if cell.get("tier") != "service-account" or os.geteuid() == 0:
        return None
    acc = _tier2_controller_access(cell)
    if acc["ok"]:
        return None
    cid = cell["id"]
    missing = ", ".join(acc["missing"])
    return (f"cell {cid} is tier-2 (service-account) but the controller user "
            f"(uid {acc['controller_uid']}) lacks provisioned access "
            f"(missing {missing}); cannot {verb}. Run the root provisioning "
            f"step first:\n  {_cell_provision_cmd(cid)}\n"
            f"Then re-check: agentctl cell provision {cid} --check")


def _tier2_access_gate(cell: dict[str, Any], verb: str) -> int | None:
    """Emit the structured needs_root error when the cheap precheck fails."""
    msg = _tier2_access_error(cell, verb)
    if msg is None:
        return None
    return _err(msg, "needs_root", rc=_needs_root())


def _tier2_sudo_enter_ok(cell: dict[str, Any], timeout: int = 5) -> bool:
    """True when `sudo -n nsenter --net=/run/netns/cell-<id> -- true` works.

    This is the exact capability the controller needs to enter the cell's
    netns; it is run with -n (never prompts) and a short timeout. Root needs
    no sudo and is reported as True.
    """
    if os.geteuid() == 0:
        return True
    if shutil.which("sudo") is None:
        return False
    nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
    try:
        r = subprocess.run(
            ["sudo", "-n", nsenter, f"--net={_cell_netns_path(cell)}", "--",
             "true"],
            capture_output=True, text=True, timeout=timeout)
        return r.returncode == 0
    except Exception:
        return False


def _cell_chown(cell: dict[str, Any], paths: list[Path]) -> None:
    """Give the cell UID ownership of controller-created paths (tier-2).

    The unprivileged controller cannot chown to the cell UID; the scoped
    `sudo -n nsenter` rule for the cell netns runs a root command, so use it
    for the chown. No-op for tier-1 or when we are already root.
    """
    if cell.get("tier") != "service-account" or os.geteuid() == 0:
        return
    if not _egress_netns_ready(cell) or shutil.which("sudo") is None:
        return
    try:
        uid, gid = int(cell["uid"]), int(cell["gid"])
        ctl = os.geteuid()
        argv = ["chown", "-R", f"{ctl}:{gid}", *[str(p) for p in paths]]
        r = subprocess.run(
            ["sudo", "-n", shutil.which("nsenter") or "/usr/bin/nsenter",
             f"--net={_cell_netns_path(cell)}", "--", *argv],
            capture_output=True, text=True, timeout=30)
        if r.returncode == 0:
            argv2 = ["chmod", "-R", "u=rwX,g=rwX,o=", *[str(p) for p in paths]]
            subprocess.run(
                ["sudo", "-n", shutil.which("nsenter") or "/usr/bin/nsenter",
                 f"--net={_cell_netns_path(cell)}", "--", *argv2],
                capture_output=True, text=True, timeout=30)
    except Exception:
        pass


def _ensure_cell_run_dir(cell: dict[str, Any]) -> Path:
    """Create the cell's run/ dir, group-writable for a tier-2 cell.

    The supervisor runs as the cell account and creates run/control; the
    controller (owner of run/) is not in the cell group, so it cannot chgrp
    it: rely on the provisioning step having made the dir group-writable, or
    open it up for the cell account when we own it.
    """
    run = _cell_dir(cell["id"]) / "run"
    run.mkdir(parents=True, exist_ok=True)
    if cell.get("tier") == "service-account":
        try:
            os.chmod(run, 0o770)
            os.chown(run, -1, int(cell.get("gid") or 0))
        except Exception:
            pass
    return run


def _seccomp_fd(cell: dict[str, Any]) -> int | None:
    """Write the cell seccomp BPF and return an open fd for bwrap --seccomp."""
    try:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import cell_seccomp
    except Exception:
        return None
    cdir = _cell_dir(cell["id"])
    run = _ensure_cell_run_dir(cell)
    bpf = run / "seccomp.bpf"
    try:
        cell_seccomp.write_program(str(bpf))
        return os.open(bpf, os.O_RDONLY)
    except Exception:
        return None


def _wrap_cell_argv(cell: dict[str, Any], argv: list[str],
                    seccomp_fd: int | None = None) -> list[str]:
    """Apply the isolation boundary to a cell process argv.

    tier 1 (same-uid): bwrap unprivileged (user+mount+pid+net ns), runs as
    the controller UID. tier 2 (service-account): bwrap as root sets up the
    mount namespace, then setpriv drops to the cell UID/GID with all
    capability sets cleared. With a seccomp fd the cell cannot unshare /
    mount / pivot_root / setns / chroot (spec §4).
    """
    if not _isolation_active(cell):
        return list(argv)
    bwrap = shutil.which("bwrap") or "bwrap"
    inner = list(argv)
    if cell.get("tier") == "service-account":
        # Tier-2: remount /proc with hidepid=2 as root (before setpriv drops
        # privileges), then exec the cell command as the cell principal.
        sp = _setpriv_args(int(cell["uid"]), int(cell["gid"]))
        inner = ["/bin/sh", "-c",
                 'mount -o remount,hidepid=2 /proc 2>/dev/null || true; '
                 'exec "$@"', "cell-pre", *sp, *inner]
    args = _bwrap_isolation_args(cell)
    via_sudo = (os.geteuid() != 0 and _egress_netns_ready(cell)
                and shutil.which("sudo") is not None)
    seccomp_path = None
    if seccomp_fd is not None:
        if via_sudo:
            # sudo closes inherited fds; reopen the BPF file inside and
            # hand it to bwrap as fd 3.
            try:
                seccomp_path = os.readlink(f"/proc/self/fd/{seccomp_fd}")
            except Exception:
                seccomp_path = None
            if seccomp_path is not None:
                args += ["--seccomp", "3"]
        else:
            args += ["--seccomp", str(seccomp_fd)]
    wrapped = [bwrap, *args, "--", *inner]
    if via_sudo and seccomp_path is not None:
        nsenter = shutil.which("nsenter") or "/usr/bin/nsenter"
        import shlex
        return ["sudo", "-n", nsenter, f"--net={_cell_netns_path(cell)}", "--",
                "/bin/sh", "-c",
                f'exec "$@" 3<{shlex.quote(seccomp_path)}', "cell-seccomp",
                *wrapped]
    if _egress_netns_ready(cell):
        return _netns_enter_argv(cell, wrapped)
    return wrapped


def _isolation_active_ports(cell: dict[str, Any]) -> bool:
    return _isolation_active(cell)


def _isolation_active(cell: dict[str, Any]) -> bool:
    """Whether cell processes get the namespace isolation (bwrap) layer."""
    pol = (cell.get("network") or {}).get("policy", "loopback-only")
    if pol == "none":
        return False
    return shutil.which("bwrap") is not None


def _cell_cgroup_path(cell: dict[str, Any]) -> Path | None:
    rel = (cell.get("cgroup") or {}).get("path")
    if not rel:
        return None
    name = str(rel).split("/")[-1]
    for cand in (Path("/sys/fs/cgroup/agentctl-cells") / name,
                 Path("/sys/fs/cgroup") / rel):
        if cand.is_dir():
            return cand
    return None


def _session_budget_check(cell: dict[str, Any], requested_sessions: int,
                          session_memory_bytes: int = 4 * 1024 ** 3
                          ) -> dict[str, Any]:
    """Controller-side sessions-sum <= cell cap check (spec §4).

    Defaults: cell 8G, session 4G (both from cell.json / spec). Returns
    {"ok": bool, "reason": "budget_exceeded"|None, ...}. Enforcement is
    recorded even when the cgroup itself is not writable (degrade contract).
    """
    mem_str = str((cell.get("cgroup") or {}).get("memory_max", "8G"))
    mult = {"K": 1024, "M": 1024 ** 2, "G": 1024 ** 3, "T": 1024 ** 4}
    try:
        if mem_str and mem_str[-1] in mult and mem_str[:-1].isdigit():
            cell_cap = int(mem_str[:-1]) * mult[mem_str[-1]]
        else:
            cell_cap = int(mem_str)
    except Exception:
        cell_cap = 8 * 1024 ** 3
    need = requested_sessions * session_memory_bytes
    ok = need <= cell_cap
    return {"ok": ok, "reason": None if ok else "budget_exceeded",
            "requested_sessions": requested_sessions,
            "session_memory_bytes": session_memory_bytes,
            "cell_memory_max": cell_cap, "needed": need}


def _isolation_record(cell: dict[str, Any]) -> dict[str, Any]:
    """What isolation is actually applied for this cell's processes."""
    active = _isolation_active(cell)
    tier = cell.get("tier", "same-uid")
    rec: dict[str, Any] = {
        "mount_ns": active, "pid_ns": active, "net_ns": active,
        "loopback_only": active, "tmp_private": active,
        "masked": list(CELL_MASK_DIRS) if active else [],
        "ro_root": active,
        "setpriv": tier == "service-account" and active,
        "cgroup": bool((cell.get("cgroup") or {}).get("applied")),
        "seccomp": bool(active and _seccomp_supported()),
        # /proc hidepid=2 is remounted by the tier-2 root pre-exec; the
        # unprivileged tier gets a private pid ns (it cannot see host pids).
        "hidepid": ("2" if (active and tier == "service-account")
                    else ("pidns" if active else None)),
    }
    if not active:
        rec["caveat"] = ("isolation unavailable (bwrap missing or "
                         "network.policy=none); cell runs unconfined")
    return rec


def _record_isolation(cell: dict[str, Any]) -> dict[str, Any]:
    rec = _isolation_record(cell)
    cell.setdefault("isolation", {}).update(rec)
    return rec


def _netns_is_loopback_only(netns_proc: Path) -> tuple[bool, str]:
    """Verify a network namespace has only loopback and no route out.

    Inspects `/proc/<pid>/net/dev` (interfaces) and `/proc/<pid>/net/route`
    inside the namespace: anything other than `lo` or a default route means
    the cell could reach host/sibling services → refuse (no silent shared-net
    fallback, spec §4).
    """
    try:
        devs = (netns_proc / "dev").read_text()
        route = (netns_proc / "route").read_text()
    except OSError as e:
        return False, f"cannot read netns state: {e}"
    ifaces = []
    for line in devs.splitlines()[2:]:
        name = line.split(":", 1)[0].strip()
        if name:
            ifaces.append(name)
    extra = [i for i in ifaces if i != "lo"]
    if extra:
        return False, f"non-loopback interfaces present: {extra}"
    for line in route.splitlines():
        cols = line.split()
        if cols and cols[0] != "Iface":
            return False, f"route present: {line.strip()}"
    return True, "loopback-only"


def _supervisor_bin() -> str:
    return str(Path(__file__).resolve().parent / "cell_supervisor.py")


def _cell_cgroup_dir(cell: dict[str, Any]) -> Path | None:
    """The cell's cgroup slice dir if it exists (spec §4)."""
    rec = cell.get("cgroup") or {}
    rel = rec.get("path")
    if not rel:
        return None
    # cell.json stores "agentctl-cells.slice/cell-<id>.slice"; on disk the
    # provision script creates /sys/fs/cgroup/agentctl-cells/<slice>.
    name = str(rel).split("/")[-1]
    for cand in (Path("/sys/fs/cgroup/agentctl-cells") / name,
                 Path("/sys/fs/cgroup") / rel):
        if cand.is_dir():
            return cand
    return None


def _supervisor_argv(cell: dict[str, Any],
                     services: list[tuple[str, list[str]]]
                     ) -> tuple[list[str], int | None]:
    """argv that launches the cell supervisor (inside the sandbox) running
    the given services as children of one process — so they share the cell's
    single netns/mount ns/pid ns (spec §4/§5)."""
    cdir = _cell_dir(cell["id"])
    py = "/usr/bin/python3" if Path("/usr/bin/python3").exists() else "python3"
    cg = _cell_cgroup_dir(cell)
    sup: list[str] = [py, _supervisor_bin(), "--run", str(cdir),
                      "--log", str(cdir / "run" / "supervisor.log")]
    if cg is not None and cg.is_dir():
        sup += ["--cgroup", str(cg)]
    for name, cmd in services:
        sup += ["--service", name, "--", *cmd]
    fd = _seccomp_fd(cell)
    if fd is not None:
        try:
            argv = _wrap_cell_argv(cell, sup, seccomp_fd=fd)
        except Exception:
            os.close(fd)
            fd = None
            argv = _wrap_cell_argv(cell, sup)
    else:
        argv = _wrap_cell_argv(cell, sup)
    return argv, fd


def _pid_tree(root_pid: int) -> list[int]:
    """The pid and all its descendants (via /proc/<pid>/task/*/children)."""
    out: list[int] = []
    seen: set[int] = set()
    stack = [root_pid]
    while stack:
        pid = stack.pop()
        if pid in seen:
            continue
        seen.add(pid)
        out.append(pid)
        try:
            for tid in os.listdir(f"/proc/{pid}/task"):
                ch = Path(f"/proc/{pid}/task/{tid}/children").read_text()
                stack.extend(int(x) for x in ch.split())
        except OSError:
            pass
    return out


def _place_in_cgroup(cell: dict[str, Any], pid: int) -> bool:
    """Write a pid into the cell's cgroup slice (controller-side, root)."""
    cg = _cell_cgroup_dir(cell)
    if cg is None:
        return False
    try:
        with open(cg / "cgroup.procs", "a") as f:
            f.write(f"{pid}\n")
        return True
    except OSError:
        return False


def _cell_cgroup_pids(cell: dict[str, Any]) -> list[int]:
    cg = _cell_cgroup_dir(cell)
    if cg is None:
        return []
    try:
        return [int(x) for x in (cg / "cgroup.procs").read_text().split()]
    except OSError:
        return []


def _spawn_supervisor(cell: dict[str, Any],
                      services: list[tuple[str, list[str]]],
                      env: dict[str, str] | None = None) -> int:
    """Start the cell supervisor detached; returns the sandbox pid."""
    cdir = _cell_dir(cell["id"])
    run = cdir / "run"
    run.mkdir(parents=True, exist_ok=True)
    if cell.get("tier") == "service-account":
        # the supervisor runs as the cell UID (setpriv): its run/control/probe
        # dirs must be owned by the cell so it can create them and read ctl.
        # A non-root controller cannot chown to the cell UID: only create the
        # dirs when we are root; otherwise leave them to the supervisor,
        # which can create them in the group-writable run/ dir.
        try:
            uid, gid = int(cell["uid"]), int(cell["gid"])
            dirs = (run, run / "control", run / "control" / "add",
                    run / "control" / "stop", run / "control" / "done",
                    run / "probes")
            for d in dirs:
                d.mkdir(parents=True, exist_ok=True)
            if os.geteuid() == 0:
                for d in dirs:
                    os.chown(d, uid, gid)
            else:
                _cell_chown(cell, [run, run / "probes"])
        except Exception:
            pass
    lf = open(run / "supervisor.out.log", "ab")
    argv, sfd = _supervisor_argv(cell, services)
    p = subprocess.Popen(argv,
                         stdout=lf, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, start_new_session=True,
                         env=env, pass_fds=(sfd,) if sfd is not None else ())
    if sfd is not None:
        try:
            os.close(sfd)
        except OSError:
            pass
    # Host-side pid of the sandbox process (the supervisor inside has its
    # own namespace-local pid in run/supervisor.inner.pid).
    (run / "supervisor.pid").write_text(f"{p.pid}\n")
    # Place the sandbox (bwrap -> setpriv -> supervisor -> services) into the
    # cell cgroup. The supervisor cannot write the root-owned cgroup.procs
    # itself, so the controller does it for every process in the tree.
    if _cell_cgroup_dir(cell) is not None:
        # bwrap spawns the supervisor a moment after fork; re-scan until the
        # whole tree (bwrap -> setpriv -> supervisor -> services) is in.
        deadline = time.time() + 6.0
        last = -1
        while time.time() < deadline:
            for dpid in _pid_tree(p.pid):
                _place_in_cgroup(cell, dpid)
            n = len(_cell_cgroup_pids(cell))
            if n > last:
                last = n
            time.sleep(0.15)
    return p.pid


def _supervisor_alive(cdir: Path) -> bool:
    sup = cdir / "run" / "supervisor.pid"
    if not sup.exists():
        return False
    try:
        pid = int(sup.read_text().strip())
        os.kill(pid, 0)
        return True
    except Exception:
        return False


def _supervisor_ctl(cell: dict[str, Any], action: str, name: str,
                    cmd: list[str] | None = None,
                    env: dict[str, str] | None = None,
                    timeout: float = 15.0) -> bool:
    """Ask the running cell supervisor to add/stop a service (same netns)."""
    cdir = _cell_dir(cell["id"])
    ctl = cdir / "run" / "control"
    (ctl / "add").mkdir(parents=True, exist_ok=True)
    (ctl / "stop").mkdir(parents=True, exist_ok=True)
    (ctl / "done").mkdir(parents=True, exist_ok=True)
    fname = f"{action}-{name}-{secrets.token_hex(4)}.json"
    req = ctl / action / fname
    if action == "add":
        payload: dict[str, Any] = {"name": name, "cmd": cmd or []}
        if env is not None:
            payload["env"] = env
        req.write_text(json.dumps(payload))
    else:
        req.write_text(name)
    done = ctl / "done" / fname
    deadline = time.time() + timeout
    while time.time() < deadline:
        if done.exists():
            ok = done.read_text().strip() == "ok"
            done.unlink(missing_ok=True)
            if ok and action == "add":
                # place the newly spawned service (and descendants) in the
                # cell cgroup too
                for dpid in _pid_tree(int((cdir / "run" / "supervisor.pid")
                                          .read_text().strip())
                                      if (cdir / "run" / "supervisor.pid")
                                      .exists() else 0):
                    _place_in_cgroup(cell, dpid)
            return ok
        time.sleep(0.05)
    return False


def _spawn_logged(argv: list[str], log_path: Path, pidfile: Path,
                   env: dict[str, str] | None = None,
                   cell: dict[str, Any] | None = None) -> int:
    """Start a detached child, record its pid, return it.

    With a cell, the child runs inside the cell's isolation boundary (mount,
    pid and loopback-only network namespaces; tier-2 principals additionally
    drop to the cell UID/GID via setpriv). The boundary is applied *before*
    exec, so the service never runs outside its namespaces.
    """
    log_path.parent.mkdir(parents=True, exist_ok=True)
    lf = open(log_path, "ab")
    cmd = _wrap_cell_argv(cell, argv) if cell is not None else list(argv)
    p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, start_new_session=True,
                         env=env)
    pidfile.parent.mkdir(parents=True, exist_ok=True)
    pidfile.write_text(f"{p.pid}\n")
    return p.pid


def _wait_port(port: int, secs: float = 10.0,
               cell: dict[str, Any] | None = None) -> bool:
    """Wait until a TCP port answers on the host loopback, or — when the
    process runs inside the cell's private netns — inside that netns."""
    deadline = time.time() + secs
    while time.time() < deadline:
        if cell is not None and _isolation_active(cell):
            if _cell_port_open(cell, port):
                return True
        elif _port_open(port):
            return True
        time.sleep(0.25)
    return False


def _cell_exec_argv(cell: dict[str, Any], cmd: list[str]) -> list[str]:
    """argv that runs `cmd` inside the cell's isolation boundary (one-shot).

    For the isolated tier this is a *fresh* netns per invocation, so it can
    only be used for namespace-local checks (filesystem masking, /proc,
    capability drop) — not to reach services running in the cell's own netns.
    """
    return _wrap_cell_argv(cell, cmd)


def _cell_service_probe(cell: dict[str, Any], script: str,
                        timeout: float = 5.0) -> subprocess.CompletedProcess:
    """Run a probe script inside the same netns as the cell's services.

    The cell's services run under the supervisor in one sandbox. To probe a
    port that only exists in that netns, the controller drops a probe request
    into the cell's `run/probes/<id>/`; the supervisor executes it as a child
    (same namespaces) and writes stdout/rc back.
    """
    cdir = _cell_dir(cell["id"])
    run = cdir / "run"
    probes = run / "probes"
    probes.mkdir(parents=True, exist_ok=True)
    req = probes / f"p-{os.getpid()}-{secrets.token_hex(3)}"
    req.mkdir()
    (req / "cmd").write_text(script)
    if cell.get("tier") == "service-account":
        try:
            os.chown(req, int(cell["uid"]), int(cell["gid"]))
            os.chmod(req, 0o700)
        except Exception:
            # non-root controller: let the cell UID write out/rc into the
            # probe dir (the probe runs in the supervisor's process).
            try:
                os.chmod(req, 0o777)
            except OSError:
                pass
    out = req / "out"
    rc = req / "rc"
    deadline = time.time() + timeout
    while time.time() < deadline:
        if rc.exists():
            break
        time.sleep(0.05)
    try:
        stdout = out.read_text() if out.exists() else ""
        code = int(rc.read_text().strip()) if rc.exists() else 124
    except Exception:
        stdout, code = "", 124
    finally:
        shutil.rmtree(req, ignore_errors=True)
    return subprocess.CompletedProcess([script], code, stdout, "")


def _cell_port_open(cell: dict[str, Any], port: int,
                    host: str = "127.0.0.1", timeout: float = 0.5) -> bool:
    """Probe a TCP port from inside the cell's netns (via its supervisor)."""
    script = (f"import socket\ntry:\n socket.create_connection("
              f"({host!r},{port}),{timeout}); print('open')\n"
              f"except OSError: print('closed')")
    r = _cell_service_probe(cell, script, timeout=timeout + 5)
    return "open" in r.stdout


def _cell_http_get(cell: dict[str, Any], port: int, path: str,
                   timeout: float = 3.0,
                   token: str | None = None) -> Any:
    """GET a JSON endpoint from inside the cell's netns (via its supervisor)."""
    hdr = {"Authorization": f"Bearer {token}"} if token else {}
    script = (f"import json,urllib.request,sys\n"
              f"req=urllib.request.Request('http://127.0.0.1:{port}{path}',"
              f"headers={hdr!r})\n"
              f"with urllib.request.urlopen(req,timeout={timeout}) as r: "
              f"sys.stdout.write(r.read().decode())")
    r = _cell_service_probe(cell, script, timeout=timeout + 5)
    if r.returncode != 0:
        raise RuntimeError((r.stdout or "").strip()[-300:])
    return json.loads(r.stdout)


def _cell_http_post(cell: dict[str, Any], port: int, path: str,
                    body: dict[str, Any], timeout: float = 3.0,
                    token: str | None = None) -> Any:
    """POST JSON to an endpoint inside the cell's netns."""
    hdr = {"Content-Type": "application/json"}
    if token:
        hdr["Authorization"] = f"Bearer {token}"
    script = (f"import json,urllib.request,sys\n"
              f"req=urllib.request.Request('http://127.0.0.1:{port}{path}',"
              f"data=json.dumps({body!r}).encode(),headers={hdr!r})\n"
              f"with urllib.request.urlopen(req,timeout={timeout}) as r: "
              f"sys.stdout.write(r.read().decode())")
    r = _cell_service_probe(cell, script, timeout=timeout + 5)
    if r.returncode != 0:
        raise RuntimeError((r.stdout or "").strip()[-300:])
    return json.loads(r.stdout)


def _cell_http_delete(cell: dict[str, Any], port: int, path: str,
                      timeout: float = 3.0,
                      token: str | None = None) -> Any:
    """DELETE an endpoint inside the cell's netns."""
    hdr = {}
    if token:
        hdr["Authorization"] = f"Bearer {token}"
    script = (f"import urllib.request,sys\n"
              f"req=urllib.request.Request('http://127.0.0.1:{port}{path}',"
              f"headers={hdr!r},method='DELETE')\n"
              f"with urllib.request.urlopen(req,timeout={timeout}) as r: "
              f"sys.stdout.write(r.read().decode())")
    r = _cell_service_probe(cell, script, timeout=timeout + 5)
    if r.returncode != 0:
        raise RuntimeError((r.stdout or "").strip()[-300:])
    return json.loads(r.stdout)


def _msgboard_operator_token(cdir: Path) -> str | None:
    f = cdir / "comms" / "msgboard" / "board-data" / "operator.token"
    try:
        return f.read_text().strip() or None
    except OSError:
        return None


def _msgboard_messages(cell: dict[str, Any], channel: str,
                       limit: int = 200) -> list[dict[str, Any]]:
    """List a channel's messages via the msgboard API (inside the cell netns)."""
    _, mport = _comms_ports(cell)
    tok = _msgboard_operator_token(_cell_dir(cell["id"]))
    if not tok:
        return []
    try:
        chans = _cell_http_get(cell, mport, "/v1/channels", token=tok)
    except Exception:
        return []
    cid_ch = None
    for ch in (chans.get("channels") or []) if isinstance(chans, dict) else []:
        if ch.get("name") == channel:
            cid_ch = ch.get("id")
            break
    if cid_ch is None:
        return []
    try:
        data = _cell_http_get(cell, mport,
                              f"/v1/channels/{cid_ch}/messages?limit={limit}",
                              token=tok)
    except Exception:
        return []
    if isinstance(data, dict):
        return data.get("messages") or []
    return data if isinstance(data, list) else []


def _comms_ports(cell: dict[str, Any]) -> tuple[int, int]:
    """(c2s_port, msgboard_port) for this cell.

    Inside the cell's private netns every cell binds the same fixed loopback
    ports (spec §5); without the netns (tier-1 fallback) the per-cell
    port-base offsets are used.
    """
    iso = _isolation_active(cell)
    if iso:
        return 5222, 8080
    return cell["ports"]["xmpp_c2s"], cell["ports"]["msgboard"]


def _comms_audit(cid: str, action: str, detail: dict[str, Any]) -> None:
    """Append to the comms hash chain (spec/cell.md §5/§8)."""
    cdir = _cell_dir(cid)
    _chain_append(cdir / "comms" / "audit" / "comms.jsonl",
                  {"cell_id": cid, "actor": "cell-controller",
                   "action": action, "detail": detail})


def _msgboard_issue_agent_token(cell: dict[str, Any],
                                agent_name: str) -> str | None:
    """Issue a per-agent msgboard bearer token via an invite + /v1/join.

    Spec §5: agent bearer tokens via `/v1/join` (not the operator token,
    which stays controller-side only). The invite is created with the
    operator token, redeemed once for a named agent, and the resulting
    token is kept 0600 in the cell's `comms/msgboard/agent-tokens.json`.
    """
    cid = cell["id"]
    cdir = _cell_dir(cid)
    tok = _msgboard_operator_token(cdir)
    if not tok:
        return None
    _, mport = _comms_ports(cell)
    tokens_file = cdir / "comms" / "msgboard" / "agent-tokens.json"
    tokens: dict[str, Any] = {}
    if tokens_file.exists():
        try:
            tokens = json.loads(tokens_file.read_text())
        except Exception:
            tokens = {}
    if tokens.get(agent_name, {}).get("token"):
        return tokens[agent_name]["token"]
    try:
        inv = _cell_http_post(
            cell, mport, "/v1/invites",
            {"kind": "agent", "agent_name": agent_name,
             "agent_handle": agent_name, "role": "member",
             "max_uses": 1, "label": f"cell {cid} {agent_name}"},
            token=tok)
    except Exception:
        return None
    code = inv.get("code") if isinstance(inv, dict) else None
    if not code:
        return None
    try:
        joined = _cell_http_post(cell, mport, "/v1/join",
                                 {"code": code, "name": agent_name})
    except Exception:
        return None
    new_tok = joined.get("token") if isinstance(joined, dict) else None
    if not new_tok:
        return None
    tokens[agent_name] = {"token": new_tok,
                          "principal": (joined.get("principal") or {}).get("id")
                          if isinstance(joined, dict) else None,
                          "issued_at": _now()}
    tokens_file.parent.mkdir(parents=True, exist_ok=True)
    tokens_file.write_text(json.dumps(tokens, indent=2))
    try:
        os.chmod(tokens_file, 0o600)
    except OSError:
        pass
    return new_tok


def _ensure_accounts(cell: dict[str, Any], names: list[str]) -> dict[str, str]:
    """Controller-only account provisioning (prosodyctl register) with random
    passwords kept 0600 in the cell's agent-xmpp/accounts.json."""
    cid = cell["id"]
    cdir = _cell_dir(cid)
    acct_file = cdir / "agent-xmpp" / "accounts.json"
    accts: dict[str, Any] = {}
    if acct_file.exists():
        try:
            accts = json.loads(acct_file.read_text())
        except Exception:
            accts = {}
    cfg = cdir / "comms" / "prosody" / "prosody.cfg.lua"
    env = dict(os.environ, PROSODY_CONFIG=str(cfg))
    created: dict[str, str] = {}
    for name in names:
        if name in accts and accts[name].get("password"):
            created[name] = accts[name]["password"]
            continue
        pw = secrets.token_urlsafe(18)
        r = subprocess.run([_prosodyctl_bin(), "register", name,
                            cell["xmpp"]["domain"], pw],
                           capture_output=True, text=True, env=env, timeout=30)
        if r.returncode != 0:
            # the account may already exist in the datastore; keep the
            # generated password so the controller stays consistent.
            pass
        accts[name] = {"jid": f"{name}@{cell['xmpp']['domain']}",
                       "password": pw}
        created[name] = pw
        _comms_audit(cid, "comms.account.create",
                     {"jid": accts[name]["jid"],
                      "password_sha256":
                          hashlib.sha256(pw.encode()).hexdigest()})
    acct_file.parent.mkdir(exist_ok=True)
    acct_file.write_text(json.dumps(accts, indent=2))
    try:
        os.chmod(acct_file, 0o600)
    except OSError:
        pass
    return created


def comms_start(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    if cell["status"] not in ("created", "provisioned", "stopped", "active"):
        return _err(f"cell is {cell['status']}; cannot start comms",
                    "bad_state")
    if getattr(args, "xmpp", None) == "shared-vhost":
        cell.setdefault("xmpp", {})["mode"] = "shared-vhost"
        _write_cell(cid, cell)
    iso = _isolation_active(cell)
    c2s, mport = _comms_ports(cell)
    started: dict[str, Any] = {}
    services: list[tuple[str, list[str]]] = []

    # --- Prosody ---
    shared_vhost = (cell.get("xmpp") or {}).get("mode") == "shared-vhost"
    cfg = _render_prosody_cfg(cell, isolated=iso)
    # A stale pidfile from a previous sandbox refers to a pid inside the old
    # pid namespace; in the new namespace that pid may be alive, making
    # prosody refuse to start ("Another Prosody instance ... quitting").
    try:
        (cdir / "comms" / "prosody" / "prosody.pid").unlink(missing_ok=True)
    except OSError:
        pass
    if not shared_vhost:
        if not iso and _port_open(c2s):
            return _err(f"port {c2s} already in use; refusing (stale process?)",
                        "port_in_use")
        services.append(("prosody", [_prosody_bin(), "--config", str(cfg),
                                     "-F"]))
    else:
        # Shared-vhost per-VirtualHost budget (spec §4 degrade): refuse to
        # start the cell's services when its shared data dir is over the
        # configured account/byte budget.
        bcheck = _shared_vhost_budget_check(cell)
        if not bcheck["ok"]:
            _audit(cid, "budget_exceeded",
                   {"scope": "shared-vhost", **bcheck})
            return _err(
                f"shared-vhost budget exceeded ({', '.join(bcheck['over'])}): "
                f"accounts {bcheck['accounts']}/{bcheck['accounts_max']}, "
                f"bytes {bcheck['bytes']}/{bcheck['bytes_max']}",
                "budget_exceeded")
        started["prosody"] = {"mode": "shared-vhost",
                              "vhost_include": str(cfg),
                              "degraded": True,
                              "shared_budget": bcheck}

    # --- msgboard ---
    mb_argv = _msgboard_argv(cell)
    data = cdir / "comms" / "msgboard" / "board-data"
    if mb_argv:
        if not iso and _port_open(mport):
            return _err(f"port {mport} already in use", "port_in_use")
        if not (data / "board.db").exists():
            r = subprocess.run([*mb_argv, "init", "--data-dir", str(data)],
                               capture_output=True, text=True, timeout=60)
            if r.returncode != 0:
                return _err(f"msgboard init failed: {r.stderr.strip()}",
                            "comms_failed")
        if cell.get("tier") == "service-account":
            _cell_chown(cell, [data])
        services.append(("msgboard", [*mb_argv, "serve",
                                      "--data-dir", str(data),
                                      "--host", "127.0.0.1",
                                      "--port", str(mport)]))

    sup_pid = _spawn_supervisor(cell, services)
    if not shared_vhost and not _wait_port(c2s, 20, cell=cell):
        return _err(f"prosody did not open {c2s} in 20s (supervisor pid "
                    f"{sup_pid}); see run/supervisor.log",
                    "comms_failed")
    started["prosody"] = {"c2s_port": c2s, "domain": cell["xmpp"]["domain"]}
    if mb_argv:
        if not _wait_port(mport, 20, cell=cell):
            return _err(f"msgboard did not open {mport} (supervisor pid "
                        f"{sup_pid})", "comms_failed")
        started["msgboard"] = {"port": mport,
                               "operator_token": str(data / "operator.token")}
    else:
        started["msgboard"] = {"skipped": "msgboard binary not found "
                               "(set AGENTCTL_MSGBOARD_BIN)"}
    started["supervisor_pid"] = sup_pid

    cell["status"] = "active"
    cell["lifecycle"] = cell.get("lifecycle", {})
    cell["lifecycle"]["last_activity"] = _now()
    _record_isolation(cell)
    _write_cell(cid, cell)
    _audit(cid, "comms.start", started)
    _comms_audit(cid, "comms.start", {"c2s_port": c2s, "msgboard": mport})
    # Spec §5: accounts are controller-provisioned at start (no in-band
    # registration); passwords stay 0600 in agent-xmpp/accounts.json.
    try:
        _ensure_accounts(cell, ["cell-lead", "cell-controller"])
        # per-agent msgboard bearer tokens via /v1/join (spec §5)
        if started.get("msgboard", {}).get("port"):
            lead_tok = _msgboard_issue_agent_token(cell, "cell-lead")
            ctl_tok = _msgboard_issue_agent_token(cell, "cell-controller")
            started["msgboard_tokens"] = {
                "cell-lead": bool(lead_tok),
                "cell-controller": bool(ctl_tok)}
    except Exception as e:  # noqa: BLE001
        started["accounts_error"] = str(e)
    print(json.dumps({"ok": True, "cell": cid, "started": started},
                     indent=2))
    return 0


def _stop_pid(pid: int, sig: int = 15, secs: float = 5.0) -> bool:
    try:
        os.kill(pid, sig)
    except OSError:
        return True
    deadline = time.time() + secs
    while time.time() < deadline:
        try:
            os.kill(pid, 0)
        except OSError:
            return True
        time.sleep(0.1)
    try:
        os.kill(pid, 9)
    except OSError:
        pass
    return False


def _kill_group(pid: int, sig: int) -> None:
    try:
        os.killpg(pid, sig)
    except OSError:
        pass


def _stop_supervisor(cdir: Path) -> list[int]:
    """Stop the cell's service supervisor and its whole sandbox.

    The supervisor is started in its own session (`start_new_session=True`
    → pgid == sid == pid), and bwrap may re-exec itself, so signals go to
    the process group and to any surviving descendant supervisor.
    """
    stopped: list[int] = []
    run = cdir / "run"
    sup = run / "supervisor.pid"
    if sup.exists():
        try:
            pid = int(sup.read_text().strip())
            _kill_group(pid, 15)
            _stop_pid(pid, 15, 8.0)
            _kill_group(pid, 9)
            stopped.append(pid)
        except Exception:
            pass
        sup.unlink(missing_ok=True)
    # Any supervisor child that outlived the bwrap re-exec.
    inner = run / "supervisor.inner.pid"
    if inner.exists():
        inner.unlink(missing_ok=True)
    try:
        for d in Path("/proc").iterdir():
            if not d.name.isdigit():
                continue
            try:
                cmd = (d / "cmdline").read_bytes()
            except OSError:
                continue
            if b"cell_supervisor.py" in cmd and str(cdir).encode() in cmd:
                _kill_group(int(d.name), 15)
                _stop_pid(int(d.name), 15, 3.0)
                stopped.append(int(d.name))
    except OSError:
        pass
    # Legacy direct pidfiles (pre-supervisor cells / tier-1 no-netns).
    for pidfile in (
            cdir / "comms" / "prosody" / "prosody.pid",
            cdir / "comms" / "msgboard" / "msgboard.pid"):
        if pidfile.exists():
            try:
                pid = int(pidfile.read_text().strip())
                _stop_pid(pid, 15, 5.0)
                stopped.append(pid)
            except Exception:
                pass
            pidfile.unlink(missing_ok=True)
    return stopped


def comms_stop(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    stopped = _stop_supervisor(cdir)
    if cell["status"] == "active":
        cell["status"] = "stopped"
        _write_cell(cid, cell)
    _audit(cid, "comms.stop", {"stopped": stopped})
    _comms_audit(cid, "comms.stop", {"stopped": stopped})
    print(json.dumps({"ok": True, "cell": cid, "stopped": stopped},
                     indent=2))
    return 0


def comms_status(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    iso = _isolation_active(cell)
    c2s, mport = _comms_ports(cell)
    if iso:
        p_open = _cell_port_open(cell, c2s)
        m_open = _cell_port_open(cell, mport)
    else:
        p_open, m_open = _port_open(c2s), _port_open(mport)
    out = {"cell": cid, "isolated": iso,
           "prosody": {"port": c2s, "open": p_open},
           "msgboard": {"port": mport, "open": m_open}}
    if m_open:
        try:
            if iso:
                out["msgboard"]["health"] = _cell_http_get(cell, mport,
                                                           "/v1/health")
            else:
                import urllib.request
                with urllib.request.urlopen(
                        f"http://127.0.0.1:{mport}/v1/health",
                        timeout=3) as r:
                    out["msgboard"]["health"] = json.loads(r.read())
        except Exception as e:
            out["msgboard"]["health_error"] = str(e)
    print(json.dumps(out, indent=2))
    return 0


def comms_register(args) -> int:
    """Provision an XMPP account via prosodyctl (controller-only path)."""
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    shared_vhost = (cell.get("xmpp") or {}).get("mode") == "shared-vhost"
    if shared_vhost:
        # shared-vhost: accounts live in the shared daemon's config/data dir
        cfg = render_shared_prosody_cfg()
        if not cfg.exists():
            return _err("shared-vhost config not rendered; run cell comms "
                        "shared-vhost render first", "bad_state")
        # controller-side budget check for the new account: registering
        # adds one, so refuse when at/over the account cap (the in-daemon
        # quota also enforces on in-band registration).
        bcheck = _shared_vhost_budget_check(cell)
        at_cap = (bcheck["accounts_max"]
                  and bcheck["accounts"] >= bcheck["accounts_max"])
        if not bcheck["ok"] or at_cap:
            over = list(bcheck["over"])
            if at_cap and "accounts" not in over:
                over.append("accounts")
            _audit(cid, "budget_exceeded",
                   {"scope": "shared-vhost-account", "over": over, **bcheck})
            return _err(
                f"shared-vhost budget exceeded ({', '.join(over)}): "
                f"accounts {bcheck['accounts']}/{bcheck['accounts_max']}, "
                f"bytes {bcheck['bytes']}/{bcheck['bytes_max']}",
                "budget_exceeded")
    else:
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
    _audit(cid, "comms.account.create",
           {"jid": accts[name]["jid"],
            "password_sha256": hashlib.sha256(password.encode()).hexdigest()})
    _comms_audit(cid, "comms.account.create",
                 {"jid": accts[name]["jid"],
                  "password_sha256":
                      hashlib.sha256(password.encode()).hexdigest()})
    print(json.dumps({"ok": True, "jid": accts[name]["jid"]}))
    return 0


# --- DSH engine (spec/cell.md §6) -------------------------------------------

def _dsh_runtime_dir() -> Path | None:
    """The DSH runtime root (contains bin/ and lib/), if present on the host."""
    cand = Path.home() / ".local/share/deepseek-harness/runtime"
    if cand.is_dir():
        return cand
    return None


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
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    repo = _checkout_root()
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
             .replace("{{CELL_ID}}", cid)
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
    _write_cell(cid, cell)
    # The cell's DSH runs as the cell UID: make the rendered profile tree
    # group-writable for the cell account (controller keeps ownership).
    try:
        _cell_chown(cell, [cdir / "dsh-home"])
    except Exception:
        pass
    # Re-apply the quota rewrite after rendering: the template carries the
    # direct provider baseURL/apiKeyEnv, and the proxy/gateway rewrite must
    # win (a re-render from `dsh init` would otherwise clobber it).
    try:
        key_file = cdir / "dsh-home" / "quota-key.txt"
        key = key_file.read_text().strip() if key_file.exists() else None
        _rewrite_profile_for_quota(cell, key, cell["quota"]["port"])
    except Exception:
        pass
    _audit(cid, "dsh.profile.init", {"profile": cell["dsh"]["profile"],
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
    c2s, mport = _comms_ports(cell)
    dsh_web = (PORT_DSH_WEB + 3080) if _isolation_active_ports(cell) else \
        cell["ports"]["dsh_web"]
    # The sandbox masks /home, so the controller's PATH entries under it
    # (nix profile etc.) do not resolve inside the cell; put the DSH runtime
    # bin (which the sandbox binds read-only and which carries node + dsh)
    # first, then the controller PATH.
    rt = _dsh_runtime_dir()
    path_parts = []
    if rt is not None:
        path_parts.append(str(rt / "bin"))
    path_parts.append(os.environ.get("PATH", "/usr/bin:/bin"))
    env = {
        "PATH": ":".join(path_parts),
        "HOME": str(cdir / "workspace"),
        "DSH_HOME": str(cdir / "dsh-home"),
        "DSH_PROFILE": cell["dsh"]["profile"],
        "AGENT_XMPP_HOST": "127.0.0.1",
        "AGENT_XMPP_PORT": str(c2s),
        "AGENT_XMPP_DOMAIN": cell["xmpp"]["domain"],
        "AGENT_XMPP_MUC_DOMAIN": cell["xmpp"]["muc_domain"],
        "AGENT_XMPP_CONFIG_DIR": str(cdir / "agent-xmpp"),
        "AGENT_XMPP_NAME": "cell-lead",
        "CELL_ID": cell["id"],
        "CELL_MSGBOARD_URL": f"http://127.0.0.1:{mport}",
        "CELL_DSH_WEB_URL": f"http://127.0.0.1:{dsh_web}",
    }
    tok_file = cdir / "comms" / "msgboard" / "agent-tokens.json"
    if tok_file.exists():
        try:
            toks = json.loads(tok_file.read_text())
            mt = (toks.get("cell-lead") or {}).get("token")
            if mt:
                env["CELL_MSGBOARD_TOKEN"] = mt
        except Exception:
            pass
    acct_file = cdir / "agent-xmpp" / "accounts.json"
    if acct_file.exists():
        try:
            accts = json.loads(acct_file.read_text())
            pw = (accts.get("cell-lead") or {}).get("password")
            if pw:
                env["AGENT_XMPP_PASSWORD"] = pw
        except Exception:
            pass
    # Spec §7: the cell profile only ever holds the proxy key (dummy key
    # from the provider's point of view); the real provider key stays in the
    # controller-owned quota-proxy state.
    qk = cdir / "dsh-home" / "quota-key.txt"
    if qk.exists():
        try:
            env["CELL_QUOTA_KEY"] = qk.read_text().strip()
        except OSError:
            pass
    if not env.get("CELL_QUOTA_KEY"):
        # proxy not set up: fall back to the real key (documented degrade)
        key = _read_credential("TRYMORSE_API_KEY")
        if key:
            env["TRYMORSE_API_KEY"] = key
    return env


def dsh_start(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    iso = _isolation_active(cell)
    port = (PORT_DSH_WEB + 3080) if iso else cell["ports"]["dsh_web"]
    if not iso and _port_open(port):
        return _err(f"port {port} already in use", "port_in_use")
    run = cdir / "run"
    run.mkdir(exist_ok=True)
    cmd = [_dsh_bin(), "--profile", cell["dsh"]["profile"],
           "--port", str(port), "--no-open"]
    env = _cell_env(cell)
    if iso and _supervisor_alive(cdir):
        # Join the comms sandbox (same netns) by asking the supervisor.
        if not _supervisor_ctl(cell, "add", "dsh", cmd, env=env):
            return _err("supervisor refused dsh service", "dsh_boot_failed")
        pid = None
        dpid = run / "dsh.pid"
        if dpid.exists():
            try:
                pid = int(dpid.read_text().strip())
            except Exception:
                pid = None
    else:
        pid = _spawn_logged(cmd, cdir / "run" / "dsh.log", run / "dsh.pid",
                            env=env, cell=cell)
    if not _wait_port(port, 30, cell=cell):
        return _err(f"dsh (pid {pid}) did not open {port} in 30s; "
                    f"see run/dsh.log", "dsh_boot_failed")
    cell["dsh"]["pid"] = pid
    _write_cell(cid, cell)
    _audit(cid, "dsh.start", {"pid": pid, "port": port})
    print(json.dumps({"ok": True, "pid": pid, "port": port}))
    return 0


def dsh_stop(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    pidfile = cdir / "run" / "dsh.pid"
    stopped = None
    if pidfile.exists():
        try:
            stopped = int(pidfile.read_text().strip())
        except Exception:
            stopped = None
    if _supervisor_alive(cdir):
        _supervisor_ctl(cell, "stop", "dsh")
    elif stopped is not None:
        _stop_pid(stopped, 15, 10.0)
    pidfile.unlink(missing_ok=True)
    _audit(cid, "dsh.stop", {"pid": stopped})
    print(json.dumps({"ok": True, "stopped": stopped}))
    return 0


def _fleet_register(cell: dict[str, Any]) -> None:
    """Register the cell in the controller's fleet.json (spec §6 step 4)."""
    fpath = G["RUNTIME_DIR"] / "cells" / "fleet.json"
    fpath.parent.mkdir(parents=True, exist_ok=True)
    fleet: dict[str, Any] = {"version": 1, "cells": {}}
    if fpath.exists():
        try:
            fleet = json.loads(fpath.read_text())
        except Exception:
            fleet = {"version": 1, "cells": {}}
    fleet.setdefault("cells", {})[cell["id"]] = {
        "id": cell["id"], "tier": cell["tier"],
        "domain": cell["xmpp"]["domain"],
        "port_base": cell["port_base"], "display_base": cell["display_base"],
        "registered_at": _now(),
    }
    tmp = fpath.with_suffix(".tmp")
    tmp.write_text(json.dumps(fleet, indent=2, sort_keys=True))
    os.replace(tmp, fpath)


def cell_bootstrap(args) -> int:
    """Fixed-order, fail-closed bootstrap (spec/cell.md §6).

    Steps in order: quota -> comms -> profile (dsh init) -> engine (dsh start)
    -> seed -> register. Each step is audited; a failure records
    `cell.bootstrap_failed{step=…}` and stops (fail-closed). `--only` runs a
    subset for resume. On success: `fleet.json` registration, `cell.bootstrap_ok`
    and the TTL clock starts (`lifecycle.expires_at`).
    """
    cid = _cid(args)
    cell = _read_cell(cid)
    if cell["status"] == "QUARANTINED":
        return _err("cell is QUARANTINED; cannot bootstrap", "quarantined")
    # Tier-2 precheck (same cheap check as start; no sudo executed).
    gate = _tier2_access_gate(cell, "bootstrap")
    if gate is not None:
        return gate
    steps = getattr(args, "only", None)
    only = set(steps.split(",")) if steps else None

    def want(step: str) -> bool:
        return only is None or step in only

    def fail(step: str, msg: str, code: str = "bootstrap_failed") -> int:
        _audit(cid, "cell.bootstrap_failed", {"step": step, "error": msg})
        c = _read_cell(cid)
        c["status"] = "bootstrap_failed"
        _write_cell(cid, c)
        return _err(f"bootstrap failed at step {step}: {msg}", code)

    def ok(step: str, detail: dict[str, Any] | None = None) -> None:
        _audit(cid, "cell.bootstrap_step", {"step": step,
                                            **(detail or {})})

    # 0. quota proxy setup + profile rewrite
    if want("quota"):
        cell = _read_cell(cid)
        try:
            q = quota_setup(cell)
            kf = _quota_state_dir(_cell_dir(cid)) / "cell-key.json"
            key = None
            if kf.exists():
                try:
                    key = json.loads(kf.read_text()).get("key")
                except Exception:
                    key = None
            _rewrite_profile_for_quota(cell, key, cell["quota"]["port"])
            ok("quota", {"key_id": q.get("key_id")})
        except Exception as e:  # noqa: BLE001
            return fail("quota", str(e))
    # 1. comms up (Prosody + msgboard health-checked)
    if want("comms"):
        rc = comms_start(args)
        if rc != 0:
            return fail("comms", "comms_start failed")
        ok("comms")
    # 2. DSH profile init (digest recorded) + engine start
    if want("dsh"):
        rc = dsh_init(args)
        if rc != 0:
            return fail("dsh", "dsh_init failed")
        ok("profile")
        rc = dsh_start(args)
        if rc != 0:
            return fail("dsh", "dsh_start failed")
        ok("engine")
    # 2b. quota proxy inside the cell sandbox (after comms started it)
    if want("quota"):
        cell = _read_cell(cid)
        qs = quota_proxy_start(cell)
        if qs.get("skipped") == "shared-gateway":
            ok("quota_gateway", {"gateway": qs.get("gateway")})
        elif not qs.get("started") and not qs.get("already_running"):
            return fail("quota", qs.get("error", "quota proxy did not start"))
        else:
            ok("quota_proxy", {"port": cell["quota"]["port"]})
    # 3. seed task (root agent must post cell.online within 60 s)
    if want("seed"):
        cell = _read_cell(cid)
        cdir = _cell_dir(cid)
        c2s, _ = _comms_ports(cell)
        env = dict(os.environ,
                   AGENT_XMPP_HOST="127.0.0.1",
                   AGENT_XMPP_PORT=str(c2s),
                   AGENT_XMPP_DOMAIN=cell["xmpp"]["domain"],
                   AGENT_XMPP_CONFIG_DIR=str(cdir / "agent-xmpp"),
                   AGENT_XMPP_NAME="cell-controller")
        seed = (f"cell {cid} bootstrap: read your cell-lead role in "
                f".dsh/agents/roles/, then post cell.online to the msgboard")
        try:
            r = subprocess.run(["agent-xmpp", "--as", "cell-controller",
                                "send", "tasks", seed],
                               capture_output=True, text=True, env=env,
                               timeout=60)
        except Exception as e:  # noqa: BLE001
            return fail("seed", str(e))
        if r.returncode != 0:
            return fail("seed", (r.stderr or r.stdout)[-300:])
        ok("seed", {"seed": "posted to #tasks"})
        # Spec §6: the root agent's first action must be a signed msgboard
        # post `cell.online` within 60 s, else bootstrap_failed{step=seed}.
        timeout = float(getattr(args, "online_timeout", None) or 60)
        if not getattr(args, "skip_online_wait", False):
            deadline = time.time() + timeout
            online = False
            while time.time() < deadline:
                for ch in ("general", "tasks", "alerts"):
                    for m in _msgboard_messages(cell, ch, limit=50):
                        text = (m.get("text") or m.get("body") or "")
                        if "cell.online" in str(text):
                            online = True
                            break
                    if online:
                        break
                if online:
                    break
                time.sleep(2.0)
            if not online:
                return fail("seed",
                            f"no cell.online msgboard post within {timeout:.0f}s")
            ok("online", {"timeout": timeout})
    # 4. fleet registration + bootstrap_ok + TTL clock
    if want("register"):
        cell = _read_cell(cid)
        _fleet_register(cell)
        ok("register")
    cell = _read_cell(cid)
    try:
        ttl = _parse_duration(cell["lifecycle"].get("ttl", "8h"))
        cell["lifecycle"]["expires_at"] = time.strftime(
            "%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() + ttl))
    except Exception:
        pass
    cell["status"] = "active"
    cell["lifecycle"]["last_activity"] = _now()
    _write_cell(cid, cell)
    _audit(cid, "cell.bootstrap_ok", {"steps": sorted(only) if only else
                                      ["quota", "comms", "dsh", "seed",
                                       "register"]})
    print(json.dumps({"ok": True, "cell": cid, "status": "active"}))
    return 0


# --- generic hash chain (spec/cell.md §8) ------------------------------------

def _chain_path(cdir: Path, rel: str) -> Path:
    return cdir / rel


def _chain_append(path: Path, record: dict[str, Any]) -> dict[str, Any]:
    """Append a hash-chained record to a JSONL chain (flock/fsync/0600)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    prev_hash = ""
    seq = 0
    if path.exists():
        last = b""
        with open(path, "rb") as f:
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
    rec = {"seq": seq + 1, "ts": _now(), **record, "prev_hash": prev_hash}
    blob = json.dumps(rec, sort_keys=True, separators=(",", ":")).encode()
    rec["hash"] = hashlib.sha256(blob).hexdigest()
    lock = path.with_suffix(path.suffix + ".lock")
    with open(lock, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        with open(path, "a") as f:
            f.write(json.dumps(rec, sort_keys=True) + "\n")
            f.flush()
            os.fsync(f.fileno())
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass
    return rec


def _mirror_dir() -> Path:
    """Parent-owned mirror chain root (controller-owned, outside the cell)."""
    d = G["RUNTIME_DIR"] / "cells" / "mirror"
    d.mkdir(parents=True, exist_ok=True)
    return d


def _mirror_append(cid: str, cell_rec: dict[str, Any]) -> dict[str, Any] | None:
    """Append a sealed mirror record for a cell chain record (spec §8).

    The cell appends to `mirror/spool/<seq>.json`; the parent-side mirror
    chain `{mirror_seq, cell_seq, cell_hash, prev_mirror_hash, mirror_hash}`
    is the only reader of the spool and anchors the cell's head. Tier-1
    (same-UID) cells are best-effort; the chain lives under the runtime
    controller dir, outside the cell root.
    """
    cid_dir = _mirror_dir()
    chain = cid_dir / f"mirror-{cid}.jsonl"
    spool = _cell_dir(cid) / "mirror" / "spool"
    spool.mkdir(parents=True, exist_ok=True)
    seq = int(cell_rec.get("seq", 0))
    # sealed spool record (append-only, cell-readable)
    sealed = {"cell_id": cid, "cell_seq": seq,
              "cell_hash": cell_rec.get("hash"),
              "kind": cell_rec.get("action"),
              "payload_digest": hashlib.sha256(
                  json.dumps(cell_rec.get("detail", {}),
                             sort_keys=True).encode()).hexdigest()}
    (spool / f"{seq}.json").write_text(json.dumps(sealed, sort_keys=True))
    # parent mirror chain record
    prev = ""
    mseq = 0
    if chain.exists():
        last = [l for l in chain.read_text().splitlines() if l.strip()]
        if last:
            try:
                r = json.loads(last[-1])
                prev = r.get("mirror_hash", "")
                mseq = int(r.get("mirror_seq", 0))
            except Exception:
                pass
    mrec = {"mirror_seq": mseq + 1, "cell_id": cid, "cell_seq": seq,
            "cell_hash": cell_rec.get("hash"),
            "prev_mirror_hash": prev, "ts": _now()}
    blob = json.dumps(mrec, sort_keys=True, separators=(",", ":")).encode()
    mrec["mirror_hash"] = hashlib.sha256(blob).hexdigest()
    lock = chain.with_suffix(".lock")
    with open(lock, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        with open(chain, "a") as f:
            f.write(json.dumps(mrec, sort_keys=True) + "\n")
            f.flush()
            os.fsync(f.fileno())
    try:
        os.chmod(chain, 0o600)
    except OSError:
        pass
    return mrec


def _mirror_socket_path() -> Path:
    d = G["RUNTIME_DIR"] / "cells"
    d.mkdir(parents=True, exist_ok=True)
    return d / "mirror.sock"


def mirror_socket_listen(args) -> int:
    """Root-owned append-via-socket for the mirror chain (spec §8).

    Tier-2 cells cannot write the controller-owned mirror chain; they send a
    sealed record over this Unix stream socket and the controller appends it.
    The listener accepts JSON lines `{cell_id, cell_rec}` and calls
    `_mirror_append`, which is the only writer of the chain.
    """
    path = Path(getattr(args, "mirror_socket", None) or _mirror_socket_path())
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(path))
    try:
        os.chmod(path, 0o660)
    except OSError:
        pass
    srv.listen(8)
    srv.settimeout(1.0)
    count = 0
    timeout = float(getattr(args, "timeout", 0) or 0)
    deadline = time.time() + timeout if timeout else None
    try:
        while True:
            if deadline and time.time() > deadline:
                break
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                continue
            with conn:
                buf = b""
                while True:
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    buf += chunk
                for line in buf.decode().splitlines():
                    if not line.strip():
                        continue
                    try:
                        req = json.loads(line)
                        cid = req.get("cell_id")
                        rec = req.get("cell_rec") or {}
                        if not cid or not _cell_dir(cid).is_dir():
                            continue
                        _mirror_append(cid, rec)
                        count += 1
                    except Exception:
                        continue
    except KeyboardInterrupt:
        pass
    finally:
        srv.close()
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass
    print(json.dumps({"ok": True, "appended": count}))
    return 0


def _mirror_append_via_socket(cid: str, cell_rec: dict[str, Any]) -> bool:
    """Send a sealed record to the controller's mirror socket (tier-2)."""
    path = _mirror_socket_path()
    if not path.exists():
        return False
    try:
        cl = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        cl.settimeout(2.0)
        cl.connect(str(path))
        cl.sendall((json.dumps({"cell_id": cid, "cell_rec": cell_rec}) +
                    "\n").encode())
        cl.close()
        return True
    except OSError:
        return False


def _mirror_verify(cid: str) -> dict[str, Any]:
    chain = _mirror_dir() / f"mirror-{cid}.jsonl"
    out: dict[str, Any] = {"path": str(chain), "ok": True, "records": 0,
                           "last_hash": None, "reason": None}
    if not chain.exists():
        return out
    prev = ""
    for i, line in enumerate(chain.read_text().splitlines(), 1):
        if not line.strip():
            continue
        out["records"] += 1
        rec = json.loads(line)
        if rec.get("prev_mirror_hash", "") != prev:
            out["ok"] = False
            out["reason"] = f"line {i}: prev_mirror_hash mismatch"
            return out
        given = rec.pop("mirror_hash", None)
        blob = json.dumps(rec, sort_keys=True, separators=(",", ":")).encode()
        want = hashlib.sha256(blob).hexdigest()
        rec["mirror_hash"] = given
        if given != want:
            out["ok"] = False
            out["reason"] = f"line {i}: mirror_hash mismatch"
            return out
        prev = given
    out["last_hash"] = prev or None
    return out


def verify_chain(path: Path) -> dict[str, Any]:
    """Verify a cell-format hash chain; report the first broken record."""
    out: dict[str, Any] = {"path": str(path), "ok": True, "records": 0,
                           "first_bad_seq": None, "reason": None,
                           "last_hash": None}
    if not path.exists():
        out["ok"] = False
        out["reason"] = "chain does not exist"
        return out
    prev = ""
    expected_seq = 1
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
                out["reason"] = f"line {lineno}: not an object"
                return out
            if rec.get("prev_hash", "") != prev:
                out["ok"] = False
                out["first_bad_seq"] = rec.get("seq", lineno)
                out["reason"] = (f"seq {rec.get('seq')}: prev_hash mismatch "
                                 f"(want {prev[:12]}…)")
                return out
            if int(rec.get("seq", 0)) != expected_seq:
                out["ok"] = False
                out["first_bad_seq"] = rec.get("seq", lineno)
                out["reason"] = (f"seq gap: got {rec.get('seq')}, "
                                 f"want {expected_seq}")
                return out
            given = rec.pop("hash", None)
            blob = json.dumps(rec, sort_keys=True, separators=(",", ":")).encode()
            want = hashlib.sha256(blob).hexdigest()
            rec["hash"] = given
            if given != want:
                out["ok"] = False
                out["first_bad_seq"] = rec.get("seq", lineno)
                out["reason"] = f"seq {rec.get('seq')}: hash mismatch"
                return out
            prev = given
            expected_seq += 1
    out["last_hash"] = prev or None
    return out


# --- provision (spec/cell.md §4/§9) -----------------------------------------

def _provision_script() -> Path:
    return _checkout_root() / "scripts" / "provision-cell.sh"


def cell_provision(args) -> int:
    """Root-side principal/cgroup/netns materialization (wraps the script)."""
    cid = _cid(args)
    cell = _read_cell(cid)   # must exist
    script = _provision_script()
    if not script.exists():
        return _err(f"provision script missing: {script}", "provision_failed")
    check = getattr(args, "check", False)
    uninstall = getattr(args, "uninstall", False)
    if not (check or uninstall or getattr(args, "apply", False)):
        # default: --check
        check = True
    if check:
        r = subprocess.run([str(script), "--check", "--cell", cid],
                           capture_output=True, text=True, timeout=60)
        ok = r.returncode == 0
        if ok:
            cell["status"] = ("provisioned" if cell["status"] == "created"
                              else cell["status"])
            _write_cell(cid, cell)
        out = {"cell": cid, "check": ok, "rc": r.returncode,
               "stdout": r.stdout.strip(), "stderr": r.stderr.strip()}
        # Tier-2 (service-account) cells driven by a non-root controller need
        # the root provisioning step to hand over the cell tree and install
        # the per-cell sudoers rule. Report that clearly so a later `cell
        # start` failure is diagnosable before start.
        if cell.get("tier") == "service-account" and os.geteuid() != 0:
            acc = _tier2_controller_access(cell)
            acc["sudo_nsenter_ok"] = _tier2_sudo_enter_ok(cell)
            out["controller_access"] = acc
            if not acc["ok"] or not acc["sudo_nsenter_ok"]:
                out["hint"] = (
                    f"Run: {_cell_provision_cmd(cid)}  (then re-run "
                    f"`agentctl cell provision {cid} --check`)")
        print(json.dumps(out, indent=2))
        return 0 if ok else 1
    # apply / uninstall: the script itself enforces NEEDS_ROOT (exit 3)
    flag = "--uninstall" if uninstall else "--apply"
    r = subprocess.run([str(script), flag, "--cell", cid],
                       capture_output=True, text=True, timeout=120)
    if r.returncode == _needs_root():
        print(r.stdout.strip() or r.stderr.strip(), file=sys.stderr)
        return _needs_root()
    out = {"cell": cid, "applied": r.returncode == 0,
           "rc": r.returncode, "stdout": r.stdout.strip(),
           "stderr": r.stderr.strip()}
    if r.returncode == 0 and not uninstall:
        # the script writes cgroup.applied/unapplied into cell.json; re-read
        # before we save so we don't clobber it.
        try:
            fresh = json.loads((_cell_dir(cid) / "cell.json").read_text())
        except Exception:
            fresh = cell
        if fresh.get("status") == "created":
            fresh["status"] = "provisioned"
        _record_isolation(fresh)
        _write_cell(cid, fresh)
        _audit(cid, "cell.provision", {"action": "apply"})
    print(json.dumps(out, indent=2))
    return 0 if r.returncode == 0 else 1


# --- audit verify / mirror status (spec/cell.md §8) -------------------------

def cell_audit(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    sub = _sub(args, "verify")
    if sub != "verify":
        raise SystemExit("agentctl cell audit: verify")
    chains = {}
    main = verify_chain(cdir / "audit" / "cell.jsonl")
    chains["audit/cell.jsonl"] = main
    for p in sorted((cdir / "audit" / "dsh").glob("*.jsonl")) \
            if (cdir / "audit" / "dsh").is_dir() else []:
        chains[f"audit/dsh/{p.name}"] = verify_chain(p)
    comms = cdir / "comms" / "audit" / "comms.jsonl"
    if comms.exists():
        chains["comms/audit/comms.jsonl"] = verify_chain(comms)
    ok = all(c["ok"] for c in chains.values())
    out = {"cell": cid, "ok": ok, "chains": chains,
           "head_hash": main.get("last_hash")}
    if main.get("last_hash"):
        cell.setdefault("audit", {})["head_hash"] = main["last_hash"]
        _write_cell(cid, cell)
    if not ok:
        # Spec §8: gap/mismatch → audit.broken + QUARANTINED.
        cell["status"] = "QUARANTINED"
        cell.setdefault("audit", {})["verified"] = False
        _write_cell(cid, cell)
        _audit(cid, "audit.broken", {"chains": {
            k: c.get("reason") for k, c in chains.items() if not c["ok"]}})
        out["quarantined"] = True
    print(json.dumps(out, indent=2))
    return 0 if ok else 1


# --- cell->parent bridge (spec/cell.md §5) ----------------------------------

def _bridge_socket_path() -> Path:
    d = G["RUNTIME_DIR"] / "cells"
    d.mkdir(parents=True, exist_ok=True)
    return d / "bridge.sock"


def _bridge_key(cid: str) -> bytes:
    """Per-cell bridge HMAC key (controller-owned, 0600)."""
    cdir = _cell_dir(cid)
    kf = cdir / "comms" / "bridge.key"
    if not kf.exists():
        kf.parent.mkdir(parents=True, exist_ok=True)
        kf.write_bytes(secrets.token_hex(32).encode())
        try:
            os.chmod(kf, 0o600)
        except OSError:
            pass
    return kf.read_bytes().strip()


def bridge_envelope_verify(env: dict[str, Any], key: bytes) -> bool:
    body = {k: env.get(k) for k in ("cell_id", "seq", "hash", "kind",
                                    "payload", "ts")}
    blob = json.dumps(body, sort_keys=True, separators=(",", ":")).encode()
    want = hmac.new(key, blob, hashlib.sha256).hexdigest()
    return hmac.compare_digest(want, str(env.get("sig", "")))


def _bridge_health_path() -> Path:
    d = G["RUNTIME_DIR"] / "cells"
    d.mkdir(parents=True, exist_ok=True)
    return d / "bridge-health.json"


def _bridge_health_update(last_hb: dict[str, float],
                          gap_timeout: float) -> None:
    """Write the continuous heartbeat-age metric (parent-side health)."""
    now = time.time()
    out: dict[str, Any] = {"updated_at": now,
                           "gap_timeout": gap_timeout, "cells": {}}
    for cid, t in last_hb.items():
        age = max(0.0, now - t)
        out["cells"][cid] = {
            "last_heartbeat": t, "age_seconds": round(age, 3),
            "gap": bool(gap_timeout and age > gap_timeout),
        }
    try:
        p = _bridge_health_path()
        tmp = p.with_suffix(".tmp")
        tmp.write_text(json.dumps(out, indent=2, sort_keys=True))
        os.replace(tmp, p)
    except OSError:
        pass


def bridge_status(args) -> int:
    """Show the parent-side bridge health (heartbeat ages / gaps)."""
    p = _bridge_health_path()
    if not p.exists():
        print(json.dumps({"cells": {}, "note": "no bridge listener data"}))
        return 0
    try:
        data = json.loads(p.read_text())
    except Exception:
        data = {"cells": {}}
    now = time.time()
    gt = float(data.get("gap_timeout") or 0)
    for cid, rec in (data.get("cells") or {}).items():
        age = max(0.0, now - float(rec.get("last_heartbeat") or 0))
        rec["age_seconds"] = round(age, 3)
        rec["gap"] = bool(gt and age > gt)
    print(json.dumps(data, indent=2, sort_keys=True))
    return 0


def bridge_listen(args) -> int:
    """Receive cell→parent envelopes, verify + audit `cell.report`."""
    path = Path(getattr(args, "bridge_socket", None) or _bridge_socket_path())
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    sock.bind(str(path))
    sock.settimeout(1.0)
    last_seq: dict[str, int] = {}
    last_hb: dict[str, float] = {}
    gap_flagged: set[str] = set()
    gap_timeout = float(getattr(args, "gap_timeout", 0) or 0)
    count = 0
    once = bool(getattr(args, "once", False))
    timeout = float(getattr(args, "timeout", 0) or 0)
    deadline = time.time() + timeout if timeout else None
    try:
        while True:
            now = time.time()
            if deadline and now > deadline:
                break
            # heartbeat-gap detection: a cell that reported before and then
            # stops sending heartbeats is flagged once (`cell.report_gap`).
            if gap_timeout:
                for cid, t in list(last_hb.items()):
                    if cid not in gap_flagged and now - t > gap_timeout:
                        gap_flagged.add(cid)
                        _audit(cid, "cell.report_gap",
                               {"since": t, "gap_timeout": gap_timeout})
            if last_hb and gap_timeout:
                _bridge_health_update(last_hb, gap_timeout)
            try:
                data, _ = sock.recvfrom(1 << 20)
            except socket.timeout:
                if once and count > 0:
                    break
                continue
            try:
                env = json.loads(data.decode())
                cid = env.get("cell_id")
                key = _bridge_key(cid)
                if not bridge_envelope_verify(env, key):
                    _audit(cid, "cell.report_bad_sig", {"seq": env.get("seq")})
                    continue
                if env.get("kind") == "bridge.heartbeat":
                    last_hb[cid] = now
                    gap_flagged.discard(cid)
                    _bridge_health_update(last_hb, gap_timeout)
                    continue
                seq = int(env.get("seq", 0))
                if seq <= last_seq.get(cid, 0):
                    continue  # duplicate/out-of-order (relay retry)
                last_seq[cid] = seq
                _audit(cid, "cell.report",
                       {"seq": seq, "hash": env.get("hash"),
                        "kind": env.get("kind")})
                count += 1
                if once:
                    break
            except Exception:
                continue
    except KeyboardInterrupt:
        pass
    finally:
        sock.close()
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass
    print(json.dumps({"ok": True, "received": count}))
    return 0


def cell_bridge(args) -> int:
    sub = _sub(args, "listen")
    cid = None
    if sub == "status":
        return bridge_status(args)
    if sub not in ("listen", "drain"):
        cid = _cid(args)
    if sub in ("listen", "drain"):
        return bridge_listen(args)
    if sub == "start":
        if not cid:
            raise SystemExit("agentctl cell bridge start: cell id required")
        cell = _read_cell(cid)
        cdir = _cell_dir(cid)
        _bridge_key(cid)
        env = _cell_env(cell)
        cmd = [_sandbox_python() if _isolation_active(cell) else sys.executable,
               str(Path(__file__).resolve().parent / "cell_bridge.py"),
               "--cell-root", str(cdir), "--cell-id", cid,
               "--socket", str(_bridge_socket_path())]
        if _isolation_active(cell) and _supervisor_alive(cdir):
            ok = _supervisor_ctl(cell, "add", "bridge", cmd, env=env)
            print(json.dumps({"ok": ok, "cell": cid, "bridge": "added"}))
            return 0 if ok else 1
        pid = _spawn_logged(cmd, cdir / "run" / "bridge.log",
                            cdir / "run" / "bridge.pid")
        print(json.dumps({"ok": True, "cell": cid, "pid": pid}))
        return 0
    raise SystemExit("agentctl cell bridge: start|listen|drain|status")


def cell_mirror(args) -> int:
    sub = _sub(args, "status")
    if sub == "listen":
        return mirror_socket_listen(args)
    if sub != "status":
        raise SystemExit("agentctl cell mirror: status|listen")
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    spool = cdir / "mirror" / "spool"
    records = sorted(spool.glob("*.json")) if spool.is_dir() else []
    lag = 0
    try:
        seqs = sorted(int(p.stem) for p in records if p.stem.isdigit())
        if seqs:
            lag = seqs[-1] - len(seqs) + 1 if seqs[0] > 1 else 0
    except Exception:
        pass
    mv = _mirror_verify(cid)
    out = {"cell": cid, "integrity": cell["mirror"]["integrity"],
           "spool_records": len(records), "lag": lag,
           "quarantined": cell["status"] == "QUARANTINED",
           "spool_dir": str(spool),
           "parent_mirror": {"ok": mv["ok"], "records": mv["records"],
                             "last_hash": mv["last_hash"],
                             "reason": mv["reason"]}}
    if not mv["ok"]:
        out["audit_broken"] = True
    print(json.dumps(out, indent=2))
    return 0


# --- quota (spec/cell.md §7) ------------------------------------------------

def _llmproxy_bin() -> list[str]:
    """Locate the OCaml llmproxy gateway binary.

    Order: the installed stage dir (provisioned by
    provision-service-account.sh), the repo wrapper `bin/llmproxy`, then
    `llmproxy` on PATH. The Python implementation was removed from master, so
    there is no python fallback.
    """
    cands: list[Path] = []
    stage = Path("/var/lib/agentctl-service/llmproxy/bin/llmproxy")
    cands.append(stage)
    root = Path(__file__).resolve().parent.parent
    cands.append(root / "bin" / "llmproxy")
    w = shutil.which("llmproxy")
    if w:
        cands.append(Path(w))
    for c in cands:
        if c.exists() and os.access(c, os.X_OK):
            # Resolve the repo wrapper to its built binary when possible so
            # the sandboxed (isolated) launch uses a concrete path.
            if c.name == "llmproxy" and c.parent.name == "bin":
                root = c.parent.parent
                for cand in (root / "result-llmproxy" / "bin" / "llmproxy",
                             root / "ocaml" / "llmproxy" / "_build" /
                             "default" / "bin" / "main.exe"):
                    if cand.exists() and os.access(cand, os.X_OK):
                        return [str(cand)]
            return [str(c)]
    return [str(cands[1])]


def _quota_ledger(cdir: Path) -> Path:
    return cdir / "budget" / "quota.json"


def cell_quota(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    sub = _sub(args, "show")
    ledger_path = _quota_ledger(cdir)
    state = {"cell": cid, "port": cell["quota"]["port"],
             "tokens_per_hour": cell["quota"]["tokens_per_hour"],
             "ledger": str(ledger_path)}
    if ledger_path.exists():
        try:
            state["ledger_data"] = json.loads(ledger_path.read_text())
        except Exception as e:
            state["ledger_error"] = str(e)
    if sub == "show":
        # if the cell quota proxy is running, surface its /health. Isolated
        # cells run the proxy inside their netns, so probe from there.
        qport = cell["quota"]["port"]
        try:
            if _isolation_active(cell):
                if _cell_port_open(cell, qport):
                    state["proxy_health"] = _cell_http_get(cell, qport,
                                                           "/health")
            elif _port_open(qport):
                import urllib.request
                with urllib.request.urlopen(
                        f"http://127.0.0.1:{qport}/health", timeout=3) as r:
                    state["proxy_health"] = json.loads(r.read())
        except Exception as e:
            state["proxy_health_error"] = str(e)
        print(json.dumps(state, indent=2))
        return 0
    if sub == "proxy":
        act = getattr(args, "cell_sub2", None) or \
            getattr(args, "proxy_action", None)
        if act == "stop":
            stopped = quota_proxy_stop(cell)
            print(json.dumps({"ok": True, "cell": cid, "stopped": stopped}))
            return 0
        q = quota_setup(cell)
        st = quota_proxy_start(cell)
        _audit(cid, "cell.quota.proxy", {"port": cell["quota"]["port"],
                                         "started": st.get("started", False)})
        print(json.dumps({"ok": True, "cell": cid, "setup": q,
                          "proxy": st}, indent=2))
        return 0
    if sub == "reset":
        rec = {"cell": cid, "reset_at": _now(),
               "previous": (json.loads(ledger_path.read_text())
                            if ledger_path.exists() else None)}
        ledger_path.parent.mkdir(parents=True, exist_ok=True)
        ledger_path.write_text(json.dumps(
            {"cell": cid, "reset_at": _now(), "tokens_used": 0},
            indent=2, sort_keys=True))
        _audit(cid, "cell.quota.reset", {"previous_ledger": bool(rec["previous"])})
        print(json.dumps({"ok": True, "cell": cid, "reset": True}, indent=2))
        return 0
    raise SystemExit("agentctl cell quota: show|reset")


# --- comms snapshot (spec/cell.md §5) ---------------------------------------

def comms_snapshot(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    ev = cdir / "evidence" / "comms"
    ev.mkdir(parents=True, exist_ok=True)
    snap = {"cell": cid, "ts": _now(),
            "domain": cell["xmpp"]["domain"],
            "accounts": None, "mam_high_watermark": None}
    acct = cdir / "agent-xmpp" / "accounts.json"
    if acct.exists():
        try:
            snap["accounts"] = sorted(json.loads(acct.read_text()).keys())
        except Exception:
            snap["accounts"] = None
    # MAM high-watermark: count archived messages in the Prosody data store.
    data = cdir / "comms" / "prosody" / "data"
    snap["data_files"] = sorted(
        str(p.relative_to(data)) for p in data.rglob("*")
        if p.is_file())[:200] if data.is_dir() else []
    out = ev / f"snapshot-{time.strftime('%Y%m%d-%H%M%S')}.json"
    out.write_text(json.dumps(snap, indent=2, sort_keys=True))
    _audit(cid, "comms.snapshot", {"path": str(out.relative_to(cdir))})
    print(json.dumps({"ok": True, "cell": cid, "snapshot": str(out),
                      "accounts": snap["accounts"]}, indent=2))
    return 0


# --- evidence collect / report (spec/cell.md §8) ----------------------------

def _cell_audit_heads(cdir: Path) -> dict[str, Any]:
    heads: dict[str, Any] = {}
    main = verify_chain(cdir / "audit" / "cell.jsonl")
    heads["audit/cell.jsonl"] = {"head": main.get("last_hash"),
                                 "ok": main.get("ok"),
                                 "records": main.get("records")}
    comms = cdir / "comms" / "audit" / "comms.jsonl"
    if comms.exists():
        v = verify_chain(comms)
        heads["comms/audit/comms.jsonl"] = {"head": v.get("last_hash"),
                                            "ok": v.get("ok")}
    return heads


def cell_evidence(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    sub = _sub(args, "collect")
    report_id = f"r-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
    out_dir = cdir / "evidence" / report_id
    out_dir.mkdir(parents=True, exist_ok=True)
    artifacts: list[dict[str, Any]] = []

    def add(path: Path, rel: str) -> None:
        if path.is_file():
            h = hashlib.sha256(path.read_bytes()).hexdigest()
            dst = out_dir / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, dst)
            artifacts.append({"path": rel, "sha256": h,
                              "bytes": path.stat().st_size})

    add(cdir / "cell.json", "cell.json")
    add(cdir / "audit" / "cell.jsonl", "audit/cell.jsonl")
    for p in sorted((cdir / "audit" / "dsh").glob("*.jsonl")) \
            if (cdir / "audit" / "dsh").is_dir() else []:
        add(p, f"audit/dsh/{p.name}")
    comms = cdir / "comms" / "audit" / "comms.jsonl"
    add(comms, "comms/audit/comms.jsonl")
    for p in sorted((cdir / "evidence" / "comms").glob("*.json")) \
            if (cdir / "evidence" / "comms").is_dir() else []:
        add(p, f"comms/{p.name}")
    report = {
        "report_id": report_id, "cell": cid, "ts": _now(),
        "tier": cell["tier"], "isolation": cell.get("isolation"),
        "mirror_integrity": cell["mirror"]["integrity"],
        "isolation_caveat": cell.get("isolation_caveat"),
        "audit_heads": _cell_audit_heads(cdir),
        "artifacts": artifacts,
    }
    (out_dir / "report.json").write_text(
        json.dumps(report, indent=2, sort_keys=True))
    _chain_append(cdir / "audit" / "cell.jsonl",
                  {"cell_id": cid, "actor": "cell-controller",
                   "action": "cell.evidence.collect",
                   "detail": {"report_id": report_id,
                              "artifacts": len(artifacts)}})
    print(json.dumps({"ok": True, "cell": cid, "report_id": report_id,
                      "report": str(out_dir / "report.json"),
                      "artifacts": len(artifacts)}, indent=2))
    return 0




# --- cellquota proxy wiring (spec/cell.md §7) --------------------------------

def _quota_state_dir(cdir: Path) -> Path:
    """Controller-owned llmproxy state for the cell's quota proxy (0700)."""
    d = cdir / "budget" / "quota-proxy"
    d.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(d, 0o700)
    except OSError:
        pass
    return d


def _sandbox_python() -> str:
    """A python interpreter reachable inside the cell mount namespace."""
    return "/usr/bin/python3" if Path("/usr/bin/python3").exists() else \
        sys.executable


def _quota_proxy_bin(isolated: bool = False) -> list[str]:
    """The cellquota proxy is the OCaml llmproxy gateway binary.

    `isolated` is kept for callers: the sandbox ro-binds `/` and `/nix`, so
    the resolved absolute binary path is visible inside the cell too.
    """
    del isolated
    return _llmproxy_bin()


def _parse_cli_json(stdout: str) -> dict[str, Any]:
    """Parse JSON emitted by the llmproxy CLI (one-line or pretty-printed)."""
    text = (stdout or "").strip()
    try:
        return json.loads(text)
    except Exception:
        pass
    # take the last {...} block
    start = text.rfind("{")
    while start != -1:
        try:
            return json.loads(text[start:])
        except Exception:
            start = text.rfind("{", 0, start)
    raise ValueError("no JSON object in llmproxy output")


def _quota_run(args, state: Path, *rest: str) -> subprocess.CompletedProcess:
    # The OCaml llmproxy CLI (Cmdliner) takes --state after the subcommand.
    return subprocess.run([*_quota_proxy_bin(), *rest, "--state", str(state)],
                          capture_output=True, text=True, timeout=60)


def _quota_proxy_health(cell: dict[str, Any]) -> dict[str, Any] | None:
    port = cell["quota"]["port"]
    try:
        import urllib.request
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/health",
                                    timeout=2) as r:
            return json.loads(r.read())
    except Exception:
        return None


def _quota_provider(cell: dict[str, Any]) -> str:
    """Upstream provider name used for the cell's LLM traffic."""
    return str((cell.get("quota") or {}).get("provider") or "trymorse")


def _llmproxy_gateway_url() -> str | None:
    """The shared llmproxy gateway base URL, when one is configured.

    `AGENTCTL_LLMPROXY_URL` (e.g. http://10.200.0.1:18080) switches cells
    from a per-cell quota proxy to the shared in-house llmproxy gateway: the
    cell's DSH profile points at `<gateway>/p/<provider>` with a per-cell
    gateway key (`principal cell-<id>`), and the gateway's own ledger meters
    the cell's tokens.  Unset -> per-cell proxy (spec §7 default).
    """
    url = (os.environ.get("AGENTCTL_LLMPROXY_URL") or "").strip().rstrip("/")
    if not url:
        url = str(_llmproxy_gateway_config().get("url") or "").strip().rstrip("/")
    return url or None


def _llmproxy_gateway_config() -> dict[str, Any]:
    """Gateway settings from the controller config file (optional).

    `$AGENTCTL_LLMPROXY_CONFIG` or `~/.config/agent-native-os/llmproxy-gateway.json`,
    a JSON object `{"url": "http://10.200.0.1:18080", "state": "<gateway state dir>"}`.
    Lets a long-lived controller (DSH Web) pick up the shared gateway without
    a process env change.
    """
    path = (os.environ.get("AGENTCTL_LLMPROXY_CONFIG") or "").strip()
    cands = [Path(path)] if path else [
        Path.home() / ".config" / "agent-native-os" / "llmproxy-gateway.json"]
    for c in cands:
        try:
            if c.exists():
                d = json.loads(c.read_text())
                return d if isinstance(d, dict) else {}
        except Exception:
            pass
    return {}


def _llmproxy_gateway_state() -> Path | None:
    """State dir of the shared gateway (for issuing per-cell keys)."""
    st = (os.environ.get("AGENTCTL_LLMPROXY_STATE") or "").strip()
    if not st:
        st = str(_llmproxy_gateway_config().get("state") or "").strip()
    if not st:
        return None
    p = Path(st)
    return p if p.is_dir() else None


def _gateway_host_port(url: str) -> tuple[str, int]:
    """host, port of an http://host:port URL (default port 80)."""
    from urllib.parse import urlparse
    u = urlparse(url)
    return (u.hostname or "127.0.0.1"), (u.port or 80)


def _ensure_gateway_egress(cell: dict[str, Any]) -> bool:
    """Add the shared gateway's host:port to the cell's egress allowlist.

    The cell reaches the gateway through the egress veth (bridge gateway
    address); the allowlist must name it.  Returns True when an entry was
    added (the caller re-writes cell.json).
    """
    url = _llmproxy_gateway_url()
    if not url:
        return False
    host, port = _gateway_host_port(url)
    entry = f"{host} tcp {port}"
    net = cell.setdefault("network", {})
    eg = net.setdefault("egress", [])
    if entry in eg:
        return False
    eg.append(entry)
    return True


def quota_setup(cell: dict[str, Any], *, provider: str = "trymorse",
                base_url: str = "https://inference.trymorse.ai/v1",
                api_key_env: str = "TRYMORSE_API_KEY") -> dict[str, Any]:
    """Register the provider and issue a cell key in the cell's proxy state.

    The real provider key is resolved from the controller credential store
    and written only into the controller-owned proxy state (0600); the cell
    profile receives a dummy key (`sk-cell-dummy-…` placeholder is not used:
    the real *proxy* key is the cell's credential, the *provider* key never
    leaves the controller).
    """
    cid = cell["id"]
    cdir = _cell_dir(cid)
    gw = _llmproxy_gateway_url()
    if gw:
        return _quota_setup_gateway(cell, gw, provider)
    state = _quota_state_dir(cdir)
    out: dict[str, Any] = {"state": str(state)}
    real = _read_credential(api_key_env)
    if real:
        r = _quota_run(None, state, "provider", "add", provider,
                       "--base-url", base_url, "--api-key-file",
                       str(state / "provider.key"), "--force")
        # write the key file 0600 then retry if first call lacked it
        if not (state / "provider.key").exists():
            (state / "provider.key").write_text(real)
            os.chmod(state / "provider.key", 0o600)
            r = _quota_run(None, state, "provider", "add", provider,
                           "--base-url", base_url, "--api-key-file",
                           str(state / "provider.key"), "--force")
        out["provider_rc"] = r.returncode
        if r.returncode != 0:
            out["provider_error"] = (r.stderr or r.stdout).strip()[-300:]
    else:
        out["provider_error"] = f"no {api_key_env} credential on the controller"
    # issue a cell key with the cell's token budget
    key_file = state / "cell-key.json"
    key = None
    if key_file.exists():
        try:
            key = json.loads(key_file.read_text()).get("key")
        except Exception:
            key = None
    if not key:
        r = _quota_run(None, state, "key", "issue", "--principal",
                       f"cell-{cid}", "--provider", provider,
                       "--max-tokens-per-hour",
                       str(cell["quota"]["tokens_per_hour"]))
        if r.returncode == 0:
            try:
                data = _parse_cli_json(r.stdout)
                key = data.get("key")
                key_file.write_text(json.dumps(
                    {"id": data.get("id"), "key": key}, indent=2))
                os.chmod(key_file, 0o600)
                out["key_id"] = data.get("id")
            except Exception as e:
                out["key_error"] = str(e)
        else:
            out["key_error"] = (r.stderr or r.stdout).strip()[-300:]
    out["has_key"] = bool(key)
    return out


def quota_proxy_start(cell: dict[str, Any]) -> dict[str, Any]:
    """Start the cellquota proxy (spec §7).

    Isolated cells run the proxy *inside the cell's sandbox* (same loopback-
    only netns as DSH) as a supervisor service, so the profile's rewritten
    `baseURL http://127.0.0.1:<quota-port>` is reachable from the cell. The
    proxy state stays controller-owned (0700, outside the cell-readable
    paths) and the real provider key never enters the cell profile.
    """
    cid = cell["id"]
    cdir = _cell_dir(cid)
    if _llmproxy_gateway_url():
        return {"started": False, "skipped": "shared-gateway",
                "gateway": _llmproxy_gateway_url()}
    state = _quota_state_dir(cdir)
    port = cell["quota"]["port"]
    iso = _isolation_active(cell)
    cmd = [*_quota_proxy_bin(isolated=iso), "serve", "--host", "127.0.0.1",
           "--port", str(port), "--state", str(state)]
    if iso:
        if not _supervisor_alive(cdir):
            return {"started": False, "port": port,
                    "error": "cell supervisor not running (start comms first)"}
        # Inside the cell netns the proxy is reached at 127.0.0.1:<port>.
        if _cell_port_open(cell, port):
            return {"already_running": True, "port": port}
        ok = _supervisor_ctl(cell, "add", "quota", cmd)
        if not ok:
            return {"started": False, "port": port,
                    "error": "supervisor refused quota service"}
        started = _wait_port(port, 15, cell=cell)
        return {"started": started, "port": port, "in_cell_netns": True}
    if _port_open(port):
        return {"already_running": True, "port": port}
    run = cdir / "run"
    run.mkdir(exist_ok=True)
    lf = open(run / "quota.log", "ab")
    p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, start_new_session=True)
    (run / "quota.pid").write_text(f"{p.pid}\n")
    if not _wait_port(port, 15):
        return {"started": False, "port": port, "pid": p.pid}
    return {"started": True, "port": port, "pid": p.pid}


def quota_proxy_stop(cell: dict[str, Any]) -> bool:
    cid = cell["id"]
    cdir = _cell_dir(cid)
    if _isolation_active(cell) and _supervisor_alive(cdir):
        _supervisor_ctl(cell, "stop", "quota")
        return True
    pf = cdir / "run" / "quota.pid"
    stopped = False
    if pf.exists():
        try:
            pid = int(pf.read_text().strip())
            _stop_pid(pid, 15, 5.0)
            stopped = True
        except Exception:
            pass
        pf.unlink(missing_ok=True)
    return stopped


def _quota_setup_gateway(cell: dict[str, Any], gateway: str,
                         provider: str) -> dict[str, Any]:
    """Shared llmproxy gateway mode: issue a per-cell gateway key.

    The key is issued on the gateway's state dir (controller-owned, 0600),
    bound to `principal cell-<id>` with the cell's tokens_per_hour, and kept
    in the cell's `quota-key.txt` (env CELL_QUOTA_KEY).  No per-cell proxy
    is started; the cell's profile points at `<gateway>/p/<provider>`.
    """
    cid = cell["id"]
    cdir = _cell_dir(cid)
    out: dict[str, Any] = {"gateway": gateway, "mode": "shared-gateway"}
    state = _llmproxy_gateway_state()
    key_file = cdir / "dsh-home" / "quota-key.txt"
    if state is None:
        out["error"] = ("AGENTCTL_LLMPROXY_STATE not set/not a dir; cannot "
                        "issue a per-cell gateway key")
        out["has_key"] = key_file.exists()
        return out
    key = None
    if key_file.exists():
        try:
            key = key_file.read_text().strip() or None
        except OSError:
            key = None
    if not key:
        r = _quota_run(None, state, "key", "issue", "--principal",
                       f"cell-{cid}", "--provider", provider,
                       "--max-tokens-per-hour",
                       str(cell["quota"]["tokens_per_hour"]))
        if r.returncode == 0:
            try:
                data = _parse_cli_json(r.stdout)
                key = data.get("key")
                key_file.parent.mkdir(parents=True, exist_ok=True)
                key_file.write_text(key or "")
                os.chmod(key_file, 0o600)
                out["key_id"] = data.get("id")
            except Exception as e:
                out["key_error"] = str(e)
        else:
            out["key_error"] = (r.stderr or r.stdout).strip()[-300:]
    out["has_key"] = bool(key)
    return out


def _rewrite_profile_for_quota(cell: dict[str, Any], proxy_key: str | None,
                               port: int) -> None:
    """Point the cell profile's provider baseURL at the cell quota proxy and
    put the proxy key (not the provider key) in the cell's API-key env.

    The provider block in cordis.patch.yml carries `baseURL:` and
    `apiKeyEnv:`. We set baseURL to http://127.0.0.1:<port>/v1 and change
    apiKeyEnv to the cell proxy key env var (CELL_QUOTA_KEY) which the cell
    env provides.
    """
    cdir = _cell_dir(cell["id"])
    patch = cdir / "dsh-home" / "profiles" / cell["dsh"]["profile"] / \
        "cordis.patch.yml"
    if not patch.exists():
        return
    text = patch.read_text()
    gw = _llmproxy_gateway_url()
    if gw:
        # shared in-house gateway: the /p/<provider> path selects the
        # upstream (trymorse), the per-cell gateway key authenticates.
        base = f"{gw}/p/{_quota_provider(cell)}"
    else:
        base = f"http://127.0.0.1:{port}/v1"
    text = re.sub(r"(baseURL:\s*)\S+", lambda m: m.group(1) + base, text)
    text = re.sub(r"(apiKeyEnv:\s*)\S+", r"\1CELL_QUOTA_KEY", text)
    patch.write_text(text)
    if proxy_key:
        kf = cdir / "dsh-home" / "quota-key.txt"
        kf.write_text(proxy_key)
        try:
            os.chmod(kf, 0o600)
        except OSError:
            pass


# --- start / stop (cell-level: comms + dsh) ---------------------------------

def cell_start(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    if cell["status"] == "QUARANTINED":
        return _err("cell is QUARANTINED; cannot start", "quarantined")
    # Tier-2 precheck: fail early with needs_root instead of failing deep
    # inside comms when the root provisioning step has not run (cheap: stat
    # owner + sudoers file existence; no sudo is executed).
    gate = _tier2_access_gate(cell, "start")
    if gate is not None:
        return gate
    if _ensure_gateway_egress(cell):
        _write_cell(cid, cell)
        cell = _read_cell(cid)
    q = quota_setup(cell)
    key = None
    kf = _quota_state_dir(_cell_dir(cid)) / "cell-key.json"
    if kf.exists():
        try:
            key = json.loads(kf.read_text()).get("key")
        except Exception:
            key = None
    _rewrite_profile_for_quota(cell, key, cell["quota"]["port"])
    # comms first: it starts the cell sandbox (supervisor) the quota proxy
    # and DSH join so they share the cell's loopback-only netns.
    rc = comms_start(args)
    if rc != 0:
        return rc
    cell = _read_cell(cid)
    qs = quota_proxy_start(cell)
    cell["quota"]["proxy"] = {"started": qs.get("started", False),
                              "port": cell["quota"]["port"],
                              "key_id": q.get("key_id")}
    _write_cell(cid, cell)
    _audit(cid, "cell.quota.proxy", {"port": cell["quota"]["port"],
                                     "started": qs.get("started", False)})
    rc = dsh_start(args)
    if rc != 0:
        return rc
    cell = _read_cell(cid)
    cell["status"] = "active"
    cell["lifecycle"]["last_activity"] = _now()
    _write_cell(cid, cell)
    _audit(cid, "cell.start", {})
    print(json.dumps({"ok": True, "cell": cid, "status": "active"}))
    return 0


def cell_stop(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    # stop DSH first, comms last (spec §9: drain, comms stopped last)
    dsh_stop(args)
    comms_stop(args)
    quota_proxy_stop(cell)
    cell = _read_cell(cid)
    cell["status"] = "stopped"
    _write_cell(cid, cell)
    _audit(cid, "cell.stop", {})
    print(json.dumps({"ok": True, "cell": cid, "status": "stopped"}))
    return 0


# --- snapshot / clone / reprovision (spec/cell.md §9) -----------------------

def cell_snapshot(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    cdir = _cell_dir(cid)
    v = verify_chain(cdir / "audit" / "cell.jsonl")
    if not v["ok"] and not getattr(args, "force", False):
        return _err("audit chain unverified; pass --force to snapshot anyway",
                    "audit_unverified")
    if _mirror_throttle_check(cell) and not getattr(args, "force", False):
        return _err("mirror lag throttle: spool over limits (mirror.lag); "
                    "pass --force to snapshot anyway", "mirror_lag")
    snaps = cdir / "snapshots"
    snaps.mkdir(exist_ok=True)
    sid = f"s-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
    dst = snaps / sid
    dst.mkdir(parents=True, exist_ok=True)
    copied = 0
    for sub in ("dsh-home", "workspace", "agent-xmpp", "comms", "budget"):
        src = cdir / sub
        if src.is_dir():
            shutil.copytree(src, dst / sub, dirs_exist_ok=True)
            copied += 1
    meta = {"snapshot_id": sid, "cell": cid, "ts": _now(),
            "audit_ok": v["ok"], "audit_head": v.get("last_hash"),
            "subdirs": copied}
    (dst / "snapshot.json").write_text(json.dumps(meta, indent=2,
                                                  sort_keys=True))
    _audit(cid, "cell.snapshot", {"snapshot_id": sid, "audit_ok": v["ok"]})
    # enforce snapshot_retention
    keep = int(cell["lifecycle"].get("snapshot_retention", 3))
    existing = sorted(p for p in snaps.iterdir() if p.is_dir())
    for old in existing[:-keep] if keep > 0 else []:
        shutil.rmtree(old, ignore_errors=True)
    print(json.dumps({"ok": True, "cell": cid, "snapshot_id": sid,
                      "path": str(dst)}, indent=2))
    return 0


def cell_clone(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    if cell["status"] == "active":
        return _err("clone requires a stopped source cell", "bad_state")
    spec_path = getattr(args, "to", None) or getattr(args, "spec", None)
    spec = _load_spec(spec_path)
    errs = _validate_spec(spec)
    if errs:
        return _err("; ".join(errs), "spec_invalid")
    new_id = "c-" + secrets.token_hex(4)
    new_dir = _cell_dir(new_id)

    def _alloc(reg):
        idx = _alloc_index(reg, None)
        plan = _plan_for_index(idx, _registry_uids(reg))
        reg["cells"][new_id] = {"index": idx, "created_at": _now(),
                                "cloned_from": cid}
        return plan
    try:
        plan = _alloc_locked(_alloc)
    except SystemExit as e:
        return _err(str(e), "alloc_exhausted")
    try:
        shutil.copytree(_cell_dir(cid), new_dir,
                        ignore=shutil.ignore_patterns("run", "snapshots"))
    except Exception as e:
        shutil.rmtree(new_dir, ignore_errors=True)
        return _err(f"clone copy failed: {e}", "clone_failed")
    new_cell = json.loads((new_dir / "cell.json").read_text())
    domain = f"{new_id}.cells.local"
    new_cell.update({
        "id": new_id, "root": str(new_dir), "index": plan["index"],
        "display_base": plan["display_base"],
        "port_base": plan["port_base"], "ports": plan["ports"],
        "status": "created", "created_at": _now(),
        "cloned_from": cid,
    })
    new_cell["xmpp"] = {"domain": domain, "c2s_port": plan["ports"]["xmpp_c2s"],
                        "muc_domain": f"conference.{domain}"}
    new_cell["msgboard"] = {"port": plan["ports"]["msgboard"]}
    new_cell["dsh"]["web_port"] = plan["ports"]["dsh_web"]
    # Apply the target specification (tier, resources, quota, lifecycle, …).
    _apply_spec_to_cell(new_cell, spec, plan)
    # regenerate credentials + chains (new domain, new genesis)
    acct = new_dir / "agent-xmpp" / "accounts.json"
    if acct.exists():
        try:
            accts = json.loads(acct.read_text())
            for name, rec in accts.items():
                rec["jid"] = f"{name}@{domain}"
                rec["password"] = secrets.token_urlsafe(18)
            acct.write_text(json.dumps(accts, indent=2))
        except Exception:
            pass
    # Spec §5: cloning regenerates all credentials. Drop the msgboard board
    # state (operator token + per-agent join tokens + DB) and the bridge key
    # so the clone gets fresh ones at comms start.
    mb_dir = new_dir / "comms" / "msgboard"
    if mb_dir.is_dir():
        shutil.rmtree(mb_dir / "board-data", ignore_errors=True)
    for stale in (new_dir / "comms" / "msgboard" / "agent-tokens.json",
                  new_dir / "comms" / "bridge.key"):
        stale.unlink(missing_ok=True)
    (new_dir / "audit" / "cell.jsonl").unlink(missing_ok=True)
    (new_dir / "comms" / "audit" / "comms.jsonl").unlink(missing_ok=True)
    _write_cell(new_id, new_cell)
    _chain_append(new_dir / "audit" / "cell.jsonl",
                  {"cell_id": new_id, "actor": "cell-controller",
                   "action": "cell.cloned_from",
                   "detail": {"source": cid,
                              "source_audit_hash":
                                  verify_chain(_cell_dir(cid) / "audit" /
                                               "cell.jsonl").get("last_hash")}})
    print(json.dumps({"ok": True, "cell": new_id, "cloned_from": cid},
                     indent=2))
    return 0


def cell_reprovision(args) -> int:
    cid = _cid(args)
    _read_cell(cid)
    rc = dsh_init(args)
    if rc != 0:
        return rc
    _audit(cid, "cell.reprovision", {})
    print(json.dumps({"ok": True, "cell": cid, "reprovisioned": True}))
    return 0


# --- fleet status (spec/cell.md §8/§9) --------------------------------------

def _fleet_once(_args) -> int:
    cells = []
    d = _cells_dir()
    if d.is_dir():
        for p in sorted(d.glob("*/cell.json")):
            try:
                c = json.loads(p.read_text())
            except Exception:
                continue
            health = _cell_health(c)
            state = c["status"]
            if (c.get("audit") or {}).get("verified") is False or \
                    health["mirror_lag"] > 1000:
                state = "QUARANTINED"
            elif state == "active" and (health["memory_pressure_avg10"] > 25
                                        or health["oom_kill"] > 0):
                state = "DEGRADED"
            cells.append({"id": c["id"], "status": state,
                          "tier": c["tier"],
                          "mirror_integrity": c["mirror"]["integrity"],
                          "health": health,
                          "shared_budget": health.get("shared_budget")})
    print(json.dumps({"cells": cells, "count": len(cells)}, indent=2))
    return 0


def _gateway_doctor_checks() -> list[tuple[str, bool, str]]:
    """Optional shared-gateway / tier-2 readiness checks for `cell doctor`.

    All are informational (required=False): a host in per-cell quota proxy
    mode reports "not configured" and stays ok, so the doctor exit code only
    reflects the required dependencies.  Never raises: each probe is bounded
    (2s socket timeout, 15s subprocess timeout).
    """
    out: list[tuple[str, bool, str]] = []
    # 1. controller gateway config present and valid (url + state)
    env_url = (os.environ.get("AGENTCTL_LLMPROXY_URL") or "").strip()
    env_state = (os.environ.get("AGENTCTL_LLMPROXY_STATE") or "").strip()
    cfg = _llmproxy_gateway_config()
    url = _llmproxy_gateway_url()
    if not url:
        out.append(("llmproxy-gateway-config", True,
                    "not configured (per-cell quota proxy mode)"))
    else:
        from urllib.parse import urlparse
        u = urlparse(url)
        url_ok = u.scheme in ("http", "https") and bool(u.hostname)
        state_raw = env_state or str(cfg.get("state") or "").strip()
        state_ok = bool(state_raw) and Path(state_raw).is_dir()
        src = "env" if env_url else "config file"
        detail = f"{url} ({src})"
        if not url_ok:
            detail += "; invalid url (want http://host:port)"
        if not state_ok:
            detail += ("; state dir missing"
                       if state_raw else "; state dir not set")
        out.append(("llmproxy-gateway-config", url_ok and state_ok, detail))
    # 2. gateway /health reachable
    if not url:
        out.append(("llmproxy-gateway-health", True, "not configured"))
    else:
        try:
            import urllib.request
            with urllib.request.urlopen(f"{url}/health", timeout=2) as r:
                code = getattr(r, "status", 200)
                r.read(4096)
            ok = 200 <= code < 300
            out.append(("llmproxy-gateway-health", ok,
                        f"{url}/health HTTP {code}"))
        except Exception as e:
            out.append(("llmproxy-gateway-health", False,
                        f"{url}/health unreachable: {str(e)[:120]}"))
    # 3. gateway host:port listening (TCP connect) + bridge address presence
    if not url:
        out.append(("gateway-bind", True, "not configured"))
    else:
        host, port = _gateway_host_port(url)
        reachable = False
        try:
            import socket
            with socket.create_connection((host, port), timeout=2):
                reachable = True
        except Exception:
            reachable = False
        # 10.200.0.0/16 is the agentctl-cells0 bridge; a gateway bound to
        # that address needs the bridge (provisioned by provision-cell.sh).
        bridge_addr = host.startswith("10.200.")
        if reachable:
            out.append(("gateway-bind", True, f"{host}:{port} listening"))
        else:
            detail = f"{host}:{port} not listening"
            if bridge_addr:
                detail += (f"; bridge address {host} requires "
                           "agentctl-cells0 (sudo scripts/provision-cell.sh "
                           "--apply --cell <id>)")
            out.append(("gateway-bind", False, detail))
    # 4. cells bridge interface
    ip_bin = shutil.which("ip")
    if not ip_bin:
        out.append(("cells-bridge", False,
                    "ip(8) not found; agentctl-cells0 not present"))
    else:
        try:
            r = subprocess.run([ip_bin, "link", "show", "agentctl-cells0"],
                               capture_output=True, text=True, timeout=5)
            present = r.returncode == 0
            out.append(("cells-bridge", present,
                        "agentctl-cells0 present" if present else
                        "agentctl-cells0 missing (run scripts/provision-cell.sh"
                        " --apply --cell <id> as root)"))
        except Exception as e:
            out.append(("cells-bridge", False,
                        f"agentctl-cells0 check failed: {str(e)[:120]}"))
    # 5. tier-2 provisioning state (only when tier-2 cells exist)
    tier2: list[str] = []
    d = _cells_dir()
    if d.is_dir():
        for p in sorted(d.glob("*/cell.json")):
            try:
                c = json.loads(p.read_text())
            except Exception:
                continue
            if c.get("tier") == "service-account":
                tier2.append(str(c.get("id") or p.parent.name))
    if not tier2:
        out.append(("provisioning", True, "no tier-2 cells"))
    else:
        script = _provision_script()
        failing: list[str] = []
        for cid in tier2:
            try:
                r = subprocess.run([str(script), "--check", "--cell", cid],
                                   capture_output=True, text=True, timeout=15)
                if r.returncode != 0:
                    failing.append(cid)
            except Exception:
                failing.append(cid)
        if failing:
            out.append(("provisioning", False,
                        f"not provisioned: {', '.join(failing)} "
                        "(sudo scripts/provision-cell.sh --apply --cell <id>)"))
        else:
            out.append(("provisioning", True,
                        f"tier-2 cells provisioned: {', '.join(tier2)}"))
    return out


def cell_doctor(args) -> int:
    """Preflight the cell runtime dependencies (spec/cell.md §11).

    Reports what the cell stack needs on the host so an operator can install
    missing pieces: prosody + prosodyctl (XMPP), the msgboard source, bubblewrap
    (tier-1 sandbox), nftables (egress), and seccomp support. Exits non-zero
    when a required dependency is missing.
    """
    checks: list[dict[str, Any]] = []

    def add(name: str, ok: bool, detail: str, required: bool = True) -> None:
        checks.append({"name": name, "ok": ok, "detail": detail,
                       "required": required})

    p = shutil.which("prosody")
    add("prosody", bool(p), p or "not found on PATH (apt install prosody)")
    pc = shutil.which("prosodyctl")
    add("prosodyctl", bool(pc),
        pc or "not found on PATH (apt install prosody)")
    try:
        mb = _msgboard_source()
    except Exception:
        mb = None
    add("msgboard", mb is not None,
        str(mb[0]) if mb else "msgboard source not found (set MSGBOARD_SOURCE)")
    bwrap = shutil.which("bwrap")
    add("bwrap", bool(bwrap),
        bwrap or "not found on PATH (apt install bubblewrap)")
    nft = shutil.which("nft")
    add("nft", bool(nft), nft or "not found on PATH (apt install nftables)",
        required=False)
    sec = _seccomp_supported()
    add("seccomp", sec, "BPF seccomp supported" if sec else
        "not supported (tier-1 isolation degrades)")
    # optional: shared-vhost prosody module present
    mod = _checkout_root() / "spec" / "prosody-modules" / "mod_cell_quota.lua"
    add("shared-vhost-quota-module", mod.exists(), str(mod))
    # the per-cell quota proxy is the OCaml llmproxy gateway binary
    lp = _llmproxy_bin()
    lp_ok = bool(lp) and Path(lp[0]).exists() and os.access(lp[0], os.X_OK)
    add("llmproxy", lp_ok, lp[0] if lp_ok else
        "llmproxy binary not found (nix build .#llmproxy)")
    # optional: shared-gateway / tier-2 readiness (never affects exit code)
    for name, ok, detail in _gateway_doctor_checks():
        add(name, ok, detail, required=False)
    required_ok = all(c["ok"] for c in checks if c["required"])
    print(json.dumps({"ok": required_ok, "checks": checks}, indent=2))
    return 0 if required_ok else 1


def fleet_status(args) -> int:
    if getattr(args, "watch", False):
        interval = float(getattr(args, "interval", 2.0) or 2.0)
        try:
            while True:
                _fleet_once(args)
                sys.stdout.flush()
                time.sleep(interval)
        except KeyboardInterrupt:
            return 0
    return _fleet_once(args)


# --- token-leak auditor (spec/cell.md §5) -----------------------------------

_TOKEN_SHAPE = re.compile(r"fbt_[0-9a-f]{16}\.[A-Za-z0-9_-]{20,}")


def comms_token_audit(cell: dict[str, Any]) -> dict[str, Any]:
    """Scan msgboard messages + board blobs for token-shaped strings.

    A leaked bearer token (`fbt_<cred_id>.<secret>`) in any channel message
    or blob is audited as `comms.token_leak` and the operator token is
    rotated (reissue). Returns the audit result.
    """
    cid = cell["id"]
    cdir = _cell_dir(cid)
    hits: list[dict[str, Any]] = []
    for ch in ("general", "tasks", "alerts"):
        for m in _msgboard_messages(cell, ch, limit=200):
            text = str(m.get("text") or m.get("body") or "")
            if _TOKEN_SHAPE.search(text):
                hits.append({"channel": ch, "message_id": m.get("id"),
                             "match": "token-shaped string"})
    # scan the board data dir for token strings (blobs / sqlite text)
    bdata = cdir / "comms" / "msgboard" / "board-data"
    if bdata.is_dir():
        for p in bdata.rglob("*"):
            if p.is_file() and p.stat().st_size < 8 * 1024 * 1024:
                try:
                    raw = p.read_bytes()
                except OSError:
                    continue
                if _TOKEN_SHAPE.search(raw.decode("utf-8", "ignore")):
                    hits.append({"file": str(p.relative_to(cdir)),
                                 "match": "token-shaped string"})
    out = {"cell": cid, "leaks": hits, "count": len(hits)}
    if hits:
        _comms_audit(cid, "comms.token_leak", {"count": len(hits),
                                               "targets": hits[:20]})
        # Collect leaked credential ids (token shape fbt_<cred_id>.<secret>)
        leaked_creds: set[str] = set()
        raw_texts = [str(m.get("text") or m.get("body") or "")
                     for ch in ("general", "tasks", "alerts")
                     for m in _msgboard_messages(cell, ch, limit=200)]
        if bdata.is_dir():
            for p2 in bdata.rglob("*"):
                if p2.is_file() and p2.stat().st_size < 8 * 1024 * 1024:
                    try:
                        raw_texts.append(p2.read_bytes().decode("utf-8",
                                                               "ignore"))
                    except OSError:
                        continue
        for t in raw_texts:
            for m2 in _TOKEN_SHAPE.finditer(t):
                leaked_creds.add(m2.group(0)[4:].split(".", 1)[0])
        # Revoke leaked per-agent tokens FIRST, with the current (still
        # valid) operator token; then reissue them.
        atokens_file = cdir / "comms" / "msgboard" / "agent-tokens.json"
        op_tok = _msgboard_operator_token(cdir)
        if leaked_creds and atokens_file.exists() and op_tok:
            try:
                atoks = json.loads(atokens_file.read_text())
            except Exception:
                atoks = {}
            _, mport = _comms_ports(cell)
            revoked: list[str] = []
            for agent_name, rec in list(atoks.items()):
                tok = (rec or {}).get("token") or ""
                cred = tok[4:].split(".", 1)[0] if tok.startswith("fbt_") else ""
                if cred and cred in leaked_creds:
                    try:
                        _cell_http_delete(cell, mport,
                                          f"/v1/tokens/{cred}", token=op_tok)
                        atoks.pop(agent_name, None)
                        revoked.append(agent_name)
                        _comms_audit(cid, "comms.token_revoke",
                                     {"agent": agent_name, "cred_id": cred})
                    except Exception as e:
                        _comms_audit(cid, "comms.token_revoke_failed",
                                     {"agent": agent_name,
                                      "error": str(e)[-200:]})
            atokens_file.write_text(json.dumps(atoks, indent=2))
            os.chmod(atokens_file, 0o600)
            for agent_name in revoked:
                _msgboard_issue_agent_token(cell, agent_name)
        # Rotate the operator token via the msgboard CLI (writing random text
        # to operator.token would break auth: the server only accepts
        # fbt_-shaped credentials it issued).
        mb_argv = _msgboard_argv(cell)
        if mb_argv and bdata.is_dir():
            try:
                r = subprocess.run([*mb_argv, "rotate-operator-token",
                                    "--data-dir", str(bdata)],
                                   capture_output=True, text=True,
                                   timeout=60)
                if r.returncode == 0:
                    _comms_audit(cid, "comms.token_reissue",
                                 {"kind": "operator_token"})
            except Exception:
                pass
    return out


def cell_comms_token_audit(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    out = comms_token_audit(cell)
    print(json.dumps(out, indent=2))
    return 0


# --- mirror lag throttle (spec/cell.md §8) ----------------------------------

MIRROR_MAX_RECORDS = 10_000
MIRROR_MAX_BYTES = 256 * 1024 * 1024


def _mirror_lag_state(cell: dict[str, Any]) -> dict[str, Any]:
    cdir = _cell_dir(cell["id"])
    spool = cdir / "mirror" / "spool"
    records = sorted(spool.glob("*.json")) if spool.is_dir() else []
    total = 0
    try:
        total = sum(p.stat().st_size for p in records)
    except OSError:
        pass
    throttled = (len(records) > MIRROR_MAX_RECORDS
                 or total > MIRROR_MAX_BYTES)
    return {"records": len(records), "bytes": total,
            "throttled": throttled, "max_records": MIRROR_MAX_RECORDS,
            "max_bytes": MIRROR_MAX_BYTES}


def _mirror_throttle_check(cell: dict[str, Any]) -> bool:
    """Record `mirror.lag` and return True when the spool is over limits."""
    st = _mirror_lag_state(cell)
    if st["throttled"]:
        try:
            _chain_append(_cell_dir(cell["id"]) / "audit" / "cell.jsonl",
                          {"cell_id": cell["id"], "actor": "cell-controller",
                           "action": "mirror.lag", "detail": st})
        except Exception:
            pass
    return st["throttled"]



def cell_exec(args) -> int:
    """Headless one-shot exec inside a cell's isolation boundary (spec §6
    parent→cell control path 3, diagnostics).

    Runs the command wrapped in the cell's isolation boundary (bwrap netns/
    mount/pid ns, and tier-2 setpriv/seccomp/hidepid) with the cell's env,
    and prints the wrapped result. It is a *fresh* netns per invocation, so it
    cannot reach services running in the cell's own supervisor netns (use
    `cell comms status` for those).
    """
    cid = _cid(args)
    cell = _read_cell(cid)
    # argparse's positional slots eat the command words (cell_sub/cell_sub2/
    # cell_id), so always take the command from the raw argv after `--`.
    if getattr(args, "_api_command", False):
        # direct API call: the command was passed explicitly
        cmd = list(getattr(args, "exec_cmd", None) or [])
    else:
        # CLI: argparse's positional slots eat option-like words (-c), so
        # always take the command from the raw argv after `--`.
        raw = list(sys.argv)
        cmd = raw[raw.index("--") + 1:] if "--" in raw else \
            list(getattr(args, "exec_cmd", None) or [])
    if not cmd:
        return _err("cell exec needs a command after --", "exec_missing")
    argv = _cell_exec_argv(cell, cmd)
    env = _cell_env(cell)
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=120,
                           env=env)
    except Exception as e:
        return _err(f"exec failed: {e}", "exec_failed")
    _audit(cid, "cell.exec", {"cmd": cmd, "rc": r.returncode})
    print(json.dumps({"ok": r.returncode == 0, "rc": r.returncode,
                      "stdout": r.stdout, "stderr": r.stderr}, indent=2))
    return 0 if r.returncode == 0 else 1


# --- parent -> cell control (spec §6): DSH web API session/prompt -----------

_DSH_WEB_LINE = re.compile(r"dsh web:\s+http://\S+?[?&]token=([A-Za-z0-9_-]+)")


def _dsh_web_port(cell: dict[str, Any]) -> int:
    return (PORT_DSH_WEB + 3080) if _isolation_active_ports(cell) else \
        cell["ports"]["dsh_web"]


def _dsh_token_path(cell: dict[str, Any]) -> Path:
    return _cell_dir(cell["id"]) / "dsh-token"


def _dsh_launch_token(cell: dict[str, Any]) -> str | None:
    """The cell DSH process launch token, held controller-side (0600).

    DSH prints `dsh web: http://127.0.0.1:<port>/?token=<token>` at startup;
    the controller records it in `dsh-token` and uses it for the /connect
    exchange (spec §6: the token stays controller-side, never in the cell
    profile).
    """
    tp = _dsh_token_path(cell)
    # Isolated cells run DSH under the supervisor, whose stdout goes to
    # run/supervisor.log; non-isolated cells write run/dsh.log.  Always take
    # the newest log line: a restarted DSH prints a fresh token, and a stale
    # cached dsh-token would 401.
    run_dir = _cell_dir(cell["id"]) / "run"
    m = None
    for name in ("dsh.log", "supervisor.log"):
        try:
            text = (run_dir / name).read_text(errors="replace")
        except OSError:
            continue
        for m in _DSH_WEB_LINE.finditer(text):
            pass
    if m is None:
        try:
            tok = tp.read_text().strip()
            if tok:
                return tok
        except OSError:
            pass
        return None
    tok = m.group(1)
    tp.parent.mkdir(parents=True, exist_ok=True)
    tp.write_text(tok)
    try:
        os.chmod(tp, 0o600)
    except OSError:
        pass
    return tok


def _dsh_http(cell: dict[str, Any], method: str, path: str,
              body: dict[str, Any] | None = None,
              headers: dict[str, str] | None = None,
              timeout: float = 10.0) -> tuple[int, dict[str, str], str]:
    """One HTTP request to the cell's DSH web port, inside the cell netns.

    Returns (status, lower-cased headers, body text). Runs through the
    supervisor probe so it reaches a DSH listening in the cell's own
    loopback-only netns (or the controller netns when not isolated).
    """
    port = _dsh_web_port(cell)
    hdrs = dict(headers or {})
    if not _isolation_active(cell):
        # Non-isolated cell: DSH listens on the controller's loopback.
        import urllib.error
        import urllib.request
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}{path}", data=data, headers=hdrs,
            method=method)
        # Do not follow redirects: /connect answers 302 with the API cookie
        # (and the redirect target would 401 without it).
        class _NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, *a, **k):
                return None
        opener = urllib.request.build_opener(_NoRedirect)
        try:
            with opener.open(req, timeout=timeout) as r:
                return r.status, {k.lower(): v for k, v in r.headers.items()}, \
                    r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            return e.code, {k.lower(): v for k, v in e.headers.items()}, \
                e.read().decode("utf-8", "replace")
    script = (
        "import json,sys,urllib.request,urllib.error\n"
        f"url='http://127.0.0.1:{port}{path}'\n"
        f"data={json.dumps(body).encode() if body is not None else None!r}\n"
        f"hdr={hdrs!r}\n"
        f"req=urllib.request.Request(url,data=data,headers=hdr,"
        f"method={method!r})\n"
        "class _NR(urllib.request.HTTPRedirectHandler):\n"
        "    def redirect_request(self, *a, **k): return None\n"
        "op=urllib.request.build_opener(_NR)\n"
        "try:\n"
        f"    r=op.open(req,timeout={timeout})\n"
        "    code=r.status; h=dict(r.headers.items()); text=r.read().decode('utf-8','replace')\n"
        "except urllib.error.HTTPError as e:\n"
        "    code=e.code; h=dict(e.headers.items()); text=e.read().decode('utf-8','replace')\n"
        "sys.stdout.write(json.dumps({'code':code,'headers':h,'body':text}))\n"
    )
    r = _cell_service_probe(cell, script, timeout=timeout + 5)
    if r.returncode != 0:
        raise RuntimeError((r.stdout or r.stderr or "").strip()[-300:])
    d = json.loads(r.stdout)
    return int(d["code"]), {k.lower(): v for k, v in d["headers"].items()}, \
        d["body"]


def _dsh_connect(cell: dict[str, Any], timeout: float = 10.0) -> str:
    """Exchange the launch token for an API cookie via GET /connect."""
    tok = _dsh_launch_token(cell)
    if not tok:
        raise RuntimeError("no DSH launch token (is the cell DSH running? "
                           "see run/dsh.log)")
    code, hdrs, body = _dsh_http(
        cell, "GET", f"/connect?token={tok}&interactions=none",
        timeout=timeout)
    if code not in (200, 302):
        raise RuntimeError(f"/connect returned {code}: {body[:200]}")
    sc = hdrs.get("set-cookie")
    if not sc:
        raise RuntimeError("/connect returned no Set-Cookie")
    return sc.split(";", 1)[0]


def _dsh_rpc(cell: dict[str, Any], endpoint: str,
             args: dict[str, Any], cookie: str,
             timeout: float = 30.0) -> dict[str, Any]:
    """Call one Typert Remote endpoint on the cell's DSH web API.

    Wire format (verified against DSH 0.3.0-rc.5):
      POST /api/<endpoint>  {type:'client-request', rpcId, method, payload:{args}}
      -> {type:'server-response', rpcId, result:{ok:true,value} | {ok:false,error}}
    """
    rpc_id = secrets.token_hex(8)
    body = {"type": "client-request", "rpcId": rpc_id,
            "method": endpoint, "payload": {"args": args}}
    code, _, text = _dsh_http(
        cell, "POST", f"/api/{endpoint}", body=body,
        headers={"Content-Type": "application/json", "Cookie": cookie},
        timeout=timeout)
    if code != 200:
        raise RuntimeError(f"{endpoint} HTTP {code}: {text[:200]}")
    try:
        env = json.loads(text)
    except Exception:
        raise RuntimeError(f"{endpoint} non-JSON response: {text[:200]}")
    if env.get("type") != "server-response":
        raise RuntimeError(f"{endpoint} bad envelope: {text[:200]}")
    if env.get("rpcId") != rpc_id:
        raise RuntimeError(f"{endpoint} rpcId mismatch")
    result = env.get("result") or {}
    if not result.get("ok"):
        err = result.get("error") or {}
        raise RuntimeError(f"{endpoint} failed: "
                           f"{err.get('code')}: {err.get('message')}")
    return result.get("value") or {}


def _dsh_ensure_session(cell: dict[str, Any], cookie: str) -> str:
    """Return the cell's root DSH session id, creating it when missing."""
    sid = (cell.get("dsh") or {}).get("root_session_id")
    if sid:
        return sid
    cdir = _cell_dir(cell["id"])
    workspace = cdir / "workspace"
    workspace.mkdir(parents=True, exist_ok=True)
    val = _dsh_rpc(cell, "session/create",
                   {"request": {"cwd": str(workspace)}}, cookie)
    sid = val.get("sessionId")
    if not sid:
        raise RuntimeError("session/create returned no sessionId")
    cell.setdefault("dsh", {})["root_session_id"] = sid
    _write_cell(cell["id"], cell)
    return sid


def _dsh_prompt(cell: dict[str, Any], text: str,
                session_id: str | None = None,
                mode: str = "queue", timeout: float = 30.0) -> dict[str, Any]:
    """Send a prompt to the cell's DSH root session (the acknowledged path)."""
    cookie = _dsh_connect(cell)
    sid = session_id or _dsh_ensure_session(cell, cookie)
    request_id = f"cell-{secrets.token_hex(8)}"
    val = _dsh_rpc(cell, "session/prompt", {
        "request": {
            "requestId": request_id,
            "sessionId": sid,
            "mode": mode,
            "content": [{"type": "text", "text": text}],
        },
    }, cookie, timeout=timeout)
    return {"accepted": bool(val.get("accepted")), "session_id": sid,
            "request_id": request_id}


def dsh_prompt(args) -> int:
    cid = _cid(args)
    cell = _read_cell(cid)
    text = getattr(args, "text", None)
    if text is None:
        # positional fallback, but never treat the cell id as the prompt
        for cand in (getattr(args, "cell_sub2", None),
                     getattr(args, "cell_sub", None)):
            if not cand:
                continue
            cs = str(cand)
            if _CID_RE.match(cs) or cs in ("prompt", "session", "init",
                                           "start", "stop"):
                continue
            text = cs
            break
    if not text:
        return _err("cell dsh prompt needs --text <prompt>", "prompt_missing")
    try:
        out = _dsh_prompt(cell, text,
                          session_id=getattr(args, "session", None),
                          mode=getattr(args, "mode", None) or "queue")
    except Exception as e:
        return _err(str(e), "dsh_prompt_failed")
    _audit(cid, "dsh.prompt", {"session_id": out["session_id"],
                               "request_id": out["request_id"],
                               "accepted": out["accepted"]})
    print(json.dumps({"ok": True, "cell": cid, **out}, indent=2))
    return 0


def dsh_session(args) -> int:
    """Create/reuse the cell's root DSH session and record its id."""
    cid = _cid(args)
    cell = _read_cell(cid)
    try:
        cookie = _dsh_connect(cell)
        sid = _dsh_ensure_session(cell, cookie)
    except Exception as e:
        return _err(str(e), "dsh_session_failed")
    _audit(cid, "dsh.session", {"session_id": sid})
    print(json.dumps({"ok": True, "cell": cid, "session_id": sid}, indent=2))
    return 0


def cell_api(action: str, params: dict[str, Any] | None = None,
             root: str | None = None) -> dict[str, Any]:
    """Programmatic cell API (no CLI, no subprocess): returns the JSON dict.

    Wraps the same handlers the CLI dispatches to.  The controller host
    (state root) is configured from `root`; the handler's printed JSON is
    captured and returned.  Errors come back as {"ok": false, "error": ...}.
    """
    params = dict(params or {})
    _here = Path(__file__).resolve().parent
    if str(_here) not in sys.path:
        sys.path.insert(0, str(_here))
    import agentctl as _agentctl
    _agentctl.configure_host(root_arg=root, runtime_arg=None, host_id=None,
                             stage_dir=None)
    global G
    G = _agentctl.__dict__

    class _A:
        pass
    a = _A()
    cid = params.get("cell_id") or params.get("id")
    a.id = cid
    a.cell_id = cid
    a.cell_sub = None
    a.cell_sub2 = None
    a.watch = False
    a.interval = params.get("interval", 2.0)
    a.text = params.get("text")
    a.session = params.get("session")
    a.mode = params.get("mode") or "queue"
    a.confirm = params.get("confirm")
    a.yes = bool(params.get("yes"))
    a.spec = params.get("spec")
    a.name = params.get("name")
    a.apply = bool(params.get("apply"))
    a.check = bool(params.get("check"))
    a.uninstall = bool(params.get("uninstall"))
    a.force = bool(params.get("force"))
    a.exec_cmd = list(params.get("command") or [])
    a._api_command = True

    if action in ("status", "show", "start", "stop", "destroy",
                  "bootstrap", "provision", "quota_show", "dsh_session"):
        if not cid:
            return {"ok": False, "error": {
                "code": "cell_id_required",
                "message": f"cell action {action!r} needs cell_id"}}
    if action == "prompt" and not a.text:
        return {"ok": False, "error": {"code": "prompt_missing",
                                       "message": "cell prompt needs text"}}
    if action == "exec" and not a.exec_cmd:
        return {"ok": False, "error": {"code": "exec_missing",
                                       "message": "cell exec needs command"}}
    if action == "quota_show":
        a.cell_sub = "show"
    if action == "provision" and not (a.apply or a.check or a.uninstall):
        a.check = True
    if action == "destroy" and not (a.yes or a.confirm == cid):
        return {"ok": False, "error": {
            "code": "confirm_required",
            "message": f"destroy needs confirm equal to {cid}"}}

    handlers = {
        "list": lambda: cell_list(a),
        "status": lambda: cell_status(a),
        "show": lambda: cell_show(a),
        "prompt": lambda: dsh_prompt(a),
        "dsh_session": lambda: dsh_session(a),
        "exec": lambda: cell_exec(a),
        "create": lambda: cell_create(a),
        "start": lambda: cell_start(a),
        "stop": lambda: cell_stop(a),
        "destroy": lambda: cell_destroy(a),
        "provision": lambda: cell_provision(a),
        "bootstrap": lambda: cell_bootstrap(a),
        "quota_show": lambda: cell_quota(a),
        "doctor": lambda: cell_doctor(a),
    }
    fn = handlers.get(action)
    if fn is None:
        return {"ok": False, "error": {"code": "unknown_action",
                                       "message": f"unknown cell action: {action}"}}
    import io
    import contextlib
    buf_out, buf_err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(buf_out), contextlib.redirect_stderr(buf_err):
        try:
            rc = fn()
        except SystemExit as e:
            rc = e.code if isinstance(e.code, int) else 1
        except Exception as e:  # noqa: BLE001 - surface as a cell error
            return {"ok": False, "error": {"code": "cell_error",
                                           "message": str(e)}}
    out = (buf_out.getvalue() or "").strip()
    err = (buf_err.getvalue() or "").strip()
    text = out or err
    try:
        d = json.loads(text) if text else {"ok": rc == 0}
    except Exception:
        d = {"ok": False, "raw": text}
    if rc not in (0, None) and d.get("ok") is not False:
        d = {"ok": False, "error": {"code": "cell_error",
                                    "message": text or f"rc={rc}"}}
    if "ok" not in d:
        d = {"ok": rc in (0, None), **d}
    return d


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
        sub = _sub(args)
        if sub == "start":
            return comms_start(args)
        if sub == "stop":
            return comms_stop(args)
        if sub == "status":
            return comms_status(args)
        if sub == "register":
            return comms_register(args)
        if sub == "snapshot":
            return comms_snapshot(args)
        if sub == "audit":
            return cell_comms_token_audit(args)
        if sub == "shared-vhost":
            return comms_shared_vhost(args)
        raise SystemExit("agentctl cell comms: start|stop|status|register|"
                         "snapshot|audit|shared-vhost")
    if action == "dsh":
        sub = _sub(args)
        if sub == "init":
            return dsh_init(args)
        if sub == "start":
            return dsh_start(args)
        if sub == "stop":
            return dsh_stop(args)
        if sub == "prompt":
            return dsh_prompt(args)
        if sub == "session":
            return dsh_session(args)
        raise SystemExit("agentctl cell dsh: init|start|stop|prompt|session")
    if action == "exec":
        return cell_exec(args)
    if action == "bootstrap":
        return cell_bootstrap(args)
    if action == "provision":
        return cell_provision(args)
    if action == "audit":
        return cell_audit(args)
    if action == "mirror":
        return cell_mirror(args)
    if action == "bridge":
        return cell_bridge(args)
    if action == "quota":
        return cell_quota(args)
    if action == "evidence":
        return cell_evidence(args)
    if action == "start":
        return cell_start(args)
    if action == "stop":
        return cell_stop(args)
    if action == "snapshot":
        return cell_snapshot(args)
    if action == "clone":
        return cell_clone(args)
    if action == "reprovision":
        return cell_reprovision(args)
    if action == "fleet":
        return fleet_status(args)
    if action == "doctor":
        return cell_doctor(args)
    raise SystemExit(f"agentctl cell: unknown action {action}")
