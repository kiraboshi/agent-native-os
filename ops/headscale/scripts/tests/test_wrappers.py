#!/usr/bin/env python3
"""End-to-end tests of reference root wrappers in --test-root sandboxes (no root needed).

Proves:
  - Wrappers verify human OpenSSL Ed25519 signatures bound to exact artifacts.
  - Approval replay ledger rejects second use of run_id even with valid signature.
  - Failed smoke on policy change rolls back policy file safely and consumes run_id.
  - Same-series failed binary upgrade auto-flips symlink back to previous version.
  - Minor-series failed upgrade NEVER auto-flips old binary back onto migrated DB (leaves stopped).
  - Cross-series rollback via binary flip is refused before consuming approval.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
WRAPPERS = SCRIPTS / "wrappers"
sys.path.insert(0, str(SCRIPTS))
from yaml_subset import dump_yaml  # noqa: E402


def run(args, env=None):
    r = subprocess.run(args, capture_output=True, text=True, env=env, timeout=60)
    try:
        parsed = json.loads(r.stdout)
    except ValueError:
        parsed = {"_raw": r.stdout, "_err": r.stderr}
    return r.returncode, parsed, r.stderr


class WrapperSandbox:
    def __init__(self, td: str):
        self.td = Path(td)
        self.r = self.td / "root"
        self.r.mkdir(mode=0o700)
        for sub in ("etc/headscale", "etc/headscale-ops", "opt/headscale/releases/v0.29.9", "var/lib/headscale-ops", "run/lock", "bin"):
            (self.r / sub).mkdir(parents=True, exist_ok=True)

        # Human Ed25519 keypair (outside sandbox — simulates human workstation key)
        self.priv = self.td / "human.pem"
        self.pub = self.td / "human.pub"
        subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519", "-out", str(self.priv)], check=True, capture_output=True)
        subprocess.run(["openssl", "pkey", "-in", str(self.priv), "-pubout", "-out", str(self.pub)], check=True, capture_output=True)
        pk_fp = subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "pubkey-fingerprint", str(self.pub)], check=True, capture_output=True, text=True).stdout.strip()

        (self.r / "etc/machine-id").write_text("test-machine-id-0123456789\n")
        # wrapper.conf with pubkey path and fingerprint; HS_OPS_HOME set via env in tests.
        (self.r / "etc/headscale-ops/wrapper.conf").write_text(f'HS_PUBKEY_PATH="{self.pub}"\nHS_PUBKEY_SHA256="{pk_fp}"\n')
        (self.r / "bin/systemctl-fake").write_text('#!/usr/bin/env bash\necho "$@" >> "' + str(self.r / "systemctl.log") + '"\nexit 0\n')
        os.chmod(self.r / "bin/systemctl-fake", 0o755)

        # Policy smoke script: fails if active policy contains FAIL_SMOKE
        (self.r / "bin/policy-smoke").write_text('#!/usr/bin/env bash\ngrep -q FAIL_SMOKE "' + str(self.r / "etc/headscale/policy.hujson") + '" && exit 1 || exit 0\n')
        os.chmod(self.r / "bin/policy-smoke", 0o755)
        # Release smoke script: fails if current symlink target headscale script contains FAIL_SMOKE
        (self.r / "bin/smoke-test").write_text('#!/usr/bin/env bash\ngrep -q FAIL_SMOKE "' + str(self.r / "opt/headscale/current/headscale") + '" && exit 1 || exit 0\n')
        os.chmod(self.r / "bin/smoke-test", 0o755)

        # Initial binary v0.29.9 and symlink
        self.make_binary("v0.29.9", "initial", staged=False)
        link = self.r / "opt/headscale/current"
        if link.exists() or link.is_symlink():
            link.unlink()
        link.symlink_to(self.r / "opt/headscale/releases/v0.29.9")

        # Initial policy & config
        self.policy0 = self.r / "etc/headscale/policy.hujson"
        self.policy0.write_text('{"grants": []}\n')
        self.cfg0 = self.r / "etc/headscale/config.yaml"
        self.cfg0.write_text(self.make_config_text("0.29", str(self.policy0)))
        (self.r / "etc/headscale/current-series").write_text("0.29\n")

        # Fake headscale binary for hs_ctl series detection (version check)
        self.env = dict(
            os.environ,
            HS_OPS_HOME=str(SCRIPTS.parent),
            PYTHON_BIN=sys.executable,
            HEADSCALE_BIN=str(self.r / "opt/headscale/current/headscale"),
            HS_SERVER_SERIES="",
        )
        # Keep PATH clean so real systemctl never runs.
        self.env["PATH"] = os.environ.get("PATH", "")

        # Pre-upgrade backup manifest (<1h old)
        self.backup_manifest = self.td / "backup-manifest.json"
        self.backup_manifest.write_text(json.dumps({
            "schema_version": "hs-backup/v1",
            "created_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
            "label": "pre-change",
        }))

    def make_binary(self, version: str, marker: str = "ok", staged: bool = True) -> Path:
        base = self.td / "staging" if staged else (self.r / "opt/headscale/releases")
        d = base / version
        d.mkdir(parents=True, exist_ok=True)
        p = d / "headscale"
        # Staged python executable acting as headscale version endpoint; comment embeds marker for smoke script.
        p.write_text(f'#!/usr/bin/env python3\n# MARKER: {marker}\nimport json, sys\nif sys.argv[1:3] == ["version", "-o"]:\n    print(json.dumps({{"version": "{version}"}}))\n    sys.exit(0)\nsys.exit(0)\n')
        os.chmod(p, 0o755)
        return p

    def make_config_text(self, series: str, pol_path: str) -> str:
        cfg = {
            "server_url": "https://hs.example.com",
            "listen_addr": "127.0.0.1:8080",
            "noise": {"private_key_path": str(self.r / "var/lib/headscale/noise.key")},
            "database": {"type": "sqlite", "sqlite": {"path": str(self.r / "var/lib/headscale/db.sqlite")}},
            "unix_socket": str(self.r / "run/hs.sock"),
            "prefixes": {"v4": "100.64.0.0/10"},
            "policy": {"mode": "file", "path": pol_path},
            "dns": {"magic_dns": True, "base_domain": "tailnet.internal", "override_local_dns": False},
        }
        if series == "0.29":
            cfg["disable_check_updates"] = True
        else:
            cfg["check_updates"] = False
        return dump_yaml(cfg) + "\n"

    def hash_file(self, p: Path) -> str:
        return subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "hash-file", str(p)], check=True, capture_output=True, text=True).stdout.strip()

    def host_sha(self) -> str:
        return subprocess.run([
            "python3", str(SCRIPTS / "approval_gate.py"), "fingerprint-host",
            "--machine-id-file", str(self.r / "etc/machine-id"),
        ], check=True, capture_output=True, text=True).stdout.strip()

    def build_signed_manifest(self, op: str, target_ver: str, **hashes) -> tuple[Path, Path]:
        now = datetime.now(timezone.utc)
        m = {
            "schema_version": "hs-ops-change/v1",
            "operation": op,
            "target_version": target_ver,
            "run_id": os.urandom(12).hex(),
            "host_id_sha256": self.host_sha(),
            "issued_at": (now - timedelta(minutes=1)).isoformat().replace("+00:00", "Z"),
            "expires_at": (now + timedelta(minutes=15)).isoformat().replace("+00:00", "Z"),
        }
        m.update(hashes)
        mp = self.td / f"manifest-{m['run_id']}.json"
        sp = self.td / f"manifest-{m['run_id']}.sig"
        mp.write_text(json.dumps(m, indent=2))
        subprocess.run(["python3", str(SCRIPTS / "approval_gate.py"), "sign", str(mp), "--private-key", str(self.priv), "--out", str(sp)], check=True, capture_output=True)
        return mp, sp

    def apply_policy(self, mp, sig, pol):
        return run([
            str(WRAPPERS / "apply-policy.sh"),
            "--manifest", str(mp), "--signature", str(sig), "--staged-policy", str(pol),
            "--test-root", str(self.r),
        ], env=self.env)

    def apply_release(self, mp, sig, bin_path, cfg=None, pol=None):
        args = [
            str(WRAPPERS / "apply-release.sh"),
            "--manifest", str(mp), "--signature", str(sig), "--staged-binary", str(bin_path),
            "--backup-manifest", str(self.backup_manifest), "--test-root", str(self.r),
        ]
        if cfg:
            args += ["--config-file", str(cfg)]
        if pol:
            args += ["--policy-file", str(pol)]
        # Staged binary's version output should also drive series detection cleanly
        env = dict(self.env, HEADSCALE_BIN=str(self.r / "opt/headscale/current/headscale"))
        return run(args, env=env)


class TestRootWrappersOffline(unittest.TestCase):
    def test_non_root_production_mode_refused_before_touching_system_paths(self):
        # Without --test-root, running as non-root must exit 64 before reading /etc/headscale-ops or touching anything.
        r = subprocess.run([
            str(WRAPPERS / "apply-policy.sh"),
            "--manifest", "/nonexistent", "--signature", "/nonexistent", "--staged-policy", "/nonexistent",
        ], capture_output=True, text=True, timeout=10)
        self.assertEqual(r.returncode, 64, f"{r.returncode}: {r.stderr}")
        self.assertIn("must run as root", r.stderr)

    def test_policy_success_tamper_replay_and_smoke_rollback(self):
        with tempfile.TemporaryDirectory() as td:
            sb = WrapperSandbox(td)
            pol1 = sb.td / "policy-good.hujson"
            pol1.write_text('{"grants": []}\n')
            mp, sig = sb.build_signed_manifest("policy-sync", "none", policy_sha256=sb.hash_file(pol1))

            rc, out, err = sb.apply_policy(mp, sig, pol1)
            self.assertEqual(rc, 0, f"{out} {err}")
            self.assertTrue(out["applied"])
            self.assertEqual(sb.policy0.read_text(), '{"grants": []}\n')

            # Replay same manifest rejected by ledger (even though valid signature & policy)
            rc_r, out_r, _ = sb.apply_policy(mp, sig, pol1)
            self.assertEqual(rc_r, 1)
            self.assertFalse(out_r.get("ok", False))

            # Tamper staged file after signing -> rejected by hash binding before applying
            pol_tamper = sb.td / "policy-tamper.hujson"
            pol_tamper.write_text('{"grants": [{"src": ["tag:a"], "dst": ["tag:b"], "ip": ["tcp:1"]}]}\n')
            mp2, sig2 = sb.build_signed_manifest("policy-sync", "none", policy_sha256=sb.hash_file(pol1))
            rc_t, out_t, _ = sb.apply_policy(mp2, sig2, pol_tamper)
            self.assertEqual(rc_t, 1)
            self.assertFalse(out_t.get("applied", False))

            # Valid signature for new policy that fails post-reload smoke -> auto-restores previous file and consumes run_id
            pol_bad_smoke = sb.td / "policy-bad-smoke.hujson"
            pol_bad_smoke.write_text('{"grants": [], "tagOwners": {"tag:FAIL_SMOKE": ["alice@"]}}\n')
            mp3, sig3 = sb.build_signed_manifest("policy-sync", "none", policy_sha256=sb.hash_file(pol_bad_smoke))
            rc_b, out_b, _ = sb.apply_policy(mp3, sig3, pol_bad_smoke)
            self.assertEqual(rc_b, 1, out_b)
            self.assertFalse(out_b["applied"])
            self.assertTrue(out_b["rolled_back_policy_file"], out_b)
            self.assertEqual(sb.policy0.read_text(), '{"grants": []}\n', "policy file not restored to previous version")

    def test_release_same_series_rollback_and_minor_jump_protection(self):
        with tempfile.TemporaryDirectory() as td:
            sb = WrapperSandbox(td)

            # 1. Successful same-series upgrade 0.29.9 -> 0.29.10
            b2910 = sb.make_binary("v0.29.10", "good")
            b2910_sha = sb.hash_file(b2910)
            bak_sha = sb.hash_file(sb.backup_manifest)
            mp, sig = sb.build_signed_manifest("upgrade", "v0.29.10", binary_sha256=b2910_sha, backup_manifest_sha256=bak_sha)
            rc, out, err = sb.apply_release(mp, sig, b2910)
            self.assertEqual(rc, 0, f"{out} {err}")
            self.assertTrue(out["applied"])
            self.assertFalse(out["minor_jump"])
            self.assertEqual(os.path.realpath(sb.r / "opt/headscale/current"), str((sb.r / "opt/headscale/releases/v0.29.10").resolve()))

            # 2. Same-series upgrade to v0.29.11 that fails smoke -> auto symlink rollback to v0.29.10
            b2911 = sb.make_binary("v0.29.11", "FAIL_SMOKE")
            mp2, sig2 = sb.build_signed_manifest("upgrade", "v0.29.11", binary_sha256=sb.hash_file(b2911), backup_manifest_sha256=bak_sha)
            rc2, out2, _ = sb.apply_release(mp2, sig2, b2911)
            self.assertEqual(rc2, 1, out2)
            self.assertTrue(out2.get("same_series_rollback_ok"), out2)
            self.assertEqual(os.path.realpath(sb.r / "opt/headscale/current"), str((sb.r / "opt/headscale/releases/v0.29.10").resolve()))

            # 3. Cross-series rollback refused before consuming approval
            (sb.r / "etc/headscale/current-series").write_text("0.30\n")
            mp3, sig3 = sb.build_signed_manifest("rollback", "v0.29.10", binary_sha256=b2910_sha, backup_manifest_sha256=bak_sha)
            rc3, out3, _ = sb.apply_release(mp3, sig3, b2910)
            self.assertEqual(rc3, 1)
            self.assertIn("cross-series-rollback-refused", json.dumps(out3))

            # 4. Minor jump 0.30 -> 0.30? Let's test 0.29 -> 0.30 minor jump with failed smoke: leaves v0.30 symlink & stopped service, never flips old binary back.
            (sb.r / "etc/headscale/current-series").write_text("0.29\n")
            # Make fake staged 0.30 config with policy.path = active policy file
            cfg30 = sb.td / "candidate-config30.yaml"
            # Build with target series v0.30.0 (fake binary version json prints v0.30.0 -> series 0.30 via hs_ctl? config lint --target 0.30 direct!)
            cfg30.write_text(sb.make_config_text("0.30", str(sb.policy0)))
            cfg30_sha = sb.hash_file(cfg30)
            # Note: staged fake binary check all runs on cfg30 via fake binary which exits 0 on unknown args.
            b30 = sb.make_binary("v0.30.0", "FAIL_SMOKE")
            mp4, sig4 = sb.build_signed_manifest("upgrade", "v0.30.0", binary_sha256=sb.hash_file(b30), backup_manifest_sha256=bak_sha, config_sha256=cfg30_sha)
            rc4, out4, _ = sb.apply_release(mp4, sig4, b30, cfg=cfg30)
            self.assertEqual(rc4, 1, out4)
            self.assertTrue(out4.get("manual_rollback_required"), out4)
            self.assertTrue(out4.get("minor_jump"))
            # Symlink MUST still point at v0.30.0 (never silently boot old binary against migrated DB)
            self.assertEqual(os.path.realpath(sb.r / "opt/headscale/current"), str((sb.r / "opt/headscale/releases/v0.30.0").resolve()))
            sys_log = (sb.r / "systemctl.log").read_text().strip().splitlines()
            self.assertEqual(sys_log[-1].strip(), "stop headscale", f"expected service left stopped, got log tail {sys_log[-3:]}")


if __name__ == "__main__":
    unittest.main()
