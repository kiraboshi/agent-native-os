"""TreasuryService: transactional orchestration between ledger, chain, and signers.

Concurrency model
-----------------
All state-changing operations acquire ``self.spend_gate`` (a process-wide RLock)
around their check / reserve / broadcast / settle steps. Ledger operations
themselves use ``BEGIN IMMEDIATE`` SQLite transactions and immutable triggers,
so ``treasuryd`` is safe even if multiple HTTP threads call concurrently.

Full-reserve invariants
-----------------------
* Internal ``allocate`` / ``pay_internal`` / ``reclaim`` move liability lines
  inside SQLite only (zero fee, zero external UTXO change) -> sum of account
  balances is invariant.
* External withdrawals debit ``payer`` by ``amount + fee`` and credit CLEARING
  only AFTER the exact signed ``tx_hex`` is reserved in ``prepared_payouts`` and
  accepted by ``bitcoind`` into mempool (``settle_prepared_payout``).
* Re-broadcasting or recovering after timeout/crash ONLY ever re-sends the exact
  immutable ``tx_hex`` stored in ``prepared_payouts`` (same txid, same fee, same
  recipients). Recovery never builds a second transaction for a ``prepared`` row.
* Change returns to the pool root Taproot address and is pre-registered in
  ``known_change_outpoints`` before broadcast, so chain re-scans never mistake
  our own change for a fresh external deposit.
"""

from __future__ import annotations

import threading
from typing import Any

from . import coin, psbt
from .adapter import ChainAdapter
from .chain import ChainRPCError
from .errors import TreasuryError
from .ledger import Ledger, ROOT_ACCOUNT_ID
from .signers import HotPoolSigner
from .util import (
    ACCOUNT_ID_RE,
    AUTH_ID_RE,
    hex_digest,
    require_idempotency,
    require_int_field,
)

MAX_PAYOUT_INPUTS = 800
DEFAULT_FEE_RATE_SAT_VB = 2


class TreasuryService:
    def __init__(
        self, *, ledger: Ledger, chain: ChainAdapter, signer: HotPoolSigner,
        max_fee_rate_sat_vb: int = 50, default_fee_rate_sat_vb: int = DEFAULT_FEE_RATE_SAT_VB,
        auth_ttl_seconds: int = 300,
    ):
        if ledger.network_hrp != chain.hrp:
            raise TreasuryError("network_hrp_mismatch",
                                f"ledger hrp {ledger.network_hrp} != chain hrp {chain.hrp}", status=500)
        self.ledger = ledger
        self.chain = chain
        self.signer = signer
        self.max_fee_rate_sat_vb = require_int_field(max_fee_rate_sat_vb, "max_fee_rate_sat_vb",
                                                     minimum=1, maximum=1_000_000)
        self.default_fee_rate_sat_vb = require_int_field(default_fee_rate_sat_vb,
                                                         "default_fee_rate_sat_vb", minimum=1,
                                                         maximum=self.max_fee_rate_sat_vb)
        self.auth_ttl_seconds = int(auth_ttl_seconds)
        self.spend_gate = threading.RLock()

    # ------------------------------------------------------------------
    # Startup, chain tracking, and UTXO pool synchronization

    def initialize(self) -> dict:
        self.ledger.verify_chain(raise_error=True)
        self.chain.assert_chain()
        with self.spend_gate:
            self._sync_pool_unlocked()
            recovered = self._recover_unsettled_unlocked()
        return {"audit_ok": True, "chain": self.chain.chain_rpc_name,
                "network": self.chain.network, "recovered_payouts": recovered}

    def health(self) -> dict:
        info = self.chain.assert_chain()
        chain_ok = self.ledger.verify_chain()["ok"]
        solv = self.ledger.solvency_snapshot(verify=False)
        out = {
            "service": "treasuryd",
            "network": self.chain.network,
            "chain": info.get("chain"),
            "block_height": int(info.get("blocks", 0)),
            "audit_ok": chain_ok,
            "solvency_ok": bool(chain_ok and solv["accounting_identity_ok"] and solv["solvency_ok"]),
        }
        meta = getattr(self.chain, "currency_metadata", None)
        if callable(meta):
            out["currency"] = meta()
        return out

    def _tracked_scripts(self) -> set[str]:
        return {
            coin.address_to_scriptpubkey(a, self.chain.hrp).hex()
            for a in self.ledger.tracked_addresses(include_root=True)
        }

    def track_account_chain(self, account_id: str) -> None:
        acct = self.ledger.get_account(account_id, include_enc=False)
        if not acct or not acct.get("taproot_address"):
            return
        ts = 1 if self.chain.network == "regtest" else max(1, int(acct["created_at_ms"] // 1000) - 120)
        self.chain.track_address(acct["taproot_address"], label=account_id, scan_timestamp=ts)

    def _sync_pool_unlocked(self) -> dict:
        self.chain.assert_chain()
        self.chain.ensure_watch_wallet()
        addrs = self.ledger.tracked_addresses(include_root=True)
        mapping: dict[str, int] = {}
        for addr_s, aid in addrs.items():
            row = self.ledger.get_account(aid, include_enc=False)
            mapping[addr_s] = int(row["created_at_ms"]) if row else 0
        self.chain.sync_tracked_addresses(mapping)
        unspents, tip = self.chain.list_tracked_utxos(self._tracked_scripts(), include_unconfirmed=True)
        return self.ledger.apply_chain_snapshot(unspents, chain_tip_height=tip)

    def sync_pool(self) -> dict:
        with self.spend_gate:
            return self._sync_pool_unlocked()

    # ------------------------------------------------------------------
    # Account / allocation wrappers (keeps chain watch wallet tracking fresh)

    def allocate(self, *, caller_account_id: str, **kwargs) -> dict:
        with self.spend_gate:
            res = self.ledger.allocate(caller_account_id=caller_account_id, **kwargs)
            try:
                self.track_account_chain(res["to_account_id"])
            except Exception:
                pass  # non-fatal; next sync_pool will track it
            return res

    def admin_allocate(self, *, parent_account_id: str, **kwargs) -> dict:
        with self.spend_gate:
            res = self.ledger.admin_allocate(parent_account_id=parent_account_id, **kwargs)
            self.track_account_chain(res["to_account_id"])
            return res

    def admin_create_account(self, **kwargs) -> dict:
        res = self.ledger.create_admin_account(**kwargs)
        try:
            self.track_account_chain(res["account"]["account_id"])
        except Exception:
            pass
        return res

    def pay_internal(self, *, caller_account_id: str, **kwargs) -> dict:
        with self.spend_gate:
            return self.ledger.pay_internal(caller_account_id=caller_account_id, **kwargs)

    def reclaim(self, *, caller_account_id: str, **kwargs) -> dict:
        with self.spend_gate:
            return self.ledger.reclaim(caller_account_id=caller_account_id, **kwargs)

    def admin_reclaim(self, *, parent_account_id: str, **kwargs) -> dict:
        with self.spend_gate:
            return self.ledger.admin_reclaim(parent_account_id=parent_account_id, **kwargs)

    def pay_from_account_token(self, *, caller_account_id: str, body: dict) -> dict:
        """Handle exact plugin ``POST /v1/pay`` body.

        Modes:
        * ``{authorization_id, idempotency_key}`` -> execute human-approved frozen intent.
        * ``{to_account_id, amount_sats, idempotency_key, note?}`` -> 0-fee internal transfer.
        * ``{to_address, amount_sats, idempotency_key, note?}`` -> on-chain external withdrawal
          (instant only up to ``auto_external_limit_sats``; otherwise frozen approval request).
        """
        if not isinstance(body, dict):
            raise TreasuryError("bad_request", "pay body must be an object")
        if "authorization_id" in body:
            extra = set(body) - {"authorization_id", "idempotency_key"}
            if extra:
                raise TreasuryError(
                    "bad_request",
                    "approval execution mode accepts ONLY authorization_id and idempotency_key",
                    status=400)
            if body.get("authorization_id") is None:
                raise TreasuryError("bad_request", "authorization_id must not be null")
            return self.pay_approved_authorization(
                caller_account_id=caller_account_id,
                authorization_id=body["authorization_id"],
                idempotency_key=body["idempotency_key"])

        extra = set(body) - {"to_account_id", "to_address", "amount_sats", "idempotency_key", "note"}
        if extra:
            raise TreasuryError("unknown_field",
                                f"pay: unexpected field(s): {', '.join(sorted(extra)[:5])}", status=400)
        has_id = "to_account_id" in body and body["to_account_id"] is not None
        has_addr = "to_address" in body and body["to_address"] is not None
        if has_id == has_addr:
            raise TreasuryError("bad_request",
                                "pay requires exactly one of to_account_id or to_address")
        amount = require_int_field(body.get("amount_sats"), "amount_sats", minimum=1)
        idem_key = require_idempotency(body.get("idempotency_key"))
        if has_id:
            aid = body["to_account_id"]
            if not isinstance(aid, str) or not ACCOUNT_ID_RE.match(aid):
                raise TreasuryError("bad_request", "to_account_id must match acct_<32 hex>")
            return self.pay_internal(caller_account_id=caller_account_id, to_account_id=aid,
                                     amount_sats=amount, idempotency_key=idem_key,
                                     note=body.get("note") or "")
        return self.pay_external_request(
            caller_account_id=caller_account_id,
            to_address=body["to_address"], amount_sats=amount,
            idempotency_key=idem_key, note=body.get("note") or "")

    # ------------------------------------------------------------------
    # External payout request / human approval flow

    def _validate_external_destination(self, to_address: str) -> bytes:
        if not isinstance(to_address, str):
            raise TreasuryError("bad_request", "to_address must be a string")
        try:
            spk = coin.address_to_scriptpubkey(to_address, expected_hrp=self.chain.hrp)
        except ValueError as exc:
            msg = str(exc)
            if "wrong_network_address" in msg:
                raise TreasuryError("wrong_network_address",
                                    f"address network prefix does not match {self.chain.hrp}") from exc
            raise TreasuryError("bad_address", f"invalid {self.chain.hrp} address: {msg[:100]}") from exc
        spk_hex = spk.hex()
        if spk_hex in self._tracked_scripts():
            raise TreasuryError("destination_is_pool_address",
                                "destination belongs to a treasury account; use to_account_id for a 0-fee internal transfer")
        return spk

    def _fee_for_tx(self, n_inputs: int, outputs: list[coin.TxOut], fee_rate: int) -> tuple[int, int]:
        dummy_in = [coin.TxIn(b"\x11" * 32, i, b"", 0xfffffffd) for i in range(n_inputs)]
        dummy_tx = coin.Tx(version=2, vin=dummy_in, vout=list(outputs), locktime=0,
                           witnesses=[[b"\x00" * 64] for _ in range(n_inputs)])
        vsize = (dummy_tx.weight() + 3) // 4
        return int(vsize * fee_rate), vsize

    def _estimate_payout_fee_cap(self, amount_sats: int, to_spk: bytes, fee_rate: int) -> int:
        # Conservative estimate assuming 4 inputs (consolidation headroom) for approval max_fee cap.
        est_fee, _ = self._fee_for_tx(4, [coin.TxOut(amount_sats, to_spk), coin.TxOut(1000, to_spk)], fee_rate)
        return int(est_fee * 3 + 500)

    def pay_external_request(self, *, caller_account_id: str, to_address: str,
                             amount_sats: int, idempotency_key: str, note: str = "") -> dict:
        amount_sats = require_int_field(amount_sats, "amount_sats", minimum=1)
        idem_key = require_idempotency(idempotency_key)
        with self.spend_gate:
            to_spk = self._validate_external_destination(to_address)
            acct = self.ledger.get_account(caller_account_id, include_enc=False)
            if acct is None:
                raise TreasuryError("not_found", "caller account not found", status=404)
            auto_limit = int(acct.get("auto_external_limit_sats",
                                      acct.get("max_external_auto_sats")) or 0)
            clean_note = self.ledger._clean_note(note)
            if amount_sats <= auto_limit:
                return self._execute_direct_external_unlocked(
                    payer_account_id=caller_account_id, to_address=to_address,
                    to_spk=to_spk, amount_sats=amount_sats, idem_key=idem_key, note=clean_note)

            # Above auto limit (default 0 for every account): create frozen human approval request.
            max_fee_cap = self._estimate_payout_fee_cap(amount_sats, to_spk, self.default_fee_rate_sat_vb)
            auth = self.ledger.create_external_authorization(
                account_id=caller_account_id, to_address=to_address,
                script_pubkey_hex=to_spk.hex(), amount_sats=int(amount_sats),
                max_fee_sats=max_fee_cap, fee_rate_sat_vb=self.default_fee_rate_sat_vb,
                note=clean_note, ttl_seconds=self.auth_ttl_seconds,
                idempotency_key=idem_key)
            return {
                "status": "pending_approval",
                "authorization_id": auth["authorization_id"],
                "intent_digest": auth["intent_digest"],
                "amount_sats": int(amount_sats),
                "fee_sats": 0,  # NOT paid; estimated fee cap is in max_fee_sats on admin view
                "max_fee_sats": max_fee_cap,
                "expires_at": auth["expires_at"],
                "account_id": caller_account_id,
                "to_address": to_address,
            }

    def pay_approved_authorization(self, *, caller_account_id: str,
                                   authorization_id: str, idempotency_key: str) -> dict:
        idem_key = require_idempotency(idempotency_key)
        if not isinstance(authorization_id, str) or not AUTH_ID_RE.match(authorization_id):
            raise TreasuryError("bad_request", "authorization_id must match auth_<32 hex>")
        req_digest = hex_digest("service.pay_auth.v1", {
            "payer_account_id": caller_account_id, "authorization_id": authorization_id,
        })
        with self.spend_gate:
            existing = self.ledger.find_payout_by_idem(caller_account_id, idem_key)
            if existing is not None and existing["status"] != "aborted":
                if existing["request_digest"] != req_digest:
                    raise TreasuryError("idempotency_conflict",
                                        "idempotency_key reused for a different request", status=409)
                return self._recover_single_payout_unlocked(existing)
            auth = self.ledger.claim_authorization_for_payout(
                account_id=caller_account_id, authorization_id=authorization_id)
            self._sync_pool_unlocked()
            to_spk = bytes.fromhex(auth["script_pubkey_hex"])
            built = self._build_payout_unlocked(
                amount_sats=int(auth["amount_sats"]), to_spk=to_spk,
                max_fee_sats=int(auth["max_fee_sats"]), fee_rate=int(auth["fee_rate_sat_vb"]))
            reserved = self.ledger.reserve_payout(
                payer_account_id=caller_account_id,
                txid=built["txid"], tx_hex=built["tx_hex"], inputs=built["inputs"],
                amount_sats=int(auth["amount_sats"]), fee_sats=built["fee_sats"],
                change_sats=built["change_sats"], destination_sats=built["destination_sats"],
                change_outputs=built["change_outputs"], idem_key=idem_key,
                request_digest=req_digest, max_fee_sats=int(auth["max_fee_sats"]),
                authorization_id=authorization_id, memo=auth["note"],
                change_script_hex=built["change_script_hex"],
            )
            payout = reserved["payout"]
            return self._broadcast_and_settle_unlocked(payout)

    def _execute_direct_external_unlocked(self, *, payer_account_id: str, to_address: str,
                                          to_spk: bytes, amount_sats: int,
                                          idem_key: str, note: str) -> dict:
        req_digest = hex_digest("service.pay_direct.v1", {
            "payer_account_id": payer_account_id, "to_address": to_address,
            "to_script_hex": to_spk.hex(), "amount_sats": int(amount_sats), "note": note,
        })
        existing = self.ledger.find_payout_by_idem(payer_account_id, idem_key)
        if existing is not None and existing["status"] != "aborted":
            if existing["request_digest"] != req_digest:
                raise TreasuryError("idempotency_conflict",
                                    "idempotency_key reused for a different payment", status=409)
            return self._recover_single_payout_unlocked(existing)
        self._sync_pool_unlocked()
        fee_rate = self.default_fee_rate_sat_vb
        est_fee, _ = self._fee_for_tx(2, [coin.TxOut(amount_sats, to_spk), coin.TxOut(1000, to_spk)], fee_rate)
        max_fee_cap = max(int(est_fee * 4 + 200), self.default_fee_rate_sat_vb * 300)
        built = self._build_payout_unlocked(
            amount_sats=amount_sats, to_spk=to_spk, max_fee_sats=max_fee_cap, fee_rate=fee_rate)
        reserved = self.ledger.reserve_payout(
            payer_account_id=payer_account_id, txid=built["txid"], tx_hex=built["tx_hex"],
            inputs=built["inputs"], amount_sats=amount_sats, fee_sats=built["fee_sats"],
            change_sats=built["change_sats"], destination_sats=built["destination_sats"],
            change_outputs=built["change_outputs"], idem_key=idem_key, request_digest=req_digest,
            max_fee_sats=max_fee_cap, authorization_id=None, memo=note,
            change_script_hex=built["change_script_hex"])
        return self._broadcast_and_settle_unlocked(reserved["payout"])

    # ------------------------------------------------------------------
    # PSBT construction, deterministic coin selection, policy verification

    def _build_payout_unlocked(self, *, amount_sats: int, to_spk: bytes,
                               max_fee_sats: int, fee_rate: int) -> dict:
        if fee_rate < 1 or fee_rate > self.max_fee_rate_sat_vb:
            raise TreasuryError("fee_rate_cap_exceeded",
                                f"fee rate {fee_rate} outside allowed [1, {self.max_fee_rate_sat_vb}]")
        root_acct = self.ledger.get_account(ROOT_ACCOUNT_ID, include_enc=False)
        change_spk = coin.address_to_scriptpubkey(root_acct["taproot_address"], self.chain.hrp)
        change_spk_hex = change_spk.hex()
        to_spk_hex = to_spk.hex()
        dest_map = {to_spk_hex: int(amount_sats)}

        cands = self.ledger.list_available_pool_utxos(min_confirmations=1)
        if not cands:
            raise TreasuryError("insufficient_pool_utxos",
                                "no confirmed unlocked pool UTXOs available for on-chain payout", status=409)

        selected: list[dict] = []
        acc_in = 0
        change_sats = 0
        fee_sats = 0
        vsize_est = 0
        found = False
        for idx, u in enumerate(cands):
            if idx >= MAX_PAYOUT_INPUTS:
                break
            selected.append(u)
            acc_in += int(u["value_sats"])
            fee_c, _vs2 = self._fee_for_tx(
                len(selected), [coin.TxOut(amount_sats, to_spk), coin.TxOut(1000, change_spk)], fee_rate)
            rem = acc_in - amount_sats - fee_c
            if rem >= coin.DUST_LIMIT_SATS:
                change_sats = rem
                fee_sats = fee_c
                found = True
                break
            fee_1out, vs1 = self._fee_for_tx(len(selected), [coin.TxOut(amount_sats, to_spk)], fee_rate)
            rem1 = acc_in - amount_sats
            if rem1 >= fee_1out and rem1 <= max_fee_sats and fee_1out <= vs1 * self.max_fee_rate_sat_vb:
                change_sats = 0
                fee_sats = fee_1out
                found = True
                break

        if not found:
            raise TreasuryError(
                "insufficient_pool_utxos",
                f"pool confirmed UTXOs ({acc_in} sats in {len(selected)} inputs) cannot fund "
                f"{amount_sats} sats plus fee within fee cap {max_fee_sats}",
                status=409)
        # Recompute exact fee for final output layout and input count.
        out_vouts = [coin.TxOut(amount_sats, to_spk)]
        if change_sats > 0:
            out_vouts.append(coin.TxOut(change_sats, change_spk))
        fee_exact, vsize_exact = self._fee_for_tx(len(selected), out_vouts, fee_rate)
        input_sum = sum(int(u["value_sats"]) for u in selected)
        if len(out_vouts) == 1:
            # No change output on chain: the entire input remainder is miner fee.
            change_sats = 0
            fee_exact = input_sum - amount_sats
            vsize_exact = self._fee_for_tx(len(selected), out_vouts, fee_rate)[1]
        else:
            change_sats = input_sum - amount_sats - fee_exact
            if change_sats <= 0:
                # Defensive: remainder is non-positive; drop change output entirely.
                out_vouts = [coin.TxOut(amount_sats, to_spk)]
                change_sats = 0
                fee_exact = input_sum - amount_sats
                vsize_exact = self._fee_for_tx(len(selected), out_vouts, fee_rate)[1]
            else:
                out_vouts[1] = coin.TxOut(change_sats, change_spk)
        if fee_exact <= 0:
            raise TreasuryError("invalid_fee",
                                f"computed non-positive fee {fee_exact}", status=500)
        if fee_exact > max_fee_sats:
            raise TreasuryError("fee_cap_exceeded",
                                f"computed fee {fee_exact} exceeds cap {max_fee_sats}")
        if fee_exact > vsize_exact * self.max_fee_rate_sat_vb:
            raise TreasuryError("fee_rate_cap_exceeded",
                                f"effective fee rate {fee_exact}/{vsize_exact} exceeds policy")
        if (len(out_vouts) not in (1, 2)
                or sum(int(o.value_sats) for o in out_vouts) + fee_exact != input_sum
                or change_sats != (int(out_vouts[1].value_sats) if len(out_vouts) == 2 else 0)):
            raise TreasuryError("conservation_mismatch",
                                "payout outputs, change and fee do not sum to inputs", status=500)

        # Cross-check live chain UTXO existence & value before signing (pool mirror could lag).
        tracked = self.ledger.tracked_addresses(include_root=True)
        spk_to_addr = {coin.address_to_scriptpubkey(a, self.chain.hrp).hex(): a for a in tracked}
        input_maps = []
        expected_prevouts = []
        input_account_ids = []
        clean_inputs = []
        prev_txins = []
        for u in selected:
            spk_hex = str(u["script_pubkey_hex"]).lower()
            addr_s = spk_to_addr.get(spk_hex)
            owner_aid = tracked.get(addr_s) if addr_s else None
            if not owner_aid:
                raise TreasuryError("utxo_owner_missing", "pool UTXO lacks owning account", status=500)
            live = self.chain.gettxout(u["txid"], int(u["vout"]), include_mempool=True)
            if live is None or live["value_sats"] != int(u["value_sats"]) or live["script_pubkey_hex"] != spk_hex:
                # Refresh pool mirror once in case an external spend happened; fail cleanly without locking.
                self._sync_pool_unlocked()
                raise TreasuryError("pool_utxo_stale",
                                    f"pool UTXO {u['outpoint']} is no longer unspent on chain; retry with same key",
                                    status=409)
            acct_row = self.ledger.get_account(owner_aid, include_enc=False)
            x32 = bytes.fromhex(acct_row["pubkey_xonly"])
            prev_txins.append(coin.TxIn(bytes.fromhex(u["txid"])[::-1], int(u["vout"]), b"", 0xfffffffd))
            in_map = psbt.taproot_input_fields(
                witness_utxo=coin.TxOut(int(u["value_sats"]), bytes.fromhex(spk_hex)),
                tap_internal_key=x32)
            input_maps.append(in_map)
            expected_prevouts.append(psbt.PrevoutExpectation(
                outpoint=u["outpoint"], value_sats=int(u["value_sats"]), script_pubkey=bytes.fromhex(spk_hex)))
            input_account_ids.append(owner_aid)
            clean_inputs.append({"outpoint": u["outpoint"], "value_sats": int(u["value_sats"]),
                                 "script_pubkey_hex": spk_hex})

        unsigned_tx = coin.Tx(version=2, vin=prev_txins, vout=out_vouts, locktime=0)
        original_psbt = psbt.psbt_from_unsigned_tx(unsigned_tx, input_maps)
        psbt.verify_psbt_policy(original_psbt, expected_prevouts, change_spk, dest_map, max_fee_sats)
        fin_tx = self.signer.sign_pool_psbt(
            original_psbt, input_account_ids=input_account_ids,
            expected_prevouts=expected_prevouts, change_script_pubkey=change_spk,
            destination_sats=dest_map, max_fee_sats=max_fee_sats)
        if fin_tx.txid_hex() != unsigned_tx.txid_hex():
            raise TreasuryError("signer_txid_changed", "signing changed non-witness txid", status=500)
        txid = fin_tx.txid_hex()
        raw_hex = fin_tx.serialize(include_witness=True).hex()
        acc = self.chain.test_mempool_accept(raw_hex)
        if not acc["allowed"]:
            raise TreasuryError("mempool_rejected",
                                f"bitcoind mempool policy rejected tx: {acc.get('reject_reason')} "
                                f"{acc.get('reject_details') or ''}".strip(), status=400)
        change_outputs = []
        if len(out_vouts) == 2 and change_sats > 0:
            change_outputs.append({
                "outpoint": f"{txid}:1", "value_sats": int(change_sats),
                "script_pubkey_hex": change_spk_hex,
            })
        return {
            "txid": txid, "tx_hex": raw_hex, "fee_sats": int(fee_exact),
            "change_sats": int(change_sats), "destination_sats": dest_map,
            "change_outputs": change_outputs, "change_script_hex": change_spk_hex,
            "inputs": clean_inputs, "vsize": vsize_exact,
        }

    # ------------------------------------------------------------------
    # Broadcast, settle, crash/timeout recovery (immutable tx_hex ONLY)

    def _payout_response(self, res: dict) -> dict:
        out = dict(res)
        out["status"] = "executed"
        txid = out["txid"]
        try:
            conf = self.chain.tx_confirmations(txid)
        except Exception:
            conf = None
        out["confirmations"] = int(conf) if conf is not None and conf >= 0 else 0
        return out

    def _broadcast_and_settle_unlocked(self, payout: dict) -> dict:
        txid = payout["txid"]
        tx_hex = payout["tx_hex"]
        try:
            self.chain.broadcast_tx(tx_hex, txid)
        except ChainRPCError as exc:
            if self.chain.mempool_has(txid):
                res = self.ledger.settle_prepared_payout(txid)
                return self._payout_response(res)
            raise TreasuryError("payout_outcome_uncertain",
                                f"payout {txid} is durably prepared; retry with SAME idempotency_key",
                                status=503) from exc
        except TreasuryError as exc:
            # Distinguish transport uncertainty vs definitive policy rejection.
            if exc.code in ("chain_rpc_unreachable", "chain_rpc_bad_json"):
                if self.chain.mempool_has(txid):
                    res = self.ledger.settle_prepared_payout(txid)
                    return self._payout_response(res)
                # Do NOT abort: signed tx + locks retained for exact idempotent recovery.
                raise TreasuryError("payout_outcome_uncertain",
                                    f"payout {txid} is durably prepared; retry with SAME idempotency_key",
                                    status=503) from exc
            # Definitive rejection: verify not in mempool / wallet before aborting locks.
            if not self.chain.mempool_has(txid) and not self.chain.tx_in_known_wallet(txid):
                self.ledger.abort_prepared_payout(txid, exc.message)
            raise
        res = self.ledger.settle_prepared_payout(txid)
        return self._payout_response(res)

    def _recover_single_payout_unlocked(self, payout: dict) -> dict:
        txid = payout["txid"]
        tx_hex = payout["tx_hex"]
        if payout["status"] == "settled":
            res = self.ledger.settle_prepared_payout(txid)
            return self._payout_response(res)
        if payout["status"] == "aborted":
            raise TreasuryError("payout_aborted", "previous attempt for this idempotency_key was aborted",
                                status=409)
        # status == 'prepared': check chain/mempool first; never create a new transaction.
        conf = self.chain.tx_confirmations(txid)
        if conf is not None or self.chain.mempool_has(txid):
            res = self.ledger.settle_prepared_payout(txid)
            return self._payout_response(res)
        # Not known to node mempool/wallet: check if inputs are still unspent on chain.
        inputs = payout["inputs"]
        first_spent = False
        if inputs:
            try:
                op0 = inputs[0]["outpoint"]
                tx0, vout0 = op0.rsplit(":", 1)
                first_spent = self.chain.gettxout(tx0, int(vout0), include_mempool=True) is None
            except Exception:
                first_spent = False
        if not first_spent:
            acc = self.chain.test_mempool_accept(tx_hex)
            if acc["allowed"]:
                self.chain.broadcast_tx(tx_hex, txid)
                res = self.ledger.settle_prepared_payout(txid)
                return self._payout_response(res)
            # Policy rejected now and not in mempool (e.g. conflicting input spend).
            if not self.chain.mempool_has(txid):
                self.ledger.abort_prepared_payout(txid, f"recovery mempool reject: {acc.get('reject_reason')}")
                raise TreasuryError("mempool_rejected",
                                    f"prepared tx can no longer enter mempool ({acc.get('reject_reason')}); "
                                    "authorization released for a fresh request if still approved",
                                    status=409)
        else:
            # Input already spent by a tx we do not see -> conflicting spend; never re-spend input.
            if not self.chain.mempool_has(txid):
                self.ledger.abort_prepared_payout(txid, "recovery found input spent by another transaction")
                raise TreasuryError("utxo_spent_externally",
                                    "pool input was spent by another transaction; locks released", status=409)
        raise TreasuryError("payout_recovery_inconclusive",
                            f"could not conclusively recover payout {txid}; retry shortly", status=503)

    def _recover_unsettled_unlocked(self) -> int:
        count = 0
        for p in self.ledger.list_unsettled_payouts():
            try:
                self._recover_single_payout_unlocked(p)
                count += 1
            except Exception:
                # Leave prepared row & locks intact; operator can inspect or retry later.
                continue
        # Re-broadcast any settled but unconfirmed payouts still absent from mempool (idempotent exact hex).
        # Only needed for mempool eviction robustness; bounded to 32 most recent.
        with self.ledger.lock:
            rows = self.ledger.db().execute(
                "SELECT txid, tx_hex FROM prepared_payouts WHERE status='settled' "
                "ORDER BY created_at_ms DESC LIMIT 32").fetchall()
        for r in rows:
            try:
                if self.chain.tx_confirmations(r["txid"]) is None and not self.chain.mempool_has(r["txid"]):
                    self.chain.broadcast_tx(r["tx_hex"], r["txid"])
            except Exception:
                pass
        return count

    def recover_unsettled_payouts(self) -> int:
        with self.spend_gate:
            return self._recover_unsettled_unlocked()
