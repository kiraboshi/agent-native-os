#!/usr/bin/env python3
"""Synthetically reproduce cell mount ordering (--ro-bind parent plus --dir children).

Touches ONLY disposable decoy files created by this script inside its own temporary
directory (never reads real cell state dirs). Exits 0 when the toy mount namespace
ran and reports what the mount namespace could see so either behaviour (vulnerable
or hardened mounting strategy) is visible.

Usage:
  python3 docs/research/fixtures/repro_sibling_mount_visibility.py
  python3 docs/research/fixtures/repro_sibling_mount_visibility.py --require-hidden
"""
from __future__ import annotations
import argparse
import tempfile
from pathlib import Path
import shutil
import subprocess


def run_case(with_tmpfs_over_parent: bool) -> tuple[int, str]:
    base = tempfile.mkdtemp(prefix="toy-cells-mount-")
    try:
        checkout = Path(base) / "checkout"
        parent = checkout / "cells"
        (parent / "mine").mkdir(parents=True)
        (parent / "sibling-a").mkdir(parents=True)
        (parent / "sibling-a" / "token.txt").write_text("TOY_SIBLING_TOKEN_VALUE", encoding="utf-8")
        (parent / "mine").chmod(0o700)
        p_str = str(parent.resolve())
        ck_str = str(checkout.resolve())
        mine_str = str((Path(p_str) / "mine").resolve())

        args = [
            "bwrap", "--unshare-user", "--die-with-parent",
            "--ro-bind", "/", "/", "--tmpfs", "/tmp",
            "--ro-bind", ck_str, ck_str,
        ]
        if with_tmpfs_over_parent:
            # Place the empty tmpfs over the entire cells directory AFTER checkout ro-bind,
            # then bind only this cell's own subdirectory into the clean parent.
            args += ["--tmpfs", p_str]
        else:
            # Replicates --dir chain before --bind own cell dir:
            cur = ""
            mine_parts = [seg for seg in mine_str.split("/") if seg][:-1]
            for part in mine_parts:
                cur = cur + "/" + part
                args += ["--perms", "0755", "--dir", cur]
        args += ["--bind", mine_str, mine_str]
        cmd = args + [
            "--", "/bin/sh", "-c",
            'if [ -f "$1/sibling-a/token.txt" ]; then cat "$1/sibling-a/token.txt"; else echo "ABSENT"; fi',
            "repro", p_str,
        ]
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        return r.returncode, r.stdout.strip()
    finally:
        shutil.rmtree(base, ignore_errors=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--require-hidden", action="store_true")
    cli = ap.parse_args()
    if shutil.which("bwrap") is None:
        print("SKIP: bwrap not installed")
        return 0
    rc_plain, view_plain = run_case(False)
    rc_fix, view_fix = run_case(True)
    print("plain current mount ordering rc=", rc_plain, "saw:", repr(view_plain))
    print("with --tmpfs over cells parent ordering rc=", rc_fix, "saw:", repr(view_fix))
    if cli.require_hidden:
        return 0 if (rc_fix == 0 and view_fix == "ABSENT") else 1
    return 0 if (rc_plain == 0 and rc_fix == 0 and view_fix == "ABSENT") else 1


if __name__ == "__main__":
    raise SystemExit(main())
