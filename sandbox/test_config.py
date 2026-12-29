import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import config  # noqa: E402


class ConfigTests(unittest.TestCase):
    def test_defaults_validate(self):
        for kind in config.KINDS:
            cfg = config.defaults_for(kind)
            self.assertEqual(cfg.validate().kind, kind)

    def test_round_trip(self):
        cfg = config.defaults_for("unkernel")
        cfg.mounts = [config.Mount("/tmp/x", "/mnt/x", "ro")]
        cfg.ports = [config.Port(8080, 8080)]
        cfg.env = {"A": "1"}
        again = config.SandboxConfig.from_dict(json.loads(cfg.to_json()))
        self.assertEqual(again.to_dict(), cfg.to_dict())

    def test_bad_values(self):
        with self.assertRaises(ValueError):
            config.SandboxConfig(kind="nope", tier="wasm").validate()
        with self.assertRaises(ValueError):
            config.SandboxConfig(kind="unkernel", tier="wasm", cpus=0).validate()
        with self.assertRaises(ValueError):
            config.Mount("/a", "/b", "rwx")

    def test_qemu_argv_mapping(self):
        cfg = config.defaults_for("qemu")
        cfg.resources.cpus = 4
        cfg.resources.memory_mb = 4096
        cfg.cpus, cfg.memory_mb = 4, 4096
        cfg.mounts = [config.Mount("/src", "/mnt/src", "ro")]
        cfg.ports = [config.Port(2222, 22)]
        cfg.network = config.Network("host")
        argv = config.qemu_argv(cfg, "/tmp/disk.qcow2", accel=False)
        self.assertEqual(argv[0], "qemu-system-x86_64")
        self.assertIn("4", argv)
        self.assertIn("4096M", argv)
        self.assertIn("file=/tmp/disk.qcow2,if=virtio,format=qcow2", argv)
        self.assertTrue(any("readonly=on" in a for a in argv))
        tag = config.qemu_tag(cfg.mounts[0])
        self.assertTrue(any(f"mount_tag={tag}" in a for a in argv))
        self.assertTrue(any("hostfwd=tcp:127.0.0.1:2222-:22" in a for a in argv))
        self.assertIn("-cpu", argv)

    def test_resources_normalised(self):
        cfg = config.SandboxConfig(kind="unkernel", tier="wasm", memory_mb=1024, cpus=3)
        cfg.validate()
        self.assertEqual((cfg.resources.memory_mb, cfg.resources.cpus), (1024, 3))
        self.assertEqual(config.cgroup_limits(cfg)["memory.max"], "1024M")
        self.assertEqual(config.cgroup_limits(cfg)["cpu.max"], "300000 100000")
        self.assertEqual(config.unkernel_options(cfg)["memoryMiB"], 1024)

    def test_network_normalised(self):
        for mode, loopback in (("none", True), ("isolated", True), ("loopback", True),
                               ("host", False), ("egress", False)):
            cfg = config.SandboxConfig(kind="unkernel", tier="wasm",
                                       network=config.Network(mode))
            cfg.validate()
            plan = config.network_plan(cfg)
            self.assertEqual(plan["loopback_only"], loopback, mode)
            self.assertEqual(plan["host_network"], mode == "host")

    def test_mounts_writable_by_default(self):
        m = config.Mount("/src", "/mnt/src")
        self.assertEqual(m.mode, "rw")
        cfg = config.SandboxConfig(kind="qemu", tier="vm", mounts=[m])
        cfg.validate()
        argv = config.qemu_argv(cfg, "d.qcow2")
        self.assertFalse(any("readonly=on" in a for a in argv))

    def test_qemu_mount_commands(self):
        cfg = config.defaults_for("qemu")
        cfg.mounts = [config.Mount("/src", "/mnt/src", "ro"),
                      config.Mount("/out", "/mnt/out", "rw")]
        cmds = config.qemu_mount_commands(cfg)
        self.assertEqual(len(cmds), 2)
        self.assertIn("version=9p2000.L,ro", cmds[0])
        self.assertNotIn("ro", cmds[1].split("trans=virtio")[1].split(" ")[0])
        self.assertIn(config.qemu_tag(cfg.mounts[0]), cmds[0])
        self.assertIn("/mnt/src", cmds[0])

    def test_qemu_network_none(self):
        argv = config.qemu_argv(config.defaults_for("qemu"), "d.qcow2")
        self.assertIn("-nic", argv)
        self.assertIn("none", argv)

    def test_display_plan(self):
        cfg = config.defaults_for("display")
        cfg.network = config.Network("none")
        cfg.ports = [config.Port(8000, 8000)]
        plan = config.display_plan(cfg)
        self.assertEqual(plan["network"], "none")
        self.assertEqual(plan["loopback_ports"][0]["host"], 8000)


if __name__ == "__main__":
    unittest.main()
