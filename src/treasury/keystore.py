"""AES-256-GCM account key custody for ``treasuryd``.

Private keys are generated inside ``treasuryd`` via ``secrets.token_bytes(32)``
and stored only as authenticated-ciphertext AEAD blobs, encrypted under a master
key supplied from a file path (e.g. systemd ``LoadCredentialEncrypted``).  The
master key NEVER travels via environment variable values, command-line flags,
or DSH tool arguments.

AAD binds ciphertext to ``(account_id, pubkey_xonly, schema_version)`` so a row
ciphertext cannot be swapped onto a different account without decryption failure.
Decryption additionally verifies the recovered secp256k1 public key matches the
row's stored pubkey_xonly.

Note on memory hygiene: Python bigints cannot be guaranteed zerolized in GC
heap; this is defense-in-depth against disk/backup leaks + DB tampering, NOT a
substitute for hardware wallet custody.  Root Reserve funds therefore stay on
the physical hardware wallet, not in this software keystore.
"""

from __future__ import annotations

import base64
import hashlib
import os
import secrets
import stat
from pathlib import Path

from .errors import KeystoreError


def _import_gcm():
    try:
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        return AESGCM
    except ImportError as exc:  # pragma: no cover - depends on host python
        raise KeystoreError("crypto_backend_missing",
                            "AESGCM requires 'cryptography' (run with /usr/bin/python3)") from exc


def _b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).decode("ascii").rstrip("=")


def _b64u_decode(s: str) -> bytes:
    pad = "=" * ((4 - len(s) % 4) % 4)
    try:
        return base64.b64decode(s + pad, altchars=b"-_", validate=True)
    except Exception as exc:
        raise KeystoreError("keystore_corrupt", "invalid base64url in keystore blob") from exc


def _derive_key_from_secret_bytes(data: bytes) -> bytes:
    trimmed = data.strip()
    if len(trimmed) == 64:
        try:
            b = bytes.fromhex(trimmed.decode("ascii"))
            if len(b) == 32:
                return b
        except Exception:
            pass
    if len(trimmed) == 32:
        return bytes(trimmed)
    if len(trimmed) < 16:
        raise KeystoreError("weak_master_key",
                            "master key file must contain >=16 passphrase bytes or 32 raw/64 hex key bytes")
    # Human passphrase -> memory-hard scrypt KDF with explicit domain label salt.
    return hashlib.scrypt(trimmed, salt=b"agentosd-treasury-keystore-v1-scrypt",
                          n=32_768, r=8, p=1, dklen=32, maxmem=64 * 1024 * 1024)


def load_master_key(*, master_key_file: str | Path | None = None,
                    credentials_dir: str | Path | None = None,
                    credential_name: str = "treasury_master_key",
                    check_permissions: bool = True) -> bytes:
    candidate: Path | None = None
    if master_key_file:
        candidate = Path(master_key_file)
    else:
        cdir = credentials_dir
        if cdir is None:
            cdir_env = os.environ.get("CREDENTIALS_DIRECTORY", "")
            cdir = cdir_env if cdir_env else None
        if cdir:
            candidate = Path(cdir) / credential_name
    if candidate is None:
        raise KeystoreError("master_key_missing",
                            "no --master-key-file or systemd LoadCredentialEncrypted configured")
    if not candidate.is_file():
        raise KeystoreError("master_key_missing", f"master key file not found: {candidate}")
    if check_permissions:
        st = candidate.stat()
        if st.st_uid not in (os.getuid(), 0):
            raise KeystoreError("master_key_owner_invalid",
                                f"master key owned by unexpected uid {st.st_uid}")
        mode = stat.S_IMODE(st.st_mode)
        if mode & 0o077:
            raise KeystoreError(
                "master_key_permissions",
                f"{candidate} is too permissive (0{mode:03o}); run chmod 600 <file> or use systemd credentials")
    try:
        raw = candidate.read_bytes()
    except OSError as exc:
        raise KeystoreError("master_key_unreadable", f"cannot read master key: {exc.strerror}") from exc
    return _derive_key_from_secret_bytes(raw)


class KeyStore:
    """Encrypts/decrypts per-account 32-byte secp256k1 secrets."""

    def __init__(self, master_key_32: bytes):
        AESGCM = _import_gcm()
        if not isinstance(master_key_32, (bytes, bytearray)) or len(master_key_32) != 32:
            raise KeystoreError("master_key_invalid", "master key must be exactly 32 bytes")
        self._key_bytes = bytes(master_key_32)
        self._box = AESGCM(self._key_bytes)

    def derive_domain_key(self, label: bytes) -> bytes:
        """Derive a domain-separated subkey from master key (HMAC-SHA256 PRF)."""
        if not isinstance(label, bytes) or not label:
            raise ValueError("non-empty bytes label required for key derivation")
        key = b"treasury-subkey\x00" + label
        # hashlib is imported at module top; hmac uses sha256 digest constructor.
        return __import__("hmac").new(self._key_bytes, key, hashlib.sha256).digest()

    @classmethod
    def from_file(cls, path: str | Path, **kwargs) -> "KeyStore":
        return cls(load_master_key(master_key_file=path, **kwargs))

    @staticmethod
    def _aad(account_id: str, pubkey_xonly_hex: str) -> bytes:
        return (b"agentosd.treasury.keystore.v1\x00"
                + account_id.encode("utf-8") + b"\x00" + pubkey_xonly_hex.encode("ascii"))

    def make_keypair(self, account_id: str) -> tuple[str, bytes, bytes, str]:
        """Return ``(cipher_token, priv32, pubkey_xonly32, pubkey_compressed33)``.

        Uses pure secp256k1 scalar multiplication (lazy import of ``coin``).
        """
        from . import coin
        while True:
            priv32 = secrets.token_bytes(32)
            d = int.from_bytes(priv32, "big")
            if 1 <= d < coin.SECP_N:
                break
        comp33 = coin.pubkey_compressed_33(d)
        xonly = coin.pubkey_xonly_32(d)
        token = self.encrypt_priv(account_id, xonly.hex(), priv32)
        return token, priv32, xonly, comp33

    def encrypt_priv(self, account_id: str, pubkey_xonly_hex: str, priv32: bytes) -> str:
        if len(priv32) != 32:
            raise KeystoreError("key_invalid", "private scalar must be 32 bytes")
        nonce = secrets.token_bytes(12)
        ct = self._box.encrypt(nonce, priv32, self._aad(account_id, pubkey_xonly_hex))
        return f"v1:{_b64u(nonce)}:{_b64u(ct)}"

    def decrypt_priv(self, account_id: str, pubkey_xonly_hex: str, token: str) -> bytes:
        from . import coin
        parts = token.split(":") if isinstance(token, str) else []
        if len(parts) != 3 or parts[0] != "v1":
            raise KeystoreError("keystore_corrupt", "keystore row token format invalid")
        nonce = _b64u_decode(parts[1])
        ct = _b64u_decode(parts[2])
        if len(nonce) != 12:
            raise KeystoreError("keystore_corrupt", "invalid nonce length")
        try:
            priv = self._box.decrypt(nonce, ct, self._aad(account_id, pubkey_xonly_hex))
        except Exception as exc:
            raise KeystoreError("key_auth_failed", "decryption failed (wrong master key or tampered AAD)") from exc
        if len(priv) != 32:
            raise KeystoreError("keystore_corrupt", "decrypted scalar has invalid length")
        computed = coin.pubkey_xonly_32(int.from_bytes(priv, "big"))
        if computed.hex() != pubkey_xonly_hex:
            raise KeystoreError("keystore_pub_mismatch", "decrypted secret does not match stored public key")
        return priv

    def sign_schnorr(self, account_id: str, pubkey_xonly_hex: str, token: str,
                     digest32: bytes) -> bytes:
        from . import coin
        priv = self.decrypt_priv(account_id, pubkey_xonly_hex, token)
        sig = coin.schnorr_sign(priv, digest32)
        # Non-optional self-verification; never emit a signature we cannot verify.
        if not coin.schnorr_verify(bytes.fromhex(pubkey_xonly_hex), digest32, sig):
            raise KeystoreError("sign_self_verify_failed", "internally generated signature failed verification")
        return sig

    def sign_taproot_spend(self, account_id: str, pubkey_xonly_hex: str, token: str,
                          digest32: bytes, merkle_root: bytes | None = None) -> bytes:
        """Sign a BIP-341 key-path spend for raw account key (tweaked scalar)."""
        from . import coin
        priv = self.decrypt_priv(account_id, pubkey_xonly_hex, token)
        tweaked = coin.tap_tweak_privkey(priv, merkle_root)
        sig = coin.schnorr_sign(tweaked, digest32)
        outkey_x = coin.tap_tweak_pubkey(bytes.fromhex(pubkey_xonly_hex), merkle_root)
        if not coin.schnorr_verify(outkey_x, digest32, sig):
            raise KeystoreError("sign_self_verify_failed", "taproot key-path signature failed self-verify")
        return sig
