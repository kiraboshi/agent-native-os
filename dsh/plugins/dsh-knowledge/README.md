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

## Memory gating

Memory calls — a base named `<project>-sessions`, a `thread:` / memory URI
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
| `projectId` | — | Sent as `X-AgentOS-Project` for unprefixed handles. |
| `tools.include` | all | Allow-list of tool names. |
| `ingest.pushOnTurnEnd` | `true` | On `turn/end`, POST `/kb/v1/bases/{kb}/sync` for the project's library base (best effort, needs an admin token). |
| `maxResultBytes` | `32768` | Cap on one result's text. |

Tokens are never written to configuration. See `docs/DETAIL.md` for limits.

## Tests

```sh
node --test   # fake ctx + fake HTTP server, no DSH needed
```
