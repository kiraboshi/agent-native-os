#!/usr/bin/env python3
"""agentos — small client for the agentosd broker (CLI + test harness)."""

from __future__ import annotations

import argparse
import json
import math
import os
import shutil
import socket
import sys
from pathlib import Path
from typing import Any

DEFAULT_SOCKET_CANDIDATES = [
    Path("/run/agent-native-os/broker.sock"),
    Path.home() / ".config/agent-native-os/broker.sock",
    Path("/var/lib/agent-native-os/broker.sock"),
]


def find_socket(explicit: str | None) -> Path:
    if explicit:
        return Path(explicit).expanduser()
    env = os.environ.get("AGENTOS_BROKER_SOCKET", "").strip()
    if env:
        return Path(env).expanduser()
    for p in DEFAULT_SOCKET_CANDIDATES:
        try:
            if p.exists():
                return p
        except PermissionError:
            continue
    return DEFAULT_SOCKET_CANDIDATES[0]


def find_token(explicit: str | None, token_file: str | None) -> str | None:
    if explicit:
        return explicit
    env = os.environ.get("AGENTOS_TOKEN", "").strip()
    if env:
        return env
    cands = []
    if token_file:
        cands.append(Path(token_file).expanduser())
    else:
        cands.append(Path.home() / ".config/agent-native-os/token")
        env_file = os.environ.get("AGENTOS_TOKEN_FILE", "").strip()
        if env_file:
            cands.insert(0, Path(env_file).expanduser())
    for p in cands:
        try:
            v = p.read_text().strip()
            if v:
                return v
        except OSError:
            pass
    return None


def send_request(sock_path: Path, req: dict[str, Any], timeout: float = 300.0) -> dict[str, Any]:
    if not sock_path.exists():
        raise SystemExit(f"agentos: broker socket not found: {sock_path}")
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(str(sock_path))
        s.sendall((json.dumps(req) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = s.recv(65536)
            if not chunk:
                break
            data += chunk
    finally:
        s.close()
    try:
        return json.loads(data.decode() or "{}")
    except json.JSONDecodeError as e:
        raise SystemExit(f"agentos: invalid broker response: {e}: {data[:300]!r}") from e


def _add_record_options(p: argparse.ArgumentParser) -> None:
    p.add_argument("--session", help="session id (default: agent's session)")
    p.add_argument("--agent-id", dest="session_agent_id",
                   help="agent id whose session to record (profile tokens)")
    p.add_argument("--display", type=int, help="display number to record (e.g. 200 for :200)")
    p.add_argument("--duration", type=float, help="recording length in seconds (default 10, max 600)")
    p.add_argument("--fps", type=int, help="capture framerate (default 30)")
    p.add_argument("--size", help="video size WxH (default: session screen size)")
    p.add_argument("--preset", help="libx264 preset (default veryfast)")
    p.add_argument("--crf", type=int, help="libx264 CRF 0..51 (default 23)")
    p.add_argument("--threads", type=int, help="x264 threads (default 2)")
    p.add_argument("--no-cursor", action="store_true", help="do not draw the mouse cursor")
    p.add_argument("--out", help="copy the finished MP4 to this local path (client-side copy)")


def _record_request(args: argparse.Namespace) -> dict[str, Any]:
    req: dict[str, Any] = {"op": "session.record"}
    for k in ("duration", "fps", "size", "preset", "crf", "threads", "session", "display"):
        v = getattr(args, k, None)
        if v is not None and v != "":
            req[k] = v
    if args.no_cursor:
        req["draw_mouse"] = False
    return req


def _prepare_client_out(out_arg: str) -> Path:
    dst = Path(out_arg).expanduser()
    if dst.is_symlink():
        raise OSError(f"--out is a symlink, refusing to overwrite: {dst}")
    if (dst.exists() and dst.is_dir()) or out_arg.endswith("/"):
        dst = dst / "screen.mp4"
    if dst.is_symlink():
        raise OSError(f"--out is a symlink, refusing to overwrite: {dst}")
    dst = dst.resolve()
    dst.parent.mkdir(parents=True, exist_ok=True)
    return dst


def _copy_client_output(src: Path, dst: Path) -> str:
    tmp = dst.parent / f".{dst.name}.tmp.{os.getpid()}.{os.urandom(3).hex()}"
    try:
        if dst.is_symlink():
            raise OSError(f"--out is a symlink, refusing to overwrite: {dst}")
        with open(src, "rb") as in_f, open(tmp, "xb") as out_f:
            shutil.copyfileobj(in_f, out_f, length=65536)
        os.chmod(tmp, 0o644)
        os.replace(tmp, dst)
        return str(dst)
    finally:
        try:
            tmp.unlink()
        except OSError:
            pass


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="agentos", description=__doc__)
    ap.add_argument("--socket", help="broker Unix socket")
    ap.add_argument("--token", help="agent bearer token (else env/file)")
    ap.add_argument("--token-file", help="token file (default ~/.config/agent-native-os/token)")
    ap.add_argument("--agent-id", help="DSH/agent id for profile tokens")
    ap.add_argument("--json", action="store_true", help="JSON output (default: JSON)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("health", help="broker health")
    sub.add_parser("doctor", help="broker/controller doctor (admin)")
    p = sub.add_parser("identity", help="show the authenticated agent identity")
    p.add_argument("--agent-id", dest="agent_id_opt")
    p.add_argument("action", nargs="?", choices=["show", "init-personal"], default="show")
    p.add_argument("--name", default="Personal agent")

    ag = sub.add_parser("agent", help="manage agent tokens (admin)")
    agsub = ag.add_subparsers(dest="agent_cmd", required=True)
    a = agsub.add_parser("add")
    a.add_argument("--id", required=True)
    a.add_argument("--role", choices=["agent", "profile"], default="agent")
    a.add_argument("--label", default="")
    a.add_argument("--max-sessions", type=int)
    a = agsub.add_parser("list")
    a = agsub.add_parser("remove")
    a.add_argument("--id", required=True)
    a.add_argument("--force", action="store_true")

    gr = sub.add_parser("grant", help="manage filesystem/network/device grants")
    grsub = gr.add_subparsers(dest="grant_cmd", required=True)
    g = grsub.add_parser("add")
    g.add_argument("--agent-id", default="*")
    g.add_argument("--kind", choices=["fs", "network", "device"], required=True)
    g.add_argument("--value", required=True)
    g.add_argument("--mode", choices=["ro", "rw"])
    g = grsub.add_parser("list")
    g.add_argument("--agent-id")
    g = grsub.add_parser("revoke")
    g.add_argument("--id", type=int)
    g.add_argument("--agent-id", dest="grant_agent_id")

    rv = sub.add_parser("revoke", help="revoke an agent's grants (all or one)")
    rv.add_argument("agent_id")
    rv.add_argument("--grant-id", type=int)

    ex = sub.add_parser("exec", help="run one command inside a session")
    ex.add_argument("--session", required=True)
    ex.add_argument("--timeout", type=float)
    ex.add_argument("exec_cmd", nargs=argparse.REMAINDER)

    br = sub.add_parser("browser", help="policy-filtered browser CDP proxy")
    brsub = br.add_subparsers(dest="browser_cmd", required=True)
    b = brsub.add_parser("cdp")
    b.add_argument("--session", required=True)
    b.add_argument("--method", required=True)
    b.add_argument("--params-json", default="{}")
    b.add_argument("--timeout", type=float)

    tk = sub.add_parser("task", help="task-shaped aliases for sessions")
    tksub = tk.add_subparsers(dest="task_cmd", required=True)
    t = tksub.add_parser("create")
    t.add_argument("--agent-id", dest="session_agent_id")
    t.add_argument("--label")
    t = tksub.add_parser("list")
    t = tksub.add_parser("show")
    t.add_argument("--session")
    t.add_argument("--agent-id", dest="session_agent_id")

    ss = sub.add_parser("session", help="manage broker-owned sessions")
    ssub = ss.add_subparsers(dest="session_cmd", required=True)
    for name in ("ensure", "create", "start", "stop", "destroy", "status", "list", "demo"):
        p = ssub.add_parser(name)
        p.add_argument("--session")
        p.add_argument("--agent-id", dest="session_agent_id")
        p.add_argument("--label")
        if name == "ensure":
            p.add_argument("--env", action="append", metavar="KEY=VALUE")
        if name in ("demo", "status"):
            p.add_argument("--timeout", type=float)
    p = ssub.add_parser("cua")
    p.add_argument("--session")
    p.add_argument("--agent-id", dest="session_agent_id")
    p.add_argument("--tool", required=True)
    p.add_argument("--args-json", default="{}")
    p.add_argument("--timeout", type=float)
    p = ssub.add_parser("exec")
    p.add_argument("--session")
    p.add_argument("--agent-id", dest="session_agent_id")
    p.add_argument("--timeout", type=float)
    p.add_argument("exec_cmd", nargs=argparse.REMAINDER)

    p_rec_s = ssub.add_parser("record", help="record an MP4 video of a session display")
    _add_record_options(p_rec_s)
    p_rec_top = sub.add_parser("record", help="record an MP4 video of an agent session display")
    _add_record_options(p_rec_top)

    args = ap.parse_args(argv)
    sock = find_socket(args.socket)
    token = find_token(args.token, args.token_file)
    aid = getattr(args, "agent_id_opt", None) or getattr(args, "session_agent_id", None) \
        or args.agent_id or os.environ.get("AGENTOS_AGENT_ID")

    req: dict[str, Any]
    if args.cmd == "health":
        req = {"op": "health"}
    elif args.cmd == "doctor":
        req = {"op": "doctor"}
    elif args.cmd == "identity":
        if args.action == "init-personal":
            req = {"op": "agent.add", "id": "personal", "role": "profile",
                   "label": args.name}
        else:
            req = {"op": "identity"}
            if aid:
                req["agent_id"] = aid
    elif args.cmd == "agent":
        if args.agent_cmd == "add":
            req = {"op": "agent.add", "id": args.id, "role": args.role,
                   "label": args.label}
            if args.max_sessions is not None:
                req["max_sessions"] = args.max_sessions
        elif args.agent_cmd == "list":
            req = {"op": "agent.list"}
        else:
            req = {"op": "agent.remove", "id": args.id, "force": args.force}
    elif args.cmd == "grant":
        if args.grant_cmd == "add":
            req = {"op": "grant.add", "agent_id": args.agent_id, "kind": args.kind,
                   "value": args.value}
            if args.mode:
                req["mode"] = args.mode
        elif args.grant_cmd == "list":
            req = {"op": "grant.list"}
            if args.agent_id:
                req["agent_id"] = args.agent_id
        else:
            req = {"op": "grant.revoke"}
            if args.id is not None:
                req["id"] = args.id
            if args.grant_agent_id:
                req["agent_id"] = args.grant_agent_id
    elif args.cmd == "revoke":
        req = {"op": "grant.revoke", "agent_id": args.agent_id}
        if args.grant_id is not None:
            req["id"] = args.grant_id
    elif args.cmd == "exec":
        cmd = list(args.exec_cmd or [])
        if cmd and cmd[0] == "--":
            cmd = cmd[1:]
        if not cmd:
            raise SystemExit("agentos: exec requires a command after --")
        req = {"op": "session.exec", "session": args.session, "cmd": cmd}
        if args.timeout:
            req["timeout"] = args.timeout
    elif args.cmd == "record":
        req = _record_request(args)
    elif args.cmd == "browser":
        try:
            params = json.loads(args.params_json)
        except json.JSONDecodeError as e:
            raise SystemExit(f"agentos: invalid --params-json: {e}") from e
        if not isinstance(params, dict):
            raise SystemExit("agentos: --params-json must be a JSON object")
        req = {"op": "session.cua", "session": args.session, "tool": "browser_cdp",
               "args": {"method": args.method, "params": params}}
        if args.timeout:
            req["timeout"] = args.timeout
    elif args.cmd == "task":
        if args.task_cmd == "create":
            req = {"op": "session.ensure"}
            if args.label:
                req["label"] = args.label
        elif args.task_cmd == "list":
            req = {"op": "session.list"}
        else:
            req = {"op": "session.status"}
            if args.session:
                req["session"] = args.session
    elif args.cmd == "session":
        if args.session_cmd == "ensure":
            req = {"op": "session.ensure"}
            if args.env:
                env: dict[str, str] = {}
                for item in args.env:
                    if "=" not in item:
                        raise SystemExit(f"agentos: --env expects KEY=VALUE, got {item!r}")
                    k, v = item.split("=", 1)
                    env[k] = v
                req["env"] = env
        elif args.session_cmd == "list":
            req = {"op": "session.list"}
        elif args.session_cmd == "cua":
            try:
                call_args = json.loads(args.args_json)
            except json.JSONDecodeError as e:
                raise SystemExit(f"agentos: invalid --args-json: {e}") from e
            req = {"op": "session.cua", "tool": args.tool, "args": call_args}
            if args.timeout:
                req["timeout"] = args.timeout
        elif args.session_cmd == "exec":
            cmd = list(args.exec_cmd or [])
            if cmd and cmd[0] == "--":
                cmd = cmd[1:]
            if not cmd:
                raise SystemExit("agentos: session exec requires a command after --")
            req = {"op": "session.exec", "cmd": cmd}
            if args.timeout:
                req["timeout"] = args.timeout
        elif args.session_cmd == "record":
            req = _record_request(args)
        else:
            req = {"op": f"session.{args.session_cmd}"}
            if args.session_cmd in ("demo", "status") and args.timeout:
                req["timeout"] = args.timeout
        if args.session:
            req["session"] = args.session
        if args.session_cmd in ("ensure", "create"):
            if args.label:
                req["label"] = args.label
    else:
        raise SystemExit("agentos: unknown command")

    # Admin operations are sent without a token when none is configured.  Agent
    # operations must include one; grant list is admin without a token and
    # agent-scoped with one.
    if (args.cmd in ("identity", "session", "exec", "browser", "task", "record")
            and not (args.cmd == "identity" and args.action == "init-personal")):
        if not token:
            raise SystemExit("agentos: no agent token (use --token, AGENTOS_TOKEN, or "
                             "~/.config/agent-native-os/token)")
        req["token"] = token
    if args.cmd == "grant" and args.grant_cmd == "list" and token:
        req["token"] = token
    if aid and "agent_id" not in req:
        req["agent_id"] = aid

    is_record = args.cmd == "record" or (args.cmd == "session" and args.session_cmd == "record")
    timeout = 300.0
    client_dst: Path | None = None
    if is_record:
        try:
            dur = float(args.duration) if args.duration is not None else 10.0
            if math.isfinite(dur) and dur > 0:
                timeout = max(300.0, dur * 2.0 + 200.0)
        except (TypeError, ValueError, OverflowError):
            timeout = 300.0
        if args.out:
            try:
                client_dst = _prepare_client_out(args.out)
            except OSError as e:
                resp = {"ok": False, "error": f"invalid --out: {e}"}
                print(json.dumps(resp, indent=2, default=str))
                return 1
    resp = send_request(sock, req, timeout=timeout)
    if is_record and resp.get("ok") and client_dst is not None:
        src = resp.get("path") or ((resp.get("result") or {}).get("path"))
        if not src:
            resp["ok"] = False
            resp["error"] = "broker reported success without a recording path"
        else:
            try:
                resp["output"] = _copy_client_output(Path(str(src)), client_dst)
            except OSError as e:
                # Keep broker archive `path` so the user can still retrieve the file.
                resp["ok"] = False
                resp["error"] = f"local --out copy failed (archive copy kept at {src}): {e}"
    print(json.dumps(resp, indent=2, default=str))
    return 0 if resp.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
