---
type: guide
title: dsh-knowledge
description: DSH plugin: mounts agentkb as tools, skill, prompt section and memory wake.
tags: [dsh, plugin, knowledge]
status: current
last_verified: 2026-12-30
---

# Knowledge service plugin for DSH

`@local/dsh-knowledge` connects DSH to the agentos knowledge service
(`agentkb`): native `knowledge_*` tools over the service's local HTTP API
(`/kb/v1`), a short system-prompt paragraph, and the `knowledge` skill
registered at runtime from `skills/knowledge/SKILL.md`. The eight tools the
skill teaches are registered, plus `knowledge_entrypoints` (ranked entry
pages, the fallback when discovery is empty on a small corpus),
`knowledge_graph` (OKF concept graph), `knowledge_hypertext_ref` (headings,
links and backlinks in one call) and `knowledge_search_memory`.

## Tools

| Tool | Endpoint |
|---|---|
| `knowledge_list` | `GET /kb/v1/bases` |
| `knowledge_search` | `GET /kb/v1/bases/{kb}/search?q&limit` |
| `knowledge_search_all` | `GET /kb/v1/search?q&limit&perKbLimit&boundaryType&sourceMode` |
| `knowledge_read_ref` | `POST /kb/v1/refs/resolve` |
| `knowledge_links_ref` | `POST /kb/v1/refs/links` |
| `knowledge_backlinks_ref` | `POST /kb/v1/refs/backlinks` |
| `knowledge_pages_list` | `GET /kb/v1/bases/{kb}/pages?path&limit&offset` |
| `knowledge_discovery` | `GET /kb/v1/bases/{kb}/discovery?refresh&reindex` |
| `knowledge_entrypoints` | `GET /kb/v1/bases/{kb}/entrypoints?limit` |
| `knowledge_graph` | `GET /kb/v1/bases/{kb}/graph?type` |
| `knowledge_hypertext_ref` | `POST /kb/v1/refs/hypertext` |

Each tool returns the service's JSON result verbatim (content blocks: one
text block with the JSON, truncated at `maxResultBytes` with an explicit
`"truncated": true` marker). Each tool carries one `guidance` line; the
guidance renders only while the tool is visible to the agent.

## Memory wake

When `memory.enabled` is true and `wake.enabled` is true (default), the plugin
registers a runtime-context provider (`systemPrompt.context`, name
`knowledge:memory-wake`) that injects a bounded cover of the project's
session memory at session start — for **new sessions too**, and again after
context compaction:

- `agent/created` (startup, resume, clear, compact) prefetches
  `GET /kb/v1/memory/wake?project=<slug>&cwd=<cwd>&maxLines=&maxBytes=&verbatimLines=`
  with the memory token into a per-session cache, so the first prompt of a new
  session already carries the wake (no tool call needed).
- `turn/end` and `compaction/end` refresh it; the DSH runtime-context
  projection re-emits a snapshot only when its text changed, and after a
  compaction the new snapshot replaces earlier versions (including those
  retained in compaction summaries).
- The wake lists newest turns first with their `thread:<id>#turn-<n>` handle.
  The newest `wake.verbatimLines` (default 6) are verbatim (title + request
  excerpt); older turns in the cover are a deterministic summary (`summary`:
  request sentence — response sentence, plus distinctive words) computed by
  the service without a model call. It is provisional history, never
  authority. `knowledge_search_memory` remains the targeted-recall tool for
  anything outside the cover.
- A missing token, unreachable service or error yields no wake and never
  throws into the harness.

## Memory gating

Memory calls — the central `sessions` base, a `thread:` / memory URI
ref, `boundaryType: "personal"`, `sourceMode: "session"`, or discovery
`refresh`/`reindex` (writes, admin) — are refused unless `memory.enabled` is
true **and** the memory token env var (`memory.tokenEnv`, default
`DSH_KNOWLEDGE_MEMORY_TOKEN`) holds a token:

- `ctx.tools.guard()` denies a memory call synchronously before the tool body
  runs (the error names the reason).
- `knowledge_search_all`, `knowledge_backlinks_ref` and `knowledge_discovery`
  also ask a per-call guard (`ctx.tools.guard((exec) => …)` sees the
  arguments) so a memory argument on those tools is denied before dispatch.
- Discovery `refresh`/`reindex` are admin writes and are denied
  (`KnowledgeAdminDenied`, `capability_required`) unless `memory.enabled` is
  true and the memory token env holds an admin token; the read-only snapshot
  is always allowed.
- The tool body repeats the check (defence in depth) and reads the token at
  call time.

The service enforces the capability server-side from the token scope; this
gate is the UX layer. A read-only token never sees memory even if memory is
enabled.

## Configuration

| Key | Default | Meaning |
|---|---|---|
| `serviceUrl` | `unix:/run/agent-native-os/knowledge/knowledge.sock` | `unix:<path>` (HTTP over the Unix socket) or `http://127.0.0.1:<port>`. `DSH_KNOWLEDGE_URL` overrides when set. |
| `tokenEnv` | `DSH_KNOWLEDGE_TOKEN` | Environment variable (or `ctx.credentials` reference) holding the bearer token, read at call time. |
| `memory.enabled` | `false` | Enable memory tools. |
| `memory.tokenEnv` | `DSH_KNOWLEDGE_MEMORY_TOKEN` | Environment variable holding the memory-capable token. |
| `wake.enabled` | `true` | Inject the memory wake at session start (needs `memory.enabled`). |
| `wake.maxLines` | `24` | Turns covered by the wake. |
| `wake.maxBytes` | `8000` | Approximate wake text budget in bytes. |
| `wake.verbatimLines` | `6` | Newest turns kept verbatim; older ones are summarised. |
| `projectId` | — | Sent as `X-AgentOS-Project` for unprefixed handles. |
| `tools.include` | all | Allow-list of tool names. |
| `ingest.pushOnTurnEnd` | `true` | On `turn/end`, POST `/kb/v1/bases/{kb}/sync` for the project's library base (best effort, needs an admin token). |
| `ingest.pushMemoryOnTurnEnd` | `true` | On `turn/end`, POST `/kb/v1/memory/sync` so the finished session is indexed into the central `sessions` base (best effort, needs the memory token; no-op without `memory.enabled`). |
| `ingest.memorySyncMinSeconds` | `60` | Minimum interval between memory-sync nudges (one job at a time; the service dedupes). |
| `maxResultBytes` | `32768` | Cap on one result's text. |

Tokens are never written to configuration. See `docs/DETAIL.md` for limits.

## Tests

```sh
node --test   # fake ctx + fake HTTP server, no DSH needed
```

## Eval: wake vs query-only

`test/eval-wake.mjs` runs the same task in two fresh DSH headless sessions
against a mock LLM and a stand-in agentkb service (or a live service with
`EVAL_SERVICE=live`): one arm gets the session-start memory wake, the other
has only `knowledge_search_memory`. It reports, per arm, whether the prior
fact reached the model, whether a memory tool call was needed, the model
request count and the wake bytes in the prompt. See the file header for the
environment it needs; the result is deterministic on the mock service.

Mock run (3/3 identical; the seeded fact is an older turn rendered as a
summary line, so the summary tier is exercised):

| Arm | Requests | Fact in prompt | Via summary | Memory tool calls | Wake bytes |
|---|---|---|---|---|---|
| wake | 2 | yes | yes | 0 | 359 |
| query-only | 3 | yes | no | 1 | 0 |

Real-model run (llmproxy Fireworks `deepseek-v4p1-flash-1214-ultrafast`, fresh
DSH headless session in the fixture project; the answer lives in turn-1,
outside the 6-turn verbatim window, so only the summary carries it):

| Arm | Steps | Tool calls | Answer |
|---|---|---|---|
| wake (default: 6 verbatim + summaries) | 1 | 0 | correct ("second Tuesday of every month"), cites turn-1 |
| query-only (`wake.enabled: false`) | 5 | 4 | correct, after `knowledge_search_memory` |

Caveat: the mock LLM only proves the mechanism (fact delivered without a
tool call, fewer inference passes); it does not measure answer quality. The
real-model run is one fixture/one question — it shows the summary tier can
carry an older fact without a search, not a general win rate. Watch for wake
bloat (a long wake taxes every step) — keep `wake.maxLines`/`maxBytes` and
`wake.verbatimLines` bounded.


## Eval: extracting from library + session memory

`test/eval-knowledge.mjs` checks whether a new agent can use **both** sources
and keep their authority straight. The fixture has a library (an accepted
decision record and a plan) and a memory base (two turns, one carrying an
older superseded claim); the questions need both, and the authority question
is answered correctly only if the model trusts the library over memory.

Arms: `full` (wake + library + memory tools), `no-memory` (memory disabled),
`no-library` (memory tools only, run in a bare cwd with no library files).

Real-model run (llmproxy Fireworks `deepseek-v4p1-flash-1214-ultrafast`,
3 questions per arm; `pass` = required facts present, forbidden facts absent):

| Arm | combine | authority | memory-only |
|---|---|---|---|
| full | pass | pass | pass |
| no-memory | pass | pass | fail |
| no-library | fail | fail | pass |

So the eval discriminates: without memory the migration start date is
missing; without the library the model trusts the superseded 30-day claim
(and cannot confirm the 90-day decision). The mock-LLM mode (`EVAL_MODEL_PROFILE`
unset) only checks the tool-call/wake mechanics, not answer quality.

Run it with a real model by pointing at a profile that has a real provider
route (e.g. the llmproxy route) and a live or mock service:

```sh
EVAL_MODEL_PROFILE=real EVAL_CWD=<fixture-project> DSH_HOME=<dsh-home> \
DSH_KNOWLEDGE_TOKEN=… DSH_KNOWLEDGE_MEMORY_TOKEN=… \
node test/eval-knowledge.mjs
```

Caveat: one fixture, three questions, one model — it is a discriminating
smoke test, not a benchmark. The `no-library` arm is run in a bare temp cwd so
the library cannot leak through the filesystem; without that isolation it
would pass by reading `docs/` directly.
