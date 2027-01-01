#!/usr/bin/env python3
"""Cryptographic human-approval gate for Headscale production changes.

Why this design:
  Tool allowlists (`agent-dsl` presets) are NOT sandboxes. If an LLM agent can run
  `bash` on a machine with passwordless root or prod SSH keys, prompt text alone
  cannot stop a mistake or prompt-injection from taking prod down or opening ACLs.
  This gate enforces that NO prod-affecting action can run unless a human has
  asymmetrically signed (Ed25519 via OpenSSL CLI) the EXACT canonical change
  manifest binding:
    - operation (upgrade | rollback | policy-sync | restart)
    - target_version + exact staged binary SHA-256 (for upgrade)
    - exact policy file SHA-256 (for policy-sync / upgrade when policy changes)
    - exact pre-upgrade verified backup manifest SHA-256 (for upgrade / rollback)
    - target host identity (sha256 of /etc/machine-id — prevents replay of a
      staging approval against production)
    - short validity window (issued_at .. expires_at, capped duration)
    - unique run_id checked-and-recorded atomically in a flock'd replay ledger.

  The human's private key NEVER lives on the server or in any agent-readable path
  (or is passphrase-protected and typed by the human into their local TTY).
  Agents only ever handle hashes, metadata, and signature bytes.

Subcommands:
  fingerprint-host                         Print host_id_sha256 (sha256 of stripped machine-id)
  hash-file <path>                         Print SHA-256 hex of file
  pubkey-fingerprint <pubkey.pem>          Print SPKI DER SHA-256 of PEM public key
  sign <manifest.json> --private-key ... --out sig.bin   (run by human on their workstation)
  verify ...                                             (run by root wrapper / CI before applying)
"""

from __future__ import annotations

import argparse
import base64
import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from hujson_util import canonical_bytes

HEX64 = re.compile(r"^[0-9a-f]{64}$")
RUN_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,128}$")
ALLOWED_OPS = {"upgrade", "rollback", "policy-sync", "restart"}
REQUIRED_COMMON = ("schema_version", "operation", "target_version", "run_id", "host_id_sha256", "issued_at", "expires_at")


def _sha256_bytes(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def host_id_sha256(machine_id_file: str = "/etc/machine-id") -> str:
    with open(machine_id_file, "rb") as f:
        data = f.read().strip()
    if not data:
        raise ValueError(f"empty machine-id file: {machine_id_file}")
    return _sha256_bytes(data)


def pubkey_spki_sha256(pubkey_path: str) -> str:
    r = subprocess.run(["openssl", "pkey", "-pubin", "-in", pubkey_path, "-outform", "DER"], capture_output=True, timeout=15)
    if r.returncode != 0:
        raise ValueError(f"openssl pkey failed to read public key {pubkey_path}: {r.stderr.decode(errors='replace')[:200]}")
    return _sha256_bytes(r.stdout)


def _parse_iso(ts: Any) -> datetime | None:
    if not isinstance(ts, str):
        return None
    try:
        dt = datetime.fromisoformat(ts.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    except ValueError:
        return None


def verify_gate(args: argparse.Namespace) -> dict[str, Any]:
    reasons: list[str] = []
    checks: dict[str, Any] = {}
    now = datetime.now(timezone.utc)

    try:
        raw_manifest = open(args.manifest, "rb").read()
        manifest = json.loads(raw_manifest.decode("utf-8"))
    except (OSError, ValueError) as exc:
        return {"approved": False, "reasons": [f"MANIFEST_UNREADABLE: {exc}"], "checks": checks}
    if not isinstance(manifest, dict):
        return {"approved": False, "reasons": ["MANIFEST_NOT_OBJECT"], "checks": checks}

    for k in REQUIRED_COMMON:
        if k not in manifest:
            reasons.append(f"MISSING_FIELD: {k}")

    if manifest.get("schema_version") != "hs-ops-change/v1":
        reasons.append(f"BAD_SCHEMA_VERSION: {manifest.get('schema_version')!r}")

    op = manifest.get("operation")
    if op not in ALLOWED_OPS:
        reasons.append(f"OPERATION_NOT_ALLOWED: {op!r} (must be one of {sorted(ALLOWED_OPS)})")

    run_id = manifest.get("run_id")
    if not isinstance(run_id, str) or not RUN_ID_RE.match(run_id):
        reasons.append("BAD_RUN_ID")

    tv = manifest.get("target_version")
    if not isinstance(tv, str):
        reasons.append("BAD_TARGET_VERSION")

    # Host binding
    try:
        actual_host_sha = host_id_sha256(args.machine_id_file)
        checks["host_match"] = actual_host_sha == manifest.get("host_id_sha256")
        if not checks["host_match"]:
            reasons.append("HOST_MISMATCH (approval was signed for a different machine)")
    except OSError as exc:
        reasons.append(f"HOST_ID_UNREADABLE: {exc}")

    # Time window
    issued = _parse_iso(manifest.get("issued_at"))
    expires = _parse_iso(manifest.get("expires_at"))
    if issued is None or expires is None:
        reasons.append("BAD_TIMESTAMPS: issued_at and expires_at must be ISO-8601 timestamps")
    else:
        age_s = (now - issued).total_seconds()
        ttl_s = (expires - issued).total_seconds()
        remaining_s = (expires - now).total_seconds()
        checks["age_seconds"] = round(age_s, 1)
        checks["remaining_seconds"] = round(remaining_s, 1)
        if age_s < -300:
            reasons.append("ISSUED_IN_FUTURE (>300s clock skew)")
        if age_s > args.max_age_seconds:
            reasons.append(f"APPROVAL_TOO_OLD (age {int(age_s)}s > max {args.max_age_seconds}s)")
        if ttl_s <= 0 or ttl_s > args.max_age_seconds:
            reasons.append(f"BAD_TTL_WINDOW (expires-issued={int(ttl_s)}s must be >0 and <= {args.max_age_seconds}s)")
        if remaining_s <= 0:
            reasons.append("APPROVAL_EXPIRED")

    # Operation-specific artifact bindings (never optional — cannot skip verification).
    bin_sha = manifest.get("binary_sha256", "")
    pol_sha = manifest.get("policy_sha256", "")
    bak_sha = manifest.get("backup_manifest_sha256", "")

    if op == "upgrade":
        if not isinstance(bin_sha, str) or not HEX64.match(bin_sha):
            reasons.append("upgrade requires 64-hex binary_sha256")
        if not args.binary_file:
            reasons.append("upgrade verification requires --binary-file to bind staged artifact")
        if not isinstance(bak_sha, str) or not HEX64.match(bak_sha):
            reasons.append("upgrade requires 64-hex backup_manifest_sha256 of a verified pre-upgrade snapshot")
        if not args.backup_manifest_file:
            reasons.append("upgrade verification requires --backup-manifest-file")

    if op in ("upgrade", "policy-sync") and pol_sha != "":
        if not isinstance(pol_sha, str) or not HEX64.match(pol_sha):
            reasons.append("policy_sha256 must be 64 hex or empty string")

    # Any explicitly supplied artifact file is ALWAYS hash-bound to the signed manifest field,
    # regardless of operation (e.g. rollback also binds binary_sha256).
    if args.policy_file:
        if isinstance(pol_sha, str) and HEX64.match(pol_sha) and os.path.isfile(args.policy_file):
            actual_p = sha256_file(args.policy_file)
            checks["policy_file_match"] = actual_p == pol_sha
            if not checks["policy_file_match"]:
                reasons.append("POLICY_SHA256_MISMATCH with --policy-file")
        else:
            reasons.append("policy_sha256 missing/invalid or --policy-file not found (cannot verify --policy-file binding)")
    elif op == "policy-sync":
        reasons.append("policy-sync verification requires --policy-file bound to manifest.policy_sha256")

    if args.binary_file:
        if isinstance(bin_sha, str) and HEX64.match(bin_sha) and os.path.isfile(args.binary_file):
            actual_b = sha256_file(args.binary_file)
            checks["binary_file_match"] = actual_b == bin_sha
            if not checks["binary_file_match"]:
                reasons.append("BINARY_SHA256_MISMATCH with staged --binary-file")
        else:
            reasons.append("binary_sha256 missing/invalid or --binary-file not found (cannot verify --binary-file binding)")

    if op in ("upgrade", "rollback"):
        if not isinstance(bak_sha, str) or not HEX64.match(bak_sha):
            reasons.append("rollback/upgrade requires 64-hex backup_manifest_sha256")
        if not args.backup_manifest_file:
            reasons.append("rollback/upgrade verification requires --backup-manifest-file")
        elif os.path.isfile(args.backup_manifest_file):
            actual_m = sha256_file(args.backup_manifest_file)
            checks["backup_manifest_match"] = actual_m == bak_sha
            if not checks["backup_manifest_match"]:
                reasons.append("BACKUP_MANIFEST_SHA256_MISMATCH with --backup-manifest-file")
        else:
            reasons.append(f"backup manifest file not found: {args.backup_manifest_file}")

    # Public key pinning & strict filesystem permissions
    pubkey = args.pubkey
    if not pubkey or not os.path.isfile(pubkey):
        reasons.append("PUBKEY_MISSING (pass --pubkey path to human public key PEM)")
    else:
        try:
            actual_pk_sha = pubkey_spki_sha256(pubkey)
            checks["pubkey_spki_sha256"] = actual_pk_sha
            if not args.pubkey_sha256 or actual_pk_sha != args.pubkey_sha256.lower():
                reasons.append("PUBKEY_FINGERPRINT_MISMATCH (not the pinned human key)")
        except (ValueError, subprocess.SubprocessError) as exc:
            reasons.append(f"PUBKEY_INVALID: {exc}")

        if not args.no_strict_perms:
            st = os.stat(pubkey)
            if st.st_uid != 0 or (stat.S_IMODE(st.st_mode) & 0o022) != 0:
                reasons.append("PUBKEY_PERMS_UNSAFE (strict mode requires root-owned pubkey file not writable by group/other)")
            if args.ledger:
                # Ledger or its parent dir must not be group/world writable in strict mode.
                target = args.ledger if os.path.exists(args.ledger) else os.path.dirname(os.path.abspath(args.ledger))
                if os.path.exists(target):
                    stl = os.stat(target)
                    if (stat.S_IMODE(stl.st_mode) & 0o022) != 0:
                        reasons.append("LEDGER_PERMS_UNSAFE (ledger/parent must not be group/world writable in strict mode)")

    # Signature verification via OpenSSL Ed25519
    sig_ok = False
    if not reasons or all("PUBKEY" not in r for r in reasons):
        sig_path = args.signature if args.signature and os.path.isfile(args.signature) else None
        tmp_sig_dir = None
        if not sig_path and args.signature_b64:
            try:
                raw_sig = base64.b64decode(args.signature_b64, validate=True)
                tmp_sig_dir = tempfile.TemporaryDirectory(prefix="hs-sigb64-")
                sig_path = os.path.join(tmp_sig_dir.name, "sig.bin")
                with open(sig_path, "wb") as sf:
                    sf.write(raw_sig)
            except Exception:
                reasons.append("SIGNATURE_B64_INVALID_BASE64")
        if pubkey and os.path.isfile(pubkey) and sig_path and os.path.isfile(sig_path):
            canonical = canonical_bytes(manifest)
            with tempfile.TemporaryDirectory(prefix="hs-approval-verify-") as td:
                cpath = os.path.join(td, "canonical.json")
                with open(cpath, "wb") as f:
                    f.write(canonical)
                try:
                    vr = subprocess.run(
                        ["openssl", "dgst", "-verify", pubkey, "-signature", sig_path, cpath],
                        capture_output=True, text=True, timeout=15,
                    )
                    sig_ok = vr.returncode == 0 and "Verified OK" in (vr.stdout + vr.stderr)
                except subprocess.SubprocessError:
                    sig_ok = False
            checks["signature_valid"] = sig_ok
            if not sig_ok:
                reasons.append("SIGNATURE_INVALID (human signature does not match exact manifest content)")
        elif not tmp_sig_dir:
            reasons.append("SIGNATURE_FILE_MISSING (pass --signature file or --signature-b64)")
        if tmp_sig_dir is not None:
            tmp_sig_dir.cleanup()

    # Atomic replay-ledger check / consume
    replay_seen = False
    ledger_locked_fd = None
    if args.ledger and run_id and isinstance(run_id, str) and RUN_ID_RE.match(run_id):
        if os.path.exists(args.ledger):
            with open(args.ledger, encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        rec = json.loads(line)
                    except ValueError:
                        continue
                    if rec.get("run_id") == run_id:
                        replay_seen = True
                        break
        if replay_seen:
            reasons.append(f"REPLAY_REJECTED: run_id {run_id} already consumed")

        if not reasons and args.mark_consumed:
            os.makedirs(os.path.dirname(os.path.abspath(args.ledger)), mode=0o750, exist_ok=True)
            ledger_locked_fd = open(args.ledger, "a+", encoding="utf-8")
            fcntl.flock(ledger_locked_fd.fileno(), fcntl.LOCK_EX)
            ledger_locked_fd.seek(0)
            for line in ledger_locked_fd.read().splitlines():
                try:
                    rec = json.loads(line)
                except ValueError:
                    continue
                if rec.get("run_id") == run_id:
                    reasons.append(f"REPLAY_REJECTED (under lock): run_id {run_id} already consumed")
                    break
            if not reasons:
                ledger_locked_fd.seek(0, os.SEEK_END)
                ledger_locked_fd.write(json.dumps({"run_id": run_id, "consumed_at": now.isoformat().replace("+00:00", "Z"), "operation": op, "target_version": tv}) + "\n")
                ledger_locked_fd.flush()
                os.fsync(ledger_locked_fd.fileno())

    approved = not reasons
    if ledger_locked_fd is not None:
        fcntl.flock(ledger_locked_fd.fileno(), fcntl.LOCK_UN)
        ledger_locked_fd.close()

    return {
        "approved": approved,
        "reasons": reasons,
        "checks": checks,
        "manifest_summary": {"operation": op, "target_version": tv, "run_id": run_id, "expires_at": manifest.get("expires_at")},
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Human-signed change approval gate (Ed25519 via OpenSSL)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    fh = sub.add_parser("fingerprint-host")
    fh.add_argument("--machine-id-file", default="/etc/machine-id")

    hf = sub.add_parser("hash-file")
    hf.add_argument("path")

    pf = sub.add_parser("pubkey-fingerprint")
    pf.add_argument("pubkey")

    sg = sub.add_parser("sign")
    sg.add_argument("manifest")
    sg.add_argument("--private-key", required=True)
    sg.add_argument("--out", required=True, help="Output raw binary signature file")

    vr = sub.add_parser("verify")
    vr.add_argument("--manifest", required=True)
    vr.add_argument("--signature", help="Raw binary signature file")
    vr.add_argument("--signature-b64", help="Base64-encoded detached signature (reviewable text in git)")
    vr.add_argument("--pubkey", required=True)
    vr.add_argument("--pubkey-sha256", required=True, help="Pinned SPKI DER SHA-256 fingerprint of the human public key")
    vr.add_argument("--binary-file", help="Staged release binary to hash-verify")
    vr.add_argument("--policy-file", help="Policy file to hash-verify")
    vr.add_argument("--backup-manifest-file", help="Pre-upgrade backup manifest.json to hash-verify")
    vr.add_argument("--ledger", help="JSONL replay ledger path (flock protected)")
    vr.add_argument("--mark-consumed", action="store_true", help="Atomically record run_id in ledger on success")
    vr.add_argument("--max-age-seconds", type=int, default=3600, help="Max approval age & TTL in seconds (default 1h)")
    vr.add_argument("--machine-id-file", default="/etc/machine-id")
    vr.add_argument("--no-strict-perms", action="store_true", help="Skip root-owned file checks (isolated tests only)")

    args = ap.parse_args(argv)
    try:
        if args.cmd == "fingerprint-host":
            print(host_id_sha256(args.machine_id_file))
            return 0
        if args.cmd == "hash-file":
            print(sha256_file(args.path))
            return 0
        if args.cmd == "pubkey-fingerprint":
            print(pubkey_spki_sha256(args.pubkey))
            return 0
        if args.cmd == "sign":
            m = json.load(open(args.manifest, encoding="utf-8"))
            canonical = canonical_bytes(m)
            with tempfile.TemporaryDirectory(prefix="hs-sign-") as td:
                cpath = os.path.join(td, "canonical.json")
                with open(cpath, "wb") as f:
                    f.write(canonical)
                sr = subprocess.run(["openssl", "dgst", "-sign", args.private_key, "-out", args.out, cpath], capture_output=True, text=True, timeout=15)
                if sr.returncode != 0:
                    print(json.dumps({"ok": False, "error": sr.stderr[-300:]}))
                    return 1
            os.chmod(args.out, 0o644)
            pk_fp = ""
            pub_r = subprocess.run(["openssl", "pkey", "-in", args.private_key, "-pubout", "-outform", "DER"], capture_output=True, timeout=15)
            if pub_r.returncode == 0:
                pk_fp = _sha256_bytes(pub_r.stdout)
            print(json.dumps({"ok": True, "signature_file": args.out, "manifest_canonical_sha256": _sha256_bytes(canonical), "pubkey_spki_sha256": pk_fp}, indent=2))
            return 0
        # verify
        res = verify_gate(args)
        print(json.dumps(res, indent=2, sort_keys=True))
        return 0 if res["approved"] else 1
    except Exception as exc:
        print(json.dumps({"approved": False, "ok": False, "error": f"{type(exc).__name__}: {exc}"}))
        return 2


if __name__ == "__main__":
    sys.exit(main())
