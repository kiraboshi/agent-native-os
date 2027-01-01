"""Offline unit tests for TreasuryService payout fee/change, auto-limit, and idempotency.

Uses a real ``Ledger`` + ``KeyStore`` + ``HotPoolSigner`` (real secp256k1 PSBT signing
and policy verification) against an in-memory UTXO chain simulator — no bitcoind
required and never skipped.
"""

from __future__ import annotations

import os
import shutil
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor

from treasury import coin
from treasury.errors import TreasuryError
from treasury.keystore import KeyStore
from treasury.ledger import ROOT_ACCOUNT_ID, Ledger
from treasury.service import TreasuryService
from treasury.signers import HotPoolSigner


class FakeMemChain:
    """Minimal in-memory UTXO chain with exact integer satoshis and simulated mempool."""

    def __init__(self, hrp: str = "bcrt") -> None:
        self.hrp = hrp
        self.network = "regtest"
        self.chain_rpc_name = "regtest"
        self.utxos: dict[str, dict] = {}
        self.mempool: set[str] = set()
        self.confirmed_txids: set[str] = set()
        self.broadcasts: list[str] = []
        self.tip = 200

    def assert_chain(self) -> dict:
        return {"chain": "regtest", "blocks": self.tip}

    def ensure_watch_wallet(self) -> None:
        return None

    def track_address(self, address: str, label: str | None = None, scan_timestamp: int | None = None) -> None:
        _ = (address, label, scan_timestamp)

    def sync_tracked_addresses(self, mapping: dict) -> None:
        _ = mapping

    def seed_utxo(self, address: str, value_sats: int, tag: str) -> str:
        spk_hex = coin.address_to_scriptpubkey(address, self.hrp).hex()
        txid = (tag * 32)[:64]
        op = f"{txid}:0"
        self.utxos[op] = {
            "outpoint": op, "txid": txid, "vout": 0, "value_sats": int(value_sats),
            "script_pubkey_hex": spk_hex, "address": address, "confirmations": 1,
        }
        self.confirmed_txids.add(txid)
        return op

    def list_tracked_utxos(self, tracked_scripts, include_unconfirmed: bool = True):
        tracked = set(tracked_scripts)
        out = [dict(u) for u in self.utxos.values()
               if u["script_pubkey_hex"] in tracked and (include_unconfirmed or u["confirmations"] >= 1)]
        return out, self.tip

    def gettxout(self, txid: str, vout: int, include_mempool: bool = True):
        u = self.utxos.get(f"{txid}:{vout}")
        if u is None:
            return None
        return {"value_sats": int(u["value_sats"]), "script_pubkey_hex": u["script_pubkey_hex"]}

    def test_mempool_accept(self, raw_hex: str) -> dict:
        _ = raw_hex
        return {"allowed": True, "reject_reason": None}

    def broadcast_tx(self, tx_hex: str, expected_txid: str | None = None) -> str:
        tx = coin.parse_tx(bytes.fromhex(tx_hex))
        txid = tx.txid_hex()
        if expected_txid is not None and txid != expected_txid:
            raise ValueError("unexpected txid")
        for tin in tx.vin:
            op = f"{tin.prev_txid_le[::-1].hex()}:{tin.vout}"
            self.utxos.pop(op, None)
        for i, o in enumerate(tx.vout):
            op = f"{txid}:{i}"
            self.utxos[op] = {
                "outpoint": op, "txid": txid, "vout": i, "value_sats": int(o.value_sats),
                "script_pubkey_hex": o.script_pubkey.hex(), "address": "", "confirmations": 0,
            }
        self.mempool.add(txid)
        self.broadcasts.append(tx_hex)
        return txid

    def mempool_has(self, txid: str) -> bool:
        return txid in self.mempool

    def tx_confirmations(self, txid: str):
        if txid in self.mempool:
            return 0
        if txid in self.confirmed_txids:
            return 1
        return None

    def tx_in_known_wallet(self, txid: str) -> bool:
        return txid in self.mempool or txid in self.confirmed_txids

    def mine(self) -> None:
        self.confirmed_txids |= self.mempool
        self.mempool.clear()
        for u in self.utxos.values():
            u["confirmations"] = 1
        self.tip += 1


class TreasuryServiceOfflineTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.mkdtemp(prefix="tr-svc-off-")
        self.ks = KeyStore(os.urandom(32))
        self.clock_val = time.time()
        self.ledger = Ledger(os.path.join(self.tmpdir, "bank.db"), keystore=self.ks,
                             clock=lambda: self.clock_val)
        self.chain = FakeMemChain()
        self.signer = HotPoolSigner(self.ks, lambda aid, inc=True: self.ledger.get_account(aid, include_enc=inc))
        self.svc = TreasuryService(ledger=self.ledger, chain=self.chain, signer=self.signer)
        self.dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(202020), "bcrt")
        self.dest_spk = coin.address_to_scriptpubkey(self.dest_addr, "bcrt")

    def tearDown(self) -> None:
        self.ledger.close()
        shutil.rmtree(self.tmpdir, ignore_errors=True)

    def assertTreasuryErr(self, code: str, fn, *args, **kwargs) -> TreasuryError:
        with self.assertRaises(TreasuryError) as cm:
            fn(*args, **kwargs)
        self.assertEqual(cm.exception.code, code,
                         f"expected {code}, got {cm.exception.code}: {cm.exception.message}")
        return cm.exception

    def test_one_output_payout_exact_miner_fee_no_phantom_change_offline(self) -> None:
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        self.chain.seed_utxo(root_addr, 10_000, "11")
        self.svc.sync_pool()
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 10_000)

        # Exact review repro: 1 input of 10_000, amount 9_700, fee_rate 2 -> dust change folds into fee.
        built = self.svc._build_payout_unlocked(amount_sats=9_700, to_spk=self.dest_spk,
                                                max_fee_sats=1_896, fee_rate=2)
        tx = coin.parse_tx(bytes.fromhex(built["tx_hex"]))
        self.assertEqual(len(tx.vout), 1)
        self.assertEqual(tx.vout[0].value_sats, 9_700)
        self.assertEqual(tx.vout[0].script_pubkey, self.dest_spk)
        self.assertEqual(built["change_sats"], 0)
        self.assertEqual(built["change_outputs"], [])
        self.assertEqual(built["fee_sats"], 300)  # 10_000 - 9_700 actual miner fee (not ~222)
        self.assertEqual(built["vsize"], 111)
        self.assertEqual(sum(o.value_sats for o in tx.vout) + built["fee_sats"], 10_000)

        # Full direct payout path (also exercises auto_external_limit_sats on raw account row):
        # settle debits exact amount+fee and inserts NO phantom txid:1 change UTXO.
        self.ledger.update_account_limits_admin(account_id=ROOT_ACCOUNT_ID, max_external_auto_sats=20_000)
        res = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=9_700, idempotency_key="nochange-direct-01")
        self.assertEqual(res["status"], "executed")
        self.assertEqual(res["fee_sats"], 300)
        self.assertEqual(res["amount_sats"], 9_700)
        self.assertEqual(res["balance_sats"], 0)
        self.assertEqual(len(self.chain.broadcasts), 1)
        prepared = self.ledger.get_prepared_by_txid(res["txid"])
        self.assertEqual(prepared["status"], "settled")
        self.assertEqual(prepared["fee_sats"], 300)
        self.assertEqual(prepared["change_sats"], 0)
        self.assertEqual(prepared["change_outputs"], [])
        raw_onchain = coin.parse_tx(bytes.fromhex(self.chain.broadcasts[0]))
        self.assertEqual(len(raw_onchain.vout), 1)
        self.assertEqual(sum(o.value_sats for o in raw_onchain.vout) + res["fee_sats"], 10_000)

        # Idempotent replay with same key returns same txid and debits nothing more.
        again = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=9_700, idempotency_key="nochange-direct-01")
        self.assertEqual(again["txid"], res["txid"])
        self.assertEqual(again["balance_sats"], 0)
        self.assertEqual(len(self.chain.broadcasts), 1)

        # After mining and chain sync, zero liabilities and zero chain UTXOs: exact settled equilibrium.
        self.chain.mine()
        s = self.svc.sync_pool()
        self.assertTrue(s["settled_equilibrium"], s)
        self.assertTrue(s["full_reserve_backed"], s)
        self.assertEqual(s["unexplained_vanished_sats"], 0, s)
        self.assertEqual(s["unexplained_vanished_outpoints"], [])
        self.assertEqual(s["chain_utxo_sats"], 0)
        self.assertEqual(s["liabilities_sats"], 0)
        n_rows = self.ledger.db().execute(
            "SELECT COUNT(*) AS n FROM pool_utxos WHERE txid=?", (res["txid"],)).fetchone()["n"]
        self.assertEqual(n_rows, 0)
        self.assertTrue(self.ledger.solvency_snapshot()["solvency_ok"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_multi_input_one_output_and_two_output_change_conservation(self) -> None:
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        self.chain.seed_utxo(root_addr, 6_000, "21")
        self.chain.seed_utxo(root_addr, 4_200, "22")
        self.svc.sync_pool()
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 10_200)

        built = self.svc._build_payout_unlocked(amount_sats=9_800, to_spk=self.dest_spk,
                                                max_fee_sats=1_896, fee_rate=2)
        tx = coin.parse_tx(bytes.fromhex(built["tx_hex"]))
        self.assertEqual(len(tx.vin), 2)
        self.assertEqual(len(tx.vout), 1)
        self.assertEqual(built["change_sats"], 0)
        self.assertEqual(built["change_outputs"], [])
        self.assertEqual(built["fee_sats"], 400)  # 10_200 - 9_800
        self.assertEqual(sum(o.value_sats for o in tx.vout) + built["fee_sats"], 10_200)

        # Settle via full service direct path (auto limit enabled) and verify pool/solvency exact.
        self.ledger.update_account_limits_admin(account_id=ROOT_ACCOUNT_ID, max_external_auto_sats=200_000)
        res1 = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=9_800, idempotency_key="multi-in-1out-01")
        self.assertEqual(res1["status"], "executed")
        self.assertEqual(res1["fee_sats"], 400)
        self.assertEqual(res1["balance_sats"], 0)
        tx1 = coin.parse_tx(bytes.fromhex(self.chain.broadcasts[-1]))
        self.assertEqual(len(tx1.vout), 1)
        self.assertEqual(sum(o.value_sats for o in tx1.vout) + res1["fee_sats"], 10_200)

        # Now add a larger UTXO and make a 2-output payout (change to pool root address).
        self.chain.seed_utxo(root_addr, 500_000, "23")
        self.chain.mine()
        self.svc.sync_pool()
        before_bal = self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"]
        self.assertEqual(before_bal, 500_000)
        res2 = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=100_000, idempotency_key="two-out-change-01")
        self.assertEqual(res2["status"], "executed")
        tx2 = coin.parse_tx(bytes.fromhex(self.chain.broadcasts[-1]))
        self.assertEqual(len(tx2.vout), 2)
        self.assertEqual(tx2.vout[0].value_sats, 100_000)
        self.assertEqual(tx2.vout[1].script_pubkey.hex() != self.dest_spk.hex(), True)
        input_sum = sum(i["value_sats"] for i in self.ledger.get_prepared_by_txid(res2["txid"])["inputs"])
        self.assertEqual(sum(o.value_sats for o in tx2.vout) + res2["fee_sats"], input_sum)
        prepared2 = self.ledger.get_prepared_by_txid(res2["txid"])
        self.assertEqual(prepared2["change_sats"], tx2.vout[1].value_sats)
        self.assertEqual(len(prepared2["change_outputs"]), 1)
        self.assertEqual(prepared2["change_outputs"][0]["value_sats"], tx2.vout[1].value_sats)
        self.assertEqual(res2["balance_sats"], before_bal - 100_000 - res2["fee_sats"])

        self.chain.mine()
        s = self.svc.sync_pool()
        self.assertTrue(s["settled_equilibrium"], s)
        self.assertEqual(s["chain_utxo_sats"], s["liabilities_sats"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_pay_external_request_auto_external_limit_boundaries_and_sources(self) -> None:
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        self.chain.seed_utxo(root_addr, 5_000_000, "31")
        self.svc.sync_pool()

        # Default 0 -> approval required for any positive external amount.
        d0 = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=10_000, idempotency_key="auto-def-zero-01")
        self.assertEqual(d0["status"], "pending_approval")
        self.assertEqual(d0["fee_sats"], 0)
        self.assertEqual(len(self.chain.broadcasts), 0)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 5_000_000)

        # update_account_limits_admin sets raw max_external_auto_sats column on accounts row.
        self.ledger.update_account_limits_admin(account_id=ROOT_ACCOUNT_ID, max_external_auto_sats=100_000)
        above = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=100_001, idempotency_key="auto-above-00001")
        self.assertEqual(above["status"], "pending_approval")
        self.assertEqual(len(self.chain.broadcasts), 0)

        at = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=100_000, idempotency_key="auto-at-limit-01")
        self.assertEqual(at["status"], "executed")
        self.assertEqual(at["amount_sats"], 100_000)
        self.assertEqual(at["balance_sats"], 5_000_000 - 100_000 - at["fee_sats"])
        self.assertEqual(len(self.chain.broadcasts), 1)

        self.chain.mine()
        s1 = self.svc.sync_pool()
        self.assertTrue(s1["settled_equilibrium"], s1)
        self.assertEqual(s1["chain_utxo_sats"], s1["liabilities_sats"])

        below = self.svc.pay_external_request(
            caller_account_id=ROOT_ACCOUNT_ID, to_address=self.dest_addr,
            amount_sats=40_000, idempotency_key="auto-below-00001")
        self.assertEqual(below["status"], "executed")
        self.assertEqual(below["balance_sats"], at["balance_sats"] - 40_000 - below["fee_sats"])
        self.chain.mine()
        self.svc.sync_pool()  # confirm pool change so kid payout has a confirmed unlocked UTXO

        # create_admin_account / create_child_account max_external_auto_sats argument path.
        kid_info = self.ledger.create_admin_account(
            label="auto-kid", max_external_auto_sats=60_000, issue_token=False)
        kid = kid_info["account"]["account_id"]
        self.assertEqual(self.ledger.get_account(kid)["max_external_auto_sats"], 60_000)
        self.ledger.admin_allocate(parent_account_id=ROOT_ACCOUNT_ID, child_account_id=kid,
                                   amount_sats=300_000, idempotency_key="fund-auto-kid-01")
        kid_at = self.svc.pay_external_request(
            caller_account_id=kid, to_address=self.dest_addr,
            amount_sats=60_000, idempotency_key="kid-auto-at-001")
        self.assertEqual(kid_at["status"], "executed")
        kid_above = self.svc.pay_external_request(
            caller_account_id=kid, to_address=self.dest_addr,
            amount_sats=60_001, idempotency_key="kid-auto-above1")
        self.assertEqual(kid_above["status"], "pending_approval")

        self.chain.mine()
        s2 = self.svc.sync_pool()
        self.assertTrue(s2["settled_equilibrium"], s2)
        self.assertTrue(self.ledger.solvency_snapshot()["solvency_ok"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_pay_external_request_approval_idempotency_service_and_concurrent(self) -> None:
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        self.chain.seed_utxo(root_addr, 10_000_000, "41")
        self.svc.sync_pool()
        a = self.ledger.admin_allocate(
            parent_account_id=ROOT_ACCOUNT_ID, child_ref="svc-idem-a",
            amount_sats=5_000_000, idempotency_key="svc-idem-fund-01")["to_account_id"]

        kw = dict(caller_account_id=a, to_address=self.dest_addr,
                  amount_sats=500_000, idempotency_key="svc-approval-idem-01", note="ops budget")
        r1 = self.svc.pay_external_request(**kw)
        r2 = self.svc.pay_external_request(**kw)
        self.assertEqual(r2, r1)
        self.assertEqual(r1["status"], "pending_approval")
        self.assertEqual(r1["fee_sats"], 0)
        n_auth = lambda: int(self.ledger.db().execute(
            "SELECT COUNT(*) AS n FROM authorizations WHERE account_id=?", (a,)).fetchone()["n"])
        self.assertEqual(n_auth(), 1)

        # Concurrent initial creation with a fresh key: one authorization_id for all callers.
        barrier = threading.Barrier(6)
        conc_results: list = []
        lock = threading.Lock()

        def worker() -> None:
            barrier.wait(timeout=5)
            try:
                res = self.svc.pay_external_request(
                    caller_account_id=a, to_address=self.dest_addr,
                    amount_sats=250_000, idempotency_key="svc-approval-conc-01", note="conc")
                with lock:
                    conc_results.append(res)
            finally:
                self.ledger.close()

        with ThreadPoolExecutor(max_workers=6) as ex:
            futs = [ex.submit(worker) for _ in range(6)]
            for f in futs:
                f.result(timeout=15)
        self.assertEqual(len(conc_results), 6)
        self.assertEqual(len({r["authorization_id"] for r in conc_results}), 1)
        self.assertEqual(n_auth(), 2)

        events = [self.ledger.db().execute("SELECT body_json FROM audit_chain WHERE kind='event'").fetchall()]
        import json
        req_events = [e for rows in events for r in rows
                      if (e := json.loads(r["body_json"])["payload"]).get("type") == "authorization_requested"]
        self.assertEqual(len(req_events), 2)

        # Cached retry after approval / policy tightening returns original auth snapshot
        # (cache lookup runs before policy/avail/open-cap checks); response shape unchanged.
        self.ledger.decide_authorization(authorization_id=r1["authorization_id"], decision="approved")
        self.ledger.update_account_limits_admin(account_id=a, per_tx_limit_sats=10_000)
        r_after = self.svc.pay_external_request(**kw)
        self.assertEqual(r_after, r1)
        self.assertEqual(r_after["authorization_id"], r1["authorization_id"])
        self.assertEqual(r_after["intent_digest"], r1["intent_digest"])
        self.assertEqual(r_after["expires_at"], r1["expires_at"])
        self.assertEqual(self.ledger.get_authorization(r1["authorization_id"])["state"], "approved")
        self.assertEqual(n_auth(), 2)
        # Restore limit for conflict checks.
        self.ledger.update_account_limits_admin(account_id=a, per_tx_limit_sats=None)

        # Same key with different amount or different destination -> idempotency_conflict 409.
        other_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(303030), "bcrt")
        for over in ({"amount_sats": 500_001}, {"to_address": other_addr}):
            bad = dict(kw, **over)
            err = self.assertTreasuryErr("idempotency_conflict", self.svc.pay_external_request, **bad)
            self.assertEqual(err.status, 409)
        self.assertEqual(n_auth(), 2)
        self.assertTrue(self.ledger.verify_chain()["ok"])


if __name__ == "__main__":
    unittest.main()
