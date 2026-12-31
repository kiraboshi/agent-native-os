#!/usr/bin/env python3
"""End-to-end integration tests against real Headscale 0.29.9 & 0.30.0-beta.1 binaries.

Opt-in: set HS_TEST_BINS_DIR to a directory containing:
  headscale_0.29.9_linux_amd64
  headscale_0.30.0-beta.1_linux_amd64
(Download from official GitHub releases and verify against checksums.txt first —
see scripts/verify_bundle.sh --fetch-test-binaries which pins and sha256-checks them.)

Everything runs on 127.0.0.1 ephemeral ports inside TemporaryDirectory workspaces,
with loopback-only unix sockets and local DERP map files. No production paths are
read or written. Every server process is terminated in finally blocks.
"""

from __future__ import annotations

import json
import os
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
EXAMPLES = Path(__file__).resolve().parents[2] / "examples"
sys.path.insert(0, str(SCRIPTS))
from yaml_subset import dump_yaml  # noqa: E402

BINS_DIR = os.environ.get("HS_TEST_BINS_DIR")
B29 = os.path.join(BINS_DIR or "", "headscale_0.29.9_linux_amd64")
B30 = os.path.join(BINS_DIR or "", "headscale_0.30.0-beta.1_linux_amd64")


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def run_cli(bin_path: str, cfg: str, args: list[str], timeout: int = 15):
    env = dict(os.environ, TZ="UTC")
    r = subprocess.run([bin_path, "-c", cfg] + args, capture_output=True, text=True, timeout=timeout, env=env)
    return r.returncode, r.stdout, r.stderr


def build_cfg(td: str, label: str, series: str, policy_path: str, over: dict | None = None) -> tuple[str, int, str]:
    port = free_port()
    derp = os.path.join(td, f"derp-{label}.yaml")
    Path(derp).write_text(
        "regions:\n  999:\n    regionid: 999\n    regioncode: drill\n    regionname: Local Drill\n"
        "    nodes:\n      - name: 999a\n        regionid: 999\n        hostname: 127.0.0.1\n        ipv4: 127.0.0.1\n"
    )
    cfg = {
        "server_url": f"http://127.0.0.1:{port}",
        "listen_addr": f"127.0.0.1:{port}",
        "metrics_listen_addr": "",
        "noise": {"private_key_path": os.path.join(td, f"noise-{label}.key")},
        "database": {"type": "sqlite", "sqlite": {"path": os.path.join(td, f"db-{label}.sqlite"), "write_ahead_log": True}},
        "unix_socket": os.path.join(td, f"hs-{label}.sock"),
        "prefixes": {"v4": "100.64.0.0/10"},
        "derp": {"urls": [], "paths": [derp]},
        "policy": {"mode": "file", "path": policy_path},
        "dns": {"magic_dns": True, "base_domain": "tailnet.internal", "override_local_dns": False},
        "log": {"level": "info", "format": "text"},
    }
    if series == "0.29":
        cfg["disable_check_updates"] = True
        cfg["derp"]["auto_update_enabled"] = False
        cfg["grpc_listen_addr"] = f"127.0.0.1:{free_port()}"
    else:
        cfg["check_updates"] = False
        cfg["derp"]["refresh_interval"] = 0
        cfg["auto_update"] = {"enabled": False, "check_client_versions": False}

    def merge(d, u):
        for k, v in (u or {}).items():
            if isinstance(v, dict) and isinstance(d.get(k), dict):
                merge(d[k], v)
            else:
                d[k] = v
    merge(cfg, over or {})
    cfg_path = os.path.join(td, f"cfg-{label}.yaml")
    Path(cfg_path).write_text(dump_yaml(cfg) + "\n")
    return cfg_path, port, cfg["unix_socket"]


def start_server(bin_path: str, cfg: str, port: int):
    proc = subprocess.Popen(
        [bin_path, "-c", cfg, "serve"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        env=dict(os.environ, TZ="UTC"),
    )
    ok = False
    for _ in range(60):
        if proc.poll() is not None:
            break
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=1) as r:
                if r.status == 200:
                    ok = True
                    break
        except Exception:
            time.sleep(0.1)
    return proc, ok


def stop_proc(proc):
    if proc.poll() is None:
        try:
            proc.terminate()
        except ProcessLookupError:
            pass
    try:
        out, err = proc.communicate(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        out, err = proc.communicate(timeout=5)
    return (out or "") + (err or "")


def register_one_node(bin_path: str, cfg: str, series: str, user: str = "alice", name: str = "node-1") -> None:
    rc, out, err = run_cli(bin_path, cfg, ["users", "create", user])
    assert rc == 0, f"users create failed: {out} {err}"
    aid = "hskey-authreq-" + os.urandom(12).hex()  # 14 + 24 = 38 chars (verified exact length requirement)
    create_args = ["debug", "create-node", "--name", name, "--key", aid] + (["-u", user] if series == "0.29" else [])
    rc, out, err = run_cli(bin_path, cfg, create_args)
    assert rc == 0, f"debug create-node failed: {out} {err}"
    if series == "0.29":
        rc, out, err = run_cli(bin_path, cfg, ["auth", "register", "--auth-id", aid, "--user", user])
    else:
        rc, out, err = run_cli(bin_path, cfg, ["auth", "register", aid, user])
    assert rc == 0, f"auth register failed: {out} {err}"


def hs_ctl(bin_path: str, cfg: str, args: list[str], extra_env: dict | None = None):
    env = dict(os.environ, HEADSCALE_BIN=bin_path, HEADSCALE_CONFIG=cfg)
    env.update(extra_env or {})
    r = subprocess.run([str(SCRIPTS / "hs_ctl.sh")] + args, capture_output=True, text=True, timeout=40, env=env)
    try:
        parsed = json.loads(r.stdout)
    except ValueError:
        parsed = {"_raw_stdout": r.stdout}
    return r.returncode, parsed, r.stderr


@unittest.skipUnless(BINS_DIR and os.path.isfile(B29) and os.path.isfile(B30), "set HS_TEST_BINS_DIR with verified 0.29.9 and 0.30.0-beta.1 binaries")
class TestRealHeadscaleBinaries(unittest.TestCase):

    def test_example_configs_pass_real_preflight_without_touching_prod_paths(self):
        prod_db = "/var/lib/headscale/db.sqlite"
        prod_nk = "/var/lib/headscale/noise_private.key"
        db_before = os.path.exists(prod_db)
        nk_before = os.path.exists(prod_nk)

        for series, cfg_name, b in (("0.29", "config.0.29.example.yaml", B29), ("0.30", "config.0.30.example.yaml", B30)):
            with self.subTest(series=series), tempfile.TemporaryDirectory() as td:
                pol_dst = os.path.join(td, "policy.hujson")
                Path(pol_dst).write_text((EXAMPLES / "policy.example.hujson").read_text())
                cfg_txt = (EXAMPLES / cfg_name).read_text().replace("/etc/headscale/policy.hujson", pol_dst)
                cfg_path = os.path.join(td, "config.yaml")
                Path(cfg_path).write_text(cfg_txt)
                rc, d, err = hs_ctl(b, cfg_path, ["config-check", cfg_path])
                self.assertEqual(rc, 0, f"{series} config-check failed: {json.dumps(d)[:1500]}")
                self.assertTrue(d["ok"])
                self.assertEqual(d["errors"], [])
                self.assertIn("binary_preflight", d)
                self.assertTrue(d["binary_preflight"]["ok"])
                expected_mode = "configtest-isolated-tempdir" if series == "0.29" else "check-all-offline"
                self.assertEqual(d["binary_preflight"]["mode"], expected_mode)

        self.assertEqual(os.path.exists(prod_db), db_before, "preflight touched /var/lib/headscale/db.sqlite")
        self.assertEqual(os.path.exists(prod_nk), nk_before, "preflight touched prod Noise key path")

    def test_live_health_nodes_summary_and_key_redaction(self):
        good_pol = '{"grants": [{"src": ["tag:client"], "dst": ["tag:server"], "ip": ["tcp:443"]}], "tagOwners": {"tag:client": ["alice@"], "tag:server": ["alice@"]}, "groups": {"group:admins": ["admin1@"]}}\n'
        for series, b in (("0.29", B29), ("0.30", B30)):
            with self.subTest(series=series), tempfile.TemporaryDirectory() as td:
                pf = os.path.join(td, "policy.hujson")
                Path(pf).write_text(good_pol)
                cfg, port, _ = build_cfg(td, "live", series, pf)
                proc, ok = start_server(b, cfg, port)
                try:
                    self.assertTrue(ok, "server did not become healthy")
                    env = {"HS_HEALTH_URL": f"http://127.0.0.1:{port}/health"}
                    rc, h, _ = hs_ctl(b, cfg, ["health"], env)
                    self.assertEqual(rc, 0, h)
                    self.assertTrue(h["ok"])

                    rc, lp, _ = hs_ctl(b, cfg, ["live-policy-check", "--file", pf])
                    self.assertEqual(rc, 0, lp)
                    self.assertTrue(lp["matches_file"])

                    # Empty list handling (0.29 returns JSON null)
                    rc, ns0, _ = hs_ctl(b, cfg, ["nodes-summary"])
                    self.assertEqual(rc, 0, ns0)
                    self.assertEqual(ns0["total_nodes"], 0)

                    register_one_node(b, cfg, series)
                    rc, ns1, err = hs_ctl(b, cfg, ["nodes-summary"])
                    self.assertEqual(rc, 0, (ns1, err))
                    self.assertEqual(ns1["total_nodes"], 1)
                    self.assertEqual(ns1["untagged_nodes"], 1)
                    self.assertEqual(ns1["nodes"][0]["id"], "1")
                    self.assertEqual(ns1["schema_detected"], series)
                    # Key material & IPs stripped
                    for bad in ("machineKey", "machine_key", "nodeKey", "node_key", "discoKey", "disco_key", "addresses", "ip_addresses", "100.64.0."):
                        self.assertNotIn(bad, json.dumps(ns1), f"leaked {bad} in nodes-summary")
                finally:
                    stop_proc(proc)

    def test_live_policy_check_catches_allow_all_when_http_health_is_200(self):
        # policy.path: "" (empty) OR policy file {} -> BOTH 0.29 & 0.30 start /health 200 with NO policy (allow-all).
        # (A nonexistent policy.path file refuses startup exit 1 — tested separately below.)
        for series, b in (("0.29", B29), ("0.30", B30)):
            for case in ("empty_path", "curly_braces"):
                with self.subTest(series=series, case=case), tempfile.TemporaryDirectory() as td:
                    pf = os.path.join(td, "policy.hujson")
                    Path(pf).write_text("{}")
                    cfg, port, _ = build_cfg(td, "allowall", series, pf)
                    if case == "empty_path":
                        # Rewrite policy.path to "" in yaml text
                        txt = Path(cfg).read_text().replace(f'path: "{pf}"', 'path: ""')
                        Path(cfg).write_text(txt)
                    proc, ok = start_server(b, cfg, port)
                    try:
                        self.assertTrue(ok, f"{series} {case}: expected healthy server with empty/{{}} policy")
                        rc_h, h, _ = hs_ctl(b, cfg, ["health"], {"HS_HEALTH_URL": f"http://127.0.0.1:{port}/health"})
                        self.assertEqual(rc_h, 0)
                        self.assertTrue(h["ok"])
                        rc_lp, lp, _ = hs_ctl(b, cfg, ["live-policy-check"])
                        self.assertEqual(rc_lp, 1, f"{series} {case}: expected live-policy-check to FAIL on allow-all: {lp}")
                        self.assertFalse(lp.get("ok", True))
                        self.assertFalse(lp["loaded"])
                    finally:
                        stop_proc(proc)

    def test_nonexistent_policy_file_refuses_startup_exit_1(self):
        for series, b in (("0.29", B29), ("0.30", B30)):
            with self.subTest(series=series), tempfile.TemporaryDirectory() as td:
                missing = os.path.join(td, "missing-file.hujson")
                cfg, port, _ = build_cfg(td, "misspol", series, missing)
                proc = subprocess.Popen([b, "-c", cfg, "serve"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                out, err = proc.communicate(timeout=10)
                self.assertEqual(proc.returncode, 1, f"expected exit 1 on nonexistent policy.path, got {proc.returncode}")
                self.assertIn("no such file", (out + err))


    def test_policy_reload_semantics_029_applies_failed_tests_030_keeps_old(self):
        initial_pol = '{"grants": [{"src": ["tag:client"], "dst": ["tag:server"], "ip": ["tcp:443"]}], "tagOwners": {"tag:client": ["alice@"], "tag:server": ["alice@"]}}\n'
        # Symbolically valid policy (grant allows tcp:22, test expects accept tcp:22), but tag:client has ZERO live
        # nodes so server-side test resolution fails ("resolved to no IP addresses").
        failing_live_pol = '{"grants": [{"src": ["tag:client"], "dst": ["tag:server"], "ip": ["tcp:22"]}], "tagOwners": {"tag:client": ["alice@"], "tag:server": ["alice@"]}, "tests": [{"src": "tag:client", "accept": ["tag:server:22"]}]}\n'

        for series, b in (("0.29", B29), ("0.30", B30)):
            with self.subTest(series=series), tempfile.TemporaryDirectory() as td:
                pf = os.path.join(td, "policy.hujson")
                Path(pf).write_text(initial_pol)
                candidate = os.path.join(td, "candidate.hujson")
                Path(candidate).write_text(failing_live_pol)
                cfg, port, _ = build_cfg(td, "prel", series, pf)
                proc, ok = start_server(b, cfg, port)
                try:
                    self.assertTrue(ok)
                    # Candidate passes static lint (no footguns) and 0.30 offline symbolic check
                    rc_off, _, _ = hs_ctl(b, cfg, ["policy-lint", candidate])
                    self.assertEqual(rc_off, 0)

                    if series == "0.29":
                        # 0.29: `hs_ctl policy-check` (policy check --file via socket) catches live test failure non-mutatingly.
                        rc_pc, pc, _ = hs_ctl(b, cfg, ["policy-check", candidate])
                        self.assertEqual(rc_pc, 1, f"expected policy-check to fail live tests on 0.29: {pc}")
                        rc_lp, lp, _ = hs_ctl(b, cfg, ["live-policy-check", "--file", pf])
                        self.assertEqual(rc_lp, 0, f"policy check mutated policy! {lp}")

                        # Demonstrate why blind SIGHUP on 0.29 is dangerous: write candidate to live file & SIGHUP -> 0.29 APPLIES failing tests policy!
                        Path(pf).write_text(failing_live_pol)
                        os.kill(proc.pid, signal.SIGHUP)
                        time.sleep(1.0)
                        rc_after, after, _ = hs_ctl(b, cfg, ["live-policy-check"])
                        self.assertEqual(rc_after, 0)
                        self.assertEqual(after["live_grants_count"], 1)
                        # Confirm tcp:22 applied and 443 gone via raw policy get
                        _, raw_pg, _ = run_cli(b, cfg, ["policy", "get", "-o", "json"])
                        self.assertIn("tcp:22", raw_pg)
                        self.assertNotIn("tcp:443", raw_pg)

                        # Restore last-known-good policy file + SIGHUP recovers 0.29 cleanly:
                        Path(pf).write_text(initial_pol)
                        os.kill(proc.pid, signal.SIGHUP)
                        time.sleep(1.0)
                        rc_rec, rec, _ = hs_ctl(b, cfg, ["live-policy-check", "--file", pf])
                        self.assertEqual(rc_rec, 0, f"0.29 recovery reload failed: {rec}")
                        self.assertTrue(rec["matches_file"])
                    else:
                        # 0.30: hs_ctl policy-dry-run (policy set --dry-run) catches failure non-mutatingly.
                        rc_dry, dry, _ = hs_ctl(b, cfg, ["policy-dry-run", candidate])
                        self.assertEqual(rc_dry, 1, f"expected dry-run failure on 0.30: {dry}")
                        rc_lp, lp, _ = hs_ctl(b, cfg, ["live-policy-check", "--file", pf])
                        self.assertEqual(rc_lp, 0, lp)
                        self.assertTrue(lp["matches_file"])

                        # 0.30 policy reload also refuses bad policy and keeps old policy in force:
                        Path(pf).write_text(failing_live_pol)
                        rc_rel, out_r, err_r = run_cli(b, cfg, ["policy", "reload"])
                        self.assertEqual(rc_rel, 1)
                        self.assertIn("The old policy is still in use", out_r + err_r)
                        Path(pf).write_text(initial_pol)
                        # Restore file on disk so state matches initial policy
                        rc_rel2, out_r2, err_r2 = run_cli(b, cfg, ["policy", "reload"])
                        self.assertEqual(rc_rel2, 0, out_r2 + err_r2)
                        rc_lp2, lp2, _ = hs_ctl(b, cfg, ["live-policy-check", "--file", pf])
                        self.assertEqual(rc_lp2, 0, lp2)
                        self.assertTrue(lp2["matches_file"])
                finally:
                    stop_proc(proc)

    def test_online_backup_and_real_disaster_recovery_restore(self):
        good_pol = '{"grants": [{"src": ["tag:client"], "dst": ["tag:server"], "ip": ["tcp:443"]}], "tagOwners": {"tag:client": ["alice@"], "tag:server": ["alice@"]}, "groups": {"group:admins": ["admin1@"]}}\n'
        for series, b in (("0.29", B29), ("0.30", B30)):
            with self.subTest(series=series), tempfile.TemporaryDirectory() as td:
                pf = os.path.join(td, "policy.hujson")
                Path(pf).write_text(good_pol)
                cfg, port, _ = build_cfg(td, "src", series, pf)
                proc, ok = start_server(b, cfg, port)
                try:
                    self.assertTrue(ok)
                    register_one_node(b, cfg, series, name="durable-node")
                    src_db = os.path.join(td, "db-src.sqlite")
                    self.assertTrue(os.path.isfile(src_db), "expected sqlite DB at configured path")

                    backup_out = os.path.join(td, "backups")
                    r = subprocess.run([
                        "python3", str(SCRIPTS / "hs_backup.py"), "create",
                        "--db", src_db,
                        "--state-file", os.path.join(td, "noise-src.key"),
                        "--state-file", cfg,
                        "--state-file", pf,
                        "--out-dir", backup_out, "--label", "snap1",
                    ], capture_output=True, text=True, timeout=60)
                    self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                    create_res = json.loads(r.stdout)
                    bdir = create_res["bundle_dir"]

                    vrc = subprocess.run([
                        "python3", str(SCRIPTS / "hs_backup.py"), "verify",
                        "--bundle", bdir, "--source-db-to-avoid", src_db,
                    ], capture_output=True, text=True, timeout=60)
                    self.assertEqual(vrc.returncode, 0, vrc.stdout + vrc.stderr)

                    # Disaster recovery restore: build a NEW temp dir from backed-up db.sqlite and noise key,
                    # boot a fresh server against it, and confirm node state survived!
                    dr_dir = os.path.join(td, "dr-restore")
                    os.makedirs(dr_dir, mode=0o700)
                    import shutil
                    shutil.copyfile(os.path.join(bdir, "db.sqlite"), os.path.join(dr_dir, "restored.sqlite"))
                    shutil.copyfile(os.path.join(bdir, "noise-src.key"), os.path.join(dr_dir, "noise.key"))
                    dr_pol = os.path.join(dr_dir, "policy.hujson")
                    Path(dr_pol).write_text(good_pol)
                    dr_cfg, dr_port, _ = build_cfg(
                        td, "drsrv", series, dr_pol,
                        over={
                            "database": {"type": "sqlite", "sqlite": {"path": os.path.join(dr_dir, "restored.sqlite"), "write_ahead_log": True}},
                            "noise": {"private_key_path": os.path.join(dr_dir, "noise.key")},
                        },
                    )
                    dr_proc, dr_ok = start_server(b, dr_cfg, dr_port)
                    try:
                        self.assertTrue(dr_ok, "restored server failed to boot from backup DB!")
                        rc_ns, ns, _ = hs_ctl(b, dr_cfg, ["nodes-summary"])
                        self.assertEqual(rc_ns, 0, ns)
                        self.assertEqual(ns["total_nodes"], 1)
                        self.assertEqual(ns["names"], ["durable-node"])
                    finally:
                        stop_proc(dr_proc)
                finally:
                    stop_proc(proc)


    def test_deterministic_root_backup_and_probe_scripts_on_live_servers(self):
        import shutil
        for series, b in (("0.29", B29), ("0.30", B30)):
            with self.subTest(series=series), tempfile.TemporaryDirectory() as td:
                pol = os.path.join(td, "policy.hujson")
                Path(pol).write_text('{"grants": []}')
                cfg, port, _ = build_cfg(td, "probeint", series, pol)
                proc, ok = start_server(b, cfg, port)
                try:
                    self.assertTrue(ok)
                    register_one_node(b, cfg, series, name="probe-node")
                    bindir = os.path.join(td, "bin")
                    os.makedirs(bindir)
                    # Fake age CLI boundary stand-in (tests hs_root_backup.sh streaming integration without age installed)
                    Path(os.path.join(bindir, "age")).write_text(
                        "#!/usr/bin/env python3\nimport sys\na=sys.argv[1:]\n"
                        "open(a[a.index('-o')+1],'wb').write(sys.stdin.buffer.read())\n"
                    )
                    os.chmod(os.path.join(bindir, "age"), 0o755)
                    conf = os.path.join(td, "backup.conf")
                    Path(conf).write_text('HS_BACKUP_AGE_RECIPIENT="age1test"\n')
                    lay = os.path.join(td, "layout")
                    os.makedirs(os.path.join(lay, "state"))
                    os.makedirs(os.path.join(lay, "etc"))
                    os.symlink(os.path.join(td, "db-probeint.sqlite"), os.path.join(lay, "state/db.sqlite"))
                    os.symlink(os.path.join(td, "noise-probeint.key"), os.path.join(lay, "state/noise_private.key"))
                    os.symlink(cfg, os.path.join(lay, "etc/config.yaml"))
                    os.symlink(pol, os.path.join(lay, "etc/policy.hujson"))
                    export_dir = os.path.join(td, "export")
                    bdir = os.path.join(td, "backups")
                    env = dict(os.environ, PATH=bindir + os.pathsep + os.environ["PATH"],
                        HS_OPS_HOME=str(EXAMPLES.parent), HEADSCALE_BIN=b,
                        HS_BACKUP_CONF=conf, HS_BACKUP_STATE_DIR=os.path.join(lay, "state"),
                        HS_BACKUP_ETC_DIR=os.path.join(lay, "etc"), HS_BACKUP_OUT_DIR=bdir,
                        HS_BACKUP_EXPORT_DIR=export_dir)
                    rb = subprocess.run([str(SCRIPTS / "hs_root_backup.sh")], capture_output=True, text=True, env=env, timeout=60)
                    self.assertEqual(rb.returncode, 0, rb.stdout + rb.stderr)
                    inv = json.loads(Path(os.path.join(export_dir, "inventory.json")).read_text())
                    self.assertEqual(inv["nodes_summary"]["total_nodes"], 1)
                    self.assertNotIn("machineKey", json.dumps(inv["nodes_summary"]))
                    self.assertNotIn("machine_key", json.dumps(inv["nodes_summary"]))

                    probe_env = dict(os.environ, HS_OPS_HOME=str(EXAMPLES.parent), HEADSCALE_BIN=b,
                        HS_PROBE_CONFIG=cfg, HS_PROBE_STATE_DIR=os.path.join(lay, "state"),
                        HS_PROBE_BACKUP_DIR=bdir, HS_PROBE_EXPORT_DIR=export_dir,
                        HS_PROBE_SKIP_SYSTEMCTL="1", HS_PROBE_REQUIRE_BACKUP="1", HS_HEALTH_URL=f"http://127.0.0.1:{port}/health")
                    pr = subprocess.run([str(SCRIPTS / "hs_probe.sh")], capture_output=True, text=True, env=probe_env, timeout=40)
                    self.assertEqual(pr.returncode, 0, pr.stdout + pr.stderr)
                    probe = json.loads(pr.stdout)
                    self.assertEqual(probe["severity"], "ok")
                    self.assertTrue(probe["policy"]["matches_file"])
                    self.assertFalse(probe["backup"]["stale"])
                finally:
                    stop_proc(proc)


if __name__ == "__main__":
    unittest.main()
