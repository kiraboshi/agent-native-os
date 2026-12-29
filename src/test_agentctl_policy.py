"""Tests for agentctl's normalised sandbox policy loader."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_agentctl():
    spec = importlib.util.spec_from_file_location("agentctl_under_test", ROOT / "src" / "agentctl.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class PolicyLoaderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_agentctl()

    def args(self, **kw):
        ns = type("A", (), {})()
        ns.sandbox_config = None
        ns.network = "isolated"
        ns.fs_grant = None
        for k, v in kw.items():
            setattr(ns, k, v)
        return ns

    def test_default_display_policy(self):
        p = self.mod._load_sandbox_policy(self.args())
        self.assertEqual(p["kind"], "display")
        self.assertEqual(p["network"]["mode"], "isolated")
        self.assertEqual(p["resources"]["memory_mb"], 4096)
        self.assertEqual(p["resources"]["cpus"], 2)

    def test_fs_grants_become_mounts(self):
        p = self.mod._load_sandbox_policy(self.args(fs_grant=["ro:/a/b", "rw:/c/d"]))
        self.assertEqual([m["mode"] for m in p["mounts"]], ["ro", "rw"])
        self.assertEqual(p["mounts"][0]["host"], "/a/b")

    def test_file_policy(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "p.json"
            f.write_text('{"kind":"qemu","tier":"vm","network":{"mode":"isolated"},'
                         '"resources":{"memory_mb":1024,"cpus":4,"pids":256}}')
            p = self.mod._load_sandbox_policy(self.args(sandbox_config=str(f)))
            self.assertEqual(p["kind"], "qemu")
            self.assertEqual(p["resources"]["cpus"], 4)

    def test_invalid_policy(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "p.json"
            f.write_text('{"kind":"qemu","tier":"vm","network":{"mode":"nope"}}')
            with self.assertRaises(SystemExit):
                self.mod._load_sandbox_policy(self.args(sandbox_config=str(f)))

    def test_host_network_policy(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            self.mod.configure_host(root_arg=str(root), host_id="h1")
            hdir = root / "hosts" / "h1"
            hdir.mkdir(parents=True)
            (hdir / "state.json").write_text('{"id":"h1","network_policy":"egress"}')
            self.assertEqual(self.mod.host_network_policy(), "egress")
            (hdir / "state.json").write_text('{"id":"h1","network_policy":"host"}')
            self.assertEqual(self.mod.host_network_policy(), "host")
            # missing state falls back to the safe default
            (hdir / "state.json").unlink()
            self.assertEqual(self.mod.host_network_policy(), "isolated")
            self.mod.configure_host(root_arg=str(root), host_id=None)
            self.assertEqual(self.mod.host_network_policy(), "isolated")


if __name__ == "__main__":
    unittest.main()
