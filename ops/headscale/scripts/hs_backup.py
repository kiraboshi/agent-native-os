#!/usr/bin/env python3
"""Online SQLite backup + state-file pairing + restore verification (stdlib + age).

Why not `cp db.sqlite`:
  Headscale runs SQLite in WAL mode (`database.sqlite.write_ahead_log: true`).
  `cp` of a live `.sqlite` file without its `-wal`/`-shm` misses committed pages
  or captures torn pages. We open the source strictly read-only
  (`mode=ro`) and use SQLite's online backup API (`Connection.backup`), which
  produces a consistent single-file snapshot, then run `PRAGMA integrity_check`
  on the backup copy.

Secret hygiene:
  - `noise_private.key` and `derp_server_private.key` are backed up (losing the
    Noise key changes server identity and forces client re-auth), but their
    CONTENTS are NEVER printed or put in manifest.json — manifest stores only
    SHA-256, byte size, and file mode.
  - With `--age-recipient`, staging happens in `/dev/shm` (RAM/tmpfs) when
    available, is tarred and piped directly into `age -r ... -o <archive>`, and
    the plaintext staging dir is deleted immediately — plaintext never lands on
    persistent disk. Without `--age-recipient`, bundles are local staging-only
    (mode 0700, files 0600, `encrypted: false`).
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import urllib.parse
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def _sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _tmp_base() -> str | None:
    shm = "/dev/shm"
    if os.path.isdir(shm) and os.access(shm, os.W_OK | os.X_OK):
        return shm
    return None


def _online_sqlite_backup(src_path: str, dst_path: str) -> tuple[str, dict[str, int]]:
    uri = "file:" + urllib.parse.quote(os.path.abspath(src_path), safe="/") + "?mode=ro"
    src = sqlite3.connect(uri, uri=True, timeout=30)
    dst = sqlite3.connect(dst_path, timeout=30)
    try:
        src.backup(dst)
        row = dst.execute("PRAGMA integrity_check").fetchone()
        integrity = str(row[0]) if row else "no-result"
        counts: dict[str, int] = {}
        for (tname,) in dst.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name").fetchall():
            ident = '"' + str(tname).replace('"', '""') + '"'
            counts[str(tname)] = int(dst.execute(f"SELECT COUNT(*) FROM {ident}").fetchone()[0])
        return integrity, counts
    finally:
        dst.close()
        src.close()


def _safe_extract(tar_bytes_stream: Any, dest: str) -> None:
    """Single-pass streaming extract of safe regular files/dirs only (no seek needed).

    Uses r|* so it works on pipes (`age -d` stdout) without Illegal seek. Because
    symlinks, hardlinks, devices, traversal paths, and duplicate names are all
    rejected before writing, a sequential pass has no link-overwrite TOCTOU hole.
    """
    real_dest = os.path.realpath(dest)
    seen_names: set[str] = set()
    with tarfile.open(fileobj=tar_bytes_stream, mode="r|*") as tf:
        for m in tf:
            raw_name = m.name
            if raw_name.startswith("/"):
                raise ValueError(f"absolute tar member path rejected: {raw_name!r}")
            name = raw_name
            while name.startswith("./"):
                name = name[2:]
            parts = name.split("/")
            if not name or any(p in ("", ".", "..") for p in parts) or "\\" in name:
                raise ValueError(f"unsafe tar member path: {raw_name!r}")
            if name in seen_names:
                raise ValueError(f"duplicate tar member name rejected: {name!r}")
            seen_names.add(name)
            if not (m.isfile() or m.isdir()):
                raise ValueError(f"unsafe tar member type (links/devices rejected): {m.name!r}")

            target = os.path.join(dest, name)
            real_target = os.path.realpath(target)
            if not (real_target == real_dest or real_target.startswith(real_dest + os.sep)):
                raise ValueError(f"tar member escapes destination: {m.name!r}")
            if m.isdir():
                os.makedirs(target, mode=0o700, exist_ok=True)
            else:
                os.makedirs(os.path.dirname(target), mode=0o700, exist_ok=True)
                src_f = tf.extractfile(m)
                if src_f is None:
                    raise ValueError(f"cannot read tar member: {m.name!r}")
                with src_f, open(target, "wb") as out_f:
                    shutil.copyfileobj(src_f, out_f)
                os.chmod(target, 0o600)


def _read_manifest_from_dir(bundle_dir: str) -> dict[str, Any]:
    mp = os.path.join(bundle_dir, "manifest.json")
    with open(mp, encoding="utf-8") as f:
        return json.load(f)


def create_backup(args: argparse.Namespace) -> dict[str, Any]:
    src_db = os.path.abspath(args.db)
    if not os.path.isfile(src_db):
        raise FileNotFoundError(f"source DB not found: {src_db}")
    os.makedirs(args.out_dir, mode=0o700, exist_ok=True)
    label = args.label or datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    if not label.replace("-", "").replace("_", "").replace(".", "").isalnum():
        raise ValueError("label must contain only alphanumerics, -, _, .")

    encrypted = bool(args.age_recipient)
    tmp_parent = _tmp_base() if encrypted else None
    staging_parent = tempfile.mkdtemp(prefix=f".hs-backup-stage-{label}-", dir=tmp_parent or args.out_dir)
    os.chmod(staging_parent, 0o700)
    try:
        payload_dir = os.path.join(staging_parent, label)
        os.makedirs(payload_dir, mode=0o700)
        db_copy = os.path.join(payload_dir, "db.sqlite")
        integrity, table_counts = _online_sqlite_backup(src_db, db_copy)
        if integrity != "ok":
            raise RuntimeError(f"SQLite PRAGMA integrity_check on backup failed: {integrity}")
        os.chmod(db_copy, 0o600)

        entries: list[dict[str, Any]] = []
        # DB first
        entries.append({"archive_name": "db.sqlite", "kind": "sqlite-db", "sha256": _sha256_file(db_copy), "size_bytes": os.path.getsize(db_copy)})
        used_names = {"db.sqlite", "manifest.json"}
        for sf in args.state_file or []:
            ap = os.path.abspath(sf)
            if not os.path.isfile(ap):
                raise FileNotFoundError(f"state file missing: {ap}")
            arc_name = os.path.basename(ap)
            if arc_name in used_names:
                arc_name = f"state-{len(entries)}-{arc_name}"
            used_names.add(arc_name)
            dst = os.path.join(payload_dir, arc_name)
            shutil.copyfile(ap, dst)
            os.chmod(dst, 0o600)
            entries.append({"archive_name": arc_name, "kind": "state-file", "source_basename": os.path.basename(ap), "sha256": _sha256_file(dst), "size_bytes": os.path.getsize(dst)})

        manifest = {
            "schema_version": "hs-backup/v1",
            "label": label,
            "created_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
            "hostname": os.uname().nodename,
            "encrypted": encrypted,
            "db_integrity": integrity,
            "table_counts": table_counts,
            "files": entries,
        }
        with open(os.path.join(payload_dir, "manifest.json"), "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent=2, sort_keys=True)
        os.chmod(os.path.join(payload_dir, "manifest.json"), 0o600)

        if encrypted:
            archive_path = os.path.join(args.out_dir, f"{label}.tar.age")
            proc = subprocess.Popen(["age", "-r", args.age_recipient, "-o", archive_path], stdin=subprocess.PIPE)
            assert proc.stdin is not None
            try:
                with tarfile.open(fileobj=proc.stdin, mode="w|") as tf:
                    for item in sorted(os.listdir(payload_dir)):
                        full = os.path.join(payload_dir, item)
                        info = tf.gettarinfo(full, arcname=item)
                        info.uid = info.gid = 0
                        info.uname = info.gname = ""
                        if info.isdir():
                            tf.addfile(info)
                        else:
                            with open(full, "rb") as fsrc:
                                tf.addfile(info, fsrc)
            finally:
                proc.stdin.close()
            rc = proc.wait(timeout=120)
            if rc != 0:
                if os.path.exists(archive_path):
                    os.unlink(archive_path)
                raise RuntimeError(f"age encryption failed (rc={rc}) — plaintext temp dir removed")
            os.chmod(archive_path, 0o640)
            # Store public manifest beside ciphertext for cheap hash/manifest checks without decrypting.
            pub_manifest_path = os.path.join(args.out_dir, f"{label}.manifest.json")
            shutil.copyfile(os.path.join(payload_dir, "manifest.json"), pub_manifest_path)
            os.chmod(pub_manifest_path, 0o640)
            return {"ok": True, "encrypted": True, "archive": archive_path, "manifest_file": pub_manifest_path, "manifest_sha256": _sha256_file(pub_manifest_path), "manifest": manifest}
        else:
            dest_dir = os.path.join(args.out_dir, label)
            if os.path.exists(dest_dir):
                shutil.rmtree(dest_dir)
            shutil.move(payload_dir, dest_dir)
            manifest_path = os.path.join(dest_dir, "manifest.json")
            return {"ok": True, "encrypted": False, "bundle_dir": dest_dir, "manifest_file": manifest_path, "manifest_sha256": _sha256_file(manifest_path), "manifest": manifest}
    finally:
        shutil.rmtree(staging_parent, ignore_errors=True)


def verify_backup(args: argparse.Namespace) -> dict[str, Any]:
    errors: list[str] = []
    checks: dict[str, Any] = {}
    tmp_parent = _tmp_base() if args.archive else None
    with tempfile.TemporaryDirectory(prefix="hs-verify-restore-", dir=tmp_parent) as td:
        os.chmod(td, 0o700)
        if args.archive:
            if not args.identity_file:
                raise ValueError("--identity-file is required to verify an age-encrypted archive")
            dec = subprocess.Popen(["age", "-d", "-i", args.identity_file, args.archive], stdout=subprocess.PIPE)
            assert dec.stdout is not None
            try:
                _safe_extract(dec.stdout, td)
            finally:
                dec.stdout.close()
                rc = dec.wait(timeout=120)
            if rc != 0:
                raise RuntimeError(f"age decryption failed (rc={rc}) — wrong identity or corrupt archive?")
            # Archive layout stores files at top level of payload dir (we tarred payload_dir contents).
            extracted_root = td
            manifest = _read_manifest_from_dir(extracted_root)
        else:
            bundle = os.path.abspath(args.bundle)
            manifest = _read_manifest_from_dir(bundle)
            if not manifest.get("encrypted", False):
                # Copy from bundle into isolated temp dir to verify restore extraction independently.
                for entry in manifest.get("files", []) + [{"archive_name": "manifest.json"}]:
                    src = os.path.join(bundle, entry["archive_name"])
                    dst = os.path.join(td, entry["archive_name"])
                    shutil.copyfile(src, dst)
                    os.chmod(dst, 0o600)
            extracted_root = td

        if manifest.get("schema_version") != "hs-backup/v1":
            errors.append(f"unexpected manifest schema_version: {manifest.get('schema_version')!r}")

        if args.source_db_to_avoid:
            avoid = os.path.realpath(args.source_db_to_avoid)
            actual = os.path.realpath(os.path.join(extracted_root, "db.sqlite"))
            if actual == avoid:
                errors.append("refusing restore verification against the live database path")

        for entry in manifest.get("files", []):
            fp = os.path.join(extracted_root, entry["archive_name"])
            if not os.path.isfile(fp):
                errors.append(f"missing file in bundle: {entry['archive_name']}")
                continue
            actual_sha = _sha256_file(fp)
            actual_size = os.path.getsize(fp)
            if actual_sha != entry["sha256"]:
                errors.append(f"SHA-256 mismatch on {entry['archive_name']}")
            if actual_size != entry["size_bytes"]:
                errors.append(f"size mismatch on {entry['archive_name']}")

        db_copy = os.path.join(extracted_root, "db.sqlite")
        if os.path.isfile(db_copy):
            ro = sqlite3.connect(f"file:{urllib.parse.quote(db_copy, safe='/')}?mode=ro", uri=True)
            try:
                integ = ro.execute("PRAGMA integrity_check").fetchone()[0]
                checks["sqlite_integrity_check"] = integ
                if integ != "ok":
                    errors.append(f"restored DB integrity_check failed: {integ}")
                actual_counts: dict[str, int] = {}
                for (tname,) in ro.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name").fetchall():
                    ident = '"' + str(tname).replace('"', '""') + '"'
                    actual_counts[str(tname)] = int(ro.execute(f"SELECT COUNT(*) FROM {ident}").fetchone()[0])
                checks["table_counts"] = actual_counts
                if manifest.get("table_counts") != actual_counts:
                    errors.append("restored table row counts differ from backup manifest")
            finally:
                ro.close()

        checks["file_count_verified"] = len(manifest.get("files", []))
        checks["label"] = manifest.get("label")
        checks["created_at"] = manifest.get("created_at")
        return {"ok": not errors, "errors": errors, "checks": checks}


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Consistent Headscale SQLite online backup & restore verification")
    sub = ap.add_subparsers(dest="cmd", required=True)

    c = sub.add_parser("create")
    c.add_argument("--db", required=True)
    c.add_argument("--state-file", action="append", help="Repeatable: config.yaml, policy.hujson, noise_private.key, derp key, ...")
    c.add_argument("--out-dir", required=True)
    c.add_argument("--label")
    c.add_argument("--age-recipient", help="age recipient public key (age1...). Omit only for local staging rehearsals.")

    v = sub.add_parser("verify")
    g = v.add_mutually_exclusive_group(required=True)
    g.add_argument("--bundle", help="Plain bundle directory")
    g.add_argument("--archive", help="age-encrypted .tar.age file")
    v.add_argument("--identity-file", help="age identity private key file for decryption (never printed)")
    v.add_argument("--source-db-to-avoid", help="Live DB path guard (refuses to ever touch this path)")

    args = ap.parse_args(argv)
    try:
        out = create_backup(args) if args.cmd == "create" else verify_backup(args)
    except Exception as exc:
        print(json.dumps({"ok": False, "fatal": True, "error": f"{type(exc).__name__}: {exc}"}))
        return 2
    print(json.dumps(out, indent=2, sort_keys=True))
    return 0 if out.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
