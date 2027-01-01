"""Unit tests for treasury ledger invariants (no bitcoind required).

Run:
    /usr/bin/python3 -m unittest discover -s src -p 'test_treasury_ledger.py' -v
"""

from __future__ import annotations

import json
import os
import sqlite3
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from treasury import coin
from treasury.errors import AuditIntegrityError, KeystoreError, TreasuryError
from treasury.keystore import KeyStore
from treasury.ledger import CLEARING_ACCOUNT_ID, ROOT_ACCOUNT_ID, Ledger


class LedgerTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.mkdtemp(prefix="tr-led-ut-")
        self.db_path = os.path.join(self.tmpdir, "bank.db")
        self.master_key = os.urandom(32)
        self.ks = KeyStore(self.master_key)
        self.clock_val = time.time()
        self.ledger = Ledger(self.db_path, keystore=self.ks, clock=lambda: self.clock_val)

    def tearDown(self) -> None:
        self.ledger.close()
        __import__("shutil").rmtree(self.tmpdir, ignore_errors=True)

    # ---------------- helpers ----------------

    def advance(self, seconds: float) -> None:
        self.clock_val += seconds

    def fund_root(self, sats: int, tag: str = "aa", confirmations: int = 1) -> str:
        addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        spk = coin.address_to_scriptpubkey(addr, "bcrt").hex()
        op = (tag * 32)[:64] + ":0"
        u = [{"outpoint": op, "value_sats": sats, "script_pubkey_hex": spk,
              "address": addr, "confirmations": confirmations}]
        rep = self.ledger.apply_chain_snapshot(u, chain_tip_height=100)
        self.assertTrue(rep["solvency_ok"], rep)
        return op

    def make_account(self, label: str, parent: str = ROOT_ACCOUNT_ID, **kw) -> str:
        res = self.ledger.create_admin_account(label=label, parent_account_id=parent,
                                               issue_token=False, **kw)
        return res["account"]["account_id"]

    def assertTreasuryErr(self, code: str, fn, *args, **kwargs) -> TreasuryError:
        with self.assertRaises(TreasuryError) as cm:
            fn(*args, **kwargs)
        self.assertEqual(cm.exception.code, code,
                         f"expected {code}, got {cm.exception.code}: {cm.exception.message}")
        return cm.exception

    def raw_sql(self, sql: str, params: tuple = ()) -> sqlite3.Cursor:
        c = sqlite3.connect(self.db_path, isolation_level=None)
        try:
            return c.execute(sql, params)
        finally:
            c.close()

    def fund_account_utxo(self, aid: str, sats: int, tag: str) -> tuple[str, str]:
        """Credit a confirmed external UTXO directly at ``aid``'s Taproot address."""
        acct = self.ledger.public_account(aid)
        addr = acct["taproot_address"]
        spk = coin.address_to_scriptpubkey(addr, "bcrt").hex()
        op = (tag * 32)[:64] + ":0"
        cur_pool = [
            {"outpoint": r["outpoint"], "value_sats": int(r["value_sats"]),
             "script_pubkey_hex": r["script_pubkey_hex"], "address": r["address"],
             "confirmations": int(r["confirmations"])}
            for r in self.ledger.db().execute("SELECT * FROM pool_utxos").fetchall()
        ]
        cur_pool.append({"outpoint": op, "value_sats": sats, "script_pubkey_hex": spk,
                         "address": addr, "confirmations": 1})
        rep = self.ledger.apply_chain_snapshot(cur_pool, chain_tip_height=100)
        self.assertTrue(rep["solvency_ok"], rep)
        return op, spk

    def auth_requested_events(self) -> list[dict]:
        out = []
        for r in self.ledger.db().execute("SELECT body_json FROM audit_chain WHERE kind='event'").fetchall():
            p = json.loads(r["body_json"])["payload"]
            if p.get("type") == "authorization_requested":
                out.append(p)
        return out

    # ---------------- conservation & key/token secrecy ----------------

    def test_bootstrap_and_conservation(self) -> None:
        v = self.ledger.verify_chain()
        self.assertTrue(v["ok"])
        self.assertEqual(v["outstanding_liabilities_sats"], 0)
        self.assertEqual(v["clearing_balance_sats"], 0)
        s = self.ledger.solvency_snapshot()
        self.assertTrue(s["accounting_identity_ok"])
        self.assertTrue(s["solvency_ok"])

    def test_private_keys_and_tokens_never_stored_raw_or_logged(self) -> None:
        fund_op = self.fund_root(500_000, "01")
        _ = fund_op
        child = self.ledger.create_admin_account(label="kid", issue_token=True)
        raw_token = child["token"]
        acct = self.ledger.get_account(child["account"]["account_id"], include_enc=True)
        priv = self.ks.decrypt_priv(acct["id"], acct["pubkey_xonly"], acct["enc_key"])
        self.assertEqual(coin.pubkey_xonly_32(int.from_bytes(priv, "big")).hex(), acct["pubkey_xonly"])
        # Force WAL checkpoint so main DB file is also scanned
        self.ledger.db().execute("PRAGMA wal_checkpoint(TRUNCATE)")
        raw_db = Path(self.db_path).read_bytes()
        wal_path = Path(self.db_path + "-wal")
        if wal_path.exists():
            raw_db += wal_path.read_bytes()
        self.assertNotIn(priv, raw_db, "raw secp256k1 private key bytes found in SQLite file!")
        self.assertNotIn(priv.hex().encode(), raw_db)
        self.assertNotIn(raw_token.encode(), raw_db, "raw bearer token found in SQLite file!")
        self.assertIn(acct["enc_key"].encode(), raw_db, "AES-GCM encrypted keystore blob should be persisted")

    def test_distinct_keys_and_valid_taproot_addresses_per_account(self) -> None:
        a = self.make_account("a1")
        b = self.make_account("b1")
        ca = self.ledger.public_account(a)
        cb = self.ledger.public_account(b)
        self.assertNotEqual(ca["pubkey_xonly"], cb["pubkey_xonly"])
        self.assertNotEqual(ca["taproot_address"], cb["taproot_address"])
        for acct in (ca, cb):
            x32 = bytes.fromhex(acct["pubkey_xonly"])
            spk = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(x32, None))
            self.assertEqual(coin.address_to_scriptpubkey(acct["taproot_address"], "bcrt"), spk)

    def test_keystore_aad_swap_rejected(self) -> None:
        a = self.make_account("k1")
        b = self.make_account("k2")
        ca = self.ledger.get_account(a, include_enc=True)
        cb = self.ledger.get_account(b, include_enc=True)
        with self.assertRaises(KeystoreError):
            self.ks.decrypt_priv(a, ca["pubkey_xonly"], cb["enc_key"])
        with self.assertRaises(KeystoreError):
            self.ks.decrypt_priv(b, cb["pubkey_xonly"], ca["enc_key"])

    def test_token_auth_lookup_and_revocation_and_expiry(self) -> None:
        a = self.make_account("tok-a")
        issued = self.ledger.issue_token(role="account", account_id=a, label="sess", ttl_seconds=60)
        pr = self.ledger.lookup_token(issued["token"])
        self.assertEqual(pr["account_id"], a)
        self.assertEqual(pr["role"], "account")
        self.advance(61)
        self.assertTreasuryErr("token_expired", self.ledger.lookup_token, issued["token"])
        issued2 = self.ledger.issue_token(role="account", account_id=a)
        self.assertEqual(self.ledger.lookup_token(issued2["token"])["account_id"], a)
        self.ledger.revoke_tokens_for_account(a)
        self.assertTreasuryErr("unauthorized", self.ledger.lookup_token, issued2["token"])
        self.assertTreasuryErr("unauthorized", self.ledger.lookup_token, "tok_invalidunknownvalue")

    # ---------------- strict JSON types & recursion rules ----------------

    def test_strict_amount_types_rejected(self) -> None:
        self.fund_root(1_000_000)
        for bad in (True, False, 1.5, "100", None, 0, -50):
            self.assertTreasuryErr("bad_request", self.ledger.allocate,
                                   caller_account_id=ROOT_ACCOUNT_ID, child_ref="x",
                                   amount_sats=bad, idempotency_key=f"bad-type-{hash(str(bad)) & 0xfffffff:07d}key")

    def test_recursive_tree_allocations_and_direct_child_only(self) -> None:
        self.fund_root(1_000_000)
        r1 = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="team",
                                  amount_sats=600_000, idempotency_key="alloc-team-0001")
        team = r1["to_account_id"]
        self.assertEqual(r1["balance_sats"], 600_000)
        self.assertEqual(r1["parent_balance_sats"], 400_000)

        r2 = self.ledger.allocate(caller_account_id=team, child_ref="research",
                                  amount_sats=300_000, idempotency_key="alloc-res-000001")
        research = r2["to_account_id"]
        # root tries allocating directly to grandchild `research` by account_id -> forbidden
        self.assertTreasuryErr("forbidden_child", self.ledger.allocate,
                               caller_account_id=ROOT_ACCOUNT_ID, child_account_id=research,
                               amount_sats=1000, idempotency_key="alloc-forbid-001")
        # research allocating to team (its parent, not child) -> forbidden
        self.assertTreasuryErr("forbidden_child", self.ledger.allocate,
                               caller_account_id=research, child_account_id=team,
                               amount_sats=1000, idempotency_key="alloc-up-000001")
        # team child_ref existing under ROOT only -> creates a NEW child under team (namespace scoped)
        r3 = self.ledger.allocate(caller_account_id=team, child_ref="team",
                                  amount_sats=10_000, idempotency_key="alloc-nested-ref1")
        self.assertNotEqual(r3["to_account_id"], team)
        self.assertEqual(self.ledger.get_account(r3["to_account_id"])["parent_id"], team)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_overdraft_impossible_even_forcing_balance_sql(self) -> None:
        self.fund_root(50_000)
        self.assertTreasuryErr("insufficient_balance", self.ledger.allocate,
                               caller_account_id=ROOT_ACCOUNT_ID, child_ref="too-much",
                               amount_sats=50_001, idempotency_key="overdraw-000001")
        # Direct SQL bypass of application still blocked by trigger + CHECK
        with self.assertRaises(sqlite3.IntegrityError):
            self.raw_sql("UPDATE accounts SET balance_sats = -5 WHERE id=?", (ROOT_ACCOUNT_ID,))
        with self.assertRaises(sqlite3.IntegrityError):
            self.raw_sql("INSERT INTO accounts(id,parent_id,child_ref,label,kind,status,balance_sats,"
                         "created_at_ms,updated_at_ms) VALUES('acct_' || printf('%032d', 99), ?, 'z','z','account','active',-1,1,1)",
                         (ROOT_ACCOUNT_ID,))

    def test_immutable_structure_triggers(self) -> None:
        a = self.make_account("immut")
        with self.assertRaises(sqlite3.IntegrityError):
            self.raw_sql("UPDATE accounts SET parent_id = ? WHERE id=?", (None, a))
        with self.assertRaises(sqlite3.IntegrityError):
            self.raw_sql("UPDATE accounts SET kind = 'clearing' WHERE id=?", (a,))
        with self.assertRaises(sqlite3.IntegrityError):
            self.raw_sql("UPDATE accounts SET id = 'acct_' || printf('%032d', 777) WHERE id=?", (a,))

    # ---------------- idempotency ----------------

    def test_idempotency_exact_replay_and_conflict(self) -> None:
        self.fund_root(1_000_000)
        r1 = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="idem-kid",
                                  amount_sats=100_000, idempotency_key="stable-key-0001")
        n_j = self.ledger.db().execute("SELECT COUNT(*) AS n FROM journal").fetchone()["n"]
        r2 = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="idem-kid",
                                  amount_sats=100_000, idempotency_key="stable-key-0001")
        n_j2 = self.ledger.db().execute("SELECT COUNT(*) AS n FROM journal").fetchone()["n"]
        self.assertEqual(r1, r2)
        self.assertEqual(n_j, n_j2)
        self.assertTreasuryErr("idempotency_conflict", self.ledger.allocate,
                               caller_account_id=ROOT_ACCOUNT_ID, child_ref="idem-kid",
                               amount_sats=100_001, idempotency_key="stable-key-0001")
        # Same key on a different endpoint also rejected (scope is account, not endpoint)
        self.assertTreasuryErr("idempotency_conflict", self.ledger.pay_internal,
                               caller_account_id=ROOT_ACCOUNT_ID, to_account_id=r1["to_account_id"],
                               amount_sats=100_000, idempotency_key="stable-key-0001")

    def test_idempotency_is_per_account_scope(self) -> None:
        self.fund_root(1_000_000)
        a = self.make_account("A")
        b = self.make_account("B")
        self.ledger.admin_allocate(parent_account_id=ROOT_ACCOUNT_ID, child_account_id=a,
                                   amount_sats=200_000, idempotency_key="admin-fund-a-0001")
        self.ledger.admin_allocate(parent_account_id=ROOT_ACCOUNT_ID, child_account_id=b,
                                   amount_sats=200_000, idempotency_key="admin-fund-b-0001")
        ra = self.ledger.allocate(caller_account_id=a, child_ref="sub", amount_sats=50_000,
                                  idempotency_key="shared-key-0001")
        rb = self.ledger.allocate(caller_account_id=b, child_ref="sub", amount_sats=50_000,
                                  idempotency_key="shared-key-0001")
        self.assertNotEqual(ra["to_account_id"], rb["to_account_id"])

    # ---------------- limits, frozen, TTL ----------------

    def test_per_tx_and_daily_limits_and_internal_pay(self) -> None:
        self.fund_root(1_000_000)
        a = self.make_account("limited", per_tx_limit_sats=50_000, daily_limit_sats=120_000)
        self.ledger.admin_allocate(parent_account_id=ROOT_ACCOUNT_ID, child_account_id=a,
                                   amount_sats=500_000, idempotency_key="fund-limited-001")
        self.assertTreasuryErr("per_tx_limit_exceeded", self.ledger.pay_internal,
                               caller_account_id=a, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=50_001, idempotency_key="limit-ptx-0001")
        self.ledger.pay_internal(caller_account_id=a, to_account_id=ROOT_ACCOUNT_ID,
                                 amount_sats=50_000, idempotency_key="limit-ptx-0002")
        self.ledger.pay_internal(caller_account_id=a, to_account_id=ROOT_ACCOUNT_ID,
                                 amount_sats=50_000, idempotency_key="limit-ptx-0003")
        self.assertTreasuryErr("daily_limit_exceeded", self.ledger.pay_internal,
                               caller_account_id=a, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=20_001, idempotency_key="limit-day-0001")
        # Even internal transfers within 24h count against daily cap; non-outflow clawback up does not block parent
        self.advance(86_401)
        r = self.ledger.pay_internal(caller_account_id=a, to_account_id=ROOT_ACCOUNT_ID,
                                     amount_sats=20_000, idempotency_key="limit-day-0002")
        self.assertEqual(r["status"], "executed")

    def test_admin_limits_sentinel_and_auto_external_cannot_be_set_by_model(self) -> None:
        a = self.make_account("cap", per_tx_limit_sats=10_000, daily_limit_sats=20_000, max_external_auto_sats=0)
        u1 = self.ledger.update_account_limits_admin(account_id=a, max_external_auto_sats=5_000)
        self.assertEqual(u1["per_tx_limit_sats"], 10_000)
        self.assertEqual(u1["daily_limit_sats"], 20_000)
        self.assertEqual(u1["auto_external_limit_sats"], 5_000)
        u2 = self.ledger.update_account_limits_admin(account_id=a, per_tx_limit_sats=None)
        self.assertIsNone(u2["per_tx_limit_sats"])
        self.assertEqual(u2["auto_external_limit_sats"], 5_000)
        # Model money-movement methods expose no limits parameters; server rejects account_id in body too.
        import inspect
        for m in (self.ledger.allocate, self.ledger.pay_internal, self.ledger.reclaim):
            params = set(inspect.signature(m).parameters)
            self.assertFalse(params & {"max_external_auto_sats", "auto_external_limit_sats",
                                       "per_tx_limit_sats", "daily_limit_sats", "account_id"})

    def test_freeze_inheritance_blocks_descendant_spend_but_admin_unfreeze_restores(self) -> None:
        self.fund_root(1_000_000)
        a = self.make_account("freeze-parent")
        b = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_account_id=a,
                                 amount_sats=200_000, idempotency_key="freeze-fund-001")["to_account_id"]
        _ = b
        self.ledger.allocate(caller_account_id=a, child_ref="grandkid",
                             amount_sats=50_000, idempotency_key="freeze-alloc1")
        g = self.ledger.subtree_accounts(a)[-1]["account_id"]
        self.ledger.set_account_status_admin(account_id=a, status="frozen")
        self.assertTreasuryErr("account_frozen", self.ledger.pay_internal,
                               caller_account_id=g, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=1000, idempotency_key="frz-pay-00001")
        self.assertTreasuryErr("account_frozen", self.ledger.allocate,
                               caller_account_id=g, child_ref="newkid",
                               amount_sats=1000, idempotency_key="frz-alloc-0001")
        # Grandkid can still RECEIVE? Recipient check rejects frozen target explicitly
        self.ledger.set_account_status_admin(account_id=a, status="active")
        self.assertEqual(self.ledger.pay_internal(
            caller_account_id=g, to_account_id=ROOT_ACCOUNT_ID,
            amount_sats=1000, idempotency_key="frz-pay-00002")["status"], "executed")

    def test_ttl_expiry_cascades_up_through_expired_intermediate_to_live_ancestor(self) -> None:
        self.fund_root(1_000_000)
        # Parent root lives forever; intermediate M has TTL 100s; leaf L has TTL 60s
        m = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="ephemeral-m",
                                 amount_sats=400_000, ttl_seconds=100, idempotency_key="ttl-m-00000001")["to_account_id"]
        leaf = self.ledger.allocate(caller_account_id=m, child_ref="leaf-l",
                                    amount_sats=150_000, ttl_seconds=60, idempotency_key="ttl-l-00000001")["to_account_id"]
        self.advance(61)
        # Leaf expired, M not yet expired: lazy sweep on M reclaims leaf back into M and closes leaf
        events1 = self.ledger.sweep_expired_for_root(m)
        self.assertEqual(len(events1), 1)
        self.assertEqual(events1[0]["from_account_id"], leaf)
        self.assertEqual(self.ledger.get_account(leaf)["status"], "closed")
        self.assertEqual(self.ledger.get_account(m)["balance_sats"], 400_000)

        self.advance(40)  # now > 100s: M also expired; cascade returns all 400k to ROOT and closes M
        events2 = self.ledger.sweep_expired_for_root(None)
        ids_closed = {e["from_account_id"] for e in events2}
        self.assertIn(m, ids_closed)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 1_000_000)
        self.assertEqual(self.ledger.get_account(m)["status"], "closed")
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_reclaim_only_direct_child_and_reserved_untouchable(self) -> None:
        self.fund_root(1_000_000)
        a = self.make_account("reclaim-p")
        b = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_account_id=a,
                                 amount_sats=100_000, idempotency_key="rcl-fund-a-001")["to_account_id"]
        child = self.ledger.allocate(caller_account_id=a, child_ref="grand",
                                     amount_sats=30_000, idempotency_key="rcl-alloc-0001")["to_account_id"]
        # root tries reclaiming `child` (not direct child of root) -> forbidden
        self.assertTreasuryErr("forbidden_child", self.ledger.reclaim,
                               caller_account_id=ROOT_ACCOUNT_ID, child_account_id=child,
                               amount_sats=10_000, idempotency_key="rcl-bad-00001")
        # a reclaims 12_000 from direct child
        r = self.ledger.reclaim(caller_account_id=a, child_account_id=child,
                                amount_sats=12_000, idempotency_key="rcl-good-0001")
        self.assertEqual(r["amount_sats"], 12_000)
        self.assertEqual(self.ledger.get_account(child)["balance_sats"], 18_000)
        # reserved funds cannot be reclaimed away: approve external auth on child
        dest_spk = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.pubkey_xonly_32(777), None)).hex()
        auth = self.ledger.create_external_authorization(
            account_id=child, to_address="dummy", script_pubkey_hex=dest_spk,
            amount_sats=15_000, max_fee_sats=500, fee_rate_sat_vb=2)
        self.ledger.decide_authorization(authorization_id=auth["authorization_id"], decision="approved")
        self.assertTreasuryErr("insufficient_child_available", self.ledger.reclaim,
                               caller_account_id=a, child_account_id=child,
                               amount_sats=5_000, idempotency_key="rcl-res-00001")

    def test_journal_and_audit_and_seen_immutable_triggers(self) -> None:
        self.fund_root(10_000, "10")
        for sql in (
            "UPDATE journal SET amount_sats = 999 WHERE seq=1",
            "DELETE FROM journal WHERE seq=1",
            "UPDATE lines SET delta_sats = 1 WHERE journal_seq=1",
            "DELETE FROM lines WHERE journal_seq=1",
            "UPDATE audit_chain SET body_json='{}' WHERE seq=1",
            "DELETE FROM audit_chain WHERE seq=1",
            "UPDATE seen_outpoints SET value_sats = 1",
            "DELETE FROM seen_outpoints",
        ):
            with self.assertRaises(sqlite3.IntegrityError, msg=sql):
                self.raw_sql(sql)

    # ---------------- chain deposit / change / solvency ----------------

    def test_deposit_credits_once_and_owning_account_address_and_unconfirmed_not_credited(self) -> None:
        root_addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
        root_spk = coin.address_to_scriptpubkey(root_addr, "bcrt").hex()
        root_utxo = {"outpoint": ("20" * 32) + ":0", "value_sats": 100_000,
                     "script_pubkey_hex": root_spk, "address": root_addr, "confirmations": 1}
        self.ledger.apply_chain_snapshot([root_utxo], chain_tip_height=100)
        a = self.make_account("direct-recv")
        acct_a = self.ledger.public_account(a)
        spk_a = coin.address_to_scriptpubkey(acct_a["taproot_address"], "bcrt").hex()
        op_a = ("cd" * 32) + ":1"
        new_u = {"outpoint": op_a, "value_sats": 250_000, "script_pubkey_hex": spk_a,
                 "address": acct_a["taproot_address"], "confirmations": 0}
        s0 = self.ledger.apply_chain_snapshot([root_utxo, new_u])
        self.assertEqual(s0["credited_sats_total"], 0, "unconfirmed external deposit must not credit yet")
        self.assertEqual(self.ledger.get_account(a)["balance_sats"], 0)
        self.assertTrue(s0["solvency_ok"], "unconfirmed deposit is surplus asset, never insolvency")

        u1_conf = [root_utxo, dict(new_u, confirmations=1)]
        s1 = self.ledger.apply_chain_snapshot(u1_conf)
        self.assertEqual(s1["credited_sats_total"], 250_000)
        self.assertEqual(self.ledger.get_account(a)["balance_sats"], 250_000)
        s2 = self.ledger.apply_chain_snapshot(u1_conf)
        self.assertEqual(s2["credited_sats_total"], 0)
        self.assertEqual(s2["liabilities_sats"], 350_000)

    def test_unexplained_vanished_utxo_flags_solvency_anomaly(self) -> None:
        self.fund_root(200_000, "30")
        # Chain snapshot suddenly omits the UTXO (spent by external party holding our key?)
        s = self.ledger.apply_chain_snapshot([])
        self.assertEqual(s["unexplained_vanished_sats"], 200_000)
        self.assertFalse(s["solvency_ok"])

    # ---------------- attestation & authorizations & prepared payouts ----------------

    def test_attestation_signature_and_domain_separation(self) -> None:
        a = self.make_account("signer-acct")
        att = self.ledger.attest_statement(account_id=a, statement="Invoice for dataset delivery #42",
                                           amount_sats=12_345, purpose="invoice")
        self.assertTrue(Ledger.verify_attestation(att))
        self.assertEqual(att["pubkey_xonly"], self.ledger.get_account(a)["pubkey_xonly"])
        # Mutating any committed field invalidates signature
        bad = dict(att, statement="Invoice for dataset delivery #99")
        self.assertFalse(Ledger.verify_attestation(bad))
        bad2 = dict(att, amount_sats=99_999)
        self.assertFalse(Ledger.verify_attestation(bad2))
        bad3 = dict(att, domain="bitcoin-sighash")
        self.assertFalse(Ledger.verify_attestation(bad3))
        # Cannot forge cross-domain tx signature from attestation digest (domain-separated preimage)
        x32 = bytes.fromhex(att["pubkey_xonly"])
        self.assertTrue(coin.schnorr_verify(x32, bytes.fromhex(att["digest_hex"]),
                                            bytes.fromhex(att["signature_hex"])))
        self.assertNotIn("enc_key", att)
        self.assertNotIn("privkey", att)

    def test_authorization_lifecycle_cross_account_single_use_and_expiry(self) -> None:
        self.fund_root(1_000_000)
        a = self.make_account("auth-a")
        b = self.make_account("auth-b")
        for aid in (a, b):
            self.ledger.admin_allocate(parent_account_id=ROOT_ACCOUNT_ID, child_account_id=aid,
                                       amount_sats=300_000, idempotency_key=f"auth-fund-{aid[-6:]}")
        dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(4242), "bcrt")
        dest_spk = coin.address_to_scriptpubkey(dest_addr, "bcrt").hex()
        auth = self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=40_000, max_fee_sats=800, fee_rate_sat_vb=2)
        # Deny path
        self.ledger.decide_authorization(authorization_id=auth["authorization_id"], decision="denied")
        self.assertTreasuryErr("authorization_not_approved", self.ledger.claim_authorization_for_payout,
                               account_id=a, authorization_id=auth["authorization_id"])
        self.assertTreasuryErr("authorization_not_pending", self.ledger.decide_authorization,
                               authorization_id=auth["authorization_id"], decision="approved")

        # Approve + cross-account claim rejection
        a2 = self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=40_000, max_fee_sats=800, fee_rate_sat_vb=2)
        self.ledger.decide_authorization(authorization_id=a2["authorization_id"], decision="approved")
        self.assertTreasuryErr("forbidden_authorization", self.ledger.claim_authorization_for_payout,
                               account_id=b, authorization_id=a2["authorization_id"])
        # Account per_tx limit rejects authorization creation upfront
        c = self.make_account("cap-auth", per_tx_limit_sats=10_000)
        self.assertTreasuryErr("per_tx_limit_exceeded", self.ledger.create_external_authorization,
                               account_id=c, to_address=dest_addr, script_pubkey_hex=dest_spk,
                               amount_sats=40_000, max_fee_sats=800, fee_rate_sat_vb=2)

        # Expiry path
        a3 = self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=10_000, max_fee_sats=500, fee_rate_sat_vb=2, ttl_seconds=30)
        self.advance(31)
        self.assertTreasuryErr("authorization_expired", self.ledger.decide_authorization,
                               authorization_id=a3["authorization_id"], decision="approved")
        self.assertEqual(self.ledger.get_authorization(a3["authorization_id"])["state"], "expired")

    def _unsigned_payout_fixture(self, pool_op: str, pool_val: int, amount: int, fee: int,
                                 dest_spk_hex: str, root_spk_hex: str) -> dict:
        change = pool_val - amount - fee
        tin = coin.TxIn(bytes.fromhex(pool_op.split(":")[0])[::-1], int(pool_op.split(":")[1]), b"", 0xfffffffd)
        vouts = [coin.TxOut(amount, bytes.fromhex(dest_spk_hex))]
        if change > 0:
            vouts.append(coin.TxOut(change, bytes.fromhex(root_spk_hex)))
        tx = coin.Tx(version=2, vin=[tin], vout=vouts, locktime=0)
        raw_unsigned = tx.serialize(include_witness=False)
        # Build full signed-sized hex only for reserve's parse_tx txid check (unsigned serialize with no witnesses has txid == expected!)
        txid = tx.txid_hex()
        change_outs = []
        if change > 0:
            change_outs.append({"outpoint": f"{txid}:1", "value_sats": change, "script_pubkey_hex": root_spk_hex})
        return {
            "txid": txid, "tx_hex": raw_unsigned.hex(), "change_sats": change,
            "destination_sats": {dest_spk_hex: amount}, "change_outputs": change_outs,
        }

    def test_concurrent_utxo_reservation_allows_exactly_one_winner(self) -> None:
        op = self.fund_root(500_000, "40")
        spk = coin.address_to_scriptpubkey(self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"], "bcrt").hex()
        dest_spk = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.pubkey_xonly_32(8888), None)).hex()
        barrier = threading.Barrier(2)
        results: list[str] = []

        def worker(k: int) -> None:
            fix = self._unsigned_payout_fixture(op, 500_000, 20_000, 300, dest_spk, spk)
            barrier.wait(timeout=5)
            try:
                self.ledger.reserve_payout(
                    payer_account_id=ROOT_ACCOUNT_ID, txid=fix["txid"], tx_hex=fix["tx_hex"],
                    inputs=[{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": spk}],
                    amount_sats=20_000, fee_sats=300, change_sats=fix["change_sats"],
                    destination_sats=fix["destination_sats"], change_outputs=fix["change_outputs"],
                    idem_key=f"race-payout-key-{k}", request_digest=f"race-{k}", max_fee_sats=1_000,
                    change_script_hex=spk)
                results.append(f"ok-{k}")
            except TreasuryError as exc:
                results.append(f"err:{exc.code}")
            finally:
                self.ledger.close()  # close per-thread sqlite connection

        with ThreadPoolExecutor(max_workers=2) as ex:
            list(ex.map(worker, (1, 2)))
        self.assertEqual(len([r for r in results if r.startswith("ok")]), 1, results)
        self.assertEqual(len([r for r in results if r == "err:utxo_already_locked"]), 1, results)
        # Locks visible, no journal movement yet (reserved is not spent)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 500_000)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_abort_releases_locks_and_resets_authorization_state(self) -> None:
        op = self.fund_root(500_000, "50")
        spk = coin.address_to_scriptpubkey(self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"], "bcrt").hex()
        dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(9999), "bcrt")
        dest_spk = coin.address_to_scriptpubkey(dest_addr, "bcrt").hex()
        auth = self.ledger.create_external_authorization(
            account_id=ROOT_ACCOUNT_ID, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=30_000, max_fee_sats=1_000, fee_rate_sat_vb=2, ttl_seconds=60)
        self.ledger.decide_authorization(authorization_id=auth["authorization_id"], decision="approved")
        fix = self._unsigned_payout_fixture(op, 500_000, 30_000, 500, dest_spk, spk)
        self.ledger.reserve_payout(
            payer_account_id=ROOT_ACCOUNT_ID, txid=fix["txid"], tx_hex=fix["tx_hex"],
            inputs=[{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": spk}],
            amount_sats=30_000, fee_sats=500, change_sats=fix["change_sats"],
            destination_sats=fix["destination_sats"], change_outputs=fix["change_outputs"],
            idem_key="abort-test-key-1", request_digest="d1", max_fee_sats=1_000,
            authorization_id=auth["authorization_id"], change_script_hex=spk)
        self.assertEqual(self.ledger.get_authorization(auth["authorization_id"])["state"], "bundle_active")
        self.ledger.abort_prepared_payout(fix["txid"], "test abort")
        self.assertEqual(self.ledger.get_authorization(auth["authorization_id"])["state"], "approved")
        # After abort, same auth can be reserved again (partial unique index ignores aborted) and settled
        self.ledger.reserve_payout(
            payer_account_id=ROOT_ACCOUNT_ID, txid=fix["txid"], tx_hex=fix["tx_hex"],
            inputs=[{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": spk}],
            amount_sats=30_000, fee_sats=500, change_sats=fix["change_sats"],
            destination_sats=fix["destination_sats"], change_outputs=fix["change_outputs"],
            idem_key="abort-test-key-1", request_digest="d1", max_fee_sats=1_000,
            authorization_id=auth["authorization_id"], change_script_hex=spk)
        s = self.ledger.settle_prepared_payout(fix["txid"])
        self.assertEqual(s["status"], "executed")
        # Settle replay idempotent
        s2 = self.ledger.settle_prepared_payout(fix["txid"])
        self.assertEqual(s2["journal_seq"], s["journal_seq"])
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 500_000 - 30_500)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    # ---------------- review-fix regressions: reservations & TTL subtree sweep ----------------

    def test_direct_prepared_payout_reserves_exact_debit_across_spends_and_settle(self) -> None:
        child = self.make_account("direct-payer")
        op, child_spk = self.fund_account_utxo(child, 500_000, "c1")
        dest_spk = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.pubkey_xonly_32(7777), None)).hex()

        # Direct external payout (authorization_id=None) prepared during simulated uncertain broadcast.
        fix = self._unsigned_payout_fixture(op, 500_000, 300_000, 500, dest_spk, child_spk)
        res = self.ledger.reserve_payout(
            payer_account_id=child, txid=fix["txid"], tx_hex=fix["tx_hex"],
            inputs=[{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": child_spk}],
            amount_sats=300_000, fee_sats=500, change_sats=fix["change_sats"],
            destination_sats=fix["destination_sats"], change_outputs=fix["change_outputs"],
            idem_key="direct-uncertain-01", request_digest="direct-req-digest-1",
            max_fee_sats=2_000, authorization_id=None, change_script_hex=child_spk)
        self.assertEqual(res["payout"]["status"], "prepared")
        self.assertIsNone(res["payout"]["authorization_id"])

        # While unresolved and not yet debited, exact amount+fee is reserved.
        self.assertEqual(self.ledger.get_account(child)["balance_sats"], 500_000)
        pub = self.ledger.public_account(child)
        self.assertEqual(pub["reserved_sats"], 300_500)
        self.assertEqual(pub["available_sats"], 199_500)

        # Simulated uncertain timeout where tx has NOT left inputs spent on chain yet:
        # re-syncing chain snapshot keeps full-reserve backing and does not clear reservation.
        addr = self.ledger.public_account(child)["taproot_address"]
        snap = self.ledger.apply_chain_snapshot(
            [{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": child_spk,
              "address": addr, "confirmations": 1}], chain_tip_height=101)
        self.assertTrue(snap["full_reserve_backed"], snap)
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 300_500)

        # pay_internal, allocate, reclaim, and new external auth cannot touch the reserved debit,
        # but CAN spend the exact remaining unreserved excess (199_500).
        self.assertTreasuryErr("insufficient_balance", self.ledger.pay_internal,
                               caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=199_501, idempotency_key="dir-res-pay-bad1")
        self.assertTreasuryErr("insufficient_balance", self.ledger.allocate,
                               caller_account_id=child, child_ref="spend-escape",
                               amount_sats=199_501, idempotency_key="dir-res-alloc-bad")
        self.assertTreasuryErr("insufficient_child_available", self.ledger.reclaim,
                               caller_account_id=ROOT_ACCOUNT_ID, child_account_id=child,
                               amount_sats=199_501, idempotency_key="dir-res-recl-bad1")
        self.assertTreasuryErr("insufficient_balance", self.ledger.create_external_authorization,
                               account_id=child, to_address="dummy2",
                               script_pubkey_hex=dest_spk, amount_sats=199_000, max_fee_sats=600,
                               fee_rate_sat_vb=2)
        paid = self.ledger.pay_internal(caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
                                        amount_sats=199_500, idempotency_key="dir-res-pay-ok01")
        self.assertEqual(paid["status"], "executed")
        self.assertEqual(self.ledger.get_account(child)["balance_sats"], 300_500)
        self.assertEqual(self.ledger.public_account(child)["available_sats"], 0)
        self.assertTreasuryErr("insufficient_balance", self.ledger.pay_internal,
                               caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=1, idempotency_key="dir-res-pay-bad2")
        self.assertTreasuryErr("insufficient_child_available", self.ledger.reclaim,
                               caller_account_id=ROOT_ACCOUNT_ID, child_account_id=child,
                               amount_sats=1, idempotency_key="dir-res-recl-bad2")

        # Settlement succeeds after reserved funds were protected; single exact debit (0 balance left).
        st = self.ledger.settle_prepared_payout(fix["txid"])
        self.assertEqual(st["status"], "executed")
        self.assertEqual(st["fee_sats"], 500)
        self.assertEqual(st["amount_sats"], 300_000)
        self.assertEqual(self.ledger.get_account(child)["balance_sats"], 0)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 199_500)
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 0)
        self.assertEqual(self.ledger.public_account(child)["available_sats"], 0)
        solv = self.ledger.solvency_snapshot()
        self.assertTrue(solv["solvency_ok"], solv)
        self.assertTrue(solv["accounting_identity_ok"])
        self.assertEqual(solv["liabilities_sats"], 199_500)
        self.assertEqual(solv["pool_utxo_sats"], 199_500)
        self.assertIn("approved_reserved_sats", solv)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_prepared_payout_abort_and_exclude_auth_id_handle_direct_and_auth_rows(self) -> None:
        child = self.make_account("mixed-payer")
        op, child_spk = self.fund_account_utxo(child, 500_000, "c2")
        dest_spk = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.pubkey_xonly_32(8888), None)).hex()

        # Direct prepared payout D1: debit 40_000 (locks 500_000 UTXO; change 460_000).
        fix_d = self._unsigned_payout_fixture(op, 500_000, 39_600, 400, dest_spk, child_spk)
        self.ledger.reserve_payout(
            payer_account_id=child, txid=fix_d["txid"], tx_hex=fix_d["tx_hex"],
            inputs=[{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": child_spk}],
            amount_sats=39_600, fee_sats=400, change_sats=fix_d["change_sats"],
            destination_sats=fix_d["destination_sats"], change_outputs=fix_d["change_outputs"],
            idem_key="mixed-direct-d1", request_digest="mixed-d1-digest",
            max_fee_sats=1_000, authorization_id=None, change_script_hex=child_spk)
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 40_000)
        self.assertEqual(self.ledger.public_account(child)["available_sats"], 460_000)
        # While D1 (direct prepared) is reserved, a new approval request cannot eat its funds.
        self.assertTreasuryErr("insufficient_balance", self.ledger.create_external_authorization,
                               account_id=child, to_address="dummy", script_pubkey_hex=dest_spk,
                               amount_sats=450_000, max_fee_sats=20_000, fee_rate_sat_vb=2)

        # Authorization A approved with max_debit 80_000; prepare payout with actual fee 400 (debit 79_400).
        auth = self.ledger.create_external_authorization(
            account_id=child, to_address="dummy-auth", script_pubkey_hex=dest_spk,
            amount_sats=79_000, max_fee_sats=1_000, fee_rate_sat_vb=2, ttl_seconds=60)
        aid = auth["authorization_id"]
        self.ledger.decide_authorization(authorization_id=aid, decision="approved")
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 40_000 + 80_000)

        op2, _ = self.fund_account_utxo(child, 300_000, "c3")
        fix_a = self._unsigned_payout_fixture(op2, 300_000, 79_000, 400, dest_spk, child_spk)
        self.ledger.reserve_payout(
            payer_account_id=child, txid=fix_a["txid"], tx_hex=fix_a["tx_hex"],
            inputs=[{"outpoint": op2, "value_sats": 300_000, "script_pubkey_hex": child_spk}],
            amount_sats=79_000, fee_sats=400, change_sats=fix_a["change_sats"],
            destination_sats=fix_a["destination_sats"], change_outputs=fix_a["change_outputs"],
            idem_key="mixed-auth-a1", request_digest="mixed-a1-digest",
            max_fee_sats=1_000, authorization_id=aid, change_script_hex=child_spk)
        self.assertEqual(self.ledger.get_authorization(aid)["state"], "bundle_active")
        now_wall = self.ledger._wall_ms()
        with self.ledger.lock:
            c = self.ledger.db()
            # Exact prepared debit counted once per payout; auth max_debit not double-counted.
            self.assertEqual(self.ledger._reserved_sats_tx(c, child, now_wall), 40_000 + 79_400)
            # exclude_auth_id excludes ONLY A's auth and A's prepared row, never D1 (NULL authorization_id).
            self.assertEqual(self.ledger._reserved_sats_tx(c, child, now_wall, exclude_auth_id=aid), 40_000)
            self.assertEqual(self.ledger._reserved_sats_tx(
                c, child, now_wall, exclude_auth_id="auth_00000000000000000000000000000000"), 119_400)
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 119_400)

        # Aborting D1 releases ONLY D1's reservation; A's prepared row remains reserved.
        self.ledger.abort_prepared_payout(fix_d["txid"], "release direct test")
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 79_400)
        # Aborting A's prepared row resets unexpired auth to 'approved' -> locks max_debit (80_000) again.
        ab = self.ledger.abort_prepared_payout(fix_a["txid"], "release auth test")
        self.assertEqual(ab["authorization_reset_to"], "approved")
        self.assertEqual(self.ledger.get_authorization(aid)["state"], "approved")
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 80_000)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_bundle_active_prepared_payout_reserved_past_auth_ttl_and_no_double_count(self) -> None:
        child = self.make_account("bundle-payer")
        op, child_spk = self.fund_account_utxo(child, 500_000, "c4")
        dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(424242), "bcrt")
        dest_spk = coin.address_to_scriptpubkey(dest_addr, "bcrt").hex()

        auth = self.ledger.create_external_authorization(
            account_id=child, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=100_000, max_fee_sats=2_000, fee_rate_sat_vb=2, ttl_seconds=60)
        aid = auth["authorization_id"]
        self.ledger.decide_authorization(authorization_id=aid, decision="approved")
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 102_000)

        self.advance(20)  # still inside 60s TTL
        fix = self._unsigned_payout_fixture(op, 500_000, 100_000, 400, dest_spk, child_spk)
        self.ledger.reserve_payout(
            payer_account_id=child, txid=fix["txid"], tx_hex=fix["tx_hex"],
            inputs=[{"outpoint": op, "value_sats": 500_000, "script_pubkey_hex": child_spk}],
            amount_sats=100_000, fee_sats=400, change_sats=fix["change_sats"],
            destination_sats=fix["destination_sats"], change_outputs=fix["change_outputs"],
            idem_key="bundle-exec-key-01", request_digest="bundle-exec-digest",
            max_fee_sats=2_000, authorization_id=aid, change_script_hex=child_spk)
        self.assertEqual(self.ledger.get_authorization(aid)["state"], "bundle_active")
        # Exact prepared debit (100_400) replaces max_debit (102_000) — never summed together.
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 100_400)
        self.assertEqual(self.ledger.public_account(child)["available_sats"], 399_600)
        self.assertTreasuryErr("insufficient_balance", self.ledger.pay_internal,
                               caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=399_601, idempotency_key="bundle-pre-bad-01")

        # Cross past authorization expires_at_ms: prepared payout must stay reserved.
        self.advance(41)
        self.assertGreater(self.ledger._wall_ms(), auth["expires_at_ms"])
        self.ledger.sweep_expired_authorizations()
        self.ledger.list_authorizations()  # also triggers sweep_expired_authorizations internally
        self.assertEqual(self.ledger.get_authorization(aid)["state"], "bundle_active")
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 100_400)
        self.assertEqual(self.ledger.public_account(child)["available_sats"], 399_600)

        self.assertTreasuryErr("insufficient_balance", self.ledger.pay_internal,
                               caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=399_601, idempotency_key="bundle-post-bad1")
        self.assertTreasuryErr("insufficient_balance", self.ledger.allocate,
                               caller_account_id=child, child_ref="bundle-esc",
                               amount_sats=399_601, idempotency_key="bundle-post-bad2")
        self.assertTreasuryErr("insufficient_child_available", self.ledger.reclaim,
                               caller_account_id=ROOT_ACCOUNT_ID, child_account_id=child,
                               amount_sats=399_601, idempotency_key="bundle-post-bad3")
        self.assertEqual(self.ledger.pay_internal(
            caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
            amount_sats=399_600, idempotency_key="bundle-post-ok1")["status"], "executed")
        self.assertEqual(self.ledger.public_account(child)["available_sats"], 0)
        self.assertTreasuryErr("insufficient_balance", self.ledger.pay_internal,
                               caller_account_id=child, to_account_id=ROOT_ACCOUNT_ID,
                               amount_sats=1, idempotency_key="bundle-post-bad4")

        # Settlement succeeds cleanly after auth TTL expiry with exact single debit of 100_400.
        st = self.ledger.settle_prepared_payout(fix["txid"])
        self.assertEqual(st["status"], "executed")
        self.assertEqual(self.ledger.get_account(child)["balance_sats"], 0)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 399_600)
        self.assertEqual(self.ledger.get_authorization(aid)["state"], "used")
        self.assertEqual(self.ledger.public_account(child)["reserved_sats"], 0)
        self.assertTrue(self.ledger.solvency_snapshot()["solvency_ok"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

        # Abort after expiry releases exact prepared reservation and marks bundle_active auth expired.
        root_op, root_spk = self.fund_account_utxo(ROOT_ACCOUNT_ID, 100_000, "c5")
        auth2 = self.ledger.create_external_authorization(
            account_id=ROOT_ACCOUNT_ID, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=10_000, max_fee_sats=1_000, fee_rate_sat_vb=2, ttl_seconds=30)
        aid2 = auth2["authorization_id"]
        self.ledger.decide_authorization(authorization_id=aid2, decision="approved")
        fix2 = self._unsigned_payout_fixture(root_op, 100_000, 10_000, 300, dest_spk, root_spk)
        self.ledger.reserve_payout(
            payer_account_id=ROOT_ACCOUNT_ID, txid=fix2["txid"], tx_hex=fix2["tx_hex"],
            inputs=[{"outpoint": root_op, "value_sats": 100_000, "script_pubkey_hex": root_spk}],
            amount_sats=10_000, fee_sats=300, change_sats=fix2["change_sats"],
            destination_sats=fix2["destination_sats"], change_outputs=fix2["change_outputs"],
            idem_key="bundle-abort-key2", request_digest="bundle-abort-digest2",
            max_fee_sats=1_000, authorization_id=aid2, change_script_hex=root_spk)
        self.advance(31)
        self.assertEqual(self.ledger.public_account(ROOT_ACCOUNT_ID)["reserved_sats"], 10_300)
        ab = self.ledger.abort_prepared_payout(fix2["txid"], "abort after ttl expiry")
        self.assertEqual(ab["authorization_reset_to"], "expired")
        self.assertEqual(self.ledger.get_authorization(aid2)["state"], "expired")
        self.assertEqual(self.ledger.public_account(ROOT_ACCOUNT_ID)["reserved_sats"], 0)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    # ---------------- review-fix regressions: approval-request idempotency ----------------

    def test_create_external_authorization_idempotency_replay_conflict_and_lifecycle(self) -> None:
        a = self.make_account("idem-auth-a")
        b = self.make_account("idem-auth-b")
        self.fund_account_utxo(a, 500_000, "e1")
        self.fund_account_utxo(b, 200_000, "e2")
        dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(515151), "bcrt")
        dest_spk = coin.address_to_scriptpubkey(dest_addr, "bcrt").hex()
        other_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(515152), "bcrt")
        other_spk = coin.address_to_scriptpubkey(other_addr, "bcrt").hex()

        kw = dict(account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
                  amount_sats=40_000, max_fee_sats=800, fee_rate_sat_vb=2,
                  note="fee\x01\n for service", ttl_seconds=120)
        r1 = self.ledger.create_external_authorization(idempotency_key="auth-idem-key-0001", **kw)
        r2 = self.ledger.create_external_authorization(idempotency_key="auth-idem-key-0001", **kw)
        self.assertEqual(r1, r2)
        # Note digest is computed over clean_note so equivalent cleaned note replays identically.
        kw_clean = dict(kw, note=self.ledger._clean_note(kw["note"]))
        self.assertEqual(self.ledger.create_external_authorization(
            idempotency_key="auth-idem-key-0001", **kw_clean), r1)
        n_auth = lambda: int(self.ledger.db().execute(
            "SELECT COUNT(*) AS n FROM authorizations WHERE account_id=?", (a,)).fetchone()["n"])
        self.assertEqual(n_auth(), 1)
        self.assertEqual(len(self.auth_requested_events()), 1)

        # Cached replay after approval returns original auth snapshot (same id/intent/expires);
        # live row state remains 'approved', and no duplicate row/audit event is appended.
        self.ledger.decide_authorization(authorization_id=r1["authorization_id"], decision="approved")
        r3 = self.ledger.create_external_authorization(idempotency_key="auth-idem-key-0001", **kw)
        self.assertEqual(r3, r1)
        self.assertEqual(r3["authorization_id"], r1["authorization_id"])
        self.assertEqual(r3["intent_digest"], r1["intent_digest"])
        self.assertEqual(r3["expires_at"], r1["expires_at"])
        self.assertEqual(self.ledger.get_authorization(r1["authorization_id"])["state"], "approved")
        self.assertEqual(n_auth(), 1)
        self.assertEqual(len(self.auth_requested_events()), 1)

        # Replay after denial and after expiry: still single original authorization row.
        r_deny = self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=15_000, max_fee_sats=500, fee_rate_sat_vb=2,
            idempotency_key="auth-idem-deny-01")
        self.ledger.decide_authorization(authorization_id=r_deny["authorization_id"], decision="denied")
        self.assertEqual(self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=15_000, max_fee_sats=500, fee_rate_sat_vb=2,
            idempotency_key="auth-idem-deny-01")["authorization_id"], r_deny["authorization_id"])

        r_exp = self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=16_000, max_fee_sats=500, fee_rate_sat_vb=2, ttl_seconds=30,
            idempotency_key="auth-idem-exp-0001")
        self.advance(31)
        self.assertTreasuryErr("authorization_expired", self.ledger.decide_authorization,
                               authorization_id=r_exp["authorization_id"], decision="approved")
        r_exp_retry = self.ledger.create_external_authorization(
            account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=16_000, max_fee_sats=500, fee_rate_sat_vb=2, ttl_seconds=30,
            idempotency_key="auth-idem-exp-0001")
        self.assertEqual(r_exp_retry, r_exp)
        self.assertEqual(self.ledger.get_authorization(r_exp["authorization_id"])["state"], "expired")
        self.assertEqual(n_auth(), 3)  # exactly 3 distinct authorizations created on account a
        self.assertEqual(len(self.auth_requested_events()), 3)

        # Conflicting reuse of the same key -> idempotency_conflict (409).
        for diff in ({"amount_sats": 40_001}, {"to_address": other_addr, "script_pubkey_hex": other_spk},
                     {"ttl_seconds": 121}, {"max_fee_sats": 801}, {"note": "different note"},
                     {"fee_rate_sat_vb": 3}):
            bad_kw = dict(kw, **diff)
            err = self.assertTreasuryErr(
                "idempotency_conflict", self.ledger.create_external_authorization,
                idempotency_key="auth-idem-key-0001", **bad_kw)
            self.assertEqual(err.status, 409)
        # Same account idempotency key on another endpoint also conflicts (account scope).
        self.assertTreasuryErr("idempotency_conflict", self.ledger.pay_internal,
                               caller_account_id=a, to_account_id=b, amount_sats=1000,
                               idempotency_key="auth-idem-key-0001")

        # Per-account scope: account b can use the same idempotency_key for its own auth.
        rb = self.ledger.create_external_authorization(
            account_id=b, to_address=dest_addr, script_pubkey_hex=dest_spk,
            amount_sats=40_000, max_fee_sats=800, fee_rate_sat_vb=2,
            note=kw["note"], ttl_seconds=120, idempotency_key="auth-idem-key-0001")
        self.assertNotEqual(rb["authorization_id"], r1["authorization_id"])
        self.assertEqual(rb["account_id"], b)

        # Default idempotency_key=None keeps non-idempotent direct caller behavior unchanged.
        no_idem_kw = dict(kw)
        no_idem_kw["note"] = ""
        c1 = self.ledger.create_external_authorization(**no_idem_kw)
        c2 = self.ledger.create_external_authorization(**no_idem_kw)
        self.assertNotEqual(c1["authorization_id"], c2["authorization_id"])
        self.assertTrue(self.ledger.verify_chain()["ok"])

    def test_create_external_authorization_idempotency_concurrent_threads(self) -> None:
        a = self.make_account("conc-idem-auth")
        self.fund_account_utxo(a, 500_000, "e3")
        dest_addr = coin.p2tr_address_for_internal_key(coin.pubkey_xonly_32(626262), "bcrt")
        dest_spk = coin.address_to_scriptpubkey(dest_addr, "bcrt").hex()
        barrier = threading.Barrier(8)
        results: list = []
        lock = threading.Lock()

        def worker() -> None:
            barrier.wait(timeout=5)
            try:
                r = self.ledger.create_external_authorization(
                    account_id=a, to_address=dest_addr, script_pubkey_hex=dest_spk,
                    amount_sats=50_000, max_fee_sats=1_000, fee_rate_sat_vb=2,
                    note="concurrent", ttl_seconds=60, idempotency_key="conc-auth-idem-key1")
                with lock:
                    results.append(r)
            finally:
                self.ledger.close()  # close per-thread sqlite connection

        with ThreadPoolExecutor(max_workers=8) as ex:
            futs = [ex.submit(worker) for _ in range(8)]
            for f in futs:
                f.result(timeout=15)
        self.assertEqual(len(results), 8)
        self.assertEqual(len({r["authorization_id"] for r in results}), 1)
        for r in results:
            self.assertEqual(r, results[0])
        self.assertEqual(int(self.ledger.db().execute(
            "SELECT COUNT(*) AS n FROM authorizations WHERE account_id=?", (a,)).fetchone()["n"]), 1)
        self.assertEqual(len(self.auth_requested_events()), 1)
        self.assertTrue(self.ledger.verify_chain()["ok"])

    # ---------------- review-fix regressions: TTL subtree roll-up ----------------

    def assert_double_entry_and_solvency(self) -> None:
        with self.ledger.lock:
            c = self.ledger.db()
            bad_post = c.execute(
                "SELECT COUNT(*) n FROM (SELECT journal_seq FROM lines "
                "GROUP BY journal_seq HAVING SUM(delta_sats) <> 0)").fetchone()["n"]
            self.assertEqual(bad_post, 0)
        v = self.ledger.verify_chain()
        self.assertTrue(v["ok"], v)
        s = self.ledger.solvency_snapshot()
        self.assertTrue(s["accounting_identity_ok"], s)
        self.assertTrue(s["solvency_ok"], s)

    def test_sweep_expired_rolls_up_nonexpiring_and_later_ttl_descendants_to_root(self) -> None:
        self.fund_root(1_200_000, "d1")
        p = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="p-ttl",
                                 amount_sats=400_000, ttl_seconds=60,
                                 idempotency_key="sweep-p-000001")["to_account_id"]
        p_exp = self.ledger.get_account(p)["expires_at_ms"]
        c1 = self.ledger.allocate(caller_account_id=p, child_ref="c1-notimer",
                                  amount_sats=150_000, ttl_seconds=None,
                                  idempotency_key="sweep-c1-000001")["to_account_id"]
        self.assertIsNone(self.ledger.get_account(c1)["expires_at_ms"])
        c2 = self.ledger.allocate(caller_account_id=p, child_ref="c2-later",
                                  amount_sats=120_000, ttl_seconds=120,
                                  idempotency_key="sweep-c2-000001")["to_account_id"]
        c2_exp = self.ledger.get_account(c2)["expires_at_ms"]
        g1 = self.ledger.allocate(caller_account_id=c2, child_ref="g1-notimer",
                                  amount_sats=70_000, ttl_seconds=None,
                                  idempotency_key="sweep-g1-000001")["to_account_id"]
        other = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="other-live",
                                     amount_sats=100_000, ttl_seconds=None,
                                     idempotency_key="sweep-other-0001")["to_account_id"]
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 700_000)

        self.advance(61)  # P expired; c2 (120s), root, other not expired
        events = self.ledger.sweep_expired()
        self.assertEqual(len(events), 4)
        self.assertEqual({e["from_account_id"] for e in events}, {p, c1, c2, g1})
        self.assertEqual({e["child_account_id"] for e in events}, {p, c1, c2, g1})
        for e in events:
            self.assertEqual(set(e), {"child_account_id", "from_account_id", "to_account_id",
                                      "reclaimed_sats", "amount_sats", "journal_seq", "reason"})
            self.assertEqual(e["to_account_id"], ROOT_ACCOUNT_ID)
            self.assertEqual(e["reason"], "ttl_expired")
            self.assertEqual(e["reclaimed_sats"], e["amount_sats"])
            self.assertIsInstance(e["journal_seq"], int)
        self.assertEqual(sum(e["amount_sats"] for e in events), 400_000)

        for aid in (p, c1, c2, g1):
            row = self.ledger.get_account(aid)
            self.assertEqual(row["status"], "closed", aid)
            self.assertEqual(row["balance_sats"], 0, aid)
        # COALESCE preserves existing expiry timestamps and fills sweep wall time for ttl=None.
        self.assertEqual(self.ledger.get_account(p)["expires_at_ms"], p_exp)
        self.assertEqual(self.ledger.get_account(c2)["expires_at_ms"], c2_exp)
        self.assertIsNotNone(self.ledger.get_account(c1)["expires_at_ms"])
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 1_100_000)
        other_row = self.ledger.get_account(other)
        self.assertEqual(other_row["status"], "active")
        self.assertEqual(other_row["balance_sats"], 100_000)
        # Second sweep is idempotent: nothing left to close, balances unchanged.
        self.assertEqual(self.ledger.sweep_expired(), [])
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 1_100_000)
        self.assert_double_entry_and_solvency()

    def test_lazy_allocate_and_pay_internal_sweep_expired_subtree_and_closed_payer(self) -> None:
        self.fund_root(1_000_000, "d2")
        m = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="m-mid",
                                 amount_sats=500_000, ttl_seconds=200,
                                 idempotency_key="lazy-m-0000001")["to_account_id"]
        p = self.ledger.allocate(caller_account_id=m, child_ref="p-exp",
                                 amount_sats=300_000, ttl_seconds=60,
                                 idempotency_key="lazy-p-0000001")["to_account_id"]
        g = self.ledger.allocate(caller_account_id=p, child_ref="g-notimer",
                                 amount_sats=180_000, ttl_seconds=None,
                                 idempotency_key="lazy-g-0000001")["to_account_id"]
        self.assertEqual(self.ledger.get_account(p)["balance_sats"], 120_000)
        self.assertEqual(self.ledger.get_account(g)["balance_sats"], 180_000)

        self.advance(70)  # P expired (60s), G non-expiring, M (200s) still live
        # P tries to pay after expiry: rejected cleanly with TreasuryError account_closed (409,
        # never KeyError); the failed transaction rolls back atomically with no fund loss.
        err = self.assertTreasuryErr("account_closed", self.ledger.pay_internal,
                                     caller_account_id=p, to_account_id=ROOT_ACCOUNT_ID,
                                     amount_sats=10_000, idempotency_key="lazy-p-spend-01")
        self.assertEqual(err.status, 409)
        self.assertEqual(self.ledger.get_account(p)["balance_sats"], 120_000)
        self.assertEqual(self.ledger.get_account(g)["balance_sats"], 180_000)
        self.assert_double_entry_and_solvency()

        # Non-expired parent M triggers lazy pay_internal: expired P and non-expiring G are closed
        # and their 300k is rolled up into M before M's own available balance is checked
        # (M alone had 200k, yet can pay 400k in this same call).
        self.assertEqual(self.ledger.pay_internal(
            caller_account_id=m, to_account_id=ROOT_ACCOUNT_ID, amount_sats=400_000,
            idempotency_key="lazy-m-use-001")["status"], "executed")
        for aid in (p, g):
            row = self.ledger.get_account(aid)
            self.assertEqual(row["status"], "closed")
            self.assertEqual(row["balance_sats"], 0)
        self.assertEqual(self.ledger.get_account(m)["balance_sats"], 100_000)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 900_000)

        # M can also allocate from its remaining balance.
        self.assertEqual(self.ledger.allocate(
            caller_account_id=m, child_ref="m-new-live", amount_sats=50_000,
            idempotency_key="lazy-m-alloc-01")["balance_sats"], 50_000)

        # Lazy allocate by root sweeps expired child P2 and its non-expiring funded child G2
        # before computing root available balance (850_000 > root's pre-sweep 700_000).
        p2 = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="p2-exp",
                                  amount_sats=200_000, ttl_seconds=60,
                                  idempotency_key="lazy-p2-000001")["to_account_id"]
        g2 = self.ledger.allocate(caller_account_id=p2, child_ref="g2-notimer",
                                  amount_sats=150_000, ttl_seconds=None,
                                  idempotency_key="lazy-g2-000001")["to_account_id"]
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 700_000)
        self.advance(61)
        res = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="fresh-after-lazy",
                                   amount_sats=850_000, idempotency_key="lazy-root-alloc1")
        self.assertEqual(res["balance_sats"], 850_000)
        fresh = res["to_account_id"]
        for aid in (p2, g2):
            row = self.ledger.get_account(aid)
            self.assertEqual(row["status"], "closed")
            self.assertEqual(row["balance_sats"], 0)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 50_000)
        self.assertEqual(self.ledger.get_account(fresh)["balance_sats"], 850_000)
        self.assert_double_entry_and_solvency()

    def test_sweep_expired_restricted_scope_nested_expired_and_grandparent_reclaim(self) -> None:
        self.fund_root(1_000_000, "d3")
        r1 = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="r1",
                                  amount_sats=400_000, idempotency_key="scope-r1-000001")["to_account_id"]
        r2 = self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="r2",
                                  amount_sats=200_000, idempotency_key="scope-r2-000001")["to_account_id"]
        keep = self.ledger.allocate(caller_account_id=r1, child_ref="keep",
                                    amount_sats=30_000, idempotency_key="scope-keep-00001")["to_account_id"]
        x = self.ledger.allocate(caller_account_id=r1, child_ref="x-ttl",
                                 amount_sats=250_000, ttl_seconds=60,
                                 idempotency_key="scope-x-0000001")["to_account_id"]
        y = self.ledger.allocate(caller_account_id=x, child_ref="y-ttl",
                                 amount_sats=100_000, ttl_seconds=60,
                                 idempotency_key="scope-y-0000001")["to_account_id"]
        z = self.ledger.allocate(caller_account_id=x, child_ref="z-notimer",
                                 amount_sats=80_000, ttl_seconds=None,
                                 idempotency_key="scope-z-0000001")["to_account_id"]
        self.assertEqual(self.ledger.get_account(x)["balance_sats"], 70_000)

        self.advance(61)  # both X and Y expired; Z non-expiring; R1 non-expiring
        events = self.ledger.sweep_expired_for_root(r1)
        self.assertEqual(len(events), 3)  # each closed exactly once despite nested expiry
        self.assertEqual({e["from_account_id"] for e in events}, {x, y, z})
        for e in events:
            self.assertEqual(e["to_account_id"], r1)  # nearest non-expired non-closed ancestor
        for aid in (x, y, z):
            row = self.ledger.get_account(aid)
            self.assertEqual(row["status"], "closed")
            self.assertEqual(row["balance_sats"], 0)
        # R1 itself remains open and receives all 250k of X's subtree directly.
        self.assertEqual(self.ledger.get_account(r1)["status"], "active")
        self.assertEqual(self.ledger.get_account(r1)["balance_sats"], 370_000)
        self.assertEqual(self.ledger.get_account(keep)["balance_sats"], 30_000)
        # Outside the restricted subtree nothing moved.
        self.assertEqual(self.ledger.get_account(r2)["balance_sats"], 200_000)
        self.assertEqual(self.ledger.get_account(ROOT_ACCOUNT_ID)["balance_sats"], 400_000)

        # Non-expired grandparent R1 can reclaim and use its rolled-up funds normally.
        self.assertEqual(self.ledger.reclaim(
            caller_account_id=r1, child_account_id=keep, amount_sats=30_000,
            idempotency_key="scope-reclaim-001")["status"], "executed")
        self.assertEqual(self.ledger.get_account(r1)["balance_sats"], 400_000)
        self.assertEqual(self.ledger.pay_internal(
            caller_account_id=r1, to_account_id=r2, amount_sats=50_000,
            idempotency_key="scope-pay-int-001")["status"], "executed")
        self.assertEqual(self.ledger.get_account(r1)["balance_sats"], 350_000)
        self.assertEqual(self.ledger.get_account(r2)["balance_sats"], 250_000)
        self.assert_double_entry_and_solvency()

    # ---------------- HMAC tamper evidence ----------------

    def test_attacker_with_sql_and_trigger_drop_cannot_forge_hmac_chain(self) -> None:
        self.fund_root(100_000, "60")
        self.ledger.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="honest",
                             amount_sats=40_000, idempotency_key="honest-alloc-001")
        # Simulate attacker with raw file/sqlite access (but WITHOUT master key):
        # drops immutable trigger, rewrites an audit journal payload AND updates accounts table
        # consistently with forged lines (so replay-balance crosscheck alone would pass!).
        raw = sqlite3.connect(self.db_path, isolation_level=None)
        try:
            raw.execute("DROP TRIGGER audit_no_update")
            row = raw.execute("SELECT seq, body_json FROM audit_chain WHERE kind='journal' ORDER BY seq LIMIT 1").fetchone()
            seq, body_s = int(row[0]), row[1]
            body = json.loads(body_s)
            p = body["payload"]
            victim = next(l["account_id"] for l in p["lines"] if l["account_id"] != CLEARING_ACCOUNT_ID)
            # Double the allocation magnitude in forged audit & adjust balances to match!
            delta_add = 0
            for l in p["lines"]:
                old_d = int(l["delta_sats"])
                new_d = old_d * 2
                delta_add = (old_d, new_d)
                l["delta_sats"] = new_d
                raw.execute("UPDATE accounts SET balance_sats = balance_sats + ? WHERE id=?",
                            (new_d - old_d, l["account_id"]))
            p["amount_sats"] = int(p["amount_sats"]) * 2
            forged = json.dumps(body, sort_keys=True, separators=(",", ":"))
            raw.execute("UPDATE audit_chain SET body_json=? WHERE seq=?", (forged, seq))
            # Attacker also patches relational journal/lines to match forged payload
            raw.execute("DROP TRIGGER journal_no_update")
            raw.execute("DROP TRIGGER lines_no_update")
            raw.execute("UPDATE journal SET amount_sats=? WHERE seq=?", (p["amount_sats"], p["journal_seq"]))
            for item in p["lines"]:
                raw.execute("UPDATE lines SET delta_sats=? WHERE journal_seq=? AND account_id=?",
                            (item["delta_sats"], p["journal_seq"], item["account_id"]))
        finally:
            raw.close()
        _ = delta_add
        v = self.ledger.verify_chain()
        self.assertFalse(v["ok"], f"tampered chain verified ok: {v}")
        self.assertIn("HMAC mismatch", v["reason"])
        # Startup of a fresh Ledger on the tampered database refuses to run (fail closed)
        with self.assertRaises(AuditIntegrityError):
            Ledger(self.db_path, keystore=self.ks, clock=lambda: self.clock_val)

    def test_restart_persistence_and_audit_continuity(self) -> None:
        self.fund_root(77_777, "70")
        before = self.ledger.verify_chain()
        macs_before = [r["entry_mac"] for r in self.ledger.db().execute(
            "SELECT entry_mac FROM audit_chain ORDER BY seq").fetchall()]
        self.ledger.close()
        l2 = Ledger(self.db_path, keystore=self.ks, clock=lambda: self.clock_val)
        try:
            after = l2.verify_chain()
            self.assertTrue(after["ok"])
            # Reopen appends exactly one ledger_open event; all prior MACs unchanged.
            self.assertEqual(after["records"], before["records"] + 1)
            macs_after = [r["entry_mac"] for r in l2.db().execute(
                "SELECT entry_mac FROM audit_chain ORDER BY seq LIMIT ?", (before["records"],)).fetchall()]
            self.assertEqual(macs_after, macs_before)
            self.assertEqual(after["outstanding_liabilities_sats"], before["outstanding_liabilities_sats"])
        finally:
            l2.close()
        # Reopen with wrong master key must raise AuditIntegrityError in __init__
        with self.assertRaises(AuditIntegrityError):
            Ledger(self.db_path, keystore=KeyStore(os.urandom(32)), clock=lambda: self.clock_val)

    def test_max_depth_enforced_and_cycle_free_ids(self) -> None:
        self.fund_root(100_000, "81")
        l = self.ledger
        a1 = l.allocate(caller_account_id=ROOT_ACCOUNT_ID, child_ref="d1", amount_sats=50_000,
                        idempotency_key="depth-alloc-01")["to_account_id"]
        a2 = l.allocate(caller_account_id=a1, child_ref="d2", amount_sats=40_000,
                        idempotency_key="depth-alloc-02")["to_account_id"]
        a3 = l.allocate(caller_account_id=a2, child_ref="d3", amount_sats=30_000,
                        idempotency_key="depth-alloc-03")["to_account_id"]
        self.assertEqual(len(l.ancestors(a3)), 4)  # root + 3 levels
        l.max_depth = 4
        self.assertTreasuryErr("max_tree_depth_exceeded", l.allocate,
                               caller_account_id=a3, child_ref="d4", amount_sats=10_000,
                               idempotency_key="depth-alloc-04")

    def test_randomized_tree_workload_preserves_conservation_every_step(self) -> None:
        import random
        rng = random.Random(20261231)
        self.fund_root(10_000_000, "90")
        active: set[str] = {ROOT_ACCOUNT_ID}
        closed_seen: set[str] = set()
        counter = 0
        for step in range(300):
            counter += 1
            live = sorted(active - closed_seen)
            choice = rng.choice(["alloc", "pay_int", "reclaim", "deposit", "freeze", "unfreeze", "sweep"])
            try:
                if choice == "alloc" and live:
                    par = rng.choice(live)
                    # discover existing direct child or create new
                    existing_children = [r["id"] for r in self.ledger.db().execute(
                        "SELECT id FROM accounts WHERE parent_id=? AND kind='account' AND status='active'",
                        (par,)).fetchall()]
                    if existing_children and rng.random() < 0.4:
                        res = self.ledger.allocate(caller_account_id=par, child_account_id=rng.choice(existing_children),
                                                   amount_sats=rng.randint(1, 500_000),
                                                   idempotency_key=f"rand-{step:04d}-alloc-key")
                    else:
                        res = self.ledger.allocate(caller_account_id=par, child_ref=f"node-{step}",
                                                   amount_sats=rng.randint(1, 500_000),
                                                   idempotency_key=f"rand-{step:04d}-alloc-key")
                    active.add(res["to_account_id"])
                elif choice == "pay_int" and len(live) >= 2:
                    payer = rng.choice(live)
                    others = [x for x in live if x != payer]
                    self.ledger.pay_internal(caller_account_id=payer, to_account_id=rng.choice(others),
                                             amount_sats=rng.randint(1, 100_000),
                                             idempotency_key=f"rand-{step:04d}-payint-key")
                elif choice == "reclaim":
                    nonroot = [x for x in live if x != ROOT_ACCOUNT_ID]
                    if nonroot:
                        ch = rng.choice(nonroot)
                        row = self.ledger.get_account(ch)
                        if row and row["parent_id"] and row["balance_sats"] > 0:
                            amt = rng.randint(1, row["balance_sats"])
                            self.ledger.reclaim(caller_account_id=row["parent_id"], child_account_id=ch,
                                                amount_sats=amt, idempotency_key=f"rand-{step:04d}-recl-key")
                elif choice == "deposit":
                    addr = self.ledger.public_account(ROOT_ACCOUNT_ID)["taproot_address"]
                    spk = coin.address_to_scriptpubkey(addr, "bcrt").hex()
                    txid_fake = f"{step + 1000:064x}"
                    op = f"{txid_fake}:{rng.randint(0, 5)}"
                    cur_pool = [
                        {"outpoint": r["outpoint"], "value_sats": int(r["value_sats"]),
                         "script_pubkey_hex": r["script_pubkey_hex"], "address": r["address"],
                         "confirmations": int(r["confirmations"])}
                        for r in self.ledger.db().execute("SELECT * FROM pool_utxos").fetchall()
                    ]
                    # Include spent inputs as no longer present (settle removes them from pool_utxos)
                    self.ledger.apply_chain_snapshot(
                        cur_pool + [{"outpoint": op, "value_sats": rng.randint(10_000, 500_000),
                                     "script_pubkey_hex": spk, "address": addr, "confirmations": 1}],
                        chain_tip_height=200 + step)
                elif choice == "freeze" and live:
                    victim = rng.choice([x for x in live if x != ROOT_ACCOUNT_ID] or [ROOT_ACCOUNT_ID])
                    if victim != ROOT_ACCOUNT_ID:
                        self.ledger.set_account_status_admin(account_id=victim, status="frozen")
                elif choice == "unfreeze" and live:
                    victim = rng.choice(live)
                    if victim != ROOT_ACCOUNT_ID and self.ledger.get_account(victim)["status"] == "frozen":
                        self.ledger.set_account_status_admin(account_id=victim, status="active")
                elif choice == "sweep":
                    self.ledger.sweep_expired()
            except TreasuryError:
                pass  # expected rejections (limits, insufficient funds, frozen target) keep books intact

            # Invariants checked after EVERY operation
            with self.ledger.lock:
                c = self.ledger.db()
                neg = c.execute("SELECT COUNT(*) n FROM accounts WHERE kind='account' AND balance_sats < 0").fetchone()["n"]
                self.assertEqual(neg, 0)
                liab = int(c.execute("SELECT SUM(balance_sats) s FROM accounts WHERE kind='account'").fetchone()["s"])
                clr = int(c.execute("SELECT balance_sats b FROM accounts WHERE id=?", (CLEARING_ACCOUNT_ID,)).fetchone()["b"])
                self.assertEqual(liab + clr, 0)
                bad_post = c.execute(
                    "SELECT COUNT(*) n FROM (SELECT journal_seq FROM lines GROUP BY journal_seq HAVING SUM(delta_sats) <> 0)"
                ).fetchone()["n"]
                self.assertEqual(bad_post, 0)
        self.assertTrue(self.ledger.verify_chain()["ok"])



    def test_cli_client_flags_accepted_in_any_position(self) -> None:
        import sys
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from treasury.cli import build_parser
        p = build_parser()
        cases = [
            (["--socket", "/tmp/a.sock", "--token-file", "/tmp/t1", "root-address"], "/tmp/t1", "/tmp/a.sock"),
            (["--socket", "/tmp/a.sock", "admin", "--token-file", "/tmp/t2", "overview"], "/tmp/t2", "/tmp/a.sock"),
            (["admin", "--socket", "/tmp/a.sock", "approve", "--token-file", "/tmp/t3", "auth_x", "--yes"], "/tmp/t3", "/tmp/a.sock"),
            (["admin", "approve", "auth_x", "--yes", "--token-file", "/tmp/t4", "--socket", "/tmp/b.sock"], "/tmp/t4", "/tmp/b.sock"),
        ]
        for argv, exp_tok, exp_sock in cases:
            a = p.parse_args(argv)
            self.assertEqual(getattr(a, "token_file", None), exp_tok, argv)
            self.assertEqual(getattr(a, "socket", None), exp_sock, argv)

    def test_systemd_unit_and_provision_script_dry_run(self) -> None:
        import subprocess
        root = Path(__file__).resolve().parent.parent
        unit = root / "systemd/treasuryd.service"
        self.assertTrue(unit.is_file())
        if __import__("shutil").which("systemd-analyze"):
            r = subprocess.run(["systemd-analyze", "verify", str(unit)],
                               capture_output=True, text=True, timeout=30)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        script = root / "scripts/provision-treasury.sh"
        r2 = subprocess.run(["/bin/sh", "-n", str(script)], capture_output=True, text=True, timeout=10)
        self.assertEqual(r2.returncode, 0, r2.stderr)
        # Dry-run (default) must succeed as non-root and write nothing
        r3 = subprocess.run([str(script), "--check"], capture_output=True, text=True, timeout=30)
        self.assertEqual(r3.returncode, 0, r3.stdout + r3.stderr)
        self.assertIn("Dry run complete", r3.stdout)


if __name__ == "__main__":
    unittest.main()
