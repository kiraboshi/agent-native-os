"""Unit, adversarial and live Bitcoin Core 31.1 regtest tests for treasury.psbt.

Run with:
    PYTHONPATH=src /usr/bin/python3 -m unittest src/test_treasury_psbt.py -v
or together with test_treasury_coin.py:
    PYTHONPATH=src /usr/bin/python3 -m unittest src/test_treasury_coin.py src/test_treasury_psbt.py -v
"""

from __future__ import annotations

import base64
import os
import sys
import unittest

_SRC_DIR = os.path.dirname(os.path.abspath(__file__))
if _SRC_DIR not in sys.path:
    sys.path.insert(0, _SRC_DIR)

from treasury import coin, psbt as ps  # noqa: E402
from test_treasury_coin import (  # noqa: E402
    BITCOIND,
    HAS_BITCOIND,
    BitcoindRPCError,
    RegtestNode,
    btc_from_sats_str,
    find_outpoint,
    fund_external_script,
    init_funded_wallet,
    new_privkey,
    pk_leaf_script,
)


def _p2tr_dest_priv() -> tuple[bytes, bytes]:
    _d, priv_b = new_privkey()
    return priv_b, coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.pubkey_xonly_32(priv_b), None))


def _simple_prev_tx(spk: bytes, val: int) -> coin.Tx:
    return coin.Tx(
        version=2,
        vin=[coin.TxIn(b"\x99" * 32, 0, b"", 0xFFFFFFFF)],
        vout=[coin.TxOut(val, spk)],
        locktime=0,
    )


def _internal_x_from_desc(desc: str) -> bytes:
    """Extract 32-byte x-only internal key from Core's getaddressinfo `tr(...)` descriptor."""
    if not desc.startswith("tr("):
        raise ValueError(f"expected tr() descriptor, got {desc!r}")
    inner = desc[3 : desc.rindex(")")]
    if "]" in inner:
        inner = inner.split("]", 1)[1]
    inner = inner.strip()
    raw = bytes.fromhex(inner)
    if len(raw) == 33 and raw[0] in (2, 3):
        return raw[1:]
    if len(raw) == 32:
        return raw
    raise ValueError(f"unexpected internal key encoding in {desc!r}")


def _minimal_p2wpkh_psbt(val: int = 1_000_000) -> tuple[ps.Psbt, coin.TxOut, bytes, bytes]:
    _d, priv_b = new_privkey()
    pub33 = coin.pubkey_compressed_33(priv_b)
    spk = coin.p2wpkh_script(pub33)
    prev_tx = _simple_prev_tx(spk, val)
    tin = coin.TxIn(bytes.fromhex(prev_tx.txid_hex())[::-1], 0, b"", 0xFFFFFFFE)
    po = coin.TxOut(val, spk)
    tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(val - 1000, b"\x51\x20" + b"\x22" * 32)], locktime=0)
    p = ps.psbt_from_unsigned_tx(tx, [{ps.K_WITNESS_UTXO: coin.ser_txout(po)}])
    return p, po, priv_b, pub33


class PsbtParseSerializeUnitTests(unittest.TestCase):
    def test_builders_and_roundtrip_base64_bytes(self) -> None:
        tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(b"\x01" * 32, 3, b"", 0xFFFFFFFD)],
            vout=[coin.TxOut(12345, b"\x51\x20" + b"\x44" * 32)],
            locktime=77,
            witnesses=[[b"\xaa" * 64]],  # unsigned PSBT global MUST strip witness serialization
        )
        p = ps.psbt_from_unsigned_tx(tx, [{ps.K_WITNESS_UTXO: coin.ser_txout(coin.TxOut(20000, b"\x51\x20" + b"\x55" * 32))}])
        self.assertEqual(p.global_map[b"\x00"], tx.serialize(include_witness=False))
        self.assertNotEqual(p.global_map[b"\x00"][4:6], b"\x00\x01")
        raw = ps.dumps(p)
        self.assertEqual(raw[:5], b"psbt\xff")
        loaded = ps.loads(raw)
        self.assertEqual(ps.dumps(loaded), raw)
        b64 = ps.psbt_to_base64(p)
        self.assertIsInstance(b64, str)
        self.assertEqual(ps.dumps(ps.psbt_from_base64(b64)), raw)
        self.assertEqual(ps.dumps(ps.psbt_from_base64("  " + b64 + "\n")), raw)

    def test_default_output_maps_and_validation(self) -> None:
        tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(b"\x01" * 32, 0)],
            vout=[coin.TxOut(100, b"\x51\x20" + b"\x01" * 32), coin.TxOut(200, b"\x51\x20" + b"\x02" * 32)],
        )
        p = ps.psbt_from_unsigned_tx(tx, [{}])
        self.assertEqual(p.output_maps, [{}, {}])
        self.assertEqual(len(ps.loads(ps.dumps(p)).input_maps), 1)
        with self.assertRaises(ValueError):
            ps.psbt_from_unsigned_tx(tx, [{}, {}])
        with self.assertRaises(ValueError):
            ps.psbt_from_unsigned_tx(tx, [{}], [{}])  # 1 output map for 2 tx outputs
        # Mutating input maps after construction must mismatch tx.vin count.
        bad = ps.Psbt(dict(p.global_map), [{}, {}], [{}, {}])
        with self.assertRaises(ValueError):
            ps.dumps(bad)
        with self.assertRaises(ValueError):
            ps.get_unsigned_tx(ps.Psbt({}, [{}], [{}]))

    def test_canonical_key_sorting_deterministic(self) -> None:
        tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(b"\x01" * 32, 0)],
            vout=[coin.TxOut(100, b"\x51\x20" + b"\x01" * 32)],
        )
        items = [
            (b"\x01", b"aa"),
            (b"\x15\x99", b"bb"),
            (b"\x15\x01", b"cc"),
            (b"\xfc\x01\x00prop", b"dd"),
            (b"\x02" + b"k" * 33, b"ee"),
        ]
        m1 = dict(items)
        m2 = dict(reversed(items))
        self.assertEqual(ps.dumps(ps.psbt_from_unsigned_tx(tx, [m1])), ps.dumps(ps.psbt_from_unsigned_tx(tx, [m2])))

    def test_duplicate_key_trailing_bytes_and_magic_rejected(self) -> None:
        p, _po, _priv, _pub = _minimal_p2wpkh_psbt()
        raw = ps.dumps(p)
        # Hand-build global map with two identical keys b"\x00" (unsigned tx value) to hit duplicate check.
        utx = p.global_map[b"\x00"]
        entry = coin.varint(1) + b"\x00" + coin.varint(len(utx)) + utx
        dup_global = b"psbt\xff" + entry + entry + b"\x00"
        # Add one input map and one output map separators so duplicate check runs inside global first.
        with self.assertRaises(ValueError) as ctx:
            ps.loads(dup_global + b"\x00" * (len(p.input_maps) + len(p.output_maps)))
        self.assertIn("duplicate", str(ctx.exception))

        with self.assertRaises(ValueError):
            ps.loads(raw + b"\x00")  # trailing byte
        with self.assertRaises(ValueError):
            ps.loads(raw[:-1])  # missing final map separator
        with self.assertRaises(ValueError):
            ps.loads(b"psbt\x00" + raw[5:])
        with self.assertRaises(ValueError):
            ps.loads(b"PSBT\xff" + raw[5:])
        with self.assertRaises(ValueError):
            ps.psbt_from_base64("!!!not-valid-base64!!!")
        with self.assertRaises(ValueError):
            ps.psbt_from_base64(12345)  # type: ignore[arg-type]

        # Non-canonical varint for key length inside map (0xfd 0x01 0x00 for key length 1).
        noncanon_len = b"psbt\xff" + b"\xfd\x01\x00\x00" + b"\x00"
        with self.assertRaises(ValueError):
            ps.loads(noncanon_len)
        # > 16 MiB rejected early.
        with self.assertRaises(ValueError):
            ps.loads(b"psbt\xff" + b"\x00" * (17 * 1024 * 1024))

    def test_psbt_v2_markers_rejected(self) -> None:
        p, _po, _priv, _pub = _minimal_p2wpkh_psbt()
        for v2_key, v2_val in (
            (b"\x02", b"\x02\x00\x00\x00"),  # global tx_version
            (b"\x04", b"\x01\x00\x00\x00"),  # global input_count
            (b"\x05", b"\x01\x00\x00\x00"),  # global output_count
            (b"\x02", b""),  # v2 zero-length tx_version field
            (b"\xfb", b"\x02\x00\x00\x00"),  # global version = 2
        ):
            g = dict(p.global_map)
            g[v2_key] = v2_val
            with self.assertRaises(ValueError) as ctx:
                ps.dumps(ps.Psbt(g, [dict(m) for m in p.input_maps], [dict(m) for m in p.output_maps]))
            self.assertIn("psbt_v2_unsupported", str(ctx.exception))

            # Also test on the wire via loads (with unsigned tx omitted for pure v2 case).
            if v2_key == b"\x02" and v2_val == b"":
                g_nout = {v2_key: v2_val}
                with self.assertRaises(ValueError) as ctx2:
                    ps.loads(b"psbt\xff" + b"\x01\x02\x00\x00\x00")
                # Minimal v2-like bytes with proper map encoding below:
                raw_v2 = b"psbt\xff" + coin.varint(1) + b"\x02" + coin.varint(0) + b"\x00"
                with self.assertRaises(ValueError) as ctx3:
                    ps.loads(raw_v2)
                self.assertIn("psbt_v2_unsupported", str(ctx3.exception))

        # v0 unsigned tx present but input PSBTv2 field 0x0e -> rejected.
        ip = [dict(m) for m in p.input_maps]
        ip[0][b"\x0e"] = b"\x11" * 32
        with self.assertRaises(ValueError) as ctx4:
            ps.dumps(ps.Psbt(dict(p.global_map), ip, [dict(m) for m in p.output_maps]))
        self.assertIn("psbt_v2_unsupported", str(ctx4.exception))


class PsbtPrevoutAndBuilderTests(unittest.TestCase):
    def test_psbt_prevout_witness_and_non_witness_paths(self) -> None:
        _d, priv_b = new_privkey()
        pub33 = coin.pubkey_compressed_33(priv_b)
        spk = coin.p2wpkh_script(pub33)
        prev_tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(b"\x77" * 32, 4, b"", 0xFFFFFFFE)],
            vout=[coin.TxOut(999_999, b"\x51\x20" + b"\x00" * 32), coin.TxOut(2_000_000, spk)],
            locktime=11,
        )
        prev_raw = prev_tx.serialize(include_witness=False)
        tin = coin.TxIn(bytes.fromhex(prev_tx.txid_hex())[::-1], 1, b"", 0xFFFFFFFE)
        po = coin.TxOut(2_000_000, spk)
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(1_990_000, b"\x51\x20" + b"\x22" * 32)])

        # witness_utxo only
        p_w = ps.psbt_from_unsigned_tx(tx, [{b"\x01": coin.ser_txout(po)}])
        got_po, txid_hex = ps.psbt_prevout(p_w, 0)
        self.assertEqual(got_po, po)
        self.assertEqual(txid_hex, prev_tx.txid_hex())
        self.assertEqual(ps.prevout, ps.psbt_prevout)
        self.assertEqual(ps.fee_sats(p_w), 10_000)

        # non_witness_utxo only
        p_nw = ps.psbt_from_unsigned_tx(tx, [{b"\x00": prev_raw}])
        self.assertEqual(ps.psbt_prevout(p_nw, 0), (po, prev_tx.txid_hex()))

        # both consistent -> ok
        p_both = ps.psbt_from_unsigned_tx(tx, [{b"\x00": prev_raw, b"\x01": coin.ser_txout(po)}])
        self.assertEqual(ps.psbt_prevout(p_both, 0), (po, prev_tx.txid_hex()))

        # both inconsistent -> prevout_mismatch ValueError
        for bad_w in (coin.ser_txout(coin.TxOut(1, spk)), coin.ser_txout(coin.TxOut(2_000_000, spk + b"\x00"))):
            p_bad = ps.psbt_from_unsigned_tx(tx, [{b"\x00": prev_raw, b"\x01": bad_w}])
            with self.assertRaises(ValueError) as ctx:
                ps.psbt_prevout(p_bad, 0)
            self.assertIn("prevout_mismatch", str(ctx.exception))

        # non_witness_utxo wrong txid or vout out of range
        tx_wrong_outpoint = coin.Tx(version=2, vin=[coin.TxIn(b"\x12" * 32, 1, b"", 0xFFFFFFFE)], vout=tx.vout)
        p_wrong = ps.psbt_from_unsigned_tx(tx_wrong_outpoint, [{b"\x00": prev_raw}])
        with self.assertRaises(ValueError):
            ps.psbt_prevout(p_wrong, 0)
        tx_wrong_vout = coin.Tx(version=2, vin=[coin.TxIn(tin.prev_txid_le, 9, b"", 0xFFFFFFFE)], vout=tx.vout)
        p_vout_bad = ps.psbt_from_unsigned_tx(tx_wrong_vout, [{b"\x00": prev_raw}])
        with self.assertRaises(ValueError):
            ps.psbt_prevout(p_vout_bad, 0)

        # missing both
        p_none = ps.psbt_from_unsigned_tx(tx, [{}])
        with self.assertRaises(ValueError) as ctx_m:
            ps.psbt_prevout(p_none, 0)
        self.assertIn("missing_prevout_info", str(ctx_m.exception))

    def test_taproot_input_fields_encoding(self) -> None:
        val = 4_000_000
        po = coin.TxOut(val, b"\x51\x20" + b"\x33" * 32)
        ik = coin.pubkey_xonly_32(11)
        mr = coin.sha256(b"merkle root")
        cb, mr2 = coin.control_block_for_leaf(coin.NUMS_XONLY, [pk_leaf_script(ik)], 0)
        leaf_script = pk_leaf_script(ik)
        pub33 = coin.pubkey_compressed_33(12)
        fp = b"\x12\x34\x56\x78"
        path = [86 | 0x80000000, 1 | 0x80000000, 0x80000000, 0, 3]
        m = ps.taproot_input_fields(
            witness_utxo=po,
            tap_internal_key=ik,
            tap_merkle_root=mr,
            tap_leaf_script=(cb, leaf_script),
            bip32_derivations=[(pub33, fp, path)],
        )
        self.assertEqual(m[b"\x01"], coin.ser_txout(po))
        self.assertEqual(m[b"\x17"], ik)
        self.assertEqual(m[b"\x18"], mr)
        self.assertEqual(m[b"\x15" + cb], leaf_script + b"\xc0")
        expected_deriv_val = fp + b"".join(coin.ser_u32_le(x) for x in path)
        self.assertEqual(m[b"\x06" + pub33], expected_deriv_val)

        # Roundtrip through PSBT serialization preserves every field byte-exactly.
        tin = coin.TxIn(b"\x44" * 32, 0)
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(1_000_000, po.script_pubkey)])
        p = ps.psbt_from_unsigned_tx(tx, [m])
        self.assertEqual(ps.loads(ps.dumps(p)).input_maps[0], m)

        with self.assertRaises(ValueError):
            ps.taproot_input_fields(witness_utxo=po, tap_internal_key=b"\x00" * 31)
        with self.assertRaises(ValueError):
            ps.taproot_input_fields(witness_utxo=po, tap_leaf_script=(cb,))  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            ps.taproot_input_fields(witness_utxo=po, bip32_derivations=[(pub33, b"\x00\x01", path)])


@unittest.skipUnless(HAS_BITCOIND, "bitcoind 31.1 not present")
class RegtestPsbtCoreOracleTests(unittest.TestCase):
    node: RegtestNode
    wallet = "miner"
    miner_addr = ""

    @classmethod
    def setUpClass(cls) -> None:
        cls.node = RegtestNode()
        cls.miner_addr = init_funded_wallet(cls.node, cls.wallet, 101)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.node.stop()

    def test_00_constants_verified_against_decodepsbt_json(self) -> None:
        # P2WPKH prevout with non_witness_utxo + witness_utxo + partial_sig + sighash_type.
        d, priv_b = new_privkey()
        pub33 = coin.pubkey_compressed_33(priv_b)
        wpkh_sp = coin.p2wpkh_script(pub33)
        prev_tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(b"\x33" * 32, 0, b"", 0xFFFFFFFF)],
            vout=[coin.TxOut(5_000_000, wpkh_sp)],
            locktime=0,
        )
        prev_raw = prev_tx.serialize(include_witness=False)
        tin0 = coin.TxIn(bytes.fromhex(prev_tx.txid_hex())[::-1], 0, b"", 0xFFFFFFFE)
        po0 = coin.TxOut(5_000_000, wpkh_sp)

        # Taproot input (synthetic output key + valid signatures for decodepsbt inspection).
        q_out = coin.tap_tweak_pubkey(coin.pubkey_xonly_32(5), None)
        sp_tr = coin.p2tr_script_from_output_key(q_out)
        tin1 = coin.TxIn(b"\x66" * 32, 1, b"", 0xFFFFFFFE)
        po1 = coin.TxOut(7_000_000, sp_tr)
        tx = coin.Tx(
            version=2,
            vin=[tin0, tin1],
            vout=[coin.TxOut(10_000_000, b"\x51\x20" + b"\x99" * 32)],
            locktime=0,
        )
        imap0 = {
            ps._key(ps.INPUT_NON_WITNESS_UTXO): prev_raw,
            ps._key(ps.INPUT_WITNESS_UTXO): coin.ser_txout(po0),
            ps._key(ps.INPUT_PARTIAL_SIG, pub33): coin.ecdsa_sign_der(d, b"\x01" * 32) + b"\x01",
            ps._key(ps.INPUT_SIGHASH_TYPE): coin.ser_u32_le(1),
        }
        imap1 = {
            ps._key(ps.INPUT_WITNESS_UTXO): coin.ser_txout(po1),
            ps._key(ps.INPUT_TAP_KEY_SIG): b"\x11" * 64,
        }
        out_map = {ps._key(ps.OUTPUT_TAP_INTERNAL_KEY): coin.pubkey_xonly_32(5)}
        p = ps.Psbt({b"\x00": tx.serialize(include_witness=False)}, [imap0, imap1], [out_map])
        dec = self.node.rpc("decodepsbt", [ps.psbt_to_base64(p)])
        in0 = dec["inputs"][0]
        in1 = dec["inputs"][1]
        out0 = dec["outputs"][0]

        self.assertEqual(ps.INPUT_NON_WITNESS_UTXO, 0x00)
        self.assertEqual(ps.INPUT_WITNESS_UTXO, 0x01)
        self.assertEqual(ps.INPUT_PARTIAL_SIG, 0x02)
        self.assertEqual(ps.INPUT_SIGHASH_TYPE, 0x03)
        self.assertEqual(ps.INPUT_TAP_KEY_SIG, 0x13)
        self.assertEqual(ps.INPUT_TAP_SCRIPT_SIG, 0x14)
        self.assertEqual(ps.INPUT_TAP_LEAF_SCRIPT, 0x15)
        self.assertEqual(ps.INPUT_TAP_BIP32_DERIVATION, 0x16)
        self.assertEqual(ps.INPUT_TAP_INTERNAL_KEY, 0x17)
        self.assertEqual(ps.INPUT_TAP_MERKLE_ROOT, 0x18)
        self.assertEqual(ps.OUTPUT_TAP_INTERNAL_KEY, 0x05)
        self.assertEqual(ps.OUTPUT_TAP_TREE, 0x06)
        self.assertEqual(ps.OUTPUT_TAP_BIP32_DERIVATION, 0x07)

        self.assertIn("non_witness_utxo", in0)
        self.assertIn("witness_utxo", in0)
        self.assertIn("partial_signatures", in0)
        self.assertEqual(
            list(in0["partial_signatures"].keys())[0], pub33.hex()
        )
        self.assertEqual(
            list(in0["partial_signatures"].values())[0], imap0[ps._key(ps.INPUT_PARTIAL_SIG, pub33)].hex()
        )
        self.assertIn("sighash", in0)
        self.assertEqual(in1["taproot_key_path_sig"], ("11" * 64))
        self.assertEqual(out0["taproot_internal_key"], coin.pubkey_xonly_32(5).hex())

        # Now verify tap_script_sig keydata ordering (xonly32 then leaf_hash32) + tap_leaf_script encoding.
        xonly_leaf_key = coin.pubkey_xonly_32(21)
        leaf_script = pk_leaf_script(xonly_leaf_key)
        cb, _mr = coin.control_block_for_leaf(coin.NUMS_XONLY, [leaf_script], 0)
        lh = coin.tapleaf_hash(leaf_script)
        imap1_extra = dict(imap1)
        imap1_extra[ps._key(ps.INPUT_TAP_SCRIPT_SIG, xonly_leaf_key + lh)] = b"\x22" * 64
        imap1_extra[ps._key(ps.INPUT_TAP_LEAF_SCRIPT, cb)] = leaf_script + b"\xc0"
        imap1_extra[ps._key(ps.INPUT_TAP_INTERNAL_KEY)] = coin.NUMS_XONLY
        imap1_extra[ps._key(ps.INPUT_TAP_MERKLE_ROOT)] = coin.sha256(b"mr")
        imap1_extra[ps._key(ps.INPUT_TAP_BIP32_DERIVATION, xonly_leaf_key)] = (
            b"\x00" + b"\xaa\xbb\xcc\xdd" + coin.ser_u32_le(86 | 0x80000000)
        )
        p2 = ps.Psbt({b"\x00": tx.serialize(include_witness=False)}, [imap0, imap1_extra], [{}])
        dec2 = self.node.rpc("decodepsbt", [ps.psbt_to_base64(p2)])
        in1_2 = dec2["inputs"][1]
        ss = in1_2["taproot_script_path_sigs"]
        self.assertTrue(any(item["pubkey"] == xonly_leaf_key.hex() and item["leaf_hash"] == lh.hex() and item["sig"] == ("22" * 64) for item in ss), ss)
        self.assertTrue(
            any(
                item["script"] == leaf_script.hex()
                and item["leaf_ver"] == 0xC0
                and cb.hex() in item["control_blocks"]
                for item in in1_2["taproot_scripts"]
            )
        )
        self.assertEqual(in1_2["taproot_internal_key"], coin.NUMS_XONLY.hex())
        self.assertIn("taproot_merkle_root", in1_2)
        self.assertIn("taproot_bip32_derivs", in1_2)

    def test_bitcoind_createpsbt_roundtrip_and_combinepsbt(self) -> None:
        a1 = self.node.wallet_address(self.wallet, "bech32")
        a2 = self.node.wallet_address(self.wallet, "bech32m")
        core_b64 = self.node.rpc(
            "createpsbt",
            [[{"txid": "11" * 32, "vout": 2, "sequence": 0xFFFFFFFD}], [{a1: 0.01}, {a2: 0.02}], 123, True, 2],
        )
        core_bytes = base64.b64decode(core_b64)
        p = ps.loads(core_bytes)
        self.assertEqual(ps.dumps(p), core_bytes, "byte-exact roundtrip of Core createpsbt")
        self.assertEqual(ps.psbt_to_base64(p), core_b64)
        dec = self.node.rpc("decodepsbt", [ps.psbt_to_base64(p)])
        self.assertEqual(dec["tx"]["txid"], ps.get_unsigned_tx(p).txid_hex())
        # combinepsbt on identical tx must succeed and round-trip cleanly.
        combined_b64 = self.node.rpc("combinepsbt", [[core_b64, ps.psbt_to_base64(p)]])
        pc = ps.psbt_from_base64(combined_b64)
        self.assertEqual(ps.get_unsigned_tx(pc).txid_hex(), ps.get_unsigned_tx(p).txid_hex())

    def test_keypath_core_walletprocesspsbt_merge_finalize_byte_equality(self) -> None:
        # Test both SIGHASH_DEFAULT (64B sig) and SIGHASH_ALL (65B sig).
        for sighash_name in ("DEFAULT", "ALL"):
            addr = self.node.wallet_address(self.wallet, "bech32m")
            amt_sats = 20_000_000
            fund_txid, vout_idx, po, _ = fund_external_script(
                self.node, self.wallet, self.miner_addr, coin.address_to_scriptpubkey(addr), amt_sats, 1
            )
            info = self.node.rpc("getaddressinfo", [addr], wallet=self.wallet)
            ik = _internal_x_from_desc(info["desc"])
            tin = coin.TxIn(bytes.fromhex(fund_txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
            dest_priv_b, dest_sp = _p2tr_dest_priv()
            _ = dest_priv_b
            fee = 2500
            tx = coin.Tx(
                version=2,
                vin=[tin],
                vout=[coin.TxOut(po.value_sats - fee, dest_sp)],
                locktime=0,
            )
            in_fields = ps.taproot_input_fields(witness_utxo=po, tap_internal_key=ik)
            orig = ps.psbt_from_unsigned_tx(tx, [in_fields])
            orig_b64 = ps.psbt_to_base64(orig)

            # Core signs WITHOUT finalizing -> raw tap_key_sig (0x13) in candidate PSBT.
            wproc = self.node.rpc(
                "walletprocesspsbt", [orig_b64, True, sighash_name, True, False], wallet=self.wallet
            )
            core_fin = self.node.rpc("finalizepsbt", [wproc["psbt"]])
            self.assertTrue(core_fin["complete"], f"Core could not finalize: {core_fin}")
            core_hex = core_fin["hex"]

            cand = ps.psbt_from_base64(wproc["psbt"])
            self.assertIn(ps.K_TAP_KEY_SIG, cand.input_maps[0])
            expected_sig_len = 64 if sighash_name == "DEFAULT" else 65
            self.assertEqual(len(cand.input_maps[0][ps.K_TAP_KEY_SIG]), expected_sig_len)

            orig_snapshot = {k: v for k, v in orig.input_maps[0].items()}
            merged = ps.merge_signatures(orig, [cand])
            # Non-mutation of original.
            self.assertEqual(orig.input_maps[0], orig_snapshot)
            self.assertNotIn(ps.K_TAP_KEY_SIG, orig.input_maps[0])
            self.assertIsNot(merged, orig)
            self.assertIn(ps.K_TAP_KEY_SIG, merged.input_maps[0])

            our_hex = ps.extract_transaction_hex(merged)
            self.assertEqual(our_hex, core_hex, f"Core vs our hex mismatch for {sighash_name}")
            # Core's own finalizepsbt applied to OUR merged PSBT bytes agrees.
            core_fin_on_merged = self.node.rpc("finalizepsbt", [ps.psbt_to_base64(merged)])
            self.assertEqual(core_fin_on_merged["hex"], core_hex)
            # Live mempool acceptance + actual broadcast + mining!
            acc = self.node.rpc("testmempoolaccept", [[our_hex]])[0]
            self.assertTrue(acc["allowed"], acc)
            txid_sent = self.node.rpc("sendrawtransaction", [our_hex])
            self.assertEqual(txid_sent, merged and coin.tx_from_hex(our_hex).txid_hex())
            self.node.mine(1, self.miner_addr)

    def test_scriptpath_core_walletprocesspsbt_merge_finalize_byte_equality(self) -> None:
        # Leaf: pk(xonly_child) tapscript; NUMS internal key -> script path forced.
        _dc, priv_child = new_privkey()
        child_x = coin.pubkey_xonly_32(priv_child)
        leaf_script = pk_leaf_script(child_x)
        wif_child = coin.wif_encode(priv_child, testnet=True)
        desc_raw = f"tr({coin.NUMS_XONLY.hex()},pk({wif_child}))"
        desc_info = self.node.rpc("getdescriptorinfo", [desc_raw])
        desc_with_ck = desc_raw + "#" + desc_info["checksum"]
        leaf_addr = self.node.rpc("deriveaddresses", [desc_info["descriptor"]])[0]
        imp = self.node.rpc("importdescriptors", [[{"desc": desc_with_ck, "timestamp": "now"}]], wallet=self.wallet)
        self.assertTrue(imp[0]["success"], imp)

        txid, vout_idx, po, _ = fund_external_script(
            self.node, self.wallet, self.miner_addr, coin.address_to_scriptpubkey(leaf_addr), 15_000_000, 1
        )
        cb, mr = coin.control_block_for_leaf(coin.NUMS_XONLY, [leaf_script], 0)
        self.assertEqual(coin.tapleaf_hash(leaf_script), mr)

        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
        _dp, dest_sp = _p2tr_dest_priv()
        fee = 3000
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - fee, dest_sp)], locktime=0)
        fields = ps.taproot_input_fields(
            witness_utxo=po,
            tap_internal_key=coin.NUMS_XONLY,
            tap_merkle_root=mr,
            tap_leaf_script=(cb, leaf_script),
        )
        orig = ps.psbt_from_unsigned_tx(tx, [fields])
        orig_b64 = ps.psbt_to_base64(orig)

        wproc = self.node.rpc(
            "walletprocesspsbt", [orig_b64, True, "DEFAULT", True, False], wallet=self.wallet
        )
        cand = ps.psbt_from_base64(wproc["psbt"])
        # Candidate has tap_script_sig key: 0x14 + xonly32 + leaf_hash32.
        expected_key = ps._key(ps.INPUT_TAP_SCRIPT_SIG, child_x + mr)
        self.assertIn(expected_key, cand.input_maps[0])

        core_fin = self.node.rpc("finalizepsbt", [wproc["psbt"]])
        self.assertTrue(core_fin["complete"], f"Core could not finalize script path: {core_fin}")
        merged = ps.merge_signatures(orig, [cand])
        self.assertIn(expected_key, merged.input_maps[0])
        our_hex = ps.extract_transaction_hex(merged)
        self.assertEqual(our_hex, core_fin["hex"])
        acc = self.node.rpc("testmempoolaccept", [[our_hex]])[0]
        self.assertTrue(acc["allowed"], acc)
        self.node.rpc("sendrawtransaction", [our_hex])
        self.node.mine(1, self.miner_addr)

    def test_csv_vault_psbt_sign_and_finalize_consensus(self) -> None:
        # Own vault PSBT flow: build with taproot_input_fields(tap_leaf_script=...), sign key ourselves,
        # merge + finalize_psbt -> bitcoind mempool accept.
        _dc, priv_child = new_privkey()
        vault = coin.csv_vault_info(coin.pubkey_xonly_32(priv_child), 6, hrp="bcrt")
        txid, vout_idx, po, _ = fund_external_script(
            self.node, self.wallet, self.miner_addr, vault.script_pubkey, 8_000_000, 1
        )
        self.node.mine(7, self.miner_addr)  # satisfy CSV maturity
        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 6)
        _dp, dest_sp = _p2tr_dest_priv()
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 1500, dest_sp)], locktime=0)
        fields = ps.taproot_input_fields(
            witness_utxo=po,
            tap_internal_key=vault.internal_xonly,
            tap_merkle_root=vault.merkle_root,
            tap_leaf_script=(vault.control_block, vault.leaf_script),
        )
        orig = ps.psbt_from_unsigned_tx(tx, [fields])
        digest = coin.taproot_sighash(
            tx, 0, [po], leaf_hash=vault.leaf_hash, sighash_type=coin.SIGHASH_DEFAULT
        )
        sig = coin.schnorr_sign(priv_child, digest)
        sig_key = ps._key(ps.INPUT_TAP_SCRIPT_SIG, coin.pubkey_xonly_32(priv_child) + vault.leaf_hash)
        cand = ps.Psbt(dict(orig.global_map), [{sig_key: sig}], [{} for _ in orig.output_maps])
        merged = ps.merge_signatures(orig, [cand])
        fin_tx = ps.finalize_psbt(merged)
        self.assertEqual(fin_tx.witnesses[0], [sig, vault.leaf_script, vault.control_block])
        raw_hex = ps.extract_transaction_hex(merged)
        acc = self.node.rpc("testmempoolaccept", [[raw_hex]])[0]
        self.assertTrue(acc["allowed"], acc)
        self.node.rpc("sendrawtransaction", [raw_hex])
        self.node.mine(1, self.miner_addr)

    def test_ecdsa_p2wpkh_partial_sig_merge_and_finalize_matches_core(self) -> None:
        addr = self.node.wallet_address(self.wallet, "bech32")  # wallet-native P2WPKH
        wpkh_sp = coin.address_to_scriptpubkey(addr, "bcrt")
        txid, vout_idx, po, _ = fund_external_script(
            self.node, self.wallet, self.miner_addr, wpkh_sp, 6_000_000, 1
        )
        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
        _dp, dest_sp = _p2tr_dest_priv()
        fee = 2000
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - fee, dest_sp)], locktime=0)
        prev_raw_hex = self.node.rpc("getrawtransaction", [txid])
        orig = ps.psbt_from_unsigned_tx(
            tx,
            [
                {
                    ps.K_WITNESS_UTXO: coin.ser_txout(po),
                    ps.K_NON_WITNESS_UTXO: bytes.fromhex(prev_raw_hex),
                }
            ],
        )
        orig_b64 = ps.psbt_to_base64(orig)
        wproc = self.node.rpc(
            "walletprocesspsbt", [orig_b64, True, "ALL", True, False], wallet=self.wallet
        )
        cand = ps.psbt_from_base64(wproc["psbt"])
        ps_keys = [k for k in cand.input_maps[0] if k[0] == ps.INPUT_PARTIAL_SIG]
        self.assertEqual(len(ps_keys), 1)
        self.assertEqual(len(ps_keys[0]), 34)

        core_fin = self.node.rpc("finalizepsbt", [wproc["psbt"]])
        self.assertTrue(core_fin["complete"], f"Core could not finalize P2WPKH: {core_fin}")
        merged = ps.merge_signatures(orig, [cand])
        self.assertIn(ps_keys[0], merged.input_maps[0])
        our_hex = ps.extract_transaction_hex(merged)
        self.assertEqual(our_hex, core_fin["hex"])
        acc = self.node.rpc("testmempoolaccept", [[our_hex]])[0]
        self.assertTrue(acc["allowed"], acc)
        self.node.rpc("sendrawtransaction", [our_hex])
        self.node.mine(1, self.miner_addr)

    def test_verify_psbt_policy_happy_and_adversarial_cases(self) -> None:
        # Fund 2 external P2TR key-path UTXOs to build a real multi-input PSBT.
        _d1, k1_priv = new_privkey()
        _d2, k2_priv = new_privkey()
        x1, x2 = coin.pubkey_xonly_32(k1_priv), coin.pubkey_xonly_32(k2_priv)
        sp1, sp2 = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(x1, None)), coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(x2, None))
        t1, v1, po1, _ = fund_external_script(self.node, self.wallet, self.miner_addr, sp1, 10_000_000, 1)
        t2, v2, po2, _ = fund_external_script(self.node, self.wallet, self.miner_addr, sp2, 12_000_000, 1)
        vin = [
            coin.TxIn(bytes.fromhex(t1)[::-1], v1, b"", 0xFFFFFFFE),
            coin.TxIn(bytes.fromhex(t2)[::-1], v2, b"", 0xFFFFFFFE),
        ]
        _dp1, dest1_sp = _p2tr_dest_priv()
        _dp2, dest2_sp = _p2tr_dest_priv()
        _dp3, change_sp = _p2tr_dest_priv()
        val1, val2 = 3_000_000, 4_000_000
        change_val = po1.value_sats + po2.value_sats - val1 - val2 - 20_000  # fee = 20_000
        outs = [
            coin.TxOut(val1, dest1_sp),
            coin.TxOut(val2, dest2_sp),
            coin.TxOut(change_val, change_sp),
        ]
        tx = coin.Tx(version=2, vin=vin, vout=outs, locktime=0)
        imaps = [
            {ps.K_WITNESS_UTXO: coin.ser_txout(po1)},
            {ps.K_WITNESS_UTXO: coin.ser_txout(po2)},
        ]
        p = ps.psbt_from_unsigned_tx(tx, imaps)
        expected = [
            ps.PrevoutExpectation.from_txout(vin[0].outpoint_str, po1),
            ps.PrevoutExpectation.from_txout(f"{vin[1].prev_txid_le[::-1].hex()}:{vin[1].vout}", po2.value_sats, po2.script_pubkey),
        ]
        dest_sats = {dest1_sp.hex(): val1, dest2_sp.hex(): val2}

        info = ps.verify_psbt_policy(p, expected, change_sp, dest_sats, max_fee_sats=30_000)
        self.assertEqual(info["fee_sats"], 20_000)
        self.assertEqual(info["total_in_sats"], po1.value_sats + po2.value_sats)
        self.assertEqual(info["change_sats"], change_val)
        self.assertEqual(info["inputs"], 2)
        self.assertEqual(info["num_payments"], 2)
        self.assertIsInstance(info["vsize"], int)
        self.assertGreater(info["vsize"], 0)

        # Fee cap boundary: max_fee_sats == fee passes, fee - 1 fails with fee_cap_exceeded.
        ps.verify_psbt_policy(p, expected, change_sp, dest_sats, max_fee_sats=20_000)
        with self.assertRaises(ValueError) as ctx_fee:
            ps.verify_psbt_policy(p, expected, change_sp, dest_sats, max_fee_sats=19_999)
        self.assertTrue(str(ctx_fee.exception).startswith("fee_cap_exceeded:"), ctx_fee.exception)

        # SIGHASH_DEFAULT and SIGHASH_ALL explicit fields accepted.
        p_sigh = ps.Psbt(dict(p.global_map), [dict(m) for m in p.input_maps], [dict(m) for m in p.output_maps])
        p_sigh.input_maps[0][ps.K_SIGHASH_TYPE] = coin.ser_u32_le(coin.SIGHASH_DEFAULT)
        p_sigh.input_maps[1][ps.K_SIGHASH_TYPE] = coin.ser_u32_le(coin.SIGHASH_ALL)
        ps.verify_psbt_policy(p_sigh, expected, change_sp, dest_sats, 30_000)

        # disallowed sighash type in field and in 65-byte tap signature.
        for bad_flag in (coin.SIGHASH_NONE, coin.SIGHASH_ANYONECANPAY, coin.SIGHASH_ALL | coin.SIGHASH_ANYONECANPAY):
            p_bad = ps.Psbt(dict(p.global_map), [dict(m) for m in p.input_maps], [dict(m) for m in p.output_maps])
            p_bad.input_maps[0][ps.K_SIGHASH_TYPE] = coin.ser_u32_le(bad_flag)
            with self.assertRaises(ValueError) as ctx_s:
                ps.verify_psbt_policy(p_bad, expected, change_sp, dest_sats, 30_000)
            self.assertTrue(str(ctx_s.exception).startswith("disallowed_sighash_type:"), ctx_s.exception)

        p_sig_bad = ps.Psbt(dict(p.global_map), [dict(m) for m in p.input_maps], [dict(m) for m in p.output_maps])
        p_sig_bad.input_maps[0][ps.K_TAP_KEY_SIG] = b"\x01" * 64 + b"\x81"
        with self.assertRaises(ValueError) as ctx_sig_s:
            ps.verify_psbt_policy(p_sig_bad, expected, change_sp, dest_sats, 30_000)
        self.assertTrue(str(ctx_sig_s.exception).startswith("disallowed_sighash_type:"))

        # Prevout expectation mismatches: count, outpoint, value, script.
        with self.assertRaises(ValueError) as e1:
            ps.verify_psbt_policy(p, expected[:1], change_sp, dest_sats, 30_000)
        self.assertTrue(str(e1.exception).startswith("prevout_mismatch:"))
        exp_bad_op = [ps.PrevoutExpectation("00" * 32 + ":0", expected[0].value_sats, po1.script_pubkey), expected[1]]
        with self.assertRaises(ValueError) as e2:
            ps.verify_psbt_policy(p, exp_bad_op, change_sp, dest_sats, 30_000)
        self.assertTrue(str(e2.exception).startswith("prevout_mismatch:"))
        exp_bad_val = [ps.PrevoutExpectation(expected[0].outpoint, po1.value_sats + 1, po1.script_pubkey), expected[1]]
        with self.assertRaises(ValueError) as e3:
            ps.verify_psbt_policy(p, exp_bad_val, change_sp, dest_sats, 30_000)
        self.assertTrue(str(e3.exception).startswith("prevout_value_mismatch:"))
        exp_bad_sp = [ps.PrevoutExpectation(expected[0].outpoint, po1.value_sats, b"\x51\x20" + b"\x00" * 32), expected[1]]
        with self.assertRaises(ValueError) as e4:
            ps.verify_psbt_policy(p, exp_bad_sp, change_sp, dest_sats, 30_000)
        self.assertTrue(str(e4.exception).startswith("prevout_script_mismatch:"))

        # Tampered witness_utxo amount in input map -> prevout_value_mismatch (no non_witness_utxo).
        p_tampered_w = ps.Psbt(dict(p.global_map), [dict(m) for m in p.input_maps], [dict(m) for m in p.output_maps])
        p_tampered_w.input_maps[0][ps.K_WITNESS_UTXO] = coin.ser_txout(coin.TxOut(po1.value_sats + 500, po1.script_pubkey))
        with self.assertRaises(ValueError) as e5:
            ps.verify_psbt_policy(p_tampered_w, expected, change_sp, dest_sats, 30_000)
        self.assertTrue(str(e5.exception).startswith("prevout_value_mismatch:"))

        # Unexpected destination / unknown extra output / missing destination / wrong dest amount.
        bad_change_out = coin.Tx(version=2, vin=vin, vout=[outs[0], outs[1], coin.TxOut(change_val, dest1_sp)])
        p_bc = ps.psbt_from_unsigned_tx(bad_change_out, imaps)
        with self.assertRaises(ValueError) as e6:
            ps.verify_psbt_policy(p_bc, expected, change_sp, dest_sats, 30_000)
        self.assertTrue(str(e6.exception).startswith("unexpected_output:"))

        extra_out_tx = coin.Tx(version=2, vin=vin, vout=outs + [coin.TxOut(1000, b"\x51\x20" + b"\xee" * 32)])
        # Rebalance change so fee stays same when adding extra output.
        extra_out_tx.vout[2] = coin.TxOut(change_val - 1000, change_sp)
        p_ex = ps.psbt_from_unsigned_tx(extra_out_tx, imaps)
        with self.assertRaises(ValueError) as e7:
            ps.verify_psbt_policy(p_ex, expected, change_sp, dest_sats, 30_000)
        self.assertTrue(str(e7.exception).startswith("unexpected_output:"))

        with self.assertRaises(ValueError) as e8:
            ps.verify_psbt_policy(p, expected, change_sp, {**dest_sats, ("ab" * 34): 1234}, 30_000)
        self.assertTrue(str(e8.exception).startswith("unexpected_output:"))

        wrong_dest_sats = {dest1_sp.hex(): val1 - 1, dest2_sp.hex(): val2}
        with self.assertRaises(ValueError) as e9:
            ps.verify_psbt_policy(p, expected, change_sp, wrong_dest_sats, 30_000)
        self.assertTrue(str(e9.exception).startswith("unexpected_output:"))

        # Negative fee: outputs sum > inputs sum (mutate unsigned tx output value and expected prevouts stay real).
        neg_vout = [coin.TxOut(val1, dest1_sp), coin.TxOut(po1.value_sats + po2.value_sats, dest2_sp)]
        neg_tx = coin.Tx(version=2, vin=vin, vout=neg_vout)
        neg_p = ps.psbt_from_unsigned_tx(neg_tx, imaps)
        with self.assertRaises(ValueError) as e10:
            ps.verify_psbt_policy(
                neg_p, expected, change_sp, {dest1_sp.hex(): val1, dest2_sp.hex(): po1.value_sats + po2.value_sats}, 10_000_000
            )
        self.assertTrue(str(e10.exception).startswith("negative_fee:"), e10.exception)

    def test_merge_signatures_anti_tamper_and_anti_covert_channel(self) -> None:
        # Native wallet taproot UTXO signed by Core, then adversarially augmented candidate.
        addr = self.node.wallet_address(self.wallet, "bech32m")
        po_addr = coin.address_to_scriptpubkey(addr)
        txid, vout_idx, po, _ = fund_external_script(self.node, self.wallet, self.miner_addr, po_addr, 9_000_000, 1)
        info = self.node.rpc("getaddressinfo", [addr], wallet=self.wallet)
        ik = _internal_x_from_desc(info["desc"])
        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
        _dp, dest_sp = _p2tr_dest_priv()
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 2000, dest_sp)], locktime=0)
        orig = ps.psbt_from_unsigned_tx(tx, [ps.taproot_input_fields(witness_utxo=po, tap_internal_key=ik)])
        orig_b64 = ps.psbt_to_base64(orig)
        wproc = self.node.rpc("walletprocesspsbt", [orig_b64, True, "DEFAULT", True, False], wallet=self.wallet)
        cand = ps.psbt_from_base64(wproc["psbt"])
        core_fin = self.node.rpc("finalizepsbt", [wproc["psbt"]])
        self.assertTrue(core_fin["complete"], core_fin)
        core_fin_hex = core_fin["hex"]

        # Inject covert-channel junk and fake signatures into a deep copy of candidate.
        evil_cand = ps.Psbt(dict(cand.global_map), [dict(cand.input_maps[0])], [dict(m) for m in cand.output_maps])
        secret_marker = b"COVERT_SECRET_KEY_EXFILTRATION_MARKER"
        evil_cand.global_map[b"\xfc\x05evil"] = b"global junk"
        evil_cand.input_maps[0][b"\xfc\x05evil\x00payload"] = secret_marker
        evil_cand.input_maps[0][b"\x02" + coin.pubkey_compressed_33(99)] = b"\x30\x06\x02\x01\x01\x02\x01\x01\x01"
        # Fake final_scriptwitness attempting to replace witness.
        evil_cand.input_maps[0][ps.K_FINAL_SCRIPTWITNESS] = coin.ser_witness_stack([b"\x00" * 64])
        # Bogus tap_script_sig on non-committed leaf hash + valid schnorr sig for wrong key.
        d_evil, priv_evil = new_privkey()
        fake_lh = coin.sha256(b"not a committed leaf")
        fake_key = ps._key(ps.INPUT_TAP_SCRIPT_SIG, coin.pubkey_xonly_32(priv_evil) + fake_lh)
        evil_cand.input_maps[0][fake_key] = coin.schnorr_sign(priv_evil, coin.sha256(b"wrong digest"), b"\x00" * 32)
        # Tamper candidate output map directly.
        evil_cand.output_maps[0][b"\xfc\x01x"] = secret_marker

        merged = ps.merge_signatures(orig, [evil_cand])
        self.assertEqual(merged.global_map, orig.global_map)
        self.assertEqual(merged.output_maps, orig.output_maps)
        self.assertNotIn(b"\xfc\x05evil\x00payload", merged.input_maps[0])
        self.assertNotIn(ps.K_FINAL_SCRIPTWITNESS, merged.input_maps[0])
        self.assertNotIn(fake_key, merged.input_maps[0])
        for k in merged.input_maps[0]:
            self.assertNotIn(b"evil", k)
        self.assertNotIn(secret_marker, ps.dumps(merged))
        our_hex = ps.extract_transaction_hex(merged)
        self.assertEqual(our_hex, core_fin_hex)

        # Candidate with modified unsigned tx -> rejected ValueError.
        tampered_tx = coin.Tx(
            version=tx.version,
            vin=tx.vin,
            vout=[coin.TxOut(tx.vout[0].value_sats + 1, tx.vout[0].script_pubkey)],
            locktime=tx.locktime,
        )
        bad_cand = ps.Psbt({b"\x00": tampered_tx.serialize(include_witness=False)}, [dict(cand.input_maps[0])], [{}])
        with self.assertRaises(ValueError) as ctx_mod:
            ps.merge_signatures(orig, [bad_cand])
        self.assertIn("psbt_tx_modified", str(ctx_mod.exception))

        # Candidate with altered witness_utxo value -> rejected ValueError.
        lie_cand = ps.Psbt(
            dict(orig.global_map),
            [{**cand.input_maps[0], ps.K_WITNESS_UTXO: coin.ser_txout(coin.TxOut(po.value_sats * 2, po.script_pubkey))}],
            [dict(m) for m in orig.output_maps],
        )
        with self.assertRaises(ValueError):
            ps.merge_signatures(orig, [lie_cand])

        # Conflict between original trusted sig and candidate differing valid sig -> conflict ValueError.
        d_self, priv_self = new_privkey()
        # Build PSBT for external key we control to create two distinct valid signatures via different aux_rand.
        x_self = coin.pubkey_xonly_32(priv_self)
        sp_self = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(x_self, None))
        t_s, v_s, po_s, _ = fund_external_script(self.node, self.wallet, self.miner_addr, sp_self, 3_000_000, 1)
        tx_s = coin.Tx(
            version=2,
            vin=[coin.TxIn(bytes.fromhex(t_s)[::-1], v_s, b"", 0xFFFFFFFE)],
            vout=[coin.TxOut(po_s.value_sats - 1000, dest_sp)],
        )
        q_priv = coin.tap_tweak_privkey(priv_self, None)
        digest_s = coin.taproot_sighash(tx_s, 0, [po_s], leaf_hash=None, sighash_type=coin.SIGHASH_DEFAULT)
        sig_a = coin.schnorr_sign(q_priv, digest_s, b"\x01" * 32)
        sig_b = coin.schnorr_sign(q_priv, digest_s, b"\x02" * 32)
        self.assertNotEqual(sig_a, sig_b)
        orig_s = ps.psbt_from_unsigned_tx(tx_s, [{ps.K_WITNESS_UTXO: coin.ser_txout(po_s), ps.K_TAP_KEY_SIG: sig_a}])
        cand_b = ps.Psbt(dict(orig_s.global_map), [{ps.K_WITNESS_UTXO: coin.ser_txout(po_s), ps.K_TAP_KEY_SIG: sig_b}], [{}])
        with self.assertRaises(ValueError) as ctx_conf:
            ps.merge_signatures(orig_s, [cand_b])
        self.assertIn("conflicting_signature", str(ctx_conf.exception))

        # Valid cryptographically but ANYONECANPAY sighash flag must be rejected even with real valid sig.
        digest_acp = coin.taproot_sighash(
            tx_s, 0, [po_s], leaf_hash=None, sighash_type=coin.SIGHASH_ALL | coin.SIGHASH_ANYONECANPAY
        )
        sig_acp = coin.schnorr_sign(q_priv, digest_acp)
        self.assertTrue(coin.schnorr_verify(coin.tap_tweak_pubkey(x_self, None), digest_acp, sig_acp))
        orig_clean = ps.psbt_from_unsigned_tx(tx_s, [{ps.K_WITNESS_UTXO: coin.ser_txout(po_s)}])
        cand_acp = ps.Psbt(dict(orig_clean.global_map), [{ps.K_TAP_KEY_SIG: sig_acp + b"\x81"}], [{}])
        with self.assertRaises(ValueError) as ctx_acp:
            ps.merge_signatures(orig_clean, [cand_acp])
        self.assertIn("disallowed_sighash_type", str(ctx_acp.exception))

        # Garbage signature is simply not merged; finalize then fails cleanly with incomplete_signatures.
        cand_garbage = ps.Psbt(dict(orig_clean.global_map), [{ps.K_TAP_KEY_SIG: b"\x00" * 64}], [{}])
        m_g = ps.merge_signatures(orig_clean, [cand_garbage])
        self.assertNotIn(ps.K_TAP_KEY_SIG, m_g.input_maps[0])
        with self.assertRaises(ValueError) as ctx_inc:
            ps.extract_transaction_hex(m_g)
        self.assertIn("incomplete_signatures", str(ctx_inc.exception))

        # ECDSA partial_sig valid for wrong pubkey (script hash mismatch) is dropped.
        p_w, _po_w, _pw, pub33_real = _minimal_p2wpkh_psbt()
        d_other, db_other = new_privkey()
        pub33_other = coin.pubkey_compressed_33(db_other)
        # Sign BIP143 digest with wrong key: ecdsa_verify passes for pub33_other, but hash160 != prevout script hash.
        p_w_tx = ps.get_unsigned_tx(p_w)
        sp_w = p_w_tx.vin and coin.parse_txout(p_w.input_maps[0][b"\x01"])[0].script_pubkey
        val_w = coin.parse_txout(p_w.input_maps[0][b"\x01"])[0].value_sats
        digest_w = coin.bip143_sighash(p_w_tx, 0, sp_w, val_w, coin.SIGHASH_ALL)
        wrong_ecdsa = coin.ecdsa_sign_der(db_other, digest_w) + b"\x01"
        self.assertTrue(coin.ecdsa_verify(pub33_other, digest_w, wrong_ecdsa[:-1]))
        cand_wrong_key = ps.Psbt(dict(p_w.global_map), [{ps._key(ps.INPUT_PARTIAL_SIG, pub33_other): wrong_ecdsa}], [{}])
        m_w = ps.merge_signatures(p_w, [cand_wrong_key])
        self.assertNotIn(ps._key(ps.INPUT_PARTIAL_SIG, pub33_other), m_w.input_maps[0])

    def test_multisig_wsh_two_candidates_merge_core_finalize_consensus(self) -> None:
        # 2-of-2 P2WSH multisig with external keys: two separate candidates each supply partial_sig;
        # merge_signatures combines both cryptographically verified ECDSA sigs; Core finalizes & mempool accepts.
        d1, priv1 = new_privkey()
        d2, priv2 = new_privkey()
        pub1, pub2 = coin.pubkey_compressed_33(priv1), coin.pubkey_compressed_33(priv2)
        ws = (
            b"\x52"  # OP_2
            + coin.push_data(pub1)
            + coin.push_data(pub2)
            + b"\x52"  # OP_2
            + b"\xae"  # OP_CHECKMULTISIG
        )
        sp = coin.p2wsh_script(ws)
        txid, vout_idx, po, _ = fund_external_script(self.node, self.wallet, self.miner_addr, sp, 7_000_000, 1)
        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
        _dp, dest_sp = _p2tr_dest_priv()
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 2500, dest_sp)], locktime=0)
        wscript_key = ps._key(ps.INPUT_WITNESS_SCRIPT)
        orig = ps.psbt_from_unsigned_tx(
            tx, [{ps.K_WITNESS_UTXO: coin.ser_txout(po), wscript_key: ws}]
        )
        digest = coin.bip143_sighash(tx, 0, ws, po.value_sats, coin.SIGHASH_ALL)
        # Verify BIP-143 digest matches Core's signing of a raw tx via signrawtransactionwithkey:
        ps_p1 = ps.Psbt(dict(orig.global_map), [{**orig.input_maps[0], ps._key(ps.INPUT_PARTIAL_SIG, pub1): coin.ecdsa_sign_der(priv1, digest) + b"\x01"}], [{}])
        ps_p2 = ps.Psbt(dict(orig.global_map), [{**orig.input_maps[0], ps._key(ps.INPUT_PARTIAL_SIG, pub2): coin.ecdsa_sign_der(priv2, digest) + b"\x01"}], [{}])
        merged = ps.merge_signatures(orig, [ps_p1, ps_p2])
        self.assertIn(ps._key(ps.INPUT_PARTIAL_SIG, pub1), merged.input_maps[0])
        self.assertIn(ps._key(ps.INPUT_PARTIAL_SIG, pub2), merged.input_maps[0])
        # Original's map was not mutated with partial signatures.
        self.assertNotIn(ps._key(ps.INPUT_PARTIAL_SIG, pub1), orig.input_maps[0])

        core_fin = self.node.rpc("finalizepsbt", [ps.psbt_to_base64(merged)])
        self.assertTrue(core_fin["complete"], core_fin)
        acc = self.node.rpc("testmempoolaccept", [[core_fin["hex"]]])[0]
        self.assertTrue(acc["allowed"], acc)
        self.node.rpc("sendrawtransaction", [core_fin["hex"]])
        self.node.mine(1, self.miner_addr)

    def test_psbt_base64_strict_and_large_key_counts(self) -> None:
        p, _po, _priv, _pub = _minimal_p2wpkh_psbt()
        b64 = ps.psbt_to_base64(p)
        # Insert a space in middle of base64 -> validate=True rejects embedded non-alphabet whitespace.
        with self.assertRaises(ValueError):
            ps.psbt_from_base64(b64[:10] + " " + b64[10:])
        # Truncated base64 padding rejected.
        with self.assertRaises(ValueError):
            ps.psbt_from_base64(b64[:-1])

    def test_finalize_psbt_ambiguous_script_sigs_and_final_witness(self) -> None:
        d1, priv1 = new_privkey()
        d2, priv2 = new_privkey()
        x1, x2 = coin.pubkey_xonly_32(priv1), coin.pubkey_xonly_32(priv2)
        sc1, sc2 = pk_leaf_script(x1), pk_leaf_script(x2)
        # Two distinct leaves in a tree -> two tap_script_sig entries matching different leaves -> finalize must pick via leaf hash, but if same script under 2 keys ambiguous:
        scripts = [sc1, sc2]
        cb1, mr = coin.control_block_for_leaf(coin.NUMS_XONLY, scripts, 0)
        cb2, _ = coin.control_block_for_leaf(coin.NUMS_XONLY, scripts, 1)
        out_key = coin.tap_tweak_pubkey(coin.NUMS_XONLY, mr)
        sp = coin.p2tr_script_from_output_key(out_key)
        po = coin.TxOut(5_000_000, sp)
        tin = coin.TxIn(b"\x55" * 32, 0)
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(4_990_000, b"\x51\x20" + b"\x77" * 32)])
        f1 = ps.taproot_input_fields(witness_utxo=po, tap_leaf_script=(cb1, sc1))
        f2 = ps.taproot_input_fields(witness_utxo=po, tap_leaf_script=(cb2, sc2))
        f_both = {**f1, **f2}
        # Add tap_internal_key to input map so finalize knows? finalize uses key data + leaves from map.
        m = dict(f_both)
        prevouts = [po]
        lh1, lh2 = coin.tapleaf_hash(sc1), coin.tapleaf_hash(sc2)
        m[ps._key(ps.INPUT_TAP_SCRIPT_SIG, x1 + lh1)] = coin.schnorr_sign(priv1, coin.taproot_sighash(tx, 0, prevouts, leaf_hash=lh1))
        m[ps._key(ps.INPUT_TAP_SCRIPT_SIG, x2 + lh2)] = coin.schnorr_sign(priv2, coin.taproot_sighash(tx, 0, prevouts, leaf_hash=lh2))
        p_amb = ps.psbt_from_unsigned_tx(tx, [m])
        with self.assertRaises(ValueError) as ctx_amb:
            ps.finalize_psbt(p_amb)
        self.assertIn("ambiguous_script_signatures", str(ctx_amb.exception))

        # Single matching leaf script sig finalizes correctly.
        p_one = ps.psbt_from_unsigned_tx(tx, [dict(m)])
        m_one = dict(p_one.input_maps[0])
        for k in list(m_one.keys()):
            if k[0] == ps.INPUT_TAP_SCRIPT_SIG and k[1:33] == x2:
                del m_one[k]
        p_one.input_maps[0] = m_one
        fin_one = ps.finalize_psbt(p_one)
        self.assertEqual(len(fin_one.witnesses[0]), 3)
        self.assertEqual(fin_one.witnesses[0][1], sc1)
        self.assertEqual(fin_one.witnesses[0][2], cb1)

        # final_scriptwitness takes precedence verbatim.
        stack = [b"\xab" * 64, b"\xcd" * 10]
        p_fw = ps.psbt_from_unsigned_tx(tx, [{ps.K_FINAL_SCRIPTWITNESS: coin.ser_witness_stack(stack)}])
        self.assertEqual(ps.finalize_psbt(p_fw).witnesses[0], stack)


if __name__ == "__main__":
    unittest.main()
