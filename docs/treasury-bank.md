# Treasury Bank: hardware-wallet reserve and recursive agent budgets

`agent-native-os` can treat a **physical hardware wallet** as the root reserve of
the system (the "Reserve Bank") and give every agent principal its **own keypair,
its own Bitcoin Taproot deposit address, and its own capped bank account**.
Parent ("sub-bank") agents allocate part of their spendable balance to direct
child accounts; children can allocate again to grandchildren, and so on through
the agent tree.

Nothing about a private key from the hardware wallet is ever imported into
`agent-native-os`. The reserve's main funds stay on the hardware wallet; the
daemon holds only a bounded hot float in per-account keys encrypted at rest.

```
                    ┌──────────────────────────────────────────────┐
                    │  Tier 0: Physical Reserve Hardware Wallet    │
                    │  SeedSigner / Specter DIY / Satochip / Keycard│
                    │  Seed & keys NEVER enter treasuryd or host OS │
                    └──────────────────────┬───────────────────────┘
                                           │ on-chain BTC send (hardware signs)
                                           │ (or signed PSBT imported via CLI)
                                           ▼
              ┌─────────────────────────────────────────────────────────┐
              │ Pool Root account (acct_0000…0000) — Taproot address    │
              │ own secp256k1 key in treasuryd AES-256-GCM keystore     │
              │ "Reserve bank teller window" — receives confirmed UTXOs │
              └──────────────┬──────────────────────────┬───────────────┘
                             │ allocate (0 fee)         │ allocate (0 fee)
                             ▼                          ▼
                 ┌────────────────────────┐  ┌─────────────────────────┐
                 │ Lead agent account     │  │ Other team account      │
                 │ own key + address      │  │ own key + address       │
                 │ own caps / TTL         │  │ own caps / TTL          │
                 └───────┬────────┬───────┘  └─────────────────────────┘
                         │ allocate          ▲ reclaim / TTL clawback
            ┌────────────▼───┐           ┌───┴──────────────┐
            │ Researcher     │ allocate  │ Worker A         │
            │ sub-bank       ├──────────►│ Worker B, …      │
            └────────────────┘  0 fee    └──────────────────┘
                         │
                         │ pay_internal (0 fee) ──► pay any other account in bank
                         │ treasury_pay to_address (BTC out on chain; human approval
                         │   required above auto_external_limit_sats, default 0)
                         ▼
                  External merchant / operator address
```

Two services and one client plugin make this work:

| Component | Path | Role |
| --- | --- | --- |
| `treasuryd` | `src/treasury/{ledger,chain,signers,service,server,keystore}.py`, entry `src/treasuryd.py` / `bin/treasuryd` | Single-writer SQLite double-entry ledger, AES-256-GCM key custody, Bitcoin Core watch-only UTXO tracking, PSBT policy check + signing + merge, human approval authorizations, HTTP API on AF_UNIX. |
| `treasuryctl` | `src/treasury/cli.py`, entry `src/treasuryctl.py` / `bin/treasuryctl` | Human operator CLI: offline init and admin-token minting, child account/token provisioning (`0600` files), allocations, approvals (`approve`/`deny`), limits, freeze, solvency and audit verification. |
| `@local/dsh-treasury` | `dsh/plugins/dsh-treasury/` | DSH bundle registering five model tools (`treasury_balance`, `treasury_overview`, `treasury_allocate`, `treasury_pay`, `treasury_attest`), monotonic argument guard, system prompt guidance, strict DTO projection. |

---

## 1. Accounting model: full-reserve narrow banking

Every row in `accounts` with `kind='account'` is a budget account with an integer
satoshi balance (`balance_sats >= 0`). One special row (`kind='clearing'`,
`CLEARING`) represents on-chain UTXO assets vs ledger liabilities.

**Three identities hold inside a single SQLite `BEGIN IMMEDIATE` transaction:**

1. **Per-posting zero-sum:** every `journal` entry has `lines` whose `delta_sats`
   sums to `0`. `journal` and `lines` are append-only (`BEFORE UPDATE` and
   `BEFORE DELETE` triggers raise `journal_immutable`).
2. **Non-negative user balances:** SQL `CHECK (kind <> 'account' OR balance_sats >= 0)`
   plus trigger `acc_balance_nonneg`. Overdraft is rejected by SQLite even if an
   application check were bypassed.
3. **Global reserve conservation:**
   `sum(balance_sats of kind='account') + balance(CLEARING) == 0`.

| Operation | Journal `lines` | Fee | Effect on `ΣA` (user liabilities) |
| --- | --- | --- | --- |
| Confirmed external UTXO deposit | `CLEARING: -v`, `owning_account: +v` | 0 | `+v` (backed 1:1 by new chain UTXO) |
| `allocate` (parent → direct child) | `parent: -v`, `child: +v` | 0 | unchanged |
| `pay_internal` (account → account) | `sender: -v`, `recipient: +v` | 0 | unchanged |
| `reclaim` (direct child → direct parent) | `child: -v`, `parent: +v` | 0 | unchanged |
| `expiry_reclaim` (TTL lazy sweep, deepest-first) | `expired: -v`, `target_ancestor: +v` | 0 | unchanged (rolls up each expired budget's whole non-closed subtree — including non-expiring/later-expiring descendants — directly to the nearest non-expired, non-closed ancestor; no account is closed with non-zero balance) |
| On-chain payout (`payout`, settled after mempool accept) | `payer: -(amount+fee)`, `CLEARING: +(amount+fee)` | paid on chain | `-(amount+fee)` (liabilities shrink by exactly what chain UTXOs drop, including fee and external payment; pool change returns to pool) |

### Why change is never double-counted and deposits are never credited twice

* `seen_outpoints` (`PRIMARY KEY outpoint`, immutable trigger) records **every
  confirmed external deposit outpoint ever credited** together with its
  `journal_seq`. An outpoint can never produce two deposit credits.
* Before broadcasting an outgoing transaction, `reserve_payout` records every
  expected change outpoint `(txid:vout)` in `known_change_outpoints`. When
  `apply_chain_snapshot` later sees those change outputs in the watch-only wallet,
  it mirrors them in `pool_utxos` as **backing assets** (which is correct — they
  are still pool money) **without crediting any account balance**.
* `spent_onchain` (`PRIMARY KEY outpoint`, immutable) records every outpoint
  consumed by a settled payout. `utxo_locks` and `prepared_payouts` reserve inputs
  atomically before broadcast so two concurrent payouts can never spend the same
  UTXO, even if they were issued in different processes/threads.
* Change returns to the pool root Taproot address (owned by an encrypted keystore
  key), never to a caller-supplied address.

### On-chain equilibrium measured in tests

At settled quiescence (no in-flight `prepared` payout, all pool change confirmed,
no unconfirmed inbound deposits), Bitcoin Core's UTXO sum across all tracked pool
addresses equals user liabilities to the satoshi:

```
chain_utxo_sats == sum(account.balance_sats) == -CLEARING.balance
```

When unconfirmed inbound deposits are visible in the watch wallet they appear as
`surplus_sats = chain_utxo_sats - liabilities_sats >= 0` (extra collateral, never
spendable by the ledger until `confirmations >= 1`). `treasuryd` never credits an
unconfirmed external deposit. Unexplained disappearance of tracked UTXOs (not
explained by `spent_onchain` or `utxo_locks`) sets `solvency_ok = false` and is
audited rather than silently absorbed.

---

## 2. Money-movement safety rules enforced server-side

### Capability tokens, never `account_id` from the model

* Account identity comes **only** from `Authorization: Bearer tok_…` hashed with
  SHA-256 and looked up in `tokens` (`token_hash` primary key; raw token values
  are never stored in SQLite, `idempotency` responses, or audit entries).
* Model-facing `/v1/*` endpoints reject `account_id`, `role`, `principal_id`,
  `max_external_auto_sats`, `fee_sats`, `max_fee_sats`, `change_address` and any
  other unknown body keys (`unknown_field` / `bad_request`, HTTP 400). The DSH
  plugin also blocks those keys client-side with its monotonic `ctx.tools.guard`
  before any HTTP request is made.
* Amounts are strict integers (`type(v) is int`, never `bool`, `float` or `str`)
  in `[1, MAX_SATS]`. JSON floats are forbidden everywhere in canonical signing
  preimages as well (`util.canonical_json`).
* Tokens are minted **out-of-band** only:
  * Admin tokens are minted offline against the local DB + master key
    (`treasuryctl init` or `treasuryctl create-admin-token`, or under
    `systemd-run` with `LoadCredentialEncrypted`).
  * HTTP `/admin/*` routes can mint **only** `role='account'` tokens
    (`POST /admin/tokens`, `POST /admin/accounts`), requiring an existing admin
    bearer token. `treasury_allocate` **never returns a child token**.

### Direct-child hierarchy and model-created children

* `parent_id` is immutable by SQL trigger (`acc_immutable_parent`); account IDs
  and `child_ref`s cannot form cycles; default maximum tree depth is 32.
* `allocate` (`/v1/allocate` with an account token) can only move the caller's own
  money into a **direct child** (`child.parent_id == caller.account_id`):
  * `child_ref` resolves within `(caller, child_ref)` and creates a new child
    account with a fresh AES-256-GCM secp256k1 key and BIP-86 Taproot address if
    missing (unless `create_missing=false`).
  * `child_account_id` must already exist and have `parent_id == caller`.
  * **Model-created children always default to `max_external_auto_sats = 0`,
    `per_tx_limit_sats = NULL`, `daily_limit_sats = NULL`**, regardless of how
    generous the parent's settings are. Only an admin token calling
    `POST /admin/limits` or `POST /admin/accounts` can raise an account's limits.
* A model account cannot change its own limits (`update_account_limits_admin` is
  only wired to admin routes). `POST /admin/limits` distinguishes omitted fields
  from explicit `null` (clears per-tx or daily limit).

### Reserved funds are untouchable (`available_sats`)

Approved external payouts lock `max_debit_sats` in `authorizations.state IN
('approved','bundle_active')` while unexpired, except authorizations that already
have a live `prepared` payout row (those lock their exact debit instead of
`max_debit_sats`, so nothing is double-counted). Every unresolved `prepared` row in
`prepared_payouts` — including direct external payouts without an authorization —
locks its exact immutable `amount_sats + fee_sats` until it is settled or aborted,
regardless of authorization TTL expiry or `bundle_active` state. `reserved_sats` is
the sum of both and is subtracted from `balance_sats` to compute `available_sats`:

* `allocate`, `pay_internal`, and `reclaim` (from that child) all check
  `amount <= balance - reserved`. A model cannot race a human-approved payment by
  allocating its balance into a fresh child or paying an accomplice account first.
* Executing `{authorization_id, idempotency_key}` re-reads frozen `payload_json`
  (`to_address`, `script_pubkey_hex`, `amount_sats`, `max_fee_sats`,
  `fee_rate_sat_vb`) and re-runs `per_tx` / `daily` / frozen-status checks at
  execution time. Passing `amount_sats`, `to_address`, `note`, or `to_account_id`
  alongside `authorization_id` is rejected with HTTP 400.

### Human approvals and what they do and do not prove

* Default `auto_external_limit_sats` (from `max_external_auto_sats`) is **0** on
  every account, including the root account. Every positive on-chain withdrawal
  (`treasury_pay` with `to_address`) above `auto_external_limit_sats` therefore
  returns `status: "pending_approval"`, an `authorization_id`, and an
  `intent_digest`, with **zero balance movement**; amounts `<= auto_external_limit_sats`
  execute directly on chain.
* Creating an above-limit approval request is idempotent on `idempotency_key`
  (scoped to the account): retrying with the same key and same frozen fields
  (amount, script/address, max fee, fee rate, cleaned note, TTL) returns the
  original `authorization_id`/`intent_digest`/`expires_at` snapshot — even after
  the original authorization was approved, denied, or expired — with **one**
  `authorizations` row and **one** `authorization_requested` audit event. Reusing
  the key with different fields fails with HTTP 409 `idempotency_conflict`.
* Approving requires an **admin token** via `treasuryctl admin approve <id>` or
  `POST /admin/authorizations/decision`. Account tokens get HTTP 403.
* Authorizations are single-use, time-bounded (`ttl_seconds` default 300s), bound
  to one `account_id`, and bound to `intent_digest = hex_digest("external-payment-intent.v1", …)`
  over all frozen economic terms. Denied, expired, or cross-account attempts fail
  with 409/403.
* **Out-of-band human authenticity note:** `treasuryd` treats admin-token
  approval as human intent. Anyone who can read an admin token file or run
  processes as a user with access to that file can call approve. That is why
  `treasuryctl` reads admin tokens from **0600 token files, never argv**, why the
  systemd unit runs `treasuryd` under its **own service UID** (`agentos-treasury`,
  state dir `0700`, `UMask=0077`), and why the cold Reserve remains on your
  hardware wallet. Do not treat `treasuryctl admin approve` as hardware-wallet
  cryptographic confirmation against a root attacker on the live host. For true
  root-level capital control, the hardware wallet's own PSBT confirmation screen
  and SeedSigner/Satochip/Keycard signing are the cryptographic human check (§5).

---

## 3. Bitcoin chain adapter, custody, and signing

### `treasuryd` never gives Bitcoin Core private keys

`BitcoindChain.ensure_watch_wallet` creates or loads `treasury-watch` with
`disable_private_keys: True, blank: True, descriptors: True` and verifies
`getwalletinfo` reports `private_keys_enabled == False` and `descriptors == True`.
Account addresses are imported as non-active `addr(<taproot_address>)` descriptors
with verified checksums. UTXOs are read via `listunspent` decoded with
`json.loads(..., parse_float=Decimal)` so satoshi conversion is exact integer
arithmetic with zero IEEE-754 rounding.

### Per-account keys and addresses

* Each account row stores `pubkey_xonly` and a BIP-86 P2TR `taproot_address`.
  Its 32-byte private scalar is encrypted with **AES-256-GCM** (`KeyStore`) under
  a master key derived from a 32-byte file or scrypt(passphrase), with AAD binding
  `(domain, account_id, pubkey_xonly)`. Decryption re-checks the recovered public
  key matches `pubkey_xonly` (so ciphertext swapping between rows fails).
* External Bitcoiners can pay **any account's Taproot address directly** on-chain.
  Once confirmed, the UTXO credits that specific account's `balance_sats` (or root
  if sent to root). This is how external payments flow straight into sub-accounts
  without passing through model tools.

### PSBT policy, per-input key selection, and anti-tamper signature merging

All hot pool payouts go through `psbt.py` + `signers.py`:

1. Deterministic coin selection over confirmed unlocked pool UTXOs
   (`confirmations >= 1`, not in `utxo_locks` or `spent_onchain`), verified live
   against `gettxout` right before signing so stale pool mirrors fail cleanly.
2. Exact P2TR fee computed from transaction `weight()` (`SIGHASH_DEFAULT` always
   produces 64-byte Schnorr signatures), bounded by `max_fee_sats` and the
   configured `max_fee_rate_sat_vb` ceiling. Dust change (`< 330` sats) folds into
   miner fee within both caps. Outputs are `[payment(amount), optional pool change]`;
   in a 1-output (no-change) transaction `change_sats = 0` and reported `fee_sats`
   equals the actual miner fee `input_sum - amount_sats` (no phantom change outpoint).
3. `verify_psbt_policy` checks every input `(outpoint, value_sats, script_pubkey)`
   against expected prevouts, every output script/amount against destinations +
   change script, and the fee cap **before** any private key is touched.
4. For each input `i`, `HotPoolSigner` verifies `tap_internal_key` and the tweaked
   P2TR script match the owning account of that UTXO, computes BIP-341 TapSighash,
   signs with that account's tweaked key, and puts **only `tap_key_sig`** into a
   candidate PSBT. `psbt.merge_signatures(original, [candidate])` re-verifies each
   signature cryptographically and strips proprietary keys, modified outputs,
   spoofed UTXOs, and extra witness items (defense against Dark Skippy–style
   covert channels and output substitution).
5. `testmempoolaccept` must return `allowed: true` **before** `reserve_payout`
   commits locks or `prepared_payouts` rows.

### Timeout, restart, and crash safety: exact `tx_hex` only

`prepared_payouts` durably stores the **exact signed transaction hex** and `txid`
before broadcast. Recovery and idempotent retries never build a fresh transaction
for an unresolved `prepared` row:

* Same `{authorization_id, idempotency_key}` or direct `{to_address, amount_sats,
  note, idempotency_key}` while a non-aborted row exists:
  * if `'settled'`: return its settled ledger result with current confirmations;
  * if `'prepared'`: check mempool/wallet (`mempool_has` / `tx_confirmations`).
    If already in mempool/chain, settle once (unique `journal(onchain_txid)` and
    `spent_onchain` PK make double-settlement impossible). If absent and its
    input UTXO is still unspent, run `testmempoolaccept` on the **stored hex** and
    rebroadcast the exact same bytes. If inputs were externally spent or policy
    definitively rejects with inputs gone, abort locks cleanly and reset an
    unexpired authorization from `'bundle_active'` back to `'approved'`.
* On `TreasuryService.initialize()` (daemon startup) `verify_chain(raise_error=True)`
  runs before serving requests and `recover_unsettled_payouts()` reconciles
  unsettled broadcasts. `settle_prepared_payout` posts the ledger debit
  transactionally with `journal`, `lines`, `spent_onchain`, and HMAC audit chain.

### On-chain Taproot CSV vault primitive (tested against Bitcoin Core)

Alongside internal ledger clawback (`reclaim` and TTL sweep), `coin.py` provides a
real script-level primitive: `csv_vault_info(child_xonly, lock_blocks, hrp)` with
unspendable `NUMS_XONLY` internal key and tapscript `<lock_blocks> OP_CSV OP_DROP
<child_xonly> OP_CHECKSIG`. `test_treasury_regtest.py` proves on live Bitcoin Core
regtest that spending before `lock_blocks` fails mempool acceptance and after
mining `lock_blocks` blocks succeeds via PSBT script-path merge + finalize. This is
the primitive for future non-custodial time-locked parent/clawback vaults.

### `treasury_attest`: domain-separated commitments, never a digest oracle

`treasury_attest` signs a BIP-340 Schnorr commitment over:

```
SHA256("agentosd.treasury.attestation.v1" || 0x00 || canonical_json({
  account_id, amount_sats|null, domain, nonce_hex, purpose|"", statement, timestamp_unix_ms
}))
```

using the **untweaked** account key (matching the returned `pubkey_xonly`).
`Ledger.verify_attestation` re-derives the digest and verifies the signature. A
caller can never pass a raw 32-byte transaction sighash: the domain prefix and
structured JSON fields make it impossible to reinterpret an attestation signature
as a transaction signature.

---

## 4. Audit chain integrity

Every journal posting and every admin/token/authorization/limit/payout lifecycle
event appends a row to `audit_chain` inside the same SQLite transaction:

```
body_json  = canonical_json({"at_ms": ..., "payload": {...}})
entry_mac  = HMAC_SHA256(audit_key, "treasury-audit-mac-v1\x00" || seq || prev_mac || body_json)
```

where `audit_key` is derived from the keystore master key via HMAC-SHA256
(`derive_domain_key`). `audit_chain` forbids `UPDATE` and `DELETE` by trigger.
`Ledger.verify_chain()` checks sequence continuity, `prev_mac` linkage, canonical
JSON encoding, every HMAC, exact correspondence between `audit_chain` journal
bodies and relational `journal` + `lines` rows (including no duplicate
`journal_seq` in chain), full balance replay per account, and `ΣA + CLEARING == 0`.

**Tested forgery resistance:** our test drops the SQLite immutability trigger as
an attacker with write access to `treasury.db` would, rewrites a journal's lines,
updates `journal`, `lines`, and `accounts.balance_sats` consistently to match, and
restarts `Ledger`. `verify_chain` and `Ledger.__init__` both fail closed with HMAC
mismatch (`AuditIntegrityError`) because an attacker without the master key cannot
recompute `entry_mac` or chain subsequent `prev_mac` links.

Run offline verification at any time (works alongside a running daemon):

```sh
./bin/treasuryctl verify-audit --db /path/to/treasury.db --master-key-file /path/to/master.key
# exit 0 -> ok:true; exit 2 -> tamper/corruption detected
```

---

## 5. Connecting your physical hardware wallet

`treasuryd` never exposes a "sign this 32-byte digest" API to hardware and never
asks for hardware PINs or seeds. Hardware participates in three clean ways:

### A. Direct on-chain funding of the reserve (simplest, cold storage stays cold)

1. Get the pool root address:
   ```sh
   ./bin/treasuryctl root-address --token-file /path/to/admin.tok \
       --socket /run/agent-native-os/treasury/treasury.sock
   ```
2. On your SeedSigner (0.8.8), Specter DIY, Satochip (+ SeedKeeper), Keycard Shell,
   or any BIP-84/86 wallet, **verify the receive address on the hardware screen**
   (compare the first/last characters against `root-address` output, ideally using
   watch-only public keys exported from your hardware into Sparrow/Electrum so
   addresses are verified by your hardware wallet, not just by `treasuryd`).
3. Send BTC from hardware to that address. Once confirmed:
   ```sh
   ./bin/treasuryctl admin sync --token-file /path/to/admin.tok
   ```
   The UTXO is credited once to the root account and can now be allocated down the
   tree. Each agent account also has its own `taproot_address` returned by
   `treasury_balance`, so anyone can fund a specific sub-account directly.

### B. Air-gapped PSBT top-up import (hardware signs an explicit PSBT)

Sparrow or a PSBT builder on your machine builds a transaction paying pool root
address(es) and exports PSBT Base64; your hardware wallet (SeedSigner QR/SD,
Coldcard microSD/QR, Keycard Shell QR, Specter DIY QR, Satochip via Sparrow/Electrum)
signs it offline. Import the signed PSBT via:

```sh
./bin/treasuryctl admin import-psbt --psbt-file signed.psbt.b64 \
    --max-fee-sats 5000 --token-file admin.tok
# (min_pool_sats may also be passed over HTTP /admin/psbt/import-signed to require
#  a minimum pool-bound output amount)
```

`broadcast_signed_topup_psbt` cross-checks every input prevout live against
`gettxout` (so nobody can fake `witness_utxo` amounts), requires pool outputs
`>= min_pool_sats`, checks `0 <= fee <= max_fee_sats`, merges signatures from a
clean template PSBT through `psbt.merge_signatures` (dropping any injected
`final_scriptwitness` or proprietary fields and cryptographically verifying each
signature), verifies non-witness bytes unchanged, runs `testmempoolaccept`, and
only then broadcasts. Both finalized (`0x08`) and unfinalized (`0x13`/`0x02`)
hardware wallet PSBTs are supported.

### C. Optional Satochip / PCSC bridge boundary (future module)

A Satochip card *can* sign P2WPKH ECDSA digests via APDU, but card APDUs belong in a
separate signer bridge process on a host with PC/SC access — **never** inside the
confined `treasuryd` daemon (`PrivateDevices=yes` blocks USB anyway), and never
via an `agentosd` `device` grant to an agent sandbox (broker `device` grants are
`--dev-bind` read-write with cached PIN access). All PSBT verification and
signature merging above already apply unchanged to any external signer that
returns a PSBT. Physical USB/APDU bridging is not wired in this PR because no
reader/card is attached on this machine; PSBT files and direct on-chain payments
work with SeedSigner, Specter DIY, Satochip, Keycard, and Coldcard today.

---

## 6. Threat model — honest boundaries

| Threat / actor | What Treasury protects | What it does NOT protect |
| --- | --- | --- |
| **Misbehaving or prompt-injected LLM using treasury tools** | Can only touch accounts its token maps to. Cannot pass `account_id`, raise `auto_external_limit_sats`, forge recipients on approved payouts, overdraft below 0, touch `reserved_sats`, approve authorizations, or read private keys / raw tokens. External cash-out defaults to 0 auto. | Anything the LLM's own token legitimately permits within its balance, per-tx, daily, and auto-external limits. |
| **Agent sandbox with its own account token** | Balance/cap/subtree bounded; parent cannot spend child's balance directly; sibling cannot allocate from another branch; child tokens are not readable by parent via API. | Anyone holding a bearer token can spend up to that account's caps. Subtree budgets funded to a child are the child's to allocate further down. |
| **Parent LLM trying to impersonate or steal from its child** | Cannot allocate FROM a child, cannot mint child tokens, cannot reclaim more than child's unreserved balance (`reclaim` restricted to direct child; TTL clawback only on expiry). | Parent can freeze only via admin (model tokens cannot call `/admin/status`), so parent has no unilateral instant clawback of active child funds other than direct-child `reclaim` of unreserved sats — intentional budget-control semantics. |
| **In-process DSH subagents sharing one Node `process.env`** | Tool args never carry tokens; plugin guard rejects `account_id`. | **`process.env` is shared by every in-process agent and inherited by `bash`/`python` tool subprocesses in the same DSH process.** If two agents run in the same OS process, any token placed in `process.env.TREASURY_ACCOUNT_TOKEN` is visible to any process-level code they run. **Rule: one bearer-token principal per OS process / per DSH instance / per broker or cell session.** Give separate principals separate processes with separate UIDs (broker sessions or cells) and pass each process its own `TREASURY_ACCOUNT_TOKEN`. |
| **Host `bash` running as UID 1000 (same UID as DSH)** | Can only spend with a token it can read from environment/files it can access. Even with a stolen account token, blast radius is bounded to that account's balance + caps (never the whole reserve pool unless it also holds root's account token). | Cannot cryptographically hide an env token from another process under the **same UID** (`/proc/<pid>/environ`, ptrace, reading token files owned by UID 1000). Keep admin token files owned by a separate human admin UID (`0600`), outside agent-writable dirs. |
| **Attacker with write access to `treasury.db` file only** | Cannot forge balances undetected (SQL nonneg, triggers, `verify_chain` HMAC chain) and cannot decrypt keys (AES-256-GCM master key not in DB). | Denial of service (can corrupt/delete file if filesystem perms allow; mitigated by `StateDirectory` mode `0700` owned by dedicated `agentos-treasury` UID and `UMask=0077`). |
| **Root (UID 0) or kernel compromise on live host** | Cold Reserve on hardware wallet stays safe — hardware keys never entered host. | Can ptrace/read memory of `treasuryd`, read decrypted hot-pool keys in RAM or systemd credentials at runtime, and alter ledger balances if it also patches code. **Keep hot pool float bounded and reserve majority on the hardware wallet.** |
| **Malicious coordinator or compromised PSBT file** | `verify_psbt_policy` on treasury-built spends; `merge_signatures` extracts only cryptographically verified signatures and strips covert-channel fields; top-up import cross-checks prevouts on chain and never credits non-pool change. | Human must still verify address values on hardware screen for external reserve payouts signed manually outside `treasuryd`. |

Additional broker integration rules we deliberately respected (from repo audit):

* `agentosd` broker sessions have isolated per-session UIDs (20000–29999),
  `--no-new-privs`, bubblewrap sandboxes, and `/tmp` namespaces that can differ;
  cells use private tmpfs `/tmp`. Therefore `treasuryd` binds its socket at
  `/run/agent-native-os/treasury/treasury.sock` (not `/tmp`), and refuses `/tmp`
  sockets by default unless explicitly enabled for tests. Grant access to the
  socket directory/socket group only to principals you intend to hold tokens.
* We did **not** rely on `agentctl` `ApprovalServer` to guard funds: its
  `list`/`answer` protocol can be self-approved by any process running as the same
  UID, and its CLI exits 0 on denial/expiry. `treasuryd` uses explicit frozen
  `authorizations` rows checked server-side with admin bearer tokens and `--yes`
  or interactive confirmation.
* We never grant model sandboxes `device` access to wallet readers, and never use
  `llmproxy` spend meters or `cell quota` as money budgets (non-atomic float
  meters vs integer full-reserve ledger).

---

## 7. HTTP API and CLI reference

Envelope (matches `@local/dsh-treasury` `projectResult` exactly):

* Success: HTTP 200, `{"ok": true, "result": { ...object... }}`
* Failure: HTTP 4xx/5xx, `{"ok": false, "error": {"code": "snake_code", "message": "bounded"}}`

### Model-facing `/v1/*` (require `account` token unless noted)

| Method & path | Exact body keys | Result highlights |
| --- | --- | --- |
| `GET /v1/health` (no auth) | — | `{service, network, chain, block_height, audit_ok, solvency_ok}` |
| `GET /v1/me` | — | `{account: {... account_id, label, parent_account_id, pubkey_xonly, taproot_address, balance_sats, reserved_sats, available_sats, status, per_tx_limit_sats, daily_limit_sats, auto_external_limit_sats, expires_at, network ...}}` |
| `GET /v1/subtree` | — | `{accounts: [...], total_balance_sats}` (caller's subtree only) |
| `POST /v1/allocate` | `child_ref` XOR `child_account_id`, `amount_sats`, `idempotency_key`, opt `ttl_seconds` (60..2592000), `note`, `create_missing` | `{to_account_id, child_address, balance_sats, parent_balance_sats, transfer_id, ...}` |
| `POST /v1/pay` | Mode A: `{authorization_id, idempotency_key}` only. Mode B: `to_account_id` XOR `to_address`, `amount_sats`, `idempotency_key`, opt `note` | internal: `{status:"executed", transfer_id, fee_sats:0, ...}`; pending: `{status:"pending_approval", authorization_id, intent_digest, amount_sats, expires_at}`; on-chain: `{status:"executed", txid, confirmations:0|1, fee_sats, amount_sats, balance_sats}` |
| `POST /v1/attest` | `statement`, opt `amount_sats`, opt `purpose` (no `idempotency_key`) | `{account_id, pubkey_xonly, statement, timestamp_unix_ms, nonce_hex, digest_hex, signature_hex, domain, amount_sats?, purpose?}` |
| `POST /v1/reclaim` | `child_account_id`, `amount_sats`, `idempotency_key` | Direct-child clawback by parent account |
| `POST /v1/sweep-expired` | `{}` | Lazy TTL sweep of caller's subtree |

### Admin `/admin/*` (require `admin` token)

* `GET /admin/overview`, `GET /admin/solvency`, `GET /admin/root-address` (alias `/admin/pool-address`)
* `POST /admin/accounts` (`label`, opt `parent_account_id`, `child_ref`, `per_tx_limit_sats`, `daily_limit_sats`, `max_external_auto_sats`, `ttl_seconds`, `issue_token`) -> `{account, token}`
* `POST /admin/tokens` (also `/admin/create-token`, `/admin/issue-token`) `{account_id, label?, ttl_seconds?}` -> `{token, account_id, role:"account"}`
* `POST /admin/revoke-tokens` `{account_id, cancel_authorizations?}`
* `POST /admin/allocate` `{parent_account_id, child_ref|child_account_id, amount_sats, idempotency_key, ...}`
* `POST /admin/reclaim` `{child_account_id, amount_sats, idempotency_key, parent_account_id?}`
* `POST /admin/limits` `{account_id, per_tx_limit_sats?, daily_limit_sats?, max_external_auto_sats?}` (explicit `null` clears per-tx/daily limit)
* `POST /admin/status` `{account_id, status: "active"|"frozen"|"closed", cascade?}` (closing returns unspent child balance to parent)
* `GET /admin/authorizations?state=pending_approval`, `POST /admin/authorizations/decision` `{authorization_id, decision: "approved"|"denied"}` (also `/approve`, `/deny`)
* `POST /admin/sync`, `POST /admin/recover`, `POST /admin/sweep-expired`
* `POST /admin/psbt/import-signed` `{psbt_base64, max_fee_sats?, min_pool_sats?}`

### `treasuryctl` quick reference

All client commands accept `--token-file <0600 file>` and
`--socket <path|unix:path|http://127.0.0.1:port>` (either before or after the
subcommand). Raw tokens are **never** passed on argv. Token-minting commands write
atomically with `0600` via `--out-token-file` and omit the raw token from stdout.

```sh
# Offline init (local DB + fresh master key + initial admin token):
treasuryctl init --db /path/t.db --generate-master-key /path/master.key \
    --out-admin-token-file /path/admin.tok
treasuryctl create-admin-token --db /path/t.db --master-key-file /path/master.key \
    --out-token-file /path/admin2.tok
treasuryctl verify-audit --db /path/t.db --master-key-file /path/master.key

# Daemon:
treasuryd serve --db ... --master-key-file ... --socket ... --network regtest --rpc-port ...

# Human admin over UDS:
treasuryctl root-address --token-file admin.tok
treasuryctl admin overview --token-file admin.tok
treasuryctl admin sync --token-file admin.tok
treasuryctl admin create-account --label research-lead --per-tx-limit-sats 500000 \
    --max-external-auto-sats 0 --out-token-file lead.tok --token-file admin.tok
treasuryctl admin create-token --account-id acct_… --out-token-file worker.tok --token-file admin.tok
treasuryctl admin issue-token --account-id acct_… --token-file admin.tok   # alias
treasuryctl admin allocate --parent-account-id acct_root… --child-ref research --amount-sats 100000 --token-file admin.tok
treasuryctl admin reclaim --child-account-id acct_… --amount-sats 50000 --token-file admin.tok
treasuryctl admin limits --account-id acct_… --daily-limit-sats 1000000 --max-external-auto-sats 0 --token-file admin.tok
treasuryctl admin status --account-id acct_… --set frozen --token-file admin.tok
treasuryctl admin approvals --token-file admin.tok
treasuryctl admin approve auth_…            # prompts on TTY; --yes for non-interactive
treasuryctl admin approve auth_… --yes
treasuryctl admin deny auth_… --yes
treasuryctl admin import-psbt --psbt-file signed.b64 --max-fee-sats 5000 --token-file admin.tok
```

---

## 8. End-to-end regtest walkthrough (isolated, no real money)

### Option 1: run the automated test suite

All tests spin private loopback-only `bitcoind` regtest nodes and remove them on
exit (Python: `/usr/bin/python3` provides `cryptography` 43+ and `sqlite3`):

```sh
# 99 Python tests: coin + PSBT consensus + ledger + service units + HTTP UDS + CLI subprocess + real Node DSH plugin e2e
/usr/bin/python3 -m unittest discover -s src -p 'test_treasury_*.py' -v

# 29 DSH plugin tests (including real @deepseek-ai/dsh-tools + cordis pipeline)
(cd dsh/plugins/dsh-treasury && node --test)
```

Tests verify, among other things:

* Real external wallet funding root and child Taproot addresses, exact deposit
  credit per account, unconfirmed deposits not credited until confirmed, change
  never double-credited, `chain_utxo_sats == liabilities_sats` after mining.
* 3–4 level recursive allocations through real HTTP tools, subtree visibility
  scoping, `forbidden_child` on cousin/sibling/parent allocation attempts, strict
  body schema rejection (`account_id`, boolean/float amounts, limit overrides),
  cross-account authorization execution 403, human approval flow, exact
  mempool `confirmations: 0` then 1 after mining, idempotent replays not
  double-debiting.
* Broadcast-accepted-then-network-drop timeout simulation returning 503
  `payout_outcome_uncertain` and recovering the **exact same `txid`** on retry
  with no double spend.
* Cross-account UTXO consolidation (spending UTXOs at different accounts' keys
  for one payer), hardware PSBT top-up import, recipient substitution and
  `final_scriptwitness` injection rejections, CSV vault before/after maturity.
* Spawned `bin/treasuryd` process managed by real `bin/treasuryctl` commands and
  clean `SIGTERM` exit code 0 with socket cleanup.
* Real Node `ctx.tools.execute` from `@deepseek-ai/dsh-tools` and `@deepseek-ai/cordis`
  invoking all five tools against a live Python `treasuryd` socket and settling
  an approved external payout on real `bitcoind`.

### Option 2: manual two-terminal walkthrough

Terminal A (starts an isolated regtest bitcoind with a separate human "hardware" wallet):

```sh
export BITCOIND_BIN=/nix/store/dmlrb2m89pjnkf78v8c7z61kzz78g3qz-bitcoin-31.1/bin/bitcoind
export D=$(mktemp -d)
PORT=$(/usr/bin/python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
$BITCOIND_BIN -regtest -datadir=$D -server -listen=0 -dnsseed=0 -natpmp=0 \
  -rpcbind=127.0.0.1 -rpcport=$PORT -rpcuser=rt -rpcpassword=rtpass \
  -fallbackfee=0.00001 -mintxfee=0.000001 -daemonwait
BITCOIN_DIR=$(dirname "$BITCOIND_BIN")
BC="$BITCOIN_DIR/bitcoin-cli -regtest -datadir=$D -rpcport=$PORT -rpcuser=rt -rpcpassword=rtpass"
$BC createwallet hw-reserve
$BC -rpcwallet=hw-reserve generatetoaddress 110 $($BC -rpcwallet=hw-reserve getnewaddress "" bech32m)
```

Terminal A continued — initialize treasury DB and start daemon on a test socket:

```sh
cd /path/to/checkout
T=$(mktemp -d)
./bin/treasuryctl init --db $T/t.db --generate-master-key $T/master.key \
    --out-admin-token-file $T/admin.tok
./bin/treasuryd serve --db $T/t.db --master-key-file $T/master.key \
    --socket $T/t.sock --allow-tmp-socket --network regtest \
    --rpc-port $PORT --rpc-user rt --rpc-password rtpass
```

Terminal B — fund reserve, allocate down tree, withdraw on-chain with human approval:

```sh
cd /path/to/checkout
A="./bin/treasuryctl --socket $T/t.sock --token-file $T/admin.tok"
ROOT_ADDR=$($A root-address | python3 -c 'import sys,json;print(json.load(sys.stdin)["taproot_address"])')
# "Hardware wallet" (external Core wallet) sends 0.5 BTC to reserve root address:
$BC -rpcwallet=hw-reserve sendtoaddress $ROOT_ADDR 0.5
$BC generatetoaddress 1 $ROOT_ADDR
$A admin sync
$A admin create-account --label team-lead --per-tx-limit-sats 20000000 --out-token-file $T/lead.tok
LEAD=$($A admin overview | python3 -c 'import sys,json;print([a["account_id"] for a in json.load(sys.stdin)["accounts"] if a["label"]=="team-lead"][0])')
$A admin allocate --parent-account-id acct_00000000000000000000000000000000 --child-account-id $LEAD --amount-sats 20000000
```

Lead agent (using `$T/lead.tok` via HTTP or DSH plugin `tokenEnv`) can now call
`treasury_allocate` to fund `researcher` and `worker` accounts, and `treasury_pay`
with `to_address` (creates `pending_approval`), while the human runs:

```sh
$A admin approvals
$A admin approve <authorization_id>        # human reviews full sats, max fee, digest and confirms
# Lead executes treasury_pay with ONLY {authorization_id, idempotency_key}.
```

Clean up Terminal A (`$BC stop`) and `rm -rf "$D" "$T"`.

---

## 9. Production systemd deployment (mainnet / signet)

1. Place this checkout at `/opt/agent-native-os` (or adjust `ExecStart` path in
   `systemd/treasuryd.service` to your install root).
   Ensure Python sources and wrappers are readable by the unprivileged service
   user (`0644` `.py` files, `0755` dirs and wrappers — `scripts/provision-treasury.sh --apply`
   sets this on `src/treasury` and the wrappers automatically).
2. Run the provisioning script first in dry-run, then with `--apply`:

   ```sh
   scripts/provision-treasury.sh --check --rpc-cookie-file /var/lib/bitcoind/.cookie
   sudo scripts/provision-treasury.sh --apply --network main --rpc-cookie-file /var/lib/bitcoind/.cookie
   ```

   It creates system user/group `agentos-treasury`, state directory `0700`,
   `/etc/credstore.encrypted/treasury_master_key` via `systemd-creds encrypt` (never
   overwriting an existing credential), copies the RPC cookie `0640
   root:agentos-treasury` (if not already present), installs the hardened unit
   (validated by `systemd-analyze verify`), and does **not** start the daemon.

3. Edit `/etc/systemd/system/treasuryd.service` `ExecStart` flags (`--network main`,
   cookie path or `--rpc-port`; ensure your bitcoind `rpcallowip=127.0.0.1` and
   loopback `rpcbind`). Then run the daemon once with `--init-only` (or start
   normally) and mint the initial admin token **without ever writing plaintext
   master key to disk**, using systemd credentials directly into a transient
   service:

   ```sh
   sudo systemctl enable --now treasuryd
   sudo systemd-run --pipe --wait --collect \
       -p LoadCredentialEncrypted=treasury_master_key:/etc/credstore.encrypted/treasury_master_key \
       -p User=agentos-treasury -p Group=agentos-treasury \
       -p ProtectSystem=strict -p PrivateTmp=yes \
       -p ReadWritePaths=/var/lib/agent-native-os/treasury \
       /usr/bin/python3 /opt/agent-native-os/src/treasuryctl.py create-admin-token \
       --db /var/lib/agent-native-os/treasury/treasury.db \
       --out-token-file /var/lib/agent-native-os/treasury/admin.tok

   # Move the admin token to your human admin account (NOT an agent sandbox home):
   sudo install -m 0600 -o "$USER" -g "$USER" \
       /var/lib/agent-native-os/treasury/admin.tok ~/.config/treasury-admin.tok
   sudo rm /var/lib/agent-native-os/treasury/admin.tok
   ```

4. Socket group access: `/run/agent-native-os/treasury/treasury.sock` is mode
   `0660` owned `agentos-treasury:agentos-treasury`. Any principal that should
   connect must be in group `agentos-treasury` (or run under that user). Being
   able to connect to the socket grants **nothing** by itself — authority still
   requires a valid bearer token, and model processes should hold only their own
   account token, never an admin token.
5. Provision agent accounts and tokens (`admin create-account` with conservative
   `per_tx_limit_sats`, `daily_limit_sats`, `max_external_auto_sats=0`, and an
   optional `ttl_seconds`), write each agent's token to a `0600` file readable
   only by that agent's launcher UID, and fund the reserve from your hardware
   wallet (`root-address` -> hardware send -> `admin sync`).

### Wiring the DSH plugin into a profile

In a profile's `cordis.patch.yml` (or bundle insert):

```yaml
- insert:
    - id: treasury
      name: '@local/dsh-treasury'
      config:
        serviceUrl: unix:/run/agent-native-os/treasury/treasury.sock
        tokenEnv: TREASURY_ACCOUNT_TOKEN
        timeoutMs: 20000
        allowTmpSocket: false
```

Never write the token value in `cordis.patch.yml`. Export the token into the
environment **only** of the specific DSH process acting for that principal (from
a private launcher script reading its own `0600` token file):

```sh
# Launch wrapper for a single-principal DSH process (UID = agent's private UID):
export TREASURY_ACCOUNT_TOKEN
TREASURY_ACCOUNT_TOKEN=$(cat /path/only/this/uid/can/read/account.tok)
exec dsh --profile <that-principal-profile>
```

When that principal's parent wants to give it a budget:

1. Operator creates/funds its Treasury account (or the parent's token funds a
   pre-provisioned child via `treasury_allocate` with `child_ref` / `child_account_id`).
2. Each child principal runs in **its own process/UID** with **its own** token in
   its launch environment. Children spawned via DSH `subagent` inside a shared
   Node process share the parent's `process.env` (and thus inherit the parent's
   principal, not an isolated child principal — see §6).

---

## 10. Custom currency profile and the `ChainAdapter` seam

You mentioned having your own theoretical cryptocurrency/wallet design. For a
long time no specification for it existed on this machine, and PR #292's interim
Bitcoin/Taproot defaults were **not** rules you had stated for your currency.
Those two facts are separate. The chain-level questions have since been answered
directly by you in session `session-068401cc-b2dc-488c-916f-f5433614bac6`
(2027-01-01, Australia/Sydney), and `src/treasury/adapter.py` now implements an
explicit adapter for them.

### 10.1 Confirmed chain answers (and what is still not specified)

| Question | Your confirmed answer | Where it is enforced |
|---|---|---|
| 1. Base units & model | **UTXO-based, 8 decimals** (integer base units; 1 coin = 100,000,000 base units). No custom unit name was supplied, so `unit_label` defaults to display-only `"sats"`. | `CurrencySpec.base_decimals == 8` (`adapter.py`); exact `Decimal` conversion (`to_base_units` / `from_base_units`); integer base units in existing `*_sats` columns/wire fields. |
| 2. Curve & address | **secp256k1 BIP-340 Schnorr + Bech32m** (BIP-86 Taproot P2TR account addresses). | `KeyStore` + `coin.p2tr_address_for_internal_key` + `HotPoolSigner` (BIP-341 key-path `SIGHASH_DEFAULT`); HRP taken from node network. |
| 3. Script / timelock | **Bitcoin Script + CSV/CLTV timelocks**. | Bitcoin Script consensus via node; CSV clawback leaf helpers `csv_vault` / `csv_vault_address` / `plan_csv_vault_spend` in `adapter.py`. |
| 4. Fees, mempool & finality | **Fee rate + mempool acceptance; 1 confirmation to credit deposits** (`credit_confirmations = 1`). | `test_mempool_accept` before reserve/broadcast; `Ledger.apply_chain_snapshot` credits inbound deposits only at `confirmations >= 1`; fees in base units/vB with fee caps. |
| 5. Reference node | **Host Bitcoin Core 31.1 (`bitcoind`) on regtest, native chain name and HRP**. | `bitcoind` JSON-RPC on loopback only, watch-only wallet (`disable_private_keys=True`), `chain_rpc_name = "regtest"`, `hrp = "bcrt"`. |

What remains **deliberately unspecified and uninvented**: currency name/ticker,
supply schedule/issuance/burn policy, backing or redemption promise, independent
mainnet consensus/validator set, and custom wire consensus (because you chose
Bitcoin Core's native regtest consensus and native `bcrt`/`regtest` identity).
`CurrencySpec` fails closed with `unsupported_currency_spec` (HTTP 400) on
unimplemented alternatives (account model, decimals != 8, Ed25519, non-Bech32m,
smart-contract escrow model, non-1 `credit_confirmations`) or
`currency_spec_network_mismatch` on network/HRP/chain mismatches — it never
silently coerces them into Bitcoin.

### 10.2 The `ChainAdapter` protocol in code

`ChainAdapter` is a `@runtime_checkable` `typing.Protocol` in
`src/treasury/adapter.py` (mirroring `PoolSigner` in `signers.py`). Both
`BitcoindChain` and `CustomChainAdapter` satisfy `isinstance(obj, ChainAdapter)`.
`TreasuryService.__init__` accepts `chain: ChainAdapter` and `TreasuryService` /
`TreasuryHTTPServer` depend only on this surface:

* Attributes: `hrp` (`str`, matched to `ledger.network_hrp`), `network` (`str`),
  `chain_rpc_name` (`str`).
* Lifecycle / tracking: `assert_chain() -> dict` (must raise
  `TreasuryError("wrong_chain_network", status=503)` on wrong chain),
  `block_height() -> int`, `ensure_watch_wallet() -> None` (idempotent; watch-only
  wallet has `private_keys_enabled=False`),
  `track_address(address, *, label="", scan_timestamp=None) -> dict`,
  `sync_tracked_addresses(addresses_with_created_ms: dict[str, int]) -> int`.
* UTXO / prevout queries:
  `list_tracked_utxos(tracked_scripts_hex=None, *, include_unconfirmed=True) -> (list[dict], tip_height)`
  — note the **positional tuple** `(utxos, tip)` return. `utxos` must be the
  **complete current snapshot** for the tracked scripts because
  `Ledger.apply_chain_snapshot` rebuilds `pool_utxos` from it and flags missing
  non-spent/non-locked UTXOs as `unexplained_vanished_outpoints`. Each item needs
  lowercase `outpoint` (`<64 hex txid>:<vout>`), integer `value_sats` in
  `1..MAX_SATS`, lowercase `script_pubkey_hex`, and integer `confirmations >= 0`
  (plus `txid`, `vout`, `address` from `BitcoindChain`). Also
  `gettxout(txid, vout, include_mempool=True) -> dict | None` (`value_sats`,
  `script_pubkey_hex`; `None` = unspent output not found).
* Mempool & tx status: `mempool_has(txid) -> bool` (never raises on unknown txid),
  `tx_in_known_wallet(txid) -> bool`, and `tx_confirmations(txid) -> int | None`:
  `None` = unknown/absent from watch wallet and mempool, `0` = mempool unconfirmed,
  integer `>= 1` = confirmed blocks. Returning `None` vs `0` matters: recovery
  treats non-`None` as settled. Caveat: `BitcoindChain.tx_confirmations` checks
  watch-wallet `gettransaction` then mempool, so for an **off-ledger script** such
  as a standalone CSV vault script, register it via `track_address` if you want
  confirmed spends of it reported by `tx_confirmations` (or read block inclusion
  from the node directly). Negative confirmations raise `tx_conflicted` (409).
* Pre-broadcast check & broadcast: `test_mempool_accept(tx_hex) -> dict` with
  boolean `"allowed"` and `"reject_reason"`/`"reject_details"`, and
  `broadcast_tx(tx_hex, expected_txid=None) -> str` returning lowercase `txid`.
  Error classification is a security boundary in `service.py`:
  `ChainRPCError` or `TreasuryError` codes `chain_rpc_unreachable` /
  `chain_rpc_bad_json` are treated as **uncertain** (locks retained for exact
  `tx_hex` recovery, HTTP 503 `payout_outcome_uncertain`); any other
  `TreasuryError` (e.g. `broadcast_rejected`, `txid_mismatch`) is treated as a
  **definitive rejection** and triggers lock abort only after `mempool_has` and
  `tx_in_known_wallet` are both false. `txid_mismatch` is always raised before
  sending bytes to the node.
* Hardware top-up: `broadcast_signed_topup_psbt(signed_psbt_b64,
  expected_dest_scripts_hex, max_fee_sats, min_pool_sats=1) -> dict` returning
  `{"txid", "fee_sats", "pool_received_sats", "tx_total_output_sats"}` for
  `POST /admin/psbt/import-signed`. It is PSBT-shaped by design (UTXO chains only).

### 10.3 Honest boundary: where Bitcoin UTXO assumptions still live

An earlier version of this section overstated the seam by claiming nothing in
`ledger.py` or `service.py` hard-codes Bitcoin consensus into budgeting. In fact:

* Internal **budgeting** is chain-neutral integer double-entry accounting:
  `allocate`, `reclaim`, `pay_internal` and `expiry_reclaim` move integer base-unit
  balances inside SQLite (`balance_sats` >= 0, `sum(accounts) + CLEARING == 0`,
  HMAC-chained journal) without touching `chain`.
* On-chain **payout and pool accounting** in `service.py` and `ledger.py` is
  UTXO/Taproot-specific:
  * `ledger.py` restricts `network_hrp` to `("bc", "tb", "bcrt")`, requires
    `OUTPOINT_RE` (`<64hex>:<vout>`) for outpoints and change, stores account
    identity as `pubkey_xonly` / `taproot_address`, parses `tx_hex` with
    `coin.parse_tx` and checks `parsed.txid_hex() == txid` in `reserve_payout`,
    enforces `inputs - amount - fee == change` and `sum(destination_sats) == amount`,
    and bounds amounts by `MAX_SATS = 2_100_000_000_000_000` (`util.py`).
  * `service.py` builds v2 segwit `coin.Tx` inputs/outputs, estimates segwit vsize
    with 64-byte witnesses, uses `coin.DUST_LIMIT_SATS` (330), builds PSBTv0
    Taproot `tap_internal_key` fields and verifies with `psbt.verify_psbt_policy`,
    expects `change` at outpoint `f"{txid}:1"` (only change produced is output 1),
    and parses `inputs[0]["outpoint"]` as `txid:vout` during recovery.
  * `KeyStore` and `HotPoolSigner` are secp256k1/BIP-340-only and statement
    attestation (`/v1/attest`) signs BIP-340 Schnorr digests.
* Therefore `CustomChainAdapter` (8-decimal UTXO, BIP-340 + Bech32m, Bitcoin
  Script CSV/CLTV) fits **without** refactoring `Ledger` or the payout planner.
  A future account/nonce model, non-Bitcoin tx format, or non-secp256k1 curve would
  additionally need a payout-planner/custody abstraction (or to run purely on
  internal `pay_internal` double-entry units with an external bridge), never fake
  `<txid>:<nonce>` outpoints.

### 10.4 `CustomChainAdapter` and CSV vault bridge

`CustomChainAdapter` (`src/treasury/adapter.py`) composes a `BitcoindChain`
transport (loopback-only `http://` RPC, cookie or user/password auth, `Decimal`
exact sat decoding, watch-only wallet `treasury-watch` or configured name) and
adds adapter-boundary validation:

* `assert_chain()` cross-checks node `chain` against `spec.chain_rpc_name`; the
  constructor also cross-checks `backend.network`, `backend.hrp` and
  `backend.chain_rpc_name` against `CurrencySpec` before any operation.
* `track_address` validates HRP and script locally first, raising typed
  `TreasuryError("wrong_network_address" | "bad_address", status=400)` rather than
  leaking `ValueError`. `list_tracked_utxos` and `gettxout` validate every
  returned outpoint/value/script/confirmation shape so malformed node data fails
  closed (`chain_value_invalid`) before touching `Ledger`.
* `test_mempool_accept` / `broadcast_tx` validate transaction hex decoding and
  verify local `txid` against `expected_txid` before RPC broadcast; a confirmed
  identical tx or already-in-mempool identical tx is treated as idempotent
  success only after confirming presence on node.

For Bitcoin Script CSV clawback vaults (NUMS internal key + `<lock_blocks>
OP_CHECKSEQUENCEVERIFY OP_DROP <xonly> OP_CHECKSIG` tapscript leaf, `hrp` from
`spec`):

* `plan_csv_vault_spend(...)` verifies the live UTXO via `gettxout` (rejecting
  spent or wrong-script outpoints), checks sequence (`lock_blocks <= sequence <=
  65535`, i.e. block-based relative lock with disable/time flags clear) and
  optional `max_fee_sats` cap, and computes the BIP-341
  script-path digest itself with `SIGHASH_DEFAULT` and `leaf_hash` of the CSV
  leaf. Callers never supply a digest to sign (matching the research document's
  `Signer` rule). It also returns the exact script-path `vsize` (computed with a
  64-byte signature witness) for fee-rate checks.
* `sign_csv_vault_with_keystore(plan, *, keystore, account_id, pubkey_xonly_hex,
  enc_key, expected_destination_address, max_fee_sats)` takes the caller's
  **trusted intent** independently of plan fields (like
  `HotPoolSigner.sign_pool_psbt(..., destination_sats, max_fee_sats)`). It runs
  ALL checks **before** calling `keystore.sign_schnorr`:
  1. `_assert_plan_unchanged` re-derives the canonical single-leaf CSV vault from
     `(pubkey_xonly, lock_blocks)` and requires `plan.vault` to equal it (so a
     non-CSV or multi-leaf substituted leaf is rejected), validates strict
     types/ranges on every field, verifies live `gettxout` is unspent and matches
     the vault script, and rebuilds the expected unsigned `coin.Tx` and sighash
     from live prevout value + validated fields (not self-referential metadata).
  2. Independent policy checks compare the plan's destination script to
     `expected_destination_address` (`vault_destination_mismatch` 400) and fee
     to `max_fee_sats` (`fee_cap_exceeded` 400), then check
     `pubkey_xonly_hex` matches the vault leaf pubkey (`vault_key_owner_mismatch` 403).
  Only then does `keystore.sign_schnorr` run, followed by
  `finalize_csv_vault_spend(plan, signature_64)` which repeats canonical plan/UTXO
  validation and verifies the BIP-340 signature before returning `tx_hex`.
  `finalize_csv_vault_spend` can also be called directly with an external or
  hardware BIP-340 signature over `plan.sighash_digest` (the external signer is
  responsible for its own destination/fee policy before signing). Either way,
  run `test_mempool_accept` / `broadcast_tx` before relying on a transaction —
  node policy (e.g. dust limits) and consensus remain the final oracle.
* For `CustomChainAdapter`, `TreasuryService.health()` (and `GET /v1/health`)
  also includes a `"currency"` metadata object (`spec`, `unit_label`,
  `base_decimals`, `credit_confirmations`, `decimals`, `curve`). Default
  `BitcoindChain` has no `currency_metadata()` so default `health()` output is
  unchanged.

### 10.5 CLI flags, tests, and local limit fix

Default daemon behavior is unchanged: `--chain-adapter` defaults to `"bitcoin"`
(`BitcoindChain`). To run `treasuryd` with `CustomChainAdapter` on regtest:

```sh
bin/treasuryctl init --db /tmp/treasury.db \
  --generate-master-key /tmp/treasury-master.key \
  --out-admin-token-file /tmp/treasury-admin.tok --network regtest

bin/treasuryd serve --db /tmp/treasury.db \
  --master-key-file /tmp/treasury-master.key \
  --socket /tmp/treasury-custom.sock --allow-tmp-socket \
  --network regtest --chain-adapter custom --currency-unit-label unit \
  --rpc-port 18443 --rpc-user USER --rpc-password PASS \
  --watch-wallet treasury-watch-custom
```

(`--chain-adapter` / `TREASURY_CHAIN_ADAPTER` selects the adapter;
`--currency-unit-label` / `TREASURY_CURRENCY_UNIT_LABEL` is display-only
metadata — amounts and caps remain integer base units.)

Live tests mirror `test_treasury_regtest.py` (private loopback `bitcoind` with
`-listen=0 -dnsseed=0 -natpmp=0 -discover=0`, stdout/stderr to `DEVNULL`, unique
watch wallet per test, node stopped and datadir deleted in teardown — run the
whole test tree in **one** Python invocation because `/tmp` is a fresh tmpfs per
bash sandbox):

```sh
PYTHONPATH=src /usr/bin/python3 -m unittest discover -s src -p 'test_treasury_chain_adapter.py' -v
PYTHONPATH=src /usr/bin/python3 -m unittest discover -s src -p 'test_treasury_*.py'
(cd dsh/plugins/dsh-treasury && node --test)
```

`test_treasury_chain_adapter.py` has 21 tests (13 offline unit/contract/policy
tests, 7 live regtest tests through `TreasuryService` and UDS HTTP, 1 spawned
`bin/treasuryd --chain-adapter custom` + `treasuryctl` + `SIGTERM` test), with
**0 skips** when `bitcoind` is present (as on this host, Nix `bitcoin-31.1`). The
offline tests cover signature parity of `ChainAdapter` vs `BitcoindChain` and
`CustomChainAdapter` via `inspect.signature`, exact context-free conversion
under corrupted `getcontext().prec` and extreme exponents, malformed backend
outputs, broadcast error taxonomy pass-through, factory default parity, and
vault policy attacks proving `KeyStore.sign_schnorr` is called **zero times**
on forged destinations, non-CSV/multi-leaf leaves, opaque digests, spent
outpoints, or malformed fields.

On real Core 31.1 regtest consensus, the live tests prove: 0-conf deposits are
surplus-only until 1 confirmation then credited once; BIP-340 Schnorr PSBT payouts
through `pending_approval` and direct auto-withdrawal (including `amount ==
auto_limit` executing and `amount == auto_limit + 1` pending); CSV pre-maturity
`non-BIP68-final` rejection, BIP-68 disable-flag script `Locktime requirement not
satisfied` rejection, wrong-leaf-key script failure after maturity, mature dust
policy rejection (vs `non-BIP68-final` pre-maturity), and mature acceptance +
block inclusion; BIP-125 RBF replacement policy for unconfirmed spends vs
confirmed double-spend rejection; transport-uncertainty recovery broadcasting
exact `tx_hex`; and PSBT top-up spoof rejection. With these 21 new tests plus the
99 treasury tests on `master` after PR #292 (including its review regression
tests), the full treasury Python suite on this merged branch is **120 tests, OK,
0 skipped**, and the plugin JS suite remains **29 tests, 29 pass**.

One pre-existing lookup bug in PR #292 was fixed on this branch and independently
landed on `master` via PR #292 review commit `c50f1f8`: `service.py`
`pay_external_request` previously read `auto_external_limit_sats` from
`ledger.get_account(...)`, which returns raw SQLite columns
(`max_external_auto_sats`), so `max_external_auto_sats` limits set via
`/admin/limits` were silently ignored (always treated as 0). The lookup now
accepts either key (identical resolution on both branches); default remains `0`
(human approval required unless an admin explicitly raises the limit).

### 10.6 Reconciliation with the crypto research document

Full mapping between PR #293's `docs/research/crypto-wallet-integration.md`
([PR #293](https://github.com/kiraboshi/agent-native-os/pull/293),
`CurrencyBackend` = `ValueBackend` + `SettlementAdapter`, §9.4 gold-standard
preimage rule, §11.3 Blueprint C, §13.2 `AGW` envelope, §17.2 treasury mapping,
and Appendix A worksheet) and this adapter is written in
[`docs/research/treasury-chain-adapter-reconciliation.md`](research/treasury-chain-adapter-reconciliation.md).
The short version: `treasuryd` remains the single ledger of record for the UTXO
asset pool; `SettlementAdapter` maps to `ChainAdapter` and `ValueBackend`'s
internal bookkeeping maps to `Ledger`; `AGW` remains an illustrative off-chain
envelope (not consensus and not user-chosen); and account/off-chain/mint-burn
models must not be forced through UTXO pool accounting.
