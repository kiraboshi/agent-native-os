"""Tests for `agentctl record` and the shared screen-recording helpers.

Hermetic tests run without root, Xvfb or ffmpeg using fake ffmpeg/ffprobe
scripts placed in a fake toolchain `bin` directory.  Live cross-IPC-namespace
capture is exercised by the `LiveX11Tests` class only when Xvfb and ffmpeg are
available (still unprivileged: Xvfb runs in its own `unshare --ipc` namespace).
"""

from __future__ import annotations

import json
import os
import signal
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AGENTCTL_PY = ROOT / "src" / "agentctl.py"
sys.path.insert(0, str(ROOT / "src"))


def load_agentctl():
    import importlib.util

    spec = importlib.util.spec_from_file_location("agentctl_record_under_test", AGENTCTL_PY)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def box(kind: bytes, payload: bytes) -> bytes:
    return (8 + len(payload)).to_bytes(4, "big") + kind + payload


def synthetic_mp4() -> bytes:
    return (
        box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2mp41")
        + box(b"mdat", b"\x00" * 4096)
        + box(b"moov", b"\x00" * 128)
    )


def pid_gone_or_zombie(pid: int) -> bool:
    try:
        with open(f"/proc/{pid}/stat") as f:
            txt = f.read()
        return txt[txt.rindex(")") + 2] == "Z"
    except FileNotFoundError:
        return True
    except OSError:
        return False


FAKE_FFMPEG = r"""#!/usr/bin/python3
import os, sys, time
from pathlib import Path

args = sys.argv[1:]
out = Path(args[-1])
mode = os.environ.get("FAKE_FFMPEG_MODE", "ok")
def box(kind, payload):
    return (8 + len(payload)).to_bytes(4, "big") + kind + payload

if mode == "fail":
    sys.stderr.write("fake ffmpeg encoder exploded\n")
    sys.exit(3)
if mode == "hang":
    pf = os.environ.get("FAKE_HANG_PIDFILE")
    if pf:
        Path(pf).write_text(str(os.getpid()))
    # Never stops on stdin 'q'; used to test process-group kill escalation.
    signal_ignore = __import__("signal")
    signal_ignore.signal(signal_ignore.SIGINT, signal_ignore.SIG_IGN)
    signal_ignore.signal(signal_ignore.SIGTERM, signal_ignore.SIG_IGN)
    while True:
        time.sleep(1)
time.sleep(0.05)
if mode == "tiny":
    out.write_bytes(box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2mp41") + box(b"mdat", b"")[:24])
    sys.exit(0)
out.write_bytes(
    box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2mp41")
    + box(b"mdat", b"\x00" * 4096)
    + box(b"moov", b"\x00" * 128)
)
sys.exit(0)
"""

FAKE_FFPROBE = r"""#!/usr/bin/python3
import json, sys
from pathlib import Path

p = Path(sys.argv[-1])
if not p.exists() or p.stat().st_size < 2000:
    sys.stderr.write("moov atom not found\n")
    sys.exit(1)
print(json.dumps({
    "streams": [{
        "codec_name": "h264", "width": 640, "height": 400,
        "r_frame_rate": "30/1", "nb_read_frames": "90",
    }],
    "format": {"duration": "3.000000"},
}))
"""


def find_stage_bin(name: str) -> Path | None:
    for p in (
        Path("/var/lib/agentctl-service/current/bin") / name,
        Path("/var/lib/agentctl-service/bin") / name,
    ):
        if p.exists():
            return Path(os.path.realpath(p))
    w = shutil.which(name)
    return Path(os.path.realpath(w)) if w else None


class RecordUnitTests(unittest.TestCase):
    def setUp(self):
        self.mod = load_agentctl()
        self.tmp = Path(tempfile.mkdtemp(prefix="agentctl-record-test-"))
        self.root = self.tmp / "state"
        self.tc = self.tmp / "tc"
        (self.tc / "bin").mkdir(parents=True)
        for name, body in (("ffmpeg", FAKE_FFMPEG), ("ffprobe", FAKE_FFPROBE)):
            p = self.tc / "bin" / name
            p.write_text(body)
            p.chmod(0o755)
        self.mod.configure_host(root_arg=str(self.root), stage_dir=str(self.tmp / "stage"))
        self.sdir = self.root / "runtime" / "sessions" / "session-311"
        (self.sdir / "home").mkdir(parents=True)
        self.data = {
            "id": "session-311",
            "display": 311,
            "screen": "640x400x24",
            "status": "running",
            "network_mode": "host",
            "sandbox": False,
            "pids": {},
            "toolchain": {"store_path": str(self.tc), "bin": str(self.tc / "bin")},
        }
        self.save_state()

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def save_state(self):
        (self.sdir / "state.json").write_text(json.dumps(self.data))

    def run_cli(self, *extra: str):
        p = subprocess.run(
            [sys.executable, str(AGENTCTL_PY), "--root", str(self.root), *extra],
            capture_output=True, text=True, timeout=60,
        )
        try:
            j = json.loads(p.stdout)
        except Exception as e:
            self.fail(f"record stdout not JSON ({e}): rc={p.returncode} out={p.stdout!r} err={p.stderr!r}")
        return p, j

    def test_pure_ffmpeg_argv_and_validation(self):
        m = self.mod
        argv = m.build_x11grab_ffmpeg_argv(
            ffmpeg="/nix/store/x/bin/ffmpeg", out_path="/tmp/a.mp4", display=":311",
            size="640x400", fps=30, preset="veryfast", crf=23, threads=2,
            draw_mouse=False, duration=3.0,
        )
        self.assertEqual(argv[0], "/nix/store/x/bin/ffmpeg")
        self.assertIn("-f", argv)
        self.assertIn("x11grab", argv)
        self.assertIn("-t", argv)
        self.assertEqual(argv[argv.index("-t") + 1], "3")
        self.assertEqual(argv[argv.index("-draw_mouse") + 1], "0")
        self.assertEqual(argv[argv.index("-threads") + 1], "2")
        self.assertEqual(argv[-3:], ["-f", "mp4", "/tmp/a.mp4"])
        self.assertNotIn("-use_shm", argv)
        self.assertNotIn("-nostdin", argv)
        # Unbounded (demo) still carries a safety cap so a dead controller never leaks ffmpeg forever.
        argv_d = m.build_x11grab_ffmpeg_argv(
            ffmpeg="ffmpeg", out_path="/tmp/b.mp4", display=":1",
            size="1280x800", fps=10, preset="ultrafast", crf=23, threads=2,
            draw_mouse=True, duration=None,
        )
        self.assertEqual(argv_d[argv_d.index("-t") + 1], "900")
        self.assertEqual(m.parse_video_size(None, "1920x1080x24"), "1920x1080")
        self.assertEqual(m.parse_video_size("800x600", "1920x1080x24"), "800x600")
        for bad in ("0x800", "800", "800x-1", "10x10", "99999x99999"):
            with self.assertRaises(ValueError, msg=bad):
                m.parse_video_size(bad, "1280x800x24")
        for kw in ({"fps": 0}, {"fps": 500}, {"crf": 99}, {"threads": 0},
                   {"preset": "not-a-preset"}, {"duration": 0.0}, {"duration": 999999.0}):
            base = dict(ffmpeg="f", out_path="o", display=":1", size="640x400", fps=30,
                        preset="veryfast", crf=23, threads=2, draw_mouse=True, duration=3.0)
            base.update(kw)
            with self.assertRaises(ValueError, msg=str(kw)):
                m.build_x11grab_ffmpeg_argv(**base)

    def test_mp4_box_parser_rejects_header_only_mp4(self):
        m = self.mod
        good = self.tmp / "good.mp4"
        good.write_bytes(synthetic_mp4())
        ok, _ = m.mp4_boxes_ok(good)
        self.assertTrue(ok)
        tiny = self.tmp / "tiny.mp4"
        tiny.write_bytes(box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2mp41") + b"\x00" * 16)
        ok_tiny, _ = m.mp4_boxes_ok(tiny)
        self.assertFalse(ok_tiny)
        self.assertLess(tiny.stat().st_size, 128)
        # Same helper gates `demo` ok:true on screen-recording.mp4.
        v = m.verify_mp4_file(tiny, str(self.tc / "bin" / "ffmpeg"), str(self.tc / "bin" / "ffprobe"))
        self.assertFalse(v["ok"])

    def test_record_cli_success_to_custom_out_path(self):
        out = self.tmp / "nested" / "clips" / "take.mp4"
        p, j = self.run_cli(
            "record", "--session", "session-311", "--duration", "3", "--fps", "30",
            "--preset", "veryfast", "--crf", "20", "--threads", "2", "--no-cursor",
            "--out", str(out),
        )
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(j["ok"], j)
        self.assertEqual(j["session"], "session-311")
        self.assertEqual(Path(j["path"]), out.resolve())
        self.assertEqual(j["frames"], 90)
        self.assertEqual((j["width"], j["height"]), (640, 400))
        self.assertEqual(j["codec"], "h264")
        self.assertEqual(j["bytes"], out.stat().st_size)
        self.assertTrue(j["verified"])
        self.assertFalse(j["draw_mouse"])
        self.assertEqual(out.stat().st_mode & 0o777, 0o644)
        # No staging leftovers inside session home.
        rec_dir = self.sdir / "home" / ".recordings"
        self.assertTrue(not rec_dir.exists() or not list(rec_dir.iterdir()))
        # Audit recorded start and complete.
        audit_lines = [json.loads(l) for l in (self.sdir / "audit.jsonl").read_text().splitlines() if l.strip()]
        events = [e.get("event") for e in audit_lines]
        self.assertIn("record_start", events)
        self.assertIn("record_complete", events)

    def test_record_rejects_48_byte_mp4_and_leaves_no_output_file(self):
        os.environ["FAKE_FFMPEG_MODE"] = "tiny"
        try:
            out = self.tmp / "bad.mp4"
            p, j = self.run_cli("record", "--session", "session-311", "--duration", "2", "--out", str(out))
            self.assertNotEqual(p.returncode, 0)
            self.assertFalse(j["ok"])
            self.assertFalse(out.exists(), "invalid recording must not be promoted to --out")
            self.assertIn("error", j)
        finally:
            os.environ.pop("FAKE_FFMPEG_MODE", None)

    def test_record_ffmpeg_failure_reports_log_tail_and_exit(self):
        data = dict(self.data)
        data["environment"] = {"FAKE_FFMPEG_MODE": "fail"}
        self.data = data
        self.save_state()
        out = self.tmp / "fail.mp4"
        p, j = self.run_cli("record", "--session", "session-311", "--duration", "2", "--out", str(out))
        self.assertEqual(p.returncode, 1)
        self.assertFalse(j["ok"])
        self.assertFalse(out.exists())
        self.assertIn("fake ffmpeg encoder exploded", j.get("ffmpeg_log_tail", ""))
        self.assertEqual(j.get("exit"), 3)

    def test_record_validation_errors_are_json_and_exit_1(self):
        for extra in (
            ("--duration", "0"),
            ("--duration", "99999"),
            ("--size", "not-a-size"),
            ("--preset", "bogus"),
            ("--fps", "0"),
            ("--crf", "100"),
        ):
            p, j = self.run_cli("record", "--session", "session-311", *extra)
            self.assertEqual(p.returncode, 1, (extra, p.stdout, p.stderr))
            self.assertFalse(j["ok"])
            self.assertIn("error", j)

    def test_record_not_running_and_missing_session_and_symlink(self):
        self.data["status"] = "stopped"
        self.save_state()
        p, j = self.run_cli("record", "--session", "session-311")
        self.assertEqual(p.returncode, 1)
        self.assertFalse(j["ok"])

        self.data["status"] = "running"
        self.save_state()
        p, j = self.run_cli("record", "--session", "does-not-exist")
        self.assertEqual(p.returncode, 1)
        self.assertFalse(j["ok"])

        victim = self.tmp / "victim.mp4"
        victim.write_bytes(b"do not overwrite")
        link = self.tmp / "link.mp4"
        link.symlink_to(victim)
        p, j = self.run_cli("record", "--session", "session-311", "--out", str(link))
        self.assertEqual(p.returncode, 1)
        self.assertFalse(j["ok"])
        self.assertEqual(victim.read_bytes(), b"do not overwrite")

    def test_default_out_under_evidence_dir_and_optional_session(self):
        # --session omitted -> newest session; --out omitted -> <root>/evidence/record-.../screen.mp4
        p, j = self.run_cli("record", "--duration", "2")
        self.assertEqual(p.returncode, 0, j)
        self.assertTrue(j["ok"])
        path = Path(j["path"])
        self.assertTrue(str(path).startswith(str((self.root / "evidence").resolve())), str(path))
        self.assertTrue(path.exists())
        self.assertEqual(path.name, "screen.mp4")

    def test_stop_recorder_q_handshake_and_kill_escalation(self):
        m = self.mod
        m.configure_host(root_arg=str(self.root))
        s = m.Session("session-311", self.data)
        # Real tiny python process speaking 'q' on stdin, no X11 involved.
        code = (
            "import sys, time\n"
            "from pathlib import Path\n"
            "out = Path(sys.argv[1])\n"
            "buf = sys.stdin.read()\n"
            f"out.write_bytes({synthetic_mp4()!r})\n"
            "sys.exit(0)\n"
        )
        mp4 = self.tmp / "manual.mp4"
        log = self.tmp / "manual.log"
        lf = open(log, "wb")
        proc = subprocess.Popen([sys.executable, "-c", code, str(mp4)], stdin=subprocess.PIPE,
                                stdout=lf, stderr=subprocess.STDOUT, start_new_session=True)
        t0 = time.time()
        h = {"proc": proc, "log": lf, "mp4": mp4}
        st = m.stop_screen_recorder(h, grace=5.0)
        self.assertLess(time.time() - t0, 4.0)
        self.assertEqual(st["exit"], 0)
        self.assertTrue(mp4.exists())

        # Stubborn child ignores SIGINT and loops; SIGKILL group escalation still reaps it.
        stubborn = subprocess.Popen(
            [sys.executable, "-c", "import time\nwhile True: time.sleep(1)"],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        lf2 = open(self.tmp / "stub.log", "wb")
        st2 = m.stop_screen_recorder({"proc": stubborn, "log": lf2, "mp4": mp4}, grace=0.3)
        self.assertIsNotNone(st2["exit"])
        self.assertFalse(m.pid_alive(stubborn.pid))


@unittest.skipUnless(find_stage_bin("Xvfb") and find_stage_bin("ffmpeg"), "toolchain Xvfb/ffmpeg required")
class LiveCrossIpcRecordTests(unittest.TestCase):
    """Real Xvfb in its own IPC namespace, ffmpeg recorded by `agentctl record`
    inside `bwrap --unshare-ipc` (sandbox=True), asserting real decoded frames."""

    def test_real_x11_capture_across_ipc_namespaces(self):
        # Choose an unused X display dynamically so concurrent test runs do not collide.
        display = next(
            d for d in range(400, 500)
            if not Path(f"/tmp/.X11-unix/X{d}").exists() and not Path(f"/tmp/.X{d}-lock").exists()
        )
        root = Path(tempfile.mkdtemp(prefix="agentctl-record-live-"))
        mod = load_agentctl()
        mod.configure_host(root_arg=str(root))
        xvfb_bin = str(find_stage_bin("Xvfb"))
        sdir = root / "runtime" / "sessions" / f"session-{display}"
        (sdir / "home").mkdir(parents=True, exist_ok=True)
        # Xauthority not needed with -ac on our disposable Xvfb, but set HOME/DISPLAY via state.
        data = {
            "id": f"session-{display}", "display": display, "screen": "640x400x24",
            "status": "running", "network_mode": "host", "sandbox": True,
            "pids": {}, "service_account": "",
        }
        (sdir / "state.json").write_text(json.dumps(data))
        # Xvfb in a dedicated IPC namespace via unshare --user --map-root-user --ipc.
        xvfb = subprocess.Popen(
            ["unshare", "--user", "--map-root-user", "--ipc", xvfb_bin, f":{display}",
             "-screen", "0", "640x400x24", "-nolisten", "tcp", "-noreset", "-ac"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            sock = Path(f"/tmp/.X11-unix/X{display}")
            deadline = time.time() + 10
            while time.time() < deadline and not sock.exists():
                if xvfb.poll() is not None:
                    self.skipTest("unshare --user --ipc Xvfb failed in this environment")
                time.sleep(0.1)
            self.assertTrue(sock.exists(), "Xvfb socket did not appear")
            # Verify Xvfb and our recorder run in different IPC namespaces by checking ffmpeg log
            # and decoded frames. XAUTHORITY points to nonexistent path with -ac (auth disabled).
            xauth_file = sdir / "home" / ".Xauthority"
            xauth_file.write_bytes(b"")
            out = root / "evidence" / "live.mp4"
            p = subprocess.run(
                [sys.executable, str(AGENTCTL_PY), "--root", str(root),
                 "record", "--session", f"session-{display}", "--duration", "3",
                 "--fps", "20", "--out", str(out)],
                capture_output=True, text=True, timeout=60,
            )
            j = json.loads(p.stdout)
            self.assertEqual(p.returncode, 0, (j, p.stderr))
            self.assertTrue(j["ok"], j)
            self.assertGreater(j["frames"], 20, j)
            self.assertEqual((j["width"], j["height"]), (640, 400))
            self.assertEqual(j["codec"], "h264")
            self.assertGreater(out.stat().st_size, 1000)
        finally:
            # SIGTERM lets Xvfb unlink its own socket and lock file cleanly.
            xvfb.terminate()
            try:
                xvfb.wait(timeout=10)
            except subprocess.TimeoutExpired:
                xvfb.kill()
                xvfb.wait(timeout=5)
            for leftover in (Path(f"/tmp/.X11-unix/X{display}"), Path(f"/tmp/.X{display}-lock"),
                             Path(f"/tmp/agentctl-session-{display}-tmp")):
                try:
                    leftover.unlink()
                except OSError:
                    pass
            shutil.rmtree(root, ignore_errors=True)


from unittest import mock


class SecurityAndLifecycleRegressionTests(unittest.TestCase):
    def setUp(self):
        self.mod = load_agentctl()
        self.tmp = Path(tempfile.mkdtemp(prefix="record-sec-test-"))
        self.root = self.tmp / "state"
        self.tc = self.tmp / "tc"
        (self.tc / "bin").mkdir(parents=True)
        for name, body in (("ffmpeg", FAKE_FFMPEG), ("ffprobe", FAKE_FFPROBE)):
            p = self.tc / "bin" / name
            p.write_text(body)
            p.chmod(0o755)
        self.mod.configure_host(root_arg=str(self.root))
        self.sdir = self.root / "runtime" / "sessions" / "session-321"
        (self.sdir / "home").mkdir(parents=True)
        self.data = {
            "id": "session-321", "display": 321, "screen": "640x400x24",
            "status": "running", "network_mode": "host", "sandbox": False, "pids": {},
            "toolchain": {"store_path": str(self.tc), "bin": str(self.tc / "bin")},
        }
        self._save()

    def tearDown(self):
        shutil.rmtree(Path(f"/tmp/agentctl-{self.data['id']}-tmp"), ignore_errors=True)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _save(self):
        (self.sdir / "state.json").write_text(json.dumps(self.data))

    def test_nofollow_read_helpers_reject_symlinks(self):
        secret = self.tmp / "secret.txt"
        secret.write_text("TOP-SECRET-ROOT-BYTES")
        link = self.tmp / "ffmpeg.log"
        link.symlink_to(secret)
        self.assertEqual(self.mod._read_log_tail_nofollow(link), "")
        with self.assertRaises(OSError):
            f, _ = self.mod._open_read_regular_nofollow(link)
            f.close()
        # Directories and FIFOs are not regular files either.
        self.assertEqual(self.mod._read_log_tail_nofollow(self.tmp), "")

    def test_staging_dirs_never_chowned_only_target_file(self):
        # Exercise the exact staging/target file setup helpers with non-None creds.
        self.mod.configure_host(root_arg=str(self.root))
        s = self.mod.find_session("session-321")
        chown_calls = []
        with mock.patch("os.chown", side_effect=lambda path, uid, gid: chown_calls.append(Path(path))):
            staging = self.mod._prepare_record_staging(s)
            self.assertEqual(chown_calls, [], "staging directories must never be chowned to service uid")
            mode = staging.stat().st_mode & 0o777
            self.assertEqual(mode, 0o755)
            root_mode = (self.sdir / ".recordings").stat().st_mode & 0o777
            self.assertEqual(root_mode, 0o755)
            self.mod._prepare_target_file(staging / "capture.mp4", (12345, 12346))
            self.assertEqual(chown_calls, [staging / "capture.mp4"])
            self.assertEqual((staging / "capture.mp4").stat().st_mode & 0o777, 0o600)
        shutil.rmtree(staging, ignore_errors=True)
        shutil.rmtree(self.sdir / ".recordings", ignore_errors=True)

    def test_malformed_ffprobe_format_leaves_no_temp_files(self):
        m = self.mod
        bad_tc = self.tmp / "badtc" / "bin"
        bad_tc.mkdir(parents=True)
        ff = bad_tc / "ffmpeg"
        ff.write_text("#!/usr/bin/python3\n")
        ff.chmod(0o755)
        probe = bad_tc / "ffprobe"
        probe.write_text('#!/usr/bin/python3\nimport json\nprint(json.dumps({"streams":[{"width":640,"height":400,"nb_read_frames":"10"}],"format":"not-a-dict"}))\n')
        probe.chmod(0o755)
        src = self.tmp / "src.mp4"
        src.write_bytes(synthetic_mp4())
        dst_dir = self.tmp / "dst"
        dst_dir.mkdir()
        # Pass fake ffprobe via PATH so resolve_ffprobe_binary finds sibling first.
        v, tmp = m._copy_verified_snapshot(src, dst_dir / "out.mp4", str(ff), 5.0)
        # Non-dict `format` is tolerated as duration=0.0 on both Python and OCaml;
        # promotion still cleans up temp names atomically.
        self.assertIsNotNone(tmp)
        self.assertTrue(v["ok"])
        self.assertEqual(v["duration"], 0.0)
        m._promote_snapshot(tmp, dst_dir / "out.mp4")
        self.assertEqual(list(dst_dir.iterdir()), [dst_dir / "out.mp4"])

    def test_bwrap_visible_path_check(self):
        self.assertTrue(self.mod.is_bwrap_visible_path("/sdir", "/nix/store/x/bin/ffmpeg"))
        self.assertTrue(self.mod.is_bwrap_visible_path("/sdir", "/tmp/tc/bin/ffmpeg"))
        self.assertTrue(self.mod.is_bwrap_visible_path("/sdir", "/sdir/.recordings/a.mp4"))
        self.assertFalse(self.mod.is_bwrap_visible_path("/sdir", "/home/kirakira/bin/ffmpeg"))
        self.assertFalse(self.mod.is_bwrap_visible_path("/sdir", "/sdir2/evil"))

    def test_chown_evidence_dir_guard_never_chowns_tmp_or_external(self):
        m = self.mod
        ev = Path("/root-evidence")
        sdir = Path("/root-sessions/session-1")
        for target, created, expected in (
            (Path("/tmp"), True, False),
            (Path("/"), True, False),
            (ev, True, False),
            (sdir, True, False),
            (ev / "demo-1", False, True),
            (sdir / "demo", False, True),
            (Path("/home/user/existing"), False, False),
            (Path("/home/user/created-by-us"), True, True),
        ):
            self.assertEqual(
                m._should_chown_evidence_dir(evidence_dir=ev, session_dir=sdir,
                                             created_out=created, out=target),
                expected, str(target),
            )
        # _chown_evidence_dir chowns `out` itself (not just its children).
        self.data["service_account"] = "fake-svc"
        self._save()
        out = self.tmp / "demo-out"
        (out / "sub").mkdir(parents=True)
        (out / "sub" / "f").write_bytes(b"x")
        with mock.patch.object(self.mod.Session, "service_creds", return_value=(12345, 12346)), \
             mock.patch("os.chown") as mc:
            self.mod.configure_host(root_arg=str(self.root))
            s = self.mod.find_session("session-321")
            m._chown_evidence_dir(s, out)
        chowned = [Path(c.args[0]) for c in mc.call_args_list]
        self.assertIn(out, chowned, f"top dir itself must be chowned: {chowned}")

    def test_sandbox_timeout_kills_inner_hang_ffmpeg_and_cleans_staging(self):
        # sandbox=True wraps fake ffmpeg in bwrap; inner python ignores SIGTERM/SIGINT and 'q'.
        self.data["sandbox"] = True
        pidfile = Path(f"/tmp/fake-hang-{os.getpid()}.pid")
        self.data["environment"] = {"FAKE_FFMPEG_MODE": "hang", "FAKE_HANG_PIDFILE": str(pidfile)}
        self._save()
        out = self.tmp / "hang-out.mp4"
        t0 = time.time()
        try:
            res, code = self.mod.run_record("session-321", duration=2.0, out=str(out), _wait_timeout=0.5)
            elapsed = time.time() - t0
            self.assertLess(elapsed, 8.0, f"hang timeout cleanup took too long: {elapsed}")
            self.assertEqual(code, 1)
            self.assertFalse(res["ok"])
            self.assertIn("timed out", res["error"])
            self.assertFalse(out.exists())
            self.assertTrue(pidfile.exists())
            inner_pid = int(pidfile.read_text().strip())
            self.assertTrue(pid_gone_or_zombie(inner_pid), f"inner ffmpeg pid {inner_pid} survived")
            rec_root = self.sdir / ".recordings"
            self.assertTrue(not rec_root.exists() or not list(rec_root.iterdir()))
        finally:
            pidfile.unlink(missing_ok=True)
            import signal as sig
            for p in pidfile.parent.glob(f"agentctl-{self.data['id']}-tmp*"):
                shutil.rmtree(p, ignore_errors=True)


OCAML_EXE = ROOT / "ocaml" / "agentctl" / "_build" / "default" / "bin" / "main.exe"


@unittest.skipUnless(OCAML_EXE.is_file() and os.access(OCAML_EXE, os.X_OK),
                     "OCaml agentctl main.exe not built")
class DifferentialParityTests(unittest.TestCase):
    """Run identical `record` commands through the Python controller and the
    OCaml binary against fake ffmpeg/ffprobe and compare external argv + JSON."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="record-parity-"))
        self.tc = self.tmp / "tc"
        (self.tc / "bin").mkdir(parents=True)
        logging_ffmpeg = (
            "#!/usr/bin/python3\n"
            "import json, os, sys\n"
            "from pathlib import Path\n"
            "log = os.environ.get('FAKE_ARGV_LOG')\n"
            "if log:\n"
            "    with open(log, 'w') as f: f.write(json.dumps(sys.argv[1:]))\n"
            "def box(k, p): return (8 + len(p)).to_bytes(4, 'big') + k + p\n"
            "Path(sys.argv[-1]).write_bytes(box(b'ftyp', b'isom\\x00\\x00\\x02\\x00isomiso2mp41') + box(b'mdat', b'\\x00' * 4096) + box(b'moov', b'\\x00' * 128))\n"
        )
        for name, body in (("ffmpeg", logging_ffmpeg), ("ffprobe", FAKE_FFPROBE)):
            p = self.tc / "bin" / name
            p.write_text(body)
            p.chmod(0o755)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def make_root(self, name):
        root = self.tmp / name
        sdir = root / "runtime" / "sessions" / "session-311"
        (sdir / "home").mkdir(parents=True, exist_ok=True)
        (sdir / "state.json").write_text(json.dumps({
            "id": "session-311", "display": 311, "screen": "640x400x24",
            "status": "running", "network_mode": "host", "sandbox": False, "pids": {},
            "toolchain": {"store_path": str(self.tc), "bin": str(self.tc / "bin")},
        }))
        return root

    def run_both(self, overrides=None, session="session-311", status="running",
                 symlink_out=False, missing_ffmpeg=False, no_network_mode=False):
        py_root = self.make_root("py")
        ml_root = self.make_root("ml")
        py_log = self.tmp / "py-argv.json"
        ml_log = self.tmp / "ml-argv.json"
        for p in (py_log, ml_log):
            p.unlink(missing_ok=True)
        base_env = {"PATH": "/usr/bin:/bin"} if missing_ffmpeg else {}
        env_py = {**os.environ, **base_env, "FAKE_ARGV_LOG": str(py_log)}
        env_ml = {**os.environ, **base_env, "FAKE_ARGV_LOG": str(ml_log)}
        for root in (py_root, ml_root):
            st_p = root / "runtime" / "sessions" / "session-311" / "state.json"
            data = json.loads(st_p.read_text())
            data["status"] = status
            if no_network_mode:
                data.pop("network_mode", None)
            if missing_ffmpeg:
                data.pop("toolchain", None)
            st_p.write_text(json.dumps(data))

        out_arg = str(self.tmp / "out")
        if symlink_out:
            victim = self.tmp / "victim.mp4"
            victim.write_bytes(b"victim")
            out_path = self.tmp / "out-link.mp4"
            out_path.unlink(missing_ok=True)
            out_path.symlink_to(victim)
            out_arg = str(out_path)

        opts = {"duration": "2.5", "fps": "24", "size": "640x400", "preset": "veryfast",
                "crf": "20", "threads": "3"}
        opts.update(overrides or {})
        common = ["record", "--session", session]
        for k, v in opts.items():
            common += [f"--{k}", v]
        common += ["--no-cursor", "--out", out_arg]
        empty_stage = str(self.tmp / "empty-stage")
        Path(empty_stage).mkdir(exist_ok=True)
        py = subprocess.run([sys.executable, str(AGENTCTL_PY), "--root", str(py_root),
                             "--stage-dir", empty_stage, *common],
                            capture_output=True, text=True, timeout=60, env=env_py)
        ml = subprocess.run([str(OCAML_EXE), "--root", str(ml_root),
                             "--runtime-dir", str(ml_root / "runtime"),
                             "--stage-dir", empty_stage, *common],
                            capture_output=True, text=True, timeout=60, env=env_ml)
        py_j = json.loads(py.stdout) if py.stdout.strip() else {}
        ml_j = json.loads(ml.stdout) if ml.stdout.strip() else {}
        py_argv = json.loads(py_log.read_text()) if py_log.exists() else None
        ml_argv = json.loads(ml_log.read_text()) if ml_log.exists() else None
        return (py, py_j, py_argv), (ml, ml_j, ml_argv), (py_root, ml_root)

    def test_success_parity(self):
        (py, py_j, py_a), (ml, ml_j, ml_a), (py_root, ml_root) = self.run_both()
        self.assertEqual(py.returncode, 0, (py.stderr, py.stdout))
        self.assertEqual(ml.returncode, 0, (ml.stderr, ml.stdout))
        self.assertEqual(py_j, ml_j, "success JSON dicts differ between Python and OCaml")
        py_a_norm = [x.replace(str(py_root), "<ROOT>") for x in py_a[:-1]]
        ml_a_norm = [x.replace(str(ml_root), "<ROOT>") for x in ml_a[:-1]]
        self.assertEqual(py_a_norm, ml_a_norm, f"ffmpeg argv mismatch:\npy={py_a_norm}\nml={ml_a_norm}")

    def test_missing_network_mode_parity(self):
        (_, py_j, _), (_, ml_j, _), _ = self.run_both(no_network_mode=True)
        self.assertTrue(py_j["ok"], py_j)
        self.assertEqual(py_j, ml_j)
        self.assertIsNone(py_j["network_mode"])

    def test_exact_error_dict_parity(self):
        cases = [
            {"overrides": {"duration": "0"}},
            {"overrides": {"duration": "99999"}},
            {"overrides": {"preset": "bogus"}},
            {"overrides": {"size": "bad-size"}},
            {"overrides": {"crf": "100"}},
            {"overrides": {"threads": "0"}},
            {"overrides": {"fps": "0"}},
            {"session": "does-not-exist"},
            {"status": "stopped"},
            {"symlink_out": True},
            {"missing_ffmpeg": True},
        ]
        for kw in cases:
            (py, py_j, _), (ml, ml_j, _), _ = self.run_both(**kw)
            self.assertEqual(py.returncode, 1, (kw, py.returncode, py.stdout, py.stderr))
            self.assertEqual(ml.returncode, 1, (kw, ml.returncode, ml.stdout, ml.stderr))
            self.assertEqual(py_j, ml_j, f"error JSON mismatch for {kw}: py={py_j} ml={ml_j}")

    def test_signal_cleanup_on_python_and_ocaml_cli(self):
        for label, cmd_prefix in (
            ("py-sigint", [sys.executable, str(AGENTCTL_PY)]),
            ("py-sigterm", [sys.executable, str(AGENTCTL_PY)]),
            ("ml-sigint", [str(OCAML_EXE)]),
            ("ml-sigterm", [str(OCAML_EXE)]),
        ):
            with self.subTest(label=label):
                root = self.make_root(label)
                sdir = root / "runtime" / "sessions" / "session-311"
                pidfile = Path(f"/tmp/record-sig-{os.getpid()}-{label}.pid")
                pidfile.unlink(missing_ok=True)
                tc_dir = self.tmp / f"tc-{label}"
                (tc_dir / "bin").mkdir(parents=True, exist_ok=True)
                for name, body in (("ffmpeg", FAKE_FFMPEG), ("ffprobe", FAKE_FFPROBE)):
                    fp = tc_dir / "bin" / name
                    fp.write_text(body)
                    fp.chmod(0o755)
                data = json.loads((sdir / "state.json").read_text())
                data["toolchain"] = {"store_path": str(tc_dir), "bin": str(tc_dir / "bin")}
                data["sandbox"] = True
                data["environment"] = {"FAKE_FFMPEG_MODE": "hang", "FAKE_HANG_PIDFILE": str(pidfile)}
                (sdir / "state.json").write_text(json.dumps(data))
                out = self.tmp / f"{label}.mp4"
                cmd = cmd_prefix + ["--root", str(root), "record", "--session", "session-311",
                                    "--duration", "60", "--out", str(out)]
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                try:
                    deadline = time.time() + 10
                    while time.time() < deadline and not pidfile.exists():
                        if proc.poll() is not None:
                            break
                        time.sleep(0.05)
                    self.assertTrue(pidfile.exists(), f"fake inner ffmpeg never started for {label}")
                    inner_pid = int(pidfile.read_text().strip())
                    sig = signal.SIGINT if label.endswith("sigint") else signal.SIGTERM
                    proc.send_signal(sig)
                    out_s, err_s = proc.communicate(timeout=20)
                    self.assertEqual(proc.returncode, 1, (label, out_s, err_s))
                    j = json.loads(out_s)
                    self.assertFalse(j["ok"], j)
                    self.assertIn("error", j)
                    self.assertFalse(out.exists())
                    deadline2 = time.time() + 3
                    while time.time() < deadline2 and not pid_gone_or_zombie(inner_pid):
                        time.sleep(0.05)
                    self.assertTrue(pid_gone_or_zombie(inner_pid), f"inner hang ffmpeg {inner_pid} survived {label}")
                    rec_root = sdir / ".recordings"
                    self.assertTrue(not rec_root.exists() or not list(rec_root.iterdir()), f"staging not cleaned for {label}")
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait(timeout=5)
                    pidfile.unlink(missing_ok=True)
                    shutil.rmtree(Path(f"/tmp/agentctl-session-311-tmp"), ignore_errors=True)


def norm_path(p, tmp):
    return str(Path(p)).replace(str(tmp), "<TMP>")


if __name__ == "__main__":
    unittest.main()
