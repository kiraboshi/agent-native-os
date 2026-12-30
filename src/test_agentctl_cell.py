"""Tests for the cell subsystem (src/agentctl_cell.py, spec/cell.md).

Covers the isolation-boundary argv, loopback-only netns hygiene check, the
hash chain, allocation plan, and the lifecycle verbs through the real CLI
(create / audit verify / mirror / quota / evidence / snapshot / clone /
comms snapshot / fleet).
"""

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AGENTCTL = ROOT / "src" / "agentctl.py"


def load_cell():
    spec = importlib.util.spec_from_file_location(
        "agentctl_cell_under_test", ROOT / "src" / "agentctl_cell.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def load_agentctl():
    spec = importlib.util.spec_from_file_location(
        "agentctl_under_test2", ROOT / "src" / "agentctl.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _hermetic_env() -> dict:
    """Subprocess env isolated from a host gateway config file.

    The controller reads ~/.config/agent-native-os/llmproxy-gateway.json;
    tests must not pick up the host's shared-gateway setting.
    """
    env = dict(os.environ)
    env.pop("AGENTCTL_LLMPROXY_URL", None)
    env.pop("AGENTCTL_LLMPROXY_STATE", None)
    env["AGENTCTL_LLMPROXY_CONFIG"] = "/nonexistent/agentctl-test-gateway.json"
    return env


def run_cli(root: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, str(AGENTCTL), "--root", str(root),
                           *args], capture_output=True, text=True, timeout=120,
                          env=_hermetic_env())


class IsolationArgvTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ac = load_agentctl()
        cls.cell = load_cell()
        cls.tmp = Path(tempfile.mkdtemp(prefix="celltest-"))
        cls.ac.configure_host(root_arg=str(cls.tmp), host_id=None)
        cls.cell.G = {**cls.ac.__dict__, "_CHECKOUT": ROOT}
        (cls.tmp / "cells" / "c-00000001").mkdir(parents=True)
        cls.cell_obj = {
            "id": "c-00000001", "tier": "same-uid", "uid": os.geteuid(),
            "gid": os.getegid(),
            "network": {"policy": "loopback-only"},
        }

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_setpriv_clears_all_caps(self):
        a = self.cell._setpriv_args(20005, 20005)
        joined = " ".join(a)
        for flag in ("--reuid=20005", "--regid=20005", "--clear-groups",
                     "--no-new-privs", "--inh-caps=-all", "--ambient-caps=-all",
                     "--bounding-set=-all"):
            self.assertIn(flag, joined)

    def test_bwrap_args_namespaces_and_masks(self):
        a = self.cell._bwrap_isolation_args(self.cell_obj)
        self.assertIn("--unshare-net", a)
        self.assertIn("--unshare-pid", a)
        self.assertIn("--tmpfs", a)
        joined = " ".join(a)
        self.assertIn("--tmpfs /home", joined)
        self.assertIn("--tmpfs /root", joined)
        self.assertIn("--tmpfs /tmp", joined)
        self.assertIn("--ro-bind / /", joined)
        self.assertIn("--bind " + str(self.cell._cell_dir("c-00000001")),
                      joined)
        self.assertNotIn("--die-with-parent", a)

    def test_wrap_tier1_vs_tier2(self):
        wrapped = self.cell._wrap_cell_argv(self.cell_obj, ["prosody"])
        self.assertEqual(wrapped[-2:], ["--", "prosody"])
        self.assertNotIn("setpriv", wrapped)
        t2 = {**self.cell_obj, "tier": "service-account", "uid": 20005,
              "gid": 20005}
        wrapped2 = self.cell._wrap_cell_argv(t2, ["prosody"])
        self.assertIn("setpriv", wrapped2)
        self.assertEqual(wrapped2[-2:], ["--", "prosody"])
        # the bwrap separator comes before the inner setpriv drop
        sep = wrapped2.index("--")
        self.assertIn("setpriv", wrapped2[sep:])

    def test_egress_netns_joins_provisioned_netns(self):
        # A cell whose allowlist was applied by root provisioning joins the
        # named netns cell-<id> instead of bwrap's private --unshare-net.
        ns = self.tmp / "netns"
        ns.mkdir(exist_ok=True)
        cell = {**self.cell_obj, "network": {
            "policy": "loopback-only",
            "egress": ["1.1.1.1 tcp 443"],
            "egress_state": "applied"}}
        real = self.cell._cell_netns_path
        self.cell._cell_netns_path = lambda c: ns / ("cell-" + c["id"])
        try:
            (ns / "cell-c-00000001").write_text("")
            self.assertTrue(self.cell._egress_netns_ready(cell))
            a = self.cell._bwrap_isolation_args(cell)
            self.assertNotIn("--unshare-net", a)
            wrapped = self.cell._wrap_cell_argv(cell, ["prosody"])
            # non-root controller enters the root-owned netns via sudo -n
            names = [Path(x).name for x in wrapped[:4]]
            self.assertIn("nsenter", names)
            self.assertIn(f"--net={ns}/cell-c-00000001", wrapped)
            # not ready: no entries, not applied, or no netns file
            for bad in ({**cell, "network": {"policy": "loopback-only"}},
                        {**cell, "network": {**cell["network"],
                                             "egress_state": "degraded-no-egress"}},
                        {**cell, "network": {**cell["network"],
                                             "egress_state": None}}):
                self.assertFalse(self.cell._egress_netns_ready(bad))
            (ns / "cell-c-00000001").unlink()
            self.assertFalse(self.cell._egress_netns_ready(cell))
            self.assertIn("--unshare-net",
                          self.cell._bwrap_isolation_args(cell))
        finally:
            self.cell._cell_netns_path = real

    def test_policy_none_disables_isolation(self):
        c = {**self.cell_obj, "network": {"policy": "none"}}
        self.assertEqual(self.cell._wrap_cell_argv(c, ["x"]), ["x"])

    def test_isolation_record_honest(self):
        rec = self.cell._isolation_record(self.cell_obj)
        self.assertTrue(rec["net_ns"])
        # seccomp is now applied when bwrap + the BPF helper are available
        self.assertEqual(rec["seccomp"], self.cell._seccomp_supported())
        self.assertFalse(rec["cgroup"])
        self.assertFalse(rec["setpriv"])

    def test_netns_loopback_only_check(self):
        proc = self.tmp / "proc"
        proc.mkdir()
        (proc / "dev").write_text(
            "Inter-|   Receive                                                "
            "|  Transmit\n face |bytes packets errs drop fifo frame compressed "
            "multicast|bytes packets errs drop fifo colls carrier compressed\n"
            "    lo: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n")
        (proc / "route").write_text("Iface\tDestination\tGateway \tFlags\n")
        ok, why = self.cell_netns_check(proc)
        self.assertTrue(ok, why)
        (proc / "dev").write_text(
            "Inter-|   Receive\n face |bytes\n"
            "    lo: 0\n  eth0: 0\n")
        ok, why = self.cell._netns_is_loopback_only(proc)
        self.assertFalse(ok)
        self.assertIn("eth0", why)
        (proc / "dev").write_text(
            "Inter-|   Receive\n face |bytes\n    lo: 0\n")
        (proc / "route").write_text(
            "Iface\tDestination\tGateway\neth0\t00000000\t0100A8C0\n")
        ok, why = self.cell._netns_is_loopback_only(proc)
        self.assertFalse(ok)
        self.assertIn("route", why)

    def cell_netns_check(self, proc):
        return self.cell._netns_is_loopback_only(proc)


class UidAllocationTests(unittest.TestCase):
    def setUp(self):
        self.ac = load_agentctl()
        self.cell = load_cell()
        self.tmp = Path(tempfile.mkdtemp(prefix="uidtest-"))
        self.ac.configure_host(root_arg=str(self.tmp), host_id=None)
        self.cell.G = {**self.ac.__dict__, "_CHECKOUT": ROOT}

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_plan_skips_used_uids(self):
        # a uid claimed by another cell must not be re-planned
        p = self.cell._plan_for_index(1, {20001})
        self.assertNotEqual(p["uid"], 20001)
        self.assertGreaterEqual(p["uid"], 20000)
        self.assertLessEqual(p["uid"], 29999)

    def test_uid_free_checks_system(self):
        # agentos-<uid> session accounts share the 20000 range; the
        # allocator must skip a uid that exists on the system.
        import pwd
        try:
            existing = pwd.getpwuid(20000).pw_uid
        except KeyError:
            self.skipTest("no 20000 account on this host")
        self.assertFalse(self.cell._cell_uid_free(existing, set()))


class ChainTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ac = load_agentctl()
        cls.cell = load_cell()
        cls.tmp = Path(tempfile.mkdtemp(prefix="cellchain-"))
        cls.ac.configure_host(root_arg=str(cls.tmp), host_id=None)
        cls.cell.G = {**cls.ac.__dict__, "_CHECKOUT": ROOT}

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_append_and_verify(self):
        chain = self.tmp / "chain.jsonl"
        self.cell._chain_append(chain, {"cell_id": "c-1", "action": "a",
                                        "detail": {}})
        self.cell._chain_append(chain, {"cell_id": "c-1", "action": "b",
                                        "detail": {}})
        v = self.cell.verify_chain(chain)
        self.assertTrue(v["ok"], v)
        self.assertEqual(v["records"], 2)
        self.assertEqual(len(v["last_hash"]), 64)
        self.assertTrue(all(c in "0123456789abcdef" for c in v["last_hash"]))

    def test_tamper_detected(self):
        chain = self.tmp / "tamper.jsonl"
        self.cell._chain_append(chain, {"cell_id": "c-1", "action": "a",
                                        "detail": {}})
        self.cell._chain_append(chain, {"cell_id": "c-1", "action": "b",
                                        "detail": {}})
        lines = chain.read_text().splitlines()
        rec = json.loads(lines[0])
        rec["action"] = "evil"
        lines[0] = json.dumps(rec, sort_keys=True)
        chain.write_text("\n".join(lines) + "\n")
        v = self.cell.verify_chain(chain)
        self.assertFalse(v["ok"])
        self.assertEqual(v["first_bad_seq"], 1)

    def test_missing_chain(self):
        v = self.cell.verify_chain(self.tmp / "nope.jsonl")
        self.assertFalse(v["ok"])
        self.assertIn("does not exist", v["reason"])


class CliLifecycleTests(unittest.TestCase):
    """Drive the real CLI against a scratch state root."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="cellcli-"))
        (self.root / "cells").mkdir()

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def _create(self, spec_text: str | None = None) -> str:
        args = ["cell", "create"]
        if spec_text is not None:
            sp = self.root / "cell.toml"
            sp.write_text(spec_text)
            args += ["--spec", str(sp)]
        r = run_cli(self.root, *args)
        self.assertEqual(r.returncode, 0, r.stderr)
        cid = json.loads(r.stdout)["id"]
        self.assertTrue(cid.startswith("c-"))
        return cid

    def _json(self, r):
        return json.loads(r.stdout)

    def test_create_list_show_status(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "list")
        self.assertEqual(len(self._json(r)["cells"]), 1)
        r = run_cli(self.root, "cell", "show", cid)
        cell = self._json(r)
        self.assertEqual(cell["id"], cid)
        self.assertEqual(cell["xmpp"]["domain"], f"{cid}.cells.local")
        r = run_cli(self.root, "cell", "status", cid)
        self.assertEqual(self._json(r)["state"], "created")

    def test_spec_validation_rejects_bad_tier(self):
        sp = self.root / "bad.toml"
        sp.write_text('version = 1\n[account]\ntier = "nope"\n')
        r = run_cli(self.root, "cell", "create", "--spec", str(sp))
        self.assertNotEqual(r.returncode if hasattr(r, "returncode") else
                            r.returncode, 0)
        self.assertIn("spec_invalid", r.stderr)

    def test_allocation_ranges_and_cap(self):
        # two cells get distinct index/ports/uid
        c1 = self._create()
        c2 = self._create()
        a = self._json(run_cli(self.root, "cell", "show", c1))
        b = self._json(run_cli(self.root, "cell", "show", c2))
        self.assertNotEqual(a["index"], b["index"])
        self.assertNotEqual(a["port_base"], b["port_base"])
        self.assertTrue(19300 <= a["port_base"] < 29300)
        self.assertEqual(a["ports"]["quota"], a["port_base"] + 31)

    def test_audit_verify_and_mirror(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "audit", "verify", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self._json(r)["ok"])
        r = run_cli(self.root, "cell", "mirror", "status", cid)
        self.assertEqual(self._json(r)["integrity"], "best-effort")

    def test_quota_show_reset(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "quota", "show", cid)
        self.assertEqual(self._json(r)["port"] % 100, 31)
        r = run_cli(self.root, "cell", "quota", "reset", cid)
        self.assertTrue(self._json(r)["reset"])
        self.assertTrue((self.root / "cells" / cid / "budget" /
                         "quota.json").exists())

    def test_evidence_collect_and_chain_grows(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "evidence", "collect", cid)
        self.assertEqual(r.returncode, 0, r.stderr)
        out = self._json(r)
        rep = Path(out["report"])
        self.assertTrue(rep.exists())
        report = json.loads(rep.read_text())
        self.assertEqual(report["cell"], cid)
        self.assertTrue(report["artifacts"])
        # report is chained: the audit chain now has cell.evidence.collect
        chain = (self.root / "cells" / cid / "audit" / "cell.jsonl").read_text()
        self.assertIn("cell.evidence.collect", chain)

    def test_snapshot_and_clone(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "snapshot", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        snap = self._json(r)
        self.assertTrue(Path(snap["path"], "snapshot.json").exists())
        r = run_cli(self.root, "cell", "clone", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        new = self._json(r)["cell"]
        self.assertNotEqual(new, cid)
        new_cell = self._json(run_cli(self.root, "cell", "show", new))
        self.assertEqual(new_cell["cloned_from"], cid)
        self.assertEqual(new_cell["xmpp"]["domain"], f"{new}.cells.local")
        chain = (self.root / "cells" / new / "audit" / "cell.jsonl").read_text()
        self.assertIn("cell.cloned_from", chain)
        # genesis only: the clone chain starts fresh
        self.assertEqual(len(chain.splitlines()), 1)

    def test_comms_snapshot(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "comms", "snapshot", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(Path(self._json(r)["snapshot"]).exists())

    def test_fleet_status(self):
        self._create()
        self._create()
        r = run_cli(self.root, "cell", "fleet", "status")
        self.assertEqual(self._json(r)["count"], 2)

    def test_destroy_confirms_and_keeps_evidence(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "destroy", cid)
        self.assertEqual(r.returncode, 2)
        r = run_cli(self.root, "cell", "destroy", cid, "--confirm", cid)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse((self.root / "cells" / cid).exists())
        # audit chain archived
        arch = self.root / "runtime" / "audit" / "archive"
        self.assertTrue(any(arch.glob(f"cell-{cid}-*")))

    def test_gc_dry_run(self):
        cid = self._create()
        cellp = self.root / "cells" / cid / "cell.json"
        cell = json.loads(cellp.read_text())
        cell["lifecycle"]["expires_at"] = "2000-01-01T00:00:00+0000"
        cellp.write_text(json.dumps(cell))
        r = run_cli(self.root, "cell", "gc")
        out = self._json(r)
        self.assertTrue(out["dry_run"])
        self.assertEqual(out["reap"][0]["reason"], "ttl_expired")
        self.assertTrue((self.root / "cells" / cid).exists())

    def test_needs_root_provision(self):
        # service-account create without root → NEEDS_ROOT (exit 3)
        spec = ('version = 1\n[account]\ntier = "service-account"\n')
        sp = self.root / "sa.toml"
        sp.write_text(spec)
        r = run_cli(self.root, "cell", "create", "--spec", str(sp))
        if os.geteuid() != 0:
            self.assertEqual(r.returncode, 3, r.stderr)
            self.assertIn("NEEDS_ROOT", r.stderr)


@unittest.skipUnless(shutil.which("bwrap") and shutil.which("prosody"),
                     "needs bwrap and prosody")
class IsolatedCommsTests(unittest.TestCase):
    """Start the real cell comms inside the sandbox and verify the services
    live in the cell's own loopback-only netns."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="cellcomms-"))
        (self.root / "cells").mkdir()

    def tearDown(self):
        for p in (self.root / "cells").glob("*/cell.json"):
            cid = p.parent.name
            run_cli(self.root, "cell", "comms", "stop", cid)
        shutil.rmtree(self.root, ignore_errors=True)

    def test_comms_start_status_stop_isolated(self):
        lp = load_cell()._llmproxy_bin()
        if not (lp and Path(lp[0]).exists()):
            self.skipTest("llmproxy binary not built (nix build .#llmproxy)")
        r = run_cli(self.root, "cell", "create")
        self.assertEqual(r.returncode, 0, r.stderr)
        cid = json.loads(r.stdout)["id"]
        r = run_cli(self.root, "cell", "comms", "start", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        started = json.loads(r.stdout)["started"]
        self.assertEqual(started["prosody"]["c2s_port"], 5222)
        self.assertIn("supervisor_pid", started)
        # status probes inside the cell netns (via the supervisor)
        r = run_cli(self.root, "cell", "comms", "status", cid)
        st = json.loads(r.stdout)
        self.assertTrue(st["isolated"])
        self.assertTrue(st["prosody"]["open"], st)
        # the cell's prosody runs inside its own netns: the supervisor's
        # process tree is a bwrap sandbox (own netns), not a host listener.
        sup_pid = int(started["supervisor_pid"])
        cmdline = Path(f"/proc/{sup_pid}/cmdline").read_bytes().split(b"\0")
        self.assertIn(b"bwrap", cmdline[0])
        self.assertIn(b"--unshare-net", cmdline)
        # the cell's own loopback-only netns is verified by the supervisor
        # probe (status open) while no non-lo interface exists in it.
        self.assertTrue(st["prosody"]["open"])
        # cell.json records the applied isolation honestly
        cell = json.loads((self.root / "cells" / cid / "cell.json").read_text())
        iso = cell["isolation"]
        self.assertTrue(iso["net_ns"] and iso["mount_ns"] and iso["pid_ns"])
        self.assertIn("/home", iso["masked"])
        self.assertEqual(iso["seccomp"], load_cell()._seccomp_supported())
        # the quota proxy joins the same cell sandbox/netns and is reachable
        # from inside the cell (review finding: proxy must be in the cell netns)
        r = run_cli(self.root, "cell", "quota", "proxy", "start", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        q = json.loads(r.stdout)
        self.assertTrue(q["proxy"].get("started"), q)
        self.assertTrue(q["proxy"].get("in_cell_netns"), q)
        r = run_cli(self.root, "cell", "quota", "show", cid)
        show = json.loads(r.stdout)
        self.assertTrue(show.get("proxy_health", {}).get("ok"), show)
        r = run_cli(self.root, "cell", "comms", "stop", cid)
        self.assertEqual(r.returncode, 0, r.stderr)
        r = run_cli(self.root, "cell", "comms", "status", cid)
        self.assertFalse(json.loads(r.stdout)["prosody"]["open"])


def _host_port_open(port: int) -> bool:
    import socket
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            return True
    except OSError:
        return False


class BudgetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ac = load_agentctl()
        cls.cell = load_cell()
        cls.tmp = Path(tempfile.mkdtemp(prefix="cellbudget-"))
        cls.ac.configure_host(root_arg=str(cls.tmp), host_id=None)
        cls.cell.G = {**cls.ac.__dict__, "_CHECKOUT": ROOT}

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_sessions_sum_within_cell_cap(self):
        cell = {"cgroup": {"memory_max": "8G"}}
        self.assertTrue(self.cell._session_budget_check(cell, 2)["ok"])
        self.assertTrue(self.cell._session_budget_check(cell, 1)["ok"])

    def test_budget_exceeded(self):
        cell = {"cgroup": {"memory_max": "8G"}}
        r = self.cell._session_budget_check(cell, 3)
        self.assertFalse(r["ok"])
        self.assertEqual(r["reason"], "budget_exceeded")


class MirrorTests(CliLifecycleTests):
    def test_parent_mirror_chain_grows_and_verifies(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "mirror", "status", cid)
        out = self._json(r)
        self.assertTrue(out["parent_mirror"]["ok"])
        self.assertGreaterEqual(out["parent_mirror"]["records"], 1)
        self.assertTrue((self.root / "cells" / cid / "mirror" / "spool").is_dir())

    def test_tampered_cell_chain_quarantines(self):
        cid = self._create()
        chain = self.root / "cells" / cid / "audit" / "cell.jsonl"
        lines = chain.read_text().splitlines()
        rec = json.loads(lines[0])
        rec["detail"] = {"tampered": True}
        lines[0] = json.dumps(rec, sort_keys=True)
        chain.write_text("\n".join(lines) + "\n")
        r = run_cli(self.root, "cell", "audit", "verify", cid)
        self.assertEqual(r.returncode, 1)
        out = self._json(r)
        self.assertFalse(out["ok"])
        cell = self._json(run_cli(self.root, "cell", "show", cid))
        self.assertEqual(cell["status"], "QUARANTINED")
        st = self._json(run_cli(self.root, "cell", "status", cid))
        self.assertEqual(st["state"], "QUARANTINED")


class ReviewFixTests(CliLifecycleTests):
    def test_provisioned_status_can_start_comms(self):
        cid = self._create()
        # simulate a successful provision step (status provisioned)
        cellp = self.root / "cells" / cid / "cell.json"
        cell = json.loads(cellp.read_text())
        cell["status"] = "provisioned"
        cellp.write_text(json.dumps(cell))
        r = run_cli(self.root, "cell", "comms", "start", cid)
        # either starts (ok) or reports comms_failed for missing binary; must
        # NOT be rejected as bad_state
        if r.returncode != 0:
            self.assertNotIn("bad_state", r.stderr + r.stdout)
            self.assertNotIn("cannot start comms", r.stderr + r.stdout)
        else:
            run_cli(self.root, "cell", "comms", "stop", cid)

    def test_clone_applies_target_spec(self):
        cid = self._create()
        sp = self.root / "clone.toml"
        sp.write_text('version = 1\n[resources]\nmemory_max = "4G"\n'
                      'pids_max = 1024\n[dsh]\ntokens_per_hour = 1234\n'
                      '[lifecycle]\nttl = "2h"\nlease = "10m"\n')
        r = run_cli(self.root, "cell", "clone", cid, "--to", str(sp))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        new = self._json(r)["cell"]
        c = self._json(run_cli(self.root, "cell", "show", new))
        self.assertEqual(c["cgroup"]["memory_max"], "4G")
        self.assertEqual(c["cgroup"]["pids_max"], 1024)
        self.assertEqual(c["quota"]["tokens_per_hour"], 1234)
        self.assertEqual(c["lifecycle"]["ttl"], "2h")
        self.assertEqual(c["lifecycle"]["lease"], "10m")

    def test_supervisor_add_carries_env(self):
        # unit-level: _supervisor_ctl sends env in the add request
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="cellctl-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            (tmp / "cells" / "c-00000002").mkdir(parents=True)
            cell = {"id": "c-00000002", "tier": "same-uid",
                    "network": {"policy": "loopback-only"}}
            cdir = c._cell_dir("c-00000002")
            # no supervisor running: request should time out, but the request
            # file written must include the env
            import threading, time
            t = threading.Thread(target=lambda: c._supervisor_ctl(
                cell, "add", "dsh", ["true"], env={"DSH_HOME": "/x"},
                timeout=1.0))
            t.start()
            t.join()
            adddir = cdir / "run" / "control" / "add"
            files = list(adddir.glob("*.json"))
            self.assertTrue(files)
            payload = json.loads(files[0].read_text())
            self.assertEqual(payload["env"]["DSH_HOME"], "/x")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


class BootstrapTests(CliLifecycleTests):
    def test_bootstrap_register_fleet_and_ttl(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "bootstrap", "--only", "register", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        fleet = json.loads((self.root / "runtime" / "cells" / "fleet.json").read_text())
        self.assertIn(cid, fleet["cells"])
        c = self._json(run_cli(self.root, "cell", "show", cid))
        self.assertIsNotNone(c["lifecycle"]["expires_at"])
        chain = (self.root / "cells" / cid / "audit" if False else
                 self.root / "cells" / cid / "audit" / "cell.jsonl").read_text()
        self.assertIn("cell.bootstrap_ok", chain)
        self.assertIn("cell.bootstrap_step", chain)


class UnprivilegedGapTests(CliLifecycleTests):
    def test_fleet_status_has_health(self):
        self._create()
        r = run_cli(self.root, "cell", "fleet", "status")
        out = self._json(r)
        self.assertEqual(out["count"], 1)
        self.assertIn("health", out["cells"][0])
        self.assertIn("mirror_lag", out["cells"][0]["health"])

    def test_comms_audit_clean_cell(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "comms", "audit", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self._json(r)
        self.assertEqual(out["count"], 0)

    def test_comms_audit_detects_token_shaped_string(self):
        cid = self._create()
        bdata = self.root / "cells" / cid / "comms" / "msgboard" / "board-data"
        bdata.mkdir(parents=True, exist_ok=True)
        (bdata / "blob.txt").write_text("leaked: fbt_0123456789abcdef."
                                        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        r = run_cli(self.root, "cell", "comms", "audit", cid)
        out = self._json(r)
        self.assertGreaterEqual(out["count"], 1)
        chain = (self.root / "cells" / cid / "comms" / "audit" /
                 "comms.jsonl").read_text()
        self.assertIn("comms.token_leak", chain)

    def test_mirror_lag_throttles_snapshot(self):
        cid = self._create()
        spool = self.root / "cells" / cid / "mirror" / "spool"
        spool.mkdir(parents=True, exist_ok=True)
        for i in range(10001):
            (spool / f"{i}.json").write_text("{}")
        r = run_cli(self.root, "cell", "snapshot", cid)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("mirror_lag", r.stderr)
        chain = (self.root / "cells" / cid / "audit" / "cell.jsonl").read_text()
        self.assertIn("mirror.lag", chain)

    def test_bootstrap_skip_online_wait_flag(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "bootstrap", "--only", "register",
                    "--skip-online-wait", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class Tier2RootCodeTests(unittest.TestCase):
    """Unit checks for the root-side code paths (no root needed to test the
    code shape; the live behaviour is verified on the test VM)."""

    def test_seccomp_program_shape(self):
        sys.path.insert(0, str(ROOT / "src"))
        import cell_seccomp
        b = cell_seccomp.build_program()
        self.assertGreater(len(b), 0)
        self.assertEqual(len(b) % 8, 0)
        # includes a kill on arch mismatch and an allow at the end
        # final instruction: ret SECCOMP_RET_ALLOW (code 0x06, k 0x7fff0000)
        self.assertEqual(b[-8:], b"\x06\x00\x00\x00\x00\x00\xff\x7f")

    def test_isolation_record_reports_seccomp_field(self):
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="celliso-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            cell = {"id": "c-00000009", "tier": "same-uid",
                    "network": {"policy": "loopback-only"}}
            rec = c._isolation_record(cell)
            self.assertIn("seccomp", rec)
            self.assertIsInstance(rec["seccomp"], bool)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_pid_tree_includes_self(self):
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="cellpt-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            self.assertIn(os.getpid(), c._pid_tree(os.getpid()))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_cell_cgroup_dir_resolution(self):
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="cellcg-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            cell = {"id": "c-0000000a",
                    "cgroup": {"path": "agentctl-cells.slice/cell-c-0000000a.slice"}}
            # no such dir on this host: returns None rather than a bogus path
            d = c._cell_cgroup_dir(cell)
            self.assertTrue(d is None or d.is_dir())
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


class RemainingGapTests(CliLifecycleTests):
    def test_hidepid_pre_exec_for_tier2(self):
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="cellhp-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            cell = {"id": "c-0000000b", "tier": "service-account",
                    "network": {"policy": "loopback-only"},
                    "uid": 20000, "gid": 20000}
            argv = c._wrap_cell_argv(cell, ["prosody"])
            self.assertTrue(any("hidepid=2" in x for x in argv))
            self.assertIn("setpriv", argv)
            rec = c._isolation_record(cell)
            self.assertEqual(rec["hidepid"], "2")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_clone_rotates_msgboard_and_bridge_credentials(self):
        cid = self._create()
        cdir = self.root / "cells" / cid
        (cdir / "comms" / "msgboard" / "board-data").mkdir(parents=True, exist_ok=True)
        (cdir / "comms" / "msgboard" / "board-data" / "operator.token").write_text("old")
        (cdir / "comms" / "msgboard" / "agent-tokens.json").write_text("{}")
        (cdir / "comms" / "bridge.key").write_text("oldkey")
        r = run_cli(self.root, "cell", "clone", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        new = self._json(r)["cell"]
        ndir = self.root / "cells" / new
        self.assertFalse((ndir / "comms" / "msgboard" / "board-data").exists())
        self.assertFalse((ndir / "comms" / "msgboard" / "agent-tokens.json").exists())
        self.assertFalse((ndir / "comms" / "bridge.key").exists())

    def test_bridge_envelope_verify(self):
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="cellbr-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            (tmp / "cells" / "c-0000000c").mkdir(parents=True)
            key = c._bridge_key("c-0000000c")
            import json as _j, hashlib as _h, hmac as _hm
            body = {"cell_id": "c-0000000c", "seq": 1, "hash": "h",
                    "kind": "k", "payload": {}, "ts": "t"}
            blob = _j.dumps(body, sort_keys=True, separators=(",", ":")).encode()
            env = {**body, "sig": _hm.new(key, blob, _h.sha256).hexdigest()}
            self.assertTrue(c.bridge_envelope_verify(env, key))
            env["payload"] = {"tampered": True}
            self.assertFalse(c.bridge_envelope_verify(env, key))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_shared_vhost_mode_renders_include(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "comms", "start", "--xmpp",
                    "shared-vhost", cid)
        # may fail at msgboard/accounts in this env, but the mode must be set
        cell = self._json(run_cli(self.root, "cell", "show", cid))
        self.assertEqual(cell["xmpp"]["mode"], "shared-vhost")
        inc = (self.root / "runtime" / "xmpp-shared" / "vhosts" /
               f"{cid}.cfg.lua")
        self.assertTrue(inc.exists())
        run_cli(self.root, "cell", "comms", "stop", cid)


class StillOpenGapTests(CliLifecycleTests):
    def test_bridge_spool_and_heartbeat_envelope(self):
        ac = load_agentctl(); c = load_cell()
        tmp = Path(tempfile.mkdtemp(prefix="cellbh-"))
        try:
            ac.configure_host(root_arg=str(tmp), host_id=None)
            c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
            (tmp / "cells" / "c-0000000d").mkdir(parents=True)
            key = c._bridge_key("c-0000000d")
            import sys as _sys
            _sys.path.insert(0, str(ROOT / "src"))
            import cell_bridge as b
            hb = b._heartbeat("c-0000000d", key)
            self.assertEqual(hb["kind"], "bridge.heartbeat")
            self.assertTrue(c.bridge_envelope_verify(hb, key))
            env = b._envelope("c-0000000d", {"seq": 3, "hash": "h",
                                             "action": "x", "detail": {},
                                             "ts": "t"}, key)
            self.assertTrue(c.bridge_envelope_verify(env, key))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_shared_vhost_host_config_generator(self):
        cid = self._create()
        cellp = self.root / "cells" / cid / "cell.json"
        cell = json.loads(cellp.read_text())
        cell.setdefault("xmpp", {})["mode"] = "shared-vhost"
        cellp.write_text(json.dumps(cell))
        r = run_cli(self.root, "cell", "comms", "shared-vhost", "render", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self._json(r)
        self.assertIn(cid, out["cells"])
        cfg = (self.root / "runtime" / "xmpp-shared" / "prosody.cfg.lua")
        cfg2 = self.root / "runtime" / "xmpp-shared" / "prosody.cfg.lua"
        self.assertTrue(cfg2.exists())
        text = cfg2.read_text()
        self.assertIn("Include", text)
        self.assertIn(f"{cid}.cfg.lua", text)

    def test_audit_rotates_operator_token_via_cli(self):
        # operator token must stay fbt_-shaped after rotation (not random text)
        cid = self._create()
        bdata = self.root / "cells" / cid / "comms" / "msgboard" / "board-data"
        bdata.mkdir(parents=True, exist_ok=True)
        (bdata / "operator.token").write_text("fbt_0123456789abcdef." + "A" * 40)
        (bdata / "leak.txt").write_text("fbt_0123456789abcdef." + "B" * 40)
        r = run_cli(self.root, "cell", "comms", "audit", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        # no msgboard running here, so rotation cannot happen; the audit must
        # still record the leak and not write a bogus operator token
        self.assertIn("comms.token_leak",
                      (self.root / "cells" / cid / "comms" / "audit" /
                       "comms.jsonl").read_text())
        self.assertEqual((bdata / "operator.token").read_text(),
                         "fbt_0123456789abcdef." + "A" * 40)


def _prosody_enc(dom: str) -> str:
    return "".join(ch if (ch.isalnum() or ch == "_") else f"%{ord(ch):02x}"
                   for ch in dom)


class FinalGapTests(CliLifecycleTests):
    def test_shared_vhost_accounting(self):
        cid = self._create()
        cellp = self.root / "cells" / cid / "cell.json"
        cell = json.loads(cellp.read_text())
        cell.setdefault("xmpp", {})["mode"] = "shared-vhost"
        cellp.write_text(json.dumps(cell))
        d = (self.root / "runtime" / "xmpp-shared" / "data" /
             _prosody_enc(cell["xmpp"]["domain"]))
        (d / "accounts").mkdir(parents=True, exist_ok=True)
        (d / "accounts" / "a.dat").write_text("{}")
        (d / "mam.dat").write_bytes(b"x" * 500)
        r = run_cli(self.root, "cell", "comms", "shared-vhost", "status")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self._json(r)
        self.assertEqual(out["accounting"][0]["accounts"], 1)
        self.assertGreater(out["accounting"][0]["bytes"], 0)
        c = self._json(run_cli(self.root, "cell", "show", cid))
        self.assertEqual(c["xmpp"]["shared_accounting"]["accounts"], 1)

    def test_shared_vhost_check_reports_prosody(self):
        r = run_cli(self.root, "cell", "comms", "shared-vhost", "check")
        out = self._json(r)
        self.assertIn("missing", out)
        self.assertIn("config", out)

    def test_bridge_status_without_data(self):
        r = run_cli(self.root, "cell", "bridge", "status")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self._json(r)
        self.assertIn("cells", out)


class SharedVhostBudgetTests(CliLifecycleTests):
    def _shared_cell(self, accounts_max=2, bytes_max=100000):
        cid = self._create()
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c.setdefault("xmpp", {})["mode"] = "shared-vhost"
        c["xmpp"]["shared_accounts_max"] = accounts_max
        c["xmpp"]["shared_bytes_max"] = bytes_max
        p.write_text(json.dumps(c, indent=2))
        return cid

    def _ddir(self, cid):
        c = json.loads((self.root / "cells" / cid / "cell.json").read_text())
        return (self.root / "runtime" / "xmpp-shared" / "data" /
                _prosody_enc(c["xmpp"]["domain"]))

    def test_shared_budget_exceeded_refuses_start(self):
        cid = self._shared_cell(accounts_max=2)
        d = self._ddir(cid)
        (d / "accounts").mkdir(parents=True, exist_ok=True)
        for i in range(5):
            (d / "accounts" / f"u{i}.dat").write_text("{}")
        r = run_cli(self.root, "cell", "comms", "start", cid)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("budget_exceeded", r.stdout + r.stderr)
        chain = (self.root / "cells" / cid / "audit" / "cell.jsonl").read_text()
        self.assertIn("budget_exceeded", chain)

    def test_shared_budget_ok_allows_start(self):
        cid = self._shared_cell(accounts_max=50)
        r = run_cli(self.root, "cell", "comms", "shared-vhost", "status")
        out = self._json(r)
        self.assertTrue(out["budgets"][0]["ok"])

    def test_status_degraded_when_shared_budget_over(self):
        cid = self._shared_cell(accounts_max=1)
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c["status"] = "active"
        p.write_text(json.dumps(c))
        d = self._ddir(cid)
        (d / "accounts").mkdir(parents=True, exist_ok=True)
        (d / "accounts" / "a.dat").write_text("{}")
        (d / "accounts" / "b.dat").write_text("{}")
        st = self._json(run_cli(self.root, "cell", "status", cid))
        self.assertEqual(st["state"], "DEGRADED")
        self.assertFalse(st["health"]["shared_budget"]["ok"])


class SharedVhostQuotaModuleTests(CliLifecycleTests):
    def test_quota_module_lua_parses(self):
        mod = ROOT / "spec" / "prosody-modules" / "mod_cell_quota.lua"
        self.assertTrue(mod.exists())
        if shutil.which("luac"):
            r = subprocess.run(["luac", "-p", str(mod)],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)

    def test_shared_vhost_config_has_quota_options_and_plugin_path(self):
        cid = self._create()
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c.setdefault("xmpp", {})["mode"] = "shared-vhost"
        c["xmpp"]["shared_accounts_max"] = 7
        c["xmpp"]["shared_bytes_max"] = 12345
        p.write_text(json.dumps(c, indent=2))
        r = run_cli(self.root, "cell", "comms", "shared-vhost", "render")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        host = (self.root / "runtime" / "xmpp-shared" /
                "prosody.cfg.lua").read_text()
        self.assertIn("plugin_paths", host)
        inc = (self.root / "runtime" / "xmpp-shared" / "vhosts" /
               f"{cid}.cfg.lua").read_text()
        self.assertIn("cell_quota", inc)
        self.assertIn("cell_quota_accounts_max = 7", inc)
        self.assertIn("cell_quota_bytes_max = 12345", inc)
        self.assertIn("cell_quota_data_dir", inc)

    def test_quota_module_enforces_account_quota_in_prosody(self):
        if not shutil.which("prosody"):
            self.skipTest("prosody not installed")
        import socket, time, subprocess as sp
        tmp = Path(tempfile.mkdtemp(prefix="cellqm-"))
        try:
            (tmp / "data" / "c1").mkdir(parents=True)
            cfg = tmp / "prosody.cfg.lua"
            cfg.write_text(
                f'daemonize = false\npidfile = "{tmp}/prosody.pid"\n'
                f'data_path = "{tmp}/data"\ninterfaces = {{ "127.0.0.1" }}\n'
                f'c2s_ports = {{ 15299 }}\ns2s_ports = {{}}\n'
                f'http_ports = {{}}\nallow_unencrypted_plain_auth = true\n'
                f'c2s_require_encryption = false\n'
                f'modules_enabled = {{ "roster", "saslauth", "mam", '
                f'"offline", "register" }}\n'
                f'modules_disabled = {{ "s2s" }}\n'
                f'plugin_paths = {{ "{ROOT / "spec" / "prosody-modules"}" }}\n'
                f'log = {{ info = "{tmp}/prosody.log" }}\n'
                f'VirtualHost "c1.test"\n'
                f'  data_path = "{tmp}/data/c1"\n'
                f'  modules_enabled = {{ "roster", "saslauth", "mam", '
                f'"offline", "register", "cell_quota" }}\n'
                f'  allow_registration = true\n'
                f'  cell_quota_accounts_max = 1\n'
                f'  cell_quota_bytes_max = 1000000\n'
                f'  cell_quota_data_dir = "{tmp}/data/c1"\n')
            p = sp.Popen(["prosody", "--config", str(cfg), "-F"],
                         stdout=open(tmp / "out.log", "w"),
                         stderr=sp.STDOUT)
            try:
                time.sleep(3)

                def register(user):
                    s = socket.create_connection(("127.0.0.1", 15299),
                                                 timeout=5)
                    s.sendall(b'<stream:stream to="c1.test" '
                              b'xmlns="jabber:client" '
                              b'xmlns:stream="http://etherx.jabber.org/streams" '
                              b'version="1.0">')
                    time.sleep(0.4)
                    s.recv(65536)
                    s.sendall(
                        f'<iq type="set" id="r1"><query '
                        f'xmlns="jabber:iq:register"><username>{user}'
                        f'</username><password>pw</password></query></iq>'
                        .encode())
                    time.sleep(0.4)
                    d = s.recv(65536).decode("utf-8", "ignore")
                    s.close()
                    return d

                self.assertNotIn("error", register("a1"))
                self.assertIn("policy-violation", register("a2"))
            finally:
                p.terminate()
                try:
                    p.wait(timeout=5)
                except Exception:
                    p.kill()
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


class SharedVhostHostConfigTests(CliLifecycleTests):
    def test_shared_host_config_uses_include_and_run_as_root(self):
        cid = self._create()
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c.setdefault("xmpp", {})["mode"] = "shared-vhost"
        p.write_text(json.dumps(c, indent=2))
        run_cli(self.root, "cell", "comms", "shared-vhost", "render")
        host = (self.root / "runtime" / "xmpp-shared" /
                "prosody.cfg.lua").read_text()
        self.assertIn('Include "', host)
        self.assertNotIn("dofile", host)
        self.assertIn("run_as_root = true", host)

    def test_shared_accounting_uses_prosody_encoded_domain_dir(self):
        cid = self._create()
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c.setdefault("xmpp", {})["mode"] = "shared-vhost"
        dom = c["xmpp"]["domain"]
        p.write_text(json.dumps(c, indent=2))
        enc = "".join(ch if (ch.isalnum() or ch == "_") else f"%{ord(ch):02x}"
                      for ch in dom)
        ddir = self.root / "runtime" / "xmpp-shared" / "data" / enc
        (ddir / "accounts").mkdir(parents=True, exist_ok=True)
        (ddir / "accounts" / "u1.dat").write_text("{}")
        (ddir / "mam.dat").write_bytes(b"x" * 200)
        r = run_cli(self.root, "cell", "comms", "shared-vhost", "status")
        out = self._json(r)
        self.assertEqual(out["accounting"][0]["accounts"], 1)
        self.assertGreater(out["accounting"][0]["bytes"], 0)
        inc = (self.root / "runtime" / "xmpp-shared" / "vhosts" /
               f"{cid}.cfg.lua").read_text()
        self.assertIn("cell_quota_data_dir", inc)
        self.assertIn(enc, inc)

    def test_quota_module_has_periodic_timer(self):
        mod = (ROOT / "spec" / "prosody-modules" /
               "mod_cell_quota.lua").read_text()
        self.assertIn("add_timer", mod)
        self.assertIn("cell_quota_check_interval", mod)
        self.assertIn("refresh_bytes", mod)


class CellDoctorAndRegisterTests(CliLifecycleTests):
    def test_doctor_reports_dependencies(self):
        r = run_cli(self.root, "cell", "doctor")
        out = self._json(r)
        names = {c["name"] for c in out["checks"]}
        self.assertIn("prosody", names)
        self.assertIn("bwrap", names)
        self.assertIn("seccomp", names)
        self.assertIn("shared-vhost-quota-module", names)
        for c in out["checks"]:
            self.assertIn("ok", c)
            self.assertIn("required", c)

    def test_shared_vhost_register_enforces_account_budget(self):
        cid = self._create()
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c.setdefault("xmpp", {})["mode"] = "shared-vhost"
        c["xmpp"]["shared_accounts_max"] = 1
        p.write_text(json.dumps(c, indent=2))
        run_cli(self.root, "cell", "comms", "shared-vhost", "render")
        r1 = run_cli(self.root, "cell", "comms", "register", cid, "--name", "u1")
        self.assertEqual(r1.returncode, 0, r1.stdout + r1.stderr)
        r2 = run_cli(self.root, "cell", "comms", "register", cid, "--name", "u2")
        self.assertNotEqual(r2.returncode, 0)
        self.assertIn("budget_exceeded", r2.stdout + r2.stderr)
        chain = (self.root / "cells" / cid / "audit" / "cell.jsonl").read_text()
        self.assertIn("budget_exceeded", chain)


if __name__ == "__main__":
    unittest.main()


# --- VM-backed shared-vhost tests -------------------------------------------

def _vm_dir() -> Path | None:
    """Locate the QEMU test VM harness (shared host resource)."""
    cand = os.environ.get("AGENTOS_TEST_VM_DIR")
    p = Path(cand) if cand else Path("/home/kirakira/vms/agent-native-os")
    if (p / "ssh.sh").is_file():
        return p
    return None


def _vm_ssh(vm: Path, *args: str, timeout: int = 180):
    """Run a command in the VM as the kirakira user (passwordless sudo)."""
    return subprocess.run([str(vm / "ssh.sh"), "kirakira@127.0.0.1", *args],
                          capture_output=True, text=True, timeout=timeout)


def _vm_reachable(vm: Path) -> bool:
    try:
        r = _vm_ssh(vm, "echo alive", timeout=20)
    except Exception:
        return False
    return r.returncode == 0 and "alive" in r.stdout


def _vm_sync_repo(vm: Path) -> None:
    """Copy this worktree's code into the VM's /opt/agent-native-os."""
    tar = subprocess.run(
        ["tar", "czf", "-", "--exclude=.git", "--exclude=.tmp",
         "--exclude=.agents", "--exclude=cells", "--exclude=runtime",
         "--exclude=evidence", "src", "scripts", "spec", "dsh", "bin", "docs"],
        cwd=str(ROOT), capture_output=True, timeout=120)
    if tar.returncode != 0:
        raise RuntimeError(f"tar failed: {tar.stderr.decode()[-200:]}")
    dest = ("rm -rf /tmp/sync && mkdir -p /tmp/sync && tar xzf - -C /tmp/sync"
            " && sudo -n cp -a /tmp/sync/. /opt/agent-native-os/ && "
            "sudo -n chmod -R a+rX /opt/agent-native-os/src "
            "/opt/agent-native-os/scripts /opt/agent-native-os/spec "
            "/opt/agent-native-os/dsh")
    r = subprocess.run([str(vm / "ssh.sh"), "kirakira@127.0.0.1", dest],
                       input=tar.stdout, capture_output=True, timeout=300)
    if r.returncode != 0:
        raise RuntimeError(f"vm sync failed: {r.stderr.decode()[-300:]}")


class SharedVhostVmTests(unittest.TestCase):
    """Shared-vhost end-to-end on the QEMU test VM (prosody in the baseline).

    Runs only when the VM harness is present and the VM is reachable
    (AGENTOS_TEST_VM_DIR overrides the path); otherwise the tests skip so a
    plain host test run does not need the VM.
    """

    @classmethod
    def setUpClass(cls):
        cls.vm = _vm_dir()
        if cls.vm is None:
            raise unittest.SkipTest("no QEMU test VM harness found")
        if not _vm_reachable(cls.vm):
            raise unittest.SkipTest(
                "test VM not reachable (start it with ./start.sh)")
        _vm_sync_repo(cls.vm)

    def _ssh_sudo(self, script: str, timeout: int = 180):
        # Send the script on stdin to avoid nested shell quoting.
        return subprocess.run(
            [str(self.vm / "ssh.sh"), "kirakira@127.0.0.1",
             "sudo -n sh -s"],
            input=script, capture_output=True, text=True, timeout=timeout)

    def test_shared_vhost_end_to_end_on_vm(self):
        script = (
            "cd /opt/agent-native-os\n"
            "cat > /tmp/sv.toml <<'EOF'\n"
            "version = 1\n[account]\ntier = \"same-uid\"\n"
            "[xmpp]\nmode = \"shared-vhost\"\n"
            "shared_accounts_max = 1\nshared_bytes_max = 100000\nEOF\n"
            "ID=$(python3 src/agentctl.py --root /opt/agent-native-os "
            "cell create --spec /tmp/sv.toml 2>/dev/null | python3 -c "
            "\"import sys,json;print(json.load(sys.stdin)['id'])\")\n"
            "echo ID=$ID\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell comms shared-vhost render >/dev/null 2>&1\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell comms shared-vhost start 2>&1 | head -2\n"
            "sleep 3\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell comms register $ID --name u1 2>&1 | tail -1\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell comms register $ID --name u2 2>&1 | tail -1\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell comms shared-vhost stop >/dev/null 2>&1\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell destroy $ID --confirm $ID --force >/dev/null 2>&1\n"
        )
        r = self._ssh_sudo(script, timeout=300)
        out = (r.stdout or "") + (r.stderr or "")
        self.assertIn("ID=c-", out, out[-500:])
        self.assertIn('"ok": true', out, out[-500:])
        self.assertIn("u1@", out, out[-500:])
        self.assertIn("budget_exceeded", out, out[-500:])

    def test_cell_doctor_ok_on_vm(self):
        script = ("cd /opt/agent-native-os && python3 src/agentctl.py "
                  "--root /opt/agent-native-os cell doctor")
        r = self._ssh_sudo(script)
        out = (r.stdout or "") + (r.stderr or "")
        try:
            doc = json.loads(out)
        except Exception:
            self.fail(f"doctor output not JSON: {out[-400:]}")
        checks = {c["name"]: c["ok"] for c in doc["checks"]}
        self.assertTrue(checks.get("prosody"), checks)
        self.assertTrue(checks.get("bwrap"), checks)
        self.assertTrue(checks.get("nft"), checks)
        self.assertTrue(checks.get("seccomp"), checks)


class Tier2VmTests(unittest.TestCase):
    """Root-only isolation path (tier-2 service account) on the QEMU test VM.

    Covers the gap items that need root/kernel features and so cannot run on
    the unprivileged host: provision-cell.sh (account, netns, cgroup),
    the isolation record (setpriv/seccomp/hidepid), the egress allowlist, and
    comms start inside the cell sandbox. Skips when the VM is unavailable.
    """

    @classmethod
    def setUpClass(cls):
        cls.vm = _vm_dir()
        if cls.vm is None:
            raise unittest.SkipTest("no QEMU test VM harness found")
        if not _vm_reachable(cls.vm):
            raise unittest.SkipTest(
                "test VM not reachable (start it with ./start.sh)")
        _vm_sync_repo(cls.vm)

    def _ssh_sudo(self, script: str, timeout: int = 240):
        return subprocess.run(
            [str(self.vm / "ssh.sh"), "kirakira@127.0.0.1",
             "sudo -n sh -s"],
            input=script, capture_output=True, text=True, timeout=timeout)

    def _tier2_cell(self, egress: str = "") -> str:
        """Create a service-account cell on the VM; return its id."""
        script = (
            "cd /opt/agent-native-os\n"
            "cat > /tmp/t2.toml <<'EOF'\n"
            "version = 1\n[account]\ntier = \"service-account\"\n"
            "[resources]\nmemory_max = \"2G\"\npids_max = 512\n"
            "[network]\npolicy = \"loopback-only\"\n"
            f"egress = [{egress}]\n"
            "[lifecycle]\nttl = \"2h\"\nlease = \"10m\"\nEOF\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            "cell create --spec /tmp/t2.toml 2>/dev/null\n"
        )
        r = self._ssh_sudo(script)
        try:
            cid = json.loads(r.stdout)["id"]
        except Exception:
            self.fail(f"create failed: {(r.stdout + r.stderr)[-400:]}")
        self.assertTrue(cid.startswith("c-"), cid)
        return cid

    def _cleanup(self, cid: str) -> None:
        self._ssh_sudo(
            "cd /opt/agent-native-os\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            f"cell comms stop {cid} >/dev/null 2>&1\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            f"cell provision {cid} --uninstall >/dev/null 2>&1\n"
            "python3 src/agentctl.py --root /opt/agent-native-os "
            f"cell destroy {cid} --confirm {cid} --force >/dev/null 2>&1\n")

    def test_tier2_provision_isolation_and_egress(self):
        cid = self._tier2_cell(egress='"1.1.1.1 tcp 443"')
        try:
            script = (
                "cd /opt/agent-native-os\n"
                "python3 src/agentctl.py --root /opt/agent-native-os "
                f"cell provision {cid} --apply 2>&1\n"
                "python3 src/agentctl.py --root /opt/agent-native-os "
                f"cell show {cid} 2>/dev/null\n"
            )
            r = self._ssh_sudo(script, timeout=300)
            out = r.stdout or ""
            self.assertIn('"applied": true', out, out[-500:])
            self.assertIn("egress allowlist", out, out[-800:])
            # cell show JSON is the last object in the output
            doc = None
            for i, ch in enumerate(out):
                if ch == "{":
                    try:
                        doc = json.loads(out[i:])
                        break
                    except Exception:
                        continue
            self.assertIsNotNone(doc, out[-500:])
            iso = doc.get("isolation") or {}
            self.assertTrue(iso.get("setpriv"), iso)
            self.assertTrue(iso.get("net_ns"), iso)
            self.assertTrue(iso.get("mount_ns"), iso)
            self.assertTrue(iso.get("pid_ns"), iso)
            self.assertTrue(iso.get("cgroup"), iso)
            self.assertEqual(iso.get("hidepid"), "2", iso)
            self.assertTrue(iso.get("seccomp"), iso)
        finally:
            self._cleanup(cid)

    def test_tier2_comms_start_isolated(self):
        cid = self._tier2_cell()
        try:
            script = (
                "cd /opt/agent-native-os\n"
                "python3 src/agentctl.py --root /opt/agent-native-os "
                f"cell provision {cid} --apply >/dev/null 2>&1\n"
                "python3 src/agentctl.py --root /opt/agent-native-os "
                f"cell comms start {cid} 2>&1\n"
            )
            r = self._ssh_sudo(script, timeout=300)
            out = (r.stdout or "") + (r.stderr or "")
            self.assertIn('"ok": true', out, out[-500:])
        finally:
            self._cleanup(cid)


class SharedVhostQuotaVmTests(unittest.TestCase):
    """In-daemon shared-vhost quota module on the VM (Prosody 13).

    Starts a throwaway Prosody on the VM with mod_cell_quota, registers over
    XMPP, and asserts the 2nd registration is refused with policy-violation
    (account quota) and the byte-quota timer fires when the data dir is
    filled. Skips when the VM is unavailable.
    """

    @classmethod
    def setUpClass(cls):
        cls.vm = _vm_dir()
        if cls.vm is None:
            raise unittest.SkipTest("no QEMU test VM harness found")
        if not _vm_reachable(cls.vm):
            raise unittest.SkipTest(
                "test VM not reachable (start it with ./start.sh)")
        _vm_sync_repo(cls.vm)

    def _ssh_sudo(self, script: str, timeout: int = 240):
        return subprocess.run(
            [str(self.vm / "ssh.sh"), "kirakira@127.0.0.1",
             "sudo -n sh -s"],
            input=script, capture_output=True, text=True, timeout=timeout)

    def test_quota_module_enforces_on_vm(self):
        script = (
            "set -e\n"
            "T=/tmp/cellqv; rm -rf $T; mkdir -p \"$T/data/c%2etest\"\n"
            "cat > $T/prosody.cfg.lua <<'EOF'\n"
            "daemonize = false\n"
            "run_as_root = true\n"
            "pidfile = \"/tmp/cellqv/prosody.pid\"\n"
            "data_path = \"/tmp/cellqv/data\"\n"
            "interfaces = { \"127.0.0.1\" }\n"
            "c2s_ports = { 15391 }\n"
            "s2s_ports = {}\n"
            "http_ports = {}\n"
            "allow_unencrypted_plain_auth = true\n"
            "c2s_require_encryption = false\n"
            "modules_enabled = { \"roster\", \"saslauth\", \"mam\", \"offline\" }\n"
            "modules_disabled = { \"s2s\" }\n"
            "plugin_paths = { \"/opt/agent-native-os/spec/prosody-modules\" }\n"
            "log = { info = \"/tmp/cellqv/prosody.log\" }\n"
            "VirtualHost \"c1.test\"\n"
            "  modules_enabled = { \"roster\", \"saslauth\", \"mam\", "
            "\"offline\", \"register\", \"cell_quota\" }\n"
            "  allow_registration = true\n"
            "  cell_quota_accounts_max = 1\n"
            "  cell_quota_bytes_max = 2000\n"
            "  cell_quota_data_dir = \"/tmp/cellqv/data/c%2etest\"\n"
            "  cell_quota_check_interval = 1\n"
            "EOF\n"
            "prosody --config $T/prosody.cfg.lua -F > $T/out.log 2>&1 &\n"
            "PP=$!\n"
            "sleep 3\n"
            "python3 - <<'PYEOF'\n"
            "import socket, time\n"
            "def register(u):\n"
            "    s = socket.create_connection((\"127.0.0.1\", 15391), timeout=5)\n"
            "    s.sendall(b'<stream:stream to=\"c1.test\" "
            "xmlns=\"jabber:client\" "
            "xmlns:stream=\"http://etherx.jabber.org/streams\" "
            "version=\"1.0\">')\n"
            "    time.sleep(0.4); s.recv(65536)\n"
            "    s.sendall((\"<iq type=\\\"set\\\" id=\\\"r1\\\"><query "
            "xmlns=\\\"jabber:iq:register\\\"><username>\" + u + "
            "\"</username><password>pw</password></query></iq>\").encode())\n"
            "    time.sleep(0.4); d = s.recv(65536).decode(\"utf-8\",\"ignore\")\n"
            "    s.close(); return d\n"
            "print(\"A1\", \"error\" if \"error\" in register(\"a1\") else \"ok\")\n"
            "print(\"A2\", \"refused\" if \"policy-violation\" in register(\"a2\") "
            "else \"ok\")\n"
            "PYEOF\n"
            "head -c 5000 /dev/zero > \"$T/data/c%2etest/big.bin\"\n"
            "sleep 3\n"
            "grep -c \"over byte quota\" $T/prosody.log || true\n"
            "kill $PP 2>/dev/null || true\n"
            "rm -rf $T\n"
        )
        r = self._ssh_sudo(script, timeout=300)
        out = (r.stdout or "") + (r.stderr or "")
        self.assertIn("A1 ok", out, out[-600:])
        self.assertIn("A2 refused", out, out[-600:])
        self.assertRegex(out, r"(?m)^[1-9]\d*$", out[-300:])

class CellProfileDshTests(CliLifecycleTests):
    """The rendered cell DSH profile (spec/cell.md §6)."""

    def test_cell_profile_raises_subagent_max_depth(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "dsh", "init", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        prof = (self.root / "cells" / cid / "dsh-home" / "profiles" / "cell")
        patch = (prof / "cordis.patch.yml").read_text()
        self.assertIn("maxDepth: 2", patch)
        self.assertIn("@deepseek-ai/dsh-tool-subagent", patch)
        # No unrendered placeholders in the effective config (comments may
        # mention a package.json-only placeholder such as {{KNOWLEDGE_LINK}}).
        body = "\n".join(l for l in patch.splitlines()
                         if not l.lstrip().startswith("#"))
        self.assertNotIn("{{", body)

class CellExecTests(CliLifecycleTests):
    """Headless one-shot exec inside the cell boundary (spec §6 path 3)."""

    def test_cell_exec_runs_command_and_reports_rc(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "exec", cid, "--", "/bin/echo", "hi")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        d = json.loads(r.stdout)
        self.assertTrue(d["ok"])
        self.assertEqual(d["rc"], 0)
        self.assertIn("hi", d["stdout"])

    def test_cell_exec_reports_nonzero_rc(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "exec", cid, "--", "/bin/sh", "-c",
                    "echo out; echo err >&2; exit 3")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        d = json.loads(r.stdout)
        self.assertFalse(d["ok"])
        self.assertEqual(d["rc"], 3)
        self.assertIn("out", d["stdout"])
        self.assertIn("err", d["stderr"])

    def test_cell_exec_requires_a_command(self):
        cid = self._create()
        r = run_cli(self.root, "cell", "exec", cid)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("exec_missing", r.stdout + r.stderr)


class DshControlClientTests(CliLifecycleTests):
    """Controller-side DSH web API client (spec §6 parent->cell control).

    Uses a fake DSH web server on loopback implementing the verified wire
    protocol: GET /connect?token=..&interactions=none -> 302 + Set-Cookie,
    POST /api/session/create and /api/session/prompt with the
    {type:'client-request', rpcId, method, payload:{args}} envelope.
    """

    def setUp(self):
        super().setUp()
        import http.server
        import threading
        self.seen = []
        outer = self

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                outer.seen.append(("GET", self.path, dict(self.headers)))
                if self.path.startswith("/connect"):
                    if "token=" not in self.path:
                        self.send_response(401)
                        self.end_headers()
                        return
                    self.send_response(302)
                    self.send_header("Set-Cookie",
                                     "dsh-auth-test=v2.fake; Path=/")
                    self.send_header("Location", "./api/remote.mux")
                    self.end_headers()
                    return
                self.send_response(404)
                self.end_headers()

            def do_POST(self):
                n = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(n) or b"{}")
                outer.seen.append(("POST", self.path, body,
                                   self.headers.get("Cookie")))
                cookie = self.headers.get("Cookie") or ""
                if "dsh-auth-test" not in cookie:
                    self.send_response(401)
                    self.end_headers()
                    return
                env = {"type": "server-response", "rpcId": body.get("rpcId"),
                       "result": {"ok": True, "value": {}}}
                if self.path == "/api/session/create":
                    env["result"]["value"] = {"sessionId": "session-fake-1",
                                              "agentPreset": "standard"}
                elif self.path == "/api/session/prompt":
                    env["result"]["value"] = {"accepted": True}
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(env).encode())

        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.port = self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()
        super().tearDown()

    def _cell(self, policy="none"):
        cid = self._create()
        p = self.root / "cells" / cid / "cell.json"
        c = json.loads(p.read_text())
        c["network"]["policy"] = policy
        c["ports"]["dsh_web"] = self.port
        c.setdefault("dsh", {})["web_port"] = self.port
        p.write_text(json.dumps(c, indent=2))
        run = self.root / "cells" / cid / "run"
        run.mkdir(parents=True, exist_ok=True)
        (run / "dsh.log").write_text(
            f"dsh web: http://127.0.0.1:{self.port}/?token=faketoken123\n")
        return cid

    def test_connect_exchanges_token_for_cookie(self):
        cid = self._cell()
        r = run_cli(self.root, "cell", "dsh", "session", cid)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        d = json.loads(r.stdout)
        self.assertEqual(d["session_id"], "session-fake-1")
        # the token was persisted 0600 controller-side, not in the profile
        tok = self.root / "cells" / cid / "dsh-token"
        self.assertEqual(tok.read_text(), "faketoken123")
        self.assertEqual(tok.stat().st_mode & 0o777, 0o600)
        gets = [s for s in self.seen if s[0] == "GET"]
        self.assertTrue(any("/connect?token=faketoken123" in s[1] for s in gets))

    def test_prompt_creates_session_then_sends_prompt(self):
        cid = self._cell()
        r = run_cli(self.root, "cell", "dsh", "prompt", cid, "--text", "hi")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        d = json.loads(r.stdout)
        self.assertTrue(d["accepted"])
        self.assertEqual(d["session_id"], "session-fake-1")
        posts = [s for s in self.seen if s[0] == "POST"]
        paths = [s[1] for s in posts]
        self.assertIn("/api/session/create", paths)
        self.assertIn("/api/session/prompt", paths)
        prompt = [s for s in posts if s[1] == "/api/session/prompt"][0]
        body = prompt[2]
        self.assertEqual(body["type"], "client-request")
        self.assertEqual(body["method"], "session/prompt")
        req = body["payload"]["args"]["request"]
        self.assertEqual(req["sessionId"], "session-fake-1")
        self.assertEqual(req["content"][0]["text"], "hi")
        self.assertEqual(req["mode"], "queue")

    def test_prompt_reuses_recorded_root_session(self):
        cid = self._cell()
        self.assertEqual(run_cli(self.root, "cell", "dsh", "session",
                                 cid).returncode, 0)
        n_before = sum(1 for s in self.seen if s[0] == "POST")
        r = run_cli(self.root, "cell", "dsh", "prompt", cid, "--text", "again")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        posts = [s for s in self.seen if s[0] == "POST"][n_before:]
        self.assertEqual([s[1] for s in posts], ["/api/session/prompt"])

    def test_prompt_requires_text(self):
        cid = self._cell()
        r = run_cli(self.root, "cell", "dsh", "prompt", cid)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("prompt_missing", r.stdout + r.stderr)


class SharedGatewayModeTests(unittest.TestCase):
    """Cells route LLM traffic through the shared llmproxy gateway.

    With AGENTCTL_LLMPROXY_URL set the cell's profile points at
    <gateway>/p/<provider>, the per-cell gateway key is issued on the shared
    gateway state, the per-cell proxy is skipped, and the cell's egress
    allowlist gets the gateway host:port.
    """

    def setUp(self):
        self.ac = load_agentctl()
        self.cell = load_cell()
        self.tmp = Path(tempfile.mkdtemp(prefix="gwtest-"))
        self.ac.configure_host(root_arg=str(self.tmp), host_id=None)
        self.cell.G = {**self.ac.__dict__, "_CHECKOUT": ROOT}
        cdir = self.tmp / "cells" / "c-00000002"
        (cdir / "dsh-home" / "profiles" / "cell").mkdir(parents=True)
        (cdir / "dsh-home" / "profiles" / "cell" / "cordis.patch.yml").write_text(
            "providers:\n  trymorse:\n    baseURL: https://inference.trymorse.ai/v1\n"
            "    apiKeyEnv: TRYMORSE_API_KEY\n")
        self.cdir = cdir
        self.cell_obj = {
            "id": "c-00000002", "tier": "same-uid", "uid": os.geteuid(),
            "gid": os.getegid(), "quota": {"tokens_per_hour": 500, "port": 19331},
            "dsh": {"profile": "cell"},
            "network": {"policy": "loopback-only", "egress": []},
        }
        self.gwstate = self.tmp / "gwstate"
        self.gwstate.mkdir()
        # isolate from a host gateway config file
        self._old_cfg = os.environ.get("AGENTCTL_LLMPROXY_CONFIG")
        os.environ["AGENTCTL_LLMPROXY_CONFIG"] = str(self.tmp / "none.json")

    def tearDown(self):
        os.environ.pop("AGENTCTL_LLMPROXY_URL", None)
        os.environ.pop("AGENTCTL_LLMPROXY_STATE", None)
        if self._old_cfg is None:
            os.environ.pop("AGENTCTL_LLMPROXY_CONFIG", None)
        else:
            os.environ["AGENTCTL_LLMPROXY_CONFIG"] = self._old_cfg
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_gateway_url_and_egress_entry(self):
        self.assertIsNone(self.cell._llmproxy_gateway_url())
        os.environ["AGENTCTL_LLMPROXY_URL"] = "http://10.200.0.1:18080/"
        self.assertEqual(self.cell._llmproxy_gateway_url(),
                         "http://10.200.0.1:18080")
        self.assertTrue(self.cell._ensure_gateway_egress(self.cell_obj))
        self.assertIn("10.200.0.1 tcp 18080",
                      self.cell_obj["network"]["egress"])
        # idempotent
        self.assertFalse(self.cell._ensure_gateway_egress(self.cell_obj))

    def test_profile_points_at_gateway_and_proxy_skipped(self):
        os.environ["AGENTCTL_LLMPROXY_URL"] = "http://10.200.0.1:18080"
        os.environ["AGENTCTL_LLMPROXY_STATE"] = str(self.gwstate)
        # a stub llmproxy CLI on PATH answers `key issue`
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()
        stub = bin_dir / "llmproxy"
        stub.write_text(
            "#!/bin/sh\n"
            "echo '{\"id\": \"k-test\", \"key\": \"sk-cell-test\"}'\n")
        stub.chmod(0o755)
        old_path = os.environ.get("PATH", "")
        os.environ["PATH"] = f"{bin_dir}:{old_path}"
        self.cell.G["_quota_proxy_bin"] = lambda isolated=False: [str(stub)]
        try:
            q = self.cell.quota_setup(self.cell_obj)
            self.assertEqual(q.get("mode"), "shared-gateway")
            self.assertTrue(q.get("has_key"), q)
            self.cell._rewrite_profile_for_quota(
                self.cell_obj, "sk-cell-test", 19331)
            text = (self.cdir / "dsh-home" / "profiles" / "cell" /
                    "cordis.patch.yml").read_text()
            self.assertIn("baseURL: http://10.200.0.1:18080/p/trymorse", text)
            self.assertIn("apiKeyEnv: CELL_QUOTA_KEY", text)
            self.assertNotIn("inference.trymorse.ai", text)
            st = self.cell.quota_proxy_start(self.cell_obj)
            self.assertEqual(st.get("skipped"), "shared-gateway")
        finally:
            os.environ["PATH"] = old_path

    def test_gateway_config_file_fallback(self):
        cfg = self.tmp / "gw.json"
        cfg.write_text(json.dumps(
            {"url": "http://10.200.0.1:18080", "state": str(self.gwstate)}))
        os.environ["AGENTCTL_LLMPROXY_CONFIG"] = str(cfg)
        self.assertEqual(self.cell._llmproxy_gateway_url(),
                         "http://10.200.0.1:18080")
        self.assertEqual(self.cell._llmproxy_gateway_state(), self.gwstate)
        # env still wins over the file
        os.environ["AGENTCTL_LLMPROXY_URL"] = "http://10.200.0.9:18080"
        self.assertEqual(self.cell._llmproxy_gateway_url(),
                         "http://10.200.0.9:18080")

    def test_missing_gateway_state_reports_error(self):
        os.environ["AGENTCTL_LLMPROXY_URL"] = "http://10.200.0.1:18080"
        q = self.cell.quota_setup(self.cell_obj)
        self.assertEqual(q.get("mode"), "shared-gateway")
        self.assertIn("AGENTCTL_LLMPROXY_STATE", q.get("error", ""))


class CellApiTests(unittest.TestCase):
    """The direct (in-process) cell API used by the DSH cell tool."""

    def setUp(self):
        self._td = tempfile.TemporaryDirectory()
        self.root = Path(self._td.name)

    def tearDown(self):
        self._td.cleanup()

    def _api(self, action, params=None):
        return load_cell().cell_api(action, params or {}, root=str(self.root))

    def test_list_create_show_exec_destroy(self):
        self.assertEqual(self._api("list")["cells"], [])
        c = self._api("create")
        self.assertTrue(c["ok"])
        cid = c["id"]
        self.assertEqual(self._api("show", {"cell_id": cid})["id"], cid)
        self.assertEqual(self._api("status", {"cell_id": cid})["cell_id"], cid)
        ex = self._api("exec", {"cell_id": cid, "command": ["echo", "hi"]})
        self.assertEqual(ex["stdout"].strip(), "hi")
        self.assertTrue(self._api("destroy", {"cell_id": cid, "confirm": cid})["ok"])

    def test_destroy_needs_confirm(self):
        cid = self._api("create")["id"]
        r = self._api("destroy", {"cell_id": cid})
        self.assertFalse(r["ok"])
        self.assertEqual(r["error"]["code"], "confirm_required")

    def test_missing_cell_id_and_unknown_action(self):
        self.assertEqual(self._api("status")["error"]["code"], "cell_id_required")
        self.assertEqual(self._api("nope")["error"]["code"], "unknown_action")

    def test_api_worker_roundtrip(self):
        import subprocess as sp
        script = Path(__file__).resolve().parent / "agentctl_cell_api.py"
        req = json.dumps({"id": 7, "action": "list", "root": str(self.root)}) + "\n"
        r = sp.run([sys.executable, str(script)], input=req,
                   capture_output=True, text=True, timeout=30)
        out = json.loads(r.stdout.strip().splitlines()[0])
        self.assertEqual(out["id"], 7)
        self.assertTrue(out["out"]["ok"])


class ProvisionCellTeardownTests(unittest.TestCase):
    """Static checks for scripts/provision-cell.sh teardown/--check hardening.

    These never execute the root paths: they only inspect the script text
    and run `bash -n` so a broken shell edit is caught without needing root.
    """

    SCRIPT = ROOT / "scripts" / "provision-cell.sh"

    def _src(self):
        return self.SCRIPT.read_text()

    def _function(self, name):
        """Return the text of a bash function body (from `name() {` to `}`)."""
        src = self._src()
        start = src.index(f"{name}() {{")
        # function bodies in this script contain no bare `}` at column 0
        end = src.index("\n}\n", start) + 3
        return src[start:end]

    def test_script_parses(self):
        r = subprocess.run(["bash", "-n", str(self.SCRIPT)],
                           capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_uninstall_removes_controller_from_group_before_userdel(self):
        src = self._src()
        # The uninstall branch (last case arm) must order: gpasswd -d before
        # userdel before groupdel.
        un = src[src.index("  uninstall)"):]
        i_gpasswd = un.index('gpasswd -d "$controller" "$ACCOUNT"')
        i_userdel = un.index('userdel "$ACCOUNT"')
        i_groupdel = un.index('groupdel "$ACCOUNT"')
        self.assertLess(i_gpasswd, i_userdel)
        self.assertLess(i_userdel, i_groupdel)
        # It must not blindly kill the cell account's processes.
        self.assertNotIn("pkill -u", un)
        self.assertNotIn("killall", un)
        self.assertIn('pgrep -u "$ACCOUNT"', un)
        self.assertIn("WARN     processes owned by", un)

    def test_uninstall_arm_has_no_local(self):
        # `local` is only valid inside a function; the case arm is top-level.
        src = self._src()
        un = src[src.index("  uninstall)"):]
        for line in un.splitlines():
            self.assertNotRegex(line.strip(), r"^local\b",
                                f"local in top-level case arm: {line!r}")

    def test_uninstall_guards_bridge_removal(self):
        src = self._src()
        un = src[src.index("  uninstall)"):]
        self.assertIn('ip link show "$BRIDGE"', un)
        self.assertIn("cell-c-[0-9a-f]{8}", un)
        self.assertIn('ip link del "$BRIDGE"', un)
        self.assertIn("KEEP     bridge", un)

    def test_check_accepts_both_ownership_layouts(self):
        chk = self._function("check_all")
        self.assertIn('root:$ACCOUNT', chk)
        self.assertIn('750', chk)
        self.assertIn('$CONTROLLER_USER:$ACCOUNT', chk)
        self.assertIn('770', chk)
        # controller-owned cell.json (0660) and run/ (0770) are checked
        self.assertIn('660', chk)
        self.assertIn('run', chk)
        # sudoers rule existence is checked when a controller user is set
        self.assertIn('sudoers.d/agentctl-cell-', chk)
        self.assertIn('MISSING  sudoers rule', chk)

    def test_script_contains_no_sudo_exec(self):
        # Only comments/echo messages may mention sudo; never invoke it.
        for line in self._src().splitlines():
            stripped = line.lstrip()
            if stripped.startswith("#"):
                continue
            if stripped.startswith("echo"):
                continue
            self.assertNotRegex(stripped, r'(^|[;&|]\s*)sudo\s',
                                f"unexpected sudo invocation: {line!r}")


class DoctorGatewayChecksTests(unittest.TestCase):
    """Optional shared-gateway / tier-2 readiness checks in `cell doctor`.

    No root, no VM: a temp host root, a fake gateway config file via
    AGENTCTL_LLMPROXY_CONFIG, a stub `ip` on PATH and a fake provision
    script (via G["_CHECKOUT"]) keep the probes hermetic.
    """

    def setUp(self):
        self.ac = load_agentctl()
        self.cell = load_cell()
        self.tmp = Path(tempfile.mkdtemp(prefix="doctorgw-"))
        self.ac.configure_host(root_arg=str(self.tmp), host_id=None)
        self.checkout = self.tmp / "checkout"
        (self.checkout / "scripts").mkdir(parents=True)
        self.cell.G = {**self.ac.__dict__, "_CHECKOUT": self.checkout}
        self._old = {k: os.environ.get(k) for k in (
            "AGENTCTL_LLMPROXY_URL", "AGENTCTL_LLMPROXY_STATE",
            "AGENTCTL_LLMPROXY_CONFIG", "PATH")}
        for k in ("AGENTCTL_LLMPROXY_URL", "AGENTCTL_LLMPROXY_STATE"):
            os.environ.pop(k, None)
        os.environ["AGENTCTL_LLMPROXY_CONFIG"] = str(self.tmp / "none.json")
        # stub ip: `ip link show agentctl-cells0` fails unless a marker exists
        self.ip_marker = self.tmp / "bridge-present"
        bindir = self.tmp / "bin"
        bindir.mkdir()
        ip_stub = bindir / "ip"
        ip_stub.write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" = link ] && [ \"$2\" = show ] && "
            "[ \"$3\" = agentctl-cells0 ] && [ -e \"$IP_MARKER\" ]; then\n"
            "  echo '3: agentctl-cells0: <BROADCAST,UP> mtu 1500'; exit 0\n"
            "fi\n"
            "exit 1\n")
        ip_stub.chmod(0o755)
        os.environ["IP_MARKER"] = str(self.ip_marker)
        os.environ["PATH"] = f"{bindir}:{self._old['PATH'] or ''}"

    def tearDown(self):
        for k, v in self._old.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        os.environ.pop("IP_MARKER", None)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _checks(self) -> dict:
        import contextlib
        import io
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = self.cell.cell_doctor(None)
        doc = json.loads(buf.getvalue())
        return rc, {c["name"]: c for c in doc["checks"]}, doc

    def _gw_cfg(self, url: str, state: str | None = None) -> None:
        cfg = self.tmp / "gw.json"
        d = {"url": url}
        if state is not None:
            d["state"] = state
        cfg.write_text(json.dumps(d))
        os.environ["AGENTCTL_LLMPROXY_CONFIG"] = str(cfg)

    def _tier2_cell(self, cid: str, tier: str = "service-account") -> None:
        cdir = self.tmp / "cells" / cid
        cdir.mkdir(parents=True, exist_ok=True)
        (cdir / "cell.json").write_text(json.dumps(
            {"id": cid, "tier": tier, "status": "created"}))

    def _fake_provision(self, failing: list[str]) -> None:
        s = self.checkout / "scripts" / "provision-cell.sh"
        s.write_text(
            "#!/bin/sh\n"
            f'for f in {" ".join(failing)}; do\n'
            '  [ "$3" = "$f" ] && { echo MISSING; exit 1; }\n'
            "done\necho OK; exit 0\n")
        s.chmod(0o755)

    def test_new_checks_are_optional_and_unconfigured_is_ok(self):
        rc, by, doc = self._checks()
        for name in ("llmproxy-gateway-config", "llmproxy-gateway-health",
                     "gateway-bind", "cells-bridge", "provisioning"):
            self.assertIn(name, by)
            self.assertFalse(by[name]["required"], name)
        self.assertTrue(by["llmproxy-gateway-config"]["ok"])
        self.assertIn("per-cell quota proxy",
                      by["llmproxy-gateway-config"]["detail"])
        self.assertTrue(by["llmproxy-gateway-health"]["ok"])
        self.assertEqual(by["llmproxy-gateway-health"]["detail"],
                         "not configured")
        self.assertTrue(by["gateway-bind"]["ok"])
        self.assertFalse(by["cells-bridge"]["ok"])
        self.assertIn("agentctl-cells0", by["cells-bridge"]["detail"])
        self.assertTrue(by["provisioning"]["ok"])
        self.assertEqual(by["provisioning"]["detail"], "no tier-2 cells")
        # exit code reflects required checks only (unchanged behavior)
        self.assertEqual(rc, 0 if doc["ok"] else 1)
        self.assertEqual(doc["ok"],
                         all(c["ok"] for c in doc["checks"] if c["required"]))

    def test_bridge_present(self):
        self.ip_marker.write_text("1")
        _, by, _ = self._checks()
        self.assertTrue(by["cells-bridge"]["ok"])
        self.assertEqual(by["cells-bridge"]["detail"],
                         "agentctl-cells0 present")

    def test_config_valid_and_health_up(self):
        import http.server
        import threading
        import socket
        class _H(http.server.BaseHTTPRequestHandler):
            def do_GET(h):
                h.send_response(200)
                h.end_headers()
                h.wfile.write(b'{"ok": true}')

            def log_message(h, *a):
                pass
        srv = http.server.HTTPServer(("127.0.0.1", 0), _H)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            port = srv.server_address[1]
            state = self.tmp / "gwstate"
            state.mkdir()
            self._gw_cfg(f"http://127.0.0.1:{port}", str(state))
            _, by, _ = self._checks()
            self.assertTrue(by["llmproxy-gateway-config"]["ok"])
            self.assertIn(f"http://127.0.0.1:{port}",
                          by["llmproxy-gateway-config"]["detail"])
            self.assertTrue(by["llmproxy-gateway-health"]["ok"],
                            by["llmproxy-gateway-health"])
            self.assertTrue(by["gateway-bind"]["ok"])
            self.assertIn("listening", by["gateway-bind"]["detail"])
        finally:
            srv.shutdown()
            srv.server_close()
            t.join(timeout=5)

    def test_config_missing_state_fails_optional_only(self):
        # a closed loopback port: config invalid (no state), health/bind down
        import socket
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        self._gw_cfg(f"http://127.0.0.1:{port}")
        rc, by, doc = self._checks()
        self.assertFalse(by["llmproxy-gateway-config"]["ok"])
        self.assertIn("state dir not set",
                      by["llmproxy-gateway-config"]["detail"])
        self.assertFalse(by["llmproxy-gateway-health"]["ok"])
        self.assertFalse(by["gateway-bind"]["ok"])
        # the optional failures never flip required_ok
        self.assertEqual(rc, 0 if doc["ok"] else 1)
        self.assertTrue(all(c["ok"] for c in doc["checks"]
                            if c["required"]) == doc["ok"])

    def test_bridge_address_missing_hint(self):
        self._gw_cfg("http://10.200.0.1:18080")
        _, by, _ = self._checks()
        # config has a url but no state dir -> not ok (optional only)
        self.assertFalse(by["llmproxy-gateway-config"]["ok"])
        # bridge address 10.200.x is not listening here; detail names bridge
        if not by["gateway-bind"]["ok"]:
            self.assertIn("agentctl-cells0", by["gateway-bind"]["detail"])
            self.assertIn("10.200.0.1", by["gateway-bind"]["detail"])

    def test_provisioning_lists_failing_tier2_cells(self):
        self._tier2_cell("c-0000aaaa")
        self._tier2_cell("c-0000bbbb")
        self._tier2_cell("c-0000cccc", tier="same-uid")
        self._fake_provision(["c-0000bbbb"])
        _, by, _ = self._checks()
        self.assertFalse(by["provisioning"]["ok"])
        self.assertIn("c-0000bbbb", by["provisioning"]["detail"])
        self.assertNotIn("c-0000aaaa", by["provisioning"]["detail"])
        self.assertNotIn("c-0000cccc", by["provisioning"]["detail"])
        # all provisioned -> ok
        self._fake_provision([])
        _, by, _ = self._checks()
        self.assertTrue(by["provisioning"]["ok"])
        self.assertIn("c-0000aaaa", by["provisioning"]["detail"])
        self.assertIn("c-0000bbbb", by["provisioning"]["detail"])


@unittest.skipIf(os.geteuid() == 0, "tier-2 controller-access checks are for non-root")
class Tier2ControllerAccessTests(unittest.TestCase):
    """Diagnosability of tier-2 provisioning/controller access (non-root).

    Builds a synthetic tier-2 cell under a temp root (no root provisioning
    needed) and checks: `cell provision --check` reports a clear
    controller_access object + hint, and `cell start` / `cell bootstrap`
    fail early with a structured needs_root error instead of failing deep
    inside comms. The sudoers path is redirected to a temp file so the tests
    never depend on (or touch) /etc/sudoers.d.
    """

    def setUp(self):
        self._td = tempfile.TemporaryDirectory()
        self.root = Path(self._td.name)
        self.cid = "c-0000abcd"
        self.cdir = self.root / "cells" / self.cid
        self.cdir.mkdir(parents=True)
        self._write_cell()

    def tearDown(self):
        self._td.cleanup()

    def _write_cell(self):
        cell = {
            "version": 1, "id": self.cid, "tier": "service-account",
            "uid": 20000, "gid": 20000,
            "service_account": f"agentctl-cell-{self.cid}",
            "status": "created", "root": str(self.cdir),
            "created_at": "2026-01-01T00:00:00+00:00", "index": 0,
            "network": {"policy": "loopback-only"},
            "lifecycle": {"snapshot_retention": 3},
            "quota": {"port": 19331},
            "ports": {"quota": 19331},
            "xmpp": {"domain": f"{self.cid}.cells.local"},
            "comms": {}, "cgroup": {}, "isolation": {},
        }
        (self.cdir / "cell.json").write_text(json.dumps(cell, indent=2))

    def _mod(self, sudoers: Path | None = None):
        """Load the cell module wired to the temp root, with the sudoers
        path and the sudo probe redirected so no host state is consulted."""
        ac = load_agentctl()
        c = load_cell()
        ac.configure_host(root_arg=str(self.root), host_id=None)
        c.G = {**ac.__dict__, "_CHECKOUT": ROOT}
        # A fake sudoers path inside the temp root (absent by default).
        sp = sudoers or (self.root / "sudoers.d" / f"agentctl-cell-{self.cid}")
        c._cell_sudoers_path = lambda cid: sp
        # Never run real sudo in the unit test.
        c._tier2_sudo_enter_ok = lambda cell, timeout=5: False
        return c

    def test_provision_check_reports_missing_access_and_hint(self):
        c = self._mod()
        # cell tree is owned by us (the controller), but no sudoers rule yet
        self.assertEqual(os.stat(self.cdir).st_uid, os.geteuid())
        # Simulate the script's --check reporting success so the controller
        # access object is always emitted in the JSON output.
        class _R:
            returncode = 0
            stdout = "OK"
            stderr = ""
        orig_run = c.subprocess.run
        try:
            c.subprocess.run = lambda *a, **k: _R()
            class _Args:
                id = self.cid
                check = True
                apply = False
                uninstall = False
            import io, contextlib
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = c.cell_provision(_Args())
        finally:
            c.subprocess.run = orig_run
        self.assertEqual(rc, 0)
        out = json.loads(buf.getvalue())
        acc = out["controller_access"]
        self.assertTrue(acc["owns_tree"])
        self.assertFalse(acc["sudoers_rule"])
        self.assertFalse(acc["sudo_nsenter_ok"])
        self.assertFalse(acc["ok"])
        self.assertIn("sudoers_rule", acc["missing"])
        self.assertIn("hint", out)
        self.assertIn("scripts/provision-cell.sh --apply --cell", out["hint"])
        self.assertIn(self.cid, out["hint"])

    def test_provision_check_ok_when_access_present(self):
        c = self._mod()
        # present sudoers file + working sudo probe => no hint
        sp = self.root / "sudoers.d" / f"agentctl-cell-{self.cid}"
        sp.parent.mkdir(parents=True)
        sp.write_text("# rule\n")
        c._tier2_sudo_enter_ok = lambda cell, timeout=5: True
        class _R:
            returncode = 0
            stdout = "OK"
            stderr = ""
        orig_run = c.subprocess.run
        try:
            c.subprocess.run = lambda *a, **k: _R()
            class _Args:
                id = self.cid
                check = True
                apply = False
                uninstall = False
            import io, contextlib
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = c.cell_provision(_Args())
        finally:
            c.subprocess.run = orig_run
        self.assertEqual(rc, 0)
        out = json.loads(buf.getvalue())
        self.assertTrue(out["controller_access"]["ok"])
        self.assertTrue(out["controller_access"]["sudoers_rule"])
        self.assertNotIn("hint", out)

    def test_start_precheck_needs_root_when_sudoers_missing(self):
        c = self._mod()
        class _Args:
            id = self.cid
            only = None
        import io, contextlib
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = c.cell_start(_Args())
        self.assertEqual(rc, c._needs_root())
        payload = json.loads(err.getvalue().strip().splitlines()[-1])
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "needs_root")
        self.assertIn("sudoers_rule", payload["error"]["message"])
        self.assertIn("scripts/provision-cell.sh --apply --cell", payload["error"]["message"])

    def test_bootstrap_precheck_needs_root_when_sudoers_missing(self):
        c = self._mod()
        class _Args:
            id = self.cid
            only = None
        import io, contextlib
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = c.cell_bootstrap(_Args())
        self.assertEqual(rc, c._needs_root())
        payload = json.loads(err.getvalue().strip().splitlines()[-1])
        self.assertEqual(payload["error"]["code"], "needs_root")
        self.assertIn("cannot bootstrap", payload["error"]["message"])

    def test_start_precheck_passes_when_access_present(self):
        # With the sudoers file present and the tree owned by us, the precheck
        # itself returns None (the cell is allowed to proceed to comms).
        c = self._mod()
        sp = self.root / "sudoers.d" / f"agentctl-cell-{self.cid}"
        sp.parent.mkdir(parents=True)
        sp.write_text("# rule\n")
        cell = json.loads((self.cdir / "cell.json").read_text())
        self.assertIsNone(c._tier2_access_error(cell, "start"))

    def test_start_precheck_missing_tree_owner(self):
        # A cell tree owned by another uid (not the controller) is reported.
        c = self._mod()
        cell = json.loads((self.cdir / "cell.json").read_text())
        import types
        real_stat = os.stat
        try:
            def fake_stat(p, *a, **k):
                if str(p) == str(self.cdir):
                    return types.SimpleNamespace(st_uid=0)
                return real_stat(p, *a, **k)
            c.os = types.SimpleNamespace(stat=fake_stat, geteuid=os.geteuid,
                                         access=os.access, R_OK=os.R_OK,
                                         OSError=OSError)
            acc = c._tier2_controller_access(cell)
        finally:
            c.os = os
        self.assertFalse(acc["owns_tree"])
        self.assertIn("tree_owner", acc["missing"])
