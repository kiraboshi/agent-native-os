# Offline verification fixtures for `docs/research/crypto-wallet-integration.md`

Everything here is self-contained and read-only against real external chains (no network sockets
outside a temporary Unix socket for PG/mock tests; no live token transfers; no package installs).
The x402 live-spec check and the document external-link check are **opt-in** network modes and are never
run by default.

## Document scope and canonical neighbours

These fixtures verify the research/prototype contracts in
[`docs/research/crypto-wallet-integration.md`](../../crypto-wallet-integration.md).
They do **not** implement or talk to the shipped bank daemon. Canonical contracts:

- Shipped bank (`treasuryd`, `ChainAdapter`, `/v1/pay`, approvals):
  [`docs/treasury-bank.md`](../../../treasury-bank.md).
- Shipped DSH bank tools (`treasury_balance`, `treasury_overview`,
  `treasury_allocate`, `treasury_pay`, `treasury_attest`):
  [`dsh/plugins/dsh-treasury/README.md`](../../../../dsh/plugins/dsh-treasury/README.md).
- Cross-track landing plan and merged PR stack record:
  [research section 16.5](../../crypto-wallet-integration.md#165-canonical-post-stack-landing-plan-and-merged-pr-record).

The master verifier `verify_research_doc.py` runs all fixture suites below plus
Markdown extraction of the 12 embedded blocks **and** static cross-document
consistency checks across the canonical docs, their links/anchors, the
`ChainAdapter` surface, and Appendix A's answer-status partition. It still **does
not** run `src/` treasury Python or `dsh/plugins/dsh-treasury` JS suites — run
those with the commands in `docs/treasury-bank.md` section 8.

## Components

- `js/` — tested official-DSH `defineTool` wrappers, monotonic policy guards, closed-key DTO
  projections, payment tool with bounded abort signal `ctx.approval.request`, Unix-socket HTTP JSON
  client & snake_case wire adapter, and a toy in-memory `walletd` mock server for tests.
- `ocaml/` — compiled OCaml 5.4 money/accounting/binary-preimage core and abstract `Approval.proof`
  witness FSM (`proof` constructor hidden in `.mli`). Compiles real `Digestif.SHA256` and
  `Digestif.KECCAK_256`; tests include x402/EIP-3009 vectors.
- `sql/` — PostgreSQL finance & budget isolation schema (`schema.sql`) and concurrency/invariant
  verification runner (`sql/run_pg_verify.py`).
- `run_reference_tests.py` — runs the **JS (11 tests) and OCaml (31 assertions + 1 positive / 2 negative
  compiler shield tests)** suites. PostgreSQL is verified separately below or by the master verifier.

The Markdown document also embeds **12** of these files verbatim under `<!-- FIXTURE: <relative-path> -->`
markers (the 5 runtime JS modules, 5 OCaml `lib/` `.ml`/`.mli` files, `ocaml/test/test_wallet_core.ml`, and
`sql/schema.sql`). Test/dune harness files are kept in this directory rather than duplicated into prose.
Fixture files are the source of truth: after editing one, run the `--sync-embedded` command below to update
the Markdown blocks, then run verification without flags to confirm byte identity.
The 12 embedded blocks are **5 runtime JS modules** (`guard.mjs`, `tool-schemas.mjs`,
`tools.mjs`, `http-uds-json.mjs`, `wire-transport.mjs`), **5 OCaml `lib/` files**
(`wallet_core.mli/.ml`, `approval.mli/.ml`, `core.ml`), `ocaml/test/test_wallet_core.ml`,
and `sql/schema.sql`. The JS test files (`verify.test.mjs`, `wire-e2e.test.mjs`) are
**harness files** staged alongside the extracted blocks — they are not embedded
verbatim in the Markdown.

## Master verification (recommended)

From the repository root:

```sh
python3 -B docs/research/fixtures/verify_research_doc.py
```

This single command checks prose/Unicode/NFC/HTML-marker/draft-keyword gates, CommonMark fence and
inline-code-span pairing, GFM table pipe escaping, H2/H3 numbering and internal `§` cross-references,
local links and frontmatter `doc:` links, repo `file:line` citation bounds and spot checks, the AGW 18-field
layout table and 195-byte body hex, **byte identity of all 12 embedded blocks**, and then **extracts those
12 blocks from the Markdown into a fresh temporary staging tree and executes them there** (JS tests, OCaml
build/test/compiler shield, and PostgreSQL checks). It also compares the document's `Verbatim observed
summary` block line-by-line against real PostgreSQL runner stdout (with all lines exact except the
scheduling-dependent `PASS 2` `split=(a,b)` token, which is normalized to a canonical token for membership
comparison while `a + b = 7` is explicitly asserted on the actual runner's `PASS 2` line), runs canonical
`run_reference_tests.py`, custom-coin OpenSSL vectors, x402 EIP-191/secp256k1 vector recovery, and the
bwrap mount reproducer, and asserts no `_build` / `__pycache__` / `.pyc` artifacts remain under fixtures.

Flags:

- `--external-links` — also perform live HTTP GET checks on external citation URLs from the research
  document and treasury companion docs (excluding unrelated root README links and URLs inside inline code
  spans; retries `429` sequentially; fails on 404/410/5xx/timeouts or unexpected 401/403; allows only known
  auth/bot-gated API endpoints to return 401/403), assert all four stack PR URLs (#292/#293/#294/#296) return
  HTTP 200, and verify live `scheme_exact_evm.md` SHA-256 and vector elements.
- `--run-walkthrough` — additionally extract the self-contained Option 2 bash block from
  `docs/treasury-bank.md` section 8 and execute it on private live regtest for both `--chain-adapter bitcoin`
  and `--chain-adapter custom`, asserting exact full-reserve solvency, no `tok_` string in stdout, and that
  each run's temp directory is deleted after clean shutdown.
- `--sync-embedded` — refresh the 12 embedded Markdown blocks from fixture files first, then verify.
- `--skip-execution` — run only static document/link/cross-document consistency and byte-identity checks
  (no Node/Dune/PostgreSQL execution; still enforces zero `_build`/`__pycache__`/`.pyc` under fixtures).

## Prototype mock `walletd` HTTP wire contract (not `treasuryd`)

`js/wire-transport.mjs` (`createUnixWalletTransport`) and `js/tools.mjs` implement
a **prototype** contract against `js/mock-walletd.mjs` (in-memory toy store with
fixed test token `good-worker-token` in tests; never move real value):

- **Routes called on the wire:**
  - `POST /v1/quotes` with snake_case JSON body keys `network`, `asset`, `pay_to`,
    `amount_atomic` (**decimal string**, e.g. `"1500000"` = 1.5 USDC at 6 decimals),
    and optional `resource_url` (mock rejects any other key with HTTP 400
    `UNKNOWN_REQUEST_FIELD`).
  - `GET /v1/quotes/<quote_id>` (`quote_id` matching `^[A-Za-z0-9_-]{1,64}$`).
  - `POST /v1/quotes/<quote_id>/execute` with body `{ "expected_quote_digest": "<64 hex>" }`
    (mock requires exactly that one key matching stored `quote_digest`, else HTTP 409).
- **Wire response vs JS return shape:** `walletd` wire JSON is snake_case
  (`quote_id`, `quote_digest`, `expires_at`, `requires_human_review`, `network`,
  `asset`, `pay_to`, `amount_atomic`, `formatted_amount`, `state`,
  `transaction_hash`). `toInternalQuote` maps quote reads to a mixed JS object
  (`quoteId`, `quoteDigest`, `expiresAt`, `requiresHumanReview`, `network`,
  `payTo`, `amount_atomic`, `formattedAmount`), and `executeQuote` returns a small
  camelCase status object `{ quoteId, state, txHash }`.
- **Ambiguous execute failures (`executeQuote` only):** after dispatch, deadline
  timeouts, socket/transport drops, malformed/oversized replies, and HTTP `5xx`
  return `{ quoteId, state: 'RECONCILING', txHash: '' }` so callers reconcile by
  `quoteId` without double-paying (tested with socket drop after mock settlement
  reconciling to `SETTLED` with `broadcasts == 1`, and HTTP `503`). Definitive HTTP
  `4xx` rejections and pre-dispatch/caller aborts (`ABORTED_BEFORE_SEND`,
  `WALLET_CALL_ABORTED`, bad socket path, bad quote id) still throw. `createQuote`
  and `getQuote` do not convert errors to `RECONCILING`.
- **Not wire-compatible with `treasuryd`:** pointing this transport unmodified at
  `treasuryd` fails on its very first call — `treasuryd` has no `/v1/quotes` route
  and returns **HTTP 404 `not_found`** (`src/treasury/server.py:471`). Even if a
  caller rewrote the path to `POST /v1/pay` without translating the DTO,
  `amount_atomic` / `pay_to` / `resource_url` would hit `treasuryd`'s closed-key
  and strict-integer `amount_sats` checks (**HTTP 400**). `treasuryd` uses durable
  server-side admin `authorizations` for approvals, not mock quote digests plus
  DSH `ctx.approval` tickets. Any future `paid_fetch` bridge must translate
  verified quotes into `treasuryd` requests and approvals explicitly.

## Individual component commands

Run from the repository root:

```sh
# 1. JS (11 tests) + OCaml (31 assertions) + compiler shield (1 pos + 2 neg), then dune clean:
python3 -B docs/research/fixtures/wallet-reference-prototype/run_reference_tests.py

# 2. PostgreSQL 5 concurrency/invariant test groups on an isolated Unix-socket-only server:
python3 -B docs/research/fixtures/wallet-reference-prototype/sql/run_pg_verify.py

# 3. Custom coin format/SLIP-0010/Bech32m/Base58/AGW Ed25519 vectors (Python stdlib + openssl CLI):
python3 -B docs/research/fixtures/verify_custom_coin_vectors.py

# 4. x402 transaction-proof vector (pure Python Keccak-256, SHA-256, EIP-191, secp256k1 ECDSA recovery):
python3 -B docs/research/fixtures/verify_x402_vector.py
# Add --check-live-spec to also fetch spec_url and check spec_sha256 + published vector elements.

# 5. Synthetic bwrap mount-ordering reproducer (uses ONLY its own temp toy files, never real cells):
python3 -B docs/research/fixtures/repro_sibling_mount_visibility.py
python3 -B docs/research/fixtures/repro_sibling_mount_visibility.py --require-hidden
```

Running Node tests directly (without the Python runner):

```sh
node --test \
  docs/research/fixtures/wallet-reference-prototype/js/verify.test.mjs \
  docs/research/fixtures/wallet-reference-prototype/js/wire-e2e.test.mjs
```

## Prerequisites and environment overrides

| Dependency | Default on research host | Override / notes |
|---|---|---|
| Node.js | `v24.24.0` on `PATH` (uses built-in `node --test`) | Any Node 20+ with ESM support |
| `@deepseek-ai/dsh-tools` | Resolved by test files' default nested install path under `@deepseek-ai/dsh` (installed `0.3.0-rc.5`) | Set `DSH_TOOLS_ENTRY` to a full `file://` URL pointing directly at `@deepseek-ai/dsh-tools/lib/index.js` |
| OCaml 5.4 + dune + digestif + eqaf | `OCAML_ENV_ROOT` defaults to `/nix/store/y4vrfcy8c43nkg8wdvjh4fd8s8pg977x-ocaml-env` | Set `OCAML_ENV_ROOT=/nix/store/<...>-ocaml-env` on another host with a compatible Nix env |
| PostgreSQL 17 binaries (`initdb`, `postgres`, `pg_ctl`, `psql`) | `PG_BIN_DIR` defaults to `/nix/store/3hkywg3jivjsv3a5a1my2rd1xlbhnm00-postgresql-17.12/bin` | Set `PG_BIN_DIR=/path/to/postgres/bin` |
| OpenSSL CLI | `openssl` on `PATH` (3.5.9 on research host) | Required by `verify_custom_coin_vectors.py` |
| bubblewrap (`bwrap`) | `bwrap` on `PATH` (0.12.0 on research host) | `repro_sibling_mount_visibility.py` prints `SKIP` and exits 0 if missing; the master verifier asserts the `ABSENT` output whenever `bwrap` is present |
| `curl` | `/usr/bin/curl` | Needed only for `--external-links` |

**Important `DSH_TOOLS_ENTRY` note:** do **not** compute it as `file://$(npm root)/@deepseek-ai/dsh-tools/lib/index.js`
— on this host DSH's packages live nested inside `@deepseek-ai/dsh/node_modules/`, not at a flat top-level
`node_modules/` directory. On the research host omitting `DSH_TOOLS_ENTRY` uses the correct nested default.
If overriding on another machine, use the full path, e.g.:

```sh
export DSH_TOOLS_ENTRY="file:///path/to/runtime/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-tools/lib/index.js"
```

## Safety and cleanup properties

- `sql/run_pg_verify.py` creates a temporary directory under `/tmp` with mode `0700`, runs `initdb` with
  UTF8 and `--no-locale`, starts `postgres` with `-h ''` (empty `listen_addresses` -> **zero TCP listeners**,
  actively probed on `127.0.0.1:28543`) and a Unix socket inside the `0700` temp dir, and always stops the
  server (`pg_ctl stop -m immediate`) and deletes the directory in `finally`.
- OCaml dune builds run with `DUNE_CACHE=disabled`, `OCAMLLIB` unset, and `dune clean` at the end of the runner.
- All scripts run without creating `.pyc`/`__pycache__` files when invoked with `python3 -B` (which the master
  verifier enforces via `-B`), and the master verifier fails if any build/cache artifact remains under
  `docs/research/fixtures/`.
- No private keys, seed phrases, or real tokens are read or printed; cryptographic vector fixtures contain
  only public test-only vectors (`scalar = 1` for the x402 vector and published SLIP-0010 test vectors).

## Legacy scratch cleanup reference (operator-run, outside git)

This section documents leftover untracked directories from two **completed or
stalled sessions** for the human/operator to clean up on the host. None of these
paths are part of git; this repository's verifier never touches them. Per
`AGENTS.md` ("never edit files in another agent's worktree"), sessions working in
other worktrees deliberately left them in place, and the reconciling session's
sandbox also mounts paths outside its own worktree read-only.

### A. Legacy research worktree `lead-crypto-wallet-research` (dead session `47d3891b`)

Exact path:
`/home/kirakira/code/agent-native-os/.agents/worktrees/lead-crypto-wallet-research`
(branch `lead/crypto-wallet-research` at `ab5ccc1`, 0 commits ahead of
`origin/master`, 0 tracked modifications, **194 untracked files, ~6.76 MiB logical**).
Session `session-47d3891b-2957-47ed-84ff-6408e39abc17` is persisted/dead (three
`max-tokens` turn endings, last event `seq=2075`, `session.lock` nonblocking
exclusive `flock` succeeded 3/3 in a read-only audit). Secrets scans found **0**
private keys, tokens, or `.tok` files in these scratch directories.

The seven untracked scratch directories and why they are redundant or raw notes:

| Directory | Contents and supersession |
|---|---|
| `.docbuild/` | Assembler scripts (`common.py`, `part_a.py`, `part_b.py`, `run.py`) + `.pyc`. Running `part_a` then `part_b` then `run.resolve_directives`/`fix_urls_and_refs` in memory reproduces the legacy worktree's untracked 3,263-line document **byte-for-byte**. Superseded by merged `docs/research/crypto-wallet-integration.md` and `--sync-embedded`. |
| `.frags/` | 33 intermediate Markdown fragments (~522 KB) consumed by `.docbuild` to produce that pre-cleanup document (still containing all 23 garble phrases later blocklisted). Fully superseded. |
| `.js-verify/` | 8 early JS modules (~32 KB); 6 byte-identical to fixture files and 2 older test iterations. Superseded by `js/` (now 11 tests after PR #296). |
| `.ocaml-check/` | One Keccak smoke-test `.ml` + compiled `.cmi`/`.cmx`/`.o` artifacts (~7 KB). Superseded by `ocaml/test/test_wallet_core.ml`. |
| `.ocaml-verify/` | Early Dune workspace (~2.05 MB, mostly `_build/`). Its extra `legit_caller.ml` / `attacker_fake.ml` / `attacker_fake2.ml` compiler-shield probes are regenerated inline in a temp dir by merged `run_reference_tests.py` (`good_mod.ml`, `bad_rec.ml`, `bad_str.ml`). |
| `.research-scratch/` | Cached public web downloads (~2.37 MB: statutes, IETF/x402/MPP/AP2 specs, Circle Solidity/OpenAPI JSON). No original code and 0 secret-pattern hits. |
| `.session-recovered/` | Recovered long-form subagent drafts (~1.0 MB file bytes, **~878.6 KB deduplicated across 6 distinct reports**; one file is a byte-identical duplicate of another). They are raw independent-prose drafts, not verbatim sources of `.frags`; deep factual uniqueness was not exhaustively audited. Archive before deleting rather than committing raw 1 MB drafts into `docs/`. |

Outside those seven directories, untracked `docs/research/crypto-wallet-integration.md`
(531,877 B, 3,263 lines, SHA-256 prefix `29bf380b18cc085a`) and
`docs/research/fixtures/` (25 source files + 1 `.pyc`) are **100% superseded** by
merged PRs #293 and #296: 17/25 fixture sources are byte-identical and the 8
differing ones are strictly older (wrong `"10000"` USDC text, wrong EIP-55
checksum casing, cross-asset journal sum hole, missing `RECONCILING` execute
handling and fault-injection tests). The untracked file
`docs/crypto-wallet-agent-payments-research.md` (446 KB, 1,098 lines) is an
**unfinished subagent survey** ending at a raw section-3 HTML anchor comment; its
topic coverage is subsumed by merged sections 3–4, with only marginal extra vendor
URLs (Privy `agents.privy.io` sandbox token TTL notes, GCP KMS algorithm doc link,
Coinbase AgentKit links) not carried verbatim. Archive it if you want zero loss.

**Archive-first operator cleanup (run on the host from any shell, not inside an
agent's foreign worktree):**

```sh
set -euo pipefail
MAIN=/home/kirakira/code/agent-native-os
LCR="$MAIN/.agents/worktrees/lead-crypto-wallet-research"

# 1. Verify exact target is the expected registered worktree and has 0 own commits.
git -C "$MAIN" worktree list --porcelain | grep -F "worktree $LCR"
test "$(git -C "$LCR" rev-parse --abbrev-ref HEAD)" = "lead/crypto-wallet-research"
test "$(git -C "$LCR" rev-list --count origin/master..lead/crypto-wallet-research)" = "0"
git -C "$MAIN" merge-base --is-ancestor lead/crypto-wallet-research origin/master

# 2. Optional host-wide open-file check outside sandbox PID namespaces (sudo if desired):
# sudo lsof +D "$LCR"

# 3. Archive unique raw reports + survey (and optionally all 194 untracked files) to home dir:
STAMP=$(date +%Y%m%d-%H%M%S)
tar -C "$LCR" -czf "$HOME/lead-crypto-research-notes-$STAMP.tar.gz" \
  .session-recovered docs/crypto-wallet-agent-payments-research.md
git -C "$LCR" ls-files -z --others --exclude-standard \
  | tar -C "$LCR" --null -czf "$HOME/lead-crypto-research-all-untracked-$STAMP.tar.gz" -T -

# 4. Remove the registered worktree and its 0-ahead local branch (only after archive succeeds):
git -C "$MAIN" worktree remove --force "$LCR"
git -C "$MAIN" branch -d lead/crypto-wallet-research
```

### B. Treasury E2E evidence worktree and orphan directory shells (session `b8ad31a2`)

- **Registered nested worktree still owned by an open/cached DSH session — do not
  delete from another session.** Path:
  `/home/kirakira/code/agent-native-os/.agents/worktrees/lead-treasury-bank/.agents/worktrees/sg-bb0e010c-07274e`
  (branch `sg-bb0e010c-07274e` at `8dd837e`, 0 commits ahead of `origin/master`).
  Its sole untracked entry is `.e2e-run/` (**51 files, 104,267 B logical, mode
  `0600`**): `REPORT.md`, `supervisor.py`, `btc.py`, `env.sh` (paths/IDs/regtest
  addresses only), and 44+ JSON/stdout evidence artifacts from the 2027-01-01
  regtest allocation-and-spend E2E. Independent audit verified **0** `*.tok`,
  `master.key`, `.pem`, `wallet.dat`, or cookie files anywhere in that tree and
  **0** raw token leaks in those 51 files; `99-shutdown.json` shows `treasuryd` and
  `bitcoind` exited `0` and RPC/bridge/mock ports refuse connections. However,
  host DSH still holds `session.lock` `flock` for session
  `session-b8ad31a2-4540-4709-971f-477956020498` (turn 3 completed cleanly at
  `2027-01-01T15:14:51+11:00`; process is idle/cached, not mid-turn). **Coordinate
  with that session or close it in the UI first.** Then archive and remove from a
  shell:

  ```sh
  set -euo pipefail
  MAIN=/home/kirakira/code/agent-native-os
  NEST="$MAIN/.agents/worktrees/lead-treasury-bank/.agents/worktrees/sg-bb0e010c-07274e"
  # After confirming session b8ad31a2 is closed and no longer holds session.lock:
  tar -C "$NEST" -czf "$HOME/treasury-e2e-evidence-$(date +%Y%m%d-%H%M%S).tar.gz" .e2e-run
  git -C "$MAIN" worktree remove --force "$NEST"
  git -C "$MAIN" branch -d sg-bb0e010c-07274e
  ```

- **Unregistered orphaned directories (`.git` metadata already removed; `git -C`
  fails with `rc=128`):**
  `/home/kirakira/code/agent-native-os/.agents/worktrees/lead-treasury-bank` (outer
  directory) and its nested
  `.../lead-treasury-bank/.agents/worktrees/sg-25cf60ac-fdd7cf`. Local branch
  `lead-treasury-bank` (hyphen — **not** PR #292's merged `lead/treasury-bank`
  slash branch) points at `ab5ccc1` with 0 commits ahead of `origin/master`.
  **Order matters:** the outer directory *contains* the still-registered nested
  `sg-bb0e010c-07274e` worktree above — never `rm -rf` the outer directory before
  removing the nested worktree through `git worktree remove`, or git's worktree
  admin state will be orphaned. After the nested removal, inspect the outer
  directory's non-PR files (`.tmp/` plus `README.md` and `flake.nix` with later
  timestamps than its checkout) before deleting leftover shells by exact absolute
  path, and optionally clean the 0-ahead hyphen branch with `git branch -d
  lead-treasury-bank` from the main checkout.
