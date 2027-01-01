"""Unit tests for broker `session.record` RPC and `agentos` record CLI.

Runs entirely unprivileged in temp directories: uses a fake `AGENTCTL_BIN`
controller script for broker tests and a tiny Unix-socket stub server for
client tests. Never touches the live broker socket or systemd.
"""

from __future__ import annotations

import argparse
import contextlib
import importlib.util
import io
import json
import os
import socket
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "src"))


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


FAKE_CONTROLLER = r"""#!/usr/bin/python3
import json, os, sys
from pathlib import Path

argv = sys.argv[1:]
log = os.environ.get("FAKE_CONTROLLER_LOG")
if log:
    with open(log, "a") as f:
        f.write(json.dumps(argv) + "\n")

if "audit" in argv:
    print(json.dumps({"ok": True}))
    sys.exit(0)
if "record" in argv:
    i = argv.index("record")
    sub = argv[i + 1:]
    def opt(name, default=None):
        return sub[sub.index(name) + 1] if name in sub else default
    sid = opt("--session", "session-322")
    out = opt("--out")
    dur = float(opt("--duration", "10"))
    if os.environ.get("FAKE_RECORD_FAIL") == "1":
        print(json.dumps({"ok": False, "session": sid, "error": "simulated record failure"}))
        sys.exit(1)
    p = Path(out)
    p.parent.mkdir(parents=True, exist_ok=True)
    payload = b"\x00\x00\x00\x18ftypisom" + b"v" * 8192
    p.write_bytes(payload)
    os.chmod(p, 0o644)
    print(json.dumps({
        "ok": True, "session": sid, "path": str(p), "bytes": len(payload),
        "frames": 150, "width": 1280, "height": 800, "codec": "h264",
        "r_frame_rate": "30/1", "duration": dur, "verified": True,
    }))
    sys.exit(0)
if "status" in argv:
    print(json.dumps({"ok": True, "status": "running"}))
    sys.exit(0)
print(json.dumps({"ok": True}))
sys.exit(0)
"""


class BrokerRecordTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="broker-record-test-"))
        self.fake_bin = self.tmp / "fake-agentctl"
        self.fake_bin.write_text(FAKE_CONTROLLER)
        self.fake_bin.chmod(0o755)
        self.ctrl_log = self.tmp / "ctrl-argv.jsonl"
        os.environ["FAKE_CONTROLLER_LOG"] = str(self.ctrl_log)
        os.environ.pop("FAKE_RECORD_FAIL", None)
        self._old_bin = os.environ.get("AGENTCTL_BIN")
        os.environ["AGENTCTL_BIN"] = str(self.fake_bin)

        self.agentosd = load_module("agentosd_record_test", ROOT / "src" / "agentosd.py")
        args = argparse.Namespace(
            home=str(ROOT), state_dir=str(self.tmp / "state"),
            stage_dir=str(self.tmp / "stage"), socket=str(self.tmp / "broker.sock"),
            display_base=350, port_base=23000, uid_min=25000, uid_max=25999,
            max_sessions=8, systemd=False, controller_user="",
        )
        self.broker = self.agentosd.Broker(args)
        self.tok_a = self.broker.agent_add({"id": "agent-a", "role": "agent", "max_sessions": 10}, 0)["token"]
        self.tok_b = self.broker.agent_add({"id": "agent-b", "role": "agent"}, 0)["token"]
        self.tok_prof = self.broker.agent_add({"id": "prof-a", "role": "profile", "max_sessions": 50}, 0)["token"]
        self._insert_session("session-322", "agent-a", 322)
        self._insert_session("session-323", "agent-b", 323)

    def tearDown(self):
        self.broker.db.close()
        if self._old_bin is None:
            os.environ.pop("AGENTCTL_BIN", None)
        else:
            os.environ["AGENTCTL_BIN"] = self._old_bin
        os.environ.pop("FAKE_CONTROLLER_LOG", None)
        os.environ.pop("FAKE_RECORD_FAIL", None)
        import shutil
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _insert_session(self, sid: str, owner: str, display: int):
        now = "2027-01-01T00:00:00Z"
        self.broker.db.execute(
            "INSERT OR REPLACE INTO sessions (id, agent_id, profile_id, display, cdp_port, http_port, "
            "account, uid, gid, status, created_at, updated_at, systemd_unit, network_mode, data) "
            "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (sid, owner, "prof-a", display, 22000 + display % 1000, 22100 + display % 1000,
             "agentos-test", 20000 + display, 20000 + display, "running", now, now, None, "isolated", "{}"),
        )

    def test_happy_path_session_and_sandboxed_output_path(self):
        req = {"op": "session.record", "token": self.tok_a, "session": "session-322",
               "duration": 5, "fps": 24, "size": "1280x800", "preset": "ultrafast",
               "crf": 20, "threads": 3, "draw_mouse": False,
               # A hostile caller trying to write an arbitrary root-owned file path:
               "out": "/etc/cron.d/evil"}
        resp = self.broker.dispatch(req, 1000)
        self.assertTrue(resp["ok"])
        self.assertEqual(resp["session"], "session-322")
        mp4 = Path(resp["path"])
        self.assertTrue(mp4.exists())
        self.assertTrue(str(mp4).startswith(str(self.broker.evidence_dir)))
        self.assertTrue(mp4.parent.name.startswith("record-session-322-"))
        self.assertNotEqual(str(mp4), "/etc/cron.d/evil")
        self.assertFalse(Path("/etc/cron.d/evil").exists())
        self.assertEqual(mp4.stat().st_mode & 0o777, 0o644)
        # Directory is world-traversable so a non-root agentos client can read and copy --out.
        self.assertNotEqual(mp4.parent.stat().st_mode & 0o005, 0)

        calls = [json.loads(l) for l in self.ctrl_log.read_text().splitlines()]
        rec_calls = [c for c in calls if "record" in c]
        self.assertEqual(len(rec_calls), 1)
        argv = rec_calls[0]
        sub = argv[argv.index("record"):]
        def opt(name):
            return sub[sub.index(name) + 1] if name in sub else None
        self.assertEqual(opt("--session"), "session-322")
        self.assertEqual(opt("--out"), str(mp4))
        self.assertEqual(float(opt("--duration")), 5.0)
        self.assertEqual(opt("--fps"), "24")
        self.assertEqual(opt("--size"), "1280x800")
        self.assertEqual(opt("--preset"), "ultrafast")
        self.assertEqual(opt("--crf"), "20")
        self.assertEqual(opt("--threads"), "3")
        self.assertIn("--no-cursor", sub)
        # Broker passes timeout margin; global --root/--runtime-dir/--stage-dir precede record.
        self.assertLess(argv.index("--root"), argv.index("record"))

    def test_owner_profile_and_default_resolution(self):
        # Agent A cannot record agent B's session by --session.
        with self.assertRaises(self.agentosd.BrokerError):
            self.broker.dispatch({"op": "session.record", "token": self.tok_a, "session": "session-323"}, 1000)
        # Agent A cannot target another agent via agent_id either.
        with self.assertRaises(self.agentosd.BrokerError):
            self.broker.dispatch({"op": "session.record", "token": self.tok_a, "agent_id": "agent-b"}, 1000)
        # Omitted session resolves caller's own newest session for role=agent.
        r = self.broker.dispatch({"op": "session.record", "token": self.tok_a}, 1000)
        self.assertEqual(r["session"], "session-322")
        # Profile token may record another agent's session explicitly.
        r2 = self.broker.dispatch({"op": "session.record", "token": self.tok_prof, "session": "session-323"}, 1000)
        self.assertEqual(r2["session"], "session-323")
        # Lookup by display number.
        r3 = self.broker.dispatch({"op": "session.record", "token": self.tok_prof, "display": 322}, 1000)
        self.assertEqual(r3["session"], "session-322")
        # Non-owner display also blocked for role=agent token.
        with self.assertRaises(self.agentosd.BrokerError):
            self.broker.dispatch({"op": "session.record", "token": self.tok_a, "display": 323}, 1000)

    def test_requires_bearer_token_even_for_root_peer(self):
        for peer in (1000, 0):
            with self.assertRaises(self.agentosd.BrokerError):
                self.broker.dispatch({"op": "session.record", "session": "session-322"}, peer)
            with self.assertRaises(self.agentosd.BrokerError):
                self.broker.dispatch({"op": "session.record", "token": "wrong-token",
                                      "session": "session-322"}, peer)

    def test_parameter_bounds_and_types(self):
        base = {"op": "session.record", "token": self.tok_a, "session": "session-322"}
        for bad in (
            {"duration": 0}, {"duration": -2}, {"duration": 99999}, {"duration": "abc"},
            {"duration": float("nan")}, {"duration": float("inf")},
            {"fps": 0}, {"fps": 500}, {"fps": "abc"}, {"crf": -1}, {"crf": 100},
            {"threads": 0}, {"threads": 99}, {"size": "wide"}, {"size": "10x10"},
            {"preset": "bogus-preset"},
        ):
            with self.assertRaises(self.agentosd.BrokerError, msg=str(bad)):
                self.broker.dispatch({**base, **bad}, 1000)
        # Boundaries accepted.
        r = self.broker.dispatch({**base, "duration": 1, "fps": 1, "crf": 0, "threads": 1}, 1000)
        self.assertTrue(r["ok"])

    def test_controller_failure_and_handle_error_envelope(self):
        os.environ["FAKE_RECORD_FAIL"] = "1"
        try:
            with self.assertRaises(self.agentosd.BrokerError) as cm:
                self.broker.dispatch({"op": "session.record", "token": self.tok_a,
                                      "session": "session-322"}, 1000)
            self.assertIn("simulated record failure", str(cm.exception))
        finally:
            os.environ.pop("FAKE_RECORD_FAIL", None)

        # _handle over socketpair produces one JSON line with ok:false for BrokerError.
        a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            t = threading.Thread(target=self.broker._handle, args=(a,), daemon=True)
            t.start()
            b.sendall(b'{"op": "session.record", "token": "bad", "session": "session-322"}\n')
            data = b""
            while not data.endswith(b"\n"):
                chunk = b.recv(65536)
                if not chunk:
                    break
                data += chunk
            t.join(timeout=5)
            j = json.loads(data.decode())
            self.assertFalse(j["ok"])
            self.assertIn("error", j)
        finally:
            a.close()
            b.close()

    def test_run_agentctl_timeout_sends_sigint_then_kills_group(self):
        # A controller script with an inner child that ignores 'q'/stdin.
        script = self.tmp / "slow-agentctl"
        script.write_text(r'''#!/usr/bin/python3
import os, signal, subprocess, sys, time
from pathlib import Path

inner_pid_file = os.environ["FAKE_SLOW_INNER_PID"]
marker = os.environ["FAKE_SLOW_MARKER"]
ignore_sigint = os.environ.get("FAKE_SLOW_IGNORE_SIGINT") == "1"
if ignore_sigint:
    signal.signal(signal.SIGINT, signal.SIG_IGN)
inner = subprocess.Popen(["sleep", "60"])
Path(inner_pid_file).write_text(str(inner.pid))
if not ignore_sigint:
    def on_int(signum, frame):
        try:
            inner.kill()
        except Exception:
            pass
        Path(marker).write_text("cleaned")
        sys.exit(1)
    signal.signal(signal.SIGINT, on_int)
while True:
    time.sleep(1)
''')
        script.chmod(0o755)
        old_cmd = self.broker.agentctl_cmd
        self.broker.agentctl_cmd = [str(script)]
        try:
            for ignore in (False, True):
                inner_pid_file = self.tmp / f"inner-{ignore}.pid"
                marker = self.tmp / f"marker-{ignore}.txt"
                os.environ["FAKE_SLOW_INNER_PID"] = str(inner_pid_file)
                os.environ["FAKE_SLOW_MARKER"] = str(marker)
                os.environ["FAKE_SLOW_IGNORE_SIGINT"] = "1" if ignore else "0"
                t0 = time.time()
                with self.assertRaises(self.agentosd.BrokerError) as cm:
                    self.broker._run_agentctl(["record", "--session", "x"], timeout=0.4,
                                              timeout_grace=0.5)
                dt = time.time() - t0
                self.assertIn("timed out", str(cm.exception))
                self.assertLess(dt, 5.0, f"broker timeout cleanup took {dt}s")
                inner_pid = int(inner_pid_file.read_text().strip())
                # Allow tiny window for inner SIGKILL to be reaped by init/kernel.
                time.sleep(0.1)
                alive = True
                try:
                    with open(f"/proc/{inner_pid}/stat") as f:
                        st = f.read()
                    state = st[st.rindex(")") + 2]
                    alive = state != "Z"
                except FileNotFoundError:
                    alive = False
                self.assertFalse(alive, f"inner child {inner_pid} survived (ignore={ignore})")
                if not ignore:
                    self.assertTrue(marker.exists(), "controller did not run graceful SIGINT cleanup")
                else:
                    self.assertFalse(marker.exists())
        finally:
            self.broker.agentctl_cmd = old_cmd
            os.environ.pop("FAKE_SLOW_INNER_PID", None)
            os.environ.pop("FAKE_SLOW_MARKER", None)
            os.environ.pop("FAKE_SLOW_IGNORE_SIGINT", None)

class FakeBrokerSocketServer:
    """Minimal 1-JSON-line Unix socket server for testing agentos.py main()."""

    def __init__(self, sock_path: Path, responder):
        self.sock_path = sock_path
        self.responder = responder
        self.requests: list[dict] = []
        self.stop = threading.Event()
        self.srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.srv.bind(str(sock_path))
        self.srv.listen(16)
        self.srv.settimeout(0.1)
        self.thread = threading.Thread(target=self._run, daemon=True)

    def start(self):
        self.thread.start()

    def _run(self):
        while not self.stop.is_set():
            try:
                conn, _ = self.srv.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                conn.settimeout(5)
                data = b""
                while not data.endswith(b"\n"):
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    data += chunk
                req = json.loads(data.decode())
                self.requests.append(req)
                resp = self.responder(req)
                conn.sendall((json.dumps(resp) + "\n").encode())
            except Exception as e:
                try:
                    conn.sendall((json.dumps({"ok": False, "error": str(e)}) + "\n").encode())
                except Exception:
                    pass
            finally:
                conn.close()

    def close(self):
        self.stop.set()
        self.srv.close()
        self.thread.join(timeout=3)


class AgentosRecordClientTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="agentos-record-client-"))
        self.agentos = load_module("agentos_record_client_test", ROOT / "src" / "agentos.py")
        self.broker_mp4 = self.tmp / "broker.mp4"
        self.broker_mp4.write_bytes(b"FAKE-MP4-VIDEO-BYTES" * 100)
        self.srv_sock = self.tmp / "broker.sock"
        self.token = "tok-client"

    def tearDown(self):
        import shutil
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _run_main(self, argv):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = self.agentos.main(argv)
        return rc, json.loads(buf.getvalue())

    def test_session_record_copies_local_out_and_does_not_send_out_to_broker(self):
        def responder(req):
            return {"ok": True, "session": "session-322", "path": str(self.broker_mp4),
                    "result": {"ok": True, "path": str(self.broker_mp4), "frames": 150}}

        server = FakeBrokerSocketServer(self.srv_sock, responder)
        server.start()
        try:
            user_out = self.tmp / "clips" / "my take.mp4"
            rc, j = self._run_main([
                "--socket", str(self.srv_sock), "--token", self.token,
                "session", "record", "--session", "session-322", "--duration", "5",
                "--fps", "30", "--no-cursor", "--out", str(user_out),
            ])
            self.assertEqual(rc, 0)
            self.assertTrue(j["ok"])
            self.assertEqual(user_out.read_bytes(), self.broker_mp4.read_bytes())
            self.assertEqual(Path(j["output"]), user_out.resolve())
            self.assertEqual(len(server.requests), 1)
            req = server.requests[0]
            self.assertEqual(req["op"], "session.record")
            self.assertNotIn("out", req, "--out is client-side copy target, never root broker write path")
            self.assertEqual(req["session"], "session-322")
            self.assertEqual(req["duration"], 5.0)
            self.assertEqual(req["fps"], 30)
            self.assertIs(req.get("draw_mouse"), False)
            self.assertEqual(req["token"], self.token)
        finally:
            server.close()

    def test_top_level_record_alias_without_out(self):
        def responder(req):
            return {"ok": True, "session": "session-322", "path": str(self.broker_mp4),
                    "result": {"ok": True}}

        server = FakeBrokerSocketServer(self.srv_sock, responder)
        server.start()
        try:
            rc, j = self._run_main([
                "--socket", str(self.srv_sock), "--token", self.token, "--agent-id", "me-agent",
                "record", "--duration", "2",
            ])
            self.assertEqual(rc, 0)
            req = server.requests[0]
            self.assertEqual(req["op"], "session.record")
            self.assertEqual(req["agent_id"], "me-agent")
            self.assertEqual(req["duration"], 2.0)
        finally:
            server.close()

    def test_failure_does_not_create_local_out(self):
        def responder(req):
            return {"ok": False, "error": "session not running"}

        server = FakeBrokerSocketServer(self.srv_sock, responder)
        server.start()
        try:
            user_out = self.tmp / "never.mp4"
            rc, j = self._run_main([
                "--socket", str(self.srv_sock), "--token", self.token,
                "session", "record", "--session", "session-322", "--out", str(user_out),
            ])
            self.assertEqual(rc, 1)
            self.assertFalse(j["ok"])
            self.assertFalse(user_out.exists())
        finally:
            server.close()

    def test_client_socket_timeout_scales_with_duration(self):
        calls = []

        def fake_send(sock, req, timeout=300.0):
            calls.append((req, timeout))
            return {"ok": True, "session": "session-322", "path": str(self.broker_mp4), "result": {}}

        with mock.patch.object(self.agentos, "send_request", side_effect=fake_send):
            with contextlib.redirect_stdout(io.StringIO()):
                rc = self.agentos.main([
                    "--socket", str(self.tmp / "s.sock"), "--token", self.token,
                    "session", "record", "--session", "session-322", "--duration", "400",
                ])
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(calls[0][1], 460.0)

    def test_invalid_out_symlink_rejected_before_recording_and_json(self):
        def responder(req):
            return {"ok": True, "session": "session-322", "path": str(self.broker_mp4)}

        server = FakeBrokerSocketServer(self.srv_sock, responder)
        server.start()
        try:
            victim = self.tmp / "victim"
            victim.write_bytes(b"keep")
            link = self.tmp / "link.mp4"
            link.symlink_to(victim)
            rc, j = self._run_main([
                "--socket", str(self.srv_sock), "--token", self.token,
                "session", "record", "--session", "session-322", "--out", str(link),
            ])
            self.assertEqual(rc, 1)
            self.assertFalse(j["ok"])
            self.assertIn("--out", j["error"])
            self.assertEqual(server.requests, [], "broker was called despite invalid --out")
            self.assertEqual(victim.read_bytes(), b"keep")
        finally:
            server.close()

    def test_local_copy_failure_returns_json_and_keeps_archive_path(self):
        def responder(req):
            return {"ok": True, "session": "session-322", "path": str(self.broker_mp4)}

        server = FakeBrokerSocketServer(self.srv_sock, responder)
        server.start()
        try:
            user_out = self.tmp / "out.mp4"
            buf = io.StringIO()
            with mock.patch.object(self.agentos, "_copy_client_output",
                                   side_effect=OSError("simulated disk full")), \
                 contextlib.redirect_stdout(buf):
                rc = self.agentos.main([
                    "--socket", str(self.srv_sock), "--token", self.token,
                    "session", "record", "--session", "session-322", "--out", str(user_out),
                ])
            j = json.loads(buf.getvalue())
            self.assertEqual(rc, 1)
            self.assertFalse(j["ok"])
            self.assertIn("simulated disk full", j["error"])
            self.assertEqual(j["path"], str(self.broker_mp4))
        finally:
            server.close()

    def test_non_finite_duration_no_client_crash(self):
        import math as m

        def responder(req):
            d = float(req.get("duration", 10.0))
            if not m.isfinite(d) or not (1.0 <= d <= 600.0):
                return {"ok": False, "error": "duration must be in 1..600 seconds"}
            return {"ok": True}

        server = FakeBrokerSocketServer(self.srv_sock, responder)
        server.start()
        try:
            for bad in ("inf", "-inf", "nan"):
                rc, j = self._run_main([
                    "--socket", str(self.srv_sock), "--token", self.token,
                    "session", "record", "--session", "session-322", f"--duration={bad}",
                ])
                self.assertEqual(rc, 1)
                self.assertFalse(j["ok"])
                self.assertIn("duration", j["error"])
        finally:
            server.close()

if __name__ == "__main__":
    unittest.main()
