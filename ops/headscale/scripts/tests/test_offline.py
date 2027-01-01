#!/usr/bin/env python3
"""Offline unit tests — no network, no real headscale binary required.

Run:
  python3 -m unittest discover -s ops/headscale/scripts/tests -p 'test_offline.py' -v
"""

from __future__ import annotations

import http.server
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
EXAMPLES = Path(__file__).resolve().parents[2] / "examples"
FIXTURES = Path(__file__).resolve().parent / "fixtures"
sys.path.insert(0, str(SCRIPTS))

from hujson_util import parse_hujson, strip_hujson  # noqa: E402
from yaml_subset import UnsupportedYamlError, parse_yaml  # noqa: E402
import hs_policy_lint as pl  # noqa: E402
import hs_config_lint as cl  # noqa: E402
import hs_nodes_summary as ns  # noqa: E402
import live_policy_summary as lps  # noqa: E402


def run_cmd(args, env=None, input_text=None):
    r = subprocess.run(args, capture_output=True, text=True, env=env, input=input_text, timeout=30)
    return r.returncode, r.stdout, r.stderr


class TestHujsonAndYaml(unittest.TestCase):
    def test_hujson_preserves_urls_and_comma_braces_inside_strings(self):
        src = '{ // comment\n "url": "https://example.com//a/*not-comment*/", "s": "x,}", /* block */ "grants": [],\n}'
        obj = parse_hujson(src)
        self.assertEqual(obj["url"], "https://example.com//a/*not-comment*/")
        self.assertEqual(obj["s"], "x,}")
        self.assertEqual(obj["grants"], [])

    def test_unterminated_comment_raises(self):
        with self.assertRaises(ValueError):
            strip_hujson("{ /* never closed ")

    def test_yaml_subset_parses_all_shipped_and_example_configs(self):
        for path in (
            FIXTURES / "shipped-config-example-0.29.yaml",
            FIXTURES / "shipped-config-example-0.30.yaml",
            EXAMPLES / "config.0.29.example.yaml",
            EXAMPLES / "config.0.30.example.yaml",
        ):
            cfg = parse_yaml(path.read_text())
            self.assertIsInstance(cfg, dict)
            self.assertIn("policy", cfg)
            self.assertIn("prefixes", cfg)
            self.assertIsInstance(cfg["dns"]["nameservers"].get("split", {}), dict)

    def test_yaml_subset_octal_and_unsupported_fail_closed(self):
        d = parse_yaml('a: "0770"\nb: 0770\nc: 1.1.1.1\nlist:\n  - a\n  - b\n')
        self.assertEqual(d["a"], "0770")
        self.assertEqual(d["b"], 504)
        self.assertEqual(d["list"], ["a", "b"])
        # Zero-indented sequence also supported
        d2 = parse_yaml("list:\n- x\n- y\nother: 1\n")
        self.assertEqual(d2["list"], ["x", "y"])
        self.assertEqual(d2["other"], 1)
        for bad in ("x: &anchor 1\n", "x: |\n  text\n", "list:\n  - k: v\n"):
            with self.assertRaises(UnsupportedYamlError):
                parse_yaml(bad)


class TestPolicyLint(unittest.TestCase):
    def test_good_example_clean_no_warnings(self):
        obj = parse_hujson((EXAMPLES / "policy.example.hujson").read_text())
        res = pl.lint_policy_obj(obj)
        self.assertEqual(res["errors"], [])
        self.assertEqual(res["warnings"], [])
        self.assertTrue(res["ok"])

    def test_allow_all_object_and_omitted_grants_both_blocked(self):
        for src in ('{}', '{"tagOwners": {}}'):
            res = pl.lint_policy_obj(parse_hujson(src))
            self.assertFalse(res["ok"])
            codes = {e["code"] for e in res["errors"]}
            self.assertIn("ALLOW_ALL_DEFAULT", codes)
        # Explicit opt-in for lab only
        ok_lab = pl.lint_policy_obj({}, allow_allow_all=True)
        self.assertTrue(ok_lab["ok"])
        # Explicit deny-all is allowed and flagged as explicit
        deny = pl.lint_policy_obj({"grants": []})
        self.assertTrue(deny["ok"])
        self.assertTrue(deny["stats"]["explicit_deny_all"])

    def test_footgun_codes_detected(self):
        obj = parse_hujson((EXAMPLES / "policy.bad-footguns.hujson").read_text())
        res = pl.lint_policy_obj(obj)
        codes = {e["code"] for e in res["errors"]}
        for expected in ("DANGER_ALL_IN_DST", "UNSUPPORTED_POSTURES", "UNSUPPORTED_IPSETS", "SSH_AUTOGROUP_MEMBER_DST", "TESTS_AUTOGROUP_MEMBER_SRC"):
            self.assertIn(expected, codes, f"missing {expected}")
        wcodes = {w["code"] for w in res["warnings"]}
        self.assertIn("SSH_ROOT_USER", wcodes)
        self.assertIn("SSH_BROAD_ACCEPT", wcodes)

    def test_cli_exit_codes(self):
        rc, out, _ = run_cmd(["python3", str(SCRIPTS / "hs_policy_lint.py"), str(EXAMPLES / "policy.example.hujson"), "--strict-warnings"])
        self.assertEqual(rc, 0, out)
        rc, out, _ = run_cmd(["python3", str(SCRIPTS / "hs_policy_lint.py"), str(EXAMPLES / "policy.bad-allow-all.hujson")])
        self.assertEqual(rc, 1)
        self.assertFalse(json.loads(out)["ok"])


class TestConfigLint(unittest.TestCase):
    def _cfg_text(self, target="0.29", **kw):
        pol = "/tmp/test-policy-unused.hujson"
        base = {
            "server_url": "https://hs.example.com",
            "listen_addr": "127.0.0.1:8080",
            "prefixes": {"v4": "100.64.0.0/10"},
            "policy": {"mode": "file", "path": pol},
            "dns": {"magic_dns": True, "base_domain": "tailnet.internal", "override_local_dns": False},
        }
        if target == "0.29":
            base["disable_check_updates"] = True
        else:
            base["check_updates"] = False
        base.update(kw)
        return base

    def _lint(self, cfg, target="0.29", raw_extra="", **flags):
        pol_p = None
        with tempfile.TemporaryDirectory() as td:
            pol_p = os.path.join(td, "policy.hujson")
            Path(pol_p).write_text('{"grants": []}')
            cfg = json.loads(json.dumps(cfg))
            if cfg.get("policy", {}).get("path") == "/tmp/test-policy-unused.hujson":
                cfg["policy"]["path"] = pol_p
            from yaml_subset import dump_yaml
            text = dump_yaml(cfg) + ("\n" + raw_extra if raw_extra else "")
            # Note: JSON is valid subset of YAML for our parser (all strings quoted).
            Path(os.path.join(td, "c.yaml")).write_text(text)
            return cl.lint_config_obj(parse_yaml(text), text, target, td, **flags)

    def test_valid_configs_pass_both_series(self):
        for t in ("0.29", "0.30"):
            res = self._lint(self._cfg_text(t), t)
            self.assertEqual(res["errors"], [], res)

    def test_policy_mode_and_path_allow_all_footguns(self):
        r = self._lint(self._cfg_text("0.29", policy={"mode": "bogus", "path": "/tmp/x"}))
        self.assertIn("POLICY_MODE_INVALID", {e["code"] for e in r["errors"]})
        r = self._lint(self._cfg_text("0.29", policy={"mode": "file", "path": ""}))
        self.assertIn("POLICY_PATH_EMPTY", {e["code"] for e in r["errors"]})
        r = self._lint(self._cfg_text("0.29", policy={"mode": "file", "path": "/nonexistent/never.hujson"}))
        self.assertIn("POLICY_FILE_MISSING", {e["code"] for e in r["errors"]})

    def test_expiry_unit_rules_allow_180d_reject_int180(self):
        # 180d is valid (empirically 0.30 expands to 4320h); bare 180 is fatal on 0.29 (silently no expiry) and 0.30.
        r_ok = self._lint(self._cfg_text("0.30", node={"expiry": "180d"}), "0.30")
        self.assertNotIn("NODE_EXPIRY_NO_UNIT_OR_INVALID", {e["code"] for e in r_ok["errors"]})
        r_bad = self._lint(self._cfg_text("0.29", node={"expiry": 180}), "0.29")
        self.assertIn("NODE_EXPIRY_NO_UNIT_OR_INVALID", {e["code"] for e in r_bad["errors"]})
        r_bad2 = self._lint(self._cfg_text("0.30", node={"expiry": "bogus-unit"}), "0.30")
        self.assertIn("NODE_EXPIRY_NO_UNIT_OR_INVALID", {e["code"] for e in r_bad2["errors"]})

    def test_unquoted_octal_detected_from_raw_yaml(self):
        raw = 'server_url: "https://hs.example.com"\nunix_socket_permission: 0770\n'
        # direct call with synthetic parse dict where value became 504
        res = cl.lint_config_obj(
            parse_yaml('server_url: "https://hs.example.com"\nunix_socket_permission: 0770\nlisten_addr: "127.0.0.1:8080"\nprefixes:\n  v4: 100.64.0.0/10\n'),
            raw, "0.30", "/tmp",
        )
        # /tmp/policy.hujson missing also errors, that's fine — check specific code present
        self.assertIn("UNQUOTED_OCTAL_PERMISSION", {e["code"] for e in res["errors"]})

    def test_030_removed_keys_and_prefix_rules(self):
        r = self._lint(self._cfg_text("0.30", disable_check_updates=True, grpc_listen_addr="127.0.0.1:50443", derp={"auto_update_enabled": True}), "0.30")
        codes = {e["code"] for e in r["errors"]}
        self.assertIn("REMOVED_KEY_030", codes)
        r_p = self._lint(self._cfg_text("0.30", prefixes={"v4": "100.115.92.0/24"}), "0.30")
        self.assertIn("PREFIX_V4_CHROMEOS_RESERVED", {e["code"] for e in r_p["errors"]})
        # Full CGNAT supernet is allowed despite containing reserved range (verified on real binary)
        r_full = self._lint(self._cfg_text("0.30", prefixes={"v4": "100.64.0.0/10"}), "0.30")
        self.assertNotIn("PREFIX_V4_CHROMEOS_RESERVED", {e["code"] for e in r_full["errors"]})
        # Omitted listen_addr on 0.30 is public default -> error
        cfg = self._cfg_text("0.30")
        del cfg["listen_addr"]
        r_l = self._lint(cfg, "0.30")
        self.assertIn("LISTEN_ADDR_PUBLIC_DEFAULT", {e["code"] for e in r_l["errors"]})

    def test_base_domain_rule_matches_empirical_server_url_containment(self):
        # server_url hs.example.com + base_domain example.com -> error; base_domain hs.example.com -> error;
        # base_domain sub.hs.example.com (child) -> allowed.
        for bd, bad in (("example.com", True), ("hs.example.com", True), ("sub.hs.example.com", False)):
            cfg = self._cfg_text("0.29", dns={"magic_dns": True, "base_domain": bd, "override_local_dns": False})
            res = self._lint(cfg, "0.29")
            has = "BASE_DOMAIN_SERVER_CONFLICT" in {e["code"] for e in res["errors"]}
            self.assertEqual(has, bad, f"base_domain={bd} expected conflict={bad}, got {res['errors']}")

    def test_dns_global_ns_required_when_override_true(self):
        cfg = self._cfg_text("0.29")
        cfg["dns"] = {"magic_dns": True, "base_domain": "tailnet.internal", "override_local_dns": True}
        res = self._lint(cfg, "0.29")
        self.assertIn("DNS_GLOBAL_NS_REQUIRED", {e["code"] for e in res["errors"]})


class TestNodesAndLivePolicySummary(unittest.TestCase):
    def test_029_null_and_key_redaction_and_seconds_expiry(self):
        self.assertEqual(ns.summarize_nodes(None)["total_nodes"], 0)
        sample = [{
            "id": 1, "name": "web-1", "given_name": "web-1",
            "ip_addresses": ["100.64.0.1"], "machine_key": "SECRET_MACHINE",
            "node_key": "SECRET_NODE", "disco_key": "SECRET_DISCO",
            "user": {"name": "alice"}, "expiry": {"seconds": 1814232826, "nanos": 0},
            # no "online" key -> offline (0.29 omits falsy)
        }, {
            "id": 2, "name": "srv-1", "tags": ["tag:server"], "ip_addresses": ["100.64.0.2"],
            "machine_key": "SECRET2", "expiry": None,
        }]
        out = ns.summarize_nodes(sample)
        text = json.dumps(out)
        for secret in ("SECRET_MACHINE", "SECRET_NODE", "SECRET_DISCO", "machine_key", "node_key", "ip_addresses"):
            self.assertNotIn(secret, text)
        self.assertNotIn("100.64.0.1", text)
        self.assertEqual(out["schema_detected"], "0.29")
        self.assertEqual(out["total_nodes"], 2)
        self.assertEqual(out["online_nodes"], 0)
        self.assertEqual(out["tagged_nodes"], 1)
        self.assertEqual(out["untagged_nodes"], 1)
        self.assertEqual(out["nodes_without_expiry"], 1)
        ids = {n["name"]: n["id"] for n in out["nodes"]}
        self.assertEqual(ids, {"web-1": "1", "srv-1": "2"})
        self.assertTrue(all(n["expiry"].endswith("Z") for n in out["nodes"] if n["has_expiry"]))

    def test_030_camelcase_string_ids_and_paged_envelope(self):
        raw = {"nodes": [{"id": "7", "name": "h", "hostname": "h", "connectedToControl": True, "owner": {"user": {"name": "bob"}, "tags": ["tag:a"]}, "addresses": ["100.64.0.9"], "machineKey": "X", "nodeKey": "Y", "discoKey": "Z", "expiry": "2027-01-01T00:00:00Z"}]}
        out = ns.summarize_nodes(raw)
        self.assertEqual(out["total_nodes"], 1)
        self.assertEqual(out["online_nodes"], 1)
        self.assertEqual(out["schema_detected"], "0.30")
        self.assertNotIn("machineKey", json.dumps(out))
        self.assertNotIn("100.64.0.9", json.dumps(out))

    def test_live_policy_shapes_distinguish_deny_all_from_allow_all(self):
        ok, pol = lps.extract_loaded_policy('{"grants": []}')
        self.assertTrue(ok)
        self.assertEqual(pol, {"grants": []})

        ok_null, _ = lps.extract_loaded_policy('null')
        self.assertFalse(ok_null)

        # 0.30 wrapper format with policy as JSON string
        w = json.dumps({"policy": '{"grants": []}\n', "mode": "file"})
        ok_w, pol_w = lps.extract_loaded_policy(w)
        self.assertTrue(ok_w)
        self.assertEqual(pol_w, {"grants": []})

        w_none = json.dumps({"policy": None, "mode": "file"})
        ok_n, _ = lps.extract_loaded_policy(w_none)
        self.assertFalse(ok_n)

        # Empty {} policy object is NOT explicit deny-all -> treated as non-explicit allow-all
        ok_empty, _ = lps.extract_loaded_policy('{}')
        self.assertFalse(ok_empty)


class TestBackupOffline(unittest.TestCase):
    def test_online_wal_backup_verify_and_tamper_detection(self):
        with tempfile.TemporaryDirectory() as td:
            db = os.path.join(td, "live.sqlite")
            key_file = os.path.join(td, "noise_private.key")
            Path(key_file).write_bytes(b"SUPER-SECRET-NOISE-KEY-BYTES-0123456789")
            os.chmod(key_file, 0o600)

            writer = sqlite3.connect(db, isolation_level=None)
            writer.execute("PRAGMA journal_mode=WAL")
            writer.execute("CREATE TABLE nodes (id INTEGER PRIMARY KEY, name TEXT)")
            writer.execute("INSERT INTO nodes (name) VALUES ('alpha'), ('beta')")
            # Keep writer transaction/commit state live; do NOT checkpoint manually.
            rc = subprocess.run([
                "python3", str(SCRIPTS / "hs_backup.py"), "create",
                "--db", db, "--state-file", key_file, "--state-file", f"{SCRIPTS.parent}/examples/config.0.29.example.yaml",
                "--out-dir", os.path.join(td, "backups"), "--label", "t1",
            ], capture_output=True, text=True)
            self.assertEqual(rc.returncode, 0, rc.stdout + rc.stderr)
            out = json.loads(rc.stdout)
            bdir = out["bundle_dir"]
            mtext = Path(os.path.join(bdir, "manifest.json")).read_text()
            self.assertNotIn("SUPER-SECRET-NOISE-KEY", mtext, "key content leaked into manifest")

            # Verify clean
            vrc, vout, _ = run_cmd(["python3", str(SCRIPTS / "hs_backup.py"), "verify", "--bundle", bdir, "--source-db-to-avoid", db])
            self.assertEqual(vrc, 0, vout)
            vd = json.loads(vout)
            self.assertTrue(vd["ok"])
            self.assertEqual(vd["checks"]["table_counts"].get("nodes"), 2)

            # Tamper copied state file -> SHA mismatch caught
            for fn in os.listdir(bdir):
                if fn.startswith("noise_private"):
                    Path(os.path.join(bdir, fn)).write_bytes(Path(os.path.join(bdir, fn)).read_bytes() + b"tamper")
            vrc2, vout2, _ = run_cmd(["python3", str(SCRIPTS / "hs_backup.py"), "verify", "--bundle", bdir])
            self.assertEqual(vrc2, 1)
            self.assertIn("SHA-256 mismatch", vout2)
            writer.close()


class TestProbeAndRootBackupScripts(unittest.TestCase):
    def _make_stub_ops(self, td, health_ok=True, policy_ok=True, policy_loaded=True):
        ops = os.path.join(td, "ops")
        os.makedirs(os.path.join(ops, "scripts"), exist_ok=True)
        stub = f"""#!/usr/bin/env bash
verb=""
for a in "$@"; do
  case "$a" in
    health|live-policy-check) verb="$a"; break ;;
  esac
done
if [ "$verb" = "health" ]; then
  echo '{{"ok": {"true" if health_ok else "false"}, "http_status": {200 if health_ok else 503}}}'
  [ {"0" if health_ok else "1"} -eq 0 ] || exit 1
elif [ "$verb" = "live-policy-check" ]; then
  echo '{{"ok": {"true" if policy_ok else "false"}, "loaded": {"true" if policy_loaded else "false"}}}'
  [ {"0" if policy_ok else "1"} -eq 0 ] || exit 1
fi
exit 0
"""
        sp = os.path.join(ops, "scripts/hs_ctl.sh")
        Path(sp).write_text(stub)
        os.chmod(sp, 0o755)
        # symlink hs_backup.py for root backup script
        os.symlink(str(SCRIPTS / "hs_backup.py"), os.path.join(ops, "scripts/hs_backup.py"))
        return ops

    def test_probe_severities_and_atomic_export(self):
        with tempfile.TemporaryDirectory() as td:
            state_dir = os.path.join(td, "state")
            os.makedirs(state_dir)
            Path(os.path.join(state_dir, "db.sqlite")).write_bytes(b"db")
            # fake real probe script uses OPS_HOME/scripts/hs_backup? No, probe uses yaml? Probe calls hs_ctl only + df + stat.
            for label, hok, pok, ploaded, bdir_files, expected_sev, expected_rc in [
                ("ok", True, True, True, None, "ok", 0),
                ("allowall", True, False, False, None, "critical", 1),
                ("health_down", False, True, True, None, "critical", 1),
            ]:
                ops = self._make_stub_ops(os.path.join(td, label + "_ops"), hok, pok, ploaded)
                # copy real hs_backup? probe doesn't use hs_backup, only hs_ctl.
                bdir = os.path.join(td, label + "_backups")
                os.makedirs(bdir, exist_ok=True)
                export = os.path.join(td, label + "_export")
                env = dict(os.environ,
                    HS_OPS_HOME=ops, HS_PROBE_CONFIG=os.path.join(td, "c.yaml"),
                    HS_PROBE_STATE_DIR=state_dir, HS_PROBE_BACKUP_DIR=bdir, HS_PROBE_EXPORT_DIR=export,
                    HS_PROBE_SKIP_SYSTEMCTL="1", HS_PROBE_REQUIRE_BACKUP="0")
                # Pass fake HS_HEALTH_URL not needed because stub hs_ctl ignores args.
                r = subprocess.run([str(SCRIPTS / "hs_probe.sh")], capture_output=True, text=True, env=env)
                self.assertEqual(r.returncode, expected_rc, r.stdout + r.stderr)
                self.assertTrue(os.path.isfile(os.path.join(export, "probe.json")))
                data = json.loads(Path(os.path.join(export, "probe.json")).read_text())
                self.assertEqual(data["severity"], expected_sev)
                if label == "allowall":
                    self.assertTrue(any("ALLOW-ALL" in s for s in data["critical_reasons"]))

    def test_root_backup_script_encrypted_export_and_no_secrets_in_inventory(self):
        with tempfile.TemporaryDirectory() as td:
            bindir = os.path.join(td, "bin")
            os.makedirs(bindir)
            age_fake = os.path.join(bindir, "age")
            Path(age_fake).write_text("""#!/usr/bin/env python3
import sys
a = sys.argv[1:]
if a and a[0] == "-r":
    open(a[a.index("-o")+1], "wb").write(sys.stdin.buffer.read()); sys.exit(0)
if a and a[0] == "-d":
    ident = a[a.index("-i")+1]
    if open(ident).read().strip() != "good-ident":
        sys.stderr.write("bad identity"); sys.exit(1)
    sys.stdout.buffer.write(open(a[-1], "rb").read()); sys.exit(0)
sys.exit(2)
""")
            os.chmod(age_fake, 0o755)
            ident_file = os.path.join(td, "age-ident.txt")
            Path(ident_file).write_text("good-ident\n")

            state_dir = os.path.join(td, "state")
            etc_dir = os.path.join(td, "etc")
            os.makedirs(state_dir); os.makedirs(etc_dir)
            db = os.path.join(state_dir, "db.sqlite")
            conn = sqlite3.connect(db)
            conn.execute("CREATE TABLE nodes (id INTEGER)"); conn.execute("INSERT INTO nodes VALUES (1)"); conn.commit(); conn.close()
            Path(os.path.join(state_dir, "noise_private.key")).write_bytes(b"TOP-SECRET-NOISE")
            Path(os.path.join(etc_dir, "config.yaml")).write_text('server_url: "https://hs.example.com"\npolicy:\n  mode: "file"\n  path: "' + etc_dir + '/policy.hujson"\n')
            Path(os.path.join(etc_dir, "policy.hujson")).write_text('{"grants": []}')
            conf = os.path.join(td, "backup.conf")
            Path(conf).write_text('HS_BACKUP_AGE_RECIPIENT="age1fake"\n')

            env = dict(os.environ,
                PATH=bindir + os.pathsep + os.environ["PATH"],
                HS_BACKUP_CONF=conf, HS_BACKUP_OUT_DIR=os.path.join(td, "backups"),
                HS_BACKUP_EXPORT_DIR=os.path.join(td, "export"), HS_BACKUP_STATE_DIR=state_dir,
                HS_BACKUP_ETC_DIR=etc_dir, HS_BACKUP_SKIP_LIVE_INVENTORY="1",
                HS_BACKUP_VERIFY_IDENTITY_FILE=ident_file, HS_OPS_HOME=str(SCRIPTS.parent))
            r = subprocess.run([str(SCRIPTS / "hs_root_backup.sh")], capture_output=True, text=True, env=env)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            out = json.loads(r.stdout)
            self.assertTrue(out["ok"])
            inv_txt = Path(os.path.join(td, "export/inventory.json")).read_text()
            self.assertNotIn("TOP-SECRET-NOISE", inv_txt)
            self.assertIn('"db_integrity_on_snapshot": "ok"', inv_txt)
            inv = json.loads(inv_txt)
            self.assertEqual(inv["verify"]["ok"], True)
            self.assertEqual(inv["nodes_summary"]["total_nodes"] if isinstance(inv["nodes_summary"], dict) and "total_nodes" in inv["nodes_summary"] else None, None)  # null when skipped


class TestEncryptedBackupAndTarSafety(unittest.TestCase):
    def test_age_pipeline_via_fake_age_binary_and_traversal_rejection(self):
        with tempfile.TemporaryDirectory() as td:
            bindir = os.path.join(td, "bin")
            os.makedirs(bindir)
            age_fake = os.path.join(bindir, "age")
            # Test plumbing stand-in for age CLI interface (-r RECIP -o OUT reading stdin; -d -i ID FILE writing stdout).
            Path(age_fake).write_text("""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
if args and args[0] == "-r":
    out = args[args.index("-o") + 1]
    with open(out, "wb") as f:
        f.write(sys.stdin.buffer.read())
    sys.exit(0)
if args and args[0] == "-d":
    ident = args[args.index("-i") + 1]
    src = args[-1]
    try:
        key = open(ident).read().strip()
    except OSError:
        sys.exit(1)
    if key != "test-key-material":
        sys.stderr.write("wrong identity")
        sys.exit(1)
    sys.stdout.buffer.write(open(src, "rb").read())
    sys.exit(0)
sys.exit(2)
""")
            os.chmod(age_fake, 0o755)

            db = os.path.join(td, "live.db")
            conn = sqlite3.connect(db)
            conn.execute("CREATE TABLE t (x TEXT)")
            conn.execute("INSERT INTO t VALUES ('one')")
            conn.commit()
            conn.close()
            keyf = os.path.join(td, "noise_private.key")
            Path(keyf).write_bytes(b"private-key-bytes-secret")
            os.chmod(keyf, 0o600)

            env = dict(os.environ, PATH=bindir + os.pathsep + os.environ.get("PATH", ""))
            rc = subprocess.run([
                "python3", str(SCRIPTS / "hs_backup.py"), "create",
                "--db", db, "--state-file", keyf, "--out-dir", os.path.join(td, "out"),
                "--label", "enc1", "--age-recipient", "age1testrecipient",
            ], capture_output=True, text=True, env=env, timeout=30)
            self.assertEqual(rc.returncode, 0, rc.stdout + rc.stderr)
            res = json.loads(rc.stdout)
            self.assertTrue(res["encrypted"])
            self.assertTrue(os.path.isfile(res["archive"]))
            # No leftover staging directories
            leftovers = [d for d in os.listdir(os.path.join(td, "out")) if d.startswith(".hs-backup-stage-")]
            self.assertEqual(leftovers, [])
            # Plaintext key bytes must not appear unencrypted in our fake age ciphertext beyond tar framing — verify manifest doesn't hold them
            mtxt = Path(res["manifest_file"]).read_text()
            self.assertNotIn("private-key-bytes-secret", mtxt)

            ident_ok = os.path.join(td, "ident_ok.txt")
            Path(ident_ok).write_text("test-key-material\n")
            ident_bad = os.path.join(td, "ident_bad.txt")
            Path(ident_bad).write_text("wrong\n")

            rc_ok = subprocess.run([
                "python3", str(SCRIPTS / "hs_backup.py"), "verify",
                "--archive", res["archive"], "--identity-file", ident_ok,
            ], capture_output=True, text=True, env=env, timeout=30)
            self.assertEqual(rc_ok.returncode, 0, rc_ok.stdout + rc_ok.stderr)
            self.assertTrue(json.loads(rc_ok.stdout)["ok"])

            rc_bad = subprocess.run([
                "python3", str(SCRIPTS / "hs_backup.py"), "verify",
                "--archive", res["archive"], "--identity-file", ident_bad,
            ], capture_output=True, text=True, env=env, timeout=30)
            self.assertNotEqual(rc_bad.returncode, 0)

            # Direct tar traversal / symlink rejection tests on _safe_extract
            import io, tarfile
            sys.path.insert(0, str(SCRIPTS))
            import hs_backup as hb
            for evil_name in ("../evil.txt", "/abs/evil.txt", "./../evil2"):
                bio = io.BytesIO()
                with tarfile.open(fileobj=bio, mode="w") as tf:
                    data = b"evil"
                    info = tarfile.TarInfo(evil_name)
                    info.size = len(data)
                    tf.addfile(info, io.BytesIO(data))
                bio.seek(0)
                with tempfile.TemporaryDirectory() as dest:
                    with self.assertRaises(ValueError):
                        hb._safe_extract(bio, dest)
            # Symlink member rejected
            bio = io.BytesIO()
            with tarfile.open(fileobj=bio, mode="w") as tf:
                info = tarfile.TarInfo("link")
                info.type = tarfile.SYMTYPE
                info.linkname = "/etc/passwd"
                tf.addfile(info)
            bio.seek(0)
            with tempfile.TemporaryDirectory() as dest:
                with self.assertRaises(ValueError):
                    hb._safe_extract(bio, dest)


class TestApprovalGateOffline(unittest.TestCase):
    def test_sign_verify_binding_and_replay(self):
        with tempfile.TemporaryDirectory() as td:
            priv = os.path.join(td, "human.pem")
            pub = os.path.join(td, "human-pub.pem")
            subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519", "-out", priv], check=True, capture_output=True)
            subprocess.run(["openssl", "pkey", "-in", priv, "-pubout", "-out", pub], check=True, capture_output=True)
            pk_sha = subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "pubkey-fingerprint", pub], check=True, capture_output=True, text=True).stdout.strip()
            host_sha = subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "fingerprint-host"], check=True, capture_output=True, text=True).stdout.strip()

            bin_file = os.path.join(td, "headscale-new")
            Path(bin_file).write_bytes(b"fake binary payload v1")
            bin_sha = subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "hash-file", bin_file], check=True, capture_output=True, text=True).stdout.strip()
            bak_file = os.path.join(td, "backup-manifest.json")
            Path(bak_file).write_text('{"label": "pre-upgrade"}')
            bak_sha = subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "hash-file", bak_file], check=True, capture_output=True, text=True).stdout.strip()

            now = datetime.now(timezone.utc)
            manifest = {
                "schema_version": "hs-ops-change/v1",
                "operation": "upgrade",
                "target_version": "v0.29.10",
                "binary_sha256": bin_sha,
                "backup_manifest_sha256": bak_sha,
                "run_id": os.urandom(12).hex(),
                "host_id_sha256": host_sha,
                "issued_at": (now - timedelta(minutes=1)).isoformat().replace("+00:00", "Z"),
                "expires_at": (now + timedelta(minutes=15)).isoformat().replace("+00:00", "Z"),
            }
            mp = os.path.join(td, "manifest.json")
            Path(mp).write_text(json.dumps(manifest, indent=2))
            sig = os.path.join(td, "sig.bin")
            ledger = os.path.join(td, "ledger.jsonl")
            r_sign = subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "sign", mp, "--private-key", priv, "--out", sig], capture_output=True, text=True)
            self.assertEqual(r_sign.returncode, 0, r_sign.stdout + r_sign.stderr)

            base_v = [
                "python3", str(SCRIPTS / "approval_gate.py"), "verify",
                "--manifest", mp, "--signature", sig, "--pubkey", pub, "--pubkey-sha256", pk_sha,
                "--binary-file", bin_file, "--backup-manifest-file", bak_file,
                "--ledger", ledger, "--no-strict-perms",
            ]
            rc1, out1, _ = run_cmd(base_v + ["--mark-consumed"])
            self.assertEqual(rc1, 0, out1)
            self.assertTrue(json.loads(out1)["approved"])
            # Second consume with same run_id -> replay rejected
            rc2, out2, _ = run_cmd(base_v + ["--mark-consumed"])
            self.assertEqual(rc2, 1)
            self.assertIn("REPLAY_REJECTED", json.loads(out2)["reasons"][0] if "REPLAY_REJECTED" in json.loads(out2)["reasons"][0] else json.dumps(json.loads(out2)["reasons"]))

            # Tamper binary -> rejected even with unconsumed fresh run_id and valid signature
            Path(bin_file).write_bytes(Path(bin_file).read_bytes() + b"tamper")
            manifest["run_id"] = os.urandom(12).hex()
            Path(mp).write_text(json.dumps(manifest))
            subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "sign", mp, "--private-key", priv, "--out", sig], check=True, capture_output=True)
            rc3, out3, _ = run_cmd(base_v)
            self.assertEqual(rc3, 1)
            self.assertIn("BINARY_SHA256_MISMATCH with staged --binary-file", json.loads(out3)["reasons"])

            # Expired approval rejected
            manifest["run_id"] = os.urandom(12).hex()
            manifest["expires_at"] = (now - timedelta(minutes=1)).isoformat().replace("+00:00", "Z")
            Path(mp).write_text(json.dumps(manifest))
            subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "sign", mp, "--private-key", priv, "--out", sig], check=True, capture_output=True)
            rc4, out4, _ = run_cmd(base_v)
            self.assertEqual(rc4, 1)
            self.assertIn("APPROVAL_EXPIRED", json.loads(out4)["reasons"])

            # Strict perms refuses non-root owned pubkey (running tests as non-root)
            rc5, out5, _ = run_cmd([x for x in base_v if x != "--no-strict-perms"])
            self.assertEqual(rc5, 1)


class TestHsCtlWithMockBinary(unittest.TestCase):
    def _make_fake(self, td):
        # Python mock headscale recording argv to FAKE_ARGV_LOG and serving version/nodes/policy/check
        log_path = os.path.join(td, "argv.log")
        fake = os.path.join(td, "fake-headscale")
        script = f"""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open({log_path!r}, "a") as f:
    f.write(json.dumps(args) + "\\n")
mode = os.environ.get("FAKE_MODE", "029")
if args[:2] == ["version", "-o"]:
    print(json.dumps({{"version": "v0.29.9"}} if mode == "029" else {{"Version": "v0.30.0-beta.1"}}))
    sys.exit(0)
if "check" in args and "all" in args:
    print("ok    config")
    sys.exit(0)
if args[:2] == ["configtest", "-c"] or ("configtest" in args):
    # record DB path if present
    sys.exit(0)
if "nodes" in args and "list" in args:
    print(json.dumps([] if mode == "030" else None))
    sys.exit(0)
if "policy" in args and "get" in args:
    if mode == "030":
        print(json.dumps({{"policy": "{{\\"grants\\": []}}", "mode": "file"}}))
    else:
        print('{{"grants": []}}')
    sys.exit(0)
if "policy" in args and "check" in args:
    print("Policy is valid")
    sys.exit(0)
sys.stderr.write("unhandled mock args: " + " ".join(args))
sys.exit(1)
"""
        Path(fake).write_text(script)
        os.chmod(fake, 0o755)
        return fake, log_path

    def test_hs_ctl_never_uses_help_and_maps_versions(self):
        with tempfile.TemporaryDirectory() as td:
            fake, log_path = self._make_fake(td)
            pol = os.path.join(td, "p.hujson")
            Path(pol).write_text('{"grants": []}')
            for mode, series in (("029", "0.29"), ("030", "0.30")):
                env = dict(os.environ, HEADSCALE_BIN=fake, HEADSCALE_CONFIG=os.path.join(td, "c.yaml"), FAKE_MODE=mode)
                rc, out, err = run_cmd([str(SCRIPTS / "hs_ctl.sh"), "series"], env=env)
                self.assertEqual(out.strip(), series, out + err)

                rc, out, _ = run_cmd([str(SCRIPTS / "hs_ctl.sh"), "policy-check", pol], env=env)
                self.assertEqual(rc, 0, out)
                rc, out, _ = run_cmd([str(SCRIPTS / "hs_ctl.sh"), "live-policy-check", "--file", pol], env=env)
                self.assertEqual(rc, 0, out)
                self.assertTrue(json.loads(out)["matches_file"])
                rc, out, _ = run_cmd([str(SCRIPTS / "hs_ctl.sh"), "nodes-summary"], env=env)
                self.assertEqual(rc, 0, out)
                self.assertEqual(json.loads(out)["total_nodes"], 0)

            calls = [json.loads(l) for l in Path(log_path).read_text().splitlines()]
            flat = " ".join(a for c in calls for a in c)
            self.assertNotIn("help", [a for c in calls for a in c], "hs_ctl must never call `headscale help` (removed in 0.30)")
            # 0.29 policy-check uses `policy check --file`, 0.30 uses `check policy <file>` without --file
            has29 = any("policy" in c and "check" in c and "--file" in c for c in calls)
            has30 = any(c[:2] == ["check", "policy"] for c in calls)
            self.assertTrue(has29, calls)
            self.assertTrue(has30, calls)

    def test_policy_dry_run_fails_closed_on_029(self):
        with tempfile.TemporaryDirectory() as td:
            fake, _ = self._make_fake(td)
            pol = os.path.join(td, "p.hujson")
            Path(pol).write_text('{"grants": []}')
            env = dict(os.environ, HEADSCALE_BIN=fake, FAKE_MODE="029")
            rc, out, _ = run_cmd([str(SCRIPTS / "hs_ctl.sh"), "policy-dry-run", pol], env=env)
            self.assertEqual(rc, 1)
            self.assertFalse(json.loads(out)["ok"])

    def test_health_verb_uses_http_health_endpoint(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == "/health":
                    body = b'{"status":"pass"}\n'
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()
            def log_message(self, *a):
                pass

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            with tempfile.TemporaryDirectory() as td:
                fake, _ = self._make_fake(td)
                env = dict(os.environ, HEADSCALE_BIN=fake, HS_SERVER_SERIES="0.30", HS_HEALTH_URL=f"http://127.0.0.1:{srv.server_port}/health")
                rc, out, _ = run_cmd([str(SCRIPTS / "hs_ctl.sh"), "health"], env=env)
                self.assertEqual(rc, 0, out)
                self.assertTrue(json.loads(out)["ok"])
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
