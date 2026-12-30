#!/usr/bin/env python3
"""JSON-lines worker for the direct cell API (`agentctl_cell.cell_api`).

One long-lived Python process; each line on stdin is a JSON request
`{"action": ..., "params": {...}, "root": ...}` and each line on stdout is the
JSON dict returned by `cell_api`.  This lets a DSH plugin call the controller
in-process without spawning `agentctl` per call.
"""
import json
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import agentctl_cell as ac  # noqa: E402


def main() -> int:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        rid = None
        try:
            req = json.loads(line)
            rid = req.get("id")
            out = ac.cell_api(req.get("action", ""),
                              req.get("params") or {},
                              root=req.get("root"))
        except Exception as e:  # noqa: BLE001
            out = {"ok": False, "error": {"code": "api_worker_error",
                                          "message": str(e)}}
        sys.stdout.write(json.dumps({"id": rid, "out": out}) + "\n")
        sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
