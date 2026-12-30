#!/usr/bin/env python3
"""cell_bridge — one-way cell→parent relay (spec/cell.md §5).

Tails the cell's `comms/audit/comms.jsonl` hash chain and pushes signed
envelopes `{cell_id, seq, hash, kind, payload, ts, sig}` to the parent's Unix
datagram socket. Never reads from the parent (reporting is one-way; parent
tasking goes through the approval broker / controller drop dir).

Reliability: envelopes that cannot be sent (parent down) are kept in a
durable spool (`comms/bridge-spool.jsonl`) and retried on every tick, so a
parent restart does not lose reports. A `heartbeat` envelope (kind
`bridge.heartbeat`, seq 0) is sent each interval so the parent can detect a
gap (relay dead or socket unreachable).

Signature: HMAC-SHA256 over the canonical JSON of the envelope without the
signature, keyed with `comms/bridge.key` (0600, controller-owned path).
"""
import hashlib
import hmac
import json
import os
import socket
import sys
import time
from pathlib import Path


def _sign(body: dict, key: bytes) -> dict:
    blob = json.dumps(body, sort_keys=True, separators=(",", ":")).encode()
    return {**body, "sig": hmac.new(key, blob, hashlib.sha256).hexdigest()}


def _envelope(cell_id: str, rec: dict, key: bytes) -> dict:
    body = {"cell_id": cell_id, "seq": rec.get("seq"), "hash": rec.get("hash"),
            "kind": rec.get("action"), "payload": rec.get("detail") or {},
            "ts": rec.get("ts")}
    return _sign(body, key)


def _heartbeat(cell_id: str, key: bytes) -> dict:
    return _sign({"cell_id": cell_id, "seq": 0, "hash": "",
                  "kind": "bridge.heartbeat", "payload": {},
                  "ts": time.strftime("%Y-%m-%dT%H:%M:%S%z")}, key)


def _load_spool(path: Path) -> list[dict]:
    out: list[dict] = []
    if path.exists():
        for line in path.read_text().splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                out.append(json.loads(line))
            except Exception:
                continue
    return out


def _save_spool(path: Path, items: list[dict]) -> None:
    tmp = path.with_suffix(".tmp")
    tmp.write_text("".join(json.dumps(x) + "\n" for x in items))
    os.replace(tmp, path)


def _send(sock: socket.socket, sock_path: str, env: dict) -> bool:
    try:
        sock.sendto(json.dumps(env).encode(), sock_path)
        return True
    except OSError:
        return False


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    import argparse
    ap = argparse.ArgumentParser(prog="cell_bridge")
    ap.add_argument("--cell-root", required=True)
    ap.add_argument("--cell-id", required=True)
    ap.add_argument("--socket", required=True)
    ap.add_argument("--key-file", default=None)
    ap.add_argument("--interval", type=float, default=1.0)
    args = ap.parse_args(argv)

    cdir = Path(args.cell_root)
    chain = cdir / "comms" / "audit" / "comms.jsonl"
    key_file = Path(args.key_file) if args.key_file else \
        cdir / "comms" / "bridge.key"
    key = b""
    if key_file.exists():
        key = key_file.read_bytes().strip()
    spool_path = cdir / "comms" / "bridge-spool.jsonl"
    pending = _load_spool(spool_path)
    state_path = cdir / "comms" / "bridge-state.json"
    sock_path = args.socket
    sent_seq = 0
    offset = 0
    if state_path.exists():
        try:
            st = json.loads(state_path.read_text())
            sent_seq = int(st.get("sent_seq", 0))
            offset = int(st.get("offset", 0))
        except Exception:
            sent_seq, offset = 0, 0
    sock = None
    last_hb = 0.0

    def _save_state() -> None:
        try:
            tmp = state_path.with_suffix(".tmp")
            tmp.write_text(json.dumps({"sent_seq": sent_seq,
                                       "offset": offset}))
            os.replace(tmp, state_path)
        except OSError:
            pass
    while True:
        try:
            if sock is None:
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
                sock.settimeout(2.0)
            # 1. retry pending (oldest first)
            if pending:
                remaining = []
                for env in pending:
                    if _send(sock, sock_path, env):
                        sent_seq = max(sent_seq, int(env.get("seq") or 0))
                    else:
                        remaining.append(env)
                pending = remaining
                _save_spool(spool_path, pending)
                _save_state()
            # 2. read new chain records
            if chain.exists():
                with open(chain, "r") as f:
                    f.seek(offset)
                    for line in f:
                        line = line.strip()
                        if not line:
                            continue
                        try:
                            rec = json.loads(line)
                        except Exception:
                            continue
                        seq = int(rec.get("seq", 0))
                        if seq <= sent_seq:
                            continue
                        env = _envelope(args.cell_id, rec, key)
                        if _send(sock, sock_path, env):
                            sent_seq = seq
                        else:
                            pending.append(env)
                    offset = f.tell()
                if pending:
                    _save_spool(spool_path, pending)
                _save_state()
            # 3. heartbeat (gap detection)
            now = time.time()
            if now - last_hb >= max(1.0, args.interval):
                _send(sock, sock_path, _heartbeat(args.cell_id, key))
                last_hb = now
                _save_state()
        except Exception:
            pass
        time.sleep(args.interval)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
