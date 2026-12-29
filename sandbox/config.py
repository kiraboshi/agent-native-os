"""One sandbox configuration schema for every isolation backend.

The same JSON document configures an X11 display session, a QEMU guest, or a
wasm Linux kernel (unkernel).  Each backend materialises the part it needs:

    tier      isolation class: same-uid | service-account | wasm | vm
    kind      backend: display | qemu | unkernel
    image     root image / disk (display: unused)
    cpus      vCPUs (qemu -smp, unkernel cpus, display: 0)
    memory_mb guest memory (qemu -m, unkernel memoryMiB)
    mounts    [{host, guest, mode: ro|rw}]  (display: bind mounts, qemu: 9p/virtiofs)
    network   {mode: none|host|egress, allow: [cidr|name]}   (display: netns, qemu: -netdev, unkernel: net backend)
    ports     [{host, guest, proto}]  (qemu hostfwd, unkernel forward, display: loopback)
    env       {NAME: VALUE}  passed into the guest (filtered to what the backend can set)

This module has no third-party dependencies so the controller can import it
without Nix; the Nix package exposes the same JSON as `sandbox.json` in its
store path (see flake.nix) so provisioning and runtime read one document.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field, asdict
from pathlib import Path
from typing import Any

TIERS = ("same-uid", "service-account", "wasm", "vm")
KINDS = ("display", "qemu", "unkernel")
NETWORK_MODES = ("none", "host", "egress")
MOUNT_MODES = ("ro", "rw")


@dataclass
class Mount:
    host: str
    guest: str
    mode: str = "ro"

    def __post_init__(self) -> None:
        if self.mode not in MOUNT_MODES:
            raise ValueError(f"mount mode must be one of {MOUNT_MODES}: {self.mode!r}")


@dataclass
class Port:
    host: int
    guest: int
    proto: str = "tcp"


@dataclass
class Network:
    mode: str = "none"
    allow: list[str] = field(default_factory=list)


@dataclass
class SandboxConfig:
    kind: str
    tier: str
    image: str | None = None
    cpus: int = 1
    memory_mb: int = 512
    mounts: list[Mount] = field(default_factory=list)
    network: Network = field(default_factory=Network)
    ports: list[Port] = field(default_factory=list)
    env: dict[str, str] = field(default_factory=dict)
    name: str = "sandbox"

    def validate(self) -> "SandboxConfig":
        if self.kind not in KINDS:
            raise ValueError(f"kind must be one of {KINDS}: {self.kind!r}")
        if self.tier not in TIERS:
            raise ValueError(f"tier must be one of {TIERS}: {self.tier!r}")
        if self.network.mode not in NETWORK_MODES:
            raise ValueError(f"network.mode must be one of {NETWORK_MODES}")
        if self.kind != "display":
            if not (1 <= self.cpus <= 16):
                raise ValueError("cpus must be 1..16")
            if self.memory_mb < 64:
                raise ValueError("memory_mb must be >= 64")
        for m in self.mounts:
            if m.mode not in MOUNT_MODES:
                raise ValueError(f"mount mode must be one of {MOUNT_MODES}: {m.mode!r}")
        for p in self.ports:
            if not (1 <= p.host <= 65535 and 1 <= p.guest <= 65535):
                raise ValueError(f"port out of range: {p}")
        if self.kind == "unkernel" and self.network.mode == "egress":
            # The wasm spike only ships none|host; egress needs a policy backend.
            pass
        return self

    def to_json(self) -> str:
        return json.dumps(self.to_dict(), indent=2, sort_keys=True) + "\n"

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "SandboxConfig":
        cfg = cls(
            kind=d["kind"],
            tier=d["tier"],
            image=d.get("image"),
            cpus=int(d.get("cpus", 1)),
            memory_mb=int(d.get("memory_mb", 512)),
            mounts=[Mount(**m) for m in d.get("mounts", [])],
            network=Network(**d.get("network", {})),
            ports=[Port(**p) for p in d.get("ports", [])],
            env=dict(d.get("env", {})),
            name=d.get("name", "sandbox"),
        )
        return cfg.validate()

    @classmethod
    def from_file(cls, path: str | Path) -> "SandboxConfig":
        return cls.from_dict(json.loads(Path(path).read_text()))


def defaults_for(kind: str) -> SandboxConfig:
    """Sensible defaults per backend; the starting point for a config file."""
    if kind == "unkernel":
        return SandboxConfig(
            kind="unkernel", tier="wasm", memory_mb=512, cpus=1,
            network=Network(mode="none"),
        )
    if kind == "qemu":
        return SandboxConfig(
            kind="qemu", tier="vm", memory_mb=2048, cpus=2,
            network=Network(mode="none"),
        )
    if kind == "display":
        return SandboxConfig(
            kind="display", tier="same-uid", memory_mb=0, cpus=0,
            network=Network(mode="none"),
        )
    raise ValueError(f"unknown kind {kind!r}")


def main(argv: list[str] | None = None) -> int:
    import argparse

    ap = argparse.ArgumentParser(description="agent-native-os sandbox config")
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("defaults", help="print default config for a backend")
    d.add_argument("kind", choices=KINDS)
    v = sub.add_parser("validate", help="validate a config file")
    v.add_argument("path")
    q = sub.add_parser("qemu-argv", help="print qemu argv for a qemu config")
    q.add_argument("path")
    q.add_argument("--disk", default="disk.qcow2")
    q.add_argument("--no-kvm", action="store_true")
    qm = sub.add_parser("qemu-mounts", help="print guest mount commands (9p)")
    qm.add_argument("path")
    d = sub.add_parser("display-plan", help="print the display-session plan")
    d.add_argument("path")
    a = ap.parse_args(argv)
    if a.cmd == "defaults":
        print(defaults_for(a.kind).to_json(), end="")
        return 0
    if a.cmd == "validate":
        cfg = SandboxConfig.from_file(a.path)
        print(json.dumps({"ok": True, "kind": cfg.kind, "tier": cfg.tier,
                          "name": cfg.name}))
        return 0
    if a.cmd == "qemu-argv":
        cfg = SandboxConfig.from_file(a.path)
        print(json.dumps(qemu_argv(cfg, a.disk, accel=not a.no_kvm), indent=2))
        return 0
    if a.cmd == "qemu-mounts":
        cfg = SandboxConfig.from_file(a.path)
        print(json.dumps(qemu_mount_commands(cfg), indent=2))
        return 0
    if a.cmd == "display-plan":
        cfg = SandboxConfig.from_file(a.path)
        print(json.dumps(display_plan(cfg), indent=2))
        return 0
    return 2




def qemu_tag(m: Mount) -> str:
    """Stable 9p mount tag for a mount (short, no path characters)."""
    import hashlib

    return "ws-" + hashlib.sha256(m.guest.encode()).hexdigest()[:8]


def qemu_mount_commands(cfg: SandboxConfig) -> list[str]:
    """Shell lines a guest runs to mount the configured workspaces (9p)."""
    lines = []
    for m in cfg.mounts:
        opts = "trans=virtio,version=9p2000.L" + (",ro" if m.mode == "ro" else "")
        lines.append(f"mkdir -p {m.guest} && mount -t 9p -o {opts} {qemu_tag(m)} {m.guest}")
    return lines


def qemu_argv(cfg: SandboxConfig, disk: str, *, accel: bool = True,
              display: bool = False, ssh_port: int | None = None,
              vnc: str | None = None, serial: str | None = None) -> list[str]:
    """Materialise a config as a qemu-system-x86_64 command line.

    This is the "one config, many backends" contract for the VM tier: the
    display session and unkernel consume the same document, qemu turns it into
    machine arguments.  qemu is not started here; the spike only proves the
    mapping is total and deterministic.
    """
    if cfg.kind != "qemu":
        raise ValueError(f"not a qemu config: {cfg.kind}")
    cfg.validate()
    args = ["qemu-system-x86_64", "-name", cfg.name, "-machine", "q35"]
    args += ["-enable-kvm", "-cpu", "host"] if accel else ["-cpu", "max"]
    args += ["-smp", str(cfg.cpus), "-m", f"{cfg.memory_mb}M"]
    args += ["-drive", f"file={disk},if=virtio,format=qcow2"]
    for i, m in enumerate(cfg.mounts):
        # 9p (virtfs) works with every distro kernel that has 9p; the guest
        # mounts it with `mount -t 9p -o trans=virtio,version=9p2000.L,ro
        # <tag> <guest>`.  readonly=on is enforced on the QEMU host side.
        args += ["-virtfs", f"local,path={m.host},mount_tag={qemu_tag(m)},security_model=none"
                 + (",readonly=on" if m.mode == "ro" else "")]
    mode = cfg.network.mode
    if mode == "none":
        args += ["-nic", "none"]
    elif mode in ("host", "egress"):
        # egress is the same user-mode NIC; the launcher enforces allow[]
        # (nftables or a proxy) since qemu user-mode has no per-destination filter.
        fwd = [f"hostfwd={p.proto}:127.0.0.1:{p.host}-:{p.guest}" for p in cfg.ports]
        if ssh_port is not None:
            fwd.append(f"hostfwd=tcp:127.0.0.1:{ssh_port}-:22")
        net = "user,id=net0" + ("," + ",".join(fwd) if fwd else "")
        args += ["-netdev", net, "-device", "virtio-net-pci,netdev=net0"]
    if display and vnc:
        args += ["-display", "none", "-vnc", vnc]
    else:
        args += ["-display", "none"]
    if serial:
        args += ["-serial", f"file:{serial}"]
    args += ["-no-reboot"]
    return args


def display_plan(cfg: SandboxConfig) -> dict[str, Any]:
    """Materialise a config as the display-session plan (what the session
    controller would allocate): display number placeholder, loopback ports,
    netns mode, bind mounts.  The Xvfb/Chromium launch itself stays in
    agentctl; this is the shared part."""
    if cfg.kind != "display":
        raise ValueError(f"not a display config: {cfg.kind}")
    cfg.validate()
    return {
        "tier": cfg.tier,
        "network": cfg.network.mode,       # none -> unshared netns with lo only
        "bind_mounts": [{"host": m.host, "guest": m.guest, "mode": m.mode}
                        for m in cfg.mounts],
        "loopback_ports": [{"host": p.host, "guest": p.guest, "proto": p.proto}
                           for p in cfg.ports],
        "env": cfg.env,
    }


if __name__ == "__main__":
    raise SystemExit(main())
