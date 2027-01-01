"""Live Bitcoin Core regtest + treasuryd UDS + CLI + real DSH plugin end-to-end tests.

Every bitcoind node is private, loopback-only (``-listen=0``), owned by a single
Python test process invocation, stopped and deleted in tearDown. Treasury watch
wallets are verified ``disable_private_keys=True``; an external ``hw-reserve``
wallet (private keys in Core, standing in for a SeedSigner/Keycard human wallet)
holds external funds and pays into Treasury.

Run:
    PYTHONPATH=src /usr/bin/python3 -m unittest discover -s src -p 'test_treasury_regtest.py' -v
"""

from __future__ import annotations

import base64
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
from pathlib import Path

_SRC = os.path.dirname(os.path.abspath(__file__))
if _SRC not in sys.path:
    sys.path.insert(0, _SRC)
_ROOT = os.path.dirname(_SRC)
if _ROOT not in sys.path:
    sys.path.insert(0, _ROOT)

from test_treasury_coin import HAS_BITCOIND, RegtestNode  # noqa: E402
from treasury import coin, psbt  # noqa: E402
from treasury.chain import BitcoindChain  # noqa: E402
from treasury.cli import _UDSHTTPConnection, http_call  # noqa: E402
from treasury.errors import TreasuryError  # noqa: E402
from treasury.keystore import KeyStore  # noqa: E402
from treasury.ledger import CLEARING_ACCOUNT_ID, ROOT_ACCOUNT_ID, Ledger  # noqa: E402
from treasury.server import start_server  # noqa: E402
from treasury.service import TreasuryService  # noqa: E402
from treasury.signers import HardwarePsbtAdapter, HotPoolSigner  # noqa: E402


@unittest.skipUnless(HAS_BITCOIND, "bitcoind not installed")
class LiveTreasuryRegtestBase(unittest.TestCase):
    node: RegtestNode
    hw_wallet: str = "hw-reserve"

    @classmethod
    def setUpClass(cls) -> None:
        cls.node = RegtestNode()
        cls.node.create_wallet(cls.hw_wallet)
        # Mine 110 blocks paying into external human wallet; first 101+ coinbases mature.
        cls.node.mine(115, wallet=cls.hw_wallet)
        cls.miner_addr = cls.node.wallet_address(cls.hw_wallet, "bech32m")

    @classmethod
    def tearDownClass(cls) -> None:
        cls.node.stop()

    def setUp(self) -> None:
        self.tmp = tempfile.mkdtemp(prefix="tr-e2e-")
        self.clock_val = time.time()
        self.watch_name = "tw-" + uuid.uuid4().hex[:10]
        self.ks = KeyStore(os.urandom(32))
        self.ledger = Ledger(os.path.join(self.tmp, "bank.db"), keystore=self.ks,
                             network_hrp="bcrt", network_name="regtest",
                             clock=lambda: self.clock_val)
        self.chain = BitcoindChain(
            rpc_host="127.0.0.1", rpc_port=self.node.rpc_port,
            rpc_user=self.node.rpc_user, rpc_password=self.node.rpc_password,
            network="regtest", watch_wallet=self.watch_name, timeout=30)
        self.signer = HotPoolSigner(self.ks, lambda aid, inc=True: self.ledger.get_account(aid, include_enc=inc))
        self.svc = TreasuryService(ledger=self.ledger, chain=self.chain, signer=self.signer)
        self.svc.initialize()
        self.admin_tok = self.ledger.issue_token(role="admin", label="test-admin")["token"]
        self.sock_path = f"/tmp/trd-{uuid.uuid4().hex[:8]}.sock"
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

    # ---------------- HTTP & chain helpers ----------------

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
        self.assertIsInstance(data.get("result"), dict)
        return data["result"]

    def err(self, expected_status: int, method: str, path: str, token: str | None = None,
            body: dict | None = None) -> dict:
        st, data = self.req(method, path, token, body)
        self.assertEqual(st, expected_status, f"{method} {path}: expected {expected_status}, got {st} {data}")
        self.assertFalse(data.get("ok"))
        return data["error"]

    def token_for(self, account_id: str) -> str:
        return self.ok("POST", "/admin/tokens", self.admin_tok, {"account_id": account_id})["token"]

    def mine_and_sync(self, n: int = 1) -> dict:
        self.node.mine(n, address=self.miner_addr)
        return self.ok("POST", "/admin/sync", self.admin_tok, {})

    def fund_account_onchain(self, account_id: str, sats: int, mine: bool = True) -> str:
        addr = self.ledger.public_account(account_id)["taproot_address"]
        btc = f"{sats // 100_000_000}.{sats % 100_000_000:08d}"
        txid = self.node.rpc("sendtoaddress", [addr, btc], wallet=self.hw_wallet)
        if mine:
            self.mine_and_sync(1)
        return txid

    def ext_recipient_address(self) -> tuple[str, bytes]:
        addr = self.node.wallet_address(self.hw_wallet, "bech32m")
        return addr, coin.address_to_scriptpubkey(addr, "bcrt")

class TreasuryHttpAndChainE2ETests(LiveTreasuryRegtestBase):
    def test_health_and_auth_boundaries(self) -> None:
        # Health is unauthenticated and exposes no balances/keys
        st, h = self.req("GET", "/v1/health")
        self.assertEqual(st, 200)
        self.assertTrue(h["ok"])
        self.assertTrue(h["result"]["audit_ok"])
        self.assertNotIn("accounts", h["result"])
        # Missing / garbage / token-as-model attempts
        self.assertEqual(self.err(401, "GET", "/v1/me")["code"], "unauthorized")
        self.assertEqual(self.err(401, "GET", "/v1/me", "tok_" + "x" * 43)["code"], "unauthorized")
        acct_id = self.ok("POST", "/admin/accounts", self.admin_tok, {"label": "n", "issue_token": False})["account"]["account_id"]
        tok = self.token_for(acct_id)
        self.assertEqual(self.err(403, "GET", "/admin/overview", tok)["code"], "forbidden")
        self.assertEqual(self.err(403, "POST", "/admin/tokens", tok, {"account_id": acct_id})["code"], "forbidden")
        self.assertEqual(self.err(403, "POST", "/admin/limits", tok, {"account_id": acct_id, "max_external_auto_sats": 999999999})["code"], "forbidden")
        self.assertEqual(self.err(403, "GET", "/v1/me", self.admin_tok)["code"], "account_token_required")
        # Unknown route and oversized body
        self.assertEqual(self.req("GET", "/v1/unknown", tok)[0], 404)
        _ = self.ok("GET", "/v1/me", tok)

    def test_recursive_tree_and_direct_child_rules_over_http(self) -> None:
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 200_000_000)
        root_view = self.ok("GET", "/v1/overview", self.admin_tok)
        self.assertEqual(root_view["solvency"]["accounting_identity_ok"], True)
        self.assertEqual(self.ledger.solvency_snapshot()["solvency_ok"], True)
        # Confirm treasury's watch wallet holds NO private keys
        wi = self.node.rpc("getwalletinfo", wallet=self.watch_name)
        self.assertFalse(wi["private_keys_enabled"])

        root_tok = self.token_for(ROOT_ACCOUNT_ID)
        me = self.ok("GET", "/v1/me", root_tok)
        self.assertEqual(me["account"]["balance_sats"], 200_000_000)
        self.assertEqual(me["account"]["auto_external_limit_sats"], 0)

        lead_res = self.ok("POST", "/v1/allocate", root_tok, {
            "child_ref": "lead", "amount_sats": 100_000_000, "idempotency_key": "tree-alloc-lead-01"})
        lead_id = lead_res["to_account_id"]
        self.assertEqual(lead_res["balance_sats"], 100_000_000)
        self.assertEqual(lead_res["parent_balance_sats"], 100_000_000)

        lead_tok = self.token_for(lead_id)
        r_id = self.ok("POST", "/v1/allocate", lead_tok, {
            "child_ref": "research", "amount_sats": 40_000_000, "idempotency_key": "tree-alloc-res-01"})["to_account_id"]
        rev_id = self.ok("POST", "/v1/allocate", lead_tok, {
            "child_ref": "review", "amount_sats": 30_000_000, "idempotency_key": "tree-alloc-rev-01"})["to_account_id"]
        res_tok = self.token_for(r_id)
        w1 = self.ok("POST", "/v1/allocate", res_tok, {
            "child_ref": "worker-1", "amount_sats": 15_000_000, "idempotency_key": "tree-w1-000001"})["to_account_id"]
        w2 = self.ok("POST", "/v1/allocate", res_tok, {
            "child_ref": "worker-2", "amount_sats": 10_000_000, "idempotency_key": "tree-w2-000001"})["to_account_id"]

        # Subtree isolation: w1 overview sees ONLY w1; lead overview sees lead subtree only (5 accts, no root)
        w1_tree = self.ok("GET", "/v1/subtree", self.token_for(w1))
        self.assertEqual([a["account_id"] for a in w1_tree["accounts"]], [w1])
        lead_tree = self.ok("GET", "/v1/subtree", lead_tok)
        self.assertEqual({a["account_id"] for a in lead_tree["accounts"]}, {lead_id, r_id, rev_id, w1, w2})
        self.assertEqual(lead_tree["total_balance_sats"], sum(a["balance_sats"] for a in lead_tree["accounts"]))

        w1_tok = self.token_for(w1)
        # w1 cannot allocate to its parent, its uncle, or its sibling
        for target in (r_id, rev_id, w2):
            self.err(403, "POST", "/v1/allocate", w1_tok, {
                "child_account_id": target, "amount_sats": 1000, "idempotency_key": "forbid-cross-" + target[-4:]})
        # w1 cannot allocate to non-existing child with create_missing=False
        self.err(404, "POST", "/v1/allocate", w1_tok, {
            "child_ref": "ghost-child", "amount_sats": 1000, "create_missing": False,
            "idempotency_key": "ghost-child-key-1"})
        # Spoofing fields rejected by strict body allowlists
        self.err(400, "POST", "/v1/allocate", w1_tok, {
            "account_id": ROOT_ACCOUNT_ID, "child_ref": "evil", "amount_sats": 1,
            "idempotency_key": "spoof-acct-00001"})
        self.err(400, "POST", "/v1/pay", w1_tok, {
            "to_account_id": r_id, "amount_sats": True, "idempotency_key": "bool-amt-00001"})
        self.err(400, "POST", "/v1/pay", w1_tok, {
            "to_account_id": r_id, "amount_sats": 1.5, "idempotency_key": "float-amt-0001"})
        self.err(400, "POST", "/v1/pay", w1_tok, {
            "to_account_id": r_id, "amount_sats": 10, "max_external_auto_sats": 99999,
            "idempotency_key": "limit-spoof-001"})
        # Wrong-network address (mainnet bc1p...) -> wrong_network_address
        mainnet_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(77777), "bc")
        err = self.err(400, "POST", "/v1/pay", w1_tok, {
            "to_address": mainnet_addr, "amount_sats": 1000, "idempotency_key": "wrong-hrp-00001"})
        self.assertEqual(err["code"], "wrong_network_address")

        # Conservation exact after tree activity
        snap = self.ledger.solvency_snapshot()
        self.assertTrue(snap["solvency_ok"], snap)
        self.assertEqual(snap["liabilities_sats"], 200_000_000)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_approval_gated_onchain_payout_settlement_and_replay(self) -> None:
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 100_000_000)
        agent_id = self.ok("POST", "/admin/allocate", self.admin_tok, {
            "parent_account_id": ROOT_ACCOUNT_ID, "child_ref": "payer-agent",
            "amount_sats": 2_000_000, "idempotency_key": "admin-fund-payer-1"})["to_account_id"]
        sibling_id = self.make_sibling_via_http(ROOT_ACCOUNT_ID, "sibling", 1_000_000)
        agent_tok = self.token_for(agent_id)
        sib_tok = self.token_for(sibling_id)

        to_addr, to_spk = self.ext_recipient_address()
        to_spk_hex = to_spk.hex()

        # Below/above limit: auto external limit is 0 so positive payout must pend approval
        p = self.ok("POST", "/v1/pay", agent_tok, {
            "to_address": to_addr, "amount_sats": 500_000, "idempotency_key": "ext-req-0000001",
            "note": "dataset fee"})
        self.assertEqual(p["status"], "pending_approval")
        auth_id = p["authorization_id"]
        self.assertRegex(auth_id, r"^auth_[0-9a-f]{32}$")
        self.assertEqual(self.ledger.get_account(agent_id)["balance_sats"], 2_000_000)

        # Model token cannot approve itself or list approvals
        self.err(403, "POST", "/admin/authorizations/decision", agent_tok,
                 {"authorization_id": auth_id, "decision": "approved"})
        self.err(403, "GET", "/admin/authorizations?state=pending_approval", agent_tok)

        # Execution before approval fails cleanly
        self.err(409, "POST", "/v1/pay", agent_tok,
                 {"authorization_id": auth_id, "idempotency_key": "ext-exec-before1"})

        dec = self.ok("POST", "/admin/authorizations/decision", self.admin_tok,
                      {"authorization_id": auth_id, "decision": "approved"})
        self.assertEqual(dec["state"], "approved")
        self.assertEqual(dec["intent_digest"], p["intent_digest"])
        self.assertEqual(self.ledger.public_account(agent_id)["reserved_sats"], dec["max_debit_sats"])

        # Cross-account authorization execution rejected
        self.err(403, "POST", "/v1/pay", sib_tok,
                 {"authorization_id": auth_id, "idempotency_key": "sib-steal-00001"})
        # Approved mode forbids amount/address overrides
        self.err(400, "POST", "/v1/pay", agent_tok,
                 {"authorization_id": auth_id, "idempotency_key": "override-000001",
                  "amount_sats": 1})
        # Reserved budget cannot be drained via internal transfer to sibling before execution!
        bal_now = self.ledger.get_account(agent_id)["balance_sats"]
        avail = self.ledger.public_account(agent_id)["available_sats"]
        self.assertEqual(avail, bal_now - dec["max_debit_sats"])
        self.err(409, "POST", "/v1/pay", agent_tok, {
            "to_account_id": sibling_id, "amount_sats": bal_now - 1000, "idempotency_key": "frontrun-000001"})

        # Proper execution broadcasts to mempool
        ex = self.ok("POST", "/v1/pay", agent_tok,
                     {"authorization_id": auth_id, "idempotency_key": "ext-exec-real-001"})
        self.assertEqual(ex["status"], "executed")
        txid = ex["txid"]
        self.assertEqual(ex["confirmations"], 0)
        self.assertGreater(ex["fee_sats"], 0)
        expected_new_bal = bal_now - 500_000 - ex["fee_sats"]
        self.assertEqual(ex["balance_sats"], expected_new_bal)

        # Verify exact on-chain payment output value and pool change script
        raw = self.node.rpc("getrawtransaction", [txid, False])
        tx = coin.parse_tx(bytes.fromhex(raw))
        paid_to_dest = sum(o.value_sats for o in tx.vout if o.script_pubkey == to_spk)
        self.assertEqual(paid_to_dest, 500_000)
        self.assertIsNotNone(self.chain.gettxout(txid, 0, include_mempool=True))

        # Replay retries (including different idempotency_key with already-used auth!) -> NO second tx
        r_again = self.ok("POST", "/v1/pay", agent_tok,
                          {"authorization_id": auth_id, "idempotency_key": "ext-exec-real-001"})
        self.assertEqual(r_again["txid"], txid)
        self.assertEqual(r_again["balance_sats"], expected_new_bal)
        # Auth is already 'used' (or bundle_active settled): a fresh attempt with new key is refused
        self.err(409, "POST", "/v1/pay", agent_tok,
                 {"authorization_id": auth_id, "idempotency_key": "ext-exec-second-key"})
        self.assertEqual(self.ledger.get_account(agent_id)["balance_sats"], expected_new_bal)

        # Mine and verify 1 confirmation + full-reserve equilibrium with change
        self.mine_and_sync(1)
        conf = self.chain.tx_confirmations(txid)
        self.assertGreaterEqual(conf, 1)
        solv = self.ok("GET", "/admin/solvency", self.admin_tok)
        self.assertTrue(solv["solvency_ok"], solv)
        self.assertTrue(self.ledger.verify_chain()["ok"])
        used = self.ok("GET", "/admin/authorizations?state=used", self.admin_tok)["authorizations"]
        self.assertIn(auth_id, [a["authorization_id"] for a in used])

    def make_sibling_via_http(self, parent_id: str, label: str, amt: int) -> str:
        return self.ok("POST", "/admin/allocate", self.admin_tok, {
            "parent_account_id": parent_id, "child_ref": label, "amount_sats": amt,
            "idempotency_key": f"admin-mk-{label}-{amt}"})["to_account_id"]

    def test_multi_account_utxo_consolidation_with_distinct_input_keys(self) -> None:
        # Fund root AND two separate accounts directly at their own Taproot addresses on chain.
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 8_000_000)
        a = self.make_sibling_via_http(ROOT_ACCOUNT_ID, "utxo-a", 1_000_000)
        b = self.make_sibling_via_http(ROOT_ACCOUNT_ID, "utxo-b", 1_000_000)
        # External deposit directly to a's and b's Taproot deposit addresses
        self.fund_account_onchain(a, 3_000_000)
        self.fund_account_onchain(b, 3_000_000)
        self.fund_account_onchain(a, 3_000_000)
        # Move additional internal budget from root to `a` so `a` has 10M ledger sats while pool UTXOs
        # sit across root's address (8M UTXO) and a's address (two 3M UTXOs).
        a_bal = self.ledger.get_account(a)["balance_sats"]
        self.assertEqual(a_bal, 7_000_000)  # 1M internal allocation + 6M two external deposits
        root_bal_before = self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"]
        self.ok("POST", "/v1/pay", self.token_for(ROOT_ACCOUNT_ID), {
            "to_account_id": a, "amount_sats": 3_000_000, "idempotency_key": "consol-int-topup-01"})
        self.assertEqual(self.ledger.get_account(a)["balance_sats"], 10_000_000)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], root_bal_before - 3_000_000)
        dest_addr, dest_spk = self.ext_recipient_address()
        p = self.ok("POST", "/v1/pay", self.token_for(a), {
            "to_address": dest_addr, "amount_sats": 9_000_000, "idempotency_key": "consol-ext-req-1"})
        self.ok("POST", "/admin/authorizations/decision", self.admin_tok,
                {"authorization_id": p["authorization_id"], "decision": "approved"})
        r = self.ok("POST", "/v1/pay", self.token_for(a), {
            "authorization_id": p["authorization_id"], "idempotency_key": "consol-ext-exec-1"})
        self.assertEqual(r["status"], "executed")
        tx = coin.parse_tx(bytes.fromhex(self.node.rpc("getrawtransaction", [r["txid"], False])))
        self.assertGreaterEqual(len(tx.vin), 2, "expected multi-input consolidation transaction")
        prepared = self.ledger.get_prepared_by_txid(r["txid"])
        distinct_scripts = {x["script_pubkey_hex"] for x in prepared["inputs"]}
        self.assertGreaterEqual(len(distinct_scripts), 2, "must spend UTXOs from at least 2 distinct account keys")
        self.mine_and_sync(1)
        # Sum check: exact amount reached recipient, total liabilities == chain UTXOs
        paid = sum(o.value_sats for o in tx.vout if o.script_pubkey == dest_spk)
        self.assertEqual(paid, 9_000_000)
        s = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertTrue(s["settled_equilibrium"], s)
        self.assertEqual(s["liabilities_sats"], s["chain_utxo_sats"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_broadcast_uncertain_timeout_and_recovery_exact_tx_hex(self) -> None:
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 20_000_000)
        aid = self.make_sibling_via_http(ROOT_ACCOUNT_ID, "uncertain", 2_000_000)
        tok = self.token_for(aid)
        to_addr, _ = self.ext_recipient_address()
        p = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 300_000, "idempotency_key": "uncertain-req-001"})
        self.ok("POST", "/admin/authorizations/decision", self.admin_tok,
                {"authorization_id": p["authorization_id"], "decision": "approved"})

        # Simulate: bitcoind accepted broadcast, then BOTH sendrawresponse and immediate mempool check fail
        # (network partition between treasuryd and node after broadcast).
        orig_broadcast = self.chain.broadcast_tx
        orig_mempool_has = self.chain.mempool_has
        seen_txids: list[str] = []

        def fake_broadcast(tx_hex: str, expected_txid: str | None = None) -> str:
            txid = orig_broadcast(tx_hex, expected_txid)
            seen_txids.append(txid)
            raise TreasuryError("chain_rpc_unreachable", "simulated post-broadcast network drop", status=503)

        self.chain.broadcast_tx = fake_broadcast  # type: ignore[method-assign]
        self.chain.mempool_has = lambda _t: False  # type: ignore[method-assign]
        st, resp = self.req("POST", "/v1/pay", tok,
                            {"authorization_id": p["authorization_id"], "idempotency_key": "uncertain-exec-01"})
        self.assertEqual(st, 503, resp)
        self.assertEqual(resp["error"]["code"], "payout_outcome_uncertain")
        self.assertEqual(len(seen_txids), 1)
        # Ledger not debited yet, tx locked in prepared_payouts
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], 2_000_000)
        unsettled = self.ledger.list_unsettled_payouts()
        self.assertEqual(len(unsettled), 1)
        assert_txid = unsettled[0]["txid"]

        # Restore transport -> model retries with SAME {authorization_id, idempotency_key}
        self.chain.broadcast_tx = orig_broadcast  # type: ignore[method-assign]
        self.chain.mempool_has = orig_mempool_has  # type: ignore[method-assign]
        ex = self.ok("POST", "/v1/pay", tok,
                     {"authorization_id": p["authorization_id"], "idempotency_key": "uncertain-exec-01"})
        self.assertEqual(ex["txid"], assert_txid)
        self.assertEqual(ex["status"], "executed")
        self.assertEqual(len(seen_txids), 1, "recovery must never construct or rebroadcast a new tx when already in mempool")
        # Simulate daemon restart from same DB file -> recovers nothing left unsettled
        self.mine_and_sync(1)
        s = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertTrue(s["settled_equilibrium"], s)

    def test_onchain_one_output_no_change_exact_fee_and_equilibrium(self) -> None:
        to_addr, to_spk = self.ext_recipient_address()
        root_tok = self.token_for(ROOT_ACCOUNT_ID)

        # Part A: default auto limit (0) -> human-approved flow isolates Fix 1 on live chain.
        # Fund 10_000 UTXO (selected first by value DESC) plus a 3_000 UTXO left untouched
        # so account balance also covers the conservative max_fee_sats approval cap.
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 10_000, mine=False)
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 3_000, mine=True)
        cands = self.ledger.list_available_pool_utxos(min_confirmations=1)
        self.assertEqual([u["value_sats"] for u in cands], [10_000, 3_000])
        p = self.ok("POST", "/v1/pay", root_tok, {
            "to_address": to_addr, "amount_sats": 9_700, "idempotency_key": "rt-nochange-req1"})
        self.assertEqual(p["status"], "pending_approval")
        self.ok("POST", "/admin/authorizations/decision", self.admin_tok,
                {"authorization_id": p["authorization_id"], "decision": "approved"})
        ex1 = self.ok("POST", "/v1/pay", root_tok, {
            "authorization_id": p["authorization_id"], "idempotency_key": "rt-nochange-exec1"})
        self.assertEqual(ex1["status"], "executed")
        self.assertEqual(ex1["fee_sats"], 300)
        self.assertEqual(ex1["balance_sats"], 3_000)
        tx1 = coin.parse_tx(bytes.fromhex(self.node.rpc("getrawtransaction", [ex1["txid"], False])))
        self.assertEqual(len(tx1.vin), 1)
        self.assertEqual(len(tx1.vout), 1)
        self.assertEqual(tx1.vout[0].value_sats, 9_700)
        self.assertEqual(tx1.vout[0].script_pubkey, to_spk)
        self.mine_and_sync(1)
        s1 = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertTrue(s1["settled_equilibrium"], s1)
        self.assertEqual(s1["unexplained_vanished_sats"], 0, s1)
        self.assertEqual(s1["chain_utxo_sats"], 3_000)
        self.assertEqual(s1["liabilities_sats"], 3_000)

        # Part B: auto limit set via /admin/limits -> direct 1-output path (Fix 1 + Fix 5).
        lim = self.ok("POST", "/admin/limits", self.admin_tok,
                      {"account_id": ROOT_ACCOUNT_ID, "max_external_auto_sats": 50_000})
        self.assertEqual(lim["auto_external_limit_sats"], 50_000)
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 10_000)
        cands2 = self.ledger.list_available_pool_utxos(min_confirmations=1)
        self.assertEqual([u["value_sats"] for u in cands2], [10_000, 3_000])
        ex = self.ok("POST", "/v1/pay", root_tok, {
            "to_address": to_addr, "amount_sats": 9_700, "idempotency_key": "rt-nochange-0001"})
        self.assertEqual(ex["status"], "executed")
        self.assertEqual(ex["amount_sats"], 9_700)
        self.assertEqual(ex["fee_sats"], 300)  # 10_000 - 9_700 actual miner fee
        self.assertEqual(ex["balance_sats"], 3_000)
        self.assertEqual(ex["confirmations"], 0)

        tx = coin.parse_tx(bytes.fromhex(self.node.rpc("getrawtransaction", [ex["txid"], False])))
        self.assertEqual(len(tx.vin), 1)
        self.assertEqual(len(tx.vout), 1)
        self.assertEqual(tx.vout[0].value_sats, 9_700)
        self.assertEqual(tx.vout[0].script_pubkey, to_spk)
        prepared = self.ledger.get_prepared_by_txid(ex["txid"])
        self.assertEqual(prepared["change_sats"], 0)
        self.assertEqual(prepared["change_outputs"], [])
        self.assertEqual(prepared["fee_sats"], 300)

        self.mine_and_sync(1)
        solv = self.ok("GET", "/admin/solvency", self.admin_tok)
        self.assertTrue(solv["solvency_ok"], solv)
        self.assertEqual(solv["liabilities_sats"], 3_000)
        self.assertEqual(solv["surplus_sats"], 0)
        # Chain sync reports full settled equilibrium / zero vanished UTXOs.
        s = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertTrue(s["settled_equilibrium"], s)
        self.assertTrue(s["full_reserve_backed"], s)
        self.assertEqual(s["chain_utxo_sats"], 3_000)
        self.assertEqual(s["liabilities_sats"], 3_000)
        self.assertEqual(s["unexplained_vanished_sats"], 0, s)
        self.assertEqual(s["unexplained_vanished_outpoints"], [])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_onchain_auto_external_limit_admin_create_and_update_boundaries(self) -> None:
        created = self.ok("POST", "/admin/accounts", self.admin_tok, {
            "label": "auto-live", "max_external_auto_sats": 300_000, "issue_token": False})["account"]
        acct_id = created["account_id"]
        self.assertEqual(created["auto_external_limit_sats"], 300_000)
        tok = self.token_for(acct_id)
        me = self.ok("GET", "/v1/me", tok)["account"]
        self.assertEqual(me["auto_external_limit_sats"], 300_000)
        self.fund_account_onchain(acct_id, 3_000_000)
        to_addr, _ = self.ext_recipient_address()

        below = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 200_000, "idempotency_key": "rt-auto-below-01"})
        self.assertEqual(below["status"], "executed")
        self.assertEqual(below["balance_sats"], 3_000_000 - 200_000 - below["fee_sats"])
        self.mine_and_sync(1)

        at = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 300_000, "idempotency_key": "rt-auto-atlim-01"})
        self.assertEqual(at["status"], "executed")
        self.mine_and_sync(1)

        bal_before = self.ledger.get_account(acct_id)["balance_sats"]
        above = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 300_001, "idempotency_key": "rt-auto-above-01"})
        self.assertEqual(above["status"], "pending_approval")
        self.assertEqual(above["fee_sats"], 0)
        self.assertIn("authorization_id", above)
        self.assertEqual(self.ledger.get_account(acct_id)["balance_sats"], bal_before)
        self.assertEqual(self.ledger.list_unsettled_payouts(), [])

        # Admin resetting limit to 0 restores default approval requirement; raising works again.
        self.ok("POST", "/admin/limits", self.admin_tok,
                {"account_id": acct_id, "max_external_auto_sats": 0})
        z = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 1, "idempotency_key": "rt-auto-zero-0001"})
        self.assertEqual(z["status"], "pending_approval")
        self.ok("POST", "/admin/limits", self.admin_tok,
                {"account_id": acct_id, "max_external_auto_sats": 250_000})
        direct = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 250_000, "idempotency_key": "rt-auto-raised-01"})
        self.assertEqual(direct["status"], "executed")
        self.mine_and_sync(1)
        solv = self.ok("GET", "/admin/solvency", self.admin_tok)
        self.assertTrue(solv["solvency_ok"], solv)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_onchain_direct_external_uncertain_broadcast_reserves_until_recovery(self) -> None:
        self.fund_account_onchain(ROOT_ACCOUNT_ID, 20_000_000)
        aid = self.ok("POST", "/admin/allocate", self.admin_tok, {
            "parent_account_id": ROOT_ACCOUNT_ID, "child_ref": "direct-unc",
            "amount_sats": 2_000_000, "idempotency_key": "admin-fund-dunc-01"})["to_account_id"]
        self.ok("POST", "/admin/limits", self.admin_tok,
                {"account_id": aid, "max_external_auto_sats": 1_000_000})
        tok = self.token_for(aid)
        root_tok = self.token_for(ROOT_ACCOUNT_ID)
        to_addr, _ = self.ext_recipient_address()

        orig_broadcast = self.chain.broadcast_tx
        orig_mempool_has = self.chain.mempool_has

        def fake_broadcast(tx_hex: str, expected_txid: str | None = None) -> str:
            txid = orig_broadcast(tx_hex, expected_txid)
            raise TreasuryError("chain_rpc_unreachable", "simulated direct post-broadcast drop", status=503)

        self.chain.broadcast_tx = fake_broadcast  # type: ignore[method-assign]
        self.chain.mempool_has = lambda _t: False  # type: ignore[method-assign]
        try:
            st, resp = self.req("POST", "/v1/pay", tok, {
                "to_address": to_addr, "amount_sats": 600_000, "idempotency_key": "direct-unc-rt-0001"})
        finally:
            self.chain.broadcast_tx = orig_broadcast  # type: ignore[method-assign]
            self.chain.mempool_has = orig_mempool_has  # type: ignore[method-assign]
        self.assertEqual(st, 503, resp)
        self.assertEqual(resp["error"]["code"], "payout_outcome_uncertain")

        unsettled = self.ledger.list_unsettled_payouts()
        self.assertEqual(len(unsettled), 1)
        self.assertIsNone(unsettled[0]["authorization_id"])  # direct external payout (no auth)
        txid = unsettled[0]["txid"]
        fee = int(unsettled[0]["fee_sats"])
        reserved = 600_000 + fee

        # Tx is in mempool, prepared row unresolved: balance not yet debited, exact debit reserved.
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], 2_000_000)
        pub = self.ledger.public_account(aid)
        self.assertEqual(pub["reserved_sats"], reserved)
        self.assertEqual(pub["available_sats"], 2_000_000 - reserved)
        self.assertEqual(self.ok("GET", "/v1/me", tok)["account"]["reserved_sats"], reserved)

        # pay_internal and parent reclaim cannot steal funds needed to settle the on-chain tx,
        # while the exact unreserved excess (2_000_000 - reserved) CAN be spent.
        excess = 2_000_000 - reserved
        self.err(409, "POST", "/v1/pay", tok, {
            "to_account_id": ROOT_ACCOUNT_ID, "amount_sats": excess + 1,
            "idempotency_key": "steal-dir-res-01"})
        self.err(409, "POST", "/v1/reclaim", root_tok, {
            "child_account_id": aid, "amount_sats": excess + 1,
            "idempotency_key": "recl-dir-res-001"})
        spent_excess = self.ok("POST", "/v1/pay", tok, {
            "to_account_id": ROOT_ACCOUNT_ID, "amount_sats": excess,
            "idempotency_key": "excess-dir-res-01"})
        self.assertEqual(spent_excess["status"], "executed")
        self.assertEqual(self.ledger.get_account(aid)["balance_sats"], reserved)
        self.err(409, "POST", "/v1/pay", tok, {
            "to_account_id": ROOT_ACCOUNT_ID, "amount_sats": 1, "idempotency_key": "steal-dir-res-02"})

        # Retry same direct payment idempotency_key -> recovers exact txid and settles once.
        ex = self.ok("POST", "/v1/pay", tok, {
            "to_address": to_addr, "amount_sats": 600_000, "idempotency_key": "direct-unc-rt-0001"})
        self.assertEqual(ex["status"], "executed")
        self.assertEqual(ex["txid"], txid)
        self.assertEqual(ex["fee_sats"], fee)
        self.assertEqual(ex["balance_sats"], 0)  # exact single debit of amount+fee after excess spent
        self.assertEqual(self.ledger.list_unsettled_payouts(), [])

        s = self.mine_and_sync(1)
        self.assertTrue(s["settled_equilibrium"], s)
        self.assertEqual(s["chain_utxo_sats"], s["liabilities_sats"])
        self.assertTrue(self.ledger.solvency_snapshot()["solvency_ok"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_hardware_psbt_topup_import_and_recipient_substitution_defense(self) -> None:
        # Human external wallet (stands for SeedSigner/Keycard funding the reserve) builds & signs a PSBT
        # paying ONLY the pool root Taproot address -> import-signed verifies & broadcasts.
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        btc = "0.01234567"
        # walletcreatefundedpsbt params: [inputs, outputs, locktime, options, bip32derivs]
        res = self.node.rpc("walletcreatefundedpsbt", [[], [{root_addr: btc}], 0, {"fee_rate": 2}], wallet=self.hw_wallet)
        proc = self.node.rpc("walletprocesspsbt", [res["psbt"]], wallet=self.hw_wallet)
        self.assertTrue(proc["complete"])
        out = self.ok("POST", "/admin/psbt/import-signed", self.admin_tok,
                      {"psbt_base64": proc["psbt"], "max_fee_sats": 20_000, "min_pool_sats": 1_234_567})
        txid = out["broadcast"]["txid"]
        self.assertEqual(out["broadcast"]["pool_received_sats"], 1_234_567)
        self.mine_and_sync(1)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 1_234_567)
        s = self.ok("POST", "/admin/sync", self.admin_tok, {})
        self.assertTrue(s["solvency_ok"], s)

        # Now attacker-controlled coordinator substitutes an output entirely to attacker's address in PSBT.
        evil_addr, _ = self.ext_recipient_address()
        evil_res = self.node.rpc(
            "walletcreatefundedpsbt",
            [[], [{evil_addr: "0.01200000"}], 0, {"fee_rate": 2}],
            wallet=self.hw_wallet)
        evil_proc = self.node.rpc("walletprocesspsbt", [evil_res["psbt"]], wallet=self.hw_wallet)
        st, data = self.req("POST", "/admin/psbt/import-signed", self.admin_tok,
                            {"psbt_base64": evil_proc["psbt"], "max_fee_sats": 20_000,
                             "min_pool_sats": 1_234_567})
        self.assertEqual(st, 400, data)
        self.assertEqual(data["error"]["code"], "topup_unexpected_output")
        # Evil transaction never entered mempool
        self.assertEqual(self.ledger.list_unsettled_payouts(), [])

        # Spent-prevout defense: the old PSBT's inputs were already spent in the first top-up.
        st_old, data_old = self.req("POST", "/admin/psbt/import-signed", self.admin_tok,
                                    {"psbt_base64": proc["psbt"], "max_fee_sats": 20_000})
        self.assertEqual(st_old, 400)
        self.assertEqual(data_old["error"]["code"], "topup_prevout_mismatch")

        # Injection defense: fresh UNSIGNED topup PSBT with unspent prevouts + attacker-stuffed bogus
        # final_scriptwitness -> clean-template merge ignores it and refuses unsigned broadcast.
        fresh_res = self.node.rpc("walletcreatefundedpsbt", [[], [{root_addr: btc}], 0, {"fee_rate": 2}],
                                  wallet=self.hw_wallet)
        inj = psbt.psbt_from_base64(fresh_res["psbt"])
        inj.input_maps[0][psbt.K_FINAL_SCRIPTWITNESS] = coin.ser_witness_stack([b"\x00" * 64])
        st_i, data_i = self.req("POST", "/admin/psbt/import-signed", self.admin_tok,
                                {"psbt_base64": psbt.psbt_to_base64(inj), "max_fee_sats": 20_000,
                                 "min_pool_sats": 1_000_000})
        self.assertEqual(st_i, 400, data_i)
        self.assertEqual(data_i["error"]["code"], "topup_signature_invalid")

    def test_csv_vault_clawback_primitive_before_and_after_maturity(self) -> None:
        # Demonstrate on-chain child-budget vault with unspendable NUMS internal key and CSV clawback leaf:
        # child (leaf pubkey owner) can reclaim only after N blocks; parent/hardware can always key-path?
        # Here NUMS internal has no private key, so ONLY the leaf pubkey can spend after lock_blocks.
        priv_leaf = 0xC0FFEE123456789
        x_leaf = coin.pubkey_xonly_32(priv_leaf)
        lock_blocks = 10
        vault = coin.csv_vault_info(x_leaf, lock_blocks, hrp="bcrt")
        # Fund the vault address directly from external human wallet (off-ledger vault)
        btc = "0.05000000"
        fund_txid = self.node.rpc("sendtoaddress", [vault.address, btc], wallet=self.hw_wallet)
        tx_raw = self.node.rpc("getrawtransaction", [fund_txid, True], wallet=self.hw_wallet)
        vout_idx = next(i for i, o in enumerate(tx_raw["vout"])
                        if o["scriptPubKey"]["hex"] == vault.script_pubkey.hex())
        self.node.mine(1, address=self.miner_addr)

        def spend_hex(seq: int) -> str:
            tin = coin.TxIn(bytes.fromhex(fund_txid)[::-1], vout_idx, b"", seq)
            dest_x = coin.pubkey_xonly_32(0xABCDEF)
            dest_sp = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(dest_x, None))
            tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(4_999_000, dest_sp)], locktime=0)
            fields = psbt.taproot_input_fields(
                witness_utxo=coin.TxOut(5_000_000, vault.script_pubkey),
                tap_internal_key=vault.internal_xonly, tap_merkle_root=vault.merkle_root,
                tap_leaf_script=(vault.control_block, vault.leaf_script))
            orig = psbt.psbt_from_unsigned_tx(tx, [fields])
            digest = coin.taproot_sighash(tx, 0, [coin.TxOut(5_000_000, vault.script_pubkey)],
                                          leaf_hash=vault.leaf_hash, sighash_type=coin.SIGHASH_DEFAULT)
            sig = coin.schnorr_sign(priv_leaf.to_bytes(32, "big"), digest)
            sk = psbt._key(psbt.INPUT_TAP_SCRIPT_SIG, x_leaf + vault.leaf_hash)
            cand = psbt.Psbt(dict(orig.global_map), [{sk: sig}], [{} for _ in orig.output_maps])
            merged = psbt.merge_signatures(orig, [cand])
            return psbt.extract_transaction_hex(merged)

        early = spend_hex(lock_blocks)
        acc_early = self.node.rpc("testmempoolaccept", [[early]])[0]
        self.assertFalse(acc_early["allowed"], "spending CSV vault before maturity must be rejected by consensus")
        self.node.mine(lock_blocks, address=self.miner_addr)
        mature = spend_hex(lock_blocks)
        acc_m = self.node.rpc("testmempoolaccept", [[mature]])[0]
        self.assertTrue(acc_m["allowed"], acc_m)
        txid_spend = self.node.rpc("sendrawtransaction", [mature])
        self.assertEqual(self.node.rpc("gettxout", [txid_spend, 0])["value"], 0.04999)


class TreasuryCliSubprocessTests(unittest.TestCase):
    def test_spawned_treasuryd_process_and_treasuryctl_commands(self) -> None:
        if not HAS_BITCOIND:
            self.skipTest("bitcoind not installed")
        node = RegtestNode()
        tmp = tempfile.mkdtemp(prefix="tr-cli-e2e-")
        proc: subprocess.Popen | None = None
        try:
            node.create_wallet("miner")
            node.mine(110, wallet="miner")
            db_path = os.path.join(tmp, "prod.db")
            mk_path = os.path.join(tmp, "master.key")
            admin_tok_file = os.path.join(tmp, "admin.tok")
            sock = f"/tmp/trd-cli-{uuid.uuid4().hex[:6]}.sock"

            # 1) Offline init via bin/treasuryctl
            init_p = subprocess.run([
                os.path.join(_ROOT, "bin/treasuryctl"), "init",
                "--db", db_path, "--generate-master-key", mk_path,
                "--out-admin-token-file", admin_tok_file,
            ], capture_output=True, text=True, timeout=30)
            self.assertEqual(init_p.returncode, 0, init_p.stdout + init_p.stderr)
            init_j = json.loads(init_p.stdout)
            self.assertTrue(init_j["initialized"])
            self.assertNotIn("admin_token", init_j)
            self.assertEqual(stat.S_IMODE(os.stat(mk_path).st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(os.stat(admin_tok_file).st_mode), 0o600)

            # 2) Spawn real bin/treasuryd process (separate process, systemd-style argv)
            logf = open(os.path.join(tmp, "daemon.log"), "w+b")
            proc = subprocess.Popen([
                os.path.join(_ROOT, "bin/treasuryd"), "serve",
                "--db", db_path, "--master-key-file", mk_path,
                "--socket", sock, "--allow-tmp-socket",
                "--network", "regtest", "--rpc-port", str(node.rpc_port),
                "--rpc-user", node.rpc_user, "--rpc-password", node.rpc_password,
                "--watch-wallet", "tw-cli-watch",
            ], stdout=logf, stderr=logf)
            # Wait for socket + health
            deadline = time.time() + 20
            up = False
            while time.time() < deadline:
                if proc.poll() is not None:
                    logf.seek(0)
                    self.fail(f"treasuryd exited early: {logf.read().decode(errors='replace')}")
                if os.path.exists(sock):
                    try:
                        h = http_call(sock, None, "GET", "/v1/health")
                        if h["audit_ok"]:
                            up = True
                            break
                    except TreasuryError:
                        pass
                time.sleep(0.1)
            self.assertTrue(up, "treasuryd socket did not become healthy")

            def ctl(*cli_args: str, check: bool = True) -> tuple[int, dict]:
                p = subprocess.run([
                    os.path.join(_ROOT, "bin/treasuryctl"), *cli_args,
                    "--socket", sock, "--token-file", admin_tok_file,
                ], capture_output=True, text=True, timeout=30)
                if check:
                    self.assertEqual(p.returncode, 0, f"{cli_args} failed: {p.stdout} {p.stderr}")
                try:
                    return p.returncode, json.loads(p.stdout)
                except Exception:
                    self.fail(f"non-JSON CLI output for {cli_args}: {p.stdout!r} {p.stderr!r}")

            # Flag placement before subcommand also works (SUPPRESS defaults)
            p_before = subprocess.run([
                os.path.join(_ROOT, "bin/treasuryctl"), "admin",
                "--socket", sock, "--token-file", admin_tok_file, "solvency",
            ], capture_output=True, text=True, timeout=30)
            self.assertEqual(p_before.returncode, 0, p_before.stdout + p_before.stderr)
            self.assertTrue(json.loads(p_before.stdout)["solvency_ok"])

            _rc, root_j = ctl("root-address")
            root_addr = root_j["taproot_address"]
            btc = "0.05000000"
            node.rpc("sendtoaddress", [root_addr, btc], wallet="miner")
            node.mine(1, wallet="miner")
            _rc, sync_j = ctl("admin", "sync")
            self.assertEqual(sync_j["liabilities_sats"], 5_000_000)

            _rc, ca_j = ctl("admin", "create-account", "--label", "research-team",
                            "--out-token-file", os.path.join(tmp, "team.tok"))
            self.assertIn("token_file", ca_j)
            self.assertNotIn("token", ca_j)
            team_id = ca_j["account"]["account_id"]
            team_tok_file = os.path.join(tmp, "team.tok")
            self.assertEqual(stat.S_IMODE(os.stat(team_tok_file).st_mode), 0o600)

            # Both create-token and issue-token aliases work
            _rc, ct1 = ctl("admin", "create-token", "--account-id", team_id)
            _rc, ct2 = ctl("admin", "issue-token", "--account-id", team_id)
            self.assertTrue(ct1["token"].startswith("tok_"))
            self.assertTrue(ct2["token"].startswith("tok_"))

            _rc, al_j = ctl("admin", "allocate", "--parent-account-id", ROOT_ACCOUNT_ID,
                            "--child-account-id", team_id, "--amount-sats", "2000000")
            self.assertEqual(al_j["to_account_id"], team_id)

            # Create an approval via model HTTP call, list via CLI, approve via exact documented CLI string
            to_addr = node.wallet_address("miner")
            team_tok = Path(team_tok_file).read_text(encoding="utf-8").strip()
            p_pay = http_call(sock, team_tok, "POST", "/v1/pay",
                              {"to_address": to_addr, "amount_sats": 50_000, "idempotency_key": "cli-approve-pay1"})
            self.assertEqual(p_pay["status"], "pending_approval")
            auth_id = p_pay["authorization_id"]
            _rc, ap_list = ctl("admin", "approvals")
            self.assertIn(auth_id, [a["authorization_id"] for a in ap_list["authorizations"]])
            _rc, dec_j = ctl("admin", "approve", auth_id, "--yes")
            self.assertEqual(dec_j["state"], "approved")
            self.assertEqual(dec_j["authorization_id"], auth_id)

            # verify-audit offline CLI passes with exit code 0
            va = subprocess.run([
                os.path.join(_ROOT, "bin/treasuryctl"), "verify-audit",
                "--db", db_path, "--master-key-file", mk_path,
            ], capture_output=True, text=True, timeout=30)
            self.assertEqual(va.returncode, 0, va.stdout + va.stderr)
            self.assertTrue(json.loads(va.stdout)["ok"])

            # Deny a second request via CLI alias
            p_pay2 = http_call(sock, team_tok, "POST", "/v1/pay",
                               {"to_address": to_addr, "amount_sats": 60_000, "idempotency_key": "cli-deny-pay-001"})
            _rc, dec2 = ctl("admin", "deny", p_pay2["authorization_id"], "--yes")
            self.assertEqual(dec2["state"], "denied")

            # Limits admin via CLI (explicit 0 external auto default cannot be bypassed by team token)
            _rc, lm_j = ctl("admin", "limits", "--account-id", team_id,
                            "--per-tx-limit-sats", "100000", "--clear-daily-limit")
            self.assertEqual(lm_j["per_tx_limit_sats"], 100_000)
            self.assertIsNone(lm_j["daily_limit_sats"])

            # SIGTERM graceful shutdown -> exit code 0 and socket unlinked
            proc.send_signal(signal.SIGTERM)
            rc = proc.wait(timeout=15)
            self.assertEqual(rc, 0)
            self.assertFalse(os.path.exists(sock), "socket file should be removed on clean shutdown")
            logf.close()
        finally:
            if proc is not None and proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)
            node.stop()
            shutil.rmtree(tmp, ignore_errors=True)


class TreasuryDshPluginLiveInteropTests(LiveTreasuryRegtestBase):
    def _run_node_phase(self, script_path: str, extra_env: dict[str, str]) -> dict:
        node_bin = shutil.which("node") or "/home/kirakira/.local/share/deepseek-harness/runtime/bin/node"
        tools_dir = "/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools"
        env = dict(os.environ)
        env["PATH"] = os.path.dirname(node_bin) + ":" + env.get("PATH", "")
        env.update({
            "TR_SOCK": self.sock_path,
            "PLUGIN_URL": Path(_ROOT, "dsh/plugins/dsh-treasury/index.js").as_uri(),
            "DSH_TOOLS_DIR": tools_dir,
            **extra_env,
        })
        out_path = os.path.join(self.tmp, "node-result.json")
        env["OUT_FILE"] = out_path
        r = subprocess.run([node_bin, script_path], env=env, capture_output=True, text=True, timeout=90)
        self.assertEqual(r.returncode, 0, f"node script failed:\nSTDOUT:{r.stdout}\nSTDERR:{r.stderr}")
        with open(out_path, encoding="utf-8") as f:
            return json.load(f)

    def test_real_dsh_tools_execute_end_to_end_over_uds(self) -> None:
        tools_dir = "/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools"
        if not os.path.exists(os.path.join(tools_dir, "lib", "index.js")):
            self.skipTest("@deepseek-ai/dsh-tools not installed at expected path")
        node_bin = shutil.which("node")
        if not node_bin:
            self.skipTest("node binary not found")

        self.fund_account_onchain(ROOT_ACCOUNT_ID, 50_000_000)
        lead_id = self.ok("POST", "/admin/allocate", self.admin_tok, {
            "parent_account_id": ROOT_ACCOUNT_ID, "child_ref": "dsh-lead",
            "amount_sats": 5_000_000, "idempotency_key": "dsh-fund-lead-001"})["to_account_id"]
        lead_tok = self.token_for(lead_id)
        to_addr = self.node.wallet_address(self.hw_wallet, "bech32m")

        script_path = os.path.join(self.tmp, "dsh-live.mjs")
        script = r"""
import fs from 'node:fs'
import path from 'node:path'
import assert from 'node:assert/strict'
import { pathToFileURL } from 'node:url'

const toolsDir = process.env.DSH_TOOLS_DIR
const libDir = path.join(toolsDir, 'lib')
const toolsMod = await import(pathToFileURL(path.join(libDir, 'index.js')).href)
const pipelineMod = await import(pathToFileURL(path.join(libDir, 'pipeline.js')).href)
const cordisCandidates = [
  path.resolve(toolsDir, '..', '..', '@deepseek-ai', 'cordis', 'lib', 'index.js'),
  '/home/kirakira/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/cordis/lib/index.js',
]
const cordisPath = cordisCandidates.find((p) => fs.existsSync(p))
const cordisMod = await import(pathToFileURL(cordisPath).href)
const { Context } = cordisMod
const { ToolsService } = toolsMod
const { NativeToolRegistry } = pipelineMod
const pluginModule = await import(process.env.PLUGIN_URL)

const ctx = new Context()
ctx.provide('systemPrompt', {
  tools() { return () => {} },
  section() { return () => {} },
  getSectionOrder() { return 3100 },
})
new ToolsService(ctx)
ctx.tools.setRoot(new NativeToolRegistry('live-e2e root'))
await ctx.plugin(pluginModule, {
  serviceUrl: `unix:${process.env.TR_SOCK}`,
  allowTmpSocket: true,
  timeoutMs: 25000,
  tokenEnv: 'MY_AGENT_BANK_TOKEN',
})

let seq = 0
async function call(name, args, token) {
  process.env.MY_AGENT_BANK_TOKEN = token
  const out = await ctx.tools.execute({
    calls: [{ type: 'tool-call', id: `live-${++seq}`, name, arguments: JSON.stringify(args) }],
    signal: AbortSignal.timeout(20000),
  })
  assert.equal(out.results.length, 1)
  return out.results[0].result
}

const phase = process.env.PHASE
let summary = {}
if (phase === '1') {
  const bal = await call('treasury_balance', {}, process.env.TOK_LEAD)
  assert.equal(bal.isError, false)
  assert.equal(bal.value.ok, true, JSON.stringify(bal))
  assert.equal(bal.value.balance_sats, 5000000)
  assert.equal(bal.value.auto_external_limit_sats, 0)

  const over = await call('treasury_overview', {}, process.env.TOK_LEAD)
  assert.equal(over.value.ok, true)
  assert.equal(over.value.accounts.length, 1)

  const alloc = await call('treasury_allocate', { child_ref: 'dsh-kid', amount_sats: 1200000, idempotency_key: 'dsh-alloc-kid-0001' }, process.env.TOK_LEAD)
  assert.equal(alloc.value.ok, true, JSON.stringify(alloc))
  const kidId = alloc.value.to_account_id
  assert.ok(kidId.startsWith('acct_'))

  const payInt = await call('treasury_pay', { to_account_id: kidId, amount_sats: 800000, idempotency_key: 'dsh-pay-int-00001' }, process.env.TOK_LEAD)
  assert.equal(payInt.value.ok, true)
  assert.equal(payInt.value.status, 'executed')
  assert.match(payInt.content[0].text, /internal transfer/)

  const att = await call('treasury_attest', { statement: 'Delivered verified research artifact', amount_sats: 800000, purpose: 'receipt' }, process.env.TOK_LEAD)
  assert.equal(att.value.ok, true, JSON.stringify(att))
  assert.equal(att.value.amount_sats, 800000)
  assert.equal(att.value.purpose, 'receipt')
  assert.equal(att.value.signature_hex.length, 128)
  assert.ok(att.value.domain.length > 5)

  // Cross-account allocation attempt via real tool -> server forbidden_child surfaced as ok:false
  const cross = await call('treasury_allocate', { child_account_id: process.env.ROOT_ACCT, amount_sats: 10, idempotency_key: 'dsh-forbid-root-001' }, process.env.TOK_LEAD)
  assert.equal(cross.isError, false)
  assert.equal(cross.value.ok, false)
  assert.equal(cross.value.error.code, 'forbidden_child')

  // Model tries to pass account_id -> monotonic guard blocks BEFORE HTTP
  const guard = await call('treasury_pay', { account_id: process.env.ROOT_ACCT, to_address: process.env.EXT_ADDR, amount_sats: 1000, idempotency_key: 'dsh-guard-block-001' }, process.env.TOK_LEAD)
  assert.equal(guard.isError, true)
  assert.equal(guard.error.info.code, 'bad_request')

  // External withdrawal > auto_external_limit_sats (0) -> pending_approval
  const pend = await call('treasury_pay', { to_address: process.env.EXT_ADDR, amount_sats: 250000, idempotency_key: 'dsh-ext-pay-00001' }, process.env.TOK_LEAD)
  assert.equal(pend.value.ok, true)
  assert.equal(pend.value.status, 'pending_approval')
  assert.match(pend.content[0].text, /Awaiting human approval out-of-band/)

  summary = { kidId, authorization_id: pend.value.authorization_id, att: att.value }
} else {
  const ex = await call('treasury_pay', { authorization_id: process.env.AUTH_ID, idempotency_key: 'dsh-ext-exec-00001' }, process.env.TOK_LEAD)
  assert.equal(ex.value.ok, true, JSON.stringify(ex))
  assert.equal(ex.value.status, 'executed')
  assert.ok(ex.value.txid && ex.value.txid.length === 64)
  assert.equal(ex.value.confirmations, 0)
  assert.match(ex.content[0].text, /broadcast to mempool \(unconfirmed\)/)
  summary = { txid: ex.value.txid, confirmations: ex.value.confirmations }
}
await ctx.fiber.dispose()
fs.writeFileSync(process.env.OUT_FILE, JSON.stringify(summary))
"""
        with open(script_path, "w", encoding="utf-8") as f:
            f.write(script)

        p1 = self._run_node_phase(script_path, {
            "PHASE": "1", "TOK_LEAD": lead_tok, "ROOT_ACCT": ROOT_ACCOUNT_ID, "EXT_ADDR": to_addr,
        })
        self.assertTrue(p1["authorization_id"].startswith("auth_"))
        self.assertTrue(Ledger.verify_attestation(p1["att"]))
        kid_id = p1["kidId"]
        self.assertEqual(self.ledger.get_account(kid_id)["balance_sats"], 1_200_000 + 800_000)
        self.assertEqual(self.ledger.get_account(lead_id)["balance_sats"], 5_000_000 - 1_200_000 - 800_000)

        # Human approves out-of-band (server admin endpoint) then Node executes via real tool
        self.ok("POST", "/admin/authorizations/decision", self.admin_tok,
                {"authorization_id": p1["authorization_id"], "decision": "approved"})
        p2 = self._run_node_phase(script_path, {
            "PHASE": "2", "TOK_LEAD": lead_tok, "AUTH_ID": p1["authorization_id"],
        })
        txid = p2["txid"]
        self.assertIsNotNone(self.chain.gettxout(txid, 0, include_mempool=True) or self.chain.mempool_has(txid))
        self.mine_and_sync(1)
        solv = self.ok("GET", "/admin/solvency", self.admin_tok)
        self.assertTrue(solv["solvency_ok"], solv)


if __name__ == "__main__":
    unittest.main()
