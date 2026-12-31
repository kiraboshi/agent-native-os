#!/usr/bin/env python3
"""Offline cryptographic verification of `x402-transaction-proof-vector.json`.

Pure Python stdlib only (no third-party packages, no keys on disk):
  - Keccak-256 known-answer vectors (empty string + EIP-3009 typehash quoted in the doc).
  - Canonical JSON binding line and SHA-256 `requestHash` binding.
  - EIP-191 `personal_sign` Keccak-256 message digest.
  - secp256k1 ECDSA public-key recovery (RFC 6979 / ECDSA recovery equations) of the
    published `expected_signature` -> `expected_recovered_eoa` (test-only
    private scalar 1 -> secp256k1 generator G; NOT Hardhat mnemonic key #0), EIP-55 checksum check, low-s check.
  - Negative controls: 1-character payload tamper and signature tamper must fail recovery.

Pass `--check-live-spec` to also fetch `spec_url` and assert its SHA-256 still equals
`spec_sha256` (network required; offline default skips this).
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
VECTOR_PATH = HERE / "x402-transaction-proof-vector.json"
DOC_PATH = HERE.parent / "crypto-wallet-integration.md"

MASK64 = (1 << 64) - 1
ROT = [
    [0, 36, 3, 41, 18],
    [1, 44, 10, 45, 2],
    [62, 6, 43, 15, 61],
    [28, 55, 25, 21, 56],
    [27, 20, 39, 8, 14],
]
RC = [
    0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
    0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
    0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
    0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
    0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
    0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
]


def _rol(x: int, n: int) -> int:
    n %= 64
    return ((x << n) | (x >> (64 - n))) & MASK64


def _keccak_f(st: list[int]) -> None:
    for rc in RC:
        c = [st[x] ^ st[x + 5] ^ st[x + 10] ^ st[x + 15] ^ st[x + 20] for x in range(5)]
        d = [c[(x - 1) % 5] ^ _rol(c[(x + 1) % 5], 1) for x in range(5)]
        for x in range(5):
            for y in range(5):
                st[x + 5 * y] ^= d[x]
        b = [0] * 25
        for x in range(5):
            for y in range(5):
                b[y + 5 * ((2 * x + 3 * y) % 5)] = _rol(st[x + 5 * y], ROT[x][y])
        for x in range(5):
            for y in range(5):
                st[x + 5 * y] = b[x + 5 * y] ^ ((~b[(x + 1) % 5 + 5 * y]) & b[(x + 2) % 5 + 5 * y])
        st[0] ^= rc


def keccak256(data: bytes) -> bytes:
    """Keccak-256 (original Keccak padding 0x01, rate 136 bytes — NOT NIST SHA3-256)."""
    rate = 136
    padded = bytearray(data)
    padded.append(0x01)
    while len(padded) % rate != rate - 1:
        padded.append(0)
    padded.append(0x80)
    st = [0] * 25
    for off in range(0, len(padded), rate):
        blk = padded[off : off + rate]
        for i in range(rate // 8):
            st[i] ^= int.from_bytes(blk[8 * i : 8 * i + 8], "little")
        _keccak_f(st)
    return b"".join(x.to_bytes(8, "little") for x in st)[:32]


P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F
N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
G = (
    0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
    0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8,
)


def ec_add(p: tuple[int, int] | None, q: tuple[int, int] | None) -> tuple[int, int] | None:
    if p is None:
        return q
    if q is None:
        return p
    x1, y1 = p
    x2, y2 = q
    if x1 == x2 and (y1 + y2) % P == 0:
        return None
    if p == q:
        lam = (3 * x1 * x1) * pow(2 * y1, -1, P) % P
    else:
        lam = (y2 - y1) * pow(x2 - x1, -1, P) % P
    x3 = (lam * lam - x1 - x2) % P
    y3 = (lam * (x1 - x3) - y1) % P
    return (x3, y3)


def ec_mul(k: int, pt: tuple[int, int] | None) -> tuple[int, int] | None:
    k %= N
    res: tuple[int, int] | None = None
    addend = pt
    while k:
        if k & 1:
            res = ec_add(res, addend)
        addend = ec_add(addend, addend)
        k >>= 1
    return res


def eip191_hash(message: bytes) -> bytes:
    prefix = f"\x19Ethereum Signed Message:\n{len(message)}".encode("ascii")
    return keccak256(prefix + message)


def address_of_pubkey(pt: tuple[int, int]) -> str:
    raw = keccak256(pt[0].to_bytes(32, "big") + pt[1].to_bytes(32, "big"))[-20:]
    return "0x" + raw.hex()


def eip55_checksum(addr_hex: str) -> str:
    low = addr_hex[2:].lower() if addr_hex.startswith("0x") else addr_hex.lower()
    assert len(low) == 40 and all(c in "0123456789abcdef" for c in low)
    digest = keccak256(low.encode("ascii")).hex()
    out = []
    for ch, h in zip(low, digest):
        out.append(ch.upper() if ch in "abcdef" and int(h, 16) >= 8 else ch)
    return "0x" + "".join(out)


def recover_address(digest32: bytes, sig65: bytes) -> str | None:
    if len(digest32) != 32 or len(sig65) != 65:
        raise ValueError("digest must be 32 bytes and signature must be 65 bytes")
    r = int.from_bytes(sig65[:32], "big")
    s = int.from_bytes(sig65[32:64], "big")
    v = sig65[64]
    if v >= 27:
        v -= 27
    if not (0 < r < N and 0 < s < N and v in (0, 1)):
        return None
    x = r + (v // 2) * N
    if x >= P:
        return None
    y_sq = (pow(x, 3, P) + 7) % P
    y = pow(y_sq, (P + 1) // 4, P)
    if (y * y - y_sq) % P != 0:
        return None
    y_even = y if (y & 1) == (v & 1) else (P - y)
    big_r = (x, y_even)
    if ec_mul(N, big_r) is not None:
        return None
    e = int.from_bytes(digest32, "big")
    q = ec_mul(pow(r, -1, N), ec_add(ec_mul(s, big_r), ec_mul((-e) % N, G)))
    if q is None:
        return None
    return address_of_pubkey(q)


def main() -> int:
    v = json.loads(VECTOR_PATH.read_text(encoding="utf-8"))
    doc_text = DOC_PATH.read_text(encoding="utf-8")

    # 1. Keccak-256 known-answer vectors + EIP-3009 typehash cited in doc.
    assert keccak256(b"").hex() == "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"
    typehash = b"TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    expected_th = "7c7c6cdb67a18743f49ec6fa9b35f50d52ed05cbed4cc592e13b44501c1a2267"
    assert keccak256(typehash).hex() == expected_th
    assert "0x" + expected_th in doc_text, "doc must quote the verified EIP-3009 typehash"
    assert "`TransferWithAuthorization(address from,address to,uint256 value" in doc_text, "doc must quote capital-T EIP-712 typestring"
    assert "`transferWithAuthorization(address from,address to,uint256 value" not in doc_text, "lowercase typestring does not hash to quoted typehash"
    print("PASS Keccak-256 KATs, EIP-3009 capital-T typestring, and typehash 0x7c7c...2267 match doc")

    # 2. Canonical JSON binding line and requestHash binding.
    obj = v["binding_object_json"]
    canon = json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    assert canon == v["binding_object_canonical_line"], "canonical binding line must be JCS-style compact sorted JSON"
    req_sha = hashlib.sha256(v["request_binding_utf8"].encode("utf-8")).hexdigest()
    obj_req_hash = obj["requestHash"][2:] if obj["requestHash"].startswith("0x") else obj["requestHash"]
    assert req_sha == v["expected_request_hash_hex"] == obj_req_hash
    req_obj = json.loads(v["request_binding_utf8"])
    assert req_obj["bodyHash"] == hashlib.sha256(b"").hexdigest()
    assert v["expected_request_hash_hex"] in doc_text, "doc must quote full verified requestHash"
    doc_lines = doc_text.splitlines()
    vec_doc_lines = [l for l in doc_lines if "`0x` + 62 zeros + `01`" in l]
    assert len(vec_doc_lines) == 1 and v["expected_recovered_eoa"] in vec_doc_lines[0], "doc test-key line must state 62 zeros + 01 and exact EIP-55 payer"
    assert "63 zeros" not in doc_text
    print("PASS canonical binding JSON and SHA-256 requestHash match spec vector and doc")

    # 3. EIP-191 digest and ECDSA recovery to test-only scalar 1 (private key = 1 -> G).
    msg = v["binding_object_canonical_line"].encode("utf-8")
    eh = eip191_hash(msg)
    assert eh.hex() == v["expected_eip191_message_hash"][2:]
    assert v["expected_eip191_message_hash"] in doc_text, "doc must quote full EIP-191 hash"
    sig = bytes.fromhex(v["expected_signature"][2:])
    assert len(sig) == 65 and sig[64] in (27, 28)
    s_int = int.from_bytes(sig[32:64], "big")
    assert 0 < s_int <= N // 2, "signature s must be low-s (EIP-2)"
    assert eip55_checksum(v["expected_recovered_eoa"]) == v["expected_recovered_eoa"], "expected_recovered_eoa must be valid EIP-55 checksum"
    # Cross-check the independent claim that private scalar 1 yields expected_recovered_eoa:
    assert address_of_pubkey(ec_mul(1, G)).lower() == v["expected_recovered_eoa"].lower()

    rec = recover_address(eh, sig)
    assert rec is not None and rec.lower() == v["expected_recovered_eoa"].lower(), f"recovered {rec} != expected {v['expected_recovered_eoa']}"
    print(f"PASS EIP-191 digest and secp256k1 ECDSA recovery -> {rec} (low-s, EIP-55 verified, scalar-1 cross-check OK)")

    # 4. Negative controls: payload tamper and signature tamper must not recover expected EOA.
    tampered_obj = dict(obj)
    tampered_obj["amount"] = str(int(obj["amount"]) + 1)
    tampered_line = json.dumps(tampered_obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    assert tampered_line != canon
    rec_t = recover_address(eip191_hash(tampered_line.encode("utf-8")), sig)
    assert rec_t is None or rec_t.lower() != v["expected_recovered_eoa"].lower()

    bad_sig = bytearray(sig)
    bad_sig[10] ^= 0x01
    rec_s = recover_address(eh, bytes(bad_sig))
    assert rec_s is None or rec_s.lower() != v["expected_recovered_eoa"].lower()
    # Spec-published negative vector: changing only the URL to /other-data gives this SHA-256 digest.
    alt_binding = json.dumps({**req_obj, "url": "https://api.example.com/other-data"}, sort_keys=True, separators=(",", ":"))
    alt_digest = hashlib.sha256(alt_binding.encode("utf-8")).hexdigest()
    assert alt_digest == "f2ddfb087d8bbc95f0a3e29af93e4f44628ac956a5d5819591619611a5b0ed9e"
    rec_alt = recover_address(eip191_hash(alt_digest.encode("ascii")), sig)
    print("PASS negative controls: payload/signature tamper fail recovery; spec /other-data requestHash vector verified")

    if "--check-live-spec" in sys.argv[1:]:
        import urllib.request

        req = urllib.request.Request(v["spec_url"], headers={"User-Agent": "agent-native-os-vector-verify/1.0"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
        digest = hashlib.sha256(raw).hexdigest()
        assert digest == v["spec_sha256"], f"live spec sha256 {digest} != captured {v['spec_sha256']}"
        assert v["spec_sha256"] in doc_text
        spec_text = raw.decode("utf-8")
        for needle in (
            v["binding_object_canonical_line"],
            v["expected_signature"],
            v["expected_eip191_message_hash"],
            v["expected_recovered_eoa"],
            v["expected_request_hash_hex"],
        ):
            assert needle in spec_text, f"live spec missing expected vector element: {needle[:40]}..."
        print(f"PASS live spec fetch sha256 and all published vector elements match ({digest})")

    print("ALL X402 TRANSACTION-PROOF VECTOR CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
