---
type: guide
title: Adding the llmproxy gateway to a DSH profile
description: Step-by-step: start the llmproxy systemd unit, store the proxy key, add provider routes to a DSH profile.
tags: [llmproxy, dsh, gateway, profile, setup]
depends_on:
  - doc:docs/reference/llmproxy
links:
  doc: [doc:docs/reference/llmproxy]
last_verified: 2026-12-30
status: current
---

# Adding the llmproxy gateway to a DSH profile

The gateway runs as a system systemd unit on `127.0.0.1:18080` (installed and
enabled by `sudo scripts/provision-host.sh --apply`).

## 1. Start the gateway

```sh
systemctl status llmproxy.service      # should be active (root unit)
sudo systemctl restart llmproxy.service  # after upgrading the binary
curl -s http://127.0.0.1:18080/health
```

The unit lives at `/etc/systemd/system/llmproxy.service` (from
`systemd/llmproxy.service`, `WantedBy=multi-user.target`), runs as root and
is enabled at boot by `provision-host.sh`; no `--user` unit or linger is
involved.

## 2. Put the proxy key in the DSH credentials file

The proxy key is a `sk-cell-...` string issued by `llmproxy key issue`. It is
provider-unbound: the `/p/<upstream>` path in the base URL selects the
upstream. Add it to `~/.dsh/.credentials.yaml`:

```yaml
LLMPROXY_KEY: sk-cell-...
```

## 3. Add the provider routes

Append a top-level list to `~/.dsh/profiles/web/cordis.patch.yml` (the Models
page writes the same file). Each upstream is its own DSH provider so the
model picker can switch between them:

```yaml
- insert:
    - id: llm-pi-ai-llmproxy-trymorse
      name: '@deepseek-ai/dsh-llm-pi-ai/provider'
      config:
        provider: llmproxy-trymorse
        displayName: llmproxy trymorse (in-house gateway)
        apiKeyEnv: LLMPROXY_KEY
        api: openai-completions
        baseURL: http://127.0.0.1:18080/p/trymorse
        models:
          - id: deepseek/deepseek-v4.1-flash-1214
            name: DeepSeek V4.1 Flash 1214 (via llmproxy)
            contextWindow: 1048576
            maxTokens: 32768
    - id: llm-pi-ai-llmproxy-fireworks
      name: '@deepseek-ai/dsh-llm-pi-ai/provider'
      config:
        provider: llmproxy-fireworks
        displayName: llmproxy fireworks (in-house gateway)
        apiKeyEnv: LLMPROXY_KEY
        api: openai-completions
        baseURL: http://127.0.0.1:18080/p/fireworks
        models:
          - id: accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast
            name: DeepSeek V4.1 Flash 1214 Ultra-fast (via llmproxy)
            contextWindow: 1048576
            maxTokens: 384000
```

Model ids are whatever the upstream exposes; list them with:

```sh
curl -s 'http://127.0.0.1:18080/ui/api/summary?window=24h' | jq '.providers[].models[].id'
```

## 4. Restart DSH and check

Pick a `via llmproxy` model in the model picker. Requests show up on the
dashboard at <http://127.0.0.1:18080/ui> (live view: toggle **Live**).

If a route fails with `unknown_provider`, the `/p/<upstream>` name does not
match a provider in the proxy state dir — check `llmproxy --state <dir> provider list`.
