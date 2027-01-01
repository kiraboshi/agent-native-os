"""Canonical serialization, strict JSON field schemas, and token hashing."""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import re
import secrets
from typing import Any, Mapping

from .errors import TreasuryError

MAX_SATS = 21_000_000 * 100_000_000
TOKEN_RE = re.compile(r"^tok_[A-Za-z0-9_\-]{43}$")
ACCOUNT_ID_RE = re.compile(r"^acct_[0-9a-f]{32}$")
AUTH_ID_RE = re.compile(r"^auth_[0-9a-f]{32}$")
IDEMPOTENCY_RE = re.compile(r"^[A-Za-z0-9._:\-]{8,128}$")
CHILD_REF_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._\-]{0,63}$")
OUTPOINT_RE = re.compile(r"^[0-9a-f]{64}:[0-9]{1,10}$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
SLUG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:\-]{0,127}$")


def canonical_json(value: Any) -> bytes:
    """RFC-style deterministic UTF-8 JSON (sorted keys, no whitespace, no floats).

    Floats are forbidden everywhere in accounting/preimage contexts so Python's
    lossy/float-format conversion cannot affect a digest or a balance.
    """
    def _check(v: Any) -> Any:
        if isinstance(v, bool) or v is None or isinstance(v, str):
            return v
        if isinstance(v, int):
            if abs(v) > (1 << 53) - 1 and abs(v) <= (1 << 62):
                return v
            if abs(v) > (1 << 62):
                raise ValueError("integer too large for canonical representation")
            return v
        if isinstance(v, (float,)):
            raise ValueError(f"floats are forbidden in canonical JSON: {v!r}")
        if isinstance(v, (list, tuple)):
            return [_check(x) for x in v]
        if isinstance(v, Mapping):
            out = {}
            for k, item in v.items():
                if not isinstance(k, str):
                    raise ValueError("canonical JSON object keys must be strings")
                out[k] = _check(item)
            return out
        raise ValueError(f"unsupported type in canonical JSON: {type(v).__name__}")

    return json.dumps(_check(value), sort_keys=True, separators=(",", ":"),
                      ensure_ascii=True, allow_nan=False).encode("utf-8")


def sha256_bytes(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def hex_digest(domain: str, obj: Any) -> str:
    """Compute domain-separated SHA-256 hex digest of ``domain || empty || canonical JSON``."""
    prefix = b"agentosd.treasury." + domain.encode("ascii") + b"\x00"
    return hashlib.sha256(prefix + canonical_json(obj)).hexdigest()


def random_int_token(prefix: str = "tok_") -> str:
    # urlsafe_b64encode(32 bytes) -> 44 chars ending with '=' -> strip '=' (43 chars).
    return prefix + base64.urlsafe_b64encode(secrets.token_bytes(32)).decode("ascii").rstrip("=")


def token_digest(token_value: str) -> str:
    if not isinstance(token_value, str) or not token_value.startswith("tok_"):
        raise ValueError("invalid token format")
    return hashlib.sha256(token_value.encode("utf-8")).hexdigest()


def hash_token(token_value: str) -> str:
    """SHA-256 hash of a raw capability token for lookup in SQLite."""
    raw = hashlib.sha256(token_value.encode("utf-8")).digest()
    return "sha256:" + raw.hex()


def constant_time_eq(a: str, b: str) -> bool:
    return hmac.compare_digest(str(a).encode("utf-8"), str(b).encode("utf-8"))


def is_strict_int(v: Any) -> bool:
    return type(v) is int and not isinstance(v, bool)


def require_int_field(v: Any, name: str, *, minimum: int = 0,
                      maximum: int = MAX_SATS) -> int:
    if not is_strict_int(v):
        raise TreasuryError("bad_request", f"{name} must be an integer (bool/float/str not allowed)")
    if v < minimum or v > maximum:
        raise TreasuryError("bad_request", f"{name} must be in [{minimum}, {maximum}]")
    return int(v)


def check_keys(body: Any, *, allowed: set[str], required: set[str] = frozenset(),
              context: str = "request") -> dict:
    """Reject unknown or missing fields strictly; returns a typed dict copy."""
    if body is None:
        body = {}
    if not isinstance(body, dict):
        raise TreasuryError("bad_request", f"{context}: body must be a JSON object")
    keys = set(body.keys())
    extra = sorted(keys - set(allowed))
    if extra:
        raise TreasuryError("unknown_field",
                            f"{context}: unexpected field(s): {', '.join(extra[:5])}", status=400)
    missing = sorted(set(required) - keys)
    if missing:
        raise TreasuryError("missing_field",
                            f"{context}: missing required field(s): {', '.join(missing)}", status=400)
    return dict(body)


def require_str(v: Any, name: str, *, max_len: int = 256, min_len: int = 1) -> str:
    if not isinstance(v, str) or len(v) < min_len or len(v) > max_len:
        raise TreasuryError("bad_request", f"{name} must be str in [{min_len}, {max_len}] chars")
    return v


def require_idempotency(v: Any) -> str:
    s = require_str(v, "idempotency_key", max_len=128, min_len=8)
    if not IDEMPOTENCY_RE.match(s):
        raise TreasuryError("bad_request", "idempotency_key must match ^[A-Za-z0-9._:-]{8,128}$")
    return s


def parse_bearer_header(header_value: str | None) -> str:
    if not header_value or not isinstance(header_value, str):
        raise TreasuryError("unauthorized", "missing Authorization: Bearer token", status=401)
    parts = header_value.strip().split(" ")
    if len(parts) != 2 or parts[0].lower() != "bearer" or not parts[1].startswith("tok_"):
        raise TreasuryError("unauthorized", "invalid Authorization header format", status=401)
    tok = parts[1].strip()
    if not all(c.isalnum() or c in "_-" for c in tok[4:]) or not (20 <= len(tok) <= 96):
        raise TreasuryError("unauthorized", "invalid bearer token syntax", status=401)
    return tok
