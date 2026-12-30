---
type: reference
title: llmproxy — in-house LLM gateway
description: Contract of the OCaml LLM gateway - providers, pricing, proxy keys, quotas, ledger, dashboard, cellquota role.
tags: [reference, llmproxy, ocaml, gateway, quota, ledger]
status: current
supersedes: [doc:llmproxy]
last_verified: 2026-12-30
links:
  guide: [doc:llmproxy-dsh-setup]
  env: [doc:research/nix-ocaml-env-guidance]
---

# llmproxy — in-house LLM gateway

**Status:** Current contract
**Last verified:** 2026-12-30 — contract summary checked against `ocaml/llmproxy/` (README, `bin/main.ml`, `lib/*.ml`, `test/`) and `systemd/llmproxy.service` at `master` `8f99f7d`; the original page below was moved unchanged; no live gateway check.
**Guide:** [Adding llmproxy to a DSH profile](llmproxy-dsh-setup.md).

`ocaml/llmproxy/` is a transparent LLM API proxy for agent-native-os, implemented in OCaml (Eio + cohttp-eio + tls-eio). It implements the `cellquota` role from [spec/cell.md](../../spec/cell.md) §7 and is written as a library so the same core can back a side-effect broker or a secrets custodian later. `ocaml/llmproxy/README.md` owns build and CLI details.

## What it does

- **Provider registry**: register a provider with its base URL and a credential source (`--api-key-env` or `--api-key-file`). The real key is stored in the controller-owned state dir (0600) and never leaves the proxy.
- **Model enumeration**: `--discover` (or `provider refresh`) calls the provider's `/models` endpoint (or `--models-url`), stores the model list and, when the listing carries prices (trymorse `tiers[].price`, `prompt`/`completion`/`cached_prompt_micros_per_mtok`, i.e. USD per million tokens), fills the cost table automatically.
- **Cost table**: `pricing set` (manual, per model, USD per Mtok by default, `--unit token` also accepted — `per_token` multiplies a token price by 1e6; `--currency` accepts USD/EUR/GBP, anything else is treated as USD) and `pricing import` (JSON map or a discovery listing). Per-token USD is stored; a manual entry overrides discovery.
- **Proxy keys**: `key issue --principal ID [--provider P]` mints a proxy key; cells receive proxy keys, never provider keys.

Exact flags, pricing semantics, quota enforcement, the ledger and the dashboard are owned by `ocaml/llmproxy/` and its README; this page states the boundary, not the option list.

## Boundary

- llmproxy is the gateway for model traffic and the per-cell quota proxy (`cellquota` role, spec/cell.md §7); the shared-vhost Prosody account/byte quota module lives at `spec/prosody-modules/mod_cell_quota.lua`.
- Credentials stay on the controller side; the gateway is a system systemd unit on `127.0.0.1:18080` (`systemd/llmproxy.service`, installed by `scripts/provision-host.sh`, `WantedBy=multi-user.target`).

## Related

[Guide](llmproxy-dsh-setup.md) · [Research: Nix OCaml environment](research/nix-ocaml-env-guidance.md) · [Cell spec](../../spec/cell.md)

---

## Original page (moved 2026-12-30)

The page previously at `docs/llmproxy.md` follows unchanged. Where it and the contract above differ, the contract above governs.

# llmproxy — in-house LLM gateway

`ocaml/llmproxy/` is a transparent LLM API proxy for agent-native-os,
implemented in OCaml (Eio + cohttp-eio + tls-eio). It implements the
`cellquota` role from `spec/cell.md` §7 and is written as a library so the
same core can back a side-effect broker or a secrets custodian later.

## What it does

- **Provider registry**: register a provider with its base URL and a
  credential source (`--api-key-env` or `--api-key-file`). The real key is
  stored in the controller-owned state dir (0600) and never leaves the proxy.
- **Model enumeration**: `--discover` (or `provider refresh`) calls the
  provider's `/models` endpoint, stores the model list and, when the listing
  carries prices (trymorse `tiers[].price`, micros per million tokens), fills
  the cost table automatically.
- **Cost table**: `pricing set` (manual, per model, USD per Mtok by default,
  `--unit token` also accepted) and `pricing import` (JSON map or a discovery
  listing). Per-token USD is stored; a manual entry overrides discovery.
- **Proxy keys**: `key issue --principal ID [--provider P]
  [--max-tokens-per-hour N] [--max-cost-per-day C]
  [--max-concurrent-requests N] [--expires 8h]`. Keys are `sk-cell-…`; only
  their SHA-256 hash is stored. `key revoke` is immediate.
- **Transparent pass-through**: method, path, query, request body and
  response bytes (including SSE streams) are relayed unchanged. The proxy
  only swaps the `Authorization` header to the provider key and reads the
  JSON `usage` from the final SSE chunk or the JSON body.
- **Token metrics**: every request appends a hash-chained `usage` record to
  `ledger.jsonl` (prompt/completion/cached/total tokens, cost, status,
  streamed, disconnected, request id). `usage [--principal] [--since]` sums
  a window; `ledger verify` recomputes the chain.
- **Cost breakdown**: every `usage` record also carries the proxy's own
  split of the request cost from the cost table — `cached_input_cost_usd`
  (cached prefix tokens × cached-input price) and
  `new_inference_cost_usd` (uncached input + completion) — plus
  `uncached_input_cost_usd`, `completion_cost_usd` and `computed_cost_usd`
  (= cached + new). The split is computed even when the provider reports
  the billed `usage.cost` (which stays authoritative for `cost_usd`), so
  `cost_usd` and `computed_cost_usd` can be compared. `usage` aggregates
  `cached_tokens`, `cached_input_cost_usd`, `new_inference_cost_usd` and
  `computed_cost_usd` per principal; `GET /health` reports cumulative
  `cost.{total_usd,cached_input_usd,new_inference_usd,computed_usd}`.
- **Enforcement**: quota checks before forwarding; 429 with a reason code
  (`max_tokens_per_hour`, `max_cost_per_day`, `max_concurrent_requests`).
  A client that disconnects mid-stream keeps its in-flight slot until the
  upstream finishes (documented residual: one in-flight request may be
  under-counted).

## Routing

- `POST /v1/chat/completions` → the key's bound provider (or the only one
  registered), path passed through as-is, appended to the provider base URL
  path unless already prefixed.
- `POST /p/<provider>/<rest>` → explicit provider; prefix stripped and
  `<rest>` appended to the base URL path.
- `GET /health` → proxy status and ledger verification (no auth).
- `GET /ui` → the dashboard (no auth; a read-only view of the state dir, like
  `/health`). `GET /ui/api/summary?window=24h` is the JSON it reads:
  providers with their models and prices, keys (hashes omitted), usage
  totals per principal, the most recent requests, and the ledger state.
  The dashboard is a single self-contained HTML file (`src/llmproxy_ui.html`)
  served by the proxy — no build step, no external assets.
  It also reports token throughput: usage records carry `duration_ms`
  (request wall time), and the summary includes a `throughput` series of
  fixed-width buckets (completion tokens per bucket) plus `avg_tok_s`
  (completion tokens per second of request wall time) and `wall_tok_s`
  (completion tokens per second over the window).
  The series can be queried: `provider=`, `model=`, `principal=`, `key_id=`
  filter it, `group_by=` (`model`, `provider`, `principal`, `key_id`,
  `session_id`, `agent_id`) chooses the per-bucket breakdown returned under
  `groups` (with `facets` listing the filterable values seen in the window),
  and `bucket_s=` fixes the bucket width — `window=5m&bucket_s=1` is a
  per-second view (~301 buckets), while omitting it keeps the 60-slice
  default. The dashboard exposes both as a 5m window and a bucket selector.
  Session and agent identity come from optional `X-Session-Id` /
  `X-Agent-Id` request headers, which a client (or a DSH header-contributing
  plugin) can send; DSH sends neither by default, so those dimensions are
  empty until a client supplies them.
- `GET /ui/api/events` → Server-Sent Events stream: each completed request is
  pushed as `data: {usage record}` (the same fields the ledger records), with
  a `: keep-alive` comment every 15s. The dashboard's Live button subscribes
  to it and refreshes the summary on each event, falling back to polling if
  EventSource is unavailable. The server answers with Cohttp_eio's `Expert
  response action, writing chunked framing and flushing per event.

Clients (DSH cell profiles) point `baseURL` at `http://127.0.0.1:<port>` and
use a proxy key as the API key. The real provider key stays in the state
dir.

## Concurrency

`serve --workers N` runs N Eio domains, each accepting on its own
SO_REUSEPORT listener; the store, meter and ledger writer are shared and
thread-safe. The ledger tail is cached in memory and records are written by
a group-commit writer: request handlers enqueue a usage record and return
immediately, and the writer fsyncs the batch (coalescing within ~2 ms). The
on-disk format and hash chain are unchanged.

Each worker domain keeps a pool of idle upstream connections keyed by
(scheme, host, port), so completions reuse a keep-alive connection instead of
opening (and TLS-handshaking) a new one per request. A connection is returned
to the pool only after its response body has been read and the peer did not
send `Connection: close`; idle connections expire after 30 s and a stale one
is discarded with a single retry on a fresh connection.

## CLI

```
llmproxy [--state DIR] serve [--host 127.0.0.1] [--port 18080] [--workers N]
llmproxy [--state DIR] provider add NAME --base-url URL (--api-key-env E | --api-key-file F)
        [--models-url URL] [--discover] [--force]
llmproxy [--state DIR] provider list|show|remove|refresh NAME
llmproxy [--state DIR] pricing set PROVIDER MODEL --input P --output P
        [--cached-input P] [--currency USD] [--unit mtok|token]
llmproxy [--state DIR] pricing import PROVIDER FILE.json
llmproxy [--state DIR] pricing list [--provider NAME]
llmproxy [--state DIR] key issue --principal ID [...] | key list | key revoke ID
llmproxy [--state DIR] usage [--principal ID] [--since 24h]
llmproxy [--state DIR] ledger verify
llmproxy [--state DIR] doctor
```

State dir default: `$LLMPROXY_STATE` or `/var/lib/agent-native-os/llmproxy`
(controller-owned, 0700).

## Reuse

The library exposes the `Store`, `Ledger`, `Meter`, `Pricing` and `Proxy`
modules. A side-effect broker can issue keys
with a principal per agent, reuse the hash-chained ledger for approvals,
and reuse the `check`/`enter`/`leave` pattern for in-flight accounting.
Secrets custody can reuse the provider registry's credential-source
pattern (key by reference, never in client-visible state).

## Building and running

From the repo root: `. scripts/ocaml-env.sh` (builds the pinned Nix env and
exports `PATH`/`OCAMLPATH`), then `cd ocaml/llmproxy`, `dune build`,
`dune exec test/test_proxy.exe`. `scripts/ocaml-api TERM`
looks up library signatures in the installed `.mli` files; the
`ocaml-typesystem` skill in `.agents/skills/` covers the type-system/Eio
workflow. Environment details: `docs/reference/research/nix-ocaml-env-guidance.md`. See
`ocaml/llmproxy/README.md` for the small behavioural differences (buffered
SSE relay, `curl`-based discovery).

Benchmarks use a compiled OCaml fake provider (`ocaml/llmproxy/fake/`, Eio +
cohttp-eio, no GIL) and a Python client harness
(`ocaml/llmproxy/bench/sweep.py`) that drives one keep-alive connection per
session and samples the proxy's RSS/CPU/FDs from `/proc`:

    dune build && python3 ocaml/llmproxy/bench/sweep.py --workers 4 \
        --latency 0.05 --levels 25,100,200,400
