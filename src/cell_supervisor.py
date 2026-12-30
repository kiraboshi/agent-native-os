#!/usr/bin/env python3
"""cell_supervisor — run a cell's services inside its isolation boundary.

A cell's processes must share one network namespace (loopback-only, spec
§4/§5: every cell service binds 127.0.0.1 *inside the netns* at the same
fixed ports). Unprivileged `bwrap --unshare-net` creates a fresh netns per
invocation and `nsenter` cannot join another user's netns, so the cell's
services are started from *inside* one sandbox process: this supervisor.

The controller launches the supervisor through bwrap (mount, pid, ipc, uts
and net namespaces; tier-2 adds setpriv to the cell UID/GID). The supervisor
starts each service as a child of itself — same namespaces, same netns —
records pids under the cell's `run/`, and shuts everything down cleanly on
SIGTERM. It also serves two small control channels under `run/`:

  * `run/control/` — `add/<name>` files holding a JSON argv list start a new
    service in the running sandbox (so `dsh start` joins the comms netns);
    `stop/<name>` files stop one service.
  * `run/probes/<id>/cmd` — a python snippet executed in the sandbox
    (same netns), results written to `out` and `rc`.

Plain stdlib script (no imports from agentctl).

Usage (invoked by agentctl, not by hand):
  cell_supervisor.py --run <cell-dir> --log <file> \
      --service name -- <cmd...> [--service name -- <cmd...> ...]
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

STOP_TIMEOUT = 5.0


def _split_services(argv: list[str]) -> list[tuple[str, list[str]]]:
    groups: list[tuple[str, list[str]]] = []
    cur_name: str | None = None
    cur_cmd: list[str] = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--service":
            if cur_cmd:
                groups.append((cur_name or Path(cur_cmd[0]).name, cur_cmd))
            cur_name = argv[i + 1]
            cur_cmd = []
            i += 2
            continue
        if a == "--":
            i += 1
            continue
        cur_cmd.append(a)
        i += 1
    if cur_cmd:
        groups.append((cur_name or Path(cur_cmd[0]).name, cur_cmd))
    return groups


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="cell_supervisor")
    ap.add_argument("--run", required=True, help="cell root")
    ap.add_argument("--log", required=True, help="supervisor log path")
    ap.add_argument("--cgroup", default=None,
                    help="cgroup v2 dir to place the supervisor + services in")
    args, rest = ap.parse_known_args(argv)
    services = _split_services(rest)
    if not services:
        print("cell_supervisor: no command", file=sys.stderr)
        return 2

    cdir = Path(args.run)
    run_dir = cdir / "run"
    run_dir.mkdir(parents=True, exist_ok=True)
    ctl_dir = run_dir / "control"
    for sub in ("add", "stop", "done"):
        (ctl_dir / sub).mkdir(parents=True, exist_ok=True)
    log_path = Path(args.log)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    # Place ourselves (and therefore all children) into the cell cgroup.
    if args.cgroup:
        try:
            (Path(args.cgroup) / "cgroup.procs").write_text(
                f"{os.getpid()}\n")
        except OSError:
            pass

    procs: dict[str, subprocess.Popen] = {}
    order: list[str] = []
    with open(log_path, "ab") as lf:
        def start_service(name: str, cmd: list[str],
                          env: dict[str, str] | None = None) -> None:
            if name in procs and procs[name].poll() is None:
                return
            child_env = None
            if env is not None:
                child_env = {**os.environ, **{k: str(v) for k, v in env.items()}}
            p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT,
                                 stdin=subprocess.DEVNULL, env=child_env)
            procs[name] = p
            if args.cgroup:
                try:
                    with open(Path(args.cgroup) / "cgroup.procs", "a") as cf:
                        cf.write(f"{p.pid}\n")
                except OSError:
                    pass
            if name not in order:
                order.append(name)
            (run_dir / f"{name}.pid").write_text(f"{p.pid}\n")

        for name, cmd in services:
            start_service(name, cmd)
        # In-sandbox pid (the controller records the host-side pid).
        (run_dir / "supervisor.inner.pid").write_text(f"{os.getpid()}\n")

        stop = {"flag": False}

        def _on_term(signum, _frame):
            stop["flag"] = True

        signal.signal(signal.SIGTERM, _on_term)
        signal.signal(signal.SIGINT, _on_term)

        def _run_controls() -> None:
            for f in sorted((ctl_dir / "add").iterdir()):
                try:
                    req = json.loads(f.read_text())
                    start_service(req["name"], req["cmd"], req.get("env"))
                    (ctl_dir / "done" / f.name).write_text("ok")
                except Exception as e:  # noqa: BLE001
                    (ctl_dir / "done" / f.name).write_text(f"err: {e}")
                finally:
                    f.unlink(missing_ok=True)
            for f in sorted((ctl_dir / "stop").iterdir()):
                name = f.read_text().strip()
                p = procs.get(name)
                if p and p.poll() is None:
                    p.terminate()
                    try:
                        p.wait(timeout=STOP_TIMEOUT)
                    except subprocess.TimeoutExpired:
                        p.kill()
                        p.wait()
                (run_dir / f"{name}.pid").unlink(missing_ok=True)
                (ctl_dir / "done" / f.name).write_text("ok")
                f.unlink(missing_ok=True)

        def _run_probes() -> None:
            probes_dir = run_dir / "probes"
            if not probes_dir.is_dir():
                return
            for req in sorted(probes_dir.iterdir()):
                cmd_file = req / "cmd"
                if not cmd_file.exists() or (req / "rc").exists():
                    continue
                try:
                    code = cmd_file.read_text()
                    r = subprocess.run([sys.executable, "-c", code],
                                       capture_output=True, text=True,
                                       timeout=30)
                    (req / "out").write_text(r.stdout + r.stderr)
                    (req / "rc").write_text(str(r.returncode))
                except Exception as e:  # noqa: BLE001
                    try:
                        (req / "out").write_text(f"probe error: {e}")
                        (req / "rc").write_text("125")
                    except OSError:
                        pass

        while not stop["flag"]:
            _run_controls()
            _run_probes()
            if not any(p.poll() is None for p in procs.values()):
                break
            time.sleep(0.2)

        # Drain: stop services in reverse start order.
        for name in reversed(order):
            p = procs.get(name)
            if p and p.poll() is None:
                p.terminate()
        deadline = time.time() + STOP_TIMEOUT
        for p in procs.values():
            while p.poll() is None and time.time() < deadline:
                time.sleep(0.1)
        for name, p in procs.items():
            if p.poll() is None:
                p.kill()
                p.wait()
            (run_dir / f"{name}.pid").unlink(missing_ok=True)
        (run_dir / "supervisor.inner.pid").unlink(missing_ok=True)
        shutil.rmtree(ctl_dir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
