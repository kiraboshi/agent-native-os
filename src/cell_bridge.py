#!/usr/bin/env python3
"""cell_bridge — one-way cell→parent relay (spec/cell.md §5).

Tails the cell's `comms/audit/comms.jsonl` hash chain and pushes signed
envelopes `{cell_id, seq, hash, kind, payload}` to the parent's Unix
datagram socket. Never reads from the parent (reporting is one-way; parent
tasking goes through the approval broker / controller drop dir).

Envelope signature: HMAC-SHA256 over the canonical JSON of the envelope
without the signature, keyed with the bridge key the controller put in the
cell's `comms/bridge.key` (0600, controller-owned path). The parent validates
the chain (seq/hash continuity) and audits `cell.report`.
"""
import hashlib
import hmac
import json
import os
import socket
import sys
import time
from pathlib import Path


def _envelope(cell_id: str, rec: dict, key: bytes) -> dict:
    body = {"cell_id": cell_id, "seq": rec.get("seq"), "hash": rec.get("hash"),
            "kind": rec.get("action"), "payload": rec.get("detail") or {},
            "ts": rec.get("ts")}
    blob = json.dumps(body, sort_keys=True, separators=(",", ":")).encode()
    sig = hmac.new(key, blob, hashlib.sha256).hexdigest()
    return {**body, "sig": sig}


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
    sock_path = args.socket
    sent_seq = 0
    offset = 0
    sock = None
    while True:
        try:
            if sock is None:
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
                sock.settimeout(2.0)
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
                        try:
                            sock.sendto(json.dumps(env).encode(), sock_path)
                            sent_seq = seq
                        except OSError:
                            # parent down: buffer (we simply don't advance)
                            break
                    offset = f.tell()
        except Exception:
            pass
        time.sleep(args.interval)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
