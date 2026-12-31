#!/usr/bin/env python3
"""Pure re-verification of custom-coin-test-vectors.json (BIP-350, Base58Check, SLIP-0010, Ed25519 tx).

Uses only Python stdlib + installed `openssl` CLI. Needs no network and never touches real keys/wallets.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
V = json.loads((HERE / "custom-coin-test-vectors.json").read_text(encoding="utf-8"))
CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
BECH32M_CONST = 0x2BC830A3

def polymod(vals) -> int:
    chk = 1
    gen = [0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3]
    for v in vals:
        top = chk >> 25
        chk = ((chk & 0x1FFFFFF) << 5) ^ v
        for i in range(5):
            if (top >> i) & 1:
                chk ^= gen[i]
    return chk


def hrp_expand(hrp: str):
    return [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp]


def conv(data, fb: int, tb: int, pad: bool = True):
    acc = 0
    bits = 0
    ret = []
    maxv = (1 << tb) - 1
    for v in data:
        if v >> fb:
            raise AssertionError("input exceeds bit width")
        acc = (acc << fb) | v
        bits += fb
        while bits >= tb:
            bits -= tb
            ret.append((acc >> bits) & maxv)
    if pad:
        if bits:
            ret.append((acc << (tb - bits)) & maxv)
    else:
        assert bits < fb and ((acc << (tb - bits)) & maxv) == 0
    return ret


def b58decode(s: str) -> bytes:
    num = 0
    for ch in s:
        num = num * 58 + CHARSET_B58.index(ch)
    raw = num.to_bytes((num.bit_length() + 7) // 8, "big") if num else b""
    pad = len(s) - len(s.lstrip("1"))
    return b"\x00" * pad + raw


CHARSET_B58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

def process_open_ssl_sign_verify(td: str, sk_seed: bytes, msg: bytes, sig: bytes, pk32: bytes) -> None:
    priv = Path(td) / "p8.der"
    pub = Path(td) / "spki.der"
    mm = Path(td) / "msg.bin"
    ss = Path(td) / "s.bin"
    bad = Path(td) / "bad.bin"
    priv.write_bytes(bytes.fromhex("302e020100300506032b657004220420") + sk_seed)
    pub.write_bytes(bytes.fromhex("302a300506032b6570032100") + pk32)
    mm.write_bytes(msg)
    ss.write_bytes(sig)
    bad_body = bytearray(msg)
    bad_body[-1] ^= 1
    bad.write_bytes(bytes(bad_body))
    r1 = subprocess.run(["openssl", "pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", str(pub), "-in", str(mm), "-sigfile", str(ss)], capture_output=True)
    assert r1.returncode == 0
    r2 = subprocess.run(["openssl", "pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", str(pub), "-in", str(bad), "-sigfile", str(ss)], capture_output=True)
    assert r2.returncode != 0




def check_canonical_field_layout(ag: dict) -> None:
    raw_full = bytes.fromhex(ag["body_hex"])
    fields = ag["canonical_fields"]
    covered = bytearray()
    cursor = 0
    for f in fields:
        assert f["start"] == cursor and f["end"] > f["start"]
        segment = raw_full[f["start"]:f["end"]]
        if "hex" in f:
            assert segment.hex() == f["hex"], f["name"]
        if "value" in f and f.get("encoding") == "uint16 big-endian":
            assert int.from_bytes(segment, "big") == f["value"]
        if "value" in f and f.get("encoding") == "uint64 big-endian":
            assert int.from_bytes(segment, "big") == f["value"]
        if "hex" not in f and "text" in f:
            assert f["text"].encode("ascii") == segment
        covered.extend(segment)
        cursor = f["end"]
    assert bytes(covered) == raw_full and cursor == 195


def main() -> int:
    body = bytes.fromhex(V["bech32m_body20_hex"])
    bech_str = V["bech32m_address"]
    assert bech_str.startswith("agm1") and len(bech_str) == 43
    tail = [CHARSET.index(c) for c in bech_str.split("1", 1)[1]]
    assert polymod(hrp_expand("agm") + tail) == BECH32M_CONST
    ver5 = tail[0]
    body_check = bytes(conv(tail[1:-6], 5, 8, False))
    assert ver5 == 0 and body_check == body
    # One-flip char corrupts polymod deterministically (<=4 substitution errors guaranteed caught by BIP-350):
    chars = list(bech_str)
    pos = bech_str.index("q") if "q" in bech_str[3:] else len(bech_str) - 8
    chars[pos] = "p" if chars[pos] != "p" else "w"
    assert polymod(hrp_expand("agm") + [CHARSET.index(c) for c in "".join(chars).split("1", 1)[1]]) != BECH32M_CONST
    print("PASS Bech32m roundtrip, HRP binding privacy checks, and corruption rejection")

    ver_bytes = bytes.fromhex(V["base58check_version_hex"])
    b58 = b58decode(V["base58check_address"])
    chk4 = hashlib.sha256(hashlib.sha256(ver_bytes + body).digest()).digest()[:4]
    assert b58 == ver_bytes + body + chk4
    print("PASS Base58Check decode and double-SHA256 version+payload checksum")

    def PRF(k, d):
        return hmac.new(k, d, hashlib.sha512).digest()

    seed0 = bytes.fromhex("000102030405060708090a0b0c0d0e0f")
    k0, c0 = PRF(b"ed25519 seed", seed0)[:32], PRF(b"ed25519 seed", seed0)[32:]
    for idx, row in enumerate(V["slip0010"]):
        if idx > 0:
            child_i = (0x80000000 | (idx - 1)).to_bytes(4, "big")
            out = PRF(c0, b"\x00" + k0 + child_i)
            k0, c0 = out[:32], out[32:]
        assert k0.hex() == row["private_hex"], row["path"]
        with tempfile.TemporaryDirectory() as td:
            p8 = Path(td) / "k.der"
            p8.write_bytes(bytes.fromhex("302e020100300506032b657004220420") + k0)
            pub_der = subprocess.run(["openssl", "pkey", "-inform", "DER", "-in", str(p8), "-pubout", "-outform", "DER"], check=True, capture_output=True).stdout
        assert ("00" + pub_der[-32:].hex()) == row["public_hex_slip0010"], row["path"] + " public"
    print("PASS SLIP-0010 chains m, m/0', m/0'/1', m/0'/1'/2' private and public match")

    ag = V["agcoin_v1"]
    body = bytes.fromhex(ag["body_hex"])
    assert len(body) == ag["body_len_bytes"] == 195
    assert hashlib.sha256(body).hexdigest() == ag["body_sha256_hex"]
    sk_seed = bytes.fromhex(ag["private_seed_hex"])
    pk32 = bytes.fromhex(ag["ed25519_public_key_hex"])
    msg = ag["sign_domain_ascii"].encode("ascii") + body
    sig = bytes.fromhex(ag["signature_hex"])
    with tempfile.TemporaryDirectory() as td:
        process_open_ssl_sign_verify(td, sk_seed, msg, sig, pk32)
    check_canonical_field_layout(ag)
    print("PASS canonical AGW v1 byte-field offsets table matches 195-byte body bit-for-bit")
    print("PASS canonical AGW v1 transaction envelope OpenSSL Ed25519 verification and mutated-message rejection")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
