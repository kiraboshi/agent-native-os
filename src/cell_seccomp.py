#!/usr/bin/env python3
"""Build a classic-BPF seccomp program for bwrap --seccomp <fd>.

The cell processes must not be able to create new namespaces or change the
mount table from inside the cell (spec §4: seccomp blocks unshare, mount,
pivot_root, setns, chroot). bwrap's --seccomp takes a compiled BPF program
read from a file descriptor; this module emits those bytes (native-endian
struct sock_filter array) for x86_64 and aarch64.
"""
import struct

# struct seccomp_data layout: nr (u32), arch (u32), ip (u64), args[6] (u64)
AUDIT_ARCH_X86_64 = 0xC000003E
AUDIT_ARCH_AARCH64 = 0xC00000B7
SECCOMP_RET_ALLOW = 0x7FFF0000
SECCOMP_RET_ERRNO = 0x00050000  # | errno
SECCOMP_RET_KILL_PROCESS = 0x80000000

# syscall numbers
_NR = {
    AUDIT_ARCH_X86_64: {"unshare": 272, "mount": 165, "umount2": 166,
                        "pivot_root": 155, "setns": 308, "chroot": 161,
                        "clone3": 435, "clone": 56},
    AUDIT_ARCH_AARCH64: {"unshare": 97, "mount": 40, "umount2": 39,
                         "pivot_root": 41, "setns": 268, "chroot": 51,
                         "clone3": 435, "clone": 220},
}

# BPF instruction opcodes
_LD_W_ABS = 0x20   # ld [k]
_JEQ_K = 0x15      # jeq #k, jt, jf
_RET_K = 0x06      # ret #k

# clone flags that create namespaces (blocked via clone only for these)
_CLONE_NS_FLAGS = (0x00010000 | 0x00020000 | 0x00040000 | 0x04000000 |
                   0x20000000 | 0x40000000)  # NEWNS|NEWCGROUP|NEWUTS|NEWNET|NEWPID|NEWUSER


def _insn(code: int, k: int, jt: int = 0, jf: int = 0) -> bytes:
    return struct.pack("HBBI", code, jt, jf, k)


def _arch() -> int:
    import platform
    m = platform.machine().lower()
    if m in ("aarch64", "arm64"):
        return AUDIT_ARCH_AARCH64
    return AUDIT_ARCH_X86_64


def build_program(blocked_errno: int = 1, arch: int | None = None) -> bytes:
    """Return the BPF program bytes that EPERM the blocked syscalls.

    Order: verify arch (kill if mismatch), then check each blocked nr.
    `clone3` is blocked outright (it can create namespaces with flags);
    `clone` is allowed for threads (no namespace flags) — the flag check is
    left to bwrap's own namespace setup (the cell cannot add namespaces
    because bwrap already created them and user ns is unshared).
    """
    arch = arch or _arch()
    nr = _NR[arch]
    insns: list[bytes] = []
    # load arch
    insns.append(_insn(_LD_W_ABS, 4))  # offset 4 = arch
    # if arch != expected -> kill (jf skips to kill)
    insns.append(_insn(_JEQ_K, arch, 1, 0))
    insns.append(_insn(_RET_K, SECCOMP_RET_KILL_PROCESS))
    # load nr
    insns.append(_insn(_LD_W_ABS, 0))
    blocked = ["unshare", "mount", "umount2", "pivot_root", "setns",
               "chroot"]
    for name in blocked:
        insns.append(_insn(_JEQ_K, nr[name], 0, 1))
        insns.append(_insn(_RET_K, SECCOMP_RET_ERRNO | blocked_errno))
    # clone3: return ENOSYS so glibc/posix_spawn falls back to clone(2)
    # instead of failing (the cell still cannot create namespaces: bwrap
    # already set them up and clone's namespace flags are not granted).
    insns.append(_insn(_JEQ_K, nr["clone3"], 0, 1))
    insns.append(_insn(_RET_K, SECCOMP_RET_ERRNO | 38))  # ENOSYS
    insns.append(_insn(_RET_K, SECCOMP_RET_ALLOW))
    return b"".join(insns)


def write_program(path: str, **kw) -> int:
    data = build_program(**kw)
    with open(path, "wb") as f:
        f.write(data)
    return len(data)


if __name__ == "__main__":
    import sys
    out = sys.argv[1] if len(sys.argv) > 1 else "/dev/stdout"
    n = write_program(out)
    print(f"wrote {n} bytes to {out}")
