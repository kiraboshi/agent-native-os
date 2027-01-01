"""Chain adapter seam and confirmed custom-currency UTXO adapter.

This module makes the chain seam documented in ``docs/treasury-bank.md`` §10 an
actual runtime-checkable ``typing.Protocol`` (same Protocol style as
``PoolSigner`` in ``signers.py``, with ``@runtime_checkable`` added so runtime
``isinstance`` checks work), and implements ``CustomChainAdapter`` for the user's
confirmed currency profile:

1. Units & model: UTXO ledger, 8-decimal integer base units (``*_sats`` wire and
   ledger fields carry integer base units; 1 whole coin = 100,000,000 units).
   No custom ticker/unit name was specified, so ``unit_label`` defaults to
   ``"sats"`` and is exposed only as display metadata in ``/v1/health.currency``
   (never read by ``Ledger`` or ``dsh-treasury`` render strings).
2. Curve & address: secp256k1 BIP-340 Schnorr keys with Bech32m Taproot account and
   vault addresses (BIP-86 P2TR; HRP from node network, ``bcrt`` on regtest).
   External ``to_address`` payouts also accept network-matching Bech32 v0 and
   Bech32m v1+ scripts through ``address_to_script``.
3. Script / timelock: user-confirmed profile is Bitcoin Script + CSV/CLTV.
   ``bitcoind`` enforces native consensus for both CSV and CLTV scripts, while the
   helpers in this module build/plan/sign **CSV-only** clawback vaults (no CLTV
   builder or planner is implemented here).
4. Fees, mempool & deposit credit rule: fee rate in base units per virtual byte +
   mempool acceptance (``testmempoolaccept`` before reserving/broadcasting);
   inbound ledger deposit credits require ``confirmations >= 1`` (enforced by
   ``Ledger``; 1 confirmation is a credit threshold, not PoW finality).
5. Reference node: Bitcoin Core 31.1 ``bitcoind`` on loopback regtest, native
   ``getblockchaininfo().chain == "regtest"`` and native Bech32m HRP ``bcrt``.

No currency rules beyond these five confirmed answers are invented. Combinations
outside this profile (account model, 18 decimals, Ed25519, non-1 credit depth,
etc.) fail closed with ``unsupported_currency_spec`` rather than being silently
coerced into Bitcoin parameters.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from typing import TYPE_CHECKING, Any, Protocol, runtime_checkable

from . import coin
from .chain import CHAIN_SPECS, BitcoindChain
from .errors import TreasuryError
from .util import MAX_SATS, OUTPOINT_RE

if TYPE_CHECKING:  # pragma: no cover - typing only, avoids runtime import cycle
    from .keystore import KeyStore

SUPPORTED_LEDGER_MODEL = "utxo"
SUPPORTED_BASE_DECIMALS = 8
SUPPORTED_SIGNATURE_SCHEME = "bip340-schnorr-secp256k1"
SUPPORTED_ADDRESS_FORMAT = "bech32m"
SUPPORTED_SCRIPT_MODEL = "bitcoin-script-csv-cltv"
SUPPORTED_FEE_MODEL = "base-units-per-vbyte"
SUPPORTED_MEMPOOL_MODEL = "mempool"
SUPPORTED_CREDIT_CONFIRMATIONS = 1

_SAFE_LABEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")
_HEX64_RE = re.compile(r"^[0-9a-fA-F]{64}$")


def _bad_spec(msg: str) -> TreasuryError:
    return TreasuryError("unsupported_currency_spec", msg, status=400)


def _bad_chain_value(msg: str) -> TreasuryError:
    return TreasuryError("chain_value_invalid", msg, status=400)


def _fmt(v: Any) -> str:
    """Bounded repr that never raises on huge ints (CPython 4300-digit limit)."""
    try:
        s = repr(v)
    except Exception:
        return f"<{type(v).__name__}>"
    return s if len(s) <= 80 else s[:80] + "..."


@dataclass(frozen=True)
class CurrencySpec:
    """Explicit, validated specification of the confirmed custom currency profile.

    Field names intentionally mirror ``AssetId`` in the crypto research document
    (``unit_label``/ticker is display-only; never branch consensus on it) and
    treasury-bank's ``docs/treasury-bank.md`` §10 questions.
    """

    base_decimals: int = SUPPORTED_BASE_DECIMALS
    ledger_model: str = SUPPORTED_LEDGER_MODEL
    signature_scheme: str = SUPPORTED_SIGNATURE_SCHEME
    address_format: str = SUPPORTED_ADDRESS_FORMAT
    script_model: str = SUPPORTED_SCRIPT_MODEL
    fee_model: str = SUPPORTED_FEE_MODEL
    mempool_model: str = SUPPORTED_MEMPOOL_MODEL
    credit_confirmations: int = SUPPORTED_CREDIT_CONFIRMATIONS
    network: str = "regtest"
    chain_rpc_name: str = "regtest"
    hrp: str = "bcrt"
    unit_label: str = "sats"
    reference_node: str = "bitcoind-31.1"

    def __post_init__(self) -> None:
        if type(self.base_decimals) is not int or self.base_decimals != SUPPORTED_BASE_DECIMALS:
            raise _bad_spec(
                f"bitcoind-backed adapter requires base_decimals={SUPPORTED_BASE_DECIMALS}, "
                f"got {_fmt(self.base_decimals)}; refusing to round or rescale units")
        if not (isinstance(self.ledger_model, str) and self.ledger_model == SUPPORTED_LEDGER_MODEL):
            raise _bad_spec(f"ledger_model must be {SUPPORTED_LEDGER_MODEL!r} (UTXO), got {_fmt(self.ledger_model)}")
        if not (isinstance(self.signature_scheme, str) and self.signature_scheme == SUPPORTED_SIGNATURE_SCHEME):
            raise _bad_spec(f"signature_scheme must be {SUPPORTED_SIGNATURE_SCHEME!r}, got {_fmt(self.signature_scheme)}")
        if not (isinstance(self.address_format, str) and self.address_format == SUPPORTED_ADDRESS_FORMAT):
            raise _bad_spec(f"address_format must be {SUPPORTED_ADDRESS_FORMAT!r}, got {_fmt(self.address_format)}")
        if not (isinstance(self.script_model, str) and self.script_model == SUPPORTED_SCRIPT_MODEL):
            raise _bad_spec(f"script_model must be {SUPPORTED_SCRIPT_MODEL!r}, got {_fmt(self.script_model)}")
        if not (isinstance(self.fee_model, str) and self.fee_model == SUPPORTED_FEE_MODEL):
            raise _bad_spec(f"fee_model must be {SUPPORTED_FEE_MODEL!r}, got {_fmt(self.fee_model)}")
        if not (isinstance(self.mempool_model, str) and self.mempool_model == SUPPORTED_MEMPOOL_MODEL):
            raise _bad_spec(f"mempool_model must be {SUPPORTED_MEMPOOL_MODEL!r}, got {_fmt(self.mempool_model)}")
        if type(self.credit_confirmations) is not int or self.credit_confirmations != SUPPORTED_CREDIT_CONFIRMATIONS:
            raise _bad_spec(
                f"credit_confirmations must be {SUPPORTED_CREDIT_CONFIRMATIONS} "
                "(Ledger credits deposits at confirmations >= 1), "
                f"got {_fmt(self.credit_confirmations)}")
        if not isinstance(self.network, str) or self.network not in CHAIN_SPECS:
            raise _bad_spec(f"unsupported network {_fmt(self.network)} (expected one of {sorted(CHAIN_SPECS)})")
        expected = CHAIN_SPECS[self.network]
        if (not isinstance(self.chain_rpc_name, str) or not isinstance(self.hrp, str)
                or self.chain_rpc_name != expected["rpc_chain"] or self.hrp != expected["hrp"]):
            raise TreasuryError(
                "currency_spec_network_mismatch",
                f"network {self.network!r} requires chain_rpc_name={expected['rpc_chain']!r} "
                f"and hrp={expected['hrp']!r}; got chain_rpc_name={_fmt(self.chain_rpc_name)}, "
                f"hrp={_fmt(self.hrp)}",
                status=400)
        if not isinstance(self.unit_label, str) or not _SAFE_LABEL_RE.match(self.unit_label):
            raise _bad_spec(f"unit_label must match {_SAFE_LABEL_RE.pattern}, got {_fmt(self.unit_label)}")
        if not isinstance(self.reference_node, str) or not _SAFE_LABEL_RE.match(self.reference_node):
            raise _bad_spec("reference_node must be a short safe label (1-32 chars)")

    def to_dict(self) -> dict[str, Any]:
        return {
            "base_decimals": self.base_decimals,
            "ledger_model": self.ledger_model,
            "signature_scheme": self.signature_scheme,
            "address_format": self.address_format,
            "script_model": self.script_model,
            "fee_model": self.fee_model,
            "mempool_model": self.mempool_model,
            "credit_confirmations": self.credit_confirmations,
            "network": self.network,
            "chain_rpc_name": self.chain_rpc_name,
            "hrp": self.hrp,
            "unit_label": self.unit_label,
            "reference_node": self.reference_node,
        }


@runtime_checkable
class ChainAdapter(Protocol):
    """Runtime-checkable protocol for the treasury chain seam.

    Implemented by both ``BitcoindChain`` (default Bitcoin) and
    ``CustomChainAdapter``. ``TreasuryService`` and ``TreasuryHTTPServer`` only
    depend on this surface.

    Error semantics relied on by ``TreasuryService._broadcast_and_settle_unlocked``:
    * ``broadcast_tx`` raises ``ChainRPCError`` or ``TreasuryError`` with code
      ``chain_rpc_unreachable`` / ``chain_rpc_bad_json`` for *uncertain* transport
      outcomes (never abort prepared payout locks).
    * Other ``TreasuryError`` codes (e.g. ``broadcast_rejected``) are *definitive*
      rejections and trigger lock abort only when ``mempool_has`` and
      ``tx_in_known_wallet`` are both false.
    * ``tx_confirmations`` returns ``None`` for unknown/absent txid, ``0`` for
      mempool-unconfirmed, and integer ``>= 1`` for confirmed. It must never
      return ``0`` for an unknown txid (recovery treats non-``None`` as settled).
    * ``list_tracked_utxos`` returns the COMPLETE current UTXO snapshot for the
      tracked scripts as ``(utxos, tip_height)`` because ``Ledger`` rebuilds
      ``pool_utxos`` from it.

    Pre-existing ``BitcoindChain`` nuances preserved by composition (identical on
    default Bitcoin):
    * ``chain_rpc_unauthorized`` / cookie errors are ``TreasuryError`` codes not in
      ``service.py``'s uncertain tuple, so they take the definitive branch — but
      lock abort is still guarded by live ``mempool_has`` and
      ``tx_in_known_wallet`` checks (never aborting an in-mempool tx when checks
      succeed). They are raised in ``_auth_header`` before any bytes are sent.
    * Non-broadcast methods may propagate ``ChainRPCError`` from backend RPC
      error replies (``service.py`` catches ``Exception`` in ``_payout_response``
      and in background recovery; interactive recovery lets it surface via
      ``server.py`` — identical on default Bitcoin).
    """

    hrp: str
    network: str
    chain_rpc_name: str

    def assert_chain(self) -> dict: ...
    def block_height(self) -> int: ...
    def ensure_watch_wallet(self) -> None: ...
    def track_address(self, address: str, *, label: str = "",
                      scan_timestamp: int | None = None) -> dict: ...
    def sync_tracked_addresses(self, addresses_with_created_ms: dict[str, int]) -> int: ...
    def list_tracked_utxos(self, tracked_scripts_hex: set[str] | None = None, *,
                           include_unconfirmed: bool = True) -> tuple[list[dict], int]: ...
    def gettxout(self, txid: str, vout: int, include_mempool: bool = True) -> dict | None: ...
    def mempool_has(self, txid: str) -> bool: ...
    def tx_in_known_wallet(self, txid: str) -> bool: ...
    def tx_confirmations(self, txid: str) -> int | None: ...
    def test_mempool_accept(self, tx_hex: str) -> dict: ...
    def broadcast_tx(self, tx_hex: str, expected_txid: str | None = None) -> str: ...
    def broadcast_signed_topup_psbt(self, signed_psbt_b64: str,
                                    expected_dest_scripts_hex: set[str],
                                    max_fee_sats: int, min_pool_sats: int = 1) -> dict: ...


@dataclass(frozen=True)
class CsvVaultPlan:
    """Unsigned BIP-341 CSV clawback script-path spend + verified sighash.

    ``sighash_digest`` is computed by the adapter itself from a chain-verified
    UTXO prevout, vault leaf, destination script, value and sequence — callers
    never supply an arbitrary digest to a signer.
    """

    vault: coin.VaultInfo
    outpoint: str
    prevout: coin.TxOut
    tx: coin.Tx
    destination_script_hex: str
    pubkey_xonly: bytes
    lock_blocks: int
    sequence: int
    fee_sats: int
    sighash_digest: bytes
    vsize: int


def _require_strict_int(v: Any, name: str, minimum: int, maximum: int, *,
                        code: str = "bad_request") -> int:
    if type(v) is not int or not (minimum <= v <= maximum):
        raise TreasuryError(code, f"{name} must be integer in [{minimum}, {maximum}], got {_fmt(v)}",
                            status=400)
    return v


def _require_txid(txid: Any) -> str:
    if not isinstance(txid, str) or not _HEX64_RE.match(txid):
        raise TreasuryError("bad_txid", "txid must be 64 hex characters", status=400)
    return txid.lower()


def _require_hex_bytes(value: Any, label: str, expected_len: int | None = None, *,
                       code: str = "bad_request", min_len: int = 0,
                       max_len: int = 2_000_000) -> bytes:
    if not isinstance(value, str):
        raise TreasuryError(code, f"{label} must be a hex string", status=400)
    if len(value) > max_len or len(value) % 2 != 0:
        raise TreasuryError(code, f"{label} has invalid hex length", status=400)
    try:
        b = bytes.fromhex(value)
    except ValueError as exc:
        raise TreasuryError(code, f"{label} is not valid hex", status=400) from exc
    if expected_len is not None and len(b) != expected_len:
        raise TreasuryError(code, f"{label} must be {expected_len} bytes", status=400)
    if len(b) < min_len:
        raise TreasuryError(code, f"{label} must not be empty", status=400)
    return b


def _require_pubkey_xonly(value: bytes | str) -> bytes:
    if isinstance(value, bytes):
        x32 = value
    else:
        x32 = _require_hex_bytes(value, "clawback_pubkey_xonly", 32, code="bad_pubkey")
    if len(x32) != 32:
        raise TreasuryError("bad_pubkey", "pubkey x-only must be 32 bytes", status=400)
    try:
        coin.lift_x_even(x32)
    except ValueError as exc:
        raise TreasuryError("bad_pubkey", f"not a valid secp256k1 x-only point: {exc}", status=400) from exc
    return x32


class CustomChainAdapter:
    """Concrete ``ChainAdapter`` for the confirmed custom currency profile.

    Uses composition over ``BitcoindChain`` for loopback JSON-RPC, watch-only
    wallet isolation (``disable_private_keys=True``) and PSBT top-up verification,
    and adds:
    * explicit ``CurrencySpec`` validation and cross-checks against backend
      network/HRP/chain identity before any operation;
    * exact ``Decimal`` conversion with ``10 ** base_decimals`` (never float) and
      canonical integer-to-decimal formatting for node RPC calls;
    * strict validation of UTXO/outpoint/value/confirmation shapes and hex
      encodings so malformed node data fails closed before ``Ledger`` ingestion;
    * typed ``TreasuryError`` address errors (instead of leaking ``ValueError``);
    * Bitcoin Script CSV clawback vault construction and BIP-341 script-path
      spend planning/signing verification (CSV only; raw CLTV scripts are left to
      external builders and node consensus).
    """

    def __init__(
        self, *,
        spec: CurrencySpec | None = None,
        backend: BitcoindChain | None = None,
        rpc_url: str | None = None,
        rpc_host: str = "127.0.0.1",
        rpc_port: int | None = None,
        rpc_user: str | None = None,
        rpc_password: str | None = None,
        rpc_cookie_file: str | None = None,
        timeout: int = 30,
        watch_wallet: str = "treasury-watch",
    ):
        sp = spec if spec is not None else CurrencySpec()
        if not isinstance(sp, CurrencySpec):
            raise _bad_spec("spec must be a CurrencySpec instance")
        self.spec = sp
        if backend is None:
            backend = BitcoindChain(
                rpc_url=rpc_url, rpc_host=rpc_host, rpc_port=rpc_port,
                rpc_user=rpc_user, rpc_password=rpc_password,
                rpc_cookie_file=rpc_cookie_file, network=sp.network,
                timeout=timeout, watch_wallet=watch_wallet)
        if (backend.network != sp.network or backend.hrp != sp.hrp
                or backend.chain_rpc_name != sp.chain_rpc_name):
            raise TreasuryError(
                "currency_spec_network_mismatch",
                f"backend ({backend.network}, {backend.hrp}, {backend.chain_rpc_name}) does not match "
                f"CurrencySpec ({sp.network}, {sp.hrp}, {sp.chain_rpc_name})",
                status=400)
        self.backend = backend
        self.hrp = sp.hrp
        self.network = sp.network
        self.chain_rpc_name = sp.chain_rpc_name

    # ------------------------------------------------------------------
    # Metadata and exact unit helpers

    def currency_metadata(self) -> dict[str, Any]:
        return {
            "spec": self.spec.to_dict(),
            "unit_label": self.spec.unit_label,
            "base_decimals": self.spec.base_decimals,
            "credit_confirmations": self.spec.credit_confirmations,
            "decimals": self.spec.base_decimals,
            "curve": "secp256k1",
        }

    def to_base_units(self, value: Any) -> int:
        """Convert a ``bitcoind`` RPC BTC-denominated decimal amount to base units (exact).

        Context-free: never uses ``Decimal`` arithmetic under ambient thread-local
        precision (no rounding, overflow, underflow or context corruption), never
        accepts floats, and runs in bounded O(1) work regardless of exponent size.
        """
        if isinstance(value, bool) or isinstance(value, float):
            raise _bad_chain_value("amount must be Decimal/int or decimal string, never bool or float")
        if isinstance(value, Decimal):
            d = value
        elif isinstance(value, int):
            d = Decimal(value)
        elif isinstance(value, str):
            if not value or len(value) > 64:
                raise _bad_chain_value("decimal amount string must be 1..64 characters")
            try:
                d = Decimal(value)
            except InvalidOperation as exc:
                raise _bad_chain_value("unparseable decimal amount string") from exc
        else:
            raise _bad_chain_value(f"unsupported amount type {type(value).__name__}")
        if not d.is_finite():
            raise _bad_chain_value("non-finite amount")
        if d.is_zero():
            return 0
        if d.is_signed():
            raise _bad_chain_value("negative amount")
        t = d.as_tuple()
        shift = int(t.exponent) + self.spec.base_decimals
        raw_digits = "".join(str(ch) for ch in t.digits).lstrip("0")
        stripped = raw_digits.rstrip("0")
        shift += len(raw_digits) - len(stripped)
        if shift < 0:
            raise _bad_chain_value(
                "amount has finer precision than base_decimals decimal places")
        # Guard digit+exponent length BEFORE computing 10**shift or int(stripped):
        # any number with >= 17 digits exceeds MAX_SATS (2_100_000_000_000_000, 16 digits).
        if len(stripped) + shift > 16:
            raise _bad_chain_value("amount exceeds maximum integer base units")
        n = int(stripped) * (10 ** shift)
        if n > MAX_SATS:
            raise _bad_chain_value("amount exceeds maximum integer base units")
        return n

    def from_base_units(self, amount: int) -> str:
        """Format integer base units as an exact 8-decimal ``bitcoind`` RPC string."""
        _require_strict_int(amount, "amount", 0, MAX_SATS)
        scale = 10 ** self.spec.base_decimals
        return f"{amount // scale}.{amount % scale:0{self.spec.base_decimals}d}"

    # ------------------------------------------------------------------
    # Address and script helpers

    def address_to_script(self, address: str) -> bytes:
        if not isinstance(address, str) or not address:
            raise TreasuryError("bad_address", "address must be a non-empty string", status=400)
        try:
            return coin.address_to_scriptpubkey(address, expected_hrp=self.hrp)
        except ValueError as exc:
            msg = str(exc)
            if "wrong_network_address" in msg:
                raise TreasuryError("wrong_network_address",
                                    f"address network prefix does not match {self.hrp}", status=400) from exc
            raise TreasuryError("bad_address", f"invalid {self.hrp} address: {msg[:120]}", status=400) from exc

    def script_to_address(self, script_pubkey_hex: str) -> str | None:
        sp = _require_hex_bytes(script_pubkey_hex, "script_pubkey_hex")
        return coin.p2wscript_to_address(sp, self.hrp)

    def account_address_from_pubkey(self, pubkey_xonly: bytes | str) -> str:
        """Derive BIP-86 P2TR Bech32m account address for an internal x-only key."""
        x32 = _require_pubkey_xonly(pubkey_xonly)
        return coin.p2tr_address_for_internal_key(x32, self.hrp)

    # ------------------------------------------------------------------
    # Chain lifecycle and queries (ChainAdapter protocol)

    def assert_chain(self) -> dict:
        info = self.backend.assert_chain()
        if not isinstance(info, dict) or info.get("chain") != self.spec.chain_rpc_name:
            raise TreasuryError(
                "wrong_chain_network",
                f"node reported chain {info.get('chain') if isinstance(info, dict) else None!r}, "
                f"expected {self.spec.chain_rpc_name!r}", status=503)
        return info

    def block_height(self) -> int:
        return int(self.backend.block_height())

    def ensure_watch_wallet(self) -> None:
        self.backend.ensure_watch_wallet()

    def track_address(self, address: str, *, label: str = "",
                      scan_timestamp: int | None = None) -> dict:
        self.address_to_script(address)
        if scan_timestamp is not None:
            _require_strict_int(scan_timestamp, "scan_timestamp", 0, 2**63 - 1)
        return self.backend.track_address(address, label=label, scan_timestamp=scan_timestamp)

    def sync_tracked_addresses(self, addresses_with_created_ms: dict[str, int]) -> int:
        if not isinstance(addresses_with_created_ms, dict):
            raise TreasuryError("bad_request", "addresses_with_created_ms must be an object", status=400)
        for k, v in addresses_with_created_ms.items():
            self.address_to_script(k)
            _require_strict_int(v, "created_at_ms", 0, 2**63 - 1)
        return int(self.backend.sync_tracked_addresses(addresses_with_created_ms))

    def list_tracked_utxos(self, tracked_scripts_hex: set[str] | None = None, *,
                           include_unconfirmed: bool = True) -> tuple[list[dict], int]:
        if type(include_unconfirmed) is not bool:
            raise TreasuryError("bad_request", "include_unconfirmed must be a boolean", status=400)
        norm_scripts: set[str] | None = None
        if tracked_scripts_hex is not None:
            if not isinstance(tracked_scripts_hex, (set, frozenset)):
                raise TreasuryError("bad_request", "tracked_scripts_hex must be a set of hex strings", status=400)
            norm_scripts = set()
            for s in tracked_scripts_hex:
                if not isinstance(s, str):
                    raise TreasuryError("bad_request", "script pubkey hex must be a string", status=400)
                norm_scripts.add(_require_hex_bytes(s, "script_pubkey_hex", min_len=1).hex())
        res = self.backend.list_tracked_utxos(
            norm_scripts, include_unconfirmed=include_unconfirmed)
        if not isinstance(res, tuple) or len(res) != 2:
            raise _bad_chain_value("node list_tracked_utxos returned invalid (utxos, tip) tuple")
        utxos, tip_i = res
        if type(tip_i) is not int or tip_i < 0 or not isinstance(utxos, list):
            raise _bad_chain_value("node list_tracked_utxos returned invalid (utxos, tip) values")
        out: list[dict] = []
        for u in utxos:
            if not isinstance(u, dict):
                raise _bad_chain_value("node UTXO entry is not an object")
            op = u.get("outpoint")
            if not isinstance(op, str) or not OUTPOINT_RE.match(op):
                raise _bad_chain_value(f"invalid outpoint {_fmt(op)}")
            txid_part, vout_part = op.split(":", 1)
            if "txid" in u and (not isinstance(u["txid"], str) or u["txid"].lower() != txid_part):
                raise _bad_chain_value("outpoint txid disagrees with txid field")
            if "vout" in u and (type(u["vout"]) is not int or u["vout"] != int(vout_part)):
                raise _bad_chain_value("outpoint vout disagrees with vout field")
            val = u.get("value_sats")
            if type(val) is not int or not (1 <= val <= MAX_SATS):
                raise _bad_chain_value(f"UTXO value_sats must be positive integer base units, got {_fmt(val)}")
            spk = u.get("script_pubkey_hex")
            if not isinstance(spk, str) or not spk or spk != spk.lower():
                raise _bad_chain_value("script_pubkey_hex must be lowercase non-empty hex")
            try:
                _require_hex_bytes(spk, "script_pubkey_hex")
            except TreasuryError as exc:
                raise _bad_chain_value("script_pubkey_hex is not valid hex") from exc
            conf = u.get("confirmations")
            if type(conf) is not int or conf < 0:
                raise _bad_chain_value(f"UTXO confirmations must be integer >= 0, got {_fmt(conf)}")
            out.append(u)
        return out, tip_i

    def gettxout(self, txid: str, vout: int, include_mempool: bool = True) -> dict | None:
        txid_s = _require_txid(txid)
        vout_i = _require_strict_int(vout, "vout", 0, 0xFFFFFFFF)
        if type(include_mempool) is not bool:
            raise TreasuryError("bad_request", "include_mempool must be a boolean", status=400)
        r = self.backend.gettxout(txid_s, vout_i, include_mempool)
        if r is None:
            return None
        val = r.get("value_sats") if isinstance(r, dict) else None
        spk = r.get("script_pubkey_hex") if isinstance(r, dict) else None
        if (type(val) is not int or val < 0 or val > MAX_SATS
                or not isinstance(spk, str) or not spk or spk != spk.lower()):
            raise _bad_chain_value("gettxout returned malformed value or script")
        try:
            _require_hex_bytes(spk, "script_pubkey_hex")
        except TreasuryError as exc:
            raise _bad_chain_value("gettxout script_pubkey_hex is not valid hex") from exc
        conf = r.get("confirmations", 0)
        if type(conf) is not int or conf < 0:
            raise _bad_chain_value("gettxout confirmations must be integer >= 0")
        return r

    def mempool_has(self, txid: str) -> bool:
        return bool(self.backend.mempool_has(_require_txid(txid)))

    def tx_in_known_wallet(self, txid: str) -> bool:
        return bool(self.backend.tx_in_known_wallet(_require_txid(txid)))

    def tx_confirmations(self, txid: str) -> int | None:
        conf = self.backend.tx_confirmations(_require_txid(txid))
        if conf is None:
            return None
        if type(conf) is not int or conf < 0:
            raise _bad_chain_value(f"tx_confirmations returned invalid value {_fmt(conf)}")
        return conf

    def test_mempool_accept(self, tx_hex: str) -> dict:
        raw = _require_hex_bytes(tx_hex, "tx_hex", code="bad_tx_hex", min_len=1)
        try:
            coin.parse_tx(raw)
        except ValueError as exc:
            raise TreasuryError("bad_tx_hex", f"tx_hex does not decode to a transaction: {str(exc)[:120]}",
                                status=400) from exc
        res = self.backend.test_mempool_accept(raw.hex())
        if not isinstance(res, dict) or type(res.get("allowed")) is not bool:
            raise _bad_chain_value("test_mempool_accept returned malformed result")
        return res

    def broadcast_tx(self, tx_hex: str, expected_txid: str | None = None) -> str:
        raw = _require_hex_bytes(tx_hex, "tx_hex", code="bad_tx_hex", min_len=1)
        try:
            tx = coin.parse_tx(raw)
        except ValueError as exc:
            raise TreasuryError("bad_tx_hex", f"tx_hex does not decode to a transaction: {str(exc)[:120]}",
                                status=400) from exc
        et = _require_txid(expected_txid) if expected_txid is not None else None
        local_txid = tx.txid_hex()
        if et is not None and local_txid != et:
            raise TreasuryError("txid_mismatch", "tx hex does not match expected txid", status=500)
        ret = self.backend.broadcast_tx(raw.hex(), local_txid)
        if not isinstance(ret, str) or ret.lower() != local_txid:
            raise TreasuryError("txid_mismatch",
                                "backend returned a different txid than broadcast bytes", status=500)
        return local_txid

    def broadcast_signed_topup_psbt(self, signed_psbt_b64: str,
                                    expected_dest_scripts_hex: set[str],
                                    max_fee_sats: int, min_pool_sats: int = 1) -> dict:
        _require_strict_int(max_fee_sats, "max_fee_sats", 0, MAX_SATS)
        _require_strict_int(min_pool_sats, "min_pool_sats", 1, MAX_SATS)
        if not isinstance(expected_dest_scripts_hex, (set, frozenset)) or not expected_dest_scripts_hex:
            raise TreasuryError("bad_request", "expected_dest_scripts_hex must be a non-empty set", status=400)
        scripts = {_require_hex_bytes(s, "dest_script").hex() for s in expected_dest_scripts_hex}
        return self.backend.broadcast_signed_topup_psbt(
            signed_psbt_b64, scripts, max_fee_sats, min_pool_sats)

    # ------------------------------------------------------------------
    # CSV relative-timelock clawback vaults (Bitcoin Script script-path spends; no OP_CLTV builder)

    def csv_vault(self, clawback_pubkey_xonly: bytes | str, lock_blocks: int) -> coin.VaultInfo:
        x32 = _require_pubkey_xonly(clawback_pubkey_xonly)
        _require_strict_int(lock_blocks, "lock_blocks", 1, 65535)
        return coin.csv_vault_info(x32, lock_blocks, hrp=self.hrp)

    def csv_vault_address(self, clawback_pubkey_xonly: bytes | str, lock_blocks: int) -> str:
        return self.csv_vault(clawback_pubkey_xonly, lock_blocks).address

    def plan_csv_vault_spend(
        self, *,
        clawback_pubkey_xonly: bytes | str,
        lock_blocks: int,
        outpoint: str,
        destination_address: str,
        fee_sats: int,
        sequence: int | None = None,
        max_fee_sats: int | None = None,
    ) -> CsvVaultPlan:
        """Build an unsigned CSV script-path spend after verifying live prevout.

        Cross-checks the UTXO against the node's ``gettxout`` (value + script),
        so forged caller-supplied prevout amounts cannot be fed to a signer.
        ``sequence`` (default ``lock_blocks``) must satisfy
        ``lock_blocks <= sequence <= 65535`` (BIP-68 block-based relative lock:
        disable flag, time flag and high bits clear, low 16 bits >= lock_blocks)
        so it can satisfy script CSV. Optional ``max_fee_sats`` bounds the fee.
        """
        vault = self.csv_vault(clawback_pubkey_xonly, lock_blocks)
        if not isinstance(outpoint, str) or not OUTPOINT_RE.match(outpoint):
            raise TreasuryError("bad_outpoint", f"invalid outpoint {_fmt(outpoint)}", status=400)
        txid_s, vout_s = outpoint.split(":", 1)
        vout_i = int(vout_s)
        live = self.gettxout(txid_s, vout_i, include_mempool=True)
        if live is None:
            raise TreasuryError("vault_utxo_missing", f"vault UTXO {outpoint} is not unspent on node",
                                status=409)
        if live["script_pubkey_hex"] != vault.script_pubkey.hex():
            raise TreasuryError("vault_prevout_mismatch",
                                f"outpoint {outpoint} script does not match derived CSV vault script",
                                status=400)
        _require_strict_int(fee_sats, "fee_sats", 0, live["value_sats"])
        out_val = live["value_sats"] - fee_sats
        if out_val < 1:
            raise TreasuryError("bad_fee", "fee consumes entire vault output", status=400)
        if max_fee_sats is not None:
            _require_strict_int(max_fee_sats, "max_fee_sats", 0, MAX_SATS)
            if fee_sats > max_fee_sats:
                raise TreasuryError("fee_cap_exceeded", f"fee {fee_sats} exceeds max_fee_sats {max_fee_sats}",
                                    status=400)
        seq = lock_blocks if sequence is None else sequence
        if type(seq) is not int or not (lock_blocks <= seq <= 65535):
            raise TreasuryError("bad_sequence",
                                "CSV vault sequence must be integer in [lock_blocks, 65535]",
                                status=400)
        dest_spk = self.address_to_script(destination_address)
        po = coin.TxOut(live["value_sats"], vault.script_pubkey)
        tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(bytes.fromhex(txid_s)[::-1], vout_i, b"", seq)],
            vout=[coin.TxOut(out_val, dest_spk)],
            locktime=0,
        )
        digest = coin.taproot_sighash(tx, 0, [po], leaf_hash=vault.leaf_hash,
                                     sighash_type=coin.SIGHASH_DEFAULT)
        dummy_sig_tx = coin.Tx(
            version=2,
            vin=[coin.TxIn(bytes.fromhex(txid_s)[::-1], vout_i, b"", seq)],
            vout=[coin.TxOut(out_val, dest_spk)],
            locktime=0,
            witnesses=[coin.csv_clawback_witness_signature_stack(b"\x00" * 64, vault)],
        )
        vsize = (dummy_sig_tx.weight() + 3) // 4
        return CsvVaultPlan(
            vault=vault, outpoint=f"{txid_s}:{vout_i}", prevout=po, tx=tx,
            destination_script_hex=dest_spk.hex(),
            pubkey_xonly=vault_leaf_pubkey(vault), lock_blocks=lock_blocks,
            sequence=seq, fee_sats=fee_sats, sighash_digest=digest, vsize=vsize,
        )

    def finalize_csv_vault_spend(self, plan: CsvVaultPlan, signature_64: bytes) -> str:
        """Verify external/hardware BIP-340 signature and return signed tx hex.

        Re-validates the full canonical CSV plan and live UTXO before checking
        the signature; only ``signature_64`` is bound to the plan fields, so
        forged plans cannot pass and valid signatures are never redirected.
        Callers must still run ``test_mempool_accept`` / ``broadcast_tx`` (which
        enforces node mempool policy and consensus before acceptance).
        """
        if not isinstance(plan, CsvVaultPlan):
            raise TreasuryError("bad_request", "plan must be a CsvVaultPlan", status=400)
        if not isinstance(signature_64, bytes) or len(signature_64) != 64:
            raise TreasuryError("bad_signature", "BIP-340 signature must be 64 bytes", status=400)
        self._assert_plan_unchanged(plan)
        if not coin.schnorr_verify(plan.pubkey_xonly, plan.sighash_digest, signature_64):
            raise TreasuryError("vault_signature_invalid",
                                "BIP-340 signature does not verify for CSV clawback pubkey and digest",
                                status=400)
        stack = coin.csv_clawback_witness_signature_stack(signature_64, plan.vault)
        fin = coin.Tx(version=plan.tx.version, vin=list(plan.tx.vin), vout=list(plan.tx.vout),
                      locktime=plan.tx.locktime, witnesses=[stack])
        return fin.serialize(include_witness=True).hex()

    def sign_csv_vault_with_keystore(self, plan: CsvVaultPlan, *,
                                     keystore: KeyStore,
                                     account_id: str,
                                     pubkey_xonly_hex: str,
                                     enc_key: str,
                                     expected_destination_address: str,
                                     max_fee_sats: int) -> str:
        """Sign a vault plan using an account's encrypted key inside KeyStore.

        Performs ALL structural, canonical-vault, live-UTXO, independent
        destination and fee-cap policy checks BEFORE calling ``keystore.sign_schnorr``
        (so ``keystore`` sees zero digests on rejected plans). Independent
        ``expected_destination_address`` and ``max_fee_sats`` play the same role
        as ``HotPoolSigner.sign_pool_psbt(destination_sats=..., max_fee_sats=...)``:
        they come from the caller's trusted intent, not from mutable plan fields.
        ``keystore`` is passed in by the caller; the chain adapter never stores
        master keys or decrypted private keys.
        """
        if not callable(getattr(keystore, "sign_schnorr", None)):
            raise TreasuryError("bad_request", "keystore must provide sign_schnorr", status=400)
        if not isinstance(account_id, str) or not (1 <= len(account_id) <= 128):
            raise TreasuryError("bad_request", "account_id must be a non-empty string", status=400)
        if not isinstance(enc_key, str) or not enc_key:
            raise TreasuryError("bad_request", "enc_key must be a non-empty string", status=400)
        if not isinstance(pubkey_xonly_hex, str) or not _HEX64_RE.match(pubkey_xonly_hex):
            raise TreasuryError("bad_pubkey", "pubkey_xonly_hex must be 64 hex characters", status=400)
        if not isinstance(plan, CsvVaultPlan):
            raise TreasuryError("bad_request", "plan must be a CsvVaultPlan", status=400)
        # 1) Validate plan structure, canonical vault, live UTXO, digest and fee/vsize consistency.
        self._assert_plan_unchanged(plan)
        # 2) Independent caller-intent policy checks (not derived from plan metadata).
        _require_strict_int(max_fee_sats, "max_fee_sats", 0, MAX_SATS)
        exp_dest_spk = self.address_to_script(expected_destination_address).hex()
        if plan.destination_script_hex != exp_dest_spk:
            raise TreasuryError("vault_destination_mismatch",
                                "plan destination does not match expected_destination_address",
                                status=400)
        if plan.fee_sats > max_fee_sats:
            raise TreasuryError("fee_cap_exceeded",
                                f"plan fee {plan.fee_sats} exceeds max_fee_sats {max_fee_sats}",
                                status=400)
        if plan.tx.vout[0].value_sats != plan.prevout.value_sats - plan.fee_sats:
            raise TreasuryError("vault_fee_mismatch", "plan output and fee do not conserve inputs",
                                status=400)
        # 3) Key owner binding before touching KeyStore.
        pub_hex = plan.pubkey_xonly.hex()
        if pubkey_xonly_hex.lower() != pub_hex:
            raise TreasuryError("vault_key_owner_mismatch",
                                "pubkey_xonly_hex does not match vault clawback pubkey",
                                status=403)
        # 4) Now — and only now — sign and finalize.
        sig = keystore.sign_schnorr(account_id, pub_hex, enc_key, plan.sighash_digest)
        return self.finalize_csv_vault_spend(plan, sig)

    def _assert_plan_unchanged(self, plan: CsvVaultPlan) -> None:
        """Re-derive the canonical CSV vault and unsigned tx independently of plan metadata.

        Self-contained plan fields alone cannot be trusted to be mutually
        consistent (a caller can construct ``CsvVaultPlan`` directly or mutate
        fields via ``object.__setattr__``), so we re-derive the canonical vault
        from ``(pubkey_xonly, lock_blocks)`` (rejecting non-CSV or multi-leaf
        substituted leaves), verify strict types/ranges on every scalar, rebuild
        the exact unsigned tx from live ``gettxout`` + validated fields, and
        recompute both BIP-341 sighash and script-path vsize.
        """
        if not isinstance(plan, CsvVaultPlan):
            raise TreasuryError("vault_plan_tampered", "plan is not a CsvVaultPlan", status=400)
        if (type(plan.vault) is not coin.VaultInfo
                or type(plan.prevout) is not coin.TxOut
                or type(plan.tx) is not coin.Tx):
            raise TreasuryError("vault_plan_tampered", "plan nested field types invalid", status=400)
        if not isinstance(plan.outpoint, str) or not OUTPOINT_RE.match(plan.outpoint):
            raise TreasuryError("vault_plan_tampered", "plan outpoint malformed", status=400)
        if type(plan.sighash_digest) is not bytes or len(plan.sighash_digest) != 32:
            raise TreasuryError("vault_plan_tampered", "plan sighash_digest must be 32 bytes", status=400)
        if not isinstance(plan.destination_script_hex, str) or not plan.destination_script_hex:
            raise TreasuryError("vault_plan_tampered", "plan destination_script_hex invalid", status=400)
        try:
            dest_spk = _require_hex_bytes(plan.destination_script_hex, "destination_script_hex",
                                          min_len=1)
        except TreasuryError as exc:
            raise TreasuryError("vault_plan_tampered", "plan destination_script_hex invalid hex",
                                status=400) from exc
        try:
            x32 = _require_pubkey_xonly(plan.pubkey_xonly)
            ev = self.csv_vault(x32, plan.lock_blocks)
        except TreasuryError as exc:
            raise TreasuryError("vault_plan_tampered", "plan pubkey/timelock invalid", status=400) from exc
        if plan.vault != ev:
            raise TreasuryError("vault_plan_tampered",
                                "plan vault does not equal canonical CSV vault for (pubkey, lock_blocks)",
                                status=400)
        txid_s, vout_s = plan.outpoint.split(":", 1)
        vout_i = int(vout_s)
        live = self.gettxout(txid_s, vout_i, include_mempool=True)
        if live is None:
            raise TreasuryError("vault_prevout_spent", f"vault outpoint {plan.outpoint} no longer unspent",
                                status=409)
        if live["script_pubkey_hex"] != ev.script_pubkey.hex():
            raise TreasuryError("vault_prevout_mismatch",
                                f"live outpoint {plan.outpoint} script is not vault script", status=400)
        if (type(plan.sequence) is not int
                or not (plan.lock_blocks <= plan.sequence <= 65535)
                or type(plan.fee_sats) is not int or plan.fee_sats < 0
                or type(plan.vsize) is not int):
            raise TreasuryError("vault_plan_tampered", "plan scalar types/ranges invalid", status=400)
        out_val = live["value_sats"] - plan.fee_sats
        if out_val < 1 or plan.tx.witnesses is not None:
            raise TreasuryError("vault_plan_tampered", "plan fee or witness state invalid", status=400)
        try:
            expected_prevout = coin.TxOut(live["value_sats"], ev.script_pubkey)
            expected_tx = coin.Tx(
                version=2,
                vin=[coin.TxIn(bytes.fromhex(txid_s)[::-1], vout_i, b"", plan.sequence)],
                vout=[coin.TxOut(out_val, dest_spk)],
                locktime=0,
            )
            expected_digest = coin.taproot_sighash(expected_tx, 0, [expected_prevout],
                                                   leaf_hash=ev.leaf_hash,
                                                   sighash_type=coin.SIGHASH_DEFAULT)
            dummy_sig_tx = coin.Tx(
                version=2,
                vin=[coin.TxIn(bytes.fromhex(txid_s)[::-1], vout_i, b"", plan.sequence)],
                vout=[coin.TxOut(out_val, dest_spk)],
                locktime=0,
                witnesses=[coin.csv_clawback_witness_signature_stack(b"\x00" * 64, ev)],
            )
            expected_vsize = (dummy_sig_tx.weight() + 3) // 4
            tx_bytes_ok = plan.tx.serialize(include_witness=False) == expected_tx.serialize(include_witness=False)
        except (ValueError, TypeError, AttributeError, OverflowError) as exc:
            raise TreasuryError("vault_plan_tampered", "plan tx structure invalid", status=400) from exc
        if (plan.prevout != expected_prevout
                or plan.tx.version != 2 or plan.tx.locktime != 0
                or not tx_bytes_ok
                or plan.sighash_digest != expected_digest
                or plan.vsize != expected_vsize
                or plan.pubkey_xonly != x32
                or vault_leaf_pubkey(ev) != x32):
            raise TreasuryError("vault_plan_tampered", "CSV vault plan mutated after planning", status=400)


def vault_leaf_pubkey(vault: coin.VaultInfo) -> bytes:
    """Extract the 32-byte x-only CHECKSIG key from canonical CSV leaf script."""
    tail = vault.leaf_script[-34:]
    if len(tail) != 34 or tail[0] != 0x20 or tail[-1] != coin.OP_CHECKSIG:
        raise TreasuryError("bad_vault", "vault leaf script is not a canonical CSV pubkey script", status=500)
    return tail[1:33]
