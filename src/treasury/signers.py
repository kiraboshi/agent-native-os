"""PSBT signers for treasuryd: hot pool keys and external hardware adapters.

Security properties enforced here:
* ``verify_psbt_policy`` is run BEFORE any key touches the sighash (checks every
  input outpoint/value/script against caller-supplied verified expectations,
  destination scripts/amounts, change script, and fee cap).
* Each input is signed ONLY with the keystore key of its owning account after
  re-verifying ``tap_internal_key`` and the tweaked BIP-86 output script match the
  actual ``witness_utxo`` prevout script.
* Signatures are returned as candidate PSBT maps and passed through
  ``psbt.merge_signatures(original, [candidate])``. That function cryptographically
  re-verifies every signature against ``original`` and copies ONLY valid signature
  fields — proprietary fields, altered outputs, prevout spoofing and extra witness
  items cannot cross into the signed transaction (defense against Dark Skippy style
  covert-channel / malicious signer output substitution).
* Hardware wallet flows export/import PSBT Base64/hex and go through the exact
  same ``merge_signatures`` + ``finalize_psbt`` boundary. No raw 32-byte digest
  signing interface exists anywhere in this module.
"""

from __future__ import annotations

import base64
from typing import Protocol

from . import coin, psbt
from .errors import TreasuryError
from .keystore import KeyStore


class PoolSigner(Protocol):
    def sign_pool_psbt(
        self, original: psbt.Psbt, *, input_account_ids: list[str],
        expected_prevouts: list[psbt.PrevoutExpectation],
        change_script_pubkey: bytes, destination_sats: dict[str, int],
        max_fee_sats: int,
    ) -> coin.Tx:
        ...


class HotPoolSigner:
    """Signs pool UTXOs held at per-account Taproot addresses using keystore keys."""

    def __init__(self, keystore: KeyStore, account_lookup):
        """``account_lookup(aid, include_enc=True)`` -> account row dict or None."""
        self.keystore = keystore
        self._account_lookup = account_lookup

    def sign_pool_psbt(
        self, original: psbt.Psbt, *, input_account_ids: list[str],
        expected_prevouts: list[psbt.PrevoutExpectation],
        change_script_pubkey: bytes, destination_sats: dict[str, int],
        max_fee_sats: int,
    ) -> coin.Tx:
        pol = psbt.verify_psbt_policy(
            original, expected_prevouts, change_script_pubkey,
            destination_sats, max_fee_sats)
        tx = psbt.get_unsigned_tx(original)
        if len(input_account_ids) != len(tx.vin):
            raise TreasuryError("signer_input_owner_mismatch",
                                "input_account_ids length must equal input count", status=400)
        prevouts = [psbt.psbt_prevout(original, j)[0] for j in range(len(tx.vin))]
        cand_maps: list[dict[bytes, bytes]] = []
        for i, aid in enumerate(input_account_ids):
            acct = self._account_lookup(aid, True)
            if acct is None or acct.get("kind") != "account" or not acct.get("enc_key"):
                raise TreasuryError("signer_key_missing",
                                    f"account key unavailable for input {i}", status=500)
            x32 = bytes.fromhex(acct["pubkey_xonly"])
            imap = original.input_maps[i]
            internal_key = imap.get(psbt.K_TAP_INTERNAL_KEY)
            if internal_key is not None and bytes(internal_key) != x32:
                raise TreasuryError("signer_internal_key_mismatch",
                                    f"PSBT internal key for input {i} is not the owning account key",
                                    status=400)
            expected_spk = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(x32, None))
            if prevouts[i].script_pubkey != expected_spk:
                raise TreasuryError("signer_prevout_owner_mismatch",
                                    f"input {i} prevout is not controlled by account {aid}",
                                    status=403)
            digest = coin.taproot_sighash(tx, i, prevouts, leaf_hash=None,
                                          sighash_type=coin.SIGHASH_DEFAULT)
            sig = self.keystore.sign_taproot_spend(
                aid, acct["pubkey_xonly"], acct["enc_key"], digest, merkle_root=None)
            cand_maps.append({psbt.K_TAP_KEY_SIG: sig})

        cand = psbt.psbt_from_unsigned_tx(tx, cand_maps)
        merged = psbt.merge_signatures(original, [cand])
        fin_tx = psbt.finalize_psbt(merged)
        if fin_tx.serialize(include_witness=False) != tx.serialize(include_witness=False):
            raise TreasuryError("signer_tx_mutated", "finalized tx changed non-witness data", status=500)
        _ = pol
        return fin_tx


class HardwarePsbtAdapter:
    """Air-gapped PSBT adapter (SeedSigner, Specter DIY, Coldcard, Sparrow, Keycard Shell).

    Human signs ``psbt_base64`` on their hardware wallet or watch-only coordinator
    and returns the signed PSBT (Base64). We NEVER execute anything from the
    returned file except verified signatures extracted via ``merge_signatures``.
    """

    @staticmethod
    def export_for_hardware(
        original: psbt.Psbt, *,
        expected_prevouts: list[psbt.PrevoutExpectation],
        change_script_pubkey: bytes, destination_sats: dict[str, int],
        max_fee_sats: int,
    ) -> dict:
        pol = psbt.verify_psbt_policy(
            original, expected_prevouts, change_script_pubkey,
            destination_sats, max_fee_sats)
        tx = psbt.get_unsigned_tx(original)
        return {
            "psbt_base64": psbt.psbt_to_base64(original),
            "format": "PSBTv0 base64 (BIP-174)",
            "inputs": [
                {
                    "outpoint": f"{t.prev_txid_le[::-1].hex()}:{t.vout}",
                    "value_sats": psbt.psbt_prevout(original, i)[0].value_sats,
                }
                for i, t in enumerate(tx.vin)
            ],
            "outputs": [
                {"value_sats": o.value_sats, "script_pubkey_hex": o.script_pubkey.hex()}
                for o in tx.vout
            ],
            "fee_sats": pol["fee_sats"],
            "max_fee_sats": max_fee_sats,
            "destination_sats": dict(destination_sats),
        }

    @staticmethod
    def import_signed(
        original: psbt.Psbt, signed_psbt: str, *, signed_is_hex: bool = False,
        expected_prevouts: list[psbt.PrevoutExpectation],
        change_script_pubkey: bytes, destination_sats: dict[str, int],
        max_fee_sats: int,
    ) -> coin.Tx:
        if not isinstance(signed_psbt, str):
            raise TreasuryError("bad_request", "signed_psbt must be a string")
        try:
            if signed_is_hex:
                candidate = psbt.loads(bytes.fromhex(signed_psbt.strip()))
            else:
                candidate = psbt.psbt_from_base64(signed_psbt)
        except ValueError as exc:
            raise TreasuryError("bad_psbt", f"invalid signed PSBT encoding: {str(exc)[:120]}") from exc
        return HardwarePsbtAdapter.merge_and_finalize(
            original, candidate, expected_prevouts=expected_prevouts,
            change_script_pubkey=change_script_pubkey,
            destination_sats=destination_sats, max_fee_sats=max_fee_sats)

    @staticmethod
    def merge_and_finalize(
        original: psbt.Psbt, candidate: psbt.Psbt, *,
        expected_prevouts: list[psbt.PrevoutExpectation],
        change_script_pubkey: bytes, destination_sats: dict[str, int],
        max_fee_sats: int,
    ) -> coin.Tx:
        # Original must still satisfy policy independently of candidate claims.
        psbt.verify_psbt_policy(
            original, expected_prevouts, change_script_pubkey,
            destination_sats, max_fee_sats)
        # Candidate must not substitute outputs/prevouts either (clear typed failure).
        try:
            psbt.verify_psbt_policy(
                candidate, expected_prevouts, change_script_pubkey,
                destination_sats, max_fee_sats)
        except ValueError as exc:
            raise TreasuryError("candidate_policy_rejected",
                                f"signed PSBT violates treasury policy: {str(exc)[:160]}") from exc
        try:
            merged = psbt.merge_signatures(original, [candidate])
            fin_tx = psbt.finalize_psbt(merged)
        except ValueError as exc:
            raise TreasuryError("signature_merge_failed",
                                f"PSBT signature verification/merge failed: {str(exc)[:140]}") from exc
        tx = psbt.get_unsigned_tx(original)
        if fin_tx.serialize(include_witness=False) != tx.serialize(include_witness=False):
            raise TreasuryError("candidate_policy_rejected", "finalized tx differs from original")
        return fin_tx


def psbt_bytes_to_b64(raw: bytes) -> str:
    return base64.b64encode(raw).decode("ascii")


def extract_signature_candidate_maps(p: psbt.Psbt) -> list[dict[bytes, bytes]]:
    """Return maps containing ONLY signature-key entries derived from ``p``.

    Wallets (including Bitcoin Core ``walletprocesspsbt``) often finalize complete
    inputs into ``final_scriptwitness`` (0x08) rather than ``tap_key_sig`` (0x13).
    We convert key-path stacks ``[sig]`` into ``tap_key_sig`` candidates and P2WPKH
    stacks ``[sig, pub]`` into ``partial_sig`` candidates — WITHOUT trusting them:
    callers pass these maps through ``psbt.merge_signatures`` which cryptographically
    re-verifies every signature against prevouts before including anything.
    Script-path ``0x14`` and ECDSA ``0x02`` entries already present are also passed
    through for ``merge_signatures`` verification. All non-signature fields are dropped.
    """
    out: list[dict[bytes, bytes]] = []
    for i, m in enumerate(p.input_maps):
        cand: dict[bytes, bytes] = {}
        for k, v in m.items():
            kb = bytes(k)
            if kb == psbt.K_TAP_KEY_SIG:
                cand[kb] = bytes(v)
            elif kb[0] == psbt.INPUT_TAP_SCRIPT_SIG and len(kb) == 65:
                cand[kb] = bytes(v)
            elif kb[0] == psbt.INPUT_PARTIAL_SIG and len(kb) == 34:
                cand[kb] = bytes(v)
        if psbt.K_FINAL_SCRIPTWITNESS in m:
            try:
                stack, end = coin.parse_witness_stack(bytes(m[psbt.K_FINAL_SCRIPTWITNESS]), 0)
                sp = psbt.psbt_prevout(p, i)[0].script_pubkey
                if end == len(m[psbt.K_FINAL_SCRIPTWITNESS]) and stack:
                    if len(stack) == 1 and len(sp) == 34 and sp[:2] == b"\x51\x20":
                        cand.setdefault(psbt.K_TAP_KEY_SIG, stack[0])
                    elif len(stack) == 2 and len(sp) == 22 and sp[:2] == b"\x00\x14":
                        if coin.hash160(stack[1]) == sp[2:]:
                            cand.setdefault(psbt._key(psbt.INPUT_PARTIAL_SIG, stack[1]), stack[0])
            except Exception:
                pass  # malformed witness -> contributes no candidate signatures
        out.append(cand)
    return out
