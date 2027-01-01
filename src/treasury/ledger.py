"""Full-reserve recursive budget ledger with SQL-enforced invariants.

Model
-----
* Every agent principal owns ``kind='account'`` budget accounts with integer
  satoshi balances. Each non-clearing account has ``balance_sats >= 0`` enforced
  by SQL CHECK and a BEFORE UPDATE trigger.
* Money moves only by immutable double-entry postings (``journal`` + ``lines``)
  whose deltas sum to 0.  ``journal`` and ``lines`` reject UPDATE and DELETE at
  the SQL trigger level.  Each journal row updates account balances and appends
  an HMAC-chained ``audit_chain`` row inside the *same* SQLite transaction.
* Full-reserve conservation identity at all times:
        ``sum(account.balance_sats for kind='account') + balance(CLEARING) == 0``
    Internal transfers (``allocate``, ``pay_internal``, ``reclaim``) only shift
    balances between ``kind='account'`` rows — they never create value and total
    liabilities are invariant. Confirmed external UTXO deposits credit one
    account once per outpoint (``seen_outpoints`` PRIMARY KEY) and debit
    CLEARING; on-chain payouts debit one account ``-(amount+fee)`` and credit
    CLEARING ``+(amount+fee)`` while spending outpoints once (``spent_onchain``
    PRIMARY KEY). At settled equilibrium ``sum(tracked UTXO sats) == sum(all
    account balances) == -CLEARING.balance`` holds to the satoshi.

Concurrency: one process-wide ``RLock`` around ``BEGIN IMMEDIATE`` write txns,
per-thread SQLite connections, ``journal_mode=WAL``, ``synchronous=FULL``,
``foreign_keys=ON``. Nonce/idempotency keys are unique per scope and return the
exact cached response with zero side effects on duplicate retry; the same key
with a different request digest raises ``idempotency_conflict`` (HTTP 409).
"""

from __future__ import annotations

import contextlib
import hashlib
import hmac
import json
import re
import secrets
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Callable, Iterable, Iterator

from . import coin
from .errors import AuditIntegrityError, TreasuryError
from .keystore import KeyStore
from .util import (ACCOUNT_ID_RE, CHILD_REF_RE, MAX_SATS, OUTPOINT_RE,
                   SLUG_RE, canonical_json, hash_token, hex_digest,
                   is_strict_int, random_int_token, require_idempotency,
                   require_int_field, require_str)

ROOT_ACCOUNT_ID = "acct_00000000000000000000000000000000"
CLEARING_ACCOUNT_ID = "acct_fffffffffffffffffffffffffffffffe"

JOURNAL_KINDS = (
    "allocate", "pay_internal", "reclaim", "expiry_reclaim",
    "pool_deposit_credit", "payout",
)

DDL = r"""
CREATE TABLE IF NOT EXISTS meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS accounts (
  id TEXT PRIMARY KEY,
  parent_id TEXT REFERENCES accounts(id),
  child_ref TEXT NOT NULL,
  label TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('account', 'clearing')),
  is_root INTEGER NOT NULL DEFAULT 0 CHECK (is_root IN (0, 1)),
  status TEXT NOT NULL CHECK (status IN ('active', 'frozen', 'closed')),
  balance_sats INTEGER NOT NULL DEFAULT 0
    CHECK (kind <> 'account' OR balance_sats >= 0),
  enc_key TEXT NOT NULL DEFAULT '',
  pubkey_xonly TEXT NOT NULL DEFAULT '',
  taproot_address TEXT NOT NULL DEFAULT '',
  per_tx_limit_sats INTEGER CHECK (per_tx_limit_sats IS NULL OR per_tx_limit_sats >= 0),
  daily_limit_sats INTEGER CHECK (daily_limit_sats IS NULL OR daily_limit_sats >= 0),
  max_external_auto_sats INTEGER NOT NULL DEFAULT 0 CHECK (max_external_auto_sats >= 0),
  expires_at_ms INTEGER,
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  UNIQUE (parent_id, child_ref),
UNIQUE (taproot_address)
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS one_root_account ON accounts(is_root) WHERE is_root = 1;

CREATE TRIGGER IF NOT EXISTS acc_balance_nonneg BEFORE UPDATE ON accounts
WHEN NEW.kind = 'account' AND NEW.balance_sats < 0
BEGIN SELECT RAISE(ABORT, 'insufficient_balance'); END;

CREATE TRIGGER IF NOT EXISTS acc_immutable_kind BEFORE UPDATE OF kind ON accounts
BEGIN SELECT RAISE(ABORT, 'account_structure_immutable'); END;
CREATE TRIGGER IF NOT EXISTS acc_immutable_parent BEFORE UPDATE OF parent_id ON accounts
BEGIN SELECT RAISE(ABORT, 'account_structure_immutable'); END;
CREATE TRIGGER IF NOT EXISTS acc_immutable_id BEFORE UPDATE OF id ON accounts
BEGIN SELECT RAISE(ABORT, 'account_structure_immutable'); END;

CREATE TABLE IF NOT EXISTS journal (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  initiator_account_id TEXT,
  related_account_id TEXT,
  amount_sats INTEGER NOT NULL DEFAULT 0,
  fee_sats INTEGER NOT NULL DEFAULT 0,
  payer_outflow_sats INTEGER NOT NULL DEFAULT 0,
  memo TEXT NOT NULL DEFAULT '',
  onchain_txid TEXT,
  created_at_ms INTEGER NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS journal_unique_txid
  ON journal(onchain_txid) WHERE onchain_txid IS NOT NULL;
CREATE INDEX IF NOT EXISTS journal_actor_time ON journal(initiator_account_id, created_at_ms);
CREATE INDEX IF NOT EXISTS journal_related ON journal(related_account_id);

CREATE TABLE IF NOT EXISTS lines (
  journal_seq INTEGER NOT NULL REFERENCES journal(seq),
  line_no INTEGER NOT NULL,
  account_id TEXT NOT NULL REFERENCES accounts(id),
  delta_sats INTEGER NOT NULL,
  PRIMARY KEY (journal_seq, line_no)
) STRICT;
CREATE INDEX IF NOT EXISTS lines_account_seq ON lines(account_id, journal_seq);

CREATE TRIGGER IF NOT EXISTS journal_no_update BEFORE UPDATE ON journal
BEGIN SELECT RAISE(ABORT, 'journal_immutable'); END;
CREATE TRIGGER IF NOT EXISTS journal_no_delete BEFORE DELETE ON journal
BEGIN SELECT RAISE(ABORT, 'journal_immutable'); END;
CREATE TRIGGER IF NOT EXISTS lines_no_update BEFORE UPDATE ON lines
BEGIN SELECT RAISE(ABORT, 'journal_immutable'); END;
CREATE TRIGGER IF NOT EXISTS lines_no_delete BEFORE DELETE ON lines
BEGIN SELECT RAISE(ABORT, 'journal_immutable'); END;

CREATE TABLE IF NOT EXISTS idempotency (
  scope_account_id TEXT NOT NULL,
  endpoint TEXT NOT NULL,
  idem_key TEXT NOT NULL,
  request_digest TEXT NOT NULL,
  result_json TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL,
  PRIMARY KEY (scope_account_id, idem_key)
) STRICT;

CREATE TABLE IF NOT EXISTS tokens (
  token_hash TEXT PRIMARY KEY,
  account_id TEXT REFERENCES accounts(id),
  role TEXT NOT NULL CHECK (role IN ('account', 'admin')),
  label TEXT NOT NULL,
  revoked INTEGER NOT NULL DEFAULT 0 CHECK (revoked IN (0, 1)),
  created_at_ms INTEGER NOT NULL,
  expires_at_ms INTEGER
) STRICT;
CREATE INDEX IF NOT EXISTS tokens_acct ON tokens(account_id);

CREATE TABLE IF NOT EXISTS authorizations (
  id TEXT PRIMARY KEY,
  account_id TEXT NOT NULL REFERENCES accounts(id),
  kind TEXT NOT NULL CHECK (kind IN ('external_payout')),
  payload_json TEXT NOT NULL,
  intent_digest TEXT NOT NULL,
  max_debit_sats INTEGER NOT NULL CHECK (max_debit_sats >= 0),
  state TEXT NOT NULL CHECK (state IN ('pending_approval', 'approved', 'denied',
                                     'used', 'expired', 'bundle_active')),
  created_at_ms INTEGER NOT NULL,
  expires_at_ms INTEGER NOT NULL,
  decided_at_ms INTEGER
) STRICT;

CREATE TABLE IF NOT EXISTS seen_outpoints (
  outpoint TEXT PRIMARY KEY,
  value_sats INTEGER NOT NULL CHECK (value_sats > 0),
  script_pubkey_hex TEXT NOT NULL,
  height INTEGER NOT NULL,
  journal_seq INTEGER NOT NULL UNIQUE,
  created_at_ms INTEGER NOT NULL
) STRICT;

CREATE TRIGGER IF NOT EXISTS seen_no_change BEFORE UPDATE ON seen_outpoints
BEGIN SELECT RAISE(ABORT, 'seen_outpoints_immutable'); END;
CREATE TRIGGER IF NOT EXISTS seen_no_del BEFORE DELETE ON seen_outpoints
BEGIN SELECT RAISE(ABORT, 'seen_outpoints_immutable'); END;

CREATE TABLE IF NOT EXISTS known_change_outpoints (
  outpoint TEXT PRIMARY KEY,
  expected_value_sats INTEGER NOT NULL CHECK (expected_value_sats >= 0),
  script_pubkey_hex TEXT NOT NULL,
  txid TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS spent_onchain (
  outpoint TEXT PRIMARY KEY,
  value_sats INTEGER NOT NULL CHECK (value_sats > 0),
  txid TEXT NOT NULL,
  journal_seq INTEGER NOT NULL,
  created_at_ms INTEGER NOT NULL
) STRICT;

CREATE TRIGGER IF NOT EXISTS spent_no_change BEFORE UPDATE ON spent_onchain
BEGIN SELECT RAISE(ABORT, 'spent_onchain_immutable'); END;
CREATE TRIGGER IF NOT EXISTS spent_no_del BEFORE DELETE ON spent_onchain
BEGIN SELECT RAISE(ABORT, 'spent_onchain_immutable'); END;

CREATE TABLE IF NOT EXISTS pool_utxos (
  outpoint TEXT PRIMARY KEY,
  txid TEXT NOT NULL,
  vout INTEGER NOT NULL,
  value_sats INTEGER NOT NULL CHECK (value_sats > 0),
  script_pubkey_hex TEXT NOT NULL,
  address TEXT NOT NULL,
  confirmations INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE TABLE IF NOT EXISTS utxo_locks (
  outpoint TEXT PRIMARY KEY,
  lock_id TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS prepared_payouts (
  txid TEXT PRIMARY KEY,
  lock_id TEXT NOT NULL UNIQUE,
  payer_account_id TEXT NOT NULL REFERENCES accounts(id),
  authorization_id TEXT,
  status TEXT NOT NULL CHECK (status IN ('prepared', 'settled', 'aborted')),
  tx_hex TEXT NOT NULL,
  amount_sats INTEGER NOT NULL,
  fee_sats INTEGER NOT NULL,
  input_sats INTEGER NOT NULL,
  change_sats INTEGER NOT NULL,
  destination_sats_json TEXT NOT NULL,
  inputs_json TEXT NOT NULL,
  change_outputs_json TEXT NOT NULL,
  memo TEXT NOT NULL DEFAULT '',
  idem_key TEXT,
  request_digest TEXT NOT NULL DEFAULT '',
  journal_seq INTEGER,
  created_at_ms INTEGER NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS prepared_auth_running
  ON prepared_payouts(authorization_id) WHERE authorization_id IS NOT NULL AND status <> 'aborted';
CREATE UNIQUE INDEX IF NOT EXISTS prepared_payer_idem_running
  ON prepared_payouts(payer_account_id, idem_key) WHERE idem_key IS NOT NULL AND status <> 'aborted';

CREATE TABLE IF NOT EXISTS audit_chain (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL CHECK (kind IN ('journal', 'event')),
  body_json TEXT NOT NULL,
  prev_mac TEXT NOT NULL,
  entry_mac TEXT NOT NULL
) STRICT;

CREATE TRIGGER IF NOT EXISTS audit_no_update BEFORE UPDATE ON audit_chain
BEGIN SELECT RAISE(ABORT, 'audit_chain_immutable'); END;
CREATE TRIGGER IF NOT EXISTS audit_no_delete BEFORE DELETE ON audit_chain
BEGIN SELECT RAISE(ABORT, 'audit_chain_immutable'); END;
"""


class Ledger:
    """Durable transactional bank ledger owned exclusively by ``treasuryd``."""

    def __init__(self, db_path: str | Path, *, keystore: KeyStore,
                 network_hrp: str = "bcrt", network_name: str = "regtest",
                 max_depth: int = 32, clock: Callable[[], float] | None = None):
        if network_hrp not in ("bc", "tb", "bcrt"):
            raise ValueError(f"unsupported Bitcoin hrp {network_hrp!r}")
        self.db_path = str(db_path)
        self.keystore = keystore
        self.network_hrp = network_hrp
        self.network_name = network_name
        self.max_depth = int(max_depth)
        self.clock = clock if clock is not None else time.time
        self.lock = threading.RLock()
        self._local = threading.local()
        self._audit_key = keystore.derive_domain_key(b"treasury-audit-hmac-v1")
        Path(self.db_path).parent.mkdir(parents=True, exist_ok=True)
        prev_max: int | None = None
        with contextlib.suppress(sqlite3.Error):
            conn = sqlite3.connect(self.db_path)
            try:  # read last audit timestamp monotonic across restart
                r = conn.execute("SELECT body_json FROM audit_chain ORDER BY seq DESC LIMIT 1").fetchone()
                if r is not None:
                    prev_max = json.loads(r[0]).get("at_ms")
            finally:
                conn.close()
        self._last_ts_ms = int(prev_max or 0)
        try:
            self._init_db()
        except BaseException:
            self.close()
            raise

    def db(self) -> sqlite3.Connection:
        conn = getattr(self._local, "conn", None)
        if conn is None:
            conn = sqlite3.connect(self.db_path, timeout=15.0,
                                   isolation_level=None, check_same_thread=True)
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA foreign_keys = ON")
            conn.execute("PRAGMA journal_mode = WAL")
            conn.execute("PRAGMA synchronous = FULL")
            conn.execute("PRAGMA busy_timeout = 15000")
            self._local.conn = conn
        return conn

    def close(self) -> None:
        conn = getattr(self._local, "conn", None)
        if conn is not None:
            conn.close()
            self._local.conn = None

    def _wall_ms(self) -> int:
        return int(self.clock() * 1000)

    def _now_ms(self) -> int:
        ms = int(self.clock() * 1000)
        if ms <= self._last_ts_ms:
            ms = self._last_ts_ms + 1
        self._last_ts_ms = ms
        return ms

    @contextlib.contextmanager
    def _txn(self) -> Iterator[sqlite3.Connection]:
        with self.lock:
            conn = self.db()
            conn.execute("BEGIN IMMEDIATE")
            try:
                yield conn
            except BaseException:
                with contextlib.suppress(sqlite3.Error):
                    conn.execute("ROLLBACK")
                raise
            else:
                try:
                    conn.execute("COMMIT")
                except BaseException:
                    with contextlib.suppress(sqlite3.Error):
                        conn.execute("ROLLBACK")
                    raise

    def _init_db(self) -> None:
        # executescript on bootstrap only (CREATE IF NOT EXISTS DDL); money rows are
        # always created/modified in explicit BEGIN IMMEDIATE transactions below.
        self.db().executescript(DDL)
        with self._txn() as c:
            now = self._now_ms()
            self._ensure_bootstrap_accounts_tx(c, now)
            self._append_audit_tx(c, "event", {"type": "ledger_open",
                                               "network_hrp": self.network_hrp,
                                               "network": self.network_name}, now)
        rep = self.verify_chain()
        if not rep["ok"]:
            raise AuditIntegrityError(rep["reason"])

    def _new_priv_and_account_identity(self, account_id: str) -> tuple[str, str, str]:
        enc_key, _priv, x32, _comp33 = self.keystore.make_keypair(account_id)
        address = coin.p2tr_address_for_internal_key(x32, self.network_hrp)
        return enc_key, x32.hex(), address

    def _ensure_bootstrap_accounts_tx(self, c: sqlite3.Connection, now: int) -> None:
        root = c.execute("SELECT id FROM accounts WHERE id=?", (ROOT_ACCOUNT_ID,)).fetchone()
        if root is None:
            enc_key, xonly_hex, addr = self._new_priv_and_account_identity(ROOT_ACCOUNT_ID)
            c.execute(
                "INSERT INTO accounts(id,parent_id,child_ref,label,kind,is_root,status,balance_sats,"
                "enc_key,pubkey_xonly,taproot_address,per_tx_limit_sats,daily_limit_sats,"
                "max_external_auto_sats,expires_at_ms,created_at_ms,updated_at_ms) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (ROOT_ACCOUNT_ID, None, "root", "Parent Reserve Root (Human Root Treasury)",
                 "account", 1, "active", 0, enc_key, xonly_hex, addr, None, None, 0, None, now, now))
        clr = c.execute("SELECT id FROM accounts WHERE id=?", (CLEARING_ACCOUNT_ID,)).fetchone()
        if clr is None:
            c.execute(
                "INSERT INTO accounts(id,parent_id,child_ref,label,kind,is_root,status,balance_sats,"
                "enc_key,pubkey_xonly,taproot_address,per_tx_limit_sats,daily_limit_sats,"
                "max_external_auto_sats,expires_at_ms,created_at_ms,updated_at_ms) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (CLEARING_ACCOUNT_ID, None, "__clearing", "Blockchain UTXO full-reserve clearing",
                 "clearing", 0, "active", 0, "", "", "", 0, 0, 0, None, now, now))

    # ------------------------------------------------------------------
    # Append-only audit and journal helpers (all internal _tx[c] helpers)

    def _hmac(self, seq: int, prev_mac: str, body_json: str) -> str:
        msg = (b"treasury-audit-mac-v1\x00" + str(seq).encode("ascii") + b"\x00"
               + bytes.fromhex(prev_mac) + b"\x00" + body_json.encode("utf-8"))
        return hmac.new(self._audit_key, msg, hashlib.sha256).hexdigest()

    def _append_audit_tx(self, c: sqlite3.Connection, kind: str,
                         payload: dict[str, Any], at_ms: int) -> int:
        last = c.execute("SELECT seq, entry_mac FROM audit_chain ORDER BY seq DESC LIMIT 1").fetchone()
        seq = int(last["seq"]) + 1 if last is not None else 1
        prev_mac = str(last["entry_mac"]) if last is not None else "0" * 64
        body_obj = {"at_ms": int(at_ms), "payload": payload}
        body_json = canonical_json(body_obj).decode("utf-8")
        mac = self._hmac(seq, prev_mac, body_json)
        c.execute(
            "INSERT INTO audit_chain(seq, kind, body_json, prev_mac, entry_mac) VALUES(?,?,?,?,?)",
            (seq, kind, body_json, prev_mac, mac))
        return seq

    def _post_journal_tx(
        self, c: sqlite3.Connection, *,
        kind: str,
        lines: list[tuple[str, int]],  # (account_id, delta)
        initiator_account_id: str | None = None,
        related_account_id: str | None = None,
        amount_sats: int = 0,
        fee_sats: int = 0,
        memo: str = "",
        onchain_txid: str | None = None,
        spent_outpoints: list[tuple[str, int]] | None = None,
        now_ms: int | None = None,
    ) -> int:
        kind = require_str(kind, "kind", max_len=32)
        if kind not in JOURNAL_KINDS:
            raise ValueError(f"unknown journal kind {kind!r}")
        if not lines:
            raise ValueError("journal needs at least one line")
        if sum(d for _, d in lines) != 0:
            raise ValueError("zero-sum posting invariant violated")
        for aid, d in lines:
            if not is_strict_int(d) or abs(d) > MAX_SATS + 1:
                raise ValueError("invalid delta in journal line")
            exists = c.execute("SELECT 1 FROM accounts WHERE id=?", (aid,)).fetchone()
            if exists is None:
                raise ValueError(f"unknown account {aid} in posting")
        now = self._now_ms() if now_ms is None else int(now_ms)
        actor_net = (sum(d for aid, d in lines if aid == initiator_account_id)
                     if initiator_account_id is not None else 0)
        payer_outflow = -actor_net if actor_net < 0 else 0

        try:
            cur = c.execute(
                "INSERT INTO journal(kind, initiator_account_id, related_account_id, amount_sats, "
                "fee_sats, payer_outflow_sats, memo, onchain_txid, created_at_ms) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (kind, initiator_account_id, related_account_id, int(amount_sats), int(fee_sats),
                 int(payer_outflow), str(memo)[:200], onchain_txid, now))
            jseq = int(cur.lastrowid)
        except sqlite3.IntegrityError as exc:
            msg = str(exc)
            if "unique" in msg.lower() and onchain_txid is not None:
                raise TreasuryError("payout_already_settled",
                                    "transaction already recorded in ledger", status=409) from exc
            raise

        for i, (aid, delta) in enumerate(lines):
            c.execute("INSERT INTO lines(journal_seq, line_no, account_id, delta_sats) VALUES(?,?,?,?)",
                      (jseq, i, aid, int(delta)))
            if delta != 0:
                cur = c.execute(
                    "UPDATE accounts SET balance_sats = balance_sats + ?, updated_at_ms = ? WHERE id = ?",
                    (int(delta), now, aid))
                if cur.rowcount != 1:
                    raise RuntimeError("balance row update count mismatch")

        if spent_outpoints:
            for outpoint, value_sats in spent_outpoints:
                try:
                    c.execute(
                        "INSERT INTO spent_onchain(outpoint, value_sats, txid, journal_seq, created_at_ms) "
                        "VALUES(?,?,?,?,?)",
                        (outpoint, int(value_sats), onchain_txid or "", jseq, now))
                except sqlite3.IntegrityError as exc:
                    raise TreasuryError("utxo_already_spent",
                                        f"outpoint {outpoint[:20]}.. already spent in ledger",
                                        status=409) from exc

        self._append_audit_tx(c, "journal", {
            "journal_seq": jseq,
            "kind": kind,
            "initiator_account_id": initiator_account_id,
            "related_account_id": related_account_id,
            "amount_sats": int(amount_sats),
            "fee_sats": int(fee_sats),
            "memo": str(memo)[:200],
            "onchain_txid": onchain_txid,
            "lines": [{"line_no": i, "account_id": aid, "delta_sats": int(d)}
                      for i, (aid, d) in enumerate(lines)],
            "spent_outpoints": [
                {"outpoint": op, "value_sats": int(vs)} for op, vs in (spent_outpoints or [])
            ],
        }, now)
        return jseq

    def verify_chain(self, *, raise_error: bool = False) -> dict:
        """Verify full HMAC chain, relational consistency, and replay balances.

        Replays every journal line from immutable audit payload and verifies the
        resulting balance of EVERY account equals ``accounts.balance_sats``, then
        re-checks journal uniqueness and ``sum(accounts) == -CLEARING``.
        """
        with self.lock:
            c = self.db()
            c.execute("BEGIN")
            try:
                rows = c.execute("SELECT seq, kind, body_json, prev_mac, entry_mac FROM audit_chain ORDER BY seq").fetchall()
                prev_mac = "0" * 64
                expected_seq = 1
                replay_bal: dict[str, int] = {}
                seen_jseqs: set[int] = set()
                n_journals = 0
                for row in rows:
                    seq = int(row["seq"])
                    kind = str(row["kind"])
                    body_str = str(row["body_json"])
                    this_prev = str(row["prev_mac"])
                    this_mac = str(row["entry_mac"])
                    err = None
                    if seq != expected_seq:
                        err = f"seq gap at {seq} expected {expected_seq}"
                    elif this_prev != prev_mac:
                        err = f"prev_mac broken at seq {seq}"
                    else:
                        try:
                            parsed = json.loads(body_str)
                            if canonical_json(parsed).decode("utf-8") != body_str:
                                err = f"non-canonical audit JSON at seq {seq}"
                            expected_mac = self._hmac(seq, this_prev, body_str)
                            if not hmac.compare_digest(expected_mac, this_mac):
                                err = f"HMAC mismatch at seq {seq} (tamper or missing master key)"
                            if kind == "journal":
                                p = parsed["payload"]
                                js = int(p["journal_seq"])
                                jrow = c.execute(
                                    "SELECT kind,initiator_account_id,related_account_id,amount_sats,"
                                    "fee_sats,memo,onchain_txid,created_at_ms FROM journal WHERE seq=?",
                                    (js,)).fetchone()
                                if jrow is None:
                                    err = f"relational journal row {js} missing in chain"
                                else:
                                    expected_j = {
                                        "journal_seq": js, "kind": jrow["kind"],
                                        "initiator_account_id": jrow["initiator_account_id"],
                                        "related_account_id": jrow["related_account_id"],
                                        "amount_sats": int(jrow["amount_sats"]),
                                        "fee_sats": int(jrow["fee_sats"]),
                                        "memo": jrow["memo"],
                                        "onchain_txid": jrow["onchain_txid"],
                                        "lines": p["lines"],
                                        "spent_outpoints": p.get("spent_outpoints", []),
                                    }
                                    # Note integer memo truncation consistent
                                    if expected_j != p:
                                        err = f"journal body divergence at journal_seq {js}"
                                rel_lines = [
                                    {"line_no": int(x["line_no"]), "account_id": x["account_id"],
                                     "delta_sats": int(x["delta_sats"])}
                                    for x in c.execute(
                                        "SELECT line_no, account_id, delta_sats FROM lines WHERE journal_seq=? ORDER BY line_no",
                                        (js,)).fetchall()
                                ]
                                if err is None and rel_lines != p["lines"]:
                                    err = f"journal lines mismatch at journal_seq {js}"
                                if err is None:
                                    if js in seen_jseqs:
                                        err = f"duplicate journal_seq {js} in audit chain"
                                    seen_jseqs.add(js)
                                if err is None:
                                    for item in p["lines"]:
                                        aid = item["account_id"]
                                        replay_bal[aid] = replay_bal.get(aid, 0) + int(item["delta_sats"])
                                    n_journals += 1
                        except Exception as e:  # noqa: BLE001
                            err = f"audit validation error at seq {seq}: {e}"
                    if err is not None:
                        out = {"ok": False, "first_bad_seq": seq, "reason": err,
                               "records": expected_seq - 1}
                        c.execute("ROLLBACK")
                        if raise_error:
                            raise AuditIntegrityError(err)
                        return out
                    prev_mac = this_mac
                    expected_seq += 1

                healthy_accounts = [
                    r for r in c.execute("SELECT id, balance_sats FROM accounts")
                ]
                actual_bal = {r["id"]: int(r["balance_sats"]) for r in healthy_accounts}
                rel_j_count = int(c.execute("SELECT COUNT(*) AS n FROM journal").fetchone()["n"])
                if rel_j_count != n_journals:
                    out = {"ok": False, "first_bad_seq": n_journals,
                           "reason": f"journal count {rel_j_count} != audit journal count {n_journals}"}
                    c.execute("ROLLBACK")
                    if raise_error:
                        raise AuditIntegrityError(out["reason"])
                    return out
                all_ids = set(actual_bal) | set(replay_bal)
                for aid in sorted(all_ids):
                    b1 = replay_bal.get(aid, 0)
                    b2 = actual_bal.get(aid, 0)
                    if b1 != b2 or b2 < 0 and aid != CLEARING_ACCOUNT_ID:
                        if b1 != b2:
                            reason = f"account balance replay mismatch for {aid}: replay={b1} db={b2}"
                            c.execute("ROLLBACK")
                            if raise_error:
                                raise AuditIntegrityError(reason)
                            return {"ok": False, "reason": reason, "account_id": aid}
                sum_a = sum(v for k, v in actual_bal.items() if k != CLEARING_ACCOUNT_ID)
                clr_bal = actual_bal.get(CLEARING_ACCOUNT_ID, 0)
                c.execute("COMMIT")
                ok_cons = (sum_a + clr_bal == 0)
                head_mac = prev_mac
                return {
                    "ok": bool(ok_cons),
                    "records": expected_seq - 1,
                    "journal_entries": n_journals,
                    "accounts_checked": len(actual_bal),
                    "head_mac": head_mac,
                    "outstanding_liabilities_sats": sum_a,
                    "clearing_balance_sats": clr_bal,
                    "reason": None if ok_cons else "global clearing sum nonzero",
                }
            finally:
                conn_now = c.in_transaction
                if conn_now:
                    with contextlib.suppress(sqlite3.Error):
                        c.execute("ROLLBACK")

    # ------------------------------------------------------------------
    # Account queries & tree helpers

    @staticmethod
    def _row_dict(row: sqlite3.Row | None) -> dict[str, Any] | None:
        return dict(row) if row is not None else None

    def _get_row_tx(self, c: sqlite3.Connection, aid: str, include_enc: bool = False) -> dict | None:
        r = c.execute("SELECT * FROM accounts WHERE id = ?", (aid,)).fetchone()
        if r is None:
            return None
        d = dict(r)
        if not include_enc:
            d.pop("enc_key", None)
        return d

    def get_account(self, aid: str, include_enc: bool = False) -> dict | None:
        with self.lock:
            return self._get_row_tx(self.db(), aid, include_enc=include_enc)

    def account_by_address(self, address: str) -> dict | None:
        with self.lock:
            r = self.db().execute("SELECT id FROM accounts WHERE taproot_address=?",
                                  (address,)).fetchone()
            return self._get_row_tx(self.db(), r["id"], include_enc=False) if r else None

    def tracked_addresses(self, include_root: bool = True) -> dict[str, str]:
        """Map ``taproot_address`` -> ``account_id`` for all non-clearing accounts."""
        cond = " AND is_root = 0" if not include_root else ""
        q = f"SELECT taproot_address, id FROM accounts WHERE kind='account'{cond}"
        with self.lock:
            rows = self.db().execute(q).fetchall()
            return {r["taproot_address"]: r["id"] for r in rows if r["taproot_address"]}

    def accounts_count(self) -> int:
        return int(self.db().execute("SELECT COUNT(*) n FROM accounts WHERE kind='account'").fetchone()["n"])

    def _subtree_ids_tx(self, c: sqlite3.Connection, aid: str) -> list[str]:
        rows = c.execute(
            "WITH RECURSIVE sub(id) AS ("
            "  SELECT ? UNION ALL SELECT a.id FROM accounts a JOIN sub s ON a.parent_id = s.id"
            ") SELECT id FROM sub ORDER BY id", (aid,)).fetchall()
        return [r["id"] for r in rows]

    def subtree_ids(self, aid: str) -> set[str]:
        with self.lock:
            return set(self._subtree_ids_tx(self.db(), aid))

    def _ancestor_ids_tx(self, c: sqlite3.Connection, aid: str) -> list[str]:
        rows = c.execute(
            "WITH RECURSIVE anc(id, parent_id, depth) AS ("
            "  SELECT id, parent_id, 0 FROM accounts WHERE id = ?"
            "  UNION ALL SELECT a.id, a.parent_id, anc.depth + 1 FROM accounts a "
            "  JOIN anc ON a.id = anc.parent_id"
            ") SELECT id, depth FROM anc ORDER BY depth DESC", (aid,)).fetchall()
        # ORDER BY depth DESC visits root first (max depth -> 0 self).
        return [r["id"] for r in rows]

    def ancestors(self, aid: str) -> list[str]:
        with self.lock:
            return self._ancestor_ids_tx(self.db(), aid)

    def _is_frozen_or_inherited_tx(self, c: sqlite3.Connection, aid: str) -> str | None:
        ids = self._ancestor_ids_tx(c, aid)
        if not ids:
            return "unknown_account"
        qmarks = ",".join("?" for _ in ids)
        frozen = c.execute(
            f"SELECT id, status FROM accounts WHERE id IN ({qmarks}) AND status IN ('frozen','closed') LIMIT 1",
            tuple(ids)).fetchone()
        return (frozen["status"] if frozen is not None else None)

    def _public_account_tx(self, c: sqlite3.Connection, row: dict | sqlite3.Row, now_ms: int) -> dict:
        aid = row["id"]
        reserved = self._reserved_sats_tx(c, aid, now_ms)
        bal = int(row["balance_sats"])
        state = str(row["status"])
        if state == "active":
            anc = self._is_frozen_or_inherited_tx(c, aid)
            if anc == "frozen":
                state = "frozen"
        exp_ms = row["expires_at_ms"]
        return {
            "account_id": aid,
            "parent_account_id": row["parent_id"],
            "child_ref": row["child_ref"],
            "label": row["label"],
            "kind": row["kind"],
            "is_root": bool(row["is_root"]),
            "status": state,
            "balance_sats": bal,
            "reserved_sats": reserved,
            "available_sats": max(0, bal - reserved),
            "pubkey_xonly": row["pubkey_xonly"],
            "taproot_address": row["taproot_address"],
            "per_tx_limit_sats": row["per_tx_limit_sats"],
            "daily_limit_sats": row["daily_limit_sats"],
            "auto_external_limit_sats": int(row["max_external_auto_sats"] or 0),
            "effective_daily_limit_sats": row["daily_limit_sats"],
            "spent_24h_sats": self._spent_window_sats_tx(c, aid, now_ms, 86_400_000),
            "expires_at_ms": exp_ms,
            "expires_at": int(exp_ms // 1000) if exp_ms is not None else None,
            "created_at_ms": int(row["created_at_ms"]),
            "network_hrp": self.network_hrp,
            "network": self.network_name,
        }

    def public_account(self, aid: str) -> dict | None:
        with self.lock:
            c = self.db()
            r = self._get_row_tx(c, aid, include_enc=False)
            return self._public_account_tx(c, r, self._wall_ms()) if r else None

    def subtree_accounts(self, root_aid: str) -> list[dict]:
        with self.lock:
            c = self.db()
            ids = self._subtree_ids_tx(c, root_aid)
            if not ids:
                return []
            qmarks = ",".join("?" for _ in ids)
            rows = c.execute(f"SELECT * FROM accounts WHERE id IN ({qmarks})", tuple(ids)).fetchall()
            now = self._wall_ms()
            items = [self._public_account_tx(c, r, now) for r in rows]
            by_id = {x["account_id"]: x for x in items}
            depth_map: dict[str, int] = {}
            for item in items:
                aid = item["account_id"]
                d = 0
                pp = item["parent_account_id"]
                while pp and pp in by_id and d <= len(items):
                    d += 1
                    pp = by_id[pp]["parent_account_id"]
                depth_map[aid] = d
            items.sort(key=lambda x: (depth_map[x["account_id"]], x["account_id"]))
            return items

    def _reserved_sats_tx(self, c: sqlite3.Connection, aid: str,
                          now_wall_ms: int, exclude_auth_id: str | None = None) -> int:
        # Unresolved prepared payouts reserve their exact immutable debit (amount + fee)
        # until settled or aborted, independent of authorization state or TTL.
        qp = ("SELECT COALESCE(SUM(amount_sats + fee_sats), 0) AS s FROM prepared_payouts "
              "WHERE payer_account_id = ? AND status = 'prepared'")
        prep_params: list[Any] = [aid]
        if exclude_auth_id is not None:
            qp += " AND (authorization_id IS NULL OR authorization_id != ?)"
            prep_params.append(exclude_auth_id)
        prep_sum = int(c.execute(qp, tuple(prep_params)).fetchone()["s"])

        # Remaining unexpired approved/bundle_active authorizations lock max_debit_sats;
        # exclude those already holding a live 'prepared' row (counted above at exact debit).
        qa = ("SELECT COALESCE(SUM(max_debit_sats), 0) AS s FROM authorizations "
              "WHERE account_id = ? AND state IN ('approved', 'bundle_active') AND expires_at_ms > ? "
              "AND NOT EXISTS (SELECT 1 FROM prepared_payouts pp "
              "WHERE pp.authorization_id = authorizations.id AND pp.status = 'prepared')")
        auth_params: list[Any] = [aid, int(now_wall_ms)]
        if exclude_auth_id is not None:
            qa += " AND id <> ?"
            auth_params.append(exclude_auth_id)
        auth_sum = int(c.execute(qa, tuple(auth_params)).fetchone()["s"])
        return prep_sum + auth_sum

    def _spent_window_sats_tx(self, c: sqlite3.Connection, aid: str, now_ms: int, window_ms: int) -> int:
        r = c.execute(
            "SELECT COALESCE(SUM(payer_outflow_sats), 0) AS s FROM journal "
            "WHERE initiator_account_id=? AND created_at_ms > ?",
            (aid, int(now_ms) - int(window_ms))).fetchone()
        return int(r["s"] if r is not None else 0)

    def _check_outflow_policy_tx(
        self, c: sqlite3.Connection, actor_row: dict, outflow_sats_gross: int, *, now_ms: int, now_wall_ms: int,
        extra_in_flight_outflow_sats: int = 0, purpose: str = "transfer",
        limit_exclude_auth_id: str | None = None,
    ) -> None:
        if actor_row["status"] == "closed":
            raise TreasuryError("account_closed", f"payer account {actor_row['id']} is closed", status=409)
        inh = self._is_frozen_or_inherited_tx(c, actor_row["id"])
        if inh == "closed":
            raise TreasuryError("account_closed", "an ancestor budget is closed", status=409)
        if actor_row["status"] == "frozen" or inh == "frozen":
            raise TreasuryError("account_frozen", "account or ancestor is frozen", status=403)
        exp = actor_row["expires_at_ms"]
        if exp is not None and int(exp) <= int(now_wall_ms):
            raise TreasuryError("account_expired", "account budget expired and is reclaimable", status=409)
        if actor_row["status"] != "active":
            raise TreasuryError("account_not_active", f"payer status {actor_row['status']}", status=409)
        if actor_row["kind"] != "account":
            raise TreasuryError("forbidden_account_kind", "clearing account cannot transact", status=403)

        # Also count pending in-flight reservation outflow for idempotent direct checks.
        pt = int(actor_row["per_tx_limit_sats"]) if actor_row["per_tx_limit_sats"] is not None else None
        if pt is not None and outflow_sats_gross > int(pt):
            raise TreasuryError("per_tx_limit_exceeded",
                                f"requested outflow {outflow_sats_gross} exceeds per-tx limit {pt}", status=403)
        dl = int(actor_row["daily_limit_sats"]) if actor_row["daily_limit_sats"] is not None else None
        if dl is not None:
            used = self._spent_window_sats_tx(c, actor_row["id"], now_ms, 86_400_000)
            # In-flight prepared reservations (unresolved broadcasts) should not double-block;
            # caller passes exact extra_sats when needed (0 since serialized spend gate).
            if used + outflow_sats_gross + extra_in_flight_outflow_sats > dl:
                raise TreasuryError("daily_limit_exceeded",
                                    f"24h outflow limit {dl} exceeded (used {used})", status=403)

    # ------------------------------------------------------------------
    # Full-reserve lazy TTL sweep: expired subtrees roll up to nearest non-expired ancestor.

    def _sweep_expired_tx(self, c: sqlite3.Connection, restrict_desc_of: str | None,
                          now_ms: int, now_wall_ms: int) -> list[dict]:
        if restrict_desc_of is None:
            c_query = ("SELECT id FROM accounts "
                       "WHERE kind='account' AND is_root=0 AND status != 'closed' "
                       "AND expires_at_ms IS NOT NULL AND expires_at_ms <= ?")
            cand_rows = c.execute(c_query, (now_wall_ms,)).fetchall()
        else:
            ids = self._subtree_ids_tx(c, restrict_desc_of)
            if not ids:
                return []
            qm = ",".join("?" for _ in ids)
            cand_rows = c.execute(
                f"SELECT id FROM accounts WHERE kind='account' AND is_root=0 "
                f"AND status != 'closed' AND expires_at_ms IS NOT NULL AND expires_at_ms <= ? "
                f"AND id IN ({qm})", (now_wall_ms, *ids)).fetchall()

        # Close the expired subtree closure: every non-root, non-clearing account under an
        # expired budget (including non-expiring or later-expiring descendants) is closed
        # together so no balance is ever stranded under a closed ancestor.
        to_close: set[str] = set()
        for cand in cand_rows:
            for sub_id in self._subtree_ids_tx(c, cand["id"]):
                if sub_id in to_close or sub_id == ROOT_ACCOUNT_ID or sub_id == CLEARING_ACCOUNT_ID:
                    continue
                row = self._get_row_tx(c, sub_id, include_enc=False)
                if (row is None or row["kind"] != "account" or row["is_root"]
                        or row["status"] == "closed"):
                    continue
                to_close.add(sub_id)

        # Deepest-first so each account is closed once and never targets an intermediate
        # account that is itself being closed in this sweep.
        depth = {aid: len(self._ancestor_ids_tx(c, aid)) for aid in to_close}
        ordered_ids = sorted(to_close, key=lambda aid: (-depth[aid], aid))

        events: list[dict] = []
        for aid in ordered_ids:
            cur = self._get_row_tx(c, aid, include_enc=False)
            if cur is None or cur["status"] == "closed" or cur["is_root"] or cur["kind"] != "account":
                continue
            # Nearest non-closed, non-expired ancestor not itself being closed in this sweep.
            target_id: str | None = None
            pid = cur["parent_id"]
            while pid is not None and pid != CLEARING_ACCOUNT_ID:
                anc = self._get_row_tx(c, pid, include_enc=False)
                if anc is None:
                    break
                if (pid not in to_close and anc["kind"] == "account"
                        and anc["status"] != "closed"
                        and (anc["expires_at_ms"] is None
                             or int(anc["expires_at_ms"]) > int(now_wall_ms))):
                    target_id = pid
                    break
                pid = anc["parent_id"]
            if target_id is None:
                # Never close an account if no live target ancestor exists to hold its funds.
                continue
            bal = int(cur["balance_sats"])
            jseq = None
            if bal > 0:
                jseq = self._post_journal_tx(
                    c, kind="expiry_reclaim",
                    lines=[(aid, -bal), (target_id, bal)],
                    initiator_account_id=target_id, related_account_id=aid,
                    amount_sats=bal, memo="automatic TTL clawback", now_ms=now_ms)
            c.execute("UPDATE accounts SET status='closed', "
                      "expires_at_ms=COALESCE(expires_at_ms, ?), updated_at_ms=? WHERE id=?",
                      (now_wall_ms, now_ms, aid))
            events.append({"child_account_id": aid, "from_account_id": aid,
                           "to_account_id": target_id, "reclaimed_sats": bal,
                           "amount_sats": bal, "journal_seq": jseq, "reason": "ttl_expired"})
        return events

    def sweep_expired(self) -> list[dict]:
        with self._txn() as c:
            nowms = self._now_ms()
            return self._sweep_expired_tx(c, None, nowms, self._wall_ms())

    # ------------------------------------------------------------------
    # Token principals (capability-based authentication; never trust model body IDs)

    def issue_token(self, *, role: str, account_id: str | None = None, label: str = "",
                    ttl_seconds: int | None = None) -> dict:
        if role not in ("account", "admin"):
            raise TreasuryError("bad_request", "role must be 'account' or 'admin'")
        if role == "account":
            if not account_id or not ACCOUNT_ID_RE.match(account_id):
                raise TreasuryError("bad_request", "account_id required for account token")
        else:
            account_id = None
        token_value = random_int_token("tok_")
        th = hash_token(token_value)
        label = str(label or "")[:80]
        with self._txn() as c:
            if role == "account":
                found = self._get_row_tx(c, account_id, include_enc=False)
                if found is None or found["kind"] != "account" or found["status"] == "closed":
                    raise TreasuryError("not_found", "account does not exist or is closed", status=404)
            exp_ms = (self._wall_ms() + int(ttl_seconds) * 1000) if ttl_seconds else None
            now = self._now_ms()
            c.execute("INSERT INTO tokens(token_hash, account_id, role, label, revoked, created_at_ms, expires_at_ms) VALUES(?,?,?,?,0,?,?)",
                      (th, account_id, role, label, now, exp_ms))
            self._append_audit_tx(c, "event", {
                "type": "token_issued", "role": role, "account_id": account_id,
                "label": label, "token_hash": th, "expires_at_ms": exp_ms,
            }, now)
        return {"token": token_value, "role": role, "account_id": account_id, "token_hash": th}

    def lookup_token(self, token_value: str) -> dict:
        th = hash_token(token_value)
        wall = self._wall_ms()
        with self.lock:
            r = self.db().execute(
                "SELECT account_id, role, label, revoked, expires_at_ms FROM tokens WHERE token_hash=?",
                (th,)).fetchone()
            if r is None or int(r["revoked"]) != 0:
                raise TreasuryError("unauthorized", "unknown or revoked capability token", status=401)
            if r["expires_at_ms"] is not None and int(r["expires_at_ms"]) <= wall:
                raise TreasuryError("token_expired", "capability token expired", status=401)
            return {"role": r["role"], "account_id": r["account_id"], "label": r["label"], "token_hash": th}

    def revoke_tokens_for_account(self, account_id: str, all_roles: bool = True) -> int:
        with self._txn() as c:
            now = self._now_ms()
            cur = c.execute("UPDATE tokens SET revoked=1 WHERE account_id=?", (account_id,))
            count = int(cur.rowcount)
            self._append_audit_tx(c, "event",
                                  {"type": "tokens_revoked_for_account", "account_id": account_id},
                                  now)
            return count

    # ------------------------------------------------------------------
    # Account creation (human admin or parent account creating direct child)

    def create_child_account(
        self, c: sqlite3.Connection, *, parent_id: str, label: str, child_ref: str,
        per_tx_limit_sats: int | None = None, daily_limit_sats: int | None = None,
        max_external_auto_sats: int = 0, ttl_seconds: int | None = None,
        caller_kind: str = "parent", now_ms: int | None = None,
    ) -> dict:
        now = self._now_ms()
        now_wall = self._wall_ms()
        prow = self._get_row_tx(c, parent_id, include_enc=False)
        if prow is None or prow["kind"] != "account":
            raise TreasuryError("parent_not_found", f"parent account {parent_id} not found", status=404)
        inh = self._is_frozen_or_inherited_tx(c, parent_id)
        if prow["status"] == "closed" or inh == "closed":
            raise TreasuryError("account_closed", "parent account is closed", status=409)
        if prow["status"] == "frozen" or inh == "frozen":
            raise TreasuryError("account_frozen", "parent account is frozen", status=403)
        if prow["status"] != "active":
            raise TreasuryError("parent_not_active", f"parent status {prow['status']}", status=409)
        ancestors = self._ancestor_ids_tx(c, parent_id)
        if len(ancestors) >= self.max_depth:
            raise TreasuryError("max_tree_depth_exceeded",
                                f"account tree max depth {self.max_depth} reached", status=403)
        label = require_str(label, "label", max_len=120, min_len=1)
        if not isinstance(child_ref, str) or not CHILD_REF_RE.match(child_ref):
            raise TreasuryError("bad_request", f"child_ref must match {CHILD_REF_RE.pattern}")
        for v, name in ((per_tx_limit_sats, "per_tx_limit_sats"),
                        (daily_limit_sats, "daily_limit_sats")):
            if v is not None:
                require_int_field(v, name, minimum=0, maximum=MAX_SATS)
        require_int_field(max_external_auto_sats, "max_external_auto_sats", minimum=0, maximum=MAX_SATS)
        exp_ms = None
        if ttl_seconds is not None:
            ttl = require_int_field(ttl_seconds, "ttl_seconds", minimum=1, maximum=2592000)
            exp_ms = now_wall + ttl * 1000

        def _insert() -> str:
            aid = "acct_" + secrets.token_hex(16)
            while c.execute("SELECT 1 FROM accounts WHERE id=?", (aid,)).fetchone():
                aid = "acct_" + secrets.token_hex(16)
            enc_key, xonly_hex, addr = self._new_priv_and_account_identity(aid)
            try:
                c.execute(
                    "INSERT INTO accounts(id,parent_id,child_ref,label,kind,is_root,status,balance_sats,"
                    "enc_key,pubkey_xonly,taproot_address,per_tx_limit_sats,daily_limit_sats,"
                    "max_external_auto_sats,expires_at_ms,created_at_ms,updated_at_ms) "
                    "VALUES(?,?,?,?, 'account',0,'active',0,?,?,?,?,?,?,?,?,?)",
                    (aid, parent_id, child_ref, label, enc_key, xonly_hex, addr,
                     per_tx_limit_sats, daily_limit_sats, max_external_auto_sats, exp_ms, now, now))
            except sqlite3.IntegrityError as e:
                msg = str(e)
                if "parent_id, child_ref" in msg or "UNIQUE" in msg and "parent_id" in msg:
                    raise TreasuryError("child_already_exists",
                                        f"child_ref '{child_ref}' already exists for this parent",
                                        status=409) from e
                raise
            return aid

        try:
            aid = _insert()
        except sqlite3.IntegrityError as e:
            if "unique" in str(e).lower():
                raise TreasuryError("child_already_exists",
                                    f"child_ref '{child_ref}' already exists for parent", status=409) from e
            raise

        self._append_audit_tx(c, "event", {
            "type": "child_account_created", "account_id": aid,
            "parent_account_id": parent_id, "child_ref": child_ref, "label": label,
            "per_tx_limit_sats": per_tx_limit_sats, "daily_limit_sats": daily_limit_sats,
            "max_external_auto_sats": max_external_auto_sats, "expires_at_ms": exp_ms,
        }, now)
        acct = self._get_row_tx(c, aid, include_enc=False)
        return self._public_account_tx(c, acct, now)

    def create_admin_account(self, *, label: str, parent_account_id: str | None = None,
                             child_ref: str | None = None,
                             per_tx_limit_sats: int | None = None,
                             daily_limit_sats: int | None = None,
                             max_external_auto_sats: int = 0,
                             ttl_seconds: int | None = None,
                             issue_token: bool = True) -> dict:
        """Human admin creation with optional account-scoped bearer token (issued once)."""
        pid = parent_account_id or ROOT_ACCOUNT_ID
        cref = child_ref if child_ref is not None else make_child_ref_from_label(label)
        with self._txn() as c:
            data = self.create_child_account(
                c, parent_id=pid, label=label, child_ref=cref,
                per_tx_limit_sats=per_tx_limit_sats, daily_limit_sats=daily_limit_sats,
                max_external_auto_sats=max_external_auto_sats, ttl_seconds=ttl_seconds)
            now = self._wall_ms()
        tok_val = None
        if issue_token:
            tok_val = self.issue_token(role="account", account_id=data["account_id"],
                                       label=f"account:{label}")["token"]
        return {"account": self.public_account(data["account_id"]), "token": tok_val}

    def update_account_limits_admin(self, *, account_id: str,
                                    per_tx_limit_sats: int | None | object = ...,
                                    daily_limit_sats: int | None | object = ...,
                                    max_external_auto_sats: int | object = ...,
                                    actor_label: str = "admin") -> dict:
        _UNSET = ...
        with self._txn() as c:
            row = self._get_row_tx(c, account_id, include_enc=False)
            if row is None or row["kind"] != "account":
                raise TreasuryError("not_found", "account not found", status=404)
            old = {
                "per_tx_limit_sats": row["per_tx_limit_sats"],
                "daily_limit_sats": row["daily_limit_sats"],
                "max_external_auto_sats": row["max_external_auto_sats"],
            }
            applied = dict(old)
            for col, val in (
                ("per_tx_limit_sats", per_tx_limit_sats),
                ("daily_limit_sats", daily_limit_sats),
            ):
                if val is not _UNSET:
                    if val is not None:
                        require_int_field(val, col, minimum=0, maximum=MAX_SATS)
                    applied[col] = val
            if max_external_auto_sats is not _UNSET:
                require_int_field(max_external_auto_sats, "max_external_auto_sats",
                                  minimum=0, maximum=MAX_SATS)
                applied["max_external_auto_sats"] = max_external_auto_sats
            now = self._now_ms()
            c.execute(
                "UPDATE accounts SET per_tx_limit_sats=?, daily_limit_sats=?, "
                "max_external_auto_sats=?, updated_at_ms=? WHERE id=?",
                (applied["per_tx_limit_sats"], applied["daily_limit_sats"],
                 applied["max_external_auto_sats"], now, account_id))
            self._append_audit_tx(c, "event", {
                "type": "account_limits_updated", "account_id": account_id,
                "old": old, "new": applied, "actor": actor_label,
            }, now)
        return self.public_account(account_id) or {}

    def set_account_status_admin(self, *, account_id: str, status: str,
                                 actor_label: str = "admin", cascade_descendants: bool = False) -> dict:
        if status not in ("active", "frozen", "closed"):
            raise TreasuryError("bad_request", "status must be active, frozen, or closed")
        with self._txn() as c:
            row = self._get_row_tx(c, account_id, include_enc=False)
            if row is None or row["kind"] != "account" or row["is_root"]:
                raise TreasuryError("not_found", "target account not found or not a non-root account",
                                    status=404)
            ids = [account_id]
            if cascade_descendants:
                ids = [i for i in self._subtree_ids_tx(c, account_id)
                       if i != CLEARING_ACCOUNT_ID and not self._get_row_tx(c, i, include_enc=False)["is_root"]]
            now = self._now_ms()
            reclaimed_events = []
            if status == "closed":
                # Returning leftover budget up to the direct parent only on close-by-admin
                # cannot be bypassed; close non-recursively closes empty leaf first.
                reclaimed_events = self._close_nonroot_accounts_with_return_tx(
                    c, ids, now, now, return_to_direct_parent=True, memo="admin close return")
            else:
                qm = ",".join("?" for _ in ids)
                # Do not resurrect an already closed account through simple status edit.
                for aid in ids:
                    r = self._get_row_tx(c, aid, include_enc=False)
                    if r is not None and r["status"] == "closed":
                        raise TreasuryError("account_closed", f"account {aid} already closed", status=409)
                for aid in ids:
                    c.execute("UPDATE accounts SET status=?, updated_at_ms=? WHERE id=?",
                              (status, now, aid))
            self._append_audit_tx(c, "event", {
                "type": "account_status_admin", "account_ids": ids, "new_status": status,
                "cascade": bool(cascade_descendants), "actor": actor_label,
                "reclaim_entries": reclaimed_events,
            }, now)
        return self.public_account(account_id) or {}

    def _close_nonroot_accounts_with_return_tx(self, c: sqlite3.Connection, ids: list[str],
                                               now_ms: int, now_wall_ms: int,
                                               return_to_direct_parent: bool, memo: str) -> list[dict]:
        seen = set(ids)
        ordered = sorted(ids, key=lambda aid: len(self._ancestor_ids_tx(c, aid)), reverse=True)
        events: list[dict] = []
        for aid in ordered:
            cur = self._get_row_tx(c, aid, include_enc=False)
            if cur is None or cur["is_root"] or cur["status"] == "closed":
                continue
            pid = cur["parent_id"]
            bal = int(cur["balance_sats"])
            jseq = None
            if bal > 0 and return_to_direct_parent and pid is not None:
                prow = self._get_row_tx(c, pid, include_enc=False)
                if prow is not None and prow["status"] != "closed":
                    jseq = self._post_journal_tx(
                        c, kind="reclaim",
                        lines=[(aid, -bal), (pid, bal)],
                        initiator_account_id=pid, related_account_id=aid,
                        amount_sats=bal, memo=memo, now_ms=now_ms)
            c.execute("UPDATE accounts SET status='closed', expires_at_ms=COALESCE(expires_at_ms, ?), "
                      "updated_at_ms=? WHERE id=?", (now_wall_ms, now_ms, aid))
            events.append({"account_id": aid, "returned_sats": bal if jseq else 0,
                           "journal_seq": jseq, "parent_id": pid if jseq else None})
        return events

    # ------------------------------------------------------------------
    # Idempotency helpers

    def _idem_get_tx(self, c: sqlite3.Connection, scope_id: str, endpoint: str,
                     idem_key: str, req_digest: str) -> dict | None:
        r = c.execute(
            "SELECT endpoint, request_digest, result_json FROM idempotency WHERE scope_account_id=? AND idem_key=?",
            (scope_id, idem_key)).fetchone()
        if r is None:
            return None
        if str(r["endpoint"]) != endpoint or str(r["request_digest"]) != req_digest:
            raise TreasuryError("idempotency_conflict",
                                "idempotency_key already used with different request parameters",
                                status=409)
        return json.loads(r["result_json"])

    def _idem_save_tx(self, c: sqlite3.Connection, scope_id: str, endpoint: str,
                      idem_key: str, req_digest: str, result: dict, now_ms: int) -> None:
        c.execute(
            "INSERT INTO idempotency(scope_account_id, endpoint, idem_key, request_digest, result_json, created_at_ms) "
            "VALUES(?,?,?,?,?,?)",
            (scope_id, endpoint, idem_key, req_digest, canonical_json(result).decode("utf-8"), now_ms))

    # ------------------------------------------------------------------
    # Internal budget transfers (idempotent, reservation-safe, zero-sum)

    @staticmethod
    def _clean_note(note: str | None) -> str:
        if note is None:
            return ""
        if not isinstance(note, str):
            raise TreasuryError("bad_request", "note must be a string when provided")
        return "".join(ch for ch in note if ord(ch) >= 32 and ch != "\x7f")[:160]

    def _get_enc_tx(self, c: sqlite3.Connection, aid: str) -> str:
        r = c.execute("SELECT enc_key FROM accounts WHERE id=?", (aid,)).fetchone()
        if r is None or not r["enc_key"]:
            raise TreasuryError("not_found", "account signing key not found", status=404)
        return str(r["enc_key"])

    def overview_for_principal(self, role: str, account_id: str | None) -> dict:
        self.sweep_expired_for_root(account_id if role == "account" else None)
        root = ROOT_ACCOUNT_ID if role == "admin" else account_id
        items = self.subtree_accounts(root) if root else []
        total = sum(int(x["balance_sats"]) for x in items)
        return {"accounts": items, "total_balance_sats": total}

    def _allocate_core_tx(
        self, c: sqlite3.Connection, *,
        parent_id: str,
        child_ref: str | None,
        child_account_id: str | None,
        amount_sats: int,
        ttl_seconds: int | None,
        note: str,
        create_missing: bool,
        scope_id: str,
        endpoint: str,
        idem_key: str,
        req_digest: str,
        enforce_limits: bool,
        actor_tag: str,
    ) -> dict:
        amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1, maximum=MAX_SATS)
        if (child_ref is None) == (child_account_id is None):
            raise TreasuryError("bad_request", "exactly one of child_ref or child_account_id required")
        if child_ref is not None and (not isinstance(child_ref, str) or not CHILD_REF_RE.match(child_ref)):
            raise TreasuryError("bad_request", "invalid child_ref")
        if child_account_id is not None and (not isinstance(child_account_id, str)
                                             or not ACCOUNT_ID_RE.match(child_account_id)):
            raise TreasuryError("bad_request", "invalid child_account_id")
        if type(create_missing) is not bool:
            raise TreasuryError("bad_request", "create_missing must be a boolean")
        ttl_ms = None
        if ttl_seconds is not None:
            ttl = require_int_field(ttl_seconds, "ttl_seconds", minimum=60, maximum=2592000)
            ttl_ms = int(ttl) * 1000
        now_wall = self._wall_ms()
        now = self._now_ms()
        note = self._clean_note(note)

        cached = self._idem_get_tx(c, scope_id, endpoint, idem_key, req_digest)
        if cached is not None:
            return cached

        # Reclaim expired subtree budgets before checking the parent's spendable balance.
        self._sweep_expired_tx(c, parent_id, now, now_wall)
        parent_row = self._get_row_tx(c, parent_id, include_enc=False)
        if parent_row is None or parent_row["kind"] != "account":
            raise TreasuryError("not_found", "parent budget account not found", status=404)
        if enforce_limits:
            self._check_outflow_policy_tx(
                c, parent_row, amount_sats, now_ms=now, now_wall_ms=now_wall,
                purpose="allocate")
        avail = int(parent_row["balance_sats"]) - self._reserved_sats_tx(c, parent_id, now_wall)
        if amount_sats > avail:
            raise TreasuryError("insufficient_balance",
                                f"available budget {max(0, avail)} sats insufficient for {amount_sats} sats",
                                status=409)

        created = False
        if child_account_id is not None:
            child = self._get_row_tx(c, child_account_id, include_enc=False)
            if child is None or child["kind"] != "account":
                raise TreasuryError("not_found", "target child account not found", status=404)
            if child["parent_id"] != parent_id:
                raise TreasuryError("forbidden_child",
                                    "can only allocate to a direct child account", status=403)
            if child["status"] == "closed":
                raise TreasuryError("account_closed", "target child account is closed", status=409)
        else:
            r = c.execute("SELECT id FROM accounts WHERE parent_id IS ? AND child_ref=?",
                          (parent_id, child_ref)).fetchone()
            if r is not None:
                child = self._get_row_tx(c, r["id"], include_enc=False)
            else:
                if not create_missing:
                    raise TreasuryError("child_not_found",
                                        f"child_ref {child_ref!r} does not exist and create_missing is false",
                                        status=404)
                child_pub = self.create_child_account(
                    c, parent_id=parent_id, label=str(child_ref), child_ref=str(child_ref),
                    per_tx_limit_sats=None, daily_limit_sats=None,
                    max_external_auto_sats=0, ttl_seconds=None, now_ms=now)
                child = self._get_row_tx(c, child_pub["account_id"], include_enc=False)
                created = True

        # Conservative default: model-created children never get on-chain auto withdrawal privilege.
        child_id = str(child["id"])
        if child_id != str(parent_id):
            tgt_res = self._get_row_tx(c, child_id, include_enc=False)
            if self._is_frozen_or_inherited_tx(c, child_id) in ("frozen",) or tgt_res["status"] == "frozen":
                raise TreasuryError("recipient_frozen", "target child is frozen", status=403)

        exp_ms_after = None
        if ttl_ms is not None:
            exp_ms_after = now_wall + ttl_ms
            c.execute("UPDATE accounts SET expires_at_ms=?, updated_at_ms=? WHERE id=?",
                      (exp_ms_after, now, child_id))
        else:
            exp_ms_after = child["expires_at_ms"]

        jseq = self._post_journal_tx(
            c, kind="allocate", lines=[(parent_id, -int(amount_sats)), (child_id, int(amount_sats))],
            initiator_account_id=parent_id, related_account_id=child_id,
            amount_sats=int(amount_sats), memo=note, now_ms=now)
        if actor_tag == "admin":
            self._append_audit_tx(c, "event", {
                "type": "admin_allocate_confirmed", "journal_seq": jseq,
                "parent_account_id": parent_id, "child_account_id": child_id,
                "amount_sats": int(amount_sats),
            }, now)
        p_bal = int(self._get_row_tx(c, parent_id)["balance_sats"])
        c_bal = int(self._get_row_tx(c, child_id)["balance_sats"])
        result = {
            "transfer_id": f"tr_{jseq:012x}",
            "journal_seq": jseq,
            "kind": "allocate",
            "status": "executed",
            "from_account_id": parent_id,
            "to_account_id": child_id,
            "child_address": child["taproot_address"],
            "child_pubkey_xonly": child["pubkey_xonly"],
            "amount_sats": int(amount_sats),
            "balance_sats": c_bal,
            "parent_balance_sats": p_bal,
            "created_account": created,
            "expires_at": int(exp_ms_after // 1000) if exp_ms_after is not None else None,
        }
        self._idem_save_tx(c, scope_id, endpoint, idem_key, req_digest, result, now)
        return result

    def sweep_expired_for_root(self, restrict_root_id: str | None) -> list[dict]:
        with self._txn() as c:
            nowms = self._now_ms()
            return self._sweep_expired_tx(c, restrict_root_id, nowms, self._wall_ms())

    def allocate(
        self, *, caller_account_id: str,
        amount_sats: int, idempotency_key: str,
        child_ref: str | None = None, child_account_id: str | None = None,
        ttl_seconds: int | None = None, note: str = "", create_missing: bool = True,
    ) -> dict:
        if not ACCOUNT_ID_RE.match(caller_account_id or ""):
            raise TreasuryError("unauthorized", "invalid caller account", status=401)
        idem_key = require_idempotency(idempotency_key)
        clean = self._clean_note(note)
        req_digest = hex_digest("ledger.allocate.v1", {
            "parent_account_id": caller_account_id,
            "child_ref": child_ref, "child_account_id": child_account_id,
            "amount_sats": amount_sats if is_strict_int(amount_sats) else str(amount_sats),
            "ttl_seconds": ttl_seconds if is_strict_int(ttl_seconds) else (None if ttl_seconds is None else str(ttl_seconds)),
            "note": clean, "create_missing": create_missing if type(create_missing) is bool else str(create_missing),
        })
        with self._txn() as c:
            return self._allocate_core_tx(
                c, parent_id=caller_account_id, child_ref=child_ref,
                child_account_id=child_account_id, amount_sats=amount_sats,
                ttl_seconds=ttl_seconds, note=clean, create_missing=create_missing,
                scope_id=caller_account_id, endpoint="allocate",
                idem_key=idem_key, req_digest=req_digest,
                enforce_limits=True, actor_tag="account")

    def admin_allocate(
        self, *, parent_account_id: str,
        amount_sats: int, idempotency_key: str,
        child_ref: str | None = None, child_account_id: str | None = None,
        ttl_seconds: int | None = None, note: str = "", create_missing: bool = True,
        actor_label: str = "human-admin",
    ) -> dict:
        if not ACCOUNT_ID_RE.match(parent_account_id or ""):
            raise TreasuryError("bad_request", "invalid parent_account_id")
        idem_key = require_idempotency(idempotency_key)
        clean = self._clean_note(note)
        req_digest = hex_digest("ledger.admin_allocate.v1", {
            "parent_account_id": parent_account_id,
            "child_ref": child_ref, "child_account_id": child_account_id,
            "amount_sats": amount_sats if is_strict_int(amount_sats) else str(amount_sats),
            "ttl_seconds": ttl_seconds if is_strict_int(ttl_seconds) else (None if ttl_seconds is None else str(ttl_seconds)),
            "note": clean, "create_missing": create_missing if type(create_missing) is bool else str(create_missing),
            "actor_label": str(actor_label)[:80],
        })
        with self._txn() as c:
            return self._allocate_core_tx(
                c, parent_id=parent_account_id, child_ref=child_ref,
                child_account_id=child_account_id, amount_sats=amount_sats,
                ttl_seconds=ttl_seconds, note=clean, create_missing=create_missing,
                scope_id=f"admin:{parent_account_id}", endpoint="admin_allocate",
                idem_key=idem_key, req_digest=req_digest,
                enforce_limits=False, actor_tag="admin")

    def _reclaim_core_tx(
        self, c: sqlite3.Connection, *, parent_id: str, child_account_id: str,
        amount_sats: int, endpoint: str, scope_id: str, idem_key: str,
        req_digest: str, actor_tag: str,
    ) -> dict:
        amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1, maximum=MAX_SATS)
        if not ACCOUNT_ID_RE.match(child_account_id or ""):
            raise TreasuryError("bad_request", "invalid child_account_id")
        now_wall = self._wall_ms()
        now = self._now_ms()
        cached = self._idem_get_tx(c, scope_id, endpoint, idem_key, req_digest)
        if cached is not None:
            return cached
        child = self._get_row_tx(c, child_account_id, include_enc=False)
        if child is None or child["kind"] != "account":
            raise TreasuryError("not_found", "child account not found", status=404)
        if child["parent_id"] != parent_id:
            raise TreasuryError("forbidden_child",
                                "reclaim is only allowed from a direct child to its parent", status=403)
        if child["status"] == "closed":
            raise TreasuryError("account_closed", "child account is already closed", status=409)
        prow = self._get_row_tx(c, parent_id, include_enc=False)
        if prow is None or prow["status"] == "closed":
            raise TreasuryError("account_closed", "parent account is closed", status=409)
        avail = int(child["balance_sats"]) - self._reserved_sats_tx(c, child_account_id, now_wall)
        if amount_sats > avail:
            raise TreasuryError("insufficient_child_available",
                                f"child has {max(0, avail)} unreserved sats available for reclaim",
                                status=409)
        jseq = self._post_journal_tx(
            c, kind="reclaim", lines=[(child_account_id, -int(amount_sats)), (parent_id, int(amount_sats))],
            initiator_account_id=parent_id, related_account_id=child_account_id,
            amount_sats=int(amount_sats), memo="parent budget clawback", now_ms=now)
        p_bal = int(self._get_row_tx(c, parent_id)["balance_sats"])
        c_bal = int(self._get_row_tx(c, child_account_id)["balance_sats"])
        result = {
            "transfer_id": f"tr_{jseq:012x}", "journal_seq": jseq, "kind": "reclaim",
            "status": "executed", "from_account_id": child_account_id, "to_account_id": parent_id,
            "amount_sats": int(amount_sats), "fee_sats": 0, "balance_sats": c_bal,
            "parent_balance_sats": p_bal, "actor_tag": actor_tag,
        }
        self._idem_save_tx(c, scope_id, endpoint, idem_key, req_digest, result, now)
        return result

    def reclaim(self, *, caller_account_id: str, child_account_id: str,
                amount_sats: int, idempotency_key: str) -> dict:
        idem_key = require_idempotency(idempotency_key)
        req_digest = hex_digest("ledger.reclaim.v1", {
            "parent_account_id": caller_account_id, "child_account_id": child_account_id,
            "amount_sats": amount_sats if is_strict_int(amount_sats) else str(amount_sats),
        })
        with self._txn() as c:
            return self._reclaim_core_tx(
                c, parent_id=caller_account_id, child_account_id=child_account_id,
                amount_sats=amount_sats, endpoint="reclaim", scope_id=caller_account_id,
                idem_key=idem_key, req_digest=req_digest, actor_tag="parent")

    def admin_reclaim(self, *, parent_account_id: str, child_account_id: str,
                      amount_sats: int, idempotency_key: str, actor_label: str = "human-admin") -> dict:
        idem_key = require_idempotency(idempotency_key)
        req_digest = hex_digest("ledger.admin_reclaim.v1", {
            "parent_account_id": parent_account_id, "child_account_id": child_account_id,
            "amount_sats": amount_sats if is_strict_int(amount_sats) else str(amount_sats),
            "actor_label": str(actor_label)[:80],
        })
        with self._txn() as c:
            return self._reclaim_core_tx(
                c, parent_id=parent_account_id, child_account_id=child_account_id,
                amount_sats=amount_sats, endpoint="admin_reclaim",
                scope_id=f"admin:{parent_account_id}", idem_key=idem_key, req_digest=req_digest,
                actor_tag="admin")

    def pay_internal(self, *, caller_account_id: str, to_account_id: str,
                     amount_sats: int, idempotency_key: str, note: str = "") -> dict:
        idem_key = require_idempotency(idempotency_key)
        clean = self._clean_note(note)
        req_digest = hex_digest("ledger.pay_internal.v1", {
            "from_account_id": caller_account_id, "to_account_id": to_account_id,
            "amount_sats": amount_sats if is_strict_int(amount_sats) else str(amount_sats),
            "note": clean,
        })
        with self._txn() as c:
            amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1, maximum=MAX_SATS)
            if not isinstance(to_account_id, str) or not ACCOUNT_ID_RE.match(to_account_id):
                raise TreasuryError("bad_request", "invalid to_account_id")
            if to_account_id == caller_account_id:
                raise TreasuryError("bad_request", "cannot pay own account (self-transfer)")
            cached = self._idem_get_tx(c, caller_account_id, "pay_internal", idem_key, req_digest)
            if cached is not None:
                return cached
            now_wall = self._wall_ms()
            now = self._now_ms()
            self._sweep_expired_tx(c, caller_account_id, now, now_wall)
            payer = self._get_row_tx(c, caller_account_id, include_enc=False)
            if payer is None:
                raise TreasuryError("not_found", "payer account not found", status=404)
            target = self._get_row_tx(c, to_account_id, include_enc=False)
            if target is None or target["kind"] != "account":
                raise TreasuryError("recipient_not_found", "recipient account not found", status=404)
            if target["status"] != "active" or self._is_frozen_or_inherited_tx(c, to_account_id) is not None:
                raise TreasuryError("recipient_not_active", "recipient account is frozen or closed", status=409)
            self._check_outflow_policy_tx(c, payer, amount_sats, now_ms=now, now_wall_ms=now_wall,
                                          purpose="pay_internal")
            avail = int(payer["balance_sats"]) - self._reserved_sats_tx(c, caller_account_id, now_wall)
            if amount_sats > avail:
                raise TreasuryError("insufficient_balance",
                                    f"available budget {max(0, avail)} insufficient for {amount_sats}",
                                    status=409)
            jseq = self._post_journal_tx(
                c, kind="pay_internal",
                lines=[(caller_account_id, -int(amount_sats)), (to_account_id, int(amount_sats))],
                initiator_account_id=caller_account_id, related_account_id=to_account_id,
                amount_sats=int(amount_sats), fee_sats=0, memo=clean, now_ms=now)
            pb = int(self._get_row_tx(c, caller_account_id)["balance_sats"])
            tb = int(self._get_row_tx(c, to_account_id)["balance_sats"])
            result = {
                "transfer_id": f"tr_{jseq:012x}", "journal_seq": jseq, "kind": "pay_internal",
                "status": "executed", "from_account_id": caller_account_id, "to_account_id": to_account_id,
                "amount_sats": int(amount_sats), "fee_sats": 0, "balance_sats": pb,
                "recipient_balance_sats": tb, "network": self.network_name,
            }
            self._idem_save_tx(c, caller_account_id, "pay_internal", idem_key, req_digest, result, now)
            return result

    def revoke_and_cancel_tokens_authorizations_admin(self, *, account_id: str,
                                                      actor_label: str = "human-admin") -> dict:
        with self._txn() as c:
            now_wall = self._wall_ms()
            now = self._now_ms()
            cur_t = c.execute("UPDATE tokens SET revoked=1 WHERE account_id=?", (account_id,))
            cur_a = c.execute(
                "UPDATE authorizations SET state='denied', decided_at_ms=? "
                "WHERE account_id=? AND state IN ('pending_approval','approved')",
                (now_wall, account_id))
            self._append_audit_tx(c, "event", {
                "type": "account_authority_revoked", "account_id": account_id,
                "tokens_revoked": int(cur_t.rowcount),
                "authorizations_cancelled": int(cur_a.rowcount), "actor": actor_label,
            }, now)
            return {"tokens_revoked": int(cur_t.rowcount),
                    "authorizations_cancelled": int(cur_a.rowcount)}

    # ------------------------------------------------------------------
    # Domain-separated attestation commitments (BIP-340 Schnorr, never raw digest)

    ATTEST_DOMAIN = "agentosd.treasury.attestation.v1"

    def attest_statement(self, *, account_id: str, statement: str,
                         amount_sats: int | None = None,
                         purpose: str | None = None) -> dict:
        statement = require_str(statement, "statement", max_len=1000, min_len=1)
        if not statement.strip():
            raise TreasuryError("bad_request", "statement must not be blank")
        if amount_sats is not None:
            amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1, maximum=MAX_SATS)
        if purpose is not None:
            purpose = require_str(purpose, "purpose", max_len=200, min_len=0)
        ts_ms = self._wall_ms()
        nonce_hex = secrets.token_hex(32)
        body = {
            "account_id": account_id,
            "amount_sats": amount_sats,
            "domain": self.ATTEST_DOMAIN,
            "nonce_hex": nonce_hex,
            "purpose": purpose if purpose is not None else "",
            "statement": statement,
            "timestamp_unix_ms": int(ts_ms),
        }
        digest = hashlib.sha256(
            self.ATTEST_DOMAIN.encode("ascii") + b"\x00" + canonical_json(body)).digest()
        with self.lock:
            row = self._get_row_tx(self.db(), account_id, include_enc=True)
        if row is None or row["kind"] != "account" or not row["pubkey_xonly"]:
            raise TreasuryError("not_found", "account not found", status=404)
        sig = self.keystore.sign_schnorr(account_id, row["pubkey_xonly"], row["enc_key"], digest)
        if not coin.schnorr_verify(bytes.fromhex(row["pubkey_xonly"]), digest, sig):
            raise TreasuryError("attestation_failed", "internal signature verification failed", status=500)
        with self._txn() as c:
            now = self._now_ms()
            self._append_audit_tx(c, "event", {
                "type": "statement_attested", "account_id": account_id,
                "pubkey_xonly": row["pubkey_xonly"], "digest_hex": digest.hex(),
                "amount_sats": amount_sats, "timestamp_unix_ms": ts_ms,
            }, now)
        out = {
            "account_id": account_id,
            "pubkey_xonly": row["pubkey_xonly"],
            "statement": statement,
            "timestamp_unix_ms": int(ts_ms),
            "nonce_hex": nonce_hex,
            "digest_hex": digest.hex(),
            "signature_hex": sig.hex(),
            "domain": self.ATTEST_DOMAIN,
        }
        if amount_sats is not None:
            out["amount_sats"] = int(amount_sats)
        if purpose is not None:
            out["purpose"] = purpose
        return out

    @staticmethod
    def verify_attestation(att: dict) -> bool:
        required = ("account_id", "pubkey_xonly", "statement", "timestamp_unix_ms",
                    "nonce_hex", "digest_hex", "signature_hex", "domain")
        if not isinstance(att, dict) or any(k not in att for k in required):
            return False
        amount = att.get("amount_sats")
        if amount is not None and type(amount) is not int:
            return False
        if type(att.get("timestamp_unix_ms")) is not int:
            return False
        body = {
            "account_id": att["account_id"],
            "amount_sats": int(amount) if type(amount) is int else None,
            "domain": att["domain"],
            "nonce_hex": att["nonce_hex"],
            "purpose": att.get("purpose", ""),
            "statement": att["statement"],
            "timestamp_unix_ms": int(att["timestamp_unix_ms"]),
        }
        if att["domain"] != Ledger.ATTEST_DOMAIN:
            return False
        digest = hashlib.sha256(
            Ledger.ATTEST_DOMAIN.encode("ascii") + b"\x00" + canonical_json(body)).digest()
        if digest.hex() != att["digest_hex"]:
            return False
        try:
            return coin.schnorr_verify(bytes.fromhex(att["pubkey_xonly"]), digest,
                                       bytes.fromhex(att["signature_hex"]))
        except Exception:
            return False

    # ------------------------------------------------------------------
    # Human approval authorizations (frozen intent, single use, time-bounded)

    def _public_auth_tx(self, row: dict | sqlite3.Row) -> dict:
        p = json.loads(row["payload_json"])
        return {
            "authorization_id": row["id"],
            "account_id": row["account_id"],
            "kind": row["kind"],
            "state": row["state"],
            "to_address": p["to_address"],
            "script_pubkey_hex": p["script_pubkey_hex"],
            "amount_sats": int(p["amount_sats"]),
            "max_fee_sats": int(p["max_fee_sats"]),
            "max_debit_sats": int(row["max_debit_sats"]),
            "fee_rate_sat_vb": int(p["fee_rate_sat_vb"]),
            "note": p.get("note", ""),
            "intent_digest": row["intent_digest"],
            "created_at_ms": int(row["created_at_ms"]),
            "expires_at_ms": int(row["expires_at_ms"]),
            "expires_at": int(row["expires_at_ms"] // 1000),
            "decided_at_ms": row["decided_at_ms"],
        }

    def create_external_authorization(
        self, *, account_id: str, to_address: str, script_pubkey_hex: str,
        amount_sats: int, max_fee_sats: int, fee_rate_sat_vb: int,
        note: str = "", ttl_seconds: int = 300,
        idempotency_key: str | None = None,
    ) -> dict:
        amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1, maximum=MAX_SATS)
        max_fee_sats = require_int_field(max_fee_sats, "max_fee_sats", minimum=0, maximum=MAX_SATS)
        fee_rate_sat_vb = require_int_field(fee_rate_sat_vb, "fee_rate_sat_vb", minimum=1, maximum=1_000_000)
        ttl_seconds = require_int_field(ttl_seconds, "ttl_seconds", minimum=30, maximum=86_400)
        clean_note = self._clean_note(note)
        idem_key = require_idempotency(idempotency_key) if idempotency_key is not None else None
        if amount_sats + max_fee_sats > MAX_SATS:
            raise TreasuryError("bad_request", "amount plus max fee exceeds supply bounds")
        req_digest = hex_digest("ledger.create_external_authorization.v1", {
            "account_id": account_id,
            "to_address": str(to_address).lower(),
            "script_pubkey_hex": str(script_pubkey_hex).lower(),
            "amount_sats": int(amount_sats),
            "max_fee_sats": int(max_fee_sats),
            "fee_rate_sat_vb": int(fee_rate_sat_vb),
            "note": clean_note,
            "ttl_seconds": int(ttl_seconds),
        }) if idem_key is not None else ""
        with self._txn() as c:
            acct = self._get_row_tx(c, account_id, include_enc=False)
            if acct is None or acct["kind"] != "account":
                raise TreasuryError("not_found", "account not found", status=404)
            if idem_key is not None:
                cached = self._idem_get_tx(
                    c, account_id, "create_external_authorization", idem_key, req_digest)
                if cached is not None:
                    return cached
            now_wall = self._wall_ms()
            now = self._now_ms()
            self._check_outflow_policy_tx(c, acct, amount_sats + max_fee_sats,
                                          now_ms=now, now_wall_ms=now_wall,
                                          purpose="authorization_create")
            avail = int(acct["balance_sats"]) - self._reserved_sats_tx(c, account_id, now_wall)
            if amount_sats + max_fee_sats > avail:
                raise TreasuryError("insufficient_balance",
                                    f"available balance {max(0, avail)} cannot cover requested amount plus max fee",
                                    status=409)
            open_n = int(c.execute(
                "SELECT COUNT(*) AS n FROM authorizations WHERE account_id=? "
                "AND state IN ('pending_approval','approved') AND expires_at_ms > ?",
                (account_id, now_wall)).fetchone()["n"])
            if open_n >= 64:
                raise TreasuryError("too_many_open_authorizations",
                                    "too many pending/approved authorizations on this account", status=429)
            auth_id = "auth_" + secrets.token_hex(16)
            exp_ms = now_wall + int(ttl_seconds) * 1000
            max_debit = int(amount_sats + max_fee_sats)
            payload = {
                "to_address": to_address,
                "script_pubkey_hex": script_pubkey_hex.lower(),
                "amount_sats": int(amount_sats),
                "max_fee_sats": int(max_fee_sats),
                "fee_rate_sat_vb": int(fee_rate_sat_vb),
                "note": clean_note,
            }
            intent_digest = hex_digest("external-payment-intent.v1", {
                "auth_id": auth_id, "account_id": account_id, **payload,
            })
            c.execute(
                "INSERT INTO authorizations(id, account_id, kind, payload_json, intent_digest, "
                "max_debit_sats, state, created_at_ms, expires_at_ms, decided_at_ms) "
                "VALUES(?,?,?,?,?,?,?,?,?,NULL)",
                (auth_id, account_id, "external_payout",
                 canonical_json(payload).decode("utf-8"), intent_digest, max_debit,
                 "pending_approval", now, exp_ms))
            self._append_audit_tx(c, "event", {
                "type": "authorization_requested", "authorization_id": auth_id,
                "account_id": account_id, "intent_digest": intent_digest,
                "to_address": to_address, "amount_sats": int(amount_sats),
                "max_fee_sats": int(max_fee_sats), "expires_at_ms": exp_ms,
            }, now)
            row = c.execute("SELECT * FROM authorizations WHERE id=?", (auth_id,)).fetchone()
            result = self._public_auth_tx(row)
            if idem_key is not None:
                self._idem_save_tx(c, account_id, "create_external_authorization",
                                   idem_key, req_digest, result, now)
            return result

    def get_authorization(self, authorization_id: str) -> dict | None:
        if not isinstance(authorization_id, str):
            return None
        with self.lock:
            r = self.db().execute("SELECT * FROM authorizations WHERE id=?",
                                  (authorization_id,)).fetchone()
            return self._public_auth_tx(r) if r else None

    def sweep_expired_authorizations(self) -> int:
        with self._txn() as c:
            now_wall = self._wall_ms()
            now = self._now_ms()
            rows = c.execute(
                "SELECT id, intent_digest FROM authorizations "
                "WHERE state IN ('pending_approval','approved') AND expires_at_ms <= ?",
                (now_wall,)).fetchall()
            if not rows:
                return 0
            c.execute(
                "UPDATE authorizations SET state='expired', decided_at_ms=? "
                "WHERE state IN ('pending_approval','approved') AND expires_at_ms <= ?",
                (now_wall, now_wall))
            self._append_audit_tx(c, "event", {
                "type": "authorizations_expired",
                "authorization_ids": [r["id"] for r in rows], "count": len(rows),
            }, now)
            return len(rows)

    def list_authorizations(self, state: str | None = None, *,
                            account_id: str | None = None, limit: int = 100) -> list[dict]:
        self.sweep_expired_authorizations()
        limit = max(1, min(int(limit), 500))
        q = "SELECT * FROM authorizations WHERE 1=1"
        params: list[Any] = []
        if state is not None:
            if state not in ("pending_approval", "approved", "denied", "used", "expired", "bundle_active"):
                raise TreasuryError("bad_request", "invalid authorization state filter")
            q += " AND state=?"
            params.append(state)
        if account_id is not None:
            q += " AND account_id=?"
            params.append(account_id)
        q += " ORDER BY created_at_ms DESC LIMIT ?"
        params.append(limit)
        with self.lock:
            rows = self.db().execute(q, tuple(params)).fetchall()
            return [self._public_auth_tx(r) for r in rows]

    def decide_authorization(self, *, authorization_id: str, decision: str,
                             actor_label: str = "human-admin") -> dict:
        if decision not in ("approved", "denied"):
            raise TreasuryError("bad_request", "decision must be 'approved' or 'denied'")
        expired_commit = False
        with self._txn() as c:
            r = c.execute("SELECT * FROM authorizations WHERE id=?",
                          (authorization_id,)).fetchone()
            if r is None:
                raise TreasuryError("authorization_not_found", "authorization not found", status=404)
            now_wall = self._wall_ms()
            if r["state"] == "pending_approval" and int(r["expires_at_ms"]) <= now_wall:
                now_t = self._now_ms()
                c.execute("UPDATE authorizations SET state='expired', decided_at_ms=? WHERE id=?",
                          (now_wall, authorization_id))
                self._append_audit_tx(c, "event", {
                    "type": "authorization_expired", "authorization_id": authorization_id,
                    "intent_digest": r["intent_digest"],
                }, now_t)
                expired_commit = True
            else:
                if r["state"] != "pending_approval":
                    raise TreasuryError("authorization_not_pending",
                                        f"authorization state is {r['state']}, not pending_approval", status=409)
                now = self._now_ms()
                if decision == "approved":
                    acct = self._get_row_tx(c, r["account_id"], include_enc=False)
                    if acct is None or acct["status"] != "active" or self._is_frozen_or_inherited_tx(
                            c, r["account_id"]) is not None:
                        raise TreasuryError("account_frozen", "account is not active for approval", status=403)
                cur = c.execute(
                    "UPDATE authorizations SET state=?, decided_at_ms=? WHERE id=? AND state='pending_approval'",
                    (decision, now_wall, authorization_id))
                if cur.rowcount != 1:
                    raise TreasuryError("authorization_not_pending", "concurrent decision won", status=409)
                p = json.loads(r["payload_json"])
                self._append_audit_tx(c, "event", {
                    "type": "authorization_decision", "authorization_id": authorization_id,
                    "account_id": r["account_id"], "decision": decision, "actor": actor_label,
                    "intent_digest": r["intent_digest"], "to_address": p["to_address"],
                    "amount_sats": int(p["amount_sats"]), "max_fee_sats": int(p["max_fee_sats"]),
                }, now)
        if expired_commit:
            # Raised AFTER transaction commit so 'expired' status + audit event persist.
            raise TreasuryError("authorization_expired", "authorization TTL expired", status=409)
        return self.get_authorization(authorization_id) or {}

    # ------------------------------------------------------------------
    # Chain UTXO mirror and full-reserve deposit accounting

    def apply_chain_snapshot(self, unspents: list[dict], *, chain_tip_height: int = 0) -> dict:
        """Apply a verified chain UTXO snapshot of our tracked addresses.

        Only confirmed UTXOs (``confirmations >= 1``) that are neither in
        ``seen_outpoints`` nor in ``known_change_outpoints`` credit a new deposit.
        Change outputs from our own payouts are tracked in ``pool_utxos`` as
        backing assets but never re-credited as income. Mirror of ``pool_utxos``
        is rebuilt inside the same transaction.
        """
        tracked = self.tracked_addresses(include_root=True)
        spk_to_addr: dict[str, str] = {}
        for addr_s, _aid in tracked.items():
            spk_to_addr[coin.address_to_scriptpubkey(addr_s, self.network_hrp).hex()] = addr_s

        cleaned: dict[str, dict] = {}
        for u in unspents:
            if not isinstance(u, dict):
                raise TreasuryError("bad_request", "utxo entry must be dict")
            op = u.get("outpoint")
            spk = u.get("script_pubkey_hex")
            val = u.get("value_sats")
            conf = u.get("confirmations", 0)
            if not isinstance(op, str) or not OUTPOINT_RE.match(op) or op in cleaned:
                raise TreasuryError("bad_request", f"invalid or duplicate utxo outpoint {op!r}")
            if not isinstance(spk, str) or spk.lower() not in spk_to_addr:
                continue  # foreign script in wallet; ignore for treasury accounting
            val = require_int_field(val, "value_sats", minimum=1, maximum=MAX_SATS)
            if not is_strict_int(conf) or conf < 0:
                raise TreasuryError("bad_request", "invalid confirmations")
            addr_s = spk_to_addr[spk.lower()]
            cleaned[op] = {
                "outpoint": op, "txid": op.split(":", 1)[0],
                "vout": int(op.split(":", 1)[1]), "value_sats": int(val),
                "script_pubkey_hex": spk.lower(), "address": addr_s,
                "confirmations": int(conf),
            }

        with self._txn() as c:
            now = self._now_ms()
            known_change = {r["outpoint"] for r in c.execute("SELECT outpoint FROM known_change_outpoints")}
            seen = {r["outpoint"] for r in c.execute("SELECT outpoint FROM seen_outpoints")}
            spent = {r["outpoint"] for r in c.execute("SELECT outpoint FROM spent_onchain")}
            locked = {r["outpoint"] for r in c.execute("SELECT outpoint FROM utxo_locks")}
            old_pool = {r["outpoint"]: int(r["value_sats"])
                        for r in c.execute("SELECT outpoint, value_sats FROM pool_utxos")}

            credits: list[dict] = []
            for op in sorted(cleaned):
                u = cleaned[op]
                if u["confirmations"] < 1 or op in known_change or op in seen:
                    continue
                target_aid = tracked.get(u["address"], ROOT_ACCOUNT_ID)
                jseq = self._post_journal_tx(
                    c, kind="pool_deposit_credit",
                    lines=[(CLEARING_ACCOUNT_ID, -u["value_sats"]), (target_aid, u["value_sats"])],
                    initiator_account_id=None, related_account_id=target_aid,
                    amount_sats=u["value_sats"], memo=f"chain deposit {op}", now_ms=now)
                try:
                    c.execute(
                        "INSERT INTO seen_outpoints(outpoint, value_sats, script_pubkey_hex, height, "
                        "journal_seq, created_at_ms) VALUES(?,?,?,?,?,?)",
                        (op, u["value_sats"], u["script_pubkey_hex"], int(chain_tip_height),
                         jseq, now))
                except sqlite3.IntegrityError as exc:
                    raise TreasuryError("duplicate_deposit_outpoint",
                                        f"outpoint {op} already recorded", status=409) from exc
                credits.append({"outpoint": op, "account_id": target_aid,
                                "amount_sats": u["value_sats"], "journal_seq": jseq})

            c.execute("DELETE FROM pool_utxos")
            for op in sorted(cleaned):
                u = cleaned[op]
                c.execute(
                    "INSERT INTO pool_utxos(outpoint, txid, vout, value_sats, script_pubkey_hex, "
                    "address, confirmations) VALUES(?,?,?,?,?,?,?)",
                    (op, u["txid"], u["vout"], u["value_sats"], u["script_pubkey_hex"],
                     u["address"], u["confirmations"]))

            new_ops = set(cleaned)
            vanished = sorted(op for op, _ in old_pool.items()
                              if op not in new_ops and op not in spent and op not in locked)
            vanished_sats = sum(old_pool[op] for op in vanished)
            liabilities = int(c.execute(
                "SELECT COALESCE(SUM(balance_sats),0) AS s FROM accounts WHERE kind='account'"
            ).fetchone()["s"])
            chain_total = sum(u["value_sats"] for u in cleaned.values())
            confirmed_chain = sum(u["value_sats"] for u in cleaned.values() if u["confirmations"] >= 1)
            in_flight_debit = int(c.execute(
                "SELECT COALESCE(SUM(amount_sats + fee_sats),0) AS s FROM prepared_payouts "
                "WHERE status='prepared'").fetchone()["s"])
            if credits or vanished:
                self._append_audit_tx(c, "event", {
                    "type": "chain_sync_summary", "credits": credits,
                    "vanished_outpoints": vanished, "vanished_sats": vanished_sats,
                    "chain_total_sats": chain_total, "liabilities_sats": liabilities,
                }, now)

        # Verifying chain outside write txn avoids nested BEGIN; verify_chain takes its own lock.
        chain_ok = bool(self.verify_chain().get("ok"))
        reserved_locks_sats = sum(u["value_sats"] for u in cleaned.values() if u["outpoint"] in locked)
        return {
            "credited_deposits": credits,
            "credited_sats_total": sum(x["amount_sats"] for x in credits),
            "pool_utxos_count": len(cleaned),
            "chain_utxo_sats": chain_total,
            "confirmed_chain_utxo_sats": confirmed_chain,
            "reserved_utxo_lock_sats": reserved_locks_sats,
            "liabilities_sats": liabilities,
            "in_flight_payout_debit_sats": in_flight_debit,
            "surplus_sats": chain_total - liabilities,
            "full_reserve_backed": bool(chain_total >= liabilities and chain_ok),
            "settled_equilibrium": bool(chain_total == liabilities and in_flight_debit == 0 and chain_ok),
            "unexplained_vanished_outpoints": vanished,
            "unexplained_vanished_sats": vanished_sats,
            "solvency_ok": bool(chain_ok and chain_total >= liabilities and not vanished),
            "audit_ok": chain_ok,
        }

    def list_available_pool_utxos(self, min_confirmations: int = 1) -> list[dict]:
        with self.lock:
            rows = self.db().execute(
                "SELECT * FROM pool_utxos WHERE confirmations >= ? "
                "AND outpoint NOT IN (SELECT outpoint FROM utxo_locks) "
                "AND outpoint NOT IN (SELECT outpoint FROM spent_onchain) "
                "ORDER BY value_sats DESC, outpoint ASC", (int(min_confirmations),)).fetchall()
            return [dict(r) for r in rows]

    def find_payout_by_idem(self, payer_account_id: str, idem_key: str) -> dict | None:
        with self.lock:
            r = self.db().execute(
                "SELECT * FROM prepared_payouts WHERE payer_account_id=? AND idem_key=? "
                "ORDER BY created_at_ms DESC LIMIT 1", (payer_account_id, idem_key)).fetchone()
            return self._prepared_public(dict(r)) if r else None

    @staticmethod
    def _prepared_public(d: dict) -> dict:
        out = dict(d)
        for k_src, k_dst in (("destination_sats_json", "destination_sats"),
                             ("inputs_json", "inputs"),
                             ("change_outputs_json", "change_outputs")):
            raw = out.pop(k_src, None)
            out[k_dst] = json.loads(raw) if raw else ({} if k_dst == "destination_sats" else [])
        return out

    def get_prepared_by_txid(self, txid: str) -> dict | None:
        with self.lock:
            r = self.db().execute("SELECT * FROM prepared_payouts WHERE txid=?", (txid,)).fetchone()
            return self._prepared_public(dict(r)) if r else None

    def list_unsettled_payouts(self) -> list[dict]:
        with self.lock:
            rows = self.db().execute(
                "SELECT * FROM prepared_payouts WHERE status='prepared' ORDER BY created_at_ms ASC"
            ).fetchall()
            return [self._prepared_public(dict(r)) for r in rows]

    def claim_authorization_for_payout(self, *, account_id: str, authorization_id: str) -> dict:
        if not isinstance(authorization_id, str) or not re.match(r"^auth_[0-9a-f]{32}$", authorization_id):
            raise TreasuryError("bad_request", "invalid authorization_id")
        with self.lock:
            r = self.db().execute("SELECT * FROM authorizations WHERE id=?",
                                  (authorization_id,)).fetchone()
            if r is None:
                raise TreasuryError("authorization_not_found", "authorization not found", status=404)
            if r["account_id"] != account_id:
                raise TreasuryError("forbidden_authorization",
                                    "authorization belongs to a different account", status=403)
            pub = self._public_auth_tx(r)
        if pub["state"] != "approved":
            raise TreasuryError("authorization_not_approved",
                                f"authorization is in state '{pub['state']}', not approved", status=409)
        if int(pub["expires_at_ms"]) <= self._wall_ms():
            raise TreasuryError("authorization_expired", "authorization TTL expired", status=409)
        return pub

    def reserve_payout(
        self, *,
        payer_account_id: str,
        txid: str,
        tx_hex: str,
        inputs: list[dict],
        amount_sats: int,
        fee_sats: int,
        change_sats: int,
        destination_sats: dict[str, int],
        change_outputs: list[dict],
        idem_key: str,
        request_digest: str,
        max_fee_sats: int,
        authorization_id: str | None = None,
        memo: str = "",
        change_script_hex: str | None = None,
        min_confirmations: int = 1,
    ) -> dict:
        idem_key = require_idempotency(idem_key)
        amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1, maximum=MAX_SATS)
        fee_sats = require_int_field(fee_sats, "fee_sats", minimum=0, maximum=MAX_SATS)
        change_sats = require_int_field(change_sats, "change_sats", minimum=0, maximum=MAX_SATS)
        max_fee_sats = require_int_field(max_fee_sats, "max_fee_sats", minimum=0, maximum=MAX_SATS)
        if fee_sats > max_fee_sats:
            raise TreasuryError("fee_cap_exceeded", f"fee {fee_sats} exceeds cap {max_fee_sats}")
        if not isinstance(tx_hex, str) or not tx_hex or len(tx_hex) % 2 != 0:
            raise TreasuryError("bad_request", "tx_hex invalid")
        try:
            parsed_tx = coin.parse_tx(bytes.fromhex(tx_hex))
        except Exception as exc:
            raise TreasuryError("bad_request", "tx_hex is not a valid serialized transaction") from exc
        if parsed_tx.txid_hex() != txid.lower():
            raise TreasuryError("txid_mismatch", "transaction txid does not match tx_hex")

        clean_inputs: list[dict] = []
        seen_ops: set[str] = set()
        for item in inputs:
            op = item.get("outpoint")
            vs = item.get("value_sats")
            if not isinstance(op, str) or not OUTPOINT_RE.match(op) or op in seen_ops:
                raise TreasuryError("bad_request", "invalid or duplicate payout input outpoint")
            vs = require_int_field(vs, "input value_sats", minimum=1, maximum=MAX_SATS)
            seen_ops.add(op)
            clean_inputs.append({"outpoint": op, "value_sats": int(vs),
                                 "script_pubkey_hex": str(item.get("script_pubkey_hex", "")).lower()})
        inputs_total = sum(x["value_sats"] for x in clean_inputs)
        if inputs_total - amount_sats - fee_sats != change_sats:
            raise TreasuryError("conservation_mismatch",
                                "inputs - amount - fee != change (exact integer identity failed)")
        if sum(int(v) for v in destination_sats.values()) != amount_sats:
            raise TreasuryError("destination_mismatch", "destination_sats does not sum to amount_sats")
        if sum(int(x["value_sats"]) for x in change_outputs) != change_sats:
            raise TreasuryError("change_mismatch", "change outputs do not sum to change_sats")

        now_wall = self._wall_ms()
        with self._txn() as c:
            now = self._now_ms()
            existing = c.execute(
                "SELECT * FROM prepared_payouts WHERE payer_account_id=? AND idem_key=? "
                "AND status <> 'aborted' ORDER BY created_at_ms DESC LIMIT 1",
                (payer_account_id, idem_key)).fetchone()
            if existing is not None:
                if str(existing["request_digest"]) != request_digest:
                    raise TreasuryError("idempotency_conflict",
                                        "idempotency_key already used with different payment request",
                                        status=409)
                out = self._prepared_public(dict(existing))
                return {"already_existed": True, "payout": out}

            payer = self._get_row_tx(c, payer_account_id, include_enc=True)
            if payer is None or payer["kind"] != "account":
                raise TreasuryError("not_found", "payer account not found", status=404)
            self._check_outflow_policy_tx(
                c, payer, amount_sats + fee_sats, now_ms=now, now_wall_ms=now_wall,
                purpose="payout")
            avail = int(payer["balance_sats"]) - self._reserved_sats_tx(
                c, payer_account_id, now_wall, exclude_auth_id=authorization_id)
            if amount_sats + fee_sats > avail:
                raise TreasuryError("insufficient_balance",
                                    f"available balance {max(0, avail)} insufficient for payout plus fee",
                                    status=409)

            for inp in clean_inputs:
                r = c.execute("SELECT * FROM pool_utxos WHERE outpoint=?",
                              (inp["outpoint"],)).fetchone()
                if r is None:
                    raise TreasuryError("utxo_not_in_pool",
                                        f"input {inp['outpoint']} is not in confirmed pool UTXO set",
                                        status=409)
                if int(r["value_sats"]) != inp["value_sats"] or int(r["confirmations"]) < min_confirmations:
                    raise TreasuryError("utxo_pool_mismatch",
                                        f"input {inp['outpoint']} value/confirmation mismatch", status=409)
                if inp["script_pubkey_hex"] and str(r["script_pubkey_hex"]) != inp["script_pubkey_hex"]:
                    raise TreasuryError("utxo_pool_mismatch", "input script mismatch", status=409)
                if c.execute("SELECT 1 FROM spent_onchain WHERE outpoint=?",
                             (inp["outpoint"],)).fetchone() is not None:
                    raise TreasuryError("utxo_already_spent", "input outpoint already spent", status=409)
                if c.execute("SELECT 1 FROM utxo_locks WHERE outpoint=?",
                             (inp["outpoint"],)).fetchone() is not None:
                    raise TreasuryError("utxo_already_locked", "input outpoint is locked by another payout",
                                        status=409)

            if authorization_id is not None:
                ar = c.execute("SELECT * FROM authorizations WHERE id=?",
                               (authorization_id,)).fetchone()
                if ar is None or ar["account_id"] != payer_account_id:
                    raise TreasuryError("forbidden_authorization",
                                        "authorization not found or belongs to another account", status=403)
                if ar["state"] != "approved" or int(ar["expires_at_ms"]) <= now_wall:
                    raise TreasuryError("authorization_not_approved",
                                        f"authorization state {ar['state']} cannot be executed", status=409)
                ap = json.loads(ar["payload_json"])
                if int(ap["amount_sats"]) != amount_sats or int(ap["max_fee_sats"]) < fee_sats:
                    raise TreasuryError("authorization_intent_mismatch",
                                        "payment does not match approved frozen amount/fee cap", status=409)
                if destination_sats != {str(ap["script_pubkey_hex"]).lower(): int(ap["amount_sats"])}:
                    raise TreasuryError("authorization_intent_mismatch",
                                        "recipient script differs from approved frozen script", status=409)
                cur_a = c.execute(
                    "UPDATE authorizations SET state='bundle_active' WHERE id=? AND state='approved'",
                    (authorization_id,))
                if cur_a.rowcount != 1:
                    raise TreasuryError("authorization_not_approved", "concurrent claim lost", status=409)

            lock_id = "lock_" + secrets.token_hex(16)
            for inp in clean_inputs:
                try:
                    c.execute("INSERT INTO utxo_locks(outpoint, lock_id, created_at_ms) VALUES(?,?,?)",
                              (inp["outpoint"], lock_id, now))
                except sqlite3.IntegrityError as exc:
                    raise TreasuryError("utxo_already_locked", "utxo lock race rejected", status=409) from exc

            for co in change_outputs:
                cop = co.get("outpoint")
                cvs = require_int_field(co.get("value_sats"), "change value_sats", minimum=0, maximum=MAX_SATS)
                cspk = str(co.get("script_pubkey_hex", "")).lower()
                if change_script_hex is not None and cspk != change_script_hex.lower():
                    raise TreasuryError("change_script_mismatch", "change output pays wrong script")
                if not isinstance(cop, str) or not cop.startswith(txid.lower() + ":"):
                    raise TreasuryError("bad_request", "change outpoint txid mismatch")
                c.execute(
                    "INSERT INTO known_change_outpoints(outpoint, expected_value_sats, "
                    "script_pubkey_hex, txid, created_at_ms) VALUES(?,?,?,?,?) "
                    "ON CONFLICT(outpoint) DO NOTHING",
                    (cop, int(cvs), cspk, txid.lower(), now))

            # Upsert by immutable txid: an ABORTED row with identical txid (deterministic
            # inputs+outputs produce the same txid on retry) is reactivated in place.
            c.execute(
                "INSERT INTO prepared_payouts(txid, lock_id, payer_account_id, authorization_id, "
                "status, tx_hex, amount_sats, fee_sats, input_sats, change_sats, destination_sats_json, "
                "inputs_json, change_outputs_json, memo, idem_key, request_digest, journal_seq, created_at_ms) "
                "VALUES(?,?,?,?,'prepared',?,?,?,?,?,?,?,?,?,?,?,NULL,?) "
                "ON CONFLICT(txid) DO UPDATE SET "
                "lock_id=excluded.lock_id, payer_account_id=excluded.payer_account_id, "
                "authorization_id=excluded.authorization_id, status='prepared', "
                "idem_key=excluded.idem_key, request_digest=excluded.request_digest, "
                "memo=excluded.memo, created_at_ms=excluded.created_at_ms "
                "WHERE prepared_payouts.status='aborted'",
                (txid.lower(), lock_id, payer_account_id, authorization_id, tx_hex.lower(),
                 amount_sats, fee_sats, inputs_total, change_sats,
                 canonical_json(destination_sats).decode("utf-8"),
                 canonical_json(clean_inputs).decode("utf-8"),
                 canonical_json(change_outputs).decode("utf-8"),
                 self._clean_note(memo), idem_key, request_digest, now))
            chk = c.execute("SELECT status FROM prepared_payouts WHERE txid=?", (txid.lower(),)).fetchone()
            if chk is None or chk["status"] != "prepared":
                raise TreasuryError("payout_already_settled",
                                    "a non-aborted prepared payout with this txid already exists", status=409)
            self._append_audit_tx(c, "event", {
                "type": "payout_prepared", "txid": txid.lower(), "payer_account_id": payer_account_id,
                "amount_sats": amount_sats, "fee_sats": fee_sats, "change_sats": change_sats,
                "inputs": [x["outpoint"] for x in clean_inputs],
                "authorization_id": authorization_id, "request_digest": request_digest,
            }, now)
            row = c.execute("SELECT * FROM prepared_payouts WHERE txid=?", (txid.lower(),)).fetchone()
            return {"already_existed": False, "payout": self._prepared_public(dict(row))}

    def _settled_result_tx(self, c: sqlite3.Connection, row: dict | sqlite3.Row) -> dict:
        payer_bal = int(self._get_row_tx(c, row["payer_account_id"], include_enc=False)["balance_sats"])
        jseq = row["journal_seq"]
        res = {
            "transfer_id": f"tr_{int(jseq):012x}" if jseq is not None else None,
            "kind": "payout",
            "status": "executed",
            "txid": row["txid"],
            "amount_sats": int(row["amount_sats"]),
            "fee_sats": int(row["fee_sats"]),
            "balance_sats": payer_bal,
            "from_account_id": row["payer_account_id"],
            "journal_seq": int(jseq) if jseq is not None else None,
            "network": self.network_name,
        }
        if row["authorization_id"]:
            res["authorization_id"] = row["authorization_id"]
        return res

    def settle_prepared_payout(self, txid: str) -> dict:
        txid = txid.lower()
        with self._txn() as c:
            r = c.execute("SELECT * FROM prepared_payouts WHERE txid=?", (txid,)).fetchone()
            if r is None:
                raise TreasuryError("payout_not_found", f"prepared payout {txid} not found", status=404)
            if r["status"] == "settled":
                return self._settled_result_tx(c, r)
            if r["status"] == "aborted":
                raise TreasuryError("payout_already_aborted",
                                    "cannot settle a payout that was aborted", status=409)
            now = self._now_ms()
            now_wall = self._wall_ms()
            inputs = json.loads(r["inputs_json"])
            spent_pairs = [(x["outpoint"], int(x["value_sats"])) for x in inputs]
            payer = self._get_row_tx(c, r["payer_account_id"], include_enc=False)
            if payer is None:
                raise TreasuryError("not_found", "payer account missing", status=404)
            debit = int(r["amount_sats"]) + int(r["fee_sats"])
            if int(payer["balance_sats"]) < debit:
                raise TreasuryError("insufficient_balance_for_settlement",
                                    "on-chain transaction accepted but ledger payer balance insufficient; "
                                    "human reconciliation required (locks retained)", status=409)
            jseq = self._post_journal_tx(
                c, kind="payout",
                lines=[(r["payer_account_id"], -debit), (CLEARING_ACCOUNT_ID, debit)],
                initiator_account_id=r["payer_account_id"], related_account_id=None,
                amount_sats=int(r["amount_sats"]), fee_sats=int(r["fee_sats"]),
                memo=r["memo"] or f"onchain payout {txid}", onchain_txid=txid,
                spent_outpoints=spent_pairs, now_ms=now)
            for op, _vs in spent_pairs:
                c.execute("DELETE FROM pool_utxos WHERE outpoint=?", (op,))
            c.execute("DELETE FROM utxo_locks WHERE lock_id=?", (r["lock_id"],))
            for co in json.loads(r["change_outputs_json"]):
                cspk = str(co["script_pubkey_hex"]).lower()
                try:
                    addr_s = _address_for_script_hex(cspk, self.network_hrp)
                except Exception:
                    addr_s = ""
                c.execute(
                    "INSERT INTO pool_utxos(outpoint, txid, vout, value_sats, script_pubkey_hex, "
                    "address, confirmations) VALUES(?,?,?,?,?,?,0) "
                    "ON CONFLICT(outpoint) DO NOTHING",
                    (co["outpoint"], txid, int(str(co["outpoint"]).split(":")[1]),
                     int(co["value_sats"]), cspk, addr_s))
            c.execute("UPDATE prepared_payouts SET status='settled', journal_seq=? WHERE txid=?",
                      (jseq, txid))
            if r["authorization_id"]:
                c.execute(
                    "UPDATE authorizations SET state='used' WHERE id=? AND state IN ('bundle_active','approved')",
                    (r["authorization_id"],))
            row = c.execute("SELECT * FROM prepared_payouts WHERE txid=?", (txid,)).fetchone()
            res = self._settled_result_tx(c, row)
            res["settled_at_ms"] = now_wall
            return res

    def abort_prepared_payout(self, txid: str, reason: str = "") -> dict:
        txid = txid.lower()
        with self._txn() as c:
            r = c.execute("SELECT * FROM prepared_payouts WHERE txid=?", (txid,)).fetchone()
            if r is None:
                raise TreasuryError("payout_not_found", f"prepared payout {txid} not found", status=404)
            if r["status"] == "settled":
                raise TreasuryError("payout_already_settled", "cannot abort a settled payout", status=409)
            if r["status"] == "aborted":
                return {"aborted": True, "already_aborted": True, "txid": txid}
            now = self._now_ms()
            now_wall = self._wall_ms()
            c.execute("DELETE FROM utxo_locks WHERE lock_id=?", (r["lock_id"],))
            c.execute("DELETE FROM known_change_outpoints WHERE txid=?", (txid,))
            c.execute("UPDATE prepared_payouts SET status='aborted' WHERE txid=? AND status='prepared'",
                      (txid,))
            auth_reset = None
            if r["authorization_id"]:
                ar = c.execute("SELECT state, expires_at_ms FROM authorizations WHERE id=?",
                               (r["authorization_id"],)).fetchone()
                if ar is not None and ar["state"] == "bundle_active":
                    auth_reset = "approved" if int(ar["expires_at_ms"]) > now_wall else "expired"
                    c.execute("UPDATE authorizations SET state=? WHERE id=? AND state='bundle_active'",
                              (auth_reset, r["authorization_id"]))
            self._append_audit_tx(c, "event", {
                "type": "payout_aborted", "txid": txid, "reason": str(reason)[:200],
                "authorization_id": r["authorization_id"], "authorization_reset_to": auth_reset,
            }, now)
            return {"aborted": True, "already_aborted": False, "txid": txid,
                    "authorization_reset_to": auth_reset}

    def solvency_snapshot(self, verify: bool = True) -> dict:
        with self.lock:
            c = self.db()
            liab = int(c.execute(
                "SELECT COALESCE(SUM(balance_sats),0) AS s FROM accounts WHERE kind='account'"
            ).fetchone()["s"])
            clr = int(c.execute("SELECT balance_sats AS b FROM accounts WHERE id=?",
                                (CLEARING_ACCOUNT_ID,)).fetchone()["b"])
            chain_sum = int(c.execute("SELECT COALESCE(SUM(value_sats),0) AS s FROM pool_utxos").fetchone()["s"])
            locked_sats = int(c.execute(
                "SELECT COALESCE(SUM(p.value_sats),0) AS s FROM pool_utxos p "
                "JOIN utxo_locks l ON l.outpoint=p.outpoint").fetchone()["s"])
            reserved_auth = int(c.execute(
                "SELECT COALESCE(SUM(max_debit_sats),0) AS s FROM authorizations "
                "WHERE state IN ('approved','bundle_active') AND expires_at_ms > ?",
                (self._wall_ms(),)).fetchone()["s"])
        chain_ok = self.verify_chain()["ok"] if verify else True
        return {
            "liabilities_sats": liab,
            "clearing_balance_sats": clr,
            "accounting_identity_ok": liab + clr == 0,
            "pool_utxo_sats": chain_sum,
            "locked_utxo_sats": locked_sats,
            "approved_reserved_sats": reserved_auth,
            "surplus_sats": chain_sum - liab,
            "audit_ok": chain_ok,
            "solvency_ok": bool(liab + clr == 0 and chain_ok and chain_sum >= liab),
        }


def _address_for_script_hex(script_hex: str, hrp: str) -> str:
    b = bytes.fromhex(script_hex)
    if len(b) == 34 and b[0] == 0x51 and b[1] == 0x20:
        return coin.p2tr_address_from_output_key(b[2:], hrp)
    if len(b) == 22 and b[0] == 0 and b[1] == 20:
        return coin.p2wscript_to_address(b, hrp)
    return ""


def make_child_ref_from_label(label: str) -> str:
    cleaned = "".join(ch for ch in str(label or "child") if ch.isascii() and (ch.isalnum() or ch in "._-"))
    cleaned = cleaned.lstrip("._-") or "child"
    cleaned = cleaned[:64]
    if not cleaned[0].isalnum():
        cleaned = "c" + cleaned[1:63]
    return cleaned
