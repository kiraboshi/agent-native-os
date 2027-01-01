"""Bitcoin consensus primitives, secp256k1 (ECDSA + BIP-340 Schnorr), Taproot and CSV vault scripts.

Only Python stdlib is required; ``cryptography`` (OpenSSL) is an optional accelerator for ECDSA
signing. When unavailable (or disabled via ``_HAS_CRYPTOGRAPHY = False``) a deterministic
RFC 6979 HMAC-DRBG signer is used. ECDSA signatures are always low-S normalized and encoded as
strict DER. Taproot signing follows BIP-340 / BIP-341 with cryptographically random ``aux_rand``
by default (never an insecure nonce fallback).
"""

from __future__ import annotations

import hashlib
import hmac
import secrets
from dataclasses import dataclass, field

try:  # Optional OpenSSL accelerator.
    from cryptography.exceptions import InvalidSignature  # noqa: F401
    from cryptography.hazmat.primitives import hashes as _crypto_hashes
    from cryptography.hazmat.primitives.asymmetric import ec as _crypto_ec
    from cryptography.hazmat.primitives.asymmetric import utils as _crypto_utils

    _HAS_CRYPTOGRAPHY = True
except Exception:  # pragma: no cover - depends on environment
    _HAS_CRYPTOGRAPHY = False

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

SECP_P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F
SECP_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
SECP_GX = 0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798
SECP_GY = 0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
SECP_G: tuple[int, int] = (SECP_GX, SECP_GY)

SIGHASH_DEFAULT = 0
SIGHASH_ALL = 1
SIGHASH_NONE = 2
SIGHASH_SINGLE = 3
SIGHASH_ANYONECANPAY = 0x80

TAPROOT_LEAF_VERSION = 0xC0
TAPROOT_CONTROL_BLOCK_VERSION_MASK = 0xFE

CSV_SEQUENCE_DISABLE_FLAG = 0x80000000
CSV_SEQUENCE_TIME_MASK = 0x00400000

DUST_LIMIT_SATS = 330
MAX_MONEY_SATS = 21_000_000 * 100_000_000

OP_0 = 0x00
OP_FALSE = OP_0
OP_PUSHDATA1 = 0x4C
OP_PUSHDATA2 = 0x4D
OP_1NEGATE = 0x4F
OP_1 = 0x51
OP_TRUE = OP_1
OP_RETURN = 0x6A
OP_DUP = 0x76
OP_VERIFY = 0x69
OP_DROP = 0x75
OP_EQUAL = 0x87
OP_EQUALVERIFY = 0x88
OP_HASH160 = 0xA9
OP_CHECKSIG = 0xAC
OP_CHECKSIGVERIFY = 0xAD
OP_CHECKSEQUENCEVERIFY = 0xB2
OP_CSV = OP_CHECKSEQUENCEVERIFY

# Taproot BIP-341 well-known NUMS internal key (point with unknown discrete log).
NUMS_XONLY = bytes.fromhex("50929b74c1a04954b78b4b6035e97a5e078a5a0f28ec96d547bfee9ace803ac0")
NUMS_INTERNAL_XONLY = NUMS_XONLY

_MAX_VARINT = 0x01FFFFFF  # finite parser limit < 0x02000000
_B58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

Point = tuple[int, int]  # Affine point; None internally denotes infinity.
PointOpt = Point | None

# ---------------------------------------------------------------------------
# Validation helpers
# ---------------------------------------------------------------------------


def _req_bytes(name: str, value: object, length: int | None = None) -> bytes:
    if not isinstance(value, (bytes, bytearray, memoryview)):
        raise ValueError(f"{name} must be bytes")
    out = bytes(value)
    if length is not None and len(out) != length:
        raise ValueError(f"{name} must be {length} bytes, got {len(out)}")
    return out


def _req_int(name: str, value: object, lo: int, hi: int) -> int:
    if type(value) is not int:  # rejects bool explicitly
        raise ValueError(f"{name} must be int (not bool)")
    if value < lo or value > hi:
        raise ValueError(f"{name} out of range [{lo}, {hi}]: {value}")
    return value


# ---------------------------------------------------------------------------
# Hashes and byte serialization
# ---------------------------------------------------------------------------


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(_req_bytes("data", data)).digest()


def hash256(data: bytes) -> bytes:
    return hashlib.sha256(hashlib.sha256(_req_bytes("data", data)).digest()).digest()


def hash160(data: bytes) -> bytes:
    raw = _req_bytes("data", data)
    return hashlib.new("ripemd160", hashlib.sha256(raw).digest()).digest()


def tagged_hash(tag: str | bytes, data: bytes) -> bytes:
    if isinstance(tag, str):
        tag_b = tag.encode("utf-8")
    elif isinstance(tag, (bytes, bytearray, memoryview)):
        tag_b = bytes(tag)
    else:
        raise ValueError("tag must be str or bytes")
    th = hashlib.sha256(tag_b).digest()
    return hashlib.sha256(th + th + _req_bytes("data", data)).digest()


def ser_u32_le(u: int) -> bytes:
    return _req_int("u", u, 0, 0xFFFFFFFF).to_bytes(4, "little")


def ser_u32_be(u: int) -> bytes:
    return _req_int("u", u, 0, 0xFFFFFFFF).to_bytes(4, "big")


def ser_i32_le(u: int) -> bytes:
    return _req_int("u", u, -(1 << 31), (1 << 31) - 1).to_bytes(4, "little", signed=True)


def ser_u64_le(u: int) -> bytes:
    return _req_int("u", u, 0, 0xFFFFFFFFFFFFFFFF).to_bytes(8, "little")


def _ser_u16_le(u: int) -> bytes:
    return _req_int("u", u, 0, 0xFFFF).to_bytes(2, "little")


def varint(n: int) -> bytes:
    n = _req_int("n", n, 0, 0xFFFFFFFFFFFFFFFF)
    if n < 0xFD:
        return bytes([n])
    if n <= 0xFFFF:
        return b"\xfd" + _ser_u16_le(n)
    if n <= 0xFFFFFFFF:
        return b"\xfe" + ser_u32_le(n)
    return b"\xff" + ser_u64_le(n)


def read_varint(b: bytes, pos: int = 0) -> tuple[int, int]:
    buf = _req_bytes("b", b)
    _req_int("pos", pos, 0, len(buf))
    if pos >= len(buf):
        raise ValueError("truncated varint: missing first byte")
    first = buf[pos]
    if first < 0xFD:
        return first, pos + 1
    if first == 0xFD:
        if pos + 3 > len(buf):
            raise ValueError("truncated u16 varint")
        val = int.from_bytes(buf[pos + 1 : pos + 3], "little")
        if val < 0xFD:
            raise ValueError("non-canonical varint (u16 for value < 0xfd)")
        npos = pos + 3
    elif first == 0xFE:
        if pos + 5 > len(buf):
            raise ValueError("truncated u32 varint")
        val = int.from_bytes(buf[pos + 1 : pos + 5], "little")
        if val <= 0xFFFF:
            raise ValueError("non-canonical varint (u32 for value <= 0xffff)")
        npos = pos + 5
    else:
        if pos + 9 > len(buf):
            raise ValueError("truncated u64 varint")
        val = int.from_bytes(buf[pos + 1 : pos + 9], "little")
        if val <= 0xFFFFFFFF:
            raise ValueError("non-canonical varint (u64 for value <= 0xffffffff)")
        npos = pos + 9
    if val > _MAX_VARINT:
        raise ValueError("varint value exceeds parser limit")
    return val, npos


def ser_script_num(n: int) -> bytes:
    """Minimal little-endian signed-magnitude script number bytes (no push opcode)."""
    if type(n) is not int:
        raise ValueError("script number must be int")
    if n == 0:
        return b""
    neg = n < 0
    abs_n = -n if neg else n
    out = bytearray()
    while abs_n:
        out.append(abs_n & 0xFF)
        abs_n >>= 8
    if out[-1] & 0x80:
        out.append(0x80 if neg else 0x00)
    elif neg:
        out[-1] |= 0x80
    return bytes(out)


def push_data(data: bytes) -> bytes:
    """Minimal push of a raw byte string onto the Bitcoin script stack."""
    chunk = _req_bytes("data", data)
    ln = len(chunk)
    if ln == 0:
        return bytes([OP_0])
    if ln == 1 and 1 <= chunk[0] <= 16:
        return bytes([0x50 + chunk[0]])
    if ln == 1 and chunk[0] == 0x81:
        return bytes([OP_1NEGATE])
    if ln <= 75:
        return bytes([ln]) + chunk
    if ln <= 0xFF:
        return bytes([OP_PUSHDATA1, ln]) + chunk
    if ln <= 0xFFFF:
        return bytes([OP_PUSHDATA2]) + _ser_u16_le(ln) + chunk
    raise ValueError("data too large for script push")


def push_script_num(n: int) -> bytes:
    return push_data(ser_script_num(n))


# ---------------------------------------------------------------------------
# Base58Check and WIF
# ---------------------------------------------------------------------------


def base58check_encode(payload: bytes) -> str:
    raw = _req_bytes("payload", payload)
    full = raw + hash256(raw)[:4]
    n = int.from_bytes(full, "big")
    digits: list[str] = []
    while n:
        n, rem = divmod(n, 58)
        digits.append(_B58_ALPHABET[rem])
    pad = 0
    for b in full:
        if b == 0:
            pad += 1
        else:
            break
    return "1" * pad + "".join(reversed(digits))


def base58check_decode(text: str) -> bytes:
    if not isinstance(text, str) or not text:
        raise ValueError("base58 text must be non-empty str")
    n = 0
    for ch in text:
        idx = _B58_ALPHABET.find(ch)
        if idx < 0:
            raise ValueError("invalid base58 character")
        n = n * 58 + idx
    body = n.to_bytes((n.bit_length() + 7) // 8, "big") if n else b""
    pad = 0
    for ch in text:
        if ch == "1":
            pad += 1
        else:
            break
    full = b"\x00" * pad + body
    if len(full) < 4:
        raise ValueError("base58check payload too short")
    payload, checksum = full[:-4], full[-4:]
    if hash256(payload)[:4] != checksum:
        raise ValueError("base58check checksum mismatch")
    return payload


def wif_encode(priv: bytes, testnet: bool = True) -> str:
    raw = _req_bytes("priv", priv, 32)
    d = int.from_bytes(raw, "big")
    _req_int("priv", d, 1, SECP_N - 1)
    prefix = 0xEF if testnet else 0x80
    return base58check_encode(bytes([prefix]) + raw + b"\x01")


def wif_decode(text: str) -> tuple[bytes, bool]:
    raw = base58check_decode(text)
    if len(raw) != 34 or raw[-1] != 0x01:
        raise ValueError("unsupported WIF encoding (expected compressed 34-byte payload)")
    if raw[0] not in (0x80, 0xEF):
        raise ValueError("unsupported WIF network prefix")
    _req_int("priv", int.from_bytes(raw[1:33], "big"), 1, SECP_N - 1)
    return raw[1:33], raw[0] == 0xEF


# ---------------------------------------------------------------------------
# Bech32 / Bech32m (BIP-173 / BIP-350)
# ---------------------------------------------------------------------------

_BECH_CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
_BECH32_CONST = 1
_BECH32M_CONST = 0x2BC830A3


def _bech32_polymod(values: list[int] | bytes) -> int:
    chk = 1
    gen = (0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)
    for value in values:
        top = chk >> 25
        chk = (chk & 0x1FFFFFF) << 5 ^ value
        for i in range(5):
            chk ^= gen[i] if ((top >> i) & 1) else 0
    return chk


def _bech32_hrp_expand(hrp: str) -> list[int]:
    return [ord(x) >> 5 for x in hrp] + [0] + [ord(x) & 31 for x in hrp]


def _bech32_create_checksum(hrp: str, data: list[int], spec_const: int) -> list[int]:
    values = _bech32_hrp_expand(hrp) + data
    polymod = _bech32_polymod(values + [0, 0, 0, 0, 0, 0]) ^ spec_const
    return [(polymod >> 5 * (5 - i)) & 31 for i in range(6)]


def _convertbits(data: list[int], frombits: int, tobits: int, pad: bool) -> list[int]:
    acc = 0
    bits = 0
    ret: list[int] = []
    maxv = (1 << tobits) - 1
    max_acc = (1 << (frombits + tobits - 1)) - 1
    for value in data:
        if value < 0 or (value >> frombits):
            raise ValueError("invalid value in convertbits")
        acc = ((acc << frombits) | value) & max_acc
        bits += frombits
        while bits >= tobits:
            bits -= tobits
            ret.append((acc >> bits) & maxv)
    if pad:
        if bits:
            ret.append((acc << (tobits - bits)) & maxv)
    elif bits >= frombits or ((acc << (tobits - bits)) & maxv):
        raise ValueError("non-canonical bech32 data padding")
    return ret


def bech32_encode_addr(hrp: str, witver: int, program: bytes) -> str:
    if not isinstance(hrp, str) or not hrp or hrp != hrp.lower():
        raise ValueError("hrp must be non-empty lowercase str")
    if any(ord(c) < 33 or ord(c) > 126 for c in hrp):
        raise ValueError("hrp contains invalid characters")
    _req_int("witver", witver, 0, 16)
    prog = _req_bytes("program", program)
    if not (2 <= len(prog) <= 40):
        raise ValueError("witness program length must be 2..40")
    if witver == 0 and len(prog) not in (20, 32):
        raise ValueError("witness v0 program must be 20 or 32 bytes")
    spec_const = _BECH32_CONST if witver == 0 else _BECH32M_CONST
    data = [witver] + _convertbits(list(prog), 8, 5, True)
    combined = data + _bech32_create_checksum(hrp, data, spec_const)
    addr = hrp + "1" + "".join(_BECH_CHARSET[d] for d in combined)
    if len(addr) > 90:
        raise ValueError("bech32 address exceeds 90 chars")
    return addr


def bech32_decode_addr(addr: str) -> tuple[str, int, bytes]:
    try:
        if not isinstance(addr, str):
            raise ValueError("address must be str")
        if not (8 <= len(addr) <= 90):
            raise ValueError("bech32 length out of range")
        if any(ord(x) < 33 or ord(x) > 126 for x in addr):
            raise ValueError("bech32 character out of ASCII printable range")
        if addr.lower() != addr and addr.upper() != addr:
            raise ValueError("mixed-case bech32 string")
        bech = addr.lower()
        pos = bech.rfind("1")
        if pos < 1:
            raise ValueError("missing or empty hrp")
        hrp = bech[:pos]
        data_part = bech[pos + 1 :]
        if len(data_part) < 7:
            raise ValueError("bech32 data/checksum part too short")
        if any(c not in _BECH_CHARSET for c in data_part):
            raise ValueError("character not in bech32 charset")
        data = [_BECH_CHARSET.find(c) for c in data_part]
        check = _bech32_polymod(_bech32_hrp_expand(hrp) + data)
        if check == _BECH32_CONST:
            spec_const = _BECH32_CONST
        elif check == _BECH32M_CONST:
            spec_const = _BECH32M_CONST
        else:
            raise ValueError("invalid bech32 checksum")
        values = data[:-6]
        witver = values[0]
        if witver > 16:
            raise ValueError("invalid witness version")
        program_list = _convertbits(values[1:], 5, 8, False)
        program = bytes(program_list)
        if not (2 <= len(program) <= 40):
            raise ValueError("witness program length out of range")
        if witver == 0:
            if spec_const != _BECH32_CONST:
                raise ValueError("witness v0 must use bech32 checksum")
            if len(program) not in (20, 32):
                raise ValueError("witness v0 program must be 20 or 32 bytes")
        else:
            if spec_const != _BECH32M_CONST:
                raise ValueError("witness v1+ must use bech32m checksum")
        return hrp, witver, program
    except ValueError:
        raise
    except Exception as exc:
        raise ValueError("invalid bech32 address") from exc


def p2wpkh_script(pubkey33: bytes) -> bytes:
    pk = _req_bytes("pubkey33", pubkey33, 33)
    if pk[0] not in (2, 3):
        raise ValueError("compressed pubkey must start with 0x02 or 0x03")
    return b"\x00\x14" + hash160(pk)


def p2wsh_script(witness_script: bytes) -> bytes:
    ws = _req_bytes("witness_script", witness_script)
    return b"\x00\x20" + sha256(ws)


def p2tr_script_from_output_key(output_key_xonly: bytes) -> bytes:
    return b"\x51\x20" + _req_bytes("output_key_xonly", output_key_xonly, 32)


def p2tr_address_from_output_key(output_key_xonly: bytes, hrp: str) -> str:
    return bech32_encode_addr(hrp, 1, _req_bytes("output_key_xonly", output_key_xonly, 32))


def p2tr_address_for_internal_key(
    internal_xonly: bytes, hrp: str, merkle_root: bytes | None = None
) -> str:
    out_key = tap_tweak_pubkey(internal_xonly, merkle_root)
    return bech32_encode_addr(hrp, 1, out_key)


def p2wscript_to_address(script_pubkey: bytes, hrp: str) -> str | None:
    sp = _req_bytes("script_pubkey", script_pubkey)
    if len(sp) == 22 and sp[:2] == b"\x00\x14":
        return bech32_encode_addr(hrp, 0, sp[2:])
    if len(sp) == 34 and sp[:2] == b"\x00\x20":
        return bech32_encode_addr(hrp, 0, sp[2:])
    if len(sp) == 34 and sp[:2] == b"\x51\x20":
        return bech32_encode_addr(hrp, 1, sp[2:])
    return None


def address_to_scriptpubkey(addr: str, expected_hrp: str | None = None) -> bytes:
    hrp, witver, program = bech32_decode_addr(addr)
    if expected_hrp is not None and hrp != expected_hrp:
        raise ValueError(f"wrong_network_address: expected {expected_hrp!r}, got {hrp!r}")
    if witver == 0:
        if len(program) not in (20, 32):
            raise ValueError("non-standard v0 witness program length")
    else:
        if len(program) not in (32, 40):
            raise ValueError("non-standard v1+ witness program length")
    op_ver = 0 if witver == 0 else 0x50 + witver
    return bytes([op_ver, len(program)]) + program


# ---------------------------------------------------------------------------
# secp256k1 point arithmetic
# ---------------------------------------------------------------------------


def is_on_curve(point: object) -> bool:
    try:
        if not isinstance(point, tuple) or len(point) != 2:
            return False
        x, y = point
        if type(x) is not int or type(y) is not int:
            return False
        if not (0 <= x < SECP_P and 0 <= y < SECP_P):
            return False
        return (y * y - (x * x * x + 7)) % SECP_P == 0
    except Exception:
        return False


def point_add(a: PointOpt, b: PointOpt) -> PointOpt:
    if a is None:
        return b
    if b is None:
        return a
    x1, y1 = a
    x2, y2 = b
    if x1 == x2:
        if (y1 + y2) % SECP_P == 0:
            return None
        # Doubling
        m = (3 * x1 * x1) * pow(2 * y1, -1, SECP_P) % SECP_P
    else:
        m = (y2 - y1) * pow((x2 - x1) % SECP_P, -1, SECP_P) % SECP_P
    x3 = (m * m - x1 - x2) % SECP_P
    y3 = (m * (x1 - x3) - y1) % SECP_P
    return (x3, y3)


def point_mul(k: int, point: Point = SECP_G) -> PointOpt:
    if type(k) is not int:
        raise ValueError("scalar must be int")
    if not is_on_curve(point):
        raise ValueError("point not on secp256k1")
    k %= SECP_N
    result: PointOpt = None
    addend: PointOpt = point
    while k:
        if k & 1:
            result = point_add(result, addend)
        addend = point_add(addend, addend)
        k >>= 1
    return result


def lift_x_even(x_bytes_32: bytes) -> tuple[int, int]:
    raw = _req_bytes("x_bytes_32", x_bytes_32, 32)
    x = int.from_bytes(raw, "big")
    if x >= SECP_P:
        raise ValueError("x coordinate >= field prime")
    y_sq = (x * x * x + 7) % SECP_P
    y = pow(y_sq, (SECP_P + 1) // 4, SECP_P)
    if (y * y) % SECP_P != y_sq:
        raise ValueError("x is not on curve (non-residue)")
    if y & 1:
        y = SECP_P - y
    return (x, y)


def _lift_x_parity(x_bytes_32: bytes, odd: bool) -> Point:
    p = lift_x_even(x_bytes_32)
    if (p[1] & 1) != (1 if odd else 0):
        return (p[0], SECP_P - p[1])
    return p


def pubkey_point_from_privkey(priv: bytes | int) -> tuple[int, int]:
    if type(priv) is int:
        d = _req_int("priv", priv, 1, SECP_N - 1)
    else:
        raw = _req_bytes("priv", priv, 32)
        d = int.from_bytes(raw, "big")
        _req_int("priv", d, 1, SECP_N - 1)
    pt = point_mul(d, SECP_G)
    assert pt is not None
    return pt


def pubkey_compressed_33(priv: bytes | int) -> bytes:
    x, y = pubkey_point_from_privkey(priv)
    return bytes([2 + (y & 1)]) + x.to_bytes(32, "big")


def pubkey_xonly_32(priv: bytes | int) -> bytes:
    x, _ = pubkey_point_from_privkey(priv)
    return x.to_bytes(32, "big")


# ---------------------------------------------------------------------------
# Taproot key tweaking, BIP-340 Schnorr, ECDSA, BIP-143 and BIP-341 sighashes
# ---------------------------------------------------------------------------


def _tap_tweak_point(internal_xonly_32: bytes, merkle_root: bytes | None = None) -> Point:
    ix = _req_bytes("internal_xonly_32", internal_xonly_32, 32)
    mr = b"" if merkle_root is None else _req_bytes("merkle_root", merkle_root, 32)
    p_point = lift_x_even(ix)
    t = int.from_bytes(tagged_hash("TapTweak", ix + mr), "big")
    if t >= SECP_N:
        raise ValueError("tweak out of range")
    q_point = point_add(p_point, point_mul(t, SECP_G))
    if q_point is None:
        raise ValueError("taproot tweaked key is infinity")
    return q_point


def tap_tweak_output_key_and_parity(
    internal_xonly_32: bytes, merkle_root: bytes | None = None
) -> tuple[bytes, bool]:
    q_point = _tap_tweak_point(internal_xonly_32, merkle_root)
    return q_point[0].to_bytes(32, "big"), bool(q_point[1] & 1)


def tap_tweak_pubkey(internal_xonly_32: bytes, merkle_root_32_or_none: bytes | None) -> bytes:
    return _tap_tweak_point(internal_xonly_32, merkle_root_32_or_none)[0].to_bytes(32, "big")


def tap_tweak_privkey(priv: bytes, merkle_root: bytes | None = None) -> bytes:
    raw = _req_bytes("priv", priv, 32)
    d0 = int.from_bytes(raw, "big")
    _req_int("priv", d0, 1, SECP_N - 1)
    p_point = pubkey_point_from_privkey(d0)
    d_even = d0 if (p_point[1] & 1) == 0 else SECP_N - d0
    mr = b"" if merkle_root is None else _req_bytes("merkle_root", merkle_root, 32)
    t = int.from_bytes(tagged_hash("TapTweak", p_point[0].to_bytes(32, "big") + mr), "big")
    if t >= SECP_N:
        raise ValueError("tweak out of range")
    q = (d_even + t) % SECP_N
    if q == 0:
        raise ValueError("tweaked private key is zero")
    return q.to_bytes(32, "big")


def schnorr_sign(privkey: bytes, msg32: bytes, aux_rand: bytes | None = None) -> bytes:
    pk = _req_bytes("privkey", privkey, 32)
    msg = _req_bytes("msg32", msg32, 32)
    d0 = int.from_bytes(pk, "big")
    _req_int("privkey", d0, 1, SECP_N - 1)
    p_point = pubkey_point_from_privkey(d0)
    d = d0 if (p_point[1] & 1) == 0 else SECP_N - d0
    px = p_point[0].to_bytes(32, "big")
    if aux_rand is None:
        aux = secrets.token_bytes(32)
    else:
        aux = _req_bytes("aux_rand", aux_rand, 32)
    t = bytes(a ^ b for a, b in zip(d.to_bytes(32, "big"), tagged_hash("BIP0340/aux", aux)))
    counter = 0
    while True:
        nonce_data = t + px + msg if counter == 0 else t + px + msg + ser_u32_le(counter)
        rand = tagged_hash("BIP0340/nonce", nonce_data)
        k0 = int.from_bytes(rand, "big") % SECP_N
        if k0 != 0:
            r_point = point_mul(k0, SECP_G)
            assert r_point is not None
            k = k0 if (r_point[1] & 1) == 0 else SECP_N - k0
            rx = r_point[0].to_bytes(32, "big")
            e = int.from_bytes(tagged_hash("BIP0340/challenge", rx + px + msg), "big") % SECP_N
            sig = rx + ((k + e * d) % SECP_N).to_bytes(32, "big")
            if not schnorr_verify(px, msg, sig):
                raise RuntimeError("BIP-340 self-verification failed")
            return sig
        counter += 1


def schnorr_verify(pubkey_xonly_32: bytes, msg32: bytes, sig_64: bytes) -> bool:
    try:
        px = _req_bytes("pubkey_xonly_32", pubkey_xonly_32, 32)
        msg = _req_bytes("msg32", msg32, 32)
        sig = _req_bytes("sig_64", sig_64, 64)
        p_point = lift_x_even(px)
        r = int.from_bytes(sig[:32], "big")
        s = int.from_bytes(sig[32:], "big")
        if r >= SECP_P or s >= SECP_N:
            return False
        e = int.from_bytes(tagged_hash("BIP0340/challenge", sig[:32] + px + msg), "big") % SECP_N
        r_calc = point_add(point_mul(s, SECP_G), point_mul(SECP_N - e, p_point))
        return r_calc is not None and (r_calc[1] & 1) == 0 and r_calc[0] == r
    except Exception:
        return False


def _der_encode_int(x: int) -> bytes:
    b = x.to_bytes((x.bit_length() + 7) // 8, "big")
    if b[0] & 0x80:
        b = b"\x00" + b
    return b"\x02" + bytes([len(b)]) + b


def der_encode_rs(r: int, s: int) -> bytes:
    _req_int("r", r, 1, SECP_N - 1)
    _req_int("s", s, 1, SECP_N - 1)
    body = _der_encode_int(r) + _der_encode_int(s)
    if len(body) > 70:
        raise ValueError("DER sequence too long")
    return b"\x30" + bytes([len(body)]) + body


def _der_read_int(buf: bytes, pos: int) -> tuple[int, int]:
    if pos + 2 > len(buf) or buf[pos] != 0x02:
        raise ValueError("expected DER INTEGER tag")
    ln = buf[pos + 1]
    start = pos + 2
    end = start + ln
    if ln == 0 or end > len(buf):
        raise ValueError("invalid DER INTEGER length")
    raw = buf[start:end]
    if raw[0] & 0x80:
        raise ValueError("negative DER INTEGER")
    if ln > 1 and raw[0] == 0x00 and not (raw[1] & 0x80):
        raise ValueError("non-minimal DER INTEGER padding")
    return int.from_bytes(raw, "big"), end


def _parse_der_rs(sig_der: bytes) -> tuple[int, int]:
    buf = _req_bytes("sig_der", sig_der)
    if len(buf) < 8 or len(buf) > 72:
        raise ValueError("DER signature length out of range")
    if buf[0] != 0x30 or buf[1] != len(buf) - 2:
        raise ValueError("invalid DER SEQUENCE header or trailing bytes")
    r, pos = _der_read_int(buf, 2)
    s, pos = _der_read_int(buf, pos)
    if pos != len(buf):
        raise ValueError("trailing bytes inside DER signature")
    _req_int("r", r, 1, SECP_N - 1)
    _req_int("s", s, 1, SECP_N - 1)
    return r, s


def _hmac_sha256(key: bytes, data: bytes) -> bytes:
    return hmac.new(key, data, hashlib.sha256).digest()


def _rfc6979_nonces(d: int, digest32: bytes):
    """RFC 6979 section 3.2 HMAC-DRBG nonce generator (SHA-256, qlen = 256)."""
    x = d.to_bytes(32, "big")
    h1 = (int.from_bytes(digest32, "big") % SECP_N).to_bytes(32, "big")
    v = b"\x01" * 32
    k = b"\x00" * 32
    k = _hmac_sha256(k, v + b"\x00" + x + h1)
    v = _hmac_sha256(k, v)
    k = _hmac_sha256(k, v + b"\x01" + x + h1)
    v = _hmac_sha256(k, v)
    while True:
        v = _hmac_sha256(k, v)
        cand = int.from_bytes(v, "big")
        if 1 <= cand < SECP_N:
            yield cand
        k = _hmac_sha256(k, v + b"\x00")
        v = _hmac_sha256(k, v)


def ecdsa_sign_der(priv: bytes | int, digest32: bytes) -> bytes:
    digest = _req_bytes("digest32", digest32, 32)
    if type(priv) is int:
        d = _req_int("priv", priv, 1, SECP_N - 1)
    else:
        raw = _req_bytes("priv", priv, 32)
        d = int.from_bytes(raw, "big")
        _req_int("priv", d, 1, SECP_N - 1)
    z = int.from_bytes(digest, "big")

    if _HAS_CRYPTOGRAPHY:
        key = _crypto_ec.derive_private_key(d, _crypto_ec.SECP256K1())
        sig = key.sign(digest, _crypto_ec.ECDSA(_crypto_utils.Prehashed(_crypto_hashes.SHA256())))
        r, s = _crypto_utils.decode_dss_signature(sig)
        s = s if s <= SECP_N // 2 else SECP_N - s
        return der_encode_rs(r, s)

    for k in _rfc6979_nonces(d, digest):
        r_pt = point_mul(k, SECP_G)
        assert r_pt is not None
        r = r_pt[0] % SECP_N
        if r == 0:
            continue
        s = (pow(k, -1, SECP_N) * (z + r * d)) % SECP_N
        if s == 0:
            continue
        s = s if s <= SECP_N // 2 else SECP_N - s
        return der_encode_rs(r, s)
    raise RuntimeError("RFC6979 nonce loop failed")


def _decode_ecdsa_pubkey(pubkey: bytes) -> Point:
    if len(pubkey) == 33:
        if pubkey[0] not in (2, 3):
            raise ValueError("invalid compressed pubkey prefix")
        return _lift_x_parity(pubkey[1:], odd=bool(pubkey[0] & 1))
    if len(pubkey) == 65 and pubkey[0] == 4:
        x = int.from_bytes(pubkey[1:33], "big")
        y = int.from_bytes(pubkey[33:], "big")
        pt = (x, y)
        if not is_on_curve(pt):
            raise ValueError("uncompressed pubkey not on curve")
        return pt
    raise ValueError("unsupported pubkey encoding")


def ecdsa_verify(pubkey33: bytes, digest32: bytes, sig_der: bytes) -> bool:
    try:
        pk = _req_bytes("pubkey", pubkey33)
        digest = _req_bytes("digest32", digest32, 32)
        q_point = _decode_ecdsa_pubkey(pk)
        r, s = _parse_der_rs(sig_der)
        z = int.from_bytes(digest, "big")
        w = pow(s, -1, SECP_N)
        u1 = (z * w) % SECP_N
        u2 = (r * w) % SECP_N
        r_point = point_add(point_mul(u1, SECP_G), point_mul(u2, q_point))
        return r_point is not None and (r_point[0] % SECP_N) == r
    except Exception:
        return False


def ser_outpoint(prev_txid_le: bytes, vout: int) -> bytes:
    return _req_bytes("prev_txid_le", prev_txid_le, 32) + ser_u32_le(vout)


@dataclass(frozen=True)
class TxOut:
    value_sats: int
    script_pubkey: bytes

    def __post_init__(self) -> None:
        _req_int("value_sats", self.value_sats, 0, MAX_MONEY_SATS)
        object.__setattr__(self, "script_pubkey", _req_bytes("script_pubkey", self.script_pubkey))


@dataclass
class TxIn:
    prev_txid_le: bytes
    vout: int
    script_sig: bytes = b""
    sequence: int = 0xFFFFFFFE

    def __post_init__(self) -> None:
        self.prev_txid_le = _req_bytes("prev_txid_le", self.prev_txid_le, 32)
        _req_int("vout", self.vout, 0, 0xFFFFFFFF)
        self.script_sig = _req_bytes("script_sig", self.script_sig)
        _req_int("sequence", self.sequence, 0, 0xFFFFFFFF)

    @property
    def outpoint_str(self) -> str:
        return f"{self.prev_txid_le[::-1].hex()}:{self.vout}"


def ser_txout(txout: TxOut) -> bytes:
    if not isinstance(txout, TxOut):
        raise ValueError("expected TxOut")
    return ser_u64_le(txout.value_sats) + varint(len(txout.script_pubkey)) + txout.script_pubkey


def _ser_txin(tin: TxIn) -> bytes:
    return (
        tin.prev_txid_le
        + ser_u32_le(tin.vout)
        + varint(len(tin.script_sig))
        + tin.script_sig
        + ser_u32_le(tin.sequence)
    )


def ser_witness_stack(stack: list[bytes]) -> bytes:
    items = [_req_bytes("witness item", item) for item in stack]
    return varint(len(items)) + b"".join(varint(len(it)) + it for it in items)


def parse_witness_stack(data: bytes, pos: int = 0) -> tuple[list[bytes], int]:
    buf = _req_bytes("data", data)
    count, p = read_varint(buf, pos)
    if count > len(buf) - p:
        raise ValueError("witness item count exceeds remaining bytes")
    stack: list[bytes] = []
    for _ in range(count):
        ln, p = read_varint(buf, p)
        if ln > len(buf) - p:
            raise ValueError("truncated witness item")
        stack.append(buf[p : p + ln])
        p += ln
    return stack, p


@dataclass
class Tx:
    version: int = 2
    vin: list[TxIn] = field(default_factory=list)
    vout: list[TxOut] = field(default_factory=list)
    locktime: int = 0
    witnesses: list[list[bytes]] | None = None

    def __post_init__(self) -> None:
        _req_int("version", self.version, -(1 << 31), (1 << 31) - 1)
        _req_int("locktime", self.locktime, 0, 0xFFFFFFFF)
        if self.witnesses is not None and len(self.witnesses) != len(self.vin):
            raise ValueError("len(witnesses) must equal len(vin)")

    def serialize(self, include_witness: bool = True) -> bytes:
        use_wit = (
            include_witness
            and self.witnesses is not None
            and any(len(w) > 0 for w in self.witnesses)
        )
        if self.witnesses is not None and len(self.witnesses) != len(self.vin):
            raise ValueError("len(witnesses) must equal len(vin)")
        out = bytearray(ser_i32_le(self.version))
        if use_wit:
            out += b"\x00\x01"
        out += varint(len(self.vin))
        for tin in self.vin:
            out += _ser_txin(tin)
        out += varint(len(self.vout))
        for tout in self.vout:
            out += ser_txout(tout)
        if use_wit:
            assert self.witnesses is not None
            for stack in self.witnesses:
                out += ser_witness_stack(stack)
        out += ser_u32_le(self.locktime)
        return bytes(out)

    def txid_hex(self) -> str:
        return hash256(self.serialize(include_witness=False))[::-1].hex()

    def wtxid_hex(self) -> str:
        return hash256(self.serialize(include_witness=True))[::-1].hex()

    def weight(self) -> int:
        base = len(self.serialize(include_witness=False))
        total = len(self.serialize(include_witness=True))
        return base * 3 + total

    def vsize(self) -> int:
        return (self.weight() + 3) // 4

    @classmethod
    def parse(
        cls, data: bytes, allow_witness: bool = True, strip_trailing_check: bool = True
    ) -> Tx:
        buf = _req_bytes("data", data)
        if len(buf) < 10:
            raise ValueError("transaction too short")
        version = int.from_bytes(buf[0:4], "little", signed=True)
        pos = 4
        has_wit = False
        if buf[pos] == 0x00:
            if not allow_witness:
                raise ValueError("witness data not allowed")
            if pos + 1 >= len(buf):
                raise ValueError("truncated segwit marker/flag")
            flag = buf[pos + 1]
            if flag != 0x01:
                raise ValueError("invalid segwit flag (must be 0x01 after marker 0x00)")
            has_wit = True
            pos += 2

        n_in, pos = read_varint(buf, pos)
        if n_in > len(buf) - pos:
            raise ValueError("input count exceeds remaining transaction bytes")
        vin: list[TxIn] = []
        for _ in range(n_in):
            if pos + 36 > len(buf):
                raise ValueError("truncated input outpoint")
            prev_txid_le = buf[pos : pos + 32]
            vout = int.from_bytes(buf[pos + 32 : pos + 36], "little")
            pos += 36
            slen, pos = read_varint(buf, pos)
            if slen > len(buf) - pos:
                raise ValueError("truncated scriptSig")
            script_sig = buf[pos : pos + slen]
            pos += slen
            if pos + 4 > len(buf):
                raise ValueError("truncated input sequence")
            sequence = int.from_bytes(buf[pos : pos + 4], "little")
            pos += 4
            vin.append(TxIn(prev_txid_le, vout, script_sig, sequence))

        n_out, pos = read_varint(buf, pos)
        if n_out > len(buf) - pos:
            raise ValueError("output count exceeds remaining transaction bytes")
        vout: list[TxOut] = []
        for _ in range(n_out):
            tout, pos = parse_txout(buf, pos)
            vout.append(tout)

        witnesses: list[list[bytes]] | None = None
        if has_wit:
            witnesses = []
            for _ in range(len(vin)):
                stack, pos = parse_witness_stack(buf, pos)
                witnesses.append(stack)
            if not any(len(w) > 0 for w in witnesses):
                raise ValueError("Superfluous witness record")

        if pos + 4 > len(buf):
            raise ValueError("truncated locktime")
        locktime = int.from_bytes(buf[pos : pos + 4], "little")
        pos += 4

        if strip_trailing_check and pos != len(buf):
            raise ValueError(f"trailing bytes after transaction ({len(buf) - pos} bytes)")
        return cls(version=version, vin=vin, vout=vout, locktime=locktime, witnesses=witnesses)


def parse_tx(data: bytes) -> Tx:
    return Tx.parse(data, allow_witness=True, strip_trailing_check=True)


def tx_from_hex(s: str) -> Tx:
    if not isinstance(s, str):
        raise ValueError("tx hex must be str")
    try:
        raw = bytes.fromhex(s.strip())
    except ValueError as exc:
        raise ValueError("invalid hex string") from exc
    return parse_tx(raw)


def parse_txout(data: bytes, pos: int = 0) -> tuple[TxOut, int]:
    buf = _req_bytes("data", data)
    _req_int("pos", pos, 0, len(buf))
    if pos + 8 > len(buf):
        raise ValueError("truncated txout value")
    value = int.from_bytes(buf[pos : pos + 8], "little")
    p = pos + 8
    slen, p = read_varint(buf, p)
    if slen > len(buf) - p:
        raise ValueError("truncated txout script_pubkey")
    sp = buf[p : p + slen]
    p += slen
    if value > MAX_MONEY_SATS:
        raise ValueError("txout value exceeds MAX_MONEY")
    return TxOut(value, sp), p


def bip143_sighash(
    tx: Tx,
    input_index: int,
    prevout_scriptpubkey: bytes,
    prevout_value_sats: int,
    sighash_type: int = SIGHASH_ALL,
) -> bytes:
    """BIP-143 SegWit v0 digest.

    ``prevout_scriptpubkey`` may be a native P2WPKH ``0014<hash160>`` program (converted to
    the BIP-143 ``scriptCode`` ``76a914<hash160>88ac`` per BIP-143 P2WPKH rules), a P2WSH
    witness script / explicit ``scriptCode`` (used verbatim), or legacy scriptCode.
    """
    _req_int("input_index", input_index, 0, len(tx.vin) - 1)
    spk_in = _req_bytes("prevout_scriptpubkey", prevout_scriptpubkey)
    script_code = (
        b"\x76\xa9\x14" + spk_in[2:] + b"\x88\xac"
        if len(spk_in) == 22 and spk_in[:2] == b"\x00\x14"
        else spk_in
    )
    val = _req_int("prevout_value_sats", prevout_value_sats, 0, MAX_MONEY_SATS)
    _req_int("sighash_type", sighash_type, 0, 0xFFFFFFFF)
    base_type = sighash_type & 0x1F
    anyonecanpay = bool(sighash_type & SIGHASH_ANYONECANPAY)

    if anyonecanpay:
        hash_prevouts = b"\x00" * 32
    else:
        hash_prevouts = hash256(b"".join(ser_outpoint(t.prev_txid_le, t.vout) for t in tx.vin))

    if anyonecanpay or base_type in (SIGHASH_SINGLE, SIGHASH_NONE):
        hash_sequence = b"\x00" * 32
    else:
        hash_sequence = hash256(b"".join(ser_u32_le(t.sequence) for t in tx.vin))

    if base_type not in (SIGHASH_NONE, SIGHASH_SINGLE):
        hash_outputs = hash256(b"".join(ser_txout(o) for o in tx.vout))
    elif base_type == SIGHASH_SINGLE and input_index < len(tx.vout):
        hash_outputs = hash256(ser_txout(tx.vout[input_index]))
    else:
        hash_outputs = b"\x00" * 32

    tin = tx.vin[input_index]
    preimage = (
        ser_i32_le(tx.version)
        + hash_prevouts
        + hash_sequence
        + ser_outpoint(tin.prev_txid_le, tin.vout)
        + varint(len(script_code))
        + script_code
        + ser_u64_le(val)
        + ser_u32_le(tin.sequence)
        + hash_outputs
        + ser_u32_le(tx.locktime)
        + ser_u32_le(sighash_type)
    )
    return hash256(preimage)


_TAPROOT_SIGHASH_TYPES = {0x00, 0x01, 0x02, 0x03, 0x81, 0x82, 0x83}


def taproot_sighash(
    tx: Tx,
    input_index: int,
    prevouts: list[TxOut],
    *,
    leaf_hash: bytes | None = None,
    sighash_type: int = SIGHASH_DEFAULT,
) -> bytes:
    """BIP-341 signature message hash (no annex, key path or script path).

    ``sighash_type`` must be one of 0 (SIGHASH_DEFAULT), 1, 2, 3, 0x81, 0x82, 0x83.
    """
    _req_int("input_index", input_index, 0, len(tx.vin) - 1)
    if not isinstance(prevouts, (list, tuple)) or len(prevouts) != len(tx.vin):
        raise ValueError("prevouts must have one TxOut per transaction input")
    pos = []
    for po in prevouts:
        if not isinstance(po, TxOut):
            raise ValueError("prevouts must contain TxOut instances")
        pos.append(po)
    if sighash_type not in _TAPROOT_SIGHASH_TYPES or type(sighash_type) is not int:
        raise ValueError(f"invalid taproot sighash_type: {sighash_type}")

    base_type = sighash_type & 0x03
    anyonecanpay = bool(sighash_type & SIGHASH_ANYONECANPAY)
    if base_type == SIGHASH_SINGLE and input_index >= len(tx.vout):
        raise ValueError("SIGHASH_SINGLE without corresponding output")

    # spend_type: (ext_flag << 1) | annex_present, annex_present = 0 here.
    ext_flag = 1 if leaf_hash is not None else 0
    spend_type = ext_flag * 2

    msg = bytearray()
    msg += bytes([sighash_type])
    msg += ser_i32_le(tx.version)
    msg += ser_u32_le(tx.locktime)

    if not anyonecanpay:
        msg += sha256(b"".join(ser_outpoint(t.prev_txid_le, t.vout) for t in tx.vin))
        msg += sha256(b"".join(ser_u64_le(po.value_sats) for po in pos))
        msg += sha256(b"".join(varint(len(po.script_pubkey)) + po.script_pubkey for po in pos))
        msg += sha256(b"".join(ser_u32_le(t.sequence) for t in tx.vin))

    if base_type not in (SIGHASH_NONE, SIGHASH_SINGLE):
        msg += sha256(b"".join(ser_txout(o) for o in tx.vout))

    msg += bytes([spend_type])

    if anyonecanpay:
        tin = tx.vin[input_index]
        po = pos[input_index]
        msg += ser_outpoint(tin.prev_txid_le, tin.vout)
        msg += ser_u64_le(po.value_sats)
        msg += varint(len(po.script_pubkey)) + po.script_pubkey
        msg += ser_u32_le(tin.sequence)
    else:
        msg += ser_u32_le(input_index)

    if base_type == SIGHASH_SINGLE:
        msg += sha256(ser_txout(tx.vout[input_index]))

    if leaf_hash is not None:
        lh = _req_bytes("leaf_hash", leaf_hash, 32)
        msg += lh
        msg += b"\x00"  # key_version = 0
        msg += ser_u32_le(0xFFFFFFFF)  # codeseparator_pos (none executed)

    # BIP-341: tagged hash with 0x00 epoch byte prepended to the signature message.
    return tagged_hash("TapSighash", b"\x00" + bytes(msg))


tap_sighash = taproot_sighash


# ---------------------------------------------------------------------------
# Taproot trees, control blocks and CSV clawback vault
# ---------------------------------------------------------------------------


def tapleaf_hash(script: bytes, leaf_version: int = TAPROOT_LEAF_VERSION) -> bytes:
    sc = _req_bytes("script", script)
    lv = _req_int("leaf_version", leaf_version, 0, 0xFF)
    return tagged_hash("TapLeaf", bytes([lv]) + varint(len(sc)) + sc)


def tapbranch_hash(a: bytes, b: bytes) -> bytes:
    ha = _req_bytes("a", a, 32)
    hb = _req_bytes("b", b, 32)
    if ha < hb:
        pair = ha + hb
    else:
        pair = hb + ha
    return tagged_hash("TapBranch", pair)


def _validate_scripts(scripts: list[bytes]) -> list[bytes]:
    if not isinstance(scripts, (list, tuple)) or not (1 <= len(scripts) <= 1000):
        raise ValueError("scripts must be a non-empty list of at most 1000 scripts")
    return [_req_bytes("script", s) for s in scripts]


def _merkle_root_from_leaves(leaves: list[bytes]) -> bytes:
    level = list(leaves)
    while len(level) > 1:
        nxt: list[bytes] = []
        for i in range(0, len(level), 2):
            if i + 1 < len(level):
                nxt.append(tapbranch_hash(level[i], level[i + 1]))
            else:
                nxt.append(level[i])  # BIP-341 odd-node promotion
        level = nxt
    return level[0]


def tap_merkle_root(scripts: list[bytes]) -> bytes:
    """BIP-341 merkle root of scripts (left-to-right list order, odd promotion).

    A single leaf's merkle root is the tapleaf hash itself (no TapBranch hash).
    """
    sc = _validate_scripts(scripts)
    return _merkle_root_from_leaves([tapleaf_hash(s) for s in sc])


merkle_root_from_scripts = tap_merkle_root
taproot_merkle_root = tap_merkle_root


def merkle_proof_for_leaf(scripts: list[bytes], index: int) -> tuple[list[bytes], bytes]:
    """Inclusion proof hashes for ``scripts[index]`` and the committed merkle root.

    Sibling hashes are returned bottom-up. At odd-sized levels where the node has
    no sibling, the node is promoted unchanged and no proof hash is appended.
    """
    sc = _validate_scripts(scripts)
    _req_int("index", index, 0, len(sc) - 1)
    level = [tapleaf_hash(s) for s in sc]
    pos = index
    proof: list[bytes] = []
    while len(level) > 1:
        sib = pos ^ 1
        if sib < len(level):
            proof.append(level[sib])
        nxt: list[bytes] = []
        for i in range(0, len(level), 2):
            if i + 1 < len(level):
                nxt.append(tapbranch_hash(level[i], level[i + 1]))
            else:
                nxt.append(level[i])
        pos //= 2
        level = nxt
    return proof, level[0]


def merkle_root_from_proof(
    leaf_hash: bytes, proof: list[bytes], positions: list[int] | None = None
) -> bytes:
    acc = _req_bytes("leaf_hash", leaf_hash, 32)
    if not isinstance(proof, (list, tuple)):
        raise ValueError("proof must be a list of 32-byte hashes")
    if positions is not None and len(positions) != len(proof):
        raise ValueError("positions length must match proof length")
    for sib in proof:
        # tapbranch_hash sorts its two 32-byte children, so fold order is unambiguous.
        acc = tapbranch_hash(acc, _req_bytes("proof sibling", sib, 32))
    return acc


def _resolve_leaf_index(all_scripts: list[bytes], script_hex_or_index: object) -> int:
    if type(script_hex_or_index) is int:
        _req_int("script index", script_hex_or_index, 0, len(all_scripts) - 1)
        return script_hex_or_index  # type: ignore[return-value]
    if isinstance(script_hex_or_index, str):
        try:
            needle = bytes.fromhex(script_hex_or_index)
        except ValueError as exc:
            raise ValueError("script_hex_or_index hex is invalid") from exc
    elif isinstance(script_hex_or_index, (bytes, bytearray, memoryview)):
        needle = bytes(script_hex_or_index)
    else:
        raise ValueError("script_hex_or_index must be int index, hex str or script bytes")
    for i, s in enumerate(all_scripts):
        if s == needle:
            return i
    raise ValueError("script not found in all_scripts_in_same_order")


def control_block_for_leaf(
    internal_xonly: bytes,
    all_scripts_in_same_order: list[bytes],
    script_hex_or_index: int,
    leaf_version: int = TAPROOT_LEAF_VERSION,
) -> tuple[bytes, bytes]:
    """Return ``(control_block, merkle_root)`` for a leaf in ``all_scripts_in_same_order``.

    ``script_hex_or_index`` accepts an integer index into the list, raw script bytes, or
    hex string of the script. List order defines pair grouping (all tree helpers preserve
    caller list order). Single-leaf control blocks are 33 bytes with merkle_root == leaf_hash.
    """
    ix = _req_bytes("internal_xonly", internal_xonly, 32)
    lv = _req_int("leaf_version", leaf_version, 0, 0xFF)
    sc = _validate_scripts(all_scripts_in_same_order)
    idx = _resolve_leaf_index(sc, script_hex_or_index)
    leaves = [tapleaf_hash(s, lv) for s in sc]
    # Compute proof over the leaf hashes at requested leaf_version.
    level = list(leaves)
    pos = idx
    proof: list[bytes] = []
    while len(level) > 1:
        sib = pos ^ 1
        if sib < len(level):
            proof.append(level[sib])
        nxt: list[bytes] = []
        for i in range(0, len(level), 2):
            if i + 1 < len(level):
                nxt.append(tapbranch_hash(level[i], level[i + 1]))
            else:
                nxt.append(level[i])
        pos //= 2
        level = nxt
    merkle_root = level[0]
    _, q_odd = tap_tweak_output_key_and_parity(ix, merkle_root)
    ctrl_byte = (lv & TAPROOT_CONTROL_BLOCK_VERSION_MASK) | (1 if q_odd else 0)
    cb = bytes([ctrl_byte]) + ix + b"".join(proof)
    return cb, merkle_root


def taproot_output_key_from_control_block(script: bytes, control_block: bytes) -> tuple[bytes, bytes]:
    """Fold control block proof over ``script`` and return ``(output_key_xonly, leaf_hash)``."""
    cb = _req_bytes("control_block", control_block)
    sc = _req_bytes("script", script)
    if len(cb) < 33 or (len(cb) - 33) % 32 != 0:
        raise ValueError("invalid control block length")
    leaf_ver = cb[0] & TAPROOT_CONTROL_BLOCK_VERSION_MASK
    ix = cb[1:33]
    leaf_hash = tapleaf_hash(sc, leaf_ver)
    proof = [cb[33 + i : 33 + i + 32] for i in range(0, len(cb) - 33, 32)]
    merkle_root = merkle_root_from_proof(leaf_hash, proof)
    out_key = tap_tweak_pubkey(ix, merkle_root)
    return out_key, leaf_hash


def csv_clawback_script(pubkey_xonly_32: bytes, lock_blocks: int) -> bytes:
    pk = _req_bytes("pubkey_xonly_32", pubkey_xonly_32, 32)
    lift_x_even(pk)  # ensure x is a valid curve point
    _req_int("lock_blocks", lock_blocks, 1, 65535)
    return (
        push_script_num(lock_blocks)
        + bytes([OP_CHECKSEQUENCEVERIFY, OP_DROP])
        + push_data(pk)
        + bytes([OP_CHECKSIG])
    )


@dataclass
class VaultInfo:
    address: str
    script_pubkey: bytes
    internal_xonly: bytes
    output_key_xonly: bytes
    leaf_script: bytes
    leaf_hash: bytes
    merkle_root: bytes
    control_block: bytes


def csv_vault_info(
    pubkey_xonly_32: bytes,
    lock_blocks: int,
    hrp: str = "bcrt",
    internal_xonly_32: bytes = NUMS_XONLY,
) -> VaultInfo:
    ix = _req_bytes("internal_xonly_32", internal_xonly_32, 32)
    leaf_script = csv_clawback_script(pubkey_xonly_32, lock_blocks)
    leaf_hash = tapleaf_hash(leaf_script)
    merkle_root = leaf_hash
    cb, mr = control_block_for_leaf(ix, [leaf_script], 0)
    assert mr == merkle_root
    output_key = tap_tweak_pubkey(ix, merkle_root)
    script_pubkey = b"\x51\x20" + output_key
    address = bech32_encode_addr(hrp, 1, output_key)
    return VaultInfo(
        address=address,
        script_pubkey=script_pubkey,
        internal_xonly=ix,
        output_key_xonly=output_key,
        leaf_script=leaf_script,
        leaf_hash=leaf_hash,
        merkle_root=merkle_root,
        control_block=cb,
    )


def csv_clawback_witness_signature_stack(sig64_or_65: bytes, vault: VaultInfo) -> list[bytes]:
    sig = _req_bytes("sig", sig64_or_65)
    if len(sig) not in (64, 65):
        raise ValueError("schnorr signature must be 64 or 65 bytes")
    return [sig, vault.leaf_script, vault.control_block]
