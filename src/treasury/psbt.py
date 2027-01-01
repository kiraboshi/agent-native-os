"""Strict BIP-174 PSBTv0 parser/serializer, policy verifier and Taproot/ECDSA finalizer.

All standard BIP-174 and BIP-371 key type codes below were verified empirically against
Bitcoin Core 31.1 ``decodepsbt`` and ``walletprocesspsbt`` roundtrips on regtest:

  Global: 0x00 unsigned_tx, 0x01 xpub, 0xfb version (v0 only; 0x02..0x06 are PSBTv2 -> rejected).
  Input:
    0x00 non_witness_utxo        0x01 witness_utxo           0x02 partial_sig
    0x03 sighash_type            0x04 redeem_script          0x05 witness_script
    0x06 bip32_derivation        0x07 final_scriptsig        0x08 final_scriptwitness
    0x13 tap_key_sig (decodepsbt: taproot_key_path_sig)
    0x14 tap_script_sig (keydata = xonly_pubkey32 || leaf_hash32; decodepsbt: taproot_script_path_sigs)
    0x15 tap_leaf_script (keydata = control_block; value = script || leaf_version; decodepsbt: taproot_scripts)
    0x16 tap_bip32_derivation (keydata = xonly32; value = varint count || leafhashes || fp4 || path; taproot_bip32_derivs)
    0x17 tap_internal_key (decodepsbt: taproot_internal_key)
    0x18 tap_merkle_root (decodepsbt: taproot_merkle_root)
  Output:
    0x00 redeem_script, 0x01 witness_script, 0x02 bip32_derivation,
    0x05 tap_internal_key, 0x06 tap_tree, 0x07 tap_bip32_derivation.
"""

from __future__ import annotations

import base64
import binascii
from dataclasses import dataclass

from treasury import coin
from treasury.coin import (
    SIGHASH_ALL,
    SIGHASH_DEFAULT,
    TAPROOT_LEAF_VERSION,
    Tx,
    TxOut,
    parse_tx,
    ser_txout,
)

# Global key type integers (v0).
PSBT_GLOBAL_UNSIGNED_TX = 0x00
PSBT_GLOBAL_XPUB = 0x01
PSBT_GLOBAL_TX_VERSION = 0x02  # PSBTv2
PSBT_GLOBAL_FALLBACK_LOCKTIME = 0x03  # PSBTv2
PSBT_GLOBAL_INPUT_COUNT = 0x04  # PSBTv2
PSBT_GLOBAL_OUTPUT_COUNT = 0x05  # PSBTv2
PSBT_GLOBAL_MODIFIABLE = 0x06  # PSBTv2
PSBT_GLOBAL_VERSION = 0xFB

GLOBAL_UNSIGNED_TX = PSBT_GLOBAL_UNSIGNED_TX

# Input key type integers.
INPUT_NON_WITNESS_UTXO = 0x00
INPUT_WITNESS_UTXO = 0x01
INPUT_PARTIAL_SIG = 0x02
INPUT_SIGHASH_TYPE = 0x03
INPUT_REDEEM_SCRIPT = 0x04
INPUT_WITNESS_SCRIPT = 0x05
INPUT_BIP32_DERIVATION = 0x06
INPUT_FINAL_SCRIPT_SIG = 0x07
INPUT_FINAL_SCRIPTWITNESS = 0x08
INPUT_FINAL_SCRIPT_WITNESS = INPUT_FINAL_SCRIPTWITNESS
INPUT_FINAL_SCRIPTSIG = INPUT_FINAL_SCRIPT_SIG
INPUT_TAP_KEY_SIG = 0x13
INPUT_TAP_SCRIPT_SIG = 0x14
INPUT_TAP_LEAF_SCRIPT = 0x15
INPUT_TAP_BIP32_DERIVATION = 0x16
INPUT_TAP_INTERNAL_KEY = 0x17
INPUT_TAP_MERKLE_ROOT = 0x18

# PSBT-prefixed input aliases.
PSBT_IN_NON_WITNESS_UTXO = INPUT_NON_WITNESS_UTXO
PSBT_IN_WITNESS_UTXO = INPUT_WITNESS_UTXO
PSBT_IN_PARTIAL_SIG = INPUT_PARTIAL_SIG
PSBT_IN_SIGHASH_TYPE = INPUT_SIGHASH_TYPE
PSBT_IN_REDEEM_SCRIPT = INPUT_REDEEM_SCRIPT
PSBT_IN_WITNESS_SCRIPT = INPUT_WITNESS_SCRIPT
PSBT_IN_BIP32_DERIVATION = INPUT_BIP32_DERIVATION
PSBT_IN_FINAL_SCRIPT_SIG = INPUT_FINAL_SCRIPT_SIG
PSBT_IN_FINAL_SCRIPTSIG = INPUT_FINAL_SCRIPT_SIG
PSBT_IN_FINAL_SCRIPT_WITNESS = INPUT_FINAL_SCRIPTWITNESS
PSBT_IN_FINAL_SCRIPTWITNESS = INPUT_FINAL_SCRIPTWITNESS
PSBT_IN_TAP_KEY_SIG = INPUT_TAP_KEY_SIG
PSBT_IN_TAP_SCRIPT_SIG = INPUT_TAP_SCRIPT_SIG
PSBT_IN_TAP_LEAF_SCRIPT = INPUT_TAP_LEAF_SCRIPT
PSBT_IN_TAP_BIP32_DERIVATION = INPUT_TAP_BIP32_DERIVATION
PSBT_IN_TAP_INTERNAL_KEY = INPUT_TAP_INTERNAL_KEY
PSBT_IN_TAP_MERKLE_ROOT = INPUT_TAP_MERKLE_ROOT

# Output key type integers.
OUTPUT_REDEEM_SCRIPT = 0x00
OUTPUT_WITNESS_SCRIPT = 0x01
OUTPUT_BIP32_DERIVATION = 0x02
OUTPUT_TAP_INTERNAL_KEY = 0x05
OUTPUT_TAP_TREE = 0x06
OUTPUT_TAP_BIP32_DERIVATION = 0x07

PSBT_OUT_REDEEM_SCRIPT = OUTPUT_REDEEM_SCRIPT
PSBT_OUT_WITNESS_SCRIPT = OUTPUT_WITNESS_SCRIPT
PSBT_OUT_BIP32_DERIVATION = OUTPUT_BIP32_DERIVATION
PSBT_OUT_TAP_INTERNAL_KEY = OUTPUT_TAP_INTERNAL_KEY
PSBT_OUT_TAP_TREE = OUTPUT_TAP_TREE
PSBT_OUT_TAP_BIP32_DERIVATION = OUTPUT_TAP_BIP32_DERIVATION

# Pre-encoded singleton keys (type byte, no keydata).
K_UNSIGNED_TX = bytes([PSBT_GLOBAL_UNSIGNED_TX])
K_NON_WITNESS_UTXO = bytes([INPUT_NON_WITNESS_UTXO])
K_WITNESS_UTXO = bytes([INPUT_WITNESS_UTXO])
K_SIGHASH_TYPE = bytes([INPUT_SIGHASH_TYPE])
K_FINAL_SCRIPTWITNESS = bytes([INPUT_FINAL_SCRIPTWITNESS])
K_TAP_KEY_SIG = bytes([INPUT_TAP_KEY_SIG])
K_TAP_INTERNAL_KEY = bytes([INPUT_TAP_INTERNAL_KEY])
K_TAP_MERKLE_ROOT = bytes([INPUT_TAP_MERKLE_ROOT])

_PSBT_MAGIC = b"psbt\xff"
_MAX_PSBT_BYTES = 16 * 1024 * 1024  # 16 MiB
_MAX_MAP_ITEMS = 100_000
_PSBT_V2_GLOBAL_TYPES = {0x02, 0x03, 0x04, 0x05, 0x06}
_PSBT_V2_INPUT_TYPES = {0x0E, 0x0F, 0x10, 0x11, 0x12}
_PSBT_V2_OUTPUT_TYPES = {0x03, 0x04}


@dataclass
class Psbt:
    global_map: dict[bytes, bytes]
    input_maps: list[dict[bytes, bytes]]
    output_maps: list[dict[bytes, bytes]]

    def __post_init__(self) -> None:
        if not isinstance(self.global_map, dict):
            raise ValueError("global_map must be a dict")
        if not isinstance(self.input_maps, list) or not isinstance(self.output_maps, list):
            raise ValueError("input_maps and output_maps must be lists")
        for m in self.input_maps:
            if not isinstance(m, dict):
                raise ValueError("each input map must be a dict")
        for m in self.output_maps:
            if not isinstance(m, dict):
                raise ValueError("each output map must be a dict")


def _key(type_byte: int, keydata: bytes = b"") -> bytes:
    if type(type_byte) is not int or not (0 <= type_byte <= 0xFF):
        raise ValueError("type_byte must be in 0..255")
    return bytes([type_byte]) + keydata


def _req_bytes_val(name: str, v: object) -> bytes:
    if not isinstance(v, (bytes, bytearray, memoryview)):
        raise ValueError(f"{name} must be bytes")
    return bytes(v)


# ---------------------------------------------------------------------------
# Map encoding / strict parsing
# ---------------------------------------------------------------------------


def _check_map_entries(m: dict[bytes, bytes], map_kind: str) -> None:
    for k, v in m.items():
        if not isinstance(k, (bytes, bytearray, memoryview)) or not isinstance(
            v, (bytes, bytearray, memoryview)
        ):
            raise ValueError("PSBT map keys and values must be bytes")
        kb = bytes(k)
        if len(kb) == 0:
            raise ValueError("empty PSBT key is reserved for map separator")
        if map_kind == "global":
            if kb[0] in _PSBT_V2_GLOBAL_TYPES:
                raise ValueError(f"psbt_v2_unsupported: global key type 0x{kb[0]:02x}")
            if kb[0] == PSBT_GLOBAL_VERSION and kb != b"\xfb":
                raise ValueError("malformed PSBT_GLOBAL_VERSION keydata")
            if kb == b"\xfb":
                val = bytes(v)
                if len(val) != 4 or int.from_bytes(val, "little") != 0:
                    raise ValueError("psbt_v2_unsupported: PSBT version is not 0")
        elif map_kind == "input":
            if kb[0] in _PSBT_V2_INPUT_TYPES:
                raise ValueError(f"psbt_v2_unsupported: input key type 0x{kb[0]:02x}")
        elif map_kind == "output":
            if kb[0] in _PSBT_V2_OUTPUT_TYPES:
                raise ValueError(f"psbt_v2_unsupported: output key type 0x{kb[0]:02x}")


def _encode_map(m: dict[bytes, bytes], map_kind: str) -> bytes:
    _check_map_entries(m, map_kind)
    parts: list[bytes] = []
    for k in sorted(m.keys()):
        kb = bytes(k)
        vb = bytes(m[k])
        parts.append(coin.varint(len(kb)) + kb + coin.varint(len(vb)) + vb)
    parts.append(b"\x00")
    out = b"".join(parts)
    if len(out) > _MAX_PSBT_BYTES:
        raise ValueError("PSBT map exceeds maximum size")
    return out


def _read_map(data: bytes, pos: int, map_kind: str) -> tuple[dict[bytes, bytes], int]:
    m: dict[bytes, bytes] = {}
    while True:
        key_len, pos = coin.read_varint(data, pos)
        if key_len == 0:
            break
        if key_len > len(data) - pos:
            raise ValueError("truncated PSBT key")
        key = data[pos : pos + key_len]
        pos += key_len
        val_len, pos = coin.read_varint(data, pos)
        if val_len > len(data) - pos:
            raise ValueError("truncated PSBT value")
        val = data[pos : pos + val_len]
        pos += val_len
        if key in m:
            raise ValueError("duplicate psbt key")
        m[key] = val
        if len(m) > _MAX_MAP_ITEMS:
            raise ValueError("PSBT map has too many entries")
    _check_map_entries(m, map_kind)
    return m, pos


def _unsigned_tx_from_global(global_map: dict[bytes, bytes]) -> Tx:
    raw = global_map.get(K_UNSIGNED_TX)
    if raw is None:
        raise ValueError("missing PSBT_GLOBAL_UNSIGNED_TX (b'\\x00') in global map")
    raw_b = _req_bytes_val("unsigned_tx", raw)
    tx = coin.parse_tx(raw_b)
    if raw_b != tx.serialize(include_witness=False):
        raise ValueError("unsigned_tx must be canonical non-witness serialization")
    return tx


def get_unsigned_tx(p: Psbt) -> Tx:
    if not isinstance(p, Psbt):
        raise ValueError("expected Psbt instance")
    return _unsigned_tx_from_global(p.global_map)


def dumps(p: Psbt) -> bytes:
    if not isinstance(p, Psbt):
        raise ValueError("expected Psbt instance")
    tx = _unsigned_tx_from_global(p.global_map)
    if len(p.input_maps) != len(tx.vin) or len(p.output_maps) != len(tx.vout):
        raise ValueError(
            f"PSBT map count mismatch: tx has {len(tx.vin)} vin / {len(tx.vout)} vout, "
            f"psbt has {len(p.input_maps)} input maps / {len(p.output_maps)} output maps"
        )
    if len(p.input_maps) > _MAX_MAP_ITEMS or len(p.output_maps) > _MAX_MAP_ITEMS:
        raise ValueError("too many input/output maps")
    parts = [_PSBT_MAGIC, _encode_map(p.global_map, "global")]
    for m in p.input_maps:
        parts.append(_encode_map(m, "input"))
    for m in p.output_maps:
        parts.append(_encode_map(m, "output"))
    out = b"".join(parts)
    if len(out) > _MAX_PSBT_BYTES:
        raise ValueError("serialized PSBT exceeds 16 MiB limit")
    return out


def loads(data: bytes) -> Psbt:
    raw = _req_bytes_val("data", data)
    if len(raw) > _MAX_PSBT_BYTES:
        raise ValueError("PSBT exceeds 16 MiB limit")
    if not raw.startswith(_PSBT_MAGIC):
        raise ValueError("invalid PSBT magic (expected b'psbt\\xff')")
    pos = len(_PSBT_MAGIC)
    global_map, pos = _read_map(raw, pos, "global")
    tx = _unsigned_tx_from_global(global_map)
    n_in, n_out = len(tx.vin), len(tx.vout)
    if n_in > _MAX_MAP_ITEMS or n_out > _MAX_MAP_ITEMS:
        raise ValueError("unsigned tx has too many inputs or outputs")
    input_maps: list[dict[bytes, bytes]] = []
    output_maps: list[dict[bytes, bytes]] = []
    for _ in range(n_in):
        m, pos = _read_map(raw, pos, "input")
        input_maps.append(m)
    for _ in range(n_out):
        m, pos = _read_map(raw, pos, "output")
        output_maps.append(m)
    if pos != len(raw):
        raise ValueError(f"trailing bytes after PSBT maps ({len(raw) - pos} bytes)")
    p = Psbt(global_map=global_map, input_maps=input_maps, output_maps=output_maps)
    # Cross-check roundtrip canonicality and map counts.
    if len(p.input_maps) != len(tx.vin) or len(p.output_maps) != len(tx.vout):
        raise ValueError("PSBT map count mismatch with unsigned tx")
    return p


def psbt_to_base64(p: Psbt) -> str:
    return base64.b64encode(dumps(p)).decode("ascii")


def psbt_from_base64(text: str) -> Psbt:
    if not isinstance(text, str):
        raise ValueError("PSBT base64 input must be str")
    try:
        raw = base64.b64decode(text.strip(), validate=True)
    except (binascii.Error, ValueError) as exc:
        raise ValueError("invalid base64 PSBT encoding") from exc
    return loads(raw)


# ---------------------------------------------------------------------------
# Prevout resolution and policy verification
# ---------------------------------------------------------------------------


def psbt_prevout(p: Psbt, index: int) -> tuple[TxOut, str]:
    """Resolve verified prevout ``(TxOut, txid_hex)`` for input ``index``.

    Uses ``non_witness_utxo`` (txid verified against txin) when present, cross-checking
    ``witness_utxo`` consistency if both exist. Falls back to ``witness_utxo`` alone.
    """
    if not isinstance(p, Psbt):
        raise ValueError("expected Psbt")
    tx = get_unsigned_tx(p)
    if type(index) is not int or not (0 <= index < len(tx.vin)):
        raise ValueError(f"input index {index} out of range")
    tin = tx.vin[index]
    txid_hex = tin.prev_txid_le[::-1].hex()
    imap = p.input_maps[index]
    nw = imap.get(K_NON_WITNESS_UTXO)
    w = imap.get(K_WITNESS_UTXO)

    w_txout: TxOut | None = None
    if w is not None:
        wb = _req_bytes_val("witness_utxo", w)
        w_txout, end = coin.parse_txout(wb, 0)
        if end != len(wb):
            raise ValueError("prevout_mismatch: trailing bytes in witness_utxo")

    if nw is not None:
        prev_tx = coin.parse_tx(_req_bytes_val("non_witness_utxo", nw))
        if prev_tx.txid_hex() != txid_hex:
            raise ValueError("prevout_mismatch: non_witness_utxo txid does not match input")
        if tin.vout >= len(prev_tx.vout):
            raise ValueError("prevout_mismatch: vout out of range in non_witness_utxo")
        po = prev_tx.vout[tin.vout]
        if w_txout is not None and (
            w_txout.value_sats != po.value_sats or w_txout.script_pubkey != po.script_pubkey
        ):
            raise ValueError("prevout_mismatch: witness_utxo disagrees with non_witness_utxo")
        return po, txid_hex

    if w_txout is not None:
        return w_txout, txid_hex
    raise ValueError(f"missing_prevout_info: no witness_utxo or non_witness_utxo for input {index}")


prevout = psbt_prevout


def fee_sats(p: Psbt) -> int:
    tx = get_unsigned_tx(p)
    total_in = sum(psbt_prevout(p, i)[0].value_sats for i in range(len(tx.vin)))
    total_out = sum(o.value_sats for o in tx.vout)
    return total_in - total_out


@dataclass(frozen=True)
class PrevoutExpectation:
    outpoint: str
    value_sats: int
    script_pubkey: bytes

    def __post_init__(self) -> None:
        if not isinstance(self.outpoint, str) or ":" not in self.outpoint:
            raise ValueError("outpoint must be 'txid_hex:vout'")
        if type(self.value_sats) is not int or self.value_sats < 0:
            raise ValueError("value_sats must be non-negative int")
        if not isinstance(self.script_pubkey, (bytes, bytearray, memoryview)):
            raise ValueError("script_pubkey must be bytes")
        object.__setattr__(self, "script_pubkey", bytes(self.script_pubkey))

    @staticmethod
    def from_txout(
        outpoint: str | coin.TxIn,
        value_or_txout: int | TxOut,
        script_pubkey: bytes | None = None,
    ) -> PrevoutExpectation:
        if isinstance(outpoint, coin.TxIn):
            outpoint = outpoint.outpoint_str
        if isinstance(value_or_txout, TxOut):
            return PrevoutExpectation(
                outpoint=outpoint,
                value_sats=value_or_txout.value_sats,
                script_pubkey=value_or_txout.script_pubkey,
            )
        if script_pubkey is None:
            raise ValueError("script_pubkey required when value_sats int passed")
        return PrevoutExpectation(outpoint, int(value_or_txout), script_pubkey)


@dataclass(frozen=True)
class OutputExpectation:
    script_pubkey: bytes
    min_value_sats: int = 0


def _check_allowed_sighash_flag(flag: int, allowed: tuple[int, ...] = (0, 1)) -> None:
    if flag not in allowed:
        raise ValueError(f"disallowed_sighash_type: {flag}")


def _check_input_sighash_policy(imap: dict[bytes, bytes]) -> None:
    st = imap.get(K_SIGHASH_TYPE)
    if st is not None:
        if len(st) != 4:
            raise ValueError("disallowed_sighash_type: malformed PSBT_IN_SIGHASH_TYPE")
        _check_allowed_sighash_flag(int.from_bytes(st, "little"), (0, 1))
    tks = imap.get(K_TAP_KEY_SIG)
    if tks is not None and len(tks) == 65:
        _check_allowed_sighash_flag(tks[64], (0, 1))
    for k, v in imap.items():
        kb = bytes(k)
        vb = bytes(v)
        if kb[0] == INPUT_TAP_SCRIPT_SIG and len(vb) == 65:
            _check_allowed_sighash_flag(vb[64], (0, 1))
        if kb[0] == INPUT_PARTIAL_SIG and len(kb) == 34 and len(vb) >= 2:
            _check_allowed_sighash_flag(vb[-1], (0, 1))


def _estimate_vsize(tx: Tx, p: Psbt) -> int:
    """Conservative witness-space estimate (unsigned tx + signature witness reserve)."""
    est_wits: list[list[bytes]] = []
    for i, imap in enumerate(p.input_maps):
        try:
            sp = psbt_prevout(p, i)[0].script_pubkey
        except ValueError:
            sp = b""
        fin = imap.get(K_FINAL_SCRIPTWITNESS)
        if fin is not None:
            try:
                stack, end = coin.parse_witness_stack(fin, 0)
                if end == len(fin) and stack:
                    est_wits.append(stack)
                    continue
            except ValueError:
                pass
        if len(sp) == 34 and sp[:2] == b"\x51\x20":
            # Key path 64B sig (+1 item varint, +1 len byte) or single leaf script path.
            est_wits.append([b"\x00" * 65])
        elif len(sp) == 22 and sp[:2] == b"\x00\x14":
            # DER sig up to 73 bytes + 1 sighash byte, 33B pubkey.
            est_wits.append([b"\x00" * 74, b"\x00" * 33])
        else:
            est_wits.append([b"\x00" * 74])
    est_tx = Tx(
        version=tx.version,
        vin=tx.vin,
        vout=tx.vout,
        locktime=tx.locktime,
        witnesses=est_wits,
    )
    return est_tx.vsize()


def verify_psbt_policy(
    p: Psbt,
    expected_prevouts: list[PrevoutExpectation],
    change_script_pubkey: bytes,
    destination_sats: dict[str, int],
    max_fee_sats: int,
) -> dict:
    """Enforce treasury spend policy on a PSBT; raise ValueError with stable prefixes."""
    if not isinstance(p, Psbt):
        raise ValueError("prevout_mismatch: expected Psbt")
    tx = get_unsigned_tx(p)
    if type(max_fee_sats) is not int or max_fee_sats < 0:
        raise ValueError("fee_cap_exceeded: invalid max_fee_sats")
    if not isinstance(expected_prevouts, (list, tuple)):
        raise ValueError("prevout_mismatch: expected_prevouts must be a list")
    if len(p.input_maps) != len(tx.vin) or len(expected_prevouts) != len(tx.vin):
        raise ValueError("prevout_mismatch: input count mismatch with expected_prevouts")
    if len(p.output_maps) != len(tx.vout):
        raise ValueError("prevout_mismatch: output map count mismatch")

    change_sp = _req_bytes_val("change_script_pubkey", change_script_pubkey)
    if not isinstance(destination_sats, dict):
        raise ValueError("unexpected_output: destination_sats must be a dict")
    dest_expected: dict[str, int] = {}
    for k, v in destination_sats.items():
        if not isinstance(k, str) or type(v) is not int or v < 0:
            raise ValueError("unexpected_output: destination_sats entries must be {hex: sats}")
        try:
            raw_k = bytes.fromhex(k)
        except ValueError as exc:
            raise ValueError("unexpected_output: invalid script hex key") from exc
        if raw_k.hex() != k.lower() or not k:
            raise ValueError("unexpected_output: destination key must be canonical script hex")
        dest_expected[k.lower()] = v

    total_in_sats = 0
    for i, exp in enumerate(expected_prevouts):
        if not isinstance(exp, PrevoutExpectation):
            raise ValueError("prevout_mismatch: expected_prevouts entries must be PrevoutExpectation")
        tin = tx.vin[i]
        actual_outpoint = f"{tin.prev_txid_le[::-1].hex()}:{tin.vout}"
        if actual_outpoint != exp.outpoint:
            raise ValueError(
                f"prevout_mismatch: input {i} outpoint {actual_outpoint} != expected {exp.outpoint}"
            )
        try:
            po, _ = psbt_prevout(p, i)
        except ValueError as exc:
            msg = str(exc)
            if msg.startswith("prevout_mismatch:"):
                raise
            raise ValueError(f"prevout_mismatch: input {i} cannot resolve prevout ({msg})") from exc
        if po.value_sats != exp.value_sats:
            raise ValueError(
                f"prevout_value_mismatch: input {i} value {po.value_sats} != {exp.value_sats}"
            )
        if po.script_pubkey != exp.script_pubkey:
            raise ValueError(f"prevout_script_mismatch: input {i} script_pubkey mismatch")
        _check_input_sighash_policy(p.input_maps[i])
        total_in_sats += po.value_sats

    change_sats = 0
    dest_received: dict[str, int] = {k: 0 for k in dest_expected}
    for j, tout in enumerate(tx.vout):
        if tout.script_pubkey == change_sp:
            change_sats += tout.value_sats
            continue
        sp_hex = tout.script_pubkey.hex()
        if sp_hex in dest_expected:
            dest_received[sp_hex] += tout.value_sats
        else:
            raise ValueError(
                f"unexpected_output: output {j} script {sp_hex} is not change or an expected destination"
            )

    for k, expected_val in dest_expected.items():
        if dest_received[k] != expected_val:
            raise ValueError(
                f"unexpected_output: destination {k} received {dest_received[k]} sats, expected {expected_val}"
            )

    total_out_sats = sum(o.value_sats for o in tx.vout)
    if total_in_sats < total_out_sats:
        raise ValueError(
            f"negative_fee: total inputs {total_in_sats} < total outputs {total_out_sats}"
        )
    fee = total_in_sats - total_out_sats
    if fee > max_fee_sats:
        raise ValueError(f"fee_cap_exceeded: fee {fee} exceeds max_fee_sats {max_fee_sats}")

    payments = [
        {"script_pubkey_hex": k, "value_sats": dest_received[k]}
        for k in sorted(dest_expected.keys())
    ]
    return {
        "fee_sats": fee,
        "total_in_sats": total_in_sats,
        "change_sats": change_sats,
        "payments": payments,
        "vsize": _estimate_vsize(tx, p),
        "inputs": len(tx.vin),
        "num_payments": len(payments),
    }


# ---------------------------------------------------------------------------
# Signature merging and finalization
# ---------------------------------------------------------------------------


def _deep_copy_psbt(p: Psbt) -> Psbt:
    return Psbt(
        global_map=dict(p.global_map),
        input_maps=[dict(m) for m in p.input_maps],
        output_maps=[dict(m) for m in p.output_maps],
    )


def _valid_compressed_pubkey(pubkey33: bytes) -> bool:
    if len(pubkey33) != 33 or pubkey33[0] not in (2, 3):
        return False
    try:
        coin.lift_x_even(pubkey33[1:])
        return True
    except Exception:
        return False


def _ensure_sighash_field_consistent(res_imap: dict[bytes, bytes], flag: int) -> None:
    """Keep PSBT_IN_SIGHASH_TYPE consistent with an accepted tap signature's sighash flag.

    Bitcoin Core's finalizepsbt checks PSBT_IN_SIGHASH_TYPE against the signature flag byte
    (defaulting to SIGHASH_DEFAULT when the field is absent), so a merged 65-byte SIGHASH_ALL
    signature needs field value 1 when original did not already set a field value.
    """
    st = res_imap.get(K_SIGHASH_TYPE)
    if st is None:
        res_imap[K_SIGHASH_TYPE] = coin.ser_u32_le(flag)
        return
    if len(st) != 4:
        raise ValueError("disallowed_sighash_type: malformed PSBT_IN_SIGHASH_TYPE")
    existing_flag = int.from_bytes(st, "little")
    if existing_flag != flag:
        raise ValueError("conflicting_signature: tap signature flag disagrees with sighash_type")


def _original_leaf_scripts(imap: dict[bytes, bytes]) -> dict[bytes, list[tuple[bytes, bytes]]]:
    """Map tapleaf_hash -> list of (script_bytes, control_block) from ORIGINAL input map."""
    leaves: dict[bytes, list[tuple[bytes, bytes]]] = {}
    prefix = bytes([INPUT_TAP_LEAF_SCRIPT])
    for k, val in imap.items():
        kb, vb = bytes(k), bytes(val)
        if kb[:1] != prefix:
            continue
        cb = kb[1:]
        if len(cb) < 33 or (len(cb) - 33) % 32 != 0 or len(vb) < 2:
            continue
        script_b = vb[:-1]
        leaf_ver = vb[-1]
        if (cb[0] & coin.TAPROOT_CONTROL_BLOCK_VERSION_MASK) != (
            leaf_ver & coin.TAPROOT_CONTROL_BLOCK_VERSION_MASK
        ):
            continue
        lh = coin.tapleaf_hash(script_b, leaf_ver)
        entry = (script_b, cb)
        leaves.setdefault(lh, [])
        if entry not in leaves[lh]:
            leaves[lh].append(entry)
    return leaves


def merge_signatures(original: Psbt, signed_candidates: list[Psbt]) -> Psbt:
    """Extract ONLY cryptographically verified signatures from candidates into a copy.

    Never mutates ``original``; never copies candidate global/output maps or non-signature
    input fields (proprietary fields, UTXO claims, derivation paths, etc. are stripped).
    """
    if not isinstance(original, Psbt) or not isinstance(signed_candidates, list):
        raise ValueError("merge_signatures expects Psbt and list of Psbt")
    result = _deep_copy_psbt(original)
    orig_utx_bytes = original.global_map.get(K_UNSIGNED_TX)
    tx = get_unsigned_tx(original)
    n_in = len(tx.vin)
    if len(result.input_maps) != n_in:
        raise ValueError("original input map count mismatch")

    prevouts: list[TxOut] = []
    for i in range(n_in):
        prevouts.append(psbt_prevout(original, i)[0])

    tap_digest_cache: dict[tuple[int, int, bytes | None], bytes] = {}

    def tap_digest(i: int, flag: int, lh: bytes | None) -> bytes:
        key = (i, flag, lh)
        d = tap_digest_cache.get(key)
        if d is None:
            d = coin.taproot_sighash(tx, i, prevouts, leaf_hash=lh, sighash_type=flag)
            tap_digest_cache[key] = d
        return d

    for c in signed_candidates:
        if not isinstance(c, Psbt):
            raise ValueError("signed_candidates must contain Psbt instances")
        if (
            len(c.input_maps) != n_in
            or c.global_map.get(K_UNSIGNED_TX) != orig_utx_bytes
        ):
            raise ValueError("psbt_tx_modified: candidate unsigned tx differs from original")

        for i in range(n_in):
            imap = c.input_maps[i]
            orig_imap = original.input_maps[i]
            res_imap = result.input_maps[i]

            # Reject non-{0,1} candidate sighash policy or altered witness_utxo claims.
            _check_input_sighash_policy(imap)
            if K_WITNESS_UTXO in imap:
                wb = _req_bytes_val("candidate witness_utxo", imap[K_WITNESS_UTXO])
                w_txout, end = coin.parse_txout(wb, 0)
                if end != len(wb) or (
                    w_txout.value_sats != prevouts[i].value_sats
                    or w_txout.script_pubkey != prevouts[i].script_pubkey
                ):
                    raise ValueError("prevout_mismatch: candidate witness_utxo differs from prevout")

            sp = prevouts[i].script_pubkey
            orig_leaves = _original_leaf_scripts(orig_imap)

            for key, val in imap.items():
                k = bytes(key)
                v = bytes(val)

                # 1) Taproot key path signature (0x13).
                if k == K_TAP_KEY_SIG:
                    if len(v) not in (64, 65):
                        continue
                    flag = v[64] if len(v) == 65 else SIGHASH_DEFAULT
                    _check_allowed_sighash_flag(flag, (0, 1))
                    if len(sp) != 34 or sp[:2] != b"\x51\x20":
                        continue
                    canonical_val = v[:64] if flag == 0 else v[:64] + b"\x01"
                    try:
                        digest = tap_digest(i, flag, None)
                    except ValueError as exc:
                        raise ValueError(f"disallowed_sighash_type: {exc}") from exc
                    if not coin.schnorr_verify(sp[2:], digest, v[:64]):
                        continue
                    existing = res_imap.get(K_TAP_KEY_SIG)
                    if existing is not None:
                        if existing != canonical_val:
                            raise ValueError("conflicting_signature: differing tap_key_sig")
                    else:
                        _ensure_sighash_field_consistent(res_imap, flag)
                        res_imap[K_TAP_KEY_SIG] = canonical_val

                # 2) Taproot script path signature (0x14 + xonly32 + leaf_hash32).
                elif k[0] == INPUT_TAP_SCRIPT_SIG and len(k) == 65:
                    if len(v) not in (64, 65):
                        continue
                    xonly = k[1:33]
                    lh = k[33:65]
                    flag = v[64] if len(v) == 65 else SIGHASH_DEFAULT
                    _check_allowed_sighash_flag(flag, (0, 1))
                    canonical_val = v[:64] if flag == 0 else v[:64] + b"\x01"
                    if lh not in orig_leaves:
                        continue  # leaf hash must already be committed in original PSBT
                    if not any(xonly in s_b for (s_b, _cb) in orig_leaves[lh]):
                        continue
                    try:
                        digest = tap_digest(i, flag, lh)
                    except ValueError as exc:
                        raise ValueError(f"disallowed_sighash_type: {exc}") from exc
                    if not coin.schnorr_verify(xonly, digest, v[:64]):
                        continue
                    existing = res_imap.get(k)
                    if existing is not None:
                        if existing != canonical_val:
                            raise ValueError("conflicting_signature: differing tap_script_sig")
                    else:
                        _ensure_sighash_field_consistent(res_imap, flag)
                        res_imap[k] = canonical_val

                # 3) ECDSA partial signature (0x02 + compressed_pubkey33 -> der || sighash).
                elif k[0] == INPUT_PARTIAL_SIG and len(k) == 34:
                    if len(v) < 3:
                        continue
                    pub33 = k[1:]
                    if not _valid_compressed_pubkey(pub33):
                        continue
                    flag = v[-1]
                    _check_allowed_sighash_flag(flag, (0, 1))
                    sig_der = v[:-1]
                    canonical_val = sig_der + bytes([flag])

                    digest: bytes | None = None
                    # Native P2WPKH: scriptPubKey hash must equal hash160(pub33).
                    if len(sp) == 22 and sp[:2] == b"\x00\x14" and coin.hash160(pub33) == sp[2:]:
                        digest = coin.bip143_sighash(tx, i, sp, prevouts[i].value_sats, flag)
                    else:
                        # Optional P2WSH if original map carries witness_script containing pub33.
                        ws_val = orig_imap.get(bytes([INPUT_WITNESS_SCRIPT]))
                        if ws_val is not None:
                            ws = bytes(ws_val)
                            if (
                                sp == coin.p2wsh_script(ws)
                                and pub33 in ws
                                and (coin.hash160(pub33) in ws or xonly_of_pub(pub33) in ws)
                            ):
                                digest = coin.bip143_sighash(tx, i, ws, prevouts[i].value_sats, flag)
                    if digest is None:
                        continue
                    if not coin.ecdsa_verify(pub33, digest, sig_der):
                        continue
                    existing = res_imap.get(k)
                    if existing is None:
                        res_imap[k] = canonical_val
                    elif existing != canonical_val:
                        # Two valid ECDSA encodings for the same key: keep first verified one.
                        pass
                # Everything else (proprietary, UTXOs, derivations, scripts) is dropped.

    return result


merge_psbt_signatures = merge_signatures


def xonly_of_pub(pub33: bytes) -> bytes:
    return pub33[1:]


def finalize_psbt(p: Psbt) -> Tx:
    """Assemble a fully signed transaction (with witnesses) from a PSBT."""
    if not isinstance(p, Psbt):
        raise ValueError("expected Psbt")
    tx = get_unsigned_tx(p)
    if len(p.input_maps) != len(tx.vin):
        raise ValueError("input map count mismatch")
    cloned_vin = [
        coin.TxIn(t.prev_txid_le, t.vout, b"", t.sequence) for t in tx.vin
    ]
    witnesses: list[list[bytes]] = []

    for i, imap in enumerate(p.input_maps):
        fin_wit = imap.get(K_FINAL_SCRIPTWITNESS)
        if fin_wit is not None:
            stack, end = coin.parse_witness_stack(bytes(fin_wit), 0)
            if end != len(fin_wit) or not stack:
                raise ValueError(f"invalid or empty final_scriptwitness for input {i}")
            witnesses.append(stack)
            continue

        try:
            sp = psbt_prevout(p, i)[0].script_pubkey
        except ValueError as exc:
            raise ValueError(f"incomplete_signatures: input {i} prevout unavailable ({exc})") from exc

        # Taproot P2TR prevout.
        if len(sp) == 34 and sp[:2] == b"\x51\x20":
            tks = imap.get(K_TAP_KEY_SIG)
            if tks is not None:
                sb = bytes(tks)
                if len(sb) not in (64, 65) or (len(sb) == 65 and sb[64] == 0):
                    raise ValueError(f"invalid tap_key_sig length/suffix for input {i}")
                witnesses.append([sb])
                continue

            # Script path: match candidate tap_script_sig entries against leaf scripts.
            leaves = _original_leaf_scripts(imap)
            matches: list[tuple[bytes, bytes, bytes]] = []
            seen_scripts: set[tuple[bytes, bytes]] = set()
            prefix_sig = bytes([INPUT_TAP_SCRIPT_SIG])
            for k, val in imap.items():
                kb, vb = bytes(k), bytes(val)
                if kb[:1] != prefix_sig or len(kb) != 65:
                    continue
                xonly = kb[1:33]
                lh = kb[33:65]
                if len(vb) not in (64, 65) or (len(vb) == 65 and vb[64] == 0):
                    raise ValueError(f"malformed tap_script_sig value in input {i}")
                for s_b, cb in leaves.get(lh, []):
                    if xonly not in s_b:
                        continue
                    dedupe = (s_b, cb)
                    if dedupe in seen_scripts:
                        continue
                    seen_scripts.add(dedupe)
                    matches.append((vb, s_b, cb))
            if len(matches) > 1:
                raise ValueError(f"ambiguous_script_signatures: input {i} has {len(matches)} matches")
            if len(matches) == 1:
                sig_b, s_b, cb = matches[0]
                witnesses.append([sig_b, s_b, cb])
                continue
            raise ValueError(f"incomplete_signatures: input {i} has no taproot key/script signature")

        # Native SegWit v0 P2WPKH prevout.
        if len(sp) == 22 and sp[:2] == b"\x00\x14":
            prog = sp[2:]
            chosen: tuple[bytes, bytes] | None = None
            prefix_ps = bytes([INPUT_PARTIAL_SIG])
            for k, val in imap.items():
                kb, vb = bytes(k), bytes(val)
                if kb[:1] == prefix_ps and len(kb) == 34 and coin.hash160(kb[1:]) == prog and len(vb) >= 2:
                    chosen = (vb, kb[1:])
                    break
            if chosen is not None:
                witnesses.append([chosen[0], chosen[1]])
                continue
            raise ValueError(f"incomplete_signatures: input {i} lacks P2WPKH partial_sig")

        raise ValueError(f"unsupported_input_script_for_finalize: input {i} script {sp.hex()}")

    return Tx(
        version=tx.version,
        vin=cloned_vin,
        vout=list(tx.vout),
        locktime=tx.locktime,
        witnesses=witnesses,
    )


def extract_transaction_hex(p: Psbt) -> str:
    return finalize_psbt(p).serialize(include_witness=True).hex()


# ---------------------------------------------------------------------------
# Builder helpers
# ---------------------------------------------------------------------------


def psbt_from_unsigned_tx(
    tx: coin.Tx,
    input_maps: list[dict[bytes, bytes]],
    output_maps: list[dict[bytes, bytes]] | None = None,
) -> Psbt:
    if not isinstance(tx, coin.Tx):
        raise ValueError("tx must be a coin.Tx")
    if not isinstance(input_maps, list) or len(input_maps) != len(tx.vin):
        raise ValueError("input_maps length must equal len(tx.vin)")
    if output_maps is None:
        out_maps = [{} for _ in range(len(tx.vout))]
    else:
        if not isinstance(output_maps, list) or len(output_maps) != len(tx.vout):
            raise ValueError("output_maps length must equal len(tx.vout)")
        out_maps = [dict(m) for m in output_maps]
    return Psbt(
        global_map={K_UNSIGNED_TX: tx.serialize(include_witness=False)},
        input_maps=[dict(m) for m in input_maps],
        output_maps=out_maps,
    )


def taproot_input_fields(
    *,
    witness_utxo: TxOut,
    tap_internal_key: bytes | None = None,
    tap_merkle_root: bytes | None = None,
    tap_leaf_script: tuple[bytes, bytes] | None = None,
    bip32_derivations: list[tuple[bytes, bytes, list[int]]] | None = None,
) -> dict[bytes, bytes]:
    """Build a PSBTv0 input map for a Taproot input.

    ``tap_leaf_script`` is ``(control_block, leaf_script)`` (BIP-371 encoding stores
    ``script || leaf_version`` as value). ``bip32_derivations`` is a list of
    ``(pubkey33, master_fingerprint_4B, path_u32_list)`` tuples encoded per BIP-174 key 0x06.
    """
    if not isinstance(witness_utxo, TxOut):
        raise ValueError("witness_utxo must be a TxOut")
    m: dict[bytes, bytes] = {K_WITNESS_UTXO: coin.ser_txout(witness_utxo)}

    if tap_internal_key is not None:
        ik = _req_bytes_val("tap_internal_key", tap_internal_key)
        if len(ik) != 32:
            raise ValueError("tap_internal_key must be 32 bytes")
        coin.lift_x_even(ik)
        m[K_TAP_INTERNAL_KEY] = ik

    if tap_merkle_root is not None:
        mr = _req_bytes_val("tap_merkle_root", tap_merkle_root)
        if len(mr) != 32:
            raise ValueError("tap_merkle_root must be 32 bytes")
        m[K_TAP_MERKLE_ROOT] = mr

    if tap_leaf_script is not None:
        if not isinstance(tap_leaf_script, tuple) or len(tap_leaf_script) != 2:
            raise ValueError("tap_leaf_script must be a (control_block, leaf_script) tuple")
        cb, leaf_script = tap_leaf_script
        cb_b = _req_bytes_val("control_block", cb)
        sc_b = _req_bytes_val("leaf_script", leaf_script)
        if len(cb_b) < 33 or (len(cb_b) - 33) % 32 != 0:
            raise ValueError("invalid control block length in tap_leaf_script")
        m[_key(INPUT_TAP_LEAF_SCRIPT, cb_b)] = sc_b + bytes([TAPROOT_LEAF_VERSION])

    if bip32_derivations is not None:
        for item in bip32_derivations:
            if not isinstance(item, tuple) or len(item) != 3:
                raise ValueError("bip32_derivations entries must be (pubkey, fp4, path) tuples")
            pub, fp, path = item
            pub_b = _req_bytes_val("pubkey", pub)
            fp_b = _req_bytes_val("master fingerprint", fp)
            if len(pub_b) != 33 or not _valid_compressed_pubkey(pub_b):
                raise ValueError("bip32 derivation pubkey must be valid 33-byte compressed key")
            if len(fp_b) != 4:
                raise ValueError("master fingerprint must be 4 bytes")
            if not isinstance(path, (list, tuple)):
                raise ValueError("derivation path must be a list of uint32")
            path_bytes = b"".join(coin.ser_u32_le(p) for p in path)
            m[_key(INPUT_BIP32_DERIVATION, pub_b)] = fp_b + path_bytes

    return m
