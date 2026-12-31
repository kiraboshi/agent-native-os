"""Live Bitcoin Core 31.1 regtest consensus tests for ChainAdapter & CustomChainAdapter.

Mirrors ``test_treasury_regtest.py`` / ``test_treasury_coin.py``:
* private loopback-only ``bitcoind`` instances (``-listen=0``, ``-dnsseed=0``,
  ``-natpmp=0``, ``-discover=0``), owned by a single Python test process and
  stopped + deleted in teardown (never leave daemons across bash calls, because
  ``/tmp`` is a fresh tmpfs per bash invocation);
* watch-only wallets verified ``disable_private_keys=True``; external
  ``hw-reserve`` wallet stands in for the human hardware reserve wallet;
* tests exercise the real ``TreasuryService`` and UDS HTTP server via
  constructor DI with ``CustomChainAdapter`` (no ``BitcoindChain`` hard-coded),
  plus a spawned ``bin/treasuryd --chain-adapter custom`` + ``bin/treasuryctl``
  subprocess run and real Bitcoin Script CSV consensus (early rejection,
  BIP-68 sequence-lock disable rejection, wrong-key script rejection after
  maturity, mature acceptance + block inclusion).

Run:
    PYTHONPATH=src /usr/bin/python3 -m unittest discover -s src -p 'test_treasury_chain_adapter.py' -v
"""

from __future__ import annotations

import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from decimal import Decimal
from decimal import getcontext
import inspect
from pathlib import Path

_SRC = os.path.dirname(os.path.abspath(__file__))
if _SRC not in sys.path:
    sys.path.insert(0, _SRC)
_ROOT = os.path.dirname(_SRC)
if _ROOT not in sys.path:
    sys.path.insert(0, _ROOT)

from test_treasury_coin import HAS_BITCOIND, RegtestNode  # noqa: E402
from treasury import coin  # noqa: E402
from treasury.adapter import (  # noqa: E402
    ChainAdapter,
    CustomChainAdapter,
    CurrencySpec,
    CsvVaultPlan,
)
from treasury.chain import BitcoindChain, ChainRPCError  # noqa: E402
from treasury.cli import _UDSHTTPConnection, build_parser, build_service_from_args, http_call  # noqa: E402
from treasury.errors import TreasuryError  # noqa: E402
from treasury.keystore import KeyStore  # noqa: E402
from treasury.ledger import ROOT_ACCOUNT_ID, Ledger  # noqa: E402
from treasury.server import start_server  # noqa: E402
from treasury.service import TreasuryService  # noqa: E402
from treasury.signers import HotPoolSigner  # noqa: E402
from treasury.util import MAX_SATS  # noqa: E402


class CurrencySpecAndAdapterUnitTests(unittest.TestCase):
    def test_default_spec_matches_confirmed_answers(self) -> None:
        sp = CurrencySpec()
        self.assertEqual(sp.base_decimals, 8)
        self.assertEqual(sp.ledger_model, "utxo")
        self.assertEqual(sp.signature_scheme, "bip340-schnorr-secp256k1")
        self.assertEqual(sp.address_format, "bech32m")
        self.assertEqual(sp.script_model, "bitcoin-script-csv-cltv")
        self.assertEqual(sp.fee_model, "base-units-per-vbyte")
        self.assertEqual(sp.mempool_model, "mempool")
        self.assertEqual(sp.credit_confirmations, 1)
        self.assertEqual(sp.network, "regtest")
        self.assertEqual(sp.chain_rpc_name, "regtest")
        self.assertEqual(sp.hrp, "bcrt")
        json.dumps(sp.to_dict(), allow_nan=False)

    def test_currency_spec_fails_closed_on_unspecified_models(self) -> None:
        cases = [
            ({"base_decimals": 18}, "unsupported_currency_spec"),
            ({"base_decimals": 6}, "unsupported_currency_spec"),
            ({"base_decimals": True}, "unsupported_currency_spec"),
            ({"base_decimals": 8.0}, "unsupported_currency_spec"),
            ({"ledger_model": "account"}, "unsupported_currency_spec"),
            ({"signature_scheme": "ed25519"}, "unsupported_currency_spec"),
            ({"address_format": "base58"}, "unsupported_currency_spec"),
            ({"script_model": "evm-contract"}, "unsupported_currency_spec"),
            ({"fee_model": "separate-gas-token"}, "unsupported_currency_spec"),
            ({"mempool_model": "no-mempool"}, "unsupported_currency_spec"),
            ({"credit_confirmations": 0}, "unsupported_currency_spec"),
            ({"credit_confirmations": 6}, "unsupported_currency_spec"),
            ({"credit_confirmations": True}, "unsupported_currency_spec"),
            ({"network": "main"}, "currency_spec_network_mismatch"),
            ({"network": "signet"}, "currency_spec_network_mismatch"),
            ({"hrp": "mycustom"}, "currency_spec_network_mismatch"),
            ({"chain_rpc_name": "main"}, "currency_spec_network_mismatch"),
            ({"network": "devnet"}, "unsupported_currency_spec"),
            ({"unit_label": ""}, "unsupported_currency_spec"),
            ({"unit_label": "bad label"}, "unsupported_currency_spec"),
            ({"unit_label": "x" * 40}, "unsupported_currency_spec"),
        ]
        for overrides, expected_code in cases:
            with self.subTest(overrides=overrides):
                with self.assertRaises(TreasuryError) as ctx:
                    CurrencySpec(**overrides)
                self.assertEqual(ctx.exception.code, expected_code)

    def test_protocol_conformance_and_network_binding(self) -> None:
        b = BitcoindChain(rpc_host="127.0.0.1", rpc_port=1, rpc_user="u", rpc_password="p")
        a = CustomChainAdapter(rpc_host="127.0.0.1", rpc_port=1, rpc_user="u", rpc_password="p")
        self.assertIsInstance(b, ChainAdapter)
        self.assertIsInstance(a, ChainAdapter)
        self.assertEqual(a.hrp, "bcrt")
        self.assertEqual(a.network, "regtest")
        self.assertEqual(a.chain_rpc_name, "regtest")
        # Instance monkeypatching supported (required by recovery tests / callers).
        a.mempool_has = lambda txid: False  # type: ignore[method-assign]
        self.assertFalse(a.mempool_has("00" * 32))

        # Backend network != spec network fails before any RPC happens.
        b_main = BitcoindChain(rpc_host="127.0.0.1", rpc_port=1, rpc_user="u", rpc_password="p",
                               network="main")
        with self.assertRaises(TreasuryError) as ctx:
            CustomChainAdapter(spec=CurrencySpec(), backend=b_main)
        self.assertEqual(ctx.exception.code, "currency_spec_network_mismatch")

        # Mainnet spec paired with regtest backend fails before RPC.
        with self.assertRaises(TreasuryError) as ctx2:
            CustomChainAdapter(spec=CurrencySpec(network="main", chain_rpc_name="main", hrp="bc"),
                               backend=b)
        self.assertEqual(ctx2.exception.code, "currency_spec_network_mismatch")

        # Non-CurrencySpec object rejected.
        with self.assertRaises(TreasuryError) as ctx3:
            CustomChainAdapter(spec={"base_decimals": 8})  # type: ignore[arg-type]
        self.assertEqual(ctx3.exception.code, "unsupported_currency_spec")

    def test_exact_base_unit_conversion_and_formatting(self) -> None:
        a = CustomChainAdapter(rpc_host="127.0.0.1", rpc_port=1, rpc_user="u", rpc_password="p",
                               spec=CurrencySpec(unit_label="credit-unit"))
        meta = a.currency_metadata()
        self.assertEqual(meta["unit_label"], "credit-unit")
        self.assertEqual(meta["decimals"], 8)
        self.assertEqual(a.to_base_units("0.00000001"), 1)
        self.assertEqual(a.to_base_units("1.00000000"), 100_000_000)
        self.assertEqual(a.to_base_units(Decimal("21.00000000")), 2_100_000_000)
        self.assertEqual(a.from_base_units(1), "0.00000001")
        self.assertEqual(a.from_base_units(1_234_567_890), "12.34567890")
        for n in (0, 1, 99, 100, 9999, 100_000_001, 2_100_000_000_000_000):
            self.assertEqual(a.to_base_units(a.from_base_units(n)), n)
        for bad in (True, False, -1, "-0.00000001", "0.000000001", "1.000000001", "abc",
                    "NaN", "Infinity", "-Infinity", None, "21000000.00000001"):
            with self.subTest(bad=bad):
                with self.assertRaises(TreasuryError) as ctx:
                    a.to_base_units(bad)
                self.assertEqual(ctx.exception.code, "chain_value_invalid")
        for bad_int in (True, 1.5, "1", -1, MAX_SATS + 1):
            with self.assertRaises(TreasuryError):
                a.from_base_units(bad_int)

    def test_offline_input_validation_typed_errors(self) -> None:
        a = CustomChainAdapter(rpc_host="127.0.0.1", rpc_port=1, rpc_user="u", rpc_password="p")
        # Construct a valid mainnet HRP P2TR address to prove HRP rejection is local (zero RPC).
        x32 = coin.pubkey_xonly_32(0x12345)
        main_addr = coin.p2tr_address_for_internal_key(x32, "bc")
        with self.assertRaises(TreasuryError) as c1:
            a.address_to_script(main_addr)
        self.assertEqual(c1.exception.code, "wrong_network_address")
        with self.assertRaises(TreasuryError) as c2:
            a.track_address(main_addr)
        self.assertEqual(c2.exception.code, "wrong_network_address")
        with self.assertRaises(TreasuryError) as c3:
            a.address_to_script("bcrt1pnotvalidchecksum000000000000000000000000")
        self.assertEqual(c3.exception.code, "bad_address")
        with self.assertRaises(TreasuryError):
            a.gettxout("not-a-txid", 0)
        with self.assertRaises(TreasuryError):
            a.gettxout("00" * 32, True)
        with self.assertRaises(TreasuryError):
            a.gettxout("00" * 32, 0, include_mempool=1)
        with self.assertRaises(TreasuryError):
            a.test_mempool_accept("02000000")  # truncated tx
        with self.assertRaises(TreasuryError):
            a.test_mempool_accept("zz")
        with self.assertRaises(TreasuryError):
            a.broadcast_tx("", "00" * 32)
        with self.assertRaises(TreasuryError) as c4:
            a.broadcast_signed_topup_psbt("cHNidP8BAFUCAAAAAS9xAA==", set(), True)
        self.assertIn(c4.exception.code, ("bad_request", "topup_prevout_mismatch"))

        # Vault parameter validation (no RPC needed).
        for bad_lock in (0, -1, 65536, True, 1.5):
            with self.assertRaises(TreasuryError):
                a.csv_vault(x32.hex(), bad_lock)
        for bad_pk in ("00" * 32, "zz" * 32, b"\x01\x02"):
            with self.assertRaises(TreasuryError):
                a.csv_vault(bad_pk, 5)
        va = a.csv_vault_address(x32, 5)
        self.assertTrue(va.startswith("bcrt1p"))
        self.assertEqual(a.address_to_script(va)[:2], b"\x51\x20")
        addr_acct = a.account_address_from_pubkey(x32)
        self.assertEqual(a.address_to_script(addr_acct), coin.p2tr_script_from_output_key(
            coin.tap_tweak_pubkey(x32, None)))


class _StubBackend:
    """In-memory stand-in for BitcoindChain (no RPC, configurable return values)."""

    def __init__(self) -> None:
        self.network = "regtest"
        self.hrp = "bcrt"
        self.chain_rpc_name = "regtest"
        self.assert_chain_result = {"chain": "regtest", "blocks": 100}
        self.utxos_result: tuple[list[dict], int] = ([], 100)
        self.gettxout_result: dict | None = None
        self.conf_result: int | None = 0
        self.mempool_accept_result = {"allowed": True, "reject_reason": None}
        self.broadcast_error: Exception | None = None
        self.broadcast_ret: object = "DEFAULT"
        self.broadcast_calls: list[tuple[str, str | None]] = []

    def assert_chain(self) -> dict:
        return self.assert_chain_result

    def block_height(self) -> int:
        return 100

    def list_tracked_utxos(self, tracked_scripts_hex=None, *, include_unconfirmed=True):
        return self.utxos_result

    def gettxout(self, txid: str, vout: int, include_mempool: bool = True):
        return self.gettxout_result

    def tx_confirmations(self, txid: str):
        return self.conf_result

    def test_mempool_accept(self, tx_hex: str) -> dict:
        return self.mempool_accept_result

    def broadcast_tx(self, tx_hex: str, expected_txid: str | None = None) -> str:
        self.broadcast_calls.append((tx_hex, expected_txid))
        if self.broadcast_error is not None:
            raise self.broadcast_error
        if self.broadcast_ret == "DEFAULT":
            return coin.parse_tx(bytes.fromhex(tx_hex)).txid_hex()
        return self.broadcast_ret  # type: ignore[return-value]


class _CountingKeystore:
    """Wraps a real KeyStore and counts sign_schnorr invocations."""

    def __init__(self, real_ks: KeyStore) -> None:
        self.real_ks = real_ks
        self.calls = 0

    def sign_schnorr(self, account_id: str, pubkey_xonly_hex: str, token: str, digest32: bytes) -> bytes:
        self.calls += 1
        return self.real_ks.sign_schnorr(account_id, pubkey_xonly_hex, token, digest32)


class ChainAdapterContractAndPolicyUnitTests(unittest.TestCase):
    def _adapter_with_stub(self) -> tuple[CustomChainAdapter, _StubBackend]:
        b = _StubBackend()
        return CustomChainAdapter(backend=b), b

    def _simple_tx_hex(self) -> str:
        tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(b"\x01" * 32, 0, b"", 0xFFFFFFFD)],
            vout=[coin.TxOut(10_000, b"\x51\x20" + b"\x02" * 32)],
            locktime=0,
        )
        return tx.serialize(include_witness=True).hex()

    def test_protocol_signatures_match_bitcoind_chain_exactly(self) -> None:
        proto_methods = sorted(
            name for name, obj in vars(ChainAdapter).items()
            if not name.startswith("_") and callable(obj)
        )
        self.assertEqual(len(proto_methods), 13, proto_methods)
        for cls in (BitcoindChain, CustomChainAdapter):
            for m in proto_methods:
                ps = inspect.signature(getattr(ChainAdapter, m)).parameters
                cs = inspect.signature(getattr(cls, m)).parameters
                self.assertEqual(
                    [(p.name, p.kind, p.default) for p in ps.values()],
                    [(p.name, p.kind, p.default) for p in cs.values()],
                    f"{cls.__name__}.{m} signature mismatch with ChainAdapter Protocol")
        self.assertEqual(set(ChainAdapter.__annotations__), {"hrp", "network", "chain_rpc_name"})

    def test_spec_handles_unhashable_and_huge_values(self) -> None:
        for overrides in ({"network": []}, {"network": {}}, {"network": 123},
                          {"chain_rpc_name": []}, {"hrp": {}}, {"ledger_model": 10**5000},
                          {"base_decimals": 10**5000}, {"unit_label": 10**5000},
                          {"reference_node": "bad label!"}):
            with self.subTest(keys=list(overrides)):
                with self.assertRaises(TreasuryError) as ctx:
                    CurrencySpec(**overrides)  # type: ignore[arg-type]
                self.assertEqual(ctx.exception.status, 400)

    def test_to_base_units_is_context_free_and_exact(self) -> None:
        a, _ = self._adapter_with_stub()
        ctx = getcontext()
        old_prec = ctx.prec
        try:
            ctx.prec = 6  # caller context corruption must not affect conversion
            self.assertEqual(a.to_base_units("123.45678901"), 12_345_678_901)
            self.assertEqual(a.to_base_units("0.00000001"), 1)
        finally:
            ctx.prec = old_prec
        # Trailing zeros beyond 8 decimals are exact and allowed.
        self.assertEqual(a.to_base_units("0.100000000000000000000000"), 10_000_000)
        # Non-zero digits finer than 8 decimals are rejected (never rounded or underflowed).
        for idx, bad in enumerate(("0.1234567899999999999999999999999999999999",
                                   "21000000.000000000000000000000000001",
                                   "1E-999999999", "-1E-999999999", "0.000000009",
                                   "1E+999999999", "1E+999999", Decimal("1E-999999999"),
                                   0.1, 1e-8, -0.1, 10**5000, "9" * 1000, "1" + "0" * 70)):
            with self.subTest(case=idx, bad_type=type(bad).__name__):
                with self.assertRaises(TreasuryError) as c:
                    a.to_base_units(bad)
                self.assertEqual(c.exception.code, "chain_value_invalid")
        self.assertEqual(a.to_base_units("-0.0"), 0)
        self.assertEqual(a.to_base_units(0), 0)

    def test_adapter_own_assert_chain_and_malformed_backend_outputs(self) -> None:
        a, b = self._adapter_with_stub()
        # Backend assert_chain does NOT raise, but reports different chain:
        # proves CustomChainAdapter.assert_chain's own check (not only BitcoindChain's) fires.
        b.assert_chain_result = {"chain": "main", "blocks": 100}
        with self.assertRaises(TreasuryError) as c:
            a.assert_chain()
        self.assertEqual(c.exception.code, "wrong_chain_network")
        self.assertEqual(c.exception.status, 503)
        b.assert_chain_result = {"chain": "regtest", "blocks": 100}
        self.assertEqual(a.assert_chain()["chain"], "regtest")

        txid = "11" * 32
        spk = "5120" + "ab" * 32
        good_u = {"outpoint": f"{txid}:0", "txid": txid, "vout": 0,
                  "value_sats": 5000, "script_pubkey_hex": spk, "confirmations": 1}
        a_good, b_good = self._adapter_with_stub()
        b_good.utxos_result = ([good_u], 50)
        self.assertEqual(a_good.list_tracked_utxos()[0][0]["value_sats"], 5000)
        bad_utxos = [
            {**good_u, "value_sats": True}, {**good_u, "value_sats": 0},
            {**good_u, "value_sats": 1.5}, {**good_u, "value_sats": -3},
            {**good_u, "confirmations": -1}, {**good_u, "confirmations": True},
            {**good_u, "script_pubkey_hex": spk.upper()},
            {**good_u, "script_pubkey_hex": "zz"},
            {**good_u, "outpoint": "not-an-outpoint"},
            {**good_u, "txid": "33" * 32}, {**good_u, "vout": 1},
        ]
        for bu in bad_utxos:
            b_good.utxos_result = ([bu], 50)
            with self.subTest(bu=bu):
                with self.assertRaises(TreasuryError) as cb:
                    a_good.list_tracked_utxos()
                self.assertEqual(cb.exception.code, "chain_value_invalid")
        b_good.utxos_result = ([good_u], True)
        with self.assertRaises(TreasuryError) as cb_tip:
            a_good.list_tracked_utxos()
        self.assertEqual(cb_tip.exception.code, "chain_value_invalid")
        with self.assertRaises(TreasuryError):
            a_good.list_tracked_utxos({""})

        for bad_txo in ({"value_sats": True, "script_pubkey_hex": spk},
                       {"value_sats": MAX_SATS + 1, "script_pubkey_hex": spk},
                       {"value_sats": 10, "script_pubkey_hex": "zz"},
                       {"value_sats": 10, "script_pubkey_hex": spk, "confirmations": -1}):
            b_good.gettxout_result = bad_txo
            with self.assertRaises(TreasuryError) as ct:
                a_good.gettxout(txid, 0)
            self.assertEqual(ct.exception.code, "chain_value_invalid")

        for bad_conf in (-1, True, "0"):
            b_good.conf_result = bad_conf  # type: ignore[assignment]
            with self.assertRaises(TreasuryError) as cc:
                a_good.tx_confirmations(txid)
            self.assertEqual(cc.exception.code, "chain_value_invalid")
        b_good.conf_result = None
        self.assertIsNone(a_good.tx_confirmations(txid))
        b_good.conf_result = 0
        self.assertEqual(a_good.tx_confirmations(txid), 0)

        b_good.mempool_accept_result = {"allowed": 1}
        with self.assertRaises(TreasuryError) as cm:
            a_good.test_mempool_accept(self._simple_tx_hex())
        self.assertEqual(cm.exception.code, "chain_value_invalid")

    def test_broadcast_tx_error_taxonomy_and_txid_guards(self) -> None:
        a, b = self._adapter_with_stub()
        tx_hex = self._simple_tx_hex()
        local_txid = coin.parse_tx(bytes.fromhex(tx_hex)).txid_hex()

        # Local expected_txid mismatch: zero backend calls.
        with self.assertRaises(TreasuryError) as c_mis:
            a.broadcast_tx(tx_hex, "ff" * 32)
        self.assertEqual(c_mis.exception.code, "txid_mismatch")
        self.assertEqual(b.broadcast_calls, [])
        with self.assertRaises(TreasuryError) as c_badhex:
            a.broadcast_tx("zz")
        self.assertEqual(c_badhex.exception.code, "bad_tx_hex")

        # Backend exceptions pass through with exact classes/codes preserved for service.py.
        for exc, expected_type, expected_code in (
            (ChainRPCError(-28, "verifying blocks"), ChainRPCError, -28),
            (TreasuryError("chain_rpc_unreachable", "timeout", status=503),
             TreasuryError, "chain_rpc_unreachable"),
            (TreasuryError("chain_rpc_bad_json", "bad json", status=503),
             TreasuryError, "chain_rpc_bad_json"),
            (TreasuryError("broadcast_rejected", "policy", status=502),
             TreasuryError, "broadcast_rejected"),
        ):
            b.broadcast_error = exc
            with self.assertRaises(expected_type) as ctx:
                a.broadcast_tx(tx_hex)
            self.assertEqual(ctx.exception.code, expected_code)

        b.broadcast_error = None
        b.broadcast_ret = "00" * 32  # backend lies about returned txid
        with self.assertRaises(TreasuryError) as c_lie:
            a.broadcast_tx(tx_hex)
        self.assertEqual(c_lie.exception.code, "txid_mismatch")
        b.broadcast_ret = "DEFAULT"
        self.assertEqual(a.broadcast_tx(tx_hex.upper(), local_txid.upper()), local_txid)
        self.assertEqual(b.broadcast_calls[-1][0], tx_hex)

    def test_vault_policy_attacks_zero_keystore_sign_calls(self) -> None:
        real_ks = KeyStore(os.urandom(32))
        counting_ks = _CountingKeystore(real_ks)
        b = _StubBackend()
        a = CustomChainAdapter(backend=b)

        aid = "acct_" + "a" * 32
        token, _priv, x32, _comp = real_ks.make_keypair(aid)
        x_hex = x32.hex()
        dest_x32 = coin.pubkey_xonly_32(0xABCDEF12345)
        dest_addr = coin.p2tr_address_for_internal_key(dest_x32, "bcrt")
        attacker_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(0x999888), "bcrt")

        vault = a.csv_vault(x_hex, 10)
        amount = 50_000_000
        txid = "ab" * 32
        outpoint = f"{txid}:0"
        b.gettxout_result = {"value_sats": amount, "script_pubkey_hex": vault.script_pubkey.hex(),
                             "confirmations": 1}

        plan = a.plan_csv_vault_spend(
            clawback_pubkey_xonly=x_hex, lock_blocks=10, outpoint=outpoint,
            destination_address=dest_addr, fee_sats=2000)

        # Positive control: legitimate plan signs cleanly via counting proxy.
        tx_hex_ok = a.sign_csv_vault_with_keystore(
            plan, keystore=counting_ks, account_id=aid, pubkey_xonly_hex=x_hex,
            enc_key=token, expected_destination_address=dest_addr, max_fee_sats=2000)
        self.assertEqual(counting_ks.calls, 1)
        # Unit stub mempool_accept returns allowed=True dict (shape-validated).
        self.assertTrue(a.test_mempool_accept(tx_hex_ok)["allowed"])

        def expect_no_sign(fn, expected_code: str | None = None) -> None:
            counting_ks.calls = 0
            with self.assertRaises(TreasuryError) as ctx:
                fn()
            if expected_code is not None:
                self.assertEqual(ctx.exception.code, expected_code,
                                 f"expected {expected_code}, got {ctx.exception.code}: {ctx.exception.message}")
            self.assertEqual(counting_ks.calls, 0,
                             f"keystore.sign_schnorr called on rejected case {expected_code}")

        def call(plan_obj=plan, **kw):
            args = dict(keystore=counting_ks, account_id=aid, pubkey_xonly_hex=x_hex, enc_key=token,
                        expected_destination_address=dest_addr, max_fee_sats=2000)
            args.update(kw)
            return lambda: a.sign_csv_vault_with_keystore(plan_obj, **args)  # type: ignore[arg-type]

        # 1) Independent destination mismatch (even when fee and metadata match plan).
        expect_no_sign(call(expected_destination_address=attacker_addr), "vault_destination_mismatch")
        # 2) Fee cap from trusted caller intent (boundary: max_fee == plan fee OK, fee-1 rejected).
        expect_no_sign(call(max_fee_sats=1999), "fee_cap_exceeded")
        # 3) Internally consistent forged plan paying attacker destination -> still rejected by policy.
        forged_dest_plan = a.plan_csv_vault_spend(
            clawback_pubkey_xonly=x_hex, lock_blocks=10, outpoint=outpoint,
            destination_address=attacker_addr, fee_sats=49_000_000)
        expect_no_sign(call(forged_dest_plan, max_fee_sats=MAX_SATS,
                            expected_destination_address=dest_addr), "vault_destination_mismatch")
        expect_no_sign(call(forged_dest_plan, max_fee_sats=1000,
                            expected_destination_address=attacker_addr), "fee_cap_exceeded")
        # 4) Non-CSV multi-leaf un-timelocked leaf substitution -> canonical vault re-derivation rejects.
        leaf_no_csv = coin.push_data(x32) + bytes([coin.OP_CHECKSIG])
        cb_no_csv, mr_no_csv = coin.control_block_for_leaf(coin.NUMS_XONLY, [vault.leaf_script, leaf_no_csv], 1)
        spk_no_csv = b"\x51\x20" + coin.tap_tweak_pubkey(coin.NUMS_XONLY, mr_no_csv)
        fake_vault = coin.VaultInfo(
            address=coin.bech32_encode_addr("bcrt", 1, coin.tap_tweak_pubkey(coin.NUMS_XONLY, mr_no_csv)),
            script_pubkey=spk_no_csv, internal_xonly=coin.NUMS_XONLY,
            output_key_xonly=coin.tap_tweak_pubkey(coin.NUMS_XONLY, mr_no_csv),
            leaf_script=leaf_no_csv, leaf_hash=coin.tapleaf_hash(leaf_no_csv),
            merkle_root=mr_no_csv, control_block=cb_no_csv)
        forged_leaf_tx = coin.Tx(
            version=2, vin=[coin.TxIn(bytes.fromhex(txid)[::-1], 0, b"", 0)],
            vout=[coin.TxOut(amount - 2000, coin.address_to_scriptpubkey(dest_addr, "bcrt"))], locktime=0)
        forged_leaf_plan = CsvVaultPlan(
            vault=fake_vault, outpoint=outpoint,
            prevout=coin.TxOut(amount, spk_no_csv), tx=forged_leaf_tx,
            destination_script_hex=forged_leaf_tx.vout[0].script_pubkey.hex(),
            pubkey_xonly=x32, lock_blocks=10, sequence=0, fee_sats=2000,
            sighash_digest=coin.taproot_sighash(
                forged_leaf_tx, 0, [coin.TxOut(amount, spk_no_csv)],
                leaf_hash=fake_vault.leaf_hash, sighash_type=coin.SIGHASH_DEFAULT),
            vsize=200)
        expect_no_sign(call(forged_leaf_plan), "vault_plan_tampered")
        # 5) Opaque caller-chosen digest never reaches keystore.
        orig_digest = plan.sighash_digest
        try:
            object.__setattr__(plan, "sighash_digest", b"\x11" * 32)
            expect_no_sign(call(), "vault_plan_tampered")
        finally:
            object.__setattr__(plan, "sighash_digest", orig_digest)
        # 6) Planner-level sequence and max_fee checks (planner builds invalid plans for nobody).
        for bad_seq in (0, 9, coin.CSV_SEQUENCE_DISABLE_FLAG | 10, 0xFFFFFFFF,
                        coin.CSV_SEQUENCE_TIME_MASK | 10, 0x00010005, 65536, True):
            with self.assertRaises(TreasuryError) as cs:
                a.plan_csv_vault_spend(
                    clawback_pubkey_xonly=x_hex, lock_blocks=10, outpoint=outpoint,
                    destination_address=dest_addr, fee_sats=2000, sequence=bad_seq)
            self.assertEqual(cs.exception.code, "bad_sequence")
        with self.assertRaises(TreasuryError) as cmf:
            a.plan_csv_vault_spend(
                clawback_pubkey_xonly=x_hex, lock_blocks=10, outpoint=outpoint,
                destination_address=dest_addr, fee_sats=2000, max_fee_sats=1999)
        self.assertEqual(cmf.exception.code, "fee_cap_exceeded")
        with self.assertRaises(TreasuryError) as cmv:
            a.plan_csv_vault_spend(
                clawback_pubkey_xonly=x_hex, lock_blocks=10, outpoint=outpoint,
                destination_address=dest_addr, fee_sats=50_000_000)
        self.assertEqual(cmv.exception.code, "bad_fee")
        # Wrong-script live UTXO at outpoint rejected in planner.
        b.gettxout_result = {"value_sats": amount, "script_pubkey_hex": "5120" + "99" * 32,
                             "confirmations": 1}
        with self.assertRaises(TreasuryError) as cmis:
            a.plan_csv_vault_spend(
                clawback_pubkey_xonly=x_hex, lock_blocks=10, outpoint=outpoint,
                destination_address=dest_addr, fee_sats=2000)
        self.assertEqual(cmis.exception.code, "vault_prevout_mismatch")
        b.gettxout_result = {"value_sats": amount, "script_pubkey_hex": vault.script_pubkey.hex(),
                             "confirmations": 1}

        # 7) Malformed field types/ranges all raise TreasuryError and never reach keystore.
        bad_fields = [
            ("outpoint", 123), ("outpoint", "bad"), ("vault", None), ("prevout", "x"),
            ("tx", "x"), ("fee_sats", True), ("fee_sats", -1000), ("sequence", True),
            ("sequence", 9), ("lock_blocks", True), ("lock_blocks", 0),
            ("sighash_digest", b"\x00" * 31), ("destination_script_hex", "zz"),
            ("pubkey_xonly", "not-bytes"),
        ]
        for field, bad_val in bad_fields:
            orig = getattr(plan, field)
            try:
                object.__setattr__(plan, field, bad_val)
                expect_no_sign(call(), None)
            finally:
                object.__setattr__(plan, field, orig)
        for kw in (dict(keystore=None), dict(account_id=123), dict(pubkey_xonly_hex=123),
                   dict(enc_key=None), dict(expected_destination_address=123),
                   dict(max_fee_sats=True)):
            expect_no_sign(call(**kw), None)
        expect_no_sign(call(plan_obj="not-a-plan"), None)

        # Mutating inner TxIn/TxOut fields or list membership yields typed vault_plan_tampered.
        tin0 = plan.tx.vin[0]
        tout0 = plan.tx.vout[0]
        for obj, attr, val in ((tin0, "script_sig", "abc"), (tin0, "prev_txid_le", 123),
                               (tin0, "sequence", 10**50), (tout0, "script_pubkey", 123)):
            orig_v = getattr(obj, attr)
            try:
                object.__setattr__(obj, attr, val)
                expect_no_sign(call(), "vault_plan_tampered")
                with self.assertRaises(TreasuryError):
                    a.finalize_csv_vault_spend(plan, b"\x00" * 64)
            finally:
                object.__setattr__(obj, attr, orig_v)
        orig_vin_list = plan.tx.vin
        try:
            object.__setattr__(plan.tx, "vin", ["not-a-txin"])
            expect_no_sign(call(), "vault_plan_tampered")
        finally:
            object.__setattr__(plan.tx, "vin", orig_vin_list)
        # Malformed backend tuple return from list_tracked_utxos -> chain_value_invalid.
        for bad_ret in (None, ([],), ([], 1, 2), "not-a-tuple"):
            b.list_tracked_utxos = lambda *a, _r=bad_ret, **k: _r  # type: ignore[method-assign]
            with self.assertRaises(TreasuryError) as c_ut:
                a.list_tracked_utxos()
            self.assertEqual(c_ut.exception.code, "chain_value_invalid")
        del b.list_tracked_utxos

        # 8) UTXO spent after planning -> rejected with vault_prevout_spent, zero keystore calls.
        b.gettxout_result = None
        expect_no_sign(call(), "vault_prevout_spent")

        # finalize_csv_vault_spend also validates canonical plan before signature acceptance.
        b.gettxout_result = {"value_sats": amount, "script_pubkey_hex": vault.script_pubkey.hex(),
                             "confirmations": 1}
        valid_sig = real_ks.sign_schnorr(aid, x_hex, token, orig_digest)
        fin_hex = a.finalize_csv_vault_spend(plan, valid_sig)
        self.assertEqual(coin.parse_tx(bytes.fromhex(fin_hex)).txid_hex(), plan.tx.txid_hex())
        for bad_p in ("x", None):
            with self.assertRaises(TreasuryError):
                a.finalize_csv_vault_spend(bad_p, valid_sig)  # type: ignore[arg-type]
        with self.assertRaises(TreasuryError):
            a.finalize_csv_vault_spend(plan, b"\x00" * 63)

    def test_cli_spec_validation_factory_and_health_metadata(self) -> None:
        tmp = tempfile.mkdtemp(prefix="tr-cli-unit-")
        ledger = None
        try:
            db_path = os.path.join(tmp, "bank.db")
            mk_missing = os.path.join(tmp, "missing-master.key")
            args = build_parser().parse_args([
                "serve", "--db", db_path, "--master-key-file", mk_missing,
                "--chain-adapter", "custom", "--currency-unit-label", "bad label!"])
            with self.assertRaises(TreasuryError) as c:
                build_service_from_args(args)
            self.assertEqual(c.exception.code, "unsupported_currency_spec")
            self.assertFalse(os.path.exists(db_path), "DB must not be created on invalid currency spec")
            self.assertFalse(os.path.exists(db_path + "-wal"))

            # Valid custom spec via real factory (no RPC performed during construction).
            mk_path = os.path.join(tmp, "master.key")
            Path(mk_path).write_text("ab" * 32 + "\n", encoding="utf-8")
            os.chmod(mk_path, 0o600)
            args2 = build_parser().parse_args([
                "serve", "--db", db_path, "--master-key-file", mk_path,
                "--chain-adapter", "custom", "--currency-unit-label", "unit"])
            svc2, ledger2 = build_service_from_args(args2)
            try:
                self.assertIs(type(svc2.chain), CustomChainAdapter)
                self.assertEqual(svc2.chain.currency_metadata()["unit_label"], "unit")
            finally:
                ledger2.close()

            # Default factory path still constructs exact BitcoindChain.
            args_def = build_parser().parse_args([
                "serve", "--db", db_path, "--master-key-file", mk_path])
            svc_def, ledger_def = build_service_from_args(args_def)
            try:
                self.assertIs(type(svc_def.chain), BitcoindChain)
            finally:
                ledger_def.close()

            # health() includes currency metadata only when adapter exposes currency_metadata.
            ks = KeyStore(os.urandom(32))
            ledger = Ledger(os.path.join(tmp, "health-fresh.db"), keystore=ks,
                            network_hrp="bcrt", network_name="regtest")
            stub_chain = _StubBackend()
            custom = CustomChainAdapter(backend=stub_chain)
            signer = HotPoolSigner(ks, lambda aid, inc=True: ledger.get_account(aid, include_enc=inc))
            svc_c = TreasuryService(ledger=ledger, chain=custom, signer=signer)
            h_c = svc_c.health()
            self.assertIn("currency", h_c)
            self.assertEqual(h_c["currency"]["unit_label"], "sats")
            self.assertEqual(h_c["currency"]["base_decimals"], 8)

            class _PlainChain:
                hrp = "bcrt"
                network = "regtest"
                chain_rpc_name = "regtest"

                def assert_chain(self):
                    return {"chain": "regtest", "blocks": 1}

            svc_b = TreasuryService(ledger=ledger, chain=_PlainChain(), signer=signer)  # type: ignore[arg-type]
            h_b = svc_b.health()
            self.assertEqual(set(h_b), {
                "service", "network", "chain", "block_height", "audit_ok", "solvency_ok"})
        finally:
            if ledger is not None:
                ledger.close()
            shutil.rmtree(tmp, ignore_errors=True)

    def test_service_auto_limit_lookup_handles_db_and_public_rows(self) -> None:
        tmp = tempfile.mkdtemp(prefix="tr-limit-unit-")
        try:
            ks = KeyStore(os.urandom(32))
            ledger = Ledger(os.path.join(tmp, "l.db"), keystore=ks,
                            network_hrp="bcrt", network_name="regtest")
            try:
                dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(0x777), "bcrt")
                for row_key in ("max_external_auto_sats", "auto_external_limit_sats"):
                    custom = CustomChainAdapter(backend=_StubBackend())
                    signer = HotPoolSigner(ks, lambda aid, inc=True: ledger.get_account(aid, include_enc=inc))
                    svc = TreasuryService(ledger=ledger, chain=custom, signer=signer)
                    seen_direct: list[int] = []
                    seen_auth: list[int] = []
                    svc._execute_direct_external_unlocked = lambda **kw: (  # type: ignore[method-assign]
                        seen_direct.append(kw["amount_sats"]) or {"status": "executed", "amount_sats": kw["amount_sats"]})
                    orig_get = ledger.get_account
                    orig_auth = ledger.create_external_authorization
                    target_id = "acct_" + "1" * 32
                    try:
                        ledger.get_account = lambda aid, include_enc=False, k=row_key: (  # type: ignore[method-assign]
                            {"account_id": aid, k: 1000} if aid == target_id else orig_get(aid, include_enc=include_enc))
                        ledger.create_external_authorization = lambda **kw: (  # type: ignore[method-assign]
                            seen_auth.append(kw["amount_sats"]) or {
                                "authorization_id": "auth_" + "0" * 32,
                                "intent_digest": "ab" * 32, "expires_at": 9_999_999_999})

                        r_eq = svc.pay_external_request(caller_account_id=target_id, to_address=dest_addr,
                                                        amount_sats=1000, idempotency_key="lim-eq-000001")
                        self.assertEqual(r_eq["status"], "executed")
                        r_gt = svc.pay_external_request(caller_account_id=target_id, to_address=dest_addr,
                                                        amount_sats=1001, idempotency_key="lim-gt-000001")
                        self.assertEqual(r_gt["status"], "pending_approval")
                        self.assertEqual(seen_direct, [1000])
                        self.assertEqual(seen_auth, [1001])
                    finally:
                        ledger.get_account = orig_get  # type: ignore[method-assign]
                        ledger.create_external_authorization = orig_auth  # type: ignore[method-assign]
            finally:
                ledger.close()
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


@unittest.skipUnless(HAS_BITCOIND, "bitcoind not installed")
class LiveCustomChainAdapterRegtestTests(unittest.TestCase):
    node: RegtestNode
    hw_wallet = "hw-reserve"

    @classmethod
    def setUpClass(cls) -> None:
        cls.node = RegtestNode()
        cls.node.create_wallet(cls.hw_wallet)
        cls.node.mine(115, wallet=cls.hw_wallet)
        cls.miner_addr = cls.node.wallet_address(cls.hw_wallet, "bech32m")

    @classmethod
    def tearDownClass(cls) -> None:
        cls.node.stop()

    def setUp(self) -> None:
        self.tmp = tempfile.mkdtemp(prefix="tr-cust-")
        self.watch_name = "tcw-" + uuid.uuid4().hex[:10]
        self.ks = KeyStore(os.urandom(32))
        self.ledger = Ledger(os.path.join(self.tmp, "bank.db"), keystore=self.ks,
                             network_hrp="bcrt", network_name="regtest")
        self.chain = CustomChainAdapter(
            spec=CurrencySpec(),
            rpc_host="127.0.0.1", rpc_port=self.node.rpc_port,
            rpc_user=self.node.rpc_user, rpc_password=self.node.rpc_password,
            watch_wallet=self.watch_name, timeout=30)
        self.signer = HotPoolSigner(self.ks, lambda aid, inc=True: self.ledger.get_account(aid, include_enc=inc))
        self.svc = TreasuryService(ledger=self.ledger, chain=self.chain, signer=self.signer)
        self.svc.initialize()
        self.admin_tok = self.ledger.issue_token(role="admin", label="custom-admin")["token"]
        self.sock_path = f"/tmp/tc-adapter-{uuid.uuid4().hex[:8]}.sock"
        self.httpd = start_server(self.svc, self.sock_path, allow_tmp_socket=True)
        self.http_thread = threading.Thread(
            target=self.httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        self.http_thread.start()

    def tearDown(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.http_thread.join(timeout=5)
        self.ledger.close()
        try:
            self.node.rpc("unloadwallet", [self.watch_name])
        except Exception:
            pass
        shutil.rmtree(self.tmp, ignore_errors=True)
        try:
            if os.path.exists(self.sock_path):
                os.unlink(self.sock_path)
        except OSError:
            pass

    # ---------------- Helpers ----------------

    def req(self, method: str, path: str, token: str | None = None,
            body: dict | None = None) -> tuple[int, dict]:
        hdrs = {"Accept": "application/json", "Connection": "close"}
        payload = b""
        if token:
            hdrs["Authorization"] = f"Bearer {token}"
        if method == "POST" or body is not None:
            payload = json.dumps(body if body is not None else {}).encode("utf-8")
            hdrs["Content-Type"] = "application/json"
            hdrs["Content-Length"] = str(len(payload))
        conn = _UDSHTTPConnection(self.sock_path, timeout=30)
        try:
            conn.request(method, path, payload if payload else None, hdrs)
            r = conn.getresponse()
            raw = r.read()
            return int(r.status), json.loads(raw.decode("utf-8"))
        finally:
            conn.close()

    def ok(self, method: str, path: str, token: str | None = None, body: dict | None = None) -> dict:
        st, data = self.req(method, path, token, body)
        self.assertEqual(st, 200, f"{method} {path} failed: {data}")
        self.assertTrue(data.get("ok"), data)
        return data["result"]

    def err(self, expected_status: int, method: str, path: str, token: str | None = None,
            body: dict | None = None) -> dict:
        st, data = self.req(method, path, token, body)
        self.assertEqual(st, expected_status, f"{method} {path}: got {st} {data}")
        self.assertFalse(data.get("ok"))
        return data["error"]

    def token_for(self, account_id: str) -> str:
        return self.ok("POST", "/admin/tokens", self.admin_tok, {"account_id": account_id})["token"]

    def create_acct(self, label: str, **kw) -> str:
        body = {"label": label, "issue_token": False, **kw}
        return self.ok("POST", "/admin/accounts", self.admin_tok, body)["account"]["account_id"]

    def fund_account_onchain(self, account_id: str, amount_base: int, mine: bool = True) -> str:
        addr = self.ledger.public_account(account_id)["taproot_address"]
        btc = self.chain.from_base_units(amount_base)
        txid = self.node.rpc("sendtoaddress", [addr, btc], wallet=self.hw_wallet)
        if mine:
            self.node.mine(1, address=self.miner_addr)
            self.ok("POST", "/admin/sync", self.admin_tok, {})
        return txid

    def ext_recipient_address(self) -> tuple[str, bytes]:
        addr = self.node.wallet_address(self.hw_wallet, "bech32m")
        return addr, coin.address_to_scriptpubkey(addr, self.chain.hrp)

    def find_outpoint_for_spk(self, txid: str, spk_hex: str) -> tuple[int, int]:
        # Use adapter's Decimal-exact RPC transport (RegtestNode.rpc parses floats as Python float).
        raw = self.chain.backend.rpc("getrawtransaction", [txid, True])
        for o in raw["vout"]:
            if o["scriptPubKey"]["hex"] == spk_hex:
                return int(o["n"]), self.chain.to_base_units(o["value"])
        raise AssertionError(f"script {spk_hex} not found in {txid}")

    # ---------------- Live tests ----------------

    def test_01_identity_watch_wallet_and_chain_guard_live(self) -> None:
        info = self.chain.assert_chain()
        self.assertEqual(info["chain"], "regtest")
        self.assertEqual(info["chain"], self.chain.chain_rpc_name)
        self.assertEqual(self.chain.hrp, "bcrt")
        wi = self.node.rpc("getwalletinfo", wallet=self.watch_name)
        self.assertFalse(wi["private_keys_enabled"])
        self.assertTrue(wi["descriptors"])
        self.assertEqual(self.chain.block_height(), self.node.rpc("getblockcount"))

        # Adapter configured for mainnet must refuse a regtest node before trusting balances.
        main_chain = CustomChainAdapter(
            spec=CurrencySpec(network="main", chain_rpc_name="main", hrp="bc"),
            rpc_host="127.0.0.1", rpc_port=self.node.rpc_port,
            rpc_user=self.node.rpc_user, rpc_password=self.node.rpc_password,
            watch_wallet=self.watch_name + "-main", timeout=10)
        with self.assertRaises(TreasuryError) as ctx:
            main_chain.assert_chain()
        self.assertEqual(ctx.exception.code, "wrong_chain_network")
        self.assertEqual(ctx.exception.status, 503)

        # Bad timestamps and bad HRP never enter Core's watch wallet.
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        for bad_ts in (-5, True, 1.5):
            with self.assertRaises(TreasuryError) as ctx_ts:
                self.chain.sync_tracked_addresses({root_addr: bad_ts})
            self.assertEqual(ctx_ts.exception.code, "bad_request")
        with self.assertRaises(TreasuryError):
            self.chain.list_tracked_utxos(set(), include_unconfirmed=1)  # type: ignore[arg-type]
        acct_id = self.create_acct("chain-guard")
        addr = self.ledger.public_account(acct_id)["taproot_address"]
        bad_sync = self.req("POST", "/admin/sync", self.admin_tok, {})
        self.assertEqual(bad_sync[0], 200)
        self.assertEqual(self.chain.track_address(addr)["address"], addr)
        self.assertEqual(self.chain.track_address(addr)["already_tracked"], True)

    def test_02_unconfirmed_not_credited_then_1conf_exact_once(self) -> None:
        amount = 125_000_000  # 1.25 coins in 8-decimal base units
        aid = self.create_acct("deposit-1conf")
        addr = self.ledger.public_account(aid)["taproot_address"]
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], 0)

        txid = self.fund_account_onchain(aid, amount, mine=False)
        spk_hex = self.chain.address_to_script(addr).hex()
        # Unconfirmed in mempool: adapter sees it with include_unconfirmed=True, not with False.
        u_all, tip = self.chain.list_tracked_utxos({spk_hex}, include_unconfirmed=True)
        self.assertEqual(tip, self.chain.block_height())
        self.assertEqual(len(u_all), 1)
        self.assertEqual(u_all[0]["value_sats"], amount)
        self.assertEqual(u_all[0]["confirmations"], 0)
        u_conf, _ = self.chain.list_tracked_utxos({spk_hex}, include_unconfirmed=False)
        self.assertEqual(u_conf, [])

        # 0-conf deposit is chain surplus only, NOT credited to spendable balance.
        sync0 = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertEqual(sync0["credited_sats_total"], 0)
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], 0)
        self.assertTrue(sync0["solvency_ok"])

        # gettxout direct verification via adapter.
        txo = self.chain.gettxout(txid, u_all[0]["vout"], include_mempool=True)
        self.assertIsNotNone(txo)
        self.assertEqual(txo["value_sats"], amount)
        self.assertEqual(txo["script_pubkey_hex"], spk_hex)
        self.assertIsNone(self.chain.gettxout(txid, u_all[0]["vout"] + 999, include_mempool=True))

        # One confirmation -> credited exactly once in integer base units.
        self.node.mine(1, address=self.miner_addr)
        sync1 = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertEqual(sync1["credited_sats_total"], amount, sync1)
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], amount)
        txo_conf = self.chain.gettxout(txid, u_all[0]["vout"], include_mempool=True)
        self.assertGreaterEqual(txo_conf["confirmations"], 1)

        for _ in range(3):
            sync_again = self.ok("POST", "/admin/sync", self.admin_tok, {})
            self.assertEqual(sync_again["credited_sats_total"], 0)
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], amount)
        self.assertTrue(self.ledger.verify_chain()["ok"])
        self.assertTrue(self.svc.health()["solvency_ok"])
        h_live = self.ok("GET", "/v1/health")
        self.assertIn("currency", h_live)
        self.assertEqual(h_live["currency"]["unit_label"], "sats")
        self.assertEqual(h_live["currency"]["base_decimals"], 8)

    def test_03_external_withdrawal_schnorr_psbt_mempool_and_approval_flow(self) -> None:
        start_bal = 2_000_000_000
        aid = self.create_acct("spend-schnorr")
        self.fund_account_onchain(aid, start_bal, mine=True)
        tok = self.token_for(aid)
        to_addr, to_spk = self.ext_recipient_address()

        # Model cannot pass fee/limit/amount overrides or authority fields.
        self.err(400, "POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 300_000_000, "idempotency_key": "bad-field-0001",
            "max_fee_sats": 1})
        self.err(400, "POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": True, "idempotency_key": "bad-bool-000001"})
        mainnet_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(0x999), "bc")
        e_net = self.err(400, "POST", "/v1/pay", tok, {
            "to_address": mainnet_addr, "amount_sats": 1000, "idempotency_key": "bad-net-000001"})
        self.assertEqual(e_net["code"], "wrong_network_address")

        amount = 300_000_000
        p = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": amount, "idempotency_key": "ext-pay-000001",
            "note": "adapter schnorr test"})
        self.assertEqual(p["status"], "pending_approval")
        auth_id = p["authorization_id"]
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], start_bal)

        # Model cannot self-approve or execute before approval.
        self.err(403, "POST", "/admin/authorizations/decision", tok,
                 {"authorization_id": auth_id, "decision": "approved"})
        self.err(409, "POST", "/v1/pay", tok,
                 {"authorization_id": auth_id, "idempotency_key": "ext-exec-000001"})

        dec = self.ok("POST", "/admin/authorizations/decision", self.admin_tok,
                      {"authorization_id": auth_id, "decision": "approved"})
        self.assertEqual(dec["state"], "approved")
        self.assertEqual(dec["intent_digest"], p["intent_digest"])

        ex = self.ok("POST", "/v1/pay", tok,
                     {"authorization_id": auth_id, "idempotency_key": "ext-exec-000001"})
        self.assertEqual(ex["status"], "executed")
        self.assertEqual(ex["confirmations"], 0)
        txid = ex["txid"]
        fee = ex["fee_sats"]
        self.assertGreater(fee, 0)
        expected_bal = start_bal - amount - fee
        self.assertEqual(ex["balance_sats"], expected_bal)
        self.assertEqual(ex["balance_sats"], self.ledger.get_account(aid)["balance_sats"])

        # Adapter mempool / gettxout / confirmation views agree with Core.
        self.assertTrue(self.chain.mempool_has(txid))
        self.assertEqual(self.chain.tx_confirmations(txid), 0)
        self.assertTrue(self.chain.tx_in_known_wallet(txid))
        self.assertIsNone(self.chain.tx_confirmations("ab" * 32))
        self.assertFalse(self.chain.mempool_has("ab" * 32))

        raw_hex = self.node.rpc("getrawtransaction", [txid, False])
        tx = coin.parse_tx(bytes.fromhex(raw_hex))
        self.assertEqual(tx.txid_hex(), txid)
        # SegWit txid excludes witness; stored prepared tx bytes match node raw tx bytes exactly.
        prow = self.ledger.db().execute(
            "SELECT tx_hex FROM prepared_payouts WHERE txid=?", (txid,)).fetchone()
        self.assertIsNotNone(prow)
        self.assertEqual(dict(prow)["tx_hex"], raw_hex)
        paid_to_dest = sum(o.value_sats for o in tx.vout if o.script_pubkey == to_spk)
        self.assertEqual(paid_to_dest, amount)
        # Spending input prevouts are absent with mempool view, still present on chain before mining.
        in0 = tx.vin[0]
        prev_txid = in0.prev_txid_le[::-1].hex()
        self.assertIsNone(self.chain.gettxout(prev_txid, in0.vout, include_mempool=True))
        self.assertIsNotNone(self.chain.gettxout(prev_txid, in0.vout, include_mempool=False))

        # Mine 1 block -> first spend confirmed, change confirmed, not double-credited.
        self.node.mine(1, address=self.miner_addr)
        self.assertGreaterEqual(self.chain.tx_confirmations(txid), 1)
        self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], expected_bal)

        # Direct auto-withdrawal path now works because auto limit is set AND change UTXO is confirmed
        # (regression check for service.py reading get_account's max_external_auto_sats column).
        self.ok("POST", "/admin/limits", self.admin_tok, {
            "account_id": aid, "max_external_auto_sats": 400_000_000})
        direct = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 100_000_000, "idempotency_key": "direct-pay-00001"})
        self.assertEqual(direct["status"], "executed")
        self.assertTrue(self.chain.mempool_has(direct["txid"]))

        self.node.mine(1, address=self.miner_addr)
        self.assertGreaterEqual(self.chain.tx_confirmations(direct["txid"]), 1)
        solv = self.ok("GET", "/admin/solvency", self.admin_tok)
        self.assertTrue(solv["solvency_ok"], solv)
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"],
                         expected_bal - 100_000_000 - direct["fee_sats"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

        # Limit boundary tests on a separate account (funded with fresh confirmed UTXO):
        # amount == limit executes directly; amount == limit + 1 stays pending_approval.
        bal_aid_before = self.ledger.get_account(aid)["balance_sats"]
        aid2 = self.create_acct("spend-limit-bounds")
        self.fund_account_onchain(aid2, 1_000_000_000, mine=True)
        self.ok("POST", "/admin/limits", self.admin_tok, {
            "account_id": aid2, "max_external_auto_sats": 50_000_000})
        tok2 = self.token_for(aid2)
        b_eq = self.ok("POST", "/v1/pay", tok2, {
            "to_address": to_addr, "amount_sats": 50_000_000, "idempotency_key": "bound-eq-000001"})
        self.assertEqual(b_eq["status"], "executed")
        bal2_after_eq = self.ledger.get_account(aid2)["balance_sats"]
        b_gt = self.ok("POST", "/v1/pay", tok2, {
            "to_address": to_addr, "amount_sats": 50_000_001, "idempotency_key": "bound-gt-000001"})
        self.assertEqual(b_gt["status"], "pending_approval")
        self.assertEqual(self.ledger.get_account(aid2)["balance_sats"], bal2_after_eq)
        # Another account's limit changes never affect account 1.
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], bal_aid_before)

    def test_04_csv_cltv_vault_timelock_consensus_and_keystore_signing(self) -> None:
        aid = self.create_acct("vault-leaf-key")
        other_aid = self.create_acct("vault-other-key")
        acct = self.ledger.get_account(aid, include_enc=True)
        other_acct = self.ledger.get_account(other_aid, include_enc=True)
        x_hex = acct["pubkey_xonly"]
        lock_blocks = 12

        vault = self.chain.csv_vault(x_hex, lock_blocks)
        # Track vault script in adapter's watch-only wallet so tx_confirmations can see spends of it.
        self.chain.track_address(vault.address, label="csv-vault-leaf", scan_timestamp=1)
        self.assertEqual(self.chain.csv_vault_address(x_hex, lock_blocks), vault.address)
        self.assertEqual(vault.address,
                         coin.csv_vault_info(bytes.fromhex(x_hex), lock_blocks, hrp="bcrt").address)

        amount = 50_000_000
        fund_txid = self.node.rpc("sendtoaddress", [vault.address, self.chain.from_base_units(amount)],
                                  wallet=self.hw_wallet)
        vout_idx, val = self.find_outpoint_for_spk(fund_txid, vault.script_pubkey.hex())
        self.assertEqual(val, amount)
        self.node.mine(1, address=self.miner_addr)
        outpoint = f"{fund_txid}:{vout_idx}"

        dest_addr, dest_spk = self.ext_recipient_address()
        fee = 2000
        plan = self.chain.plan_csv_vault_spend(
            clawback_pubkey_xonly=x_hex, lock_blocks=lock_blocks, outpoint=outpoint,
            destination_address=dest_addr, fee_sats=fee)
        self.assertEqual(plan.prevout.value_sats, amount)
        self.assertEqual(plan.tx.vin[0].sequence, lock_blocks)
        self.assertEqual(plan.sighash_digest,
                         coin.taproot_sighash(plan.tx, 0, [plan.prevout], leaf_hash=vault.leaf_hash,
                                              sighash_type=coin.SIGHASH_DEFAULT))

        tx_hex = self.chain.sign_csv_vault_with_keystore(
            plan, keystore=self.ks, account_id=aid, pubkey_xonly_hex=x_hex, enc_key=acct["enc_key"],
            expected_destination_address=dest_addr, max_fee_sats=fee)
        signed_tx = coin.parse_tx(bytes.fromhex(tx_hex))
        self.assertEqual(signed_tx.txid_hex(), plan.tx.txid_hex())
        self.assertEqual((signed_tx.weight() + 3) // 4, plan.vsize,
                         "planned vsize must equal exact script-path witness vsize")

        # 1) Pre-maturity: real Core mempool rejects with non-BIP68-final, adapter broadcast rejects definitively.
        acc_early = self.chain.test_mempool_accept(tx_hex)
        self.assertFalse(acc_early["allowed"])
        self.assertIn("non-BIP68-final", acc_early["reject_reason"] or "")
        with self.assertRaises(TreasuryError) as c_early:
            self.chain.broadcast_tx(tx_hex, plan.tx.txid_hex())
        self.assertEqual(c_early.exception.code, "broadcast_rejected")
        self.assertFalse(self.chain.mempool_has(plan.tx.txid_hex()))
        self.assertIsNone(self.chain.tx_confirmations(plan.tx.txid_hex()))
        self.assertIsNotNone(self.chain.gettxout(fund_txid, vout_idx))

        # Local owner binding & signature checks fail closed without hitting chain.
        with self.assertRaises(TreasuryError) as c_owner:
            self.chain.sign_csv_vault_with_keystore(
                plan, keystore=self.ks, account_id=other_aid,
                pubkey_xonly_hex=other_acct["pubkey_xonly"], enc_key=other_acct["enc_key"],
                expected_destination_address=dest_addr, max_fee_sats=fee)
        self.assertEqual(c_owner.exception.code, "vault_key_owner_mismatch")
        bad_sig = bytearray(coin.parse_tx(bytes.fromhex(tx_hex)).witnesses[0][0])
        bad_sig[-1] ^= 1
        with self.assertRaises(TreasuryError) as c_sig:
            self.chain.finalize_csv_vault_spend(plan, bytes(bad_sig))
        self.assertEqual(c_sig.exception.code, "vault_signature_invalid")

        # Live plan to wrong independent expected destination rejected by policy at adapter boundary.
        with self.assertRaises(TreasuryError) as c_pol:
            self.chain.sign_csv_vault_with_keystore(
                plan, keystore=self.ks, account_id=aid,
                pubkey_xonly_hex=x_hex, enc_key=acct["enc_key"],
                expected_destination_address=self.ext_recipient_address()[0], max_fee_sats=fee)
        self.assertEqual(c_pol.exception.code, "vault_destination_mismatch")

        # Sequence disable flag bypasses BIP-68, so adapter planner refuses it; construct raw signed
        # tx directly to prove Bitcoin Script CSV itself still rejects at Core consensus.
        tx_dis = coin.Tx(
            version=2,
            vin=[coin.TxIn(bytes.fromhex(fund_txid)[::-1], vout_idx, b"",
                           coin.CSV_SEQUENCE_DISABLE_FLAG | lock_blocks)],
            vout=[coin.TxOut(amount - fee, dest_spk)], locktime=0)
        digest_dis = coin.taproot_sighash(tx_dis, 0, [plan.prevout], leaf_hash=vault.leaf_hash,
                                         sighash_type=coin.SIGHASH_DEFAULT)
        sig_dis = self.ks.sign_schnorr(aid, x_hex, acct["enc_key"], digest_dis)
        tx_dis.witnesses = [coin.csv_clawback_witness_signature_stack(sig_dis, vault)]
        tx_hex_dis = tx_dis.serialize(include_witness=True).hex()
        acc_dis = self.chain.test_mempool_accept(tx_hex_dis)
        self.assertFalse(acc_dis["allowed"], acc_dis)
        dis_text = f"{acc_dis.get('reject_reason')} {acc_dis.get('reject_details')}".lower()
        self.assertIn("locktime", dis_text, acc_dis)
        self.assertNotIn("non-BIP68-final", acc_dis["reject_reason"] or "")

        # Wrong-leaf-key signature signed by another treasury account -> fails script CHECKSIG after maturity.
        wrong_sig = self.ks.sign_schnorr(other_aid, other_acct["pubkey_xonly"],
                                        other_acct["enc_key"], plan.sighash_digest)
        wrong_wit = coin.csv_clawback_witness_signature_stack(wrong_sig, plan.vault)
        wrong_tx = coin.Tx(version=plan.tx.version, vin=list(plan.tx.vin), vout=list(plan.tx.vout),
                           locktime=0, witnesses=[wrong_wit])
        wrong_hex = wrong_tx.serialize(include_witness=True).hex()

        # 2) Mine past CSV lock -> mature spend accepted & mined; wrong key & disable-flag still rejected.
        self.node.mine(lock_blocks + 2, address=self.miner_addr)
        # Mature dust-value variant (sequence locks now satisfied): node mempool policy rejects dust.
        plan_dust = self.chain.plan_csv_vault_spend(
            clawback_pubkey_xonly=x_hex, lock_blocks=lock_blocks, outpoint=outpoint,
            destination_address=dest_addr, fee_sats=amount - 1)
        tx_hex_dust = self.chain.sign_csv_vault_with_keystore(
            plan_dust, keystore=self.ks, account_id=aid,
            pubkey_xonly_hex=x_hex, enc_key=acct["enc_key"],
            expected_destination_address=dest_addr, max_fee_sats=amount - 1)
        acc_dust = self.chain.test_mempool_accept(tx_hex_dust)
        self.assertFalse(acc_dust["allowed"], acc_dust)
        dust_text = f"{acc_dust.get('reject_reason')} {acc_dust.get('reject_details')}".lower()
        self.assertIn("dust", dust_text, acc_dust)
        acc_wrong_mature = self.chain.test_mempool_accept(wrong_hex)
        self.assertFalse(acc_wrong_mature["allowed"], acc_wrong_mature)
        wrong_text = f"{acc_wrong_mature.get('reject_reason')} {acc_wrong_mature.get('reject_details')}".lower()
        self.assertTrue(any(k in wrong_text for k in ("script", "sig", "schnorr", "mandatory")), acc_wrong_mature)
        self.assertFalse(self.chain.test_mempool_accept(tx_hex_dis)["allowed"])
        acc_mature = self.chain.test_mempool_accept(tx_hex)
        self.assertTrue(acc_mature["allowed"], acc_mature)
        got_txid = self.chain.broadcast_tx(tx_hex, plan.tx.txid_hex())
        self.assertEqual(got_txid, signed_tx.txid_hex())
        self.assertTrue(self.chain.mempool_has(got_txid))
        self.assertEqual(self.chain.tx_confirmations(got_txid), 0)

        self.node.mine(1, address=self.miner_addr)
        conf = self.chain.tx_confirmations(got_txid)
        self.assertIsNotNone(conf, "tracked vault spend should be indexed by watch wallet once confirmed")
        self.assertGreaterEqual(conf, 1)
        verbose_tx = self.node.rpc("getrawtransaction", [got_txid, True])
        self.assertGreaterEqual(int(verbose_tx["confirmations"]), 1)
        self.assertIsNone(self.chain.gettxout(fund_txid, vout_idx))
        dest_out = self.chain.gettxout(got_txid, 0)
        self.assertIsNotNone(dest_out)
        self.assertEqual(dest_out["value_sats"], amount - fee)
        self.assertEqual(dest_out["script_pubkey_hex"], dest_spk.hex())
        # Idempotent re-broadcast of an already-confirmed identical tx is treated as success.
        self.assertEqual(self.chain.broadcast_tx(tx_hex, got_txid), got_txid)

        # Nonexistent vault outpoint cannot even produce a plan.
        with self.assertRaises(TreasuryError) as c_missing:
            self.chain.plan_csv_vault_spend(
                clawback_pubkey_xonly=x_hex, lock_blocks=lock_blocks,
                outpoint=f"{fund_txid}:{vout_idx}", destination_address=dest_addr, fee_sats=fee)
        self.assertEqual(c_missing.exception.code, "vault_utxo_missing")

    def test_05_mempool_double_spend_rejected_original_mines(self) -> None:
        aid = self.create_acct("ds-leaf")
        acct = self.ledger.get_account(aid, include_enc=True)
        x_hex = acct["pubkey_xonly"]
        lock_blocks = 2
        vault = self.chain.csv_vault(x_hex, lock_blocks)
        self.chain.track_address(vault.address, label="csv-ds-vault", scan_timestamp=1)
        fund_txid = self.node.rpc("sendtoaddress", [vault.address, self.chain.from_base_units(10_000_000)],
                                  wallet=self.hw_wallet)
        vout_idx, _ = self.find_outpoint_for_spk(fund_txid, vault.script_pubkey.hex())
        self.node.mine(lock_blocks + 3, address=self.miner_addr)
        outpoint = f"{fund_txid}:{vout_idx}"

        addr_a, _ = self.ext_recipient_address()
        addr_b, _ = self.ext_recipient_address()
        plan_a = self.chain.plan_csv_vault_spend(
            clawback_pubkey_xonly=x_hex, lock_blocks=lock_blocks, outpoint=outpoint,
            destination_address=addr_a, fee_sats=2000)
        plan_b = self.chain.plan_csv_vault_spend(
            clawback_pubkey_xonly=x_hex, lock_blocks=lock_blocks, outpoint=outpoint,
            destination_address=addr_b, fee_sats=3000)
        tx_a = self.chain.sign_csv_vault_with_keystore(
            plan_a, keystore=self.ks, account_id=aid, pubkey_xonly_hex=x_hex, enc_key=acct["enc_key"],
            expected_destination_address=addr_a, max_fee_sats=2000)
        tx_b = self.chain.sign_csv_vault_with_keystore(
            plan_b, keystore=self.ks, account_id=aid, pubkey_xonly_hex=x_hex, enc_key=acct["enc_key"],
            expected_destination_address=addr_b, max_fee_sats=3000)
        id_a, id_b = plan_a.tx.txid_hex(), plan_b.tx.txid_hex()
        self.assertNotEqual(id_a, id_b)

        self.assertEqual(self.chain.broadcast_tx(tx_a, id_a), id_a)

        # BIP-125 mempool rule: while tx_a is unconfirmed and RBF-signaling (sequence=2 < 0xfffffffe),
        # a higher-fee competing spend IS mempool-policy-allowed as a replacement candidate.
        acc_b_rbf = self.chain.test_mempool_accept(tx_b)
        self.assertTrue(acc_b_rbf["allowed"], acc_b_rbf)
        self.assertTrue(self.chain.mempool_has(id_a), "testmempoolaccept must not mutate mempool")

        # Mine original spend tx_a into a block: now tx_b is a confirmed double-spend and MUST be rejected.
        self.node.mine(1, address=self.miner_addr)
        acc_b = self.chain.test_mempool_accept(tx_b)
        self.assertFalse(acc_b["allowed"], acc_b)
        self.assertTrue(acc_b["reject_reason"])
        with self.assertRaises(TreasuryError) as c_db:
            self.chain.broadcast_tx(tx_b, id_b)
        self.assertEqual(c_db.exception.code, "broadcast_rejected")
        self.assertGreaterEqual(self.chain.tx_confirmations(id_a), 1)
        self.assertFalse(self.chain.mempool_has(id_b))
        self.assertIsNone(self.chain.tx_confirmations(id_b))
        self.assertIsNone(self.chain.gettxout(fund_txid, vout_idx))

    def test_06_uncertain_broadcast_failure_keeps_locks_and_recovers_exact_tx(self) -> None:
        start_bal = 100_000_000
        aid = self.create_acct("recover-adapter")
        self.fund_account_onchain(aid, start_bal, mine=True)
        self.ok("POST", "/admin/limits", self.admin_tok, {
            "account_id": aid, "max_external_auto_sats": 50_000_000})
        tok = self.token_for(aid)
        to_addr, _ = self.ext_recipient_address()

        real_broadcast = self.chain.broadcast_tx
        seen_tx_hex: list[str] = []

        def fake_unreachable(tx_hex: str, expected_txid: str | None = None) -> str:
            seen_tx_hex.append(tx_hex)
            raise TreasuryError("chain_rpc_unreachable", "simulated transport timeout before send", status=503)

        self.chain.broadcast_tx = fake_unreachable  # type: ignore[method-assign]
        err = self.err(503, "POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 20_000_000, "idempotency_key": "uncertain-000001"})
        self.assertEqual(err["code"], "payout_outcome_uncertain")
        row = self.ledger.find_payout_by_idem(aid, "uncertain-000001")
        self.assertIsNotNone(row)
        self.assertEqual(row["status"], "prepared")
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], start_bal)
        self.assertEqual(len(seen_tx_hex), 1)
        lost_txid = row["txid"]
        self.assertFalse(self.chain.mempool_has(lost_txid))

        # Restore real adapter broadcast -> recovery broadcasts the EXACT immutable tx_hex.
        self.chain.broadcast_tx = real_broadcast  # type: ignore[method-assign]
        recovered = self.svc.recover_unsettled_payouts()
        self.assertGreaterEqual(recovered, 1)
        row2 = self.ledger.find_payout_by_idem(aid, "uncertain-000001")
        self.assertEqual(row2["status"], "settled")
        self.assertEqual(row2["tx_hex"], seen_tx_hex[0])
        self.assertTrue(self.chain.mempool_has(lost_txid))
        new_bal = self.ledger.get_account(aid)["balance_sats"]
        self.assertLess(new_bal, start_bal)
        self.assertGreater(new_bal, start_bal - 20_000_000 - 100_000)

        self.node.mine(1, address=self.miner_addr)
        self.assertGreaterEqual(self.chain.tx_confirmations(lost_txid), 1)
        solv = self.ok("GET", "/admin/solvency", self.admin_tok)
        self.assertTrue(solv["solvency_ok"], solv)

    def test_07_hardware_psbt_topup_via_adapter_and_spoof_defense(self) -> None:
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        btc = self.chain.from_base_units(1_234_567)
        res = self.node.rpc("walletcreatefundedpsbt", [[], [{root_addr: btc}], 0, {"fee_rate": 2}],
                            wallet=self.hw_wallet)
        proc = self.node.rpc("walletprocesspsbt", [res["psbt"]], wallet=self.hw_wallet)
        self.assertTrue(proc["complete"])
        out = self.ok("POST", "/admin/psbt/import-signed", self.admin_tok,
                      {"psbt_base64": proc["psbt"], "max_fee_sats": 20_000, "min_pool_sats": 1_234_567})
        self.assertEqual(out["broadcast"]["pool_received_sats"], 1_234_567)
        self.assertTrue(self.chain.mempool_has(out["broadcast"]["txid"]))
        self.node.mine(1, address=self.miner_addr)
        self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 1_234_567)

        # Spoofed PSBT paying an external non-pool script only is refused and never enters mempool.
        evil_addr, _ = self.ext_recipient_address()
        evil_res = self.node.rpc("walletcreatefundedpsbt", [[], [{evil_addr: "0.01000000"}], 0, {"fee_rate": 2}],
                                 wallet=self.hw_wallet)
        evil_proc = self.node.rpc("walletprocesspsbt", [evil_res["psbt"]], wallet=self.hw_wallet)
        st, data = self.req("POST", "/admin/psbt/import-signed", self.admin_tok,
                            {"psbt_base64": evil_proc["psbt"], "max_fee_sats": 20_000,
                             "min_pool_sats": 1_000_000})
        self.assertEqual(st, 400, data)
        self.assertEqual(data["error"]["code"], "topup_unexpected_output")


@unittest.skipUnless(HAS_BITCOIND, "bitcoind not installed")
class CustomChainAdapterCliSubprocessTests(unittest.TestCase):
    def test_treasuryd_cli_chain_adapter_custom_and_sigterm(self) -> None:
        node = RegtestNode()
        tmp = tempfile.mkdtemp(prefix="tr-cli-custom-")
        proc: subprocess.Popen | None = None
        logf = None
        try:
            node.create_wallet("miner")
            node.mine(110, wallet="miner")
            db_path = os.path.join(tmp, "prod.db")
            mk_path = os.path.join(tmp, "master.key")
            admin_tok_file = os.path.join(tmp, "admin.tok")
            sock = f"/tmp/trd-custom-cli-{uuid.uuid4().hex[:6]}.sock"

            init_p = subprocess.run([
                os.path.join(_ROOT, "bin/treasuryctl"), "init",
                "--db", db_path, "--generate-master-key", mk_path,
                "--out-admin-token-file", admin_tok_file, "--network", "regtest",
            ], capture_output=True, text=True, timeout=30)
            self.assertEqual(init_p.returncode, 0, init_p.stdout + init_p.stderr)
            self.assertEqual(stat.S_IMODE(os.stat(mk_path).st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(os.stat(admin_tok_file).st_mode), 0o600)

            logf = open(os.path.join(tmp, "daemon.log"), "w+b")
            proc = subprocess.Popen([
                os.path.join(_ROOT, "bin/treasuryd"), "serve",
                "--db", db_path, "--master-key-file", mk_path,
                "--socket", sock, "--allow-tmp-socket",
                "--network", "regtest", "--chain-adapter", "custom",
                "--currency-unit-label", "unit",
                "--rpc-port", str(node.rpc_port),
                "--rpc-user", node.rpc_user, "--rpc-password", node.rpc_password,
                "--watch-wallet", "tw-custom-cli-watch",
            ], stdout=logf, stderr=logf)

            deadline = time.time() + 20
            up = False
            while time.time() < deadline:
                if proc.poll() is not None:
                    logf.seek(0)
                    self.fail(f"treasuryd --chain-adapter custom exited early: "
                              f"{logf.read().decode(errors='replace')}")
                if os.path.exists(sock):
                    try:
                        h = http_call(sock, None, "GET", "/v1/health")
                        if h["audit_ok"]:
                            self.assertEqual(h["chain"], "regtest")
                            self.assertEqual(h["network"], "regtest")
                            self.assertTrue(h["solvency_ok"])
                            self.assertIn("currency", h)
                            self.assertEqual(h["currency"]["unit_label"], "unit")
                            up = True
                            break
                    except TreasuryError:
                        pass
                time.sleep(0.1)
            self.assertTrue(up, "treasuryd custom adapter socket did not become healthy")

            admin_tok = Path(admin_tok_file).read_text(encoding="utf-8").strip()
            root_j = http_call(sock, admin_tok, "GET", "/admin/root-address")
            root_addr = root_j["taproot_address"]
            node.rpc("sendtoaddress", [root_addr, "0.05000000"], wallet="miner")
            node.mine(1, wallet="miner")
            sync_j = http_call(sock, admin_tok, "POST", "/admin/sync", {})
            self.assertEqual(sync_j["liabilities_sats"], 5_000_000)
            self.assertEqual(sync_j["credited_sats_total"], 5_000_000)

            # Clean SIGTERM shutdown -> exit 0 and socket unlinked.
            proc.send_signal(signal.SIGTERM)
            self.assertEqual(proc.wait(timeout=15), 0)
            self.assertFalse(os.path.exists(sock))
        finally:
            if proc is not None and proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)
            if logf is not None:
                logf.close()
            node.stop()
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
