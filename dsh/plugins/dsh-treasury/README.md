# @local/dsh-treasury

Native DSH tools for an agent session's own **Treasury bank account** on
`treasuryd` in `agent-native-os`. Canonical bank/HTTP/approval contracts are in
[`docs/treasury-bank.md`](../../../docs/treasury-bank.md); cross-track currency
questions and landing order live in
[`docs/research/crypto-wallet-integration.md`](../../../docs/research/crypto-wallet-integration.md).

In the Treasury model, the hardware wallet is the physical root reserve vault.
Above it, `treasuryd` maintains a tree of agent bank accounts: each account has
its own capped budget, its own `available_sats` / `reserved_sats`, limits, TTL and
downstream child accounts. A parent agent can fund a direct child account from
its own `available_sats` (`treasury_allocate`) — the recursion primitive — while
`treasuryd` resolves account identity and authority strictly from the bearer
token.

## What it registers

- Tools: `treasury_balance`, `treasury_overview`, `treasury_allocate`,
  `treasury_pay`, `treasury_attest` (via `ctx.tools.register`).
- Monotonic `ctx.tools.guard` (when `ctx.tools.guard` exists): denies any
  `treasury_*` call whose `exec.arguments` contains keys outside that tool's
  exact allowed DTO (including `account_id`, `principal_id`, `role`,
  `change_address`, `max_fee_sats`, `sign_digest`, `raw_digest`, `private_key`).
  Denial protocol matches `@local/dsh-knowledge`:
  `{ reason, info: { name: 'TreasuryArgumentDenied', code: 'bad_request' } }`.
  Tool bodies repeat all validation independently, so calls are still rejected
  cleanly even if no guard service is present.
- System prompt section `treasury` (`<treasury_service>...</treasury_service>`)
  via `ctx.systemPrompt.section(...)`.

Cordis entrypoint exports match `@local/dsh-knowledge`: named `name`, `inject`
(`['tools', 'systemPrompt']`), `apply`, plus a default export
`{ name, inject, apply }` so both namespace loading and `exports.default ?? exports`
loaders apply the same plugin exactly once.

## Configuration

Bundle patch (`dsh.bundle.patch` in `package.json` -> `cordis.patch.yml`):

```yaml
- insert:
    - id: treasury
      name: '@local/dsh-treasury'
      config:
        serviceUrl: unix:/run/agent-native-os/treasury/treasury.sock
        tokenEnv: TREASURY_ACCOUNT_TOKEN
        maxResultBytes: 32768
        timeoutMs: 20000
        allowTmpSocket: false
```

| Key | Default | Meaning |
| --- | --- | --- |
| `serviceUrl` | `unix:/run/agent-native-os/treasury/treasury.sock` | `unix:<absolute path>` or loopback `http://127.0.0.1:<port>` / `http://localhost:<port>`. |
| `tokenEnv` | `TREASURY_ACCOUNT_TOKEN` | **Environment variable NAME** holding the account bearer token. Must match `^[A-Za-z_][A-Za-z0-9_]*$`. The token VALUE is never read from config. |
| `maxResultBytes` | `32768` | Positive integer cap on HTTP response body bytes. Exceeding it destroys the response and returns `treasury_response_too_large`. |
| `timeoutMs` | `20000` | Positive integer request timeout in ms. On timeout the socket is aborted/destroyed cleanly and the tool returns `treasury_timeout` (never retries itself). |
| `allowTmpSocket` | `false` | When `false`, `serviceUrl` Unix paths under `/tmp` or `/var/tmp` are rejected at config load (`TypeError`). Tests/dev may set `true`. |

Invalid config throws `TypeError` during `apply` (plugin fails to load cleanly
rather than running with unsafe transport or config).

### `serviceUrl` validation rules

- `unix:<path>`: `<path>` must start with `/`, must not be `/`, must not contain
  NUL, `.` or `..` segments, trailing slashes, redundant slashes or exceed 100
  UTF-8 bytes (SUN_LEN safety margin). Under `/tmp` or `/var/tmp` requires
  explicit `allowTmpSocket: true`.
- `http://`: hostname must be `127.0.0.1` or `localhost` after URL parsing.
  Non-loopback HTTP (`http://0.0.0.0:...`, `http://192.168.x.x:...`, DNS names),
  `https://` (unsupported), other schemes (`ftp:`), embedded userinfo
  credentials, and path prefixes/query/fragments are rejected with `TypeError`.
- Transport is HTTP/1.1 via `node:http` with `socketPath` for `unix:` URLs and
  `{ host, port }` for loopback URLs. Every request sends:
  - `Authorization: Bearer <token>` (token read fresh from `process.env[tokenEnv]`)
  - `Content-Type: application/json`
  - `Accept: application/json`
- `account_id` is **never** sent as a query parameter, path segment or authority
  header claim. Only the `Authorization` header authenticates the account.

## How accounts get bearer tokens

Bearer tokens are provisioned **out-of-band by the operator/admin**, never minted
or returned by these tools:

- Operator admin CLI: `treasuryctl admin create-token --account-id <acct_...>
  --out-token-file <path>` and `treasuryctl admin issue-token` are **exact aliases**
  for the same command (both call `POST /admin/tokens`; `src/treasury/cli.py` maps
  both names to one handler). Passing `--out-token-file` writes the token to an
  atomic `0600` file and omits it from stdout JSON; omitting that flag prints the
  raw token to stdout (never do that where stdout is logged or read by a model).
  Account tokens are **credentials** (`tok_...`), not currency issuance.
- The operator exports the issued token into the DSH session's launch
  environment under the variable named by `tokenEnv` (default
  `TREASURY_ACCOUNT_TOKEN`). Never put token values into `cordis.patch.yml`,
  profile config files or git, and never print them.
- A child's token is **never** returned by `treasury_allocate`. A parent agent
  can fund a direct child's bank account, but cannot read or move that child's
  money or impersonate it with the parent's token.
- Above the `auto_external_limit_sats`, an external withdrawal creates a pending
  authorization that a **human operator** approves out-of-band with
  `treasuryctl admin approve <authorization_id>`.

## Tools and exact schemas

All five tools return a plain JSON object with boolean `ok`:

- Success: `{ ok: true, ...projectedFields }`
- Failure: `{ ok: false, error: { code, message } }` (never throws for expected
  validation, transport or server errors).

`parameters` and `output.schema` use only the JSON Schema keywords supported by
installed `@deepseek-ai/dsh-tools` (`type`, `oneOf`, `properties`, `required`,
`additionalProperties`, `items`, `enum`, `const`, `description`). Regex, length,
integer-safety, range and XOR constraints are enforced in local validation before
any HTTP call (`error.code === 'bad_request'`).

### 1. `treasury_balance` (read-only)

- Params: `{}` (`additionalProperties: false`; any key is `bad_request`).
- HTTP: `GET /v1/me`.
- Projection source: `result.account ?? result`.
- Output success fields: `ok: true` plus `account_id`, `label`,
  `parent_account_id`, `pubkey_xonly`, `taproot_address`, `balance_sats`,
  `reserved_sats`, `available_sats`, `status`, `per_tx_limit_sats`,
  `daily_limit_sats`, `auto_external_limit_sats`, `expires_at`, `network`.
- Render text shows `available_sats` and `balance_sats` in integer sats plus exact
  8-decimal non-exponent BTC (`sats / 10^8`) and `taproot_address` so the account
  can also be funded directly on-chain. Spendable budget is `available_sats`;
  `reserved_sats` is locked. **Unit-label caveat:** all plugin tool descriptions
  and render strings hardcode `sats` and 8-decimal `BTC` scaling. Even when
  `treasuryd` runs `--chain-adapter custom --currency-unit-label <label>`, the
  plugin never reads `/v1/health.currency.unit_label` and still prints `sats` /
  `BTC` (integer base units remain authoritative).

### 2. `treasury_overview` (read-only)

- Params: `{}` (no fields allowed).
- HTTP: `GET /v1/subtree` (never any admin endpoint).
- Output success fields: `ok: true`, `accounts` (array of objects with only
  `account_id`, `parent` — taken from `item.parent ?? item.parent_account_id` —,
  `label`, `status`, `balance_sats`, `available_sats`, `expires_at`) and
  `total_balance_sats`.

### 3. `treasury_allocate` (write — recursion primitive)

Allocates from caller's own `available_sats` to a **direct child** account.

- Allowed params (exact set):
  - `child_ref` (string `^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$`) **XOR**
    `child_account_id` (string `^acct_[0-9a-f]{32}$`) — exactly one required.
  - `amount_sats` (required positive safe integer; booleans rejected).
  - `idempotency_key` (required string `^[A-Za-z0-9._:-]{8,128}$` — never
    auto-generated or rotated by the plugin).
  - `ttl_seconds` (optional integer `60..2592000`).
  - `note` (optional string; control chars collapsed, hard-cut to 160 chars).
  - `create_missing` (optional boolean; defaults to `true` when `child_ref` is
    used).
- HTTP: `POST /v1/allocate` with snake_case body (undefined optionals omitted).
- Output success fields: `ok: true`, `to_account_id`, `child_address`,
  `balance_sats` (child new balance), `parent_balance_sats`, `transfer_id`.
- Never returns a child bearer token.

### 4. `treasury_pay` (write — internal pay, external withdraw, approved execute)

- Allowed params (exact set): `to_account_id`, `to_address`, `amount_sats`,
  `idempotency_key`, `note`, `authorization_id`.
- **Normal mode**: exactly one of `to_account_id` (`^acct_[0-9a-f]{32}$`, internal
  0-fee transfer) or `to_address` (client-side format check
  `^(bc1|tb1|bcrt1)[a-z0-9]{11,87}$` case-insensitive; server verifies network HRP
  and checksum — **BIP-173 Bech32 for witness v0** (`bc1q`/`tb1q`/`bcrt1q` P2WPKH or
  P2WSH) or **BIP-350 Bech32m for witness v1+** (`bc1p`/`bcrt1p` Taproot) — so
  `bc1q`/`bcrt1q` v0 destinations are valid external payouts too even though
  account and vault addresses are Bech32m P2TR. Server rejects wrong-network or
  bad checksums with `wrong_network_address` / `bad_address` (HTTP 400) and
  rejects paying back into any tracked pool address with
  `destination_is_pool_address` (HTTP 400); plugin surfaces each as `ok: false`), plus
  `amount_sats` (positive integer), `idempotency_key` (required), `note` (optional
  <=160 chars).
- **Approval execution mode**: `authorization_id` (`^auth_[0-9a-f]{32}$`) present
  -> ONLY `{ authorization_id, idempotency_key }` are allowed. Passing
  `amount_sats`, `to_address`, `to_account_id` or `note` with `authorization_id`
  is `bad_request` (server re-reads frozen values from the approved row).
- HTTP: `POST /v1/pay` with snake_case body.
- Output success fields: `ok: true`, `status` (`'executed'` default when server
  omits status and `txid`/`transfer_id` present; passes server `status` string),
  `transfer_id`, `authorization_id`, `intent_digest`, `amount_sats`, `fee_sats`,
  `txid`, `confirmations`, `balance_sats`, `expires_at`.
- Render text rules:
  - `status === 'pending_approval'`: explicitly states payment was NOT executed
    and instructs to await out-of-band human approval
    (`treasuryctl admin approve <authorization_id>`), never re-call with new
    fields, and then call `treasury_pay` with `{authorization_id, idempotency_key}`.
  - `txid` present with `confirmations === 0`: states exactly
    `broadcast to mempool (unconfirmed)` — never claims confirmed or settled.
  - Internal transfer without `txid`: reports executed 0-fee internal transfer
    with sats and BTC.

### 5. `treasury_attest` (read-committed statement signature)

Signs a domain-separated BIP-340 statement commitment with the account's own
daemon-held key — **not** a generic raw-hash/digest signing oracle. Never returns
a private key.

- Allowed params (exact set): `statement` (required non-empty string, max 1000
  chars — overlong rejected, never silently truncated because the signature
  commits to exact text), `amount_sats` (optional positive integer commitment),
  `purpose` (optional string max 200 chars — key name `purpose` only;
  `payee_or_purpose` is rejected).
- HTTP: `POST /v1/attest` with body `{statement, amount_sats?, purpose?}`
  (optional keys omitted when undefined).
- Output success fields: `ok: true`, `account_id`, `pubkey_xonly`, `statement`,
  `amount_sats`, `purpose`, `timestamp_unix_ms`, `nonce_hex`, `digest_hex`,
  `signature_hex`, `domain`.

## Error codes

| Code | Source | Meaning |
| --- | --- | --- |
| `bad_request` | Plugin local validation | Extra/forbidden field, XOR violation, bad type (including boolean `amount_sats`), bad regex or range. Zero HTTP sent. |
| `token_missing` | Plugin token lookup | `process.env[tokenEnv]` unset/blank. Zero HTTP sent. |
| `token_invalid` | Plugin token lookup | Token contains whitespace/control characters. Zero HTTP sent. |
| `treasury_timeout` | Transport timeout | No response within `timeoutMs`; socket aborted. For writes: outcome UNKNOWN — check balance and retry only with the SAME `idempotency_key`. |
| `treasury_aborted` | Caller `exec.signal` | Tool execution cancelled by harness/operator. |
| `treasury_unreachable` | Network/socket error | `ECONNREFUSED`, `ENOENT`, premature close, etc. Bounded redacted message. |
| `treasury_response_too_large` | Response cap | Response exceeded `maxResultBytes` (checked against `Content-Length` and streamed byte count). |
| `treasury_bad_response` | Envelope check | Non-JSON, non-object, malformed `{ok, result/error}` envelope, or non-2xx with `ok: true`. Raw body is never echoed. |
| Server error `code` | `treasuryd` `{ok:false, error:{code, message}}` | Passed through with code matching `[A-Za-z0-9_.-]{1,64}` (else `treasury_error`) and message redacted + capped at 300 chars. Examples: `wrong_network_address` (400), `bad_address` (400), `destination_is_pool_address` (400), `unknown_field` (400), `mempool_rejected` (400 at initial build, 409 during recovery abort), `insufficient_balance` (409), `forbidden` (403), `payout_outcome_uncertain` (503 — locks retained, retry same `idempotency_key` or let recovery reconcile exact `tx_hex`). |

## Threat-limit notes (read carefully)

1. **Server-side atomic caps are authoritative.** The plugin validates inputs
   locally for clarity and to reject authority claims early, but never promises
   what a payment will do. `treasuryd` enforces per-tx, daily and auto-external
   limits, `available_sats` (cannot spend `reserved_sats`), account TTL/status,
   direct-descendant-only allocation, network/checksum and approval state
   atomically. Never pass amounts falsely assuming the client decides.
2. **Timeouts and transport errors mean uncertain outcome for writes.** The
   plugin never retries a POST itself and never says "probably not paid, retry
   with a new key". Always retry with the **same `idempotency_key`** and identical
   fields after checking balance/history. (This differs from the research fixture
  `wire-transport.mjs` helper, which returns a synthetic `state: 'RECONCILING'`
  object on ambiguous execute errors — see the fixture README; this plugin never
  invents a payment state object on transport failure.)
3. **No self-approval.** `pending_approval` never executes from the agent side
   without a human operator approving the authorization row out-of-band.
   Approval execution sends only `{authorization_id, idempotency_key}`.
4. **Token hygiene.** Tokens are read at call time from `process.env[tokenEnv]`,
   never placed in config or tool parameters, and never logged or printed.
   Responses are projected through closed per-tool DTOs (never `...result`), so
   fields like `token`, `private_key`, `bearer_token` cannot leak into model
   context; string values and error messages also redact the active bearer token
   and `Bearer ...` patterns as defense in depth.
5. **Same-UID host environment limit.** If an agent runs unrestricted shell
   commands on the host under the same OS UID that owns `TREASURY_ACCOUNT_TOKEN`,
   that shell (or other same-UID processes) can read environment secrets. A
   bearer token does **not** isolate an account from a same-UID unrestricted host
   process. However, even if a token leaks, `treasuryd`'s server-side account
   balance, caps, TTL and approval policy still bound the maximum spend — the
   leak cannot drain the hardware-wallet reserve vault beyond the account's
   server-enforced limits. For stronger token confidentiality, run the DSH
   session under confinement (separate UID / broker session / sandbox tier) so
   the token environment is not exposed to untrusted processes.

## Install and test

Install into a scratch profile first (never test against the live `~/.dsh`):

```sh
dsh plugin --profile <scratch-profile> add /path/to/dsh/plugins/dsh-treasury
```

Run unit tests with plain Node (no DSH profile, network egress or global packages
needed; uses a real local Unix domain socket server in a temporary directory):

```sh
cd dsh/plugins/dsh-treasury
node --test
# or
npm test
```

`test/index.test.js` uses only Node builtins. `test/dsh-tools.test.js` additionally
loads the installed `@deepseek-ai/dsh-tools` (0.3.0-rc.5) and `@deepseek-ai/cordis`
to verify `assertToolDefinition`, `assertObjectJsonSchema`,
`defineTool` compatibility, and the real `ctx.tools.execute` pipeline
(schema validation of `output.schema`, `render`, `ctx.tools.guard`).
