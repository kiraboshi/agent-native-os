---
type: reference
title: llmproxy — in-house LLM gateway
description: Contract of the OCaml LLM gateway - providers, pricing, proxy keys, quotas, ledger, dashboard, cellquota role.
tags: [reference, llmproxy, ocaml, gateway, quota, ledger]
status: current
supersedes: [doc:docs/reference/llmproxy]
last_verified: 2026-12-30
links:
  guide: [doc:docs/reference/llmproxy-dsh-setup]
  env: [doc:docs/reference/research/nix-ocaml-env-guidance]
---

# llmproxy — in-house LLM gateway

**Status:** Current contract
**Last verified:** 2026-12-30 — checked against `ocaml/llmproxy/` (README, `bin/main.ml`, `lib/*.ml`, `test/`), `systemd/llmproxy.service` and `scripts/provision-host.sh` at `master` `8f99f7d`; no live gateway check.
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

## Routing

- `POST /v1/chat/completions` → the key's bound provider (or the only one registered), path passed through as-is, appended to the provider base URL path unless already prefixed.
- `POST /p/<provider>/<rest>` → explicit provider; prefix stripped and `<rest>` appended to the base URL path.
- `GET /health` → proxy status and ledger verification (no auth).
- `GET /ui` → the dashboard (no auth; a read-only view of the state dir, like `/health`); `GET /ui/api/summary?window=24h` is the JSON it reads (providers, models, prices, keys with hashes omitted, usage totals per principal, recent requests, ledger state, a `throughput` series with `avg_tok_s`/`wall_tok_s`; filters `provider=`, `model=`, `principal=`, `key_id=`, `group_by=`, `bucket_s=`). `GET /ui/api/events` is an SSE stream of completed usage records. `X-Session-Id` / `X-Agent-Id` headers supply session/agent dimensions; DSH sends neither by default.
- Clients (DSH cell profiles) point `baseURL` at `http://127.0.0.1:<port>` and use a proxy key as the API key; the real provider key stays in the state dir.

## Enforcement and concurrency

Quota checks run before forwarding; 429 with a reason code (`max_tokens_per_hour`, `max_cost_per_day`, `max_concurrent_requests`). A client that disconnects mid-stream keeps its in-flight slot until the upstream finishes (documented residual: one in-flight request may be under-counted). `serve --workers N` runs N Eio domains, each with its own `SO_REUSEPORT` listener; the store, meter and ledger writer are shared and thread-safe, and usage records are written by a group-commit writer. Each worker keeps a pool of idle upstream connections keyed by (scheme, host, port), expiring after 30 s.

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

State dir default: `$LLMPROXY_STATE` or `/var/lib/agent-native-os/llmproxy` (controller-owned, 0700). `ocaml/llmproxy/README.md` owns build and CLI details, including the small behavioural differences (buffered SSE relay, `curl`-based discovery).

## Reuse

The library exposes the `Store`, `Ledger`, `Meter`, `Pricing` and `Proxy` modules. A side-effect broker can issue keys with a principal per agent, reuse the hash-chained ledger for approvals, and reuse the `check`/`enter`/`leave` pattern for in-flight accounting.

## Related

[Guide](llmproxy-dsh-setup.md) · [Research: Nix OCaml environment](research/nix-ocaml-env-guidance.md) · [Cell spec](../../spec/cell.md)
