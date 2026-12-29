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

    def test_disk_quota_mapping(self):
        cfg = config.SandboxConfig(
            kind="qemu", tier="vm", name="quota",
            resources=config.Resources(memory_mb=512, cpus=1, disk_mb=8),
        )
        cfg.validate()
        argv = config.qemu_argv(cfg, "d.qcow2", accel=False)
        self.assertIn("file=workspace-quota.qcow2,if=virtio,format=qcow2", argv)
        self.assertEqual(config.qemu_disk_create_argv(cfg),
                         ["qemu-img", "create", "-f", "qcow2", "workspace-quota.qcow2", "8M"])
        no_quota = config.SandboxConfig(kind="qemu", tier="vm", name="q2")
        no_quota.validate()
        self.assertFalse(any("workspace-q2" in a for a in
                             config.qemu_argv(no_quota, "d.qcow2", accel=False)))

    def test_egress_rules(self):
        iso = config.SandboxConfig(kind="display", tier="same-uid",
                                   network=config.Network("isolated"))
        iso.validate()
        rules = config.egress_rules(iso)
        self.assertIn("policy drop", rules[0])
        self.assertTrue(any("127.0.0.0/8" in r for r in rules))
        self.assertEqual(len([r for r in rules if r.startswith("ip daddr")]), 1)

        eg = config.SandboxConfig(kind="display", tier="same-uid",
                                  network=config.Network("egress", ["1.1.1.1", "10.0.0.0/8"]))
        eg.validate()
        rules = config.egress_rules(eg)
        self.assertTrue(any("1.1.1.1/32" in r for r in rules))
        self.assertTrue(any("10.0.0.0/8" in r for r in rules))
        script = config.egress_nft_script(eg)
        self.assertIn("table inet agentos_egress".replace("egress", "egress"), script.replace("agentos_egress", "agentos_egress"))
        self.assertIn("policy drop", script)

        host = config.SandboxConfig(kind="display", tier="same-uid",
                                    network=config.Network("host"))
        host.validate()
        self.assertEqual(config.egress_rules(host), [])

    def test_system_tree_mounts(self):
        for path in ("/usr", "/bin", "/sbin", "/etc", "/lib", "/nix/store/x",
                     "/usr/lib/node_modules",
                     "/home/kirakira/.config", "/home/kirakira/.config/gh",
                     "/home/kirakira/.config/agent-native-os/token",
                     "/home/kirakira/.local", "/home/kirakira/.local/share",
                     "/home/kirakira/.ssh", "/home/kirakira/.gnupg",
                     "/home/kirakira/.dsh"):
            self.assertTrue(config.is_system_host_path(path), path)
        for path in ("/home/kirakira/code", "/tmp/ws", "/home/kirakira"):
            self.assertFalse(config.is_system_host_path(path), path)

        # rw of a system tree is refused; ro is allowed for inspection
        bad = config.SandboxConfig(
            kind="unkernel", tier="wasm",
            mounts=[config.Mount("/usr", "/mnt/usr", "rw")])
        with self.assertRaises(ValueError):
            bad.validate()
        ok = config.SandboxConfig(
            kind="unkernel", tier="wasm",
            mounts=[config.Mount("/usr", "/mnt/usr", "ro"),
                    config.Mount("/tmp/ws", "/mnt/ws", "rw")])
        ok.validate()


if __name__ == "__main__":
    unittest.main()
