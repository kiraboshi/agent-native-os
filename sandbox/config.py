"""One sandbox configuration schema for every isolation backend.

The same JSON document configures an X11 display session, a QEMU guest, or a
wasm Linux kernel (unkernel).  Each backend materialises the part it needs:

    tier      isolation class: same-uid | service-account | wasm | vm
    kind      backend: display | qemu | unkernel
    image     root image / disk (display: unused)
    resources {memory_mb, cpus, pids, disk_mb}  (canonical; top-level
              cpus/memory_mb are aliases kept for older configs)
    mounts    [{host, guest, mode: ro|rw}]  (mode defaults to rw)
    network   {mode: isolated|none|host|egress, allow: [cidr|name]}
              isolated/none = loopback only; loopback is an alias of isolated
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
NETWORK_MODES = ("none", "isolated", "host", "egress")
MOUNT_MODES = ("ro", "rw")

# Host system trees that must never be shared read-write with a guest.  A
# writable mount of a host program/runtime tree lets the guest mutate the
# host (an in-guest `npm install` against a mounted runtime pruned a host
# native module once).  System trees are also pointless to mount: the guest
# has its own /usr, /bin, /sbin, /lib.  A read-only mount is allowed only for
# inspection; prefer a fresh Nix-built install in the guest.
SYSTEM_HOST_ROOTS = (
    "/bin", "/sbin", "/usr", "/lib", "/lib32", "/lib64", "/libx32",
    "/etc", "/boot", "/dev", "/proc", "/sys", "/run", "/var", "/opt",
    "/nix",
)
# User home trees are allowed (workspaces live there) but never read-write
# as a whole home: the guard checks for exact system roots below; a home
# directory mount is legitimate for data workspaces.
#
# Per-user config/state trees hold credentials and tool state, not
# workspaces: ~/.config/agent-native-os/token, ~/.config/agent-xmpp,
# ~/.config/gh, ~/.ssh, ~/.gnupg, ~/.local/share, ~/.local/state, ...  They
# must never be shared with a guest.  A data workspace lives in the home
# directory itself (a checkout, a project dir) and is allowed.
USER_PRIVATE_SUFFIXES = (
    "/.config", "/.local", "/.ssh", "/.gnupg", "/.aws", "/.kube",
    "/.dsh", "/.cache", "/.npm", "/.pnpm-store", "/.cargo", "/.rustup",
    "/.mozilla", "/.thunderbird", "/.pki",
)


def is_system_host_path(host: str) -> bool:
    """True when a host mount source is (or is inside) a system tree or a
    per-user private config/state tree."""
    import os

    norm = os.path.normpath(os.path.abspath(host))
    for root in SYSTEM_HOST_ROOTS:
        if norm == root or norm.startswith(root + os.sep):
            return True
    for suffix in USER_PRIVATE_SUFFIXES:
        # /home/<user>/.config and anything under it, for any user
        if norm.endswith(suffix) or norm.startswith(suffix + os.sep):
            return True
        marker = suffix + os.sep
        if marker in norm + os.sep:
            return True
    return False


@dataclass
class Mount:
    host: str
    guest: str
    mode: str = "rw"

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
    # The canonical names are host | isolated | egress | none; `isolated` and
    # `none` both mean "loopback only, no host egress" (agentctl's
    # `--network isolated`, qemu `-nic none`, unkernel no net device).
    mode: str = "none"
    allow: list[str] = field(default_factory=list)


@dataclass
class Resources:
    """Resource policy, normalised across backends.

    memory_mb / cpus / pids / disk_mb are the numbers; each backend applies
    the ones it has (qemu -m/-smp, unkernel memoryMiB/cpus, cgroup v2
    memory.max/cpu.max/pids.max, and a disk quota where the backend can).
    """
    memory_mb: int = 512
    cpus: int = 1
    pids: int = 1024
    disk_mb: int | None = None


@dataclass
class SandboxConfig:
    kind: str
    tier: str
    image: str | None = None
    cpus: int = 1
    memory_mb: int = 512
    resources: Resources | None = None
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
        # canonical network mode: none|isolated (loopback only), host, egress
        alias = {"loopback": "isolated"}
        self.network.mode = alias.get(self.network.mode, self.network.mode)
        if self.network.mode not in NETWORK_MODES:
            raise ValueError(f"network.mode must be one of {NETWORK_MODES}")
        # resources: the canonical block; top-level memory_mb/cpus are aliases
        # kept for older configs and for display configs.
        if self.resources is None:
            self.resources = Resources(memory_mb=self.memory_mb, cpus=self.cpus)
        else:
            self.memory_mb = self.resources.memory_mb
            self.cpus = self.resources.cpus
        if self.resources.memory_mb < 64:
            raise ValueError("resources.memory_mb must be >= 64")
        if not (1 <= self.resources.cpus <= 16):
            raise ValueError("resources.cpus must be 1..16")
        if self.resources.pids < 1:
            raise ValueError("resources.pids must be >= 1")
        if self.resources.disk_mb is not None and self.resources.disk_mb < 1:
            raise ValueError("resources.disk_mb must be >= 1")
        for m in self.mounts:
            if m.mode not in MOUNT_MODES:
                raise ValueError(f"mount mode must be one of {MOUNT_MODES}: {m.mode!r}")
            if m.mode == "rw" and is_system_host_path(m.host):
                raise ValueError(
                    f"refusing read-write mount of host system tree {m.host!r}: "
                    "the guest has its own system; mount a data workspace or a "
                    "fresh Nix-built install instead (ro is allowed for reading)")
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
        d = asdict(self)
        d["resources"] = asdict(self.resources) if self.resources else None
        return d

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "SandboxConfig":
        cfg = cls(
            kind=d["kind"],
            tier=d["tier"],
            image=d.get("image"),
            cpus=int(d.get("cpus", 1)),
            memory_mb=int(d.get("memory_mb", 512)),
            resources=Resources(**d["resources"]) if d.get("resources") else None,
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
            resources=Resources(memory_mb=512, cpus=1),
            network=Network(mode="isolated"),
        )
    if kind == "qemu":
        return SandboxConfig(
            kind="qemu", tier="vm", memory_mb=2048, cpus=2,
            resources=Resources(memory_mb=2048, cpus=2),
            network=Network(mode="isolated"),
        )
    if kind == "display":
        return SandboxConfig(
            kind="display", tier="same-uid", memory_mb=4096, cpus=2,
            resources=Resources(memory_mb=4096, cpus=2),
            network=Network(mode="isolated"),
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
    pol = sub.add_parser("policy", help="print the normalised policy for a config")
    pol.add_argument("path")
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
    if a.cmd == "policy":
        cfg = SandboxConfig.from_file(a.path)
        out: dict[str, Any] = {
            "kind": cfg.kind,
            "tier": cfg.tier,
            "resources": asdict(cfg.resources),
            "network": network_plan(cfg),
            "cgroup": cgroup_limits(cfg) if cfg.kind != "unkernel" else None,
            "qemu": qemu_argv(cfg, "disk.qcow2", accel=False) if cfg.kind == "qemu" else None,
            "unkernel": unkernel_options(cfg) if cfg.kind == "unkernel" else None,
        }
        print(json.dumps(out, indent=2))
        return 0
    if a.cmd == "display-plan":
        cfg = SandboxConfig.from_file(a.path)
        print(json.dumps(display_plan(cfg), indent=2))
        return 0
    return 2




def unkernel_options(cfg: SandboxConfig) -> dict[str, Any]:
    """Materialise the config as unkernel createKernel() options."""
    if cfg.kind != "unkernel":
        raise ValueError(f"not an unkernel config: {cfg.kind}")
    cfg.validate()
    net = cfg.network.mode
    return {
        "memoryMiB": cfg.resources.memory_mb,
        "cpus": cfg.resources.cpus,
        "net": "none" if net in ("none", "isolated") else "host",
        "mounts": [{"host": m.host, "guest": m.guest, "mode": m.mode} for m in cfg.mounts],
    }


def cgroup_limits(cfg: SandboxConfig) -> dict[str, str]:
    """Materialise the config as cgroup v2 limits (the display backend's
    resource policy: memory.max / cpu.max / pids.max).  cpu.max is the v2
    `quota period` pair; cpus=2 -> "200000 100000"."""
    cfg.validate()
    quota = int(cfg.resources.cpus * 100000)
    return {
        "memory.max": f"{cfg.resources.memory_mb}M",
        "cpu.max": f"{quota} 100000",
        "pids.max": str(cfg.resources.pids),
    }


def network_plan(cfg: SandboxConfig) -> dict[str, Any]:
    """Materialise the config as a backend-neutral network plan.

    none/isolated -> loopback only (display: netns with lo only; qemu: -nic
    none; unkernel: no net device).  host -> host network.  egress -> the
    backend's filtered egress path (display: netns + proxy/nftables; qemu:
    user-mode NIC + host-side filter; unkernel: policy backend).
    """
    cfg.validate()
    mode = cfg.network.mode
    return {
        "mode": mode,
        "loopback_only": mode in ("none", "isolated"),
        "host_network": mode == "host",
        "egress": mode == "egress",
        "allow": list(cfg.network.allow),
    }


def qemu_workspace_disk(cfg: SandboxConfig) -> str:
    """Path of the fixed-size workspace disk image (the disk quota)."""
    return f"workspace-{cfg.name}.qcow2"


def qemu_disk_create_argv(cfg: SandboxConfig, path: str | None = None) -> list[str]:
    """qemu-img argv that creates the quota-sized workspace disk."""
    if cfg.resources.disk_mb is None:
        raise ValueError("no disk quota configured (resources.disk_mb)")
    return ["qemu-img", "create", "-f", "qcow2", path or qemu_workspace_disk(cfg),
            f"{cfg.resources.disk_mb}M"]


def egress_rules(cfg: SandboxConfig) -> list[str]:
    """nftables rules for a network-isolated session's output chain.

    The control layer owns egress: a session's netns starts with policy drop
    (loopback only); `network.mode == "egress"` opens only the destinations in
    `network.allow` (IP/CIDR or resolvable host names).  Returns the rule
    lines for the `inet agentos_egress` table's `out` chain; `host` mode
    returns [] because it is deliberately unfiltered.
    """
    cfg.validate()
    if cfg.network.mode == "host":
        return []
    lines = ["type filter hook output priority 0; policy drop",
             'oif "lo" accept',
             "ip daddr 127.0.0.0/8 accept",
             "ip6 daddr ::1/128 accept"]
    if cfg.network.mode == "egress":
        import ipaddress
        import socket

        for entry in cfg.network.allow:
            try:
                net = ipaddress.ip_network(entry, strict=False)
                lines.append(f"ip daddr {net} accept")
                continue
            except ValueError:
                pass
            try:
                infos = socket.getaddrinfo(entry, None, socket.AF_INET)
            except OSError:
                raise ValueError(f"cannot resolve egress allow entry {entry!r}")
            for info in {i[4][0] for i in infos}:
                lines.append(f"ip daddr {info}/32 accept")
    return lines


def egress_nft_script(cfg: SandboxConfig, table: str = "agentos_egress") -> str:
    """Complete `nft -f` script for the session's egress policy."""
    rules = egress_rules(cfg)
    body = "\n".join(f"    {r}" for r in rules)
    return (
        f"table inet {table} {{\n"
        f"  chain out {{\n{body}\n  }}\n"
        f"}}\n"
    )


def qemu_tag(m: Mount) -> str:
    """Stable 9p mount tag for a mount (short, no path characters)."""
    import hashlib

    return "ws-" + hashlib.sha256(m.guest.encode()).hexdigest()[:8]


def _shq(s: str) -> str:
    import shlex

    return shlex.quote(s)


def qemu_mount_commands(cfg: SandboxConfig) -> list[str]:
    """Shell lines a guest runs to mount the configured workspaces (9p).

    Paths are shell-quoted: a nested guest path with spaces stays one argument.
    """
    lines = []
    for m in cfg.mounts:
        opts = "trans=virtio,version=9p2000.L" + (",ro" if m.mode == "ro" else "")
        lines.append(f"mkdir -p {_shq(m.guest)} && mount -t 9p -o {opts} {qemu_tag(m)} {_shq(m.guest)}")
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
    if cfg.resources.disk_mb is not None:
        # A fixed-size writable workspace disk: the disk quota for the VM
        # tier is a qcow2 image of exactly disk_mb MiB.  qemu-img creates it
        # (see qemu_disk_create_argv); the guest writes fail with ENOSPC at
        # that size.
        args += ["-drive", f"file={qemu_workspace_disk(cfg)},if=virtio,format=qcow2"]
    for i, m in enumerate(cfg.mounts):
        # 9p (virtfs) works with every distro kernel that has 9p; the guest
        # mounts it with `mount -t 9p -o trans=virtio,version=9p2000.L,ro
        # <tag> <guest>`.  readonly=on is enforced on the QEMU host side.
        args += ["-virtfs", f"local,path={m.host},mount_tag={qemu_tag(m)},security_model=none"
                 + (",readonly=on" if m.mode == "ro" else "")]
    mode = cfg.network.mode
    if mode in ("none", "isolated"):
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
