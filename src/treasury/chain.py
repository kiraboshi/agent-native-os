"""Bitcoin Core RPC adapter for ``treasuryd`` (loopback-only, Decimal-exact sats).

Key invariants:
* RPC endpoint host is pinned to loopback (``127.0.0.1`` / ``localhost`` / ``::1``)
  over plain ``http`` (Bitcoin Core's native transport); no remote hosts or TLS
  downgrade surprises.
* All BTC decimal amounts are decoded with ``json.loads(..., parse_float=Decimal)``
  so satoshi conversion is exact integer arithmetic with zero float rounding.
* Watch-only wallet is created with ``disable_private_keys=True`` and verified
  via ``getwalletinfo`` — ``treasuryd`` never lets Core hold private keys. All
  spend signing is done in ``signers.py`` using account keys from the AES-GCM
  keystore and merged through ``psbt.verify_psbt_policy`` + ``merge_signatures``.
* ``testmempoolaccept`` is consulted before reserving/broadcasting, and
  re-broadcasting an already-known identical transaction is treated as success
  only after confirming that exact txid exists in mempool or confirmed chain.
"""

from __future__ import annotations

import base64
import http.client
import json
import time
import urllib.parse
from decimal import Decimal
from pathlib import Path
from typing import Any

from . import coin
from .errors import TreasuryError

SAT_PER_BTC = Decimal(100_000_000)
CHAIN_SPECS = {
    "regtest": {"hrp": "bcrt", "rpc_chain": "regtest"},
    "signet": {"hrp": "tb", "rpc_chain": "signet"},
    "testnet": {"hrp": "tb", "rpc_chain": "test"},
    "main": {"hrp": "bc", "rpc_chain": "main"},
}


def btc_to_sats_exact(value: Any) -> int:
    if isinstance(value, bool):
        raise TreasuryError("chain_value_invalid", "boolean BTC value")
    try:
        d = value if isinstance(value, Decimal) else Decimal(str(value))
    except Exception as exc:
        raise TreasuryError("chain_value_invalid", "unparseable BTC decimal value") from exc
    sats_dec = d * SAT_PER_BTC
    if sats_dec != sats_dec.to_integral_value():
        raise TreasuryError("chain_value_invalid", f"non-satoshi-integral amount {d}")
    sats = int(sats_dec)
    if sats < 0:
        raise TreasuryError("chain_value_invalid", "negative BTC value")
    return sats


class ChainRPCError(Exception):
    def __init__(self, code: int, message: str):
        self.code = int(code)
        self.message = str(message)[:240]
        super().__init__(f"chain RPC error {self.code}: {self.message}")


class BitcoindChain:
    def __init__(
        self, *,
        rpc_url: str | None = None,
        rpc_host: str = "127.0.0.1",
        rpc_port: int | None = None,
        rpc_user: str | None = None,
        rpc_password: str | None = None,
        rpc_cookie_file: str | Path | None = None,
        network: str = "regtest",
        timeout: int = 30,
        watch_wallet: str = "treasury-watch",
    ):
        if network not in CHAIN_SPECS:
            raise TreasuryError("bad_network", f"unsupported network {network!r}", status=400)
        self.network = network
        self.hrp = CHAIN_SPECS[network]["hrp"]
        self.chain_rpc_name = CHAIN_SPECS[network]["rpc_chain"]
        if rpc_url:
            u = urllib.parse.urlsplit(rpc_url)
            if u.scheme != "http":
                raise TreasuryError("bad_rpc_url", "Bitcoin RPC URL must use http:// on loopback")
            host = (u.hostname or "").lower()
            if host not in ("127.0.0.1", "localhost", "::1"):
                raise TreasuryError("bad_rpc_url", "Bitcoin RPC URL host must be loopback")
            self.rpc_host = "127.0.0.1" if host != "::1" else "::1"
            self.rpc_port = int(u.port or (8332 if network == "main" else 18332))
        else:
            if rpc_host not in ("127.0.0.1", "localhost", "::1"):
                raise TreasuryError("bad_rpc_host", "Bitcoin RPC host must be loopback")
            self.rpc_host = "127.0.0.1" if rpc_host == "localhost" else rpc_host
            self.rpc_port = int(rpc_port or (8332 if network == "main" else 18332))
        self.rpc_user = rpc_user
        self.rpc_password = rpc_password
        self.rpc_cookie_file = str(rpc_cookie_file) if rpc_cookie_file else None
        self.timeout = int(timeout)
        self.watch_wallet = str(watch_wallet)
        self._wallet_ready = False
        self._known_desc: set[str] = set()
        self._chain_checked = False

    # ------------------------------------------------------------------
    # Low-level RPC transport

    def _auth_header(self) -> str:
        if self.rpc_user is not None and self.rpc_password is not None:
            user, pw = self.rpc_user, self.rpc_password
        elif self.rpc_cookie_file:
            try:
                raw = Path(self.rpc_cookie_file).read_text(encoding="utf-8").strip()
            except OSError as exc:
                raise TreasuryError("chain_rpc_cookie_unreadable",
                                    f"cannot read RPC cookie file ({exc.strerror})", status=503) from exc
            if ":" not in raw:
                raise TreasuryError("chain_rpc_cookie_invalid", "invalid RPC cookie format", status=503)
            user, pw = raw.split(":", 1)
        else:
            raise TreasuryError("chain_rpc_auth_missing",
                                "configure rpc_user/password or rpc_cookie_file", status=503)
        tok = base64.b64encode(f"{user}:{pw}".encode("utf-8")).decode("ascii")
        return "Basic " + tok

    def rpc(self, method: str, params: list[Any] | dict[str, Any] | None = None, *,
            wallet: str | None = None, timeout: int | None = None) -> Any:
        path = "/wallet/" + urllib.parse.quote(wallet, safe="") if wallet else "/"
        payload = json.dumps({
            "jsonrpc": "1.0", "id": "treasuryd", "method": method,
            "params": params if params is not None else [],
        }).encode("utf-8")
        hdrs = {
            "Authorization": self._auth_header(),
            "Content-Type": "application/json",
            "Connection": "close",
        }
        if ":" in self.rpc_host:
            # http.client expects bracketed IPv6 literal for connection target formatting
            conn = http.client.HTTPConnection(f"[{self.rpc_host}]", self.rpc_port, timeout=timeout or self.timeout)
        else:
            conn = http.client.HTTPConnection(self.rpc_host, self.rpc_port, timeout=timeout or self.timeout)
        try:
            try:
                conn.request("POST", path, payload, hdrs)
                resp = conn.getresponse()
                raw = resp.read()
            except (OSError, http.client.HTTPException) as exc:
                raise TreasuryError("chain_rpc_unreachable",
                                    f"bitcoind RPC unreachable: {type(exc).__name__}", status=503) from exc
            if resp.status == 401:
                raise TreasuryError("chain_rpc_unauthorized", "bitcoind RPC rejected credentials", status=503)
            try:
                body = json.loads(raw.decode("utf-8"), parse_float=Decimal)
            except Exception as exc:
                raise TreasuryError("chain_rpc_bad_json",
                                    f"non-JSON response from bitcoind (HTTP {resp.status})", status=503) from exc
            if not isinstance(body, dict):
                raise TreasuryError("chain_rpc_bad_json", "bitcoind RPC response is not an object", status=503)
            err = body.get("error")
            if err is not None:
                if isinstance(err, dict):
                    raise ChainRPCError(int(err.get("code", -1)), str(err.get("message", "")))
                raise ChainRPCError(-1, str(err))
            return body.get("result")
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # Chain and watch-only wallet lifecycle

    def assert_chain(self) -> dict:
        info = self.rpc("getblockchaininfo")
        if not isinstance(info, dict) or info.get("chain") != self.chain_rpc_name:
            got = info.get("chain") if isinstance(info, dict) else None
            raise TreasuryError("wrong_chain_network",
                                f"bitcoind reports chain {got!r}, treasury configured for {self.chain_rpc_name!r}",
                                status=503)
        self._chain_checked = True
        return info

    def block_height(self) -> int:
        return int(self.rpc("getblockcount"))

    def ensure_watch_wallet(self) -> None:
        if self._wallet_ready:
            return
        loaded = self.rpc("getrpcinfo").get("loaded_wallets", []) or []
        if self.watch_wallet not in loaded:
            try:
                self.rpc("createwallet", {
                    "wallet_name": self.watch_wallet,
                    "disable_private_keys": True,
                    "blank": True,
                    "passphrase": "",
                    "avoid_reuse": True,
                    "descriptors": True,
                    "load_on_startup": True,
                })
            except ChainRPCError as exc:
                if exc.code not in (-4, -18) and "already" not in exc.message.lower():
                    raise
                try:
                    self.rpc("loadwallet", [self.watch_wallet])
                except ChainRPCError as lex:
                    # -35 / -18 style already-loaded races are fine if wallet is now loaded
                    info = self.rpc("getrpcinfo").get("loaded_wallets", []) or []
                    if self.watch_wallet not in info and lex.code not in (-4, -18, -35):
                        raise
        wi = self.rpc("getwalletinfo", wallet=self.watch_wallet)
        if wi.get("private_keys_enabled") is not False or wi.get("descriptors") is not True:
            raise TreasuryError(
                "watch_wallet_not_safe",
                "watch-only wallet must have private_keys_enabled=False and descriptors=True",
                status=500)
        listed = self.rpc("listdescriptors", [False], wallet=self.watch_wallet)
        descs = listed.get("descriptors", []) if isinstance(listed, dict) else (listed or [])
        self._known_desc = {d["desc"] for d in descs if isinstance(d, dict) and d.get("desc")}
        self._wallet_ready = True

    def track_address(self, address: str, *, label: str = "",
                      scan_timestamp: int | None = None) -> dict:
        # Enforce network checksum before importing anything into Core.
        coin.address_to_scriptpubkey(address, self.hrp)
        self.ensure_watch_wallet()
        di = self.rpc("getdescriptorinfo", [f"addr({address})"])
        full_desc = di["descriptor"]
        if full_desc in self._known_desc:
            return {"address": address, "already_tracked": True, "descriptor": full_desc}
        if scan_timestamp is None:
            ts = 1 if self.network == "regtest" else max(1, int(time.time()) - 3600)
        else:
            ts = max(1, int(scan_timestamp))
        res = self.rpc("importdescriptors", [[{
            "desc": full_desc, "timestamp": ts,
            "label": str(label or "treasury")[:64], "active": False,
        }]], wallet=self.watch_wallet)
        item = res[0] if isinstance(res, list) and res else {}
        if not isinstance(item, dict) or not item.get("success"):
            err = item.get("error") or {} if isinstance(item, dict) else {}
            msg = str(err.get("message", "unknown import error"))
            if "already" not in msg.lower() and "duplicate" not in msg.lower():
                raise TreasuryError("watch_import_failed", f"importdescriptors failed: {msg}", status=502)
        self._known_desc.add(full_desc)
        return {"address": address, "already_tracked": False, "descriptor": full_desc}

    def sync_tracked_addresses(self, addresses_with_created_ms: dict[str, int]) -> int:
        count = 0
        for addr_s, created_ms in addresses_with_created_ms.items():
            scan_ts = None
            if self.network != "regtest" and created_ms:
                scan_ts = max(1, int(created_ms // 1000) - 120)
            self.track_address(addr_s, label="treasury", scan_timestamp=scan_ts)
            count += 1
        return count

    # ------------------------------------------------------------------
    # Chain queries used by TreasuryService

    def list_tracked_utxos(self, tracked_scripts_hex: set[str] | None = None, *,
                           include_unconfirmed: bool = True) -> tuple[list[dict], int]:
        self.assert_chain()
        self.ensure_watch_wallet()
        minconf = 0 if include_unconfirmed else 1
        raw = self.rpc("listunspent", [minconf, 99_999_999, [], True], wallet=self.watch_wallet)
        out: list[dict] = []
        for u in raw or []:
            spk = str(u.get("scriptPubKey", "")).lower()
            if tracked_scripts_hex is not None and spk not in tracked_scripts_hex:
                continue
            txid = str(u["txid"]).lower()
            vout = int(u["vout"])
            out.append({
                "outpoint": f"{txid}:{vout}",
                "txid": txid,
                "vout": vout,
                "value_sats": btc_to_sats_exact(u["amount"]),
                "script_pubkey_hex": spk,
                "address": u.get("address") or "",
                "confirmations": int(u.get("confirmations", 0)),
            })
        out.sort(key=lambda x: (x["txid"], x["vout"]))
        return out, self.block_height()

    def gettxout(self, txid: str, vout: int, include_mempool: bool = True) -> dict | None:
        r = self.rpc("gettxout", [txid.lower(), int(vout), bool(include_mempool)])
        if r is None:
            return None
        return {
            "value_sats": btc_to_sats_exact(r["value"]),
            "script_pubkey_hex": str(r["scriptPubKey"]["hex"]).lower(),
            "confirmations": int(r.get("confirmations", 0)),
        }

    def mempool_has(self, txid: str) -> bool:
        try:
            self.rpc("getmempoolentry", [txid.lower()])
            return True
        except ChainRPCError:
            return False

    def tx_in_known_wallet(self, txid: str) -> bool:
        try:
            self.rpc("gettransaction", [txid.lower()], wallet=self.watch_wallet)
            return True
        except ChainRPCError:
            return False

    def tx_confirmations(self, txid: str) -> int | None:
        txid = txid.lower()
        try:
            r = self.rpc("gettransaction", [txid], wallet=self.watch_wallet)
            conf = int(r.get("confirmations", 0))
            if conf < 0:
                raise TreasuryError("tx_conflicted",
                                    f"transaction {txid} reports negative confirmations ({conf})",
                                    status=409)
            return conf
        except ChainRPCError as exc:
            if exc.code == -5:
                if self.mempool_has(txid):
                    return 0
                return None
            raise

    def test_mempool_accept(self, tx_hex: str) -> dict:
        res = self.rpc("testmempoolaccept", [[tx_hex]])
        item = res[0] if isinstance(res, list) and res else {}
        allowed = bool(item.get("allowed"))
        reason = str(item.get("reject-reason", "") or "")
        details = str(item.get("reject-details", "") or "")
        if not allowed and reason == "txn-already-known":
            txid = coin.parse_tx(bytes.fromhex(tx_hex)).txid_hex()
            if self.mempool_has(txid):
                return {"allowed": True, "already_in_mempool": True, "reject_reason": None}
        return {"allowed": allowed, "already_in_mempool": False,
                "reject_reason": reason or None, "reject_details": details or None}

    def broadcast_tx(self, tx_hex: str, expected_txid: str | None = None) -> str:
        parsed = coin.parse_tx(bytes.fromhex(tx_hex))
        local_txid = parsed.txid_hex()
        if expected_txid and local_txid != expected_txid.lower():
            raise TreasuryError("txid_mismatch", "broadcast tx hex does not match expected txid", status=500)
        try:
            ret = self.rpc("sendrawtransaction", [tx_hex])
            ret_s = str(ret).lower()
            if ret_s != local_txid:
                raise TreasuryError("txid_mismatch",
                                    f"bitcoind returned txid {ret_s} != local {local_txid}", status=500)
            return local_txid
        except ChainRPCError as exc:
            msg = exc.message.lower()
            benign = (exc.code == -27 or "already in mempool" in msg
                      or "already known" in msg or "txn-already-known" in msg
                      or "already in block chain" in msg)
            if benign and (self.mempool_has(local_txid) or self.tx_in_known_wallet(local_txid)):
                return local_txid
            raise TreasuryError("broadcast_rejected",
                                f"sendrawtransaction rejected ({exc.code}): {exc.message[:140]}",
                                status=502) from exc

    # ------------------------------------------------------------------
    # Out-of-band hardware-wallet PSBT top-up broadcast (admin initiated)

    def broadcast_signed_topup_psbt(self, signed_psbt_b64: str,
                                    expected_dest_scripts_hex: set[str],
                                    max_fee_sats: int, min_pool_sats: int = 1) -> dict:
        """Verify a hardware-wallet signed PSBT top-up into pool, then broadcast.

        A human hardware wallet funding the reserve keeps its own change output
        back to the human wallet — non-pool outputs are therefore permitted, BUT:
          1. every input's prevout value & script are cross-checked live against
             bitcoind ``gettxout`` (no caller-supplied witness_utxo spoofing),
          2. pool-bound outputs must total at least ``min_pool_sats`` sats,
          3. total fee ``inputs - outputs`` must be non-negative and within
             ``max_fee_sats``,
          4. signatures are extracted via ``psbt.merge_signatures`` into a clean
             template PSBT containing ONLY prevout data (attacker-supplied
             ``final_scriptwitness`` or extra non-signature fields are dropped),
          5. finalized non-witness bytes must equal unsigned tx, and mempool
             ``testmempoolaccept`` must accept the transaction.

        Only outputs actually paying tracked pool scripts are credited by the
        subsequent chain UTXO sync (external change never enters the ledger).
        """
        from . import psbt as psbt_mod
        from .signers import extract_signature_candidate_maps
        p = psbt_mod.psbt_from_base64(signed_psbt_b64)
        tx = psbt_mod.get_unsigned_tx(p)
        clean_maps: list[dict[bytes, bytes]] = []
        total_in = 0
        for i, tin in enumerate(tx.vin):
            txid = tin.prev_txid_le[::-1].hex()
            po, _ = psbt_mod.psbt_prevout(p, i)
            live = self.gettxout(txid, tin.vout, include_mempool=True)
            if (live is None or live["value_sats"] != po.value_sats
                    or live["script_pubkey_hex"] != po.script_pubkey.hex()):
                raise TreasuryError("topup_prevout_mismatch",
                                    f"input {i} prevout value/script does not match live chain UTXO", status=400)
            clean_maps.append({psbt_mod.K_WITNESS_UTXO: coin.ser_txout(po)})
            total_in += po.value_sats

        clean_template = psbt_mod.psbt_from_unsigned_tx(tx, clean_maps)
        out_sum = sum(o.value_sats for o in tx.vout)
        pool_received = sum(o.value_sats for o in tx.vout
                            if o.script_pubkey.hex() in expected_dest_scripts_hex)
        if pool_received < max(1, int(min_pool_sats)):
            raise TreasuryError("topup_unexpected_output",
                                f"signed top-up PSBT pays {pool_received} sats to pool, "
                                f"below required {min_pool_sats}", status=400)
        fee = total_in - out_sum
        if out_sum <= 0 or fee < 0 or fee > max_fee_sats:
            raise TreasuryError("topup_fee_policy_failed",
                                f"topup fee {fee} invalid or exceeds {max_fee_sats}", status=400)
        try:
            cand_maps = extract_signature_candidate_maps(p)
            candidate_only_sigs = psbt_mod.psbt_from_unsigned_tx(tx, cand_maps)
            merged = psbt_mod.merge_signatures(clean_template, [candidate_only_sigs])
            fin = psbt_mod.finalize_psbt(merged)
        except ValueError as exc:
            raise TreasuryError("topup_signature_invalid",
                                f"topup PSBT signature verification failed: {str(exc)[:120]}", status=400) from exc
        if fin.serialize(include_witness=False) != tx.serialize(include_witness=False):
            raise TreasuryError("topup_tx_mutated", "finalized tx differs from unsigned tx", status=400)
        tx_hex = fin.serialize(include_witness=True).hex()
        acc = self.test_mempool_accept(tx_hex)
        if not acc["allowed"]:
            raise TreasuryError("topup_mempool_rejected",
                                f"topup rejected by mempool policy: {acc['reject_reason']}", status=400)
        txid = self.broadcast_tx(tx_hex, fin.txid_hex())
        return {"txid": txid, "fee_sats": fee, "pool_received_sats": pool_received,
                "tx_total_output_sats": out_sum}
