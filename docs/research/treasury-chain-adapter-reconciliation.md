---
type: research
title: "Reconciling crypto-wallet research with the treasury-bank ChainAdapter"
description: Mapping between crypto-wallet-integration.md (CurrencyBackend, blueprints, AGW) and the implemented ChainAdapter / CustomChainAdapter for the user's confirmed currency parameters.
tags: [treasury, custom-currency, chain-adapter, utxo, taproot, reconciliation]
links:
  treasury: [doc:treasury-bank]
---

# Reconciling `crypto-wallet-integration.md` with the treasury-bank `ChainAdapter`

Date: 2027-01-01 (Australia/Sydney). Author: `lead` (chain adapter session
`session-068401cc-b2dc-488c-916f-f5433614bac6`).

## 0. Scope, provenance, and coordination boundary

This document reconciles three sources that previously pointed in slightly
different directions:

1. **The crypto/wallet research document**: `docs/research/crypto-wallet-integration.md`
   — published as **[PR #293](https://github.com/kiraboshi/agent-native-os/pull/293)**
   on branch `lead/crypto-wallet-integration` (originally branched from `master`
   at `67bc74a`; pinned commit originally reviewed here:
   `137d574ff5bdc3ff7a82c57fe65c0e7baac1cae5`, 3,348 lines; review-fix and
   reconciliation follow-up commit `872ae6cc1c3100703abc62d14da777247d98a948`
   applied all §3.8 items and both Codex P2 findings, see §3.8 status note).
   Its origin was the **3,263-line, 531,877-byte untracked file** left on
   2026-12-31 in worktree
   `/home/kirakira/code/agent-native-os/.agents/worktrees/lead-crypto-wallet-research`
   on branch `lead/crypto-wallet-research` at commit `ab5ccc1` (**0 session commits**
   on that original branch). Original unedited draft SHA-256:
   `29bf380b18cc085ab501b4c76b435a84a84fd9ac8fffb37506d771f081320028`.
2. **Treasury-bank (PR #292)**: branch `lead/treasury-bank` originally reviewed at
   `8dd837e` (`docs/treasury-bank.md`, `src/treasury/`). PR #292 is now **MERGED**
   into `master` (merge commit `627137e2b898ab7c9f61f599293bf31ee039cafe`, including
   review-fix commit `c50f1f8cefe80dddfd1bc141bf8b83cce534dd18` which also carries
   the `max_external_auto_sats` lookup fix and 15 additional regression tests).
3. **This adapter branch** (`lead/custom-chain-adapter`, originally stacked on PR
   #292 head `8dd837e`, base retargeted to `master` after PR #292 merged and
   `origin/master` merged in): adds `src/treasury/adapter.py`, wires
   `--chain-adapter custom` into
   `src/treasury/cli.py`, types `TreasuryService.chain` as `ChainAdapter`, fixes one
   pre-existing limit lookup bug in `service.py`, and adds
   `src/test_treasury_chain_adapter.py`.

**Coordination boundary (why this document exists as a separate file):** a
concurrent session started by the Suggested Actions launcher on 2027-01-01
(session `session-bfdf3267-aa61-4738-baf1-47ce3e30c2b6`, worktree
`.agents/worktrees/sg-c73b37dc-1200bf`, branch `lead/crypto-wallet-integration`)
was explicitly tasked with finishing, verifying, committing, and opening a PR
for `docs/research/crypto-wallet-integration.md` and
`docs/research/fixtures/` — which it did in **PR #293**. Per `AGENTS.md` ("never
edit files in another agent's worktree ... coordinate with the owning agent
instead"), **we did not modify, copy, or commit `crypto-wallet-integration.md` or
its fixtures in this branch.** Keeping this reconciliation in its own new file
(and updating `docs/treasury-bank.md` §10 on our treasury-bank-based branch)
produces **zero file-path overlap** with PR #293 (we verified PR #293 only touches
`docs/research/crypto-wallet-integration.md` and `docs/research/fixtures/**`).
Line references below cite PR #293 commit `137d574` (or follow-up commits on
`lead/crypto-wallet-integration` where noted).

Provenance warnings that hold across every version of the research document:
- `AGW` / `AGW:sign:v1` / the 195-byte envelope whose first 8 bytes are hex
  `4147434f494e5458` (`"AGCOINTX"`) / `agm` / `native:aga` are **agent-invented
  illustrative teaching values** created during the research session. They are
  **not** user-chosen names, **not** consensus rules, and are **not** implemented
  or accepted by `CustomChainAdapter`. The sample body mixes an Ed25519 key with
  CAIP-2 `"eip155:8453"` (Ethereum mainnet) and asset `"native:aga"` — it is
  synthetic by construction.
- Research prototype tests embedded in `docs/research/fixtures/` tested an
  **in-memory mock `walletd`** (9 Node tests), pure OCaml budget/quote helpers and
  HMAC placeholder tickets (31 OCaml assertions), SQL reservation functions, and
  offline OpenSSL vectors. They never moved value on any chain and never talked
  to `treasuryd` or a real `bitcoind`. By contrast, this branch's adapter tests
  run **live Bitcoin Core 31.1 `bitcoind` regtest consensus** (21 tests, 0 skipped
  on this host).

## 1. Resolving the "spec unknown" question: what changed on 2027-01-01

Both PR #292's §10 and the research document's §9.1, §17.2 ("Remaining open
questions...") and Appendix A correctly state that **as of 2026-12-31** nobody
had found user-stated rules for the theoretical currency, and that PR #292's
choice of Bitcoin/Taproot/sats was an implementer default rather than a user spec.
Section 17.2 of the research document states this explicitly ("Do NOT misread
PR #292's chain choice as your currency specification").

On 2027-01-01, after re-verifying the prior exhaustive local search
(`find-crypto-theory`: zero user currency rules across DSH, Codex, Kimi,
Antigravity, Pi/OMP, XMPP, msgboards, repos and documents), this session asked
the user the chain-adapter questions via two structured prompts. The user
**explicitly selected**:

| Dimension | User's explicit selection in this session | Status vs research §17.2 / Appendix A |
|---|---|---|
| Base units & ledger model | UTXO-based, 8 decimals | Answers adapter axis 1; Appendix A **#2** and decimals part of **#6** |
| Curve & address | secp256k1 BIP-340 Schnorr + Bech32m; native node HRP (`bcrt` on regtest) | Answers curve/address axis; Appendix A curve/HRP part of **#8/#9** |
| Script & timelock | Bitcoin Script + CSV/CLTV | Answers script/timelock axis (treasury-bank §10 #3); not a standalone Appendix A row |
| Fees, mempool & finality | Fee rate + mempool; **1 confirmation** to credit deposits | Answers mempool/fee/finality axis; Appendix A confirmation depth context under **#3/#15** |
| Reference node & chain identity | **Host Bitcoin Core 31.1 `bitcoind` on regtest**, native chain `regtest` and HRP `bcrt` | Answers reference-node axis (App. A **#11** for test oracle); native chain identity (**#10** dev/test network = regtest) |

Why this is consistent with §17.2's warning rather than a contradiction:
PR #292's defaults were unconfirmed on Dec 31; the user has now **independently
confirmed** that the currency's chain layer uses Bitcoin-compatible UTXO/Taproot
rules and Bitcoin Core 31.1 regtest as its reference consensus oracle. What the
user **did not** specify — and we still refuse to invent — includes:

- Currency name, ticker, narrative, or custom base-unit name (Appendix A **#1**;
  `CurrencySpec.unit_label` defaults to `"sats"` as display-only metadata).
- Supply schedule / max supply / issuance or burn rules (**#4**) or backing and
  redemption promises (**#5**). The bank remains **100% full-reserve**: balances
  only come from chain UTXOs actually paying tracked scripts (plus internal
  transfers that conserve total liabilities). No mint-from-nothing clearing
  account was added.
- Independent mainnet consensus / validator set / genesis parameters or mainnet
  address HRP (**#3**, mainnet part of **#10**). On regtest the node itself is the
  consensus oracle; no separate PoW/PoS/BFT engine was invented.
- Human hardware-wallet UX upgrades beyond PSBT/top-up & keys already in
  `treasuryd` (**#12**), external interop goals such as USDC x402 bridges (**#14**),
  non-default failure-priority tradeoffs (**#15**), and public distribution /
  jurisdiction scope (**#16**, §15 Australian regulatory perimeter still applies
  if that changes).

Where treasury-bank policy defaults apply to unspecified operational questions
(**#13** what agents may do externally), the safe default remains unchanged:
`max_external_auto_sats = 0` on accounts (human admin approval required for every
external on-chain withdrawal), direct-child-only recursion, per-tx/24h limits,
and immutable `parent_id`.

### Mapping to Appendix A (16 rows — research §9.1's "12 questions" was an old count)

Appendix A's 16 rows map as follows against this branch:

| Appendix A row | Status after this branch | Concrete landing point |
|---|---|---|
| #1 Name/ticker/concept | **Unanswered (not invented)** | `unit_label` is display-only, default `"sats"`; never branched on (matches §10.2 `AssetId.symbol` rule). |
| #2 Ledger/state model | **UTXO** | `CurrencySpec.ledger_model == "utxo"` (other values rejected). |
| #3 Who clears & consensus | Regtest reference = `bitcoind` native consensus; mainnet/consensus model **open** | `assert_chain` enforces `getblockchaininfo().chain == spec.chain_rpc_name`. |
| #4 Supply creation / max supply | **Open (no custom minting)** | Full-reserve `Ledger` only credits confirmed UTXOs into `CLEARING`/`seen_outpoints`. |
| #5 Backing / redemption | **Open (no redemption promise added)** | Bank liabilities are 1:1 backed by pool UTXOs on the reference chain; not a claim of fiat redemption. |
| #6 Base unit decimals | **8 decimals** (supply magnitude within `MAX_SATS`) | `CurrencySpec.base_decimals == 8`; `Decimal` exact conversion, no floats; `MAX_SATS = 2.1e15` bound kept and tested. |
| #7 Transaction format & anti-replay | **Native Bitcoin v2 segwit/Taproot serialization** (regtest) | `coin.Tx` + PSBTv0 (`service.py`), BIP-341 `SIGHASH_DEFAULT` commits to prevouts, outputs, fee and sequence — no custom wire envelope needed. |
| #8 Curve & hash | **secp256k1 BIP-340 Schnorr, SHA-256 / BIP-340 tagged hashes** | `KeyStore`/`coin.py` BIP-340 + BIP-341 (TapTweak/TapLeaf/taproot_sighash). |
| #9 Keys & addresses | **Bech32m P2TR (BIP-86), per-account keys, HRP from node (`bcrt`)** | `Ledger._new_priv_and_account_identity` + `CustomChainAdapter.account_address_from_pubkey` + `address_to_script`. |
| #10 Network IDs | **regtest / `chain_rpc_name="regtest"` / `hrp="bcrt"`**; other networks via existing `CHAIN_SPECS` mapping when explicitly configured | `CurrencySpec` cross-checks network ↔ `chain_rpc_name` ↔ `hrp` and `backend` fields; wrong-chain node rejected with `wrong_chain_network` (tested live against regtest node configured for `main`). |
| #11 Existing implementation | **Bitcoin Core 31.1 node on host as oracle** | `CustomChainAdapter` tests run live against `bitcoind` regtest. |
| #12 Human wallet UX / custody | Uses treasury-bank's existing hardware PSBT + hot per-account key model (beyond that **open**) | Hardware PSBT top-up (`broadcast_signed_topup_psbt` verified against live `gettxout`) + cold hardware reserve; USB/PCSC bridge intentionally not faked (treasury-bank §6). |
| #13 Agent permissions | Uses treasury-bank safe defaults (admin approval for external withdrawals) | `authorizations` table + admin token decisions; model token gets 403 on `/admin/*` (tested live). |
| #14 External interoperability | **Open (not built here)** | Native chain transfers via `pay_external_request` to `bcrt1p` addresses only; no bridge/x402 facilitator claimed. |
| #15 Failure priorities | Uses treasury-bank conservative custody defaults; user didn't add custom priority | 1-conf inbound credit (user-chosen), immutable `tx_hex` rebroadcast, never timer-release UTXO locks, full-reserve solvency quarantine on vanished UTXOs. |
| #16 Jurisdiction / target users | **Open (research §15 perimeter noted, not legal advice)** | No public token sale, no exchange, no third-party custody launched by this code. |

## 2. Mapping `CurrencyBackend` and `walletd` onto `treasuryd` and `ChainAdapter`

The research document proposes an OCaml/Eio + PostgreSQL `walletd` with an
umbrella `CurrencyBackend` (`ValueBackend` + `SettlementAdapter`, §10) and a tree
of OCaml `adapters/*.ml` modules. Treasury-bank PR #292 **already shipped a
running bank daemon** in Python (`treasuryd`). Running both as independent
balance books over the same UTXO pool would cause split-brain double spends — a
point the research document itself states in its §17.2 ("One authoritative
ledger per asset pool"). The reconciliation decision is therefore:

- **`treasuryd` is the single ledger of record and custody daemon for this
  currency's UTXO pool.** We do **not** build a parallel `ocaml/wallet/` service
  or a second SQL balance book for it.
- **`ValueBackend` (internal ownership/bookkeeping) maps to `Ledger` and
  `TreasuryService` internal methods** (`allocate`, `reclaim`, `pay_internal`,
  `expiry_reclaim`): integer base-unit balances, zero-fee internal moves,
  `Σ accounts + CLEARING == 0`, SQLite `BEGIN IMMEDIATE` + triggers + HMAC audit
  chain. These already satisfy the research document's internal ledger
  requirements (atomic reserve/post, no model-visible private keys, no float
  accounting) without PostgreSQL.
- **`SettlementAdapter` (external chain binding) maps to `ChainAdapter`**
  (`src/treasury/adapter.py:155`) plus `PoolSigner` (`src/treasury/signers.py:31`).

### Exact `ChainAdapter` surface vs research §17.2's method summary

Research §17.2's prose lists ten methods and says "implementing those four core
methods (`list_tracked_utxos`, `gettxout`, `test_mempool_accept`,
`broadcast_tx`, plus address/tx serialization/signing)" (lists five things, and
omits several methods `TreasuryService`/`server.py` actually call). The complete,
code-verified protocol implemented in `src/treasury/adapter.py` is:

| Surface | Signature / shape | Consumer & contract |
|---|---|---|
| Attributes (3) | `hrp: str`, `network: str`, `chain_rpc_name: str` | `TreasuryService` compares `hrp` to `ledger.network_hrp` (mismatch -> `network_hrp_mismatch` 500); `network == "regtest"` selects scan timestamp 1; `chain_rpc_name` returned in `initialize()`. |
| `assert_chain` | `() -> dict` | Startup/health/sync; must raise `TreasuryError("wrong_chain_network", status=503)` on wrong chain. |
| `block_height` | `() -> int` | Tip height helper. |
| `ensure_watch_wallet` | `() -> None` | Idempotent; watch-only wallet must have `disable_private_keys=True` (`watch_wallet_not_safe` 500 otherwise). |
| `track_address` | `(address, *, label="", scan_timestamp=None) -> dict` | Called after ledger commits for new accounts; `CustomChainAdapter` raises typed `wrong_network_address`/`bad_address` 400 instead of `ValueError`. |
| `sync_tracked_addresses` | `(addresses_with_created_ms: dict[str, int]) -> int` | Called on **every** `_sync_pool_unlocked()` — omitted from research §17.2's list. |
| `list_tracked_utxos` | `(tracked_scripts_hex=None, *, include_unconfirmed=True) -> tuple[list[dict], int]` | Returns **tuple** `(complete_utxo_snapshot, tip_height)`, not just a list — omitted tuple contract in prose §10 of old doc. Ledger rebuilds `pool_utxos` from it, so partial responses cause false `solvency_ok=False` vanished-UTXO quarantines. |
| `gettxout` | `(txid, vout, include_mempool=True) -> dict \| None` | Prevout freshness in payout build & top-up checks; `None` during recovery on input 0 -> `utxo_spent_externally` 409 after abort. |
| `mempool_has` | `(txid) -> bool` | Uncertain/recovery checks; must return `False` for unknown txid (not raise). |
| `tx_in_known_wallet` | `(txid) -> bool` | Called before aborting on definitive rejection — omitted from research §17.2's list. `False` safe default when `mempool_has` authoritative. |
| `tx_confirmations` | `(txid) -> int \| None` | `None` unknown (never return `0` for unknown — recovery settles on non-`None`), `0` mempool, `>=1` confirmed; watch-wallet visibility caveat for off-ledger scripts documented in §10.2 of `treasury-bank.md`. |
| `test_mempool_accept` | `(tx_hex) -> dict` | `acc["allowed"]` strict bool + `reject_reason`; `False` -> `mempool_rejected` before ledger settle. |
| `broadcast_tx` | `(tx_hex, expected_txid=None) -> str` | Must distinguish **uncertain** transport errors (`ChainRPCError` or `TreasuryError("chain_rpc_unreachable"/"chain_rpc_bad_json")`) from **definitive** rejections (`broadcast_rejected`, etc.). Wrong mapping either loses crash recovery or aborts a tx that actually broadcast. |
| `broadcast_signed_topup_psbt` | `(signed_psbt_b64, expected_dest_scripts_hex, max_fee_sats, min_pool_sats=1) -> dict` | Called directly by `TreasuryHTTPServer` (`server.py` `/admin/psbt/import-signed`) — omitted from research §17.2's list. Returns dict with `txid` and `pool_received_sats`. |

Both `BitcoindChain` and `CustomChainAdapter` pass `isinstance(x, ChainAdapter)`
(runtime-checked). `treasuryd` builds one or the other via `--chain-adapter
bitcoin|custom` (default `bitcoin` is byte-for-byte the previous construction).

## 3. Section-by-section reconciliation of specific research claims

### 3.1 §9.4 gold-standard rule (native preimage vs outer manifest) — ALIGNED

The research document's strongest rule is that signing an off-chain manifest
never substitutes for signing the native chain preimage that validators check.
In this branch that rule holds structurally, not just by convention:

- Pool spends construct native Bitcoin `coin.Tx` and PSBTv0, verify policy
  (`psbt.verify_psbt_policy`: exact prevout value/script, exact destination
  script/value sums, change script match, fee non-negative and `<= max_fee_sats`,
  sighash restricted to `(SIGHASH_DEFAULT, SIGHASH_ALL)` with `HotPoolSigner`
  using `SIGHASH_DEFAULT`), and compute BIP-341 Taproot key-path sighash before
  `KeyStore` signs with the tweaked account key. The signature commits to
  recipients, amounts, fee and prevout values on the Bitcoin network itself.
- Hardware PSBT top-ups verify every input prevout live against node `gettxout`,
  merge/finalize from a **clean template containing only prevout data** (dropping
  attacker-injected `final_scriptwitness` or extra fields), verify non-witness
  byte equality with the unsigned tx, require `testmempoolaccept` approval, and
  credit only outputs paying tracked pool scripts.
- CSV clawback vault spends plan `sighash_digest` **inside `CustomChainAdapter`**
  from a live `gettxout`-verified UTXO and CSV leaf parameters (never accepted
  from a caller as an opaque digest), self-verify BIP-340 locally, and re-verify
  plan/UTXO integrity immediately before returning `tx_hex` so a mutated plan
  (e.g. reduced output amount with recomputed digest) is rejected as
  `vault_plan_tampered` (tested live).

### 3.2 `Signer` contract (no `sign_arbitrary_digest` oracle) — ALIGNED

Research §10.1 `Signer.mli` proposes `sign_psbt` / `sign_evm_...` /
`sign_our_ledger_canonical` and explicitly forbids
`sign_arbitrary_digest : handle -> bytes -> bytes` over a socket. This matches
treasury-bank's `PoolSigner` protocol and `KeyStore` design, and our CSV vault
signing extends it cleanly:
- `plan.sighash_digest` is computed by the chain adapter from chain-verified
  native fields and bound to `plan.vault.leaf_hash` and the exact transaction.
- `sign_csv_vault_with_keystore(..., expected_destination_address, max_fee_sats)`
  validates the **entire** canonical plan BEFORE calling `keystore.sign_schnorr`:
  it re-derives the canonical single-leaf CSV vault from `(pubkey_xonly,
  lock_blocks)` (so non-CSV or multi-leaf substituted leaves cannot pass), checks
  strict types/ranges, verifies live `gettxout` is unspent and matches the vault
  script, rebuilds the unsigned `coin.Tx` and BIP-341 digest from live prevout
  value + validated fields, checks the plan destination against the caller's
  independent `expected_destination_address` and fee against `max_fee_sats`, and
  verifies `pubkey_xonly_hex` matches the leaf pubkey. Any failure stops with a
  typed `TreasuryError` and **zero calls into KeyStore** (verified by counting
  proxy tests). `KeyStore.sign_schnorr`'s AES-256-GCM AAD also binds
  `(account_id, pubkey_xonly_hex)` and self-verifies the signature.
- For external/hardware signing, the signer signs `plan.sighash_digest` offline
  and `finalize_csv_vault_spend` re-validates the canonical plan and UTXO and
  verifies BIP-340 math locally before assembling the witness. A wrong-key
  signature is additionally rejected by real Bitcoin Script `OP_CHECKSIG` after
  CSV maturity (tested against `bitcoind`, not just local Python math).
- `treasury_attest` remains domain-separated
  (`agentosd.treasury.attestation.v1` + canonical JSON) for policy/audit proofs.

### 3.3 Blueprint C (§11.3 `UtxoCoin`) vs `CustomChainAdapter` — MAPPED, FOUR DIFFERENCES RESOLVED

Blueprint C maps onto this branch rather than a new PostgreSQL `CoinPool`:

| Blueprint C item | Implementation in `treasury-bank` + this branch | Reconciliation decision |
|---|---|---|
| Global `CoinPool` preventing parallel double-spend of same outpoint | `Ledger.pool_utxos` + `utxo_locks` + `prepared_payouts`, `Ledger.lock` + SQLite `BEGIN IMMEDIATE`, and `TreasuryService.spend_gate` (`threading.RLock`) serializing reserve→broadcast→settle | Keep `treasuryd`'s SQLite single-writer ledger. Blueprint C mixes `BEGIN IMMEDIATE` (SQLite) and `FOR UPDATE SKIP LOCKED` (Postgres) in one sentence — those are two different engines; `treasuryd` consistently uses SQLite transactions + process lock. |
| UTXO lock lease column `reservation_expires_at` (`§11.3` item 1) vs never releasing broadcast UTXOs | `utxo_locks` has `created_at_ms` but **no timer-based lock expiry**; recovery checks mempool, confirmations and prevout `gettxout` | **Do not adopt timer-expiry leases on UTXO reservations.** A timed-out client request may already have put bytes on the wire; timer release risks double-spending our own pending payout. Recovery only rebroadcasts exact stored `tx_hex` or aborts on verified definitive rejection (`service.py:515-560`, tested live in `test_06`). The doc's own `reservation_expires_at` column and its "never naively release" warning conflict; we follow the latter (safe) rule. |
| PSBT BIP-174: no duplicate keys, no untrusted blind signer, sighash allowlist, fee cap, change checks | `psbt.py` strict PSBTv0 parser (duplicate keys rejected), server builds PSBT itself, `verify_psbt_policy` runs inside `HotPoolSigner.sign_pool_psbt` before signing, `merge_signatures` cryptographically verifies candidates, `psbt_prevout` resolves `non_witness_utxo` txid for non-witness prevouts | Aligned and implemented on Bitcoin consensus (`test_treasury_psbt.py` + adapter `test_03`, `test_07`). Difference: research says allow `SIGHASH_ALL` *or* `SIGHASH_DEFAULT` for transfers; `HotPoolSigner` strictly signs Taproot `SIGHASH_DEFAULT` only (`signers.py:81`), which is narrower and safe. |
| Dust and fee-rate checks (`§11.3` item 2) | `service.py` checks change >= `coin.DUST_LIMIT_SATS` (330) and `fee_exact <= max_fee_sats` and `fee_exact <= vsize_exact * max_fee_rate_sat_vb` (both in base units per vB) | Implemented and verified on live mempool policy. External `destination` dust is ultimately enforced by node `testmempoolaccept` (returns `mempool_rejected` 400 before ledger debit settles). |
| Finality / `minConfirmations` and coinbase maturity (`§11.3` item 2) | Inbound credits at `confirmations >= 1` (user-chosen `credit_confirmations=1`); coin selection `list_available_pool_utxos(min_confirmations=1)`; node `listunspent`/`gettxout` naturally excludes immature coinbase from `listunspent` default maturity handling | User explicitly chose 1 confirmation to credit deposits. Note that `minConfirmations(value_minor)` (deeper confirmations for larger amounts) and deeper payout finality for high-value external settlements are **policy options not enabled** here (kept at confirmed 1-conf rule); `Ledger` never credits coinbase before the node reports it spendable. |
| Fresh single-use `payTo` per payment / HTLC / x402 UTXO scheme (`§11.3` item 3, §12) | Not implemented by this branch | Out of scope for the confirmed five chain rules and explicitly left unbuilt. Treasury-bank accounts have their own persistent BIP-86 `taproot_address` (so multiple senders to one account address are still distinguished by `(txid, vout)` via `seen_outpoints`, not by amount/memo). Future x402 UTXO support would be a separate payment-rail layer above `treasuryd`. |

### 3.4 Account/nonce (`L1_account`), Blueprint B/A, `AGW` native L1 — NOT THIS PROFILE

`CurrencySpec` rejects `ledger_model != "utxo"`, `signature_scheme` other than
BIP-340 Schnorr, and `address_format != "bech32m"`. This directly implements the
research document's own §9.3 and §17.2 warning never to fake
`outpoint = "<txid>:<nonce>"` for an account-balance currency: if the user later
specifies an account/nonce chain, they must either use `pay_internal` internal
credits or build a payout-planner/nonce-lane adapter — never lie to
`list_tracked_utxos`/`gettxout`. `AGW` is therefore **not** used for chain
transactions; for off-chain policy/audit manifests, `treasuryd`'s `intent_digest`
(`external-payment-intent.v1` canonical JSON SHA-256) and `treasury_attest`
already provide domain-separated manifests cross-linkable to native `txid`.

### 3.5 Approval model: HMAC `Approval.proof` vs `treasuryd` authorizations — DO NOT MIX

Research §8.5 / `approval.mli` uses a symmetric `HMAC-SHA256` `Approval.proof`
token (explicitly admitted in §18 to be a placeholder) plus `ctx.approval.request`
in DSH tools. Treasury-bank instead uses durable server-side `authorizations`
rows with frozen `payload_json`, `intent_digest`, expiry, single-use state
transitions, and out-of-band admin bearer token decisions via
`POST /admin/authorizations/decision` (model tokens receive 403 — verified in
`test_03`).

- **Decision:** production money approvals stay on `treasuryd`'s database state
  machine + admin token gate. We do not import symmetric HMAC approval tickets
  (anyone with the key can mint approvals offline) and do not rely on DSH's
  `ApprovalServer` (treasury-bank §6 threat table documents same-UID
  self-approval risk there).
- **Future bridge:** research's Phase 6 hardware/WebAuthn consent maps cleanly to
  upgrading *who can authenticate* `POST /admin/authorizations/decision` (e.g.
  verifying a hardware/WebAuthn signature over `intent_digest` inside
  `treasuryd` admin auth) — not creating a second approval system that agents
  can call directly. Similarly, research `paid_fetch` merchant/origin/SSRF policy
  (§10.3) belongs *in front of* `treasuryd` withdrawal requests as a policy gate,
  never holding parallel balances.

### 3.6 Wire amounts and field names: research `wire-transport.mjs` ≠ `treasuryd` — MUST TRANSLATE

Research fixture `js/wire-transport.mjs` (`createUnixWalletTransport`) talks to
its mock `walletd` with `amount_atomic` as **decimal strings**, fields `pay_to` /
`payTo` and optional `resource_url`, and response `amount_atomic` inside a
camelCase DTO. `treasuryd` (`src/treasury/server.py`, `service.py`, `util.py`)
enforces strict closed schemas:
- `POST /v1/pay` allows only `{to_account_id, to_address, amount_sats, idempotency_key, note}`
  (or `{authorization_id, idempotency_key}` for approval execution); unknown keys
  get HTTP 400 (`unknown_field` / `bad_request`).
- Amounts must satisfy `type(v) is int` (`bool`, `float`, and decimal `str` all
  rejected) and stay within `MAX_SATS`.
- Approval execution accepts **only** `{authorization_id, idempotency_key}` — extra
  fields are 400 (tested in `test_03`).

Consequently, research's `createUnixWalletTransport` **cannot** point at
`treasuryd` unmodified — its requests would all 400. For chain/bank settlement we
use `treasuryd`'s existing HTTP contract unchanged. Any future x402 `paid_fetch`
client would be a new translation layer converting verified merchant quotes into
`treasuryd`'s `to_address` + integer `amount_sats` + approval flow (or a new
versioned `/v1/...` route with an explicit integer/string policy), never
loosening `treasuryd`'s closed field validation.

### 3.7 Economic model: full-reserve liabilities vs Blueprint D mint/burn credits — ISOLATED

Blueprint D (§11.4) describes `EmissionIssuanceClearing` / `BurnClearing` and
cohort-tagged compute/promo credits. Treasury-bank `Ledger` is strictly **100%
full-reserve narrow banking**: `CLEARING` is a contra-account so
`Σ(account balances) + CLEARING == 0`, and every liability sat is backed by pool
UTXOs (`full_reserve_backed` / `solvency_ok` in `apply_chain_snapshot`).

**Never** put unbacked compute-credit issuance, promotional balances, or
mint-on-task-reward liabilities into this `Ledger`'s liability pool — doing so
would break `chain_utxo_sats >= liabilities_sats` and let unbacked credits drain
real reserve UTXOs on withdrawal. If the user later specifies a non-redeemable
internal compute-credit currency (Blueprint D), it must live in a **separate
asset namespace / separate `Ledger` DB** with its own supply-conservation
equation (`minted - burned == Σ balances`), and any conversion between that
asset and this full-reserve UTXO asset would require explicit collateral or a
market/exchange mechanism (neither assumed here).

### 3.8 Itemized issues to fix in the research finisher's document

**Status update (2027-01-01, stack merge sequencing): all items 1–6 below — and
both Codex P2 findings on PR #293 (`"10000"` USDC description and the
scheduling-dependent `PASS 2` `split=(7,0)` verbatim comparison) — are RESOLVED
on PR #293** by follow-up commit `872ae6cc1c3100703abc62d14da777247d98a948` on
`lead/crypto-wallet-integration` (verified by
`verify_research_doc.py` offline and with `--external-links`, all passing).
That follow-up commit was made in a separate isolated review worktree under
`AGENTS.md` (never editing the sibling worktree), posted to PR #293. The original
itemized findings against PR #293 commit `137d574` (3,348 lines) are retained
below verbatim for traceability; line numbers in items 1–6 refer to `137d574`.

1. **Three literal unsubstituted template placeholders** in §9.1 on commit
   `137d574` (verified via `re.findall(r'\{s\d+_text\}', text)` and confirmed in
   `git show 137d574:docs/research/crypto-wallet-integration.md`):
   - line **2329** (item 2): literal `"{s8_text}"`
   - line **2334** (item 3): literal `"{s104_text}"`
   - line **2336** (item 4): literal `"{s222_text}"`
   Exact replacement strings (inside the surrounding blockquote quotes, from
   `session-ebbc0168-8cfa-41b1-bd1e-813c8968ba31` `user/message` events with
   `source.kind == "user"`, verified directly from `session.v4.jsonl.zstd`):
   - `seq=8` (timestamp `2026-12-31T13:21:33.315+11:00`) →
     `What are the best practices for holding personal cryptocurrency in 2026`
   - `seq=104` (timestamp `2026-12-31T13:41:00.553+11:00`) →
     `Can we build our own hardware wallet from commodity parts`
   - `seq=222` (timestamp `2026-12-31T14:11:25.609+11:00`) →
     `I love the idea of building our own. It would be great if we could use a hardware wallet to control the total budget of the age native OS and then pay into agent owns keys from the from the hardware wallet with some sort of interface so it essentially is the physical bank account for the for this system and resources can be allocated by me or sub-resources can also use their key as a bank account for set of downstream agents it requires us quite nicely`
   The research document should substitute the exact strings from the session
   log rather than the Python variable names.
2. **Status of chain-adapter open questions in §9.1 / §17.2 / Appendix A**:
   statements saying the chain adapter "stays a parameterised blueprint until
   you answer base units, state model, curve/address, script/timelock,
   mempool/finality and reference-node questions" and §17.2's warning not to
   confuse PR #292's Bitcoin choice with user rules need a cross-reference to
   this document (`treasury-chain-adapter-reconciliation.md` §1): the user has
   now explicitly answered those six technical chain-adapter dimensions
   (UTXO 8-decimal, BIP-340 + Bech32m `bcrt`, Bitcoin Script CSV/CLTV, sat/vB
   mempool + 1-conf credit, Bitcoin Core 31.1 regtest native `regtest`), while
   economic/mainnet/tokenomics items (Appendix A #1, #4, #5, mainnet #3/#10 and
   non-chain rows) remain open.
3. **`ChainAdapter` method list in §17.2** is incomplete and its "four core
   methods" sentence lists five items: use the 3-attribute + 13-method table in
   §2 above (add `block_height`, `sync_tracked_addresses`,
   `tx_in_known_wallet`, `broadcast_signed_topup_psbt`; state that
   `list_tracked_utxos` returns tuple `(list[dict], int)` and that `chain` is
   constructed via `--chain-adapter`, not `BitcoindChain` hard-coded).
4. **§10.1 tree lists `Spec.mli` and `CurrencySpec` ADT, and `spec/wallet.md`
   Phase 0:** clarify that in `treasuryd` `CurrencySpec` already exists as a
   validated Python frozen dataclass in `src/treasury/adapter.py` (UTXO
   profile), not only as a proposed OCaml module; the greenfield `walletd` phases
   in §16.2 are alternative/future proposals, superseded near-term by
   `treasuryd` + `ChainAdapter` per §17.2's own "one authoritative ledger per
   asset pool" rule.
5. **§11.3 `reservation_expires_at` vs "never naively release"**: remove or
   qualify the expiry column for signed/broadcast UTXO reservations so readers
   do not implement timer-based lock release (see §3.3 above). Also note
   `treasuryd` `Ledger` already implements the CoinPool on SQLite
   (`pool_utxos`, `utxo_locks`, `prepared_payouts`), not a pending Postgres table.
6. **§10.2 / §6 / §7 tool-name consistency**: the tested §7 prototype exposes
   `wallet_quote` and `wallet_execute_payment`, §6 names candidate tools
   `wallet_pay_url` and `wallet_quote_payment`, and §10.3 proposes
   `wallet_paid_fetch`. If these are intentionally separate stages (prototype vs
   proposed production surface), label that explicitly in the prose; otherwise
   unify the names. The earlier camelCase `bodyText`/`maxPriceAtomic` and
   `Chainable` strings have already been cleaned in the finisher's latest draft
   (verified 0 hits), and `treasuryd` field names (`to_address`, strict integer
   `amount_sats`, closed `check_keys`) remain the canonical contract for bank
   calls (see §3.6 above).

## 4. Verification evidence for this reconciliation

All adapter code and claims in this document were originally executed on this
machine in our isolated worktree (`sg-25cf60ac-fdd7cf`, branch
`lead/custom-chain-adapter`), and **re-executed on the merged stack tree after
`origin/master` (with merged PR #292 and review commit `c50f1f8`) was merged into
`lead/custom-chain-adapter` for PR #294's retargeted `master` base**:

- Full treasury Python suite:
  `PYTHONPATH=src /usr/bin/python3 -m unittest discover -s src -p 'test_treasury_*.py'`
  → **120 tests ran, OK, 0 skipped** on the merged branch (99 from updated
  `master` after PR #292 + review fixes + 21 adapter tests: 13 offline
  unit/contract/policy tests, 7 live regtest UDS HTTP tests, 1 spawned CLI
  subprocess test; originally 105 on the pre-merge branch).
- Treasury DSH plugin JS suite:
  `cd dsh/plugins/dsh-treasury && node --test`
  → **29 tests, 29 pass, 0 fail**.
- `bitcoind` binary: `/nix/store/dmlrb2m89pjnkf78v8c7z61kzz78g3qz-bitcoin-31.1/bin/bitcoind`
  (Bitcoin Core 31.1), spawned as private loopback-only regtest daemons inside
  the test process and stopped + datadir-removed on teardown; watch-only wallets
  verified `private_keys_enabled == False` on every test setup.
- Independent adversarial code review was run by a separate reviewer subagent on
  the adapter code; its findings (plan-validation-before-signing order, canonical
  vault re-derivation, independent destination/fee policy binding, context-free
  `Decimal` conversion, typed error hygiene on huge/unhashable inputs, and
  discriminating tests) were all fixed and regression-tested before commit.

No changes were made to:
- parent worktree `lead-treasury-bank` (branch `lead/treasury-bank` untouched);
- research worktrees `lead-crypto-wallet-research` or `sg-c73b37dc-1200bf`;
- `master`, `origin/master`, live systemd services, live desktop `:0`, or `~/.dsh`.
