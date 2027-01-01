# Offline verification fixtures for `docs/research/crypto-wallet-integration.md`

Everything here is self-contained and read-only against real external chains (no network sockets
outside a temporary Unix socket for PG/mock tests; no live token transfers; no package installs).
The x402 live-spec check and the document external-link check are **opt-in** network modes and are never
run by default.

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

- `--external-links` — also perform live HTTP GET checks on all external citation URLs (retries `429`
  sequentially; fails on 404/410/5xx/timeouts or unexpected 401/403; allows only known auth/bot-gated API
  endpoints to return 401/403) and verify live `scheme_exact_evm.md` SHA-256 and vector elements.
- `--sync-embedded` — refresh the 12 embedded Markdown blocks from fixture files first, then verify.
- `--skip-execution` — run only static document/link/byte-consistency checks (no Node/Dune/PostgreSQL).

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
