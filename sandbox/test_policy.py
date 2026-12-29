"""Tests for the normalised sandbox policy consumed by agentctl."""

import unittest

import config


class PolicyTests(unittest.TestCase):
    def test_unkernel_options(self):
        cfg = config.SandboxConfig(
            kind="unkernel", tier="wasm",
            resources=config.Resources(memory_mb=1024, cpus=3),
            mounts=[config.Mount("/host/x", "/mnt/x")],
            network=config.Network("isolated"),
        )
        cfg.validate()
        opts = config.unkernel_options(cfg)
        self.assertEqual(opts["memoryMiB"], 1024)
        self.assertEqual(opts["cpus"], 3)
        self.assertEqual(opts["net"], "none")
        self.assertEqual(opts["mounts"], [{"host": "/host/x", "guest": "/mnt/x", "mode": "rw"}])

    def test_cgroup_limits(self):
        cfg = config.SandboxConfig(kind="display", tier="same-uid",
                                   resources=config.Resources(memory_mb=2048, cpus=2, pids=512))
        cfg.validate()
        lim = config.cgroup_limits(cfg)
        self.assertEqual(lim["memory.max"], "2048M")
        self.assertEqual(lim["cpu.max"], "200000 100000")
        self.assertEqual(lim["pids.max"], "512")

    def test_network_aliases(self):
        for mode, loopback in (("none", True), ("isolated", True), ("loopback", True),
                               ("host", False), ("egress", False)):
            cfg = config.SandboxConfig(kind="unkernel", tier="wasm",
                                       network=config.Network(mode))
            cfg.validate()
            plan = config.network_plan(cfg)
            self.assertEqual(plan["loopback_only"], loopback)
            self.assertEqual(plan["host_network"], mode == "host")

    def test_display_defaults(self):
        cfg = config.defaults_for("display")
        cfg.validate()
        self.assertEqual(cfg.network.mode, "isolated")
        self.assertEqual(cfg.resources.memory_mb, 4096)
        self.assertEqual(cfg.resources.cpus, 2)

    def test_bad_network(self):
        with self.assertRaises(ValueError):
            config.SandboxConfig(kind="qemu", tier="vm",
                                 network=config.Network("bogus")).validate()


if __name__ == "__main__":
    unittest.main()
