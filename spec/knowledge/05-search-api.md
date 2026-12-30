---
type: spec
title: "05 — The search API"
description: Design section of the knowledge system specification: 05 — The search API.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 05 — The search API

> Section 5 of the knowledge-service design spec (standalone OCaml + PostgreSQL
> service inside agent-native-os). Scope: the **public interface** of the
> service — HTTP JSON, MCP, CLI — and the search/read/graph/discovery
> semantics behind it. Storage, ingestion and the project registration grammar
> are covered by the sibling sections; this section names what the API needs
> from them but does not re-specify them.
>
> Sources read (all local, read-only): Decodex `src/main/knowledge/*` and
> `src/renderer/knowledge{ExplorerModel,Access}.ts`; `docs/evaluations/2026-10-02-kb-search-quality.md`;
> `docs/plans/retrieval-postgres-backend.md`; `docs/prd-functional-requirements.md`
> FR-KG4/7/12/15/16; agent-native-os `README.md`, `spec/SPEC.md`,
> `ocaml/llmproxy`, `docs/reference/llmproxy.md`, `dsh/plugins/*`; `~/.agents/knowledge/`
> README and `tools/kb.py`.
>
> Conventions: **[inference]** marks a design choice this section recommends
> that is not directly in the sources; **unverified** marks a claim that
> depends on something not checked here.

## 5.1 Two faces, one core

The service has one core (a typed OCaml module, `Knowledge`/`Search` etc.)
and two **projections** of it:

1. **HTTP JSON API** under `/kb/v1/…` (plus `/kb/health`). Consumed by the
   DSH plugin (the §8 integration), a CLI, the explorer UI, and any other
   harness that speaks plain HTTP.
2. **MCP server** (streamable-http at `/kb/mcp`, stdio via `agentkb mcp`).
   Exposes the same tools, with the **same names, descriptions and argument
   schemas** as Decodex's agent contract (`knowledgeTools.ts`), so a skill
   written against Arboretum/Decodex knowledge tools runs unchanged. OS
   administration tools are added alongside (project registration, sync,
   rebuild, status) under a distinct `agentkb_` prefix so they cannot collide
   with the Arboretum-compatible names.

**Tool-name compatibility.** Keep verbatim:
`knowledge_list`, `knowledge_get`, `knowledge_pages_list`,
`knowledge_read_page`, `knowledge_read_ref`, `knowledge_search`,
`knowledge_search_all`, `knowledge_discovery`, `knowledge_discovery_all`,
`knowledge_links`, `knowledge_links_ref`, `knowledge_hypertext_ref`,
`knowledge_backlinks_ref`, `knowledge_entrypoints`,
`knowledge_unresolved_links`, `knowledge_graph`. `knowledge_write_page` is
advertised (the contract lists it, `knowledgeTools.ts:68`) and always refused
with the Git write-back explanation (Decodex: 409 for a Git-sourced base,
403 for a remote; here: 409 with the same text, since every base is
Git-sourced; `knowledgeService.ts:467-471`). The MCP server marks every tool
`readOnlyHint: true` except the refused write tool.

OS-specific MCP tools (prefix `agentkb_`): `agentkb_project_register`,
`agentkb_project_list`, `agentkb_project_remove`, `agentkb_sync`,
`agentkb_rebuild`, `agentkb_status`, `agentkb_jobs`.

**Why MCP + HTTP both.** MCP is the one protocol every harness that supports
tools (DSH, Codex, Claude Code, others) can attach without a bespoke plugin;
HTTP is what the DSH plugin and the CLI use, and it is the only face a UI can
call directly. Both are thin adapters over the same core functions, so a
result shape is identical (one JSON object) whichever face produced it.

**Auth.** Reuse llmproxy's convention: `Authorization: Bearer sk-kb-…`
(issue-once secret, SHA-256 hash stored, `key issue|list|revoke`), with
`GET /kb/health` unauthenticated like llmproxy's `/health`
(`docs/reference/llmproxy.md:56`, `ocaml/llmproxy/lib/proxy.ml:719-731`). **[inference]**
Keys bind to a *principal* (`agent_id`, `dsh` profile, `cli:<user>`) and a
capability set; the key's principal is the audit identity on every write.
llmproxy keys are `sk-cell-…`; a separate prefix `sk-kb-` keeps the two
credential families distinguishable. Localhost-only bind by default
(`127.0.0.1`), matching llmproxy's default (`docs/reference/llmproxy.md:109`).

**Capabilities.** Two capabilities mirror FR-KG15's plugin permissions
(`knowledgeAccess.ts:4-9`):

| Capability | Grants |
|---|---|
| `read` | every knowledge tool on shared bases; list/get/pages/read/links/graph/discovery/entrypoints/unresolved; status |
| `memory` | searching and reading session memory bases (`*-sessions`), `boundaryType: personal`, `sourceMode: session`, `thread:` handles, `memoryBacklinks` |
| `admin` | register/list/remove projects, trigger sync/rebuild, generations, job status |

A key without `memory` calling a memory base or asking for `boundaryType:
personal` gets **403 `capability_required`** naming `memory`; ambient results
(lists, grouped searches, backlinks) are filtered to drop memory parts, as
`withoutMemory` does (`knowledgeAccess.ts:73-82`). A key without `admin`
gets 403 on admin routes. **[inference]** `read` is implied by `memory`.

### 5.1.1 HTTP endpoint table

All routes are `GET` unless noted. Path base `/kb/v1`. Query parameters are
typed by the same validator as the tool arguments (§5.5): an unknown
parameter, a wrong type or an out-of-range integer is a named 400, never
coerced or ignored.

| Method | Path | Tool name | Capability | Request | Response | Bounds |
|---|---|---|---|---|---|---|
| GET | `/kb/health` | — | none | — | `{ok, version, db:{state}, indexer:{state}}` | no auth (llmproxy `/health` parity) |
| GET | `/kb/v1/bases` | `knowledge_list` | read | — | `{bases:[KbManifest], partialFailures?}` | memory bases only with `memory`; memory dropped otherwise |
| GET | `/kb/v1/bases/{kb}` | `knowledge_get` | read | — | `{kb: KbManifest}` | 404 unknown base |
| GET | `/kb/v1/bases/{kb}/pages` | `knowledge_pages_list` | read | `path?` (dir) | `{pages:[{name,type,path,modifiedAt?}]}` | one level; no `limit`/`offset` in Decodex — add `limit` (≤300, default 300) + `offset` **[inference]**; sorted dirs-first |
| GET | `/kb/v1/bases/{kb}/pages/{path…}` | `knowledge_read_page` | read | `maxBytes?` | `{path,content,modifiedAt,contentAddress,contentRef,truncated?,byteLength?}` | `maxBytes` default 49152, min 1024, max 524288; memory base routes to turn read |
| POST | `/kb/v1/refs/resolve` | `knowledge_read_ref` | read | `{ref, maxBytes?}` | page read shape + `sectionAddress?`, or turn read shape, or thread turn list | pinned ref: 409 superseded / 404 unavailable; memory ref needs `memory` |
| GET | `/kb/v1/bases/{kb}/search` | `knowledge_search` | read | `q`, `limit?` | `{query,total,backend,results:[SearchHit]}` | `limit` default 20, 1..100 |
| GET | `/kb/v1/search` | `knowledge_search_all` | read | `q`, `limit?`, `perKbLimit?`, `boundaryType?`, `sourceMode?` | `{query,searched,total,groups:[{knowledgeBase,results}],partialFailures}` | `limit` default 50 (60 when memory asked), 1..100; `perKbLimit` default 5 (8 memory), 1..50; memory only with `boundaryType=personal` or `sourceMode=session` |
| GET | `/kb/v1/bases/{kb}/discovery` | `knowledge_discovery` | read | `refresh?`, `reindex?` | `{knowledgeBase,status,extractorVersion,configHash,generation,contentRevision,generatedAt,updatedAt,metadata,discovery:{catalog,topConcepts,conceptMap,clusters,entrypoints}}` | `refresh`/`reindex` need `admin` **[inference]** (they write) |
| GET | `/kb/v1/discovery` | `knowledge_discovery_all` | read | `boundaryType?`, `sourceMode?`, `refresh?` | `{searched,total,groups,partialFailures}` | never includes memory |
| GET | `/kb/v1/bases/{kb}/page-links` | `knowledge_links` | read | `path`, `resolve?` | `{source,links:[Link]}` | — |
| POST | `/kb/v1/refs/links` | `knowledge_links_ref` | read | `{ref, resolve?}` | `{source,links}` | memory ref → 400 (no hypertext) |
| POST | `/kb/v1/refs/hypertext` | `knowledge_hypertext_ref` | read | `{ref}` | `{source, document:{path,title,contentHash,byteLength,wordCount,headingCount,headings,sourceUpdatedAt,indexedAt,updatedAt}, links, backlinks}` | memory ref → 400 |
| POST | `/kb/v1/refs/backlinks` | `knowledge_backlinks_ref` | read | `{ref}` | `{source, backlinks, memoryBacklinks?}` | `memoryBacklinks` only with `memory`; default 20, max 100 |
| GET | `/kb/v1/bases/{kb}/entrypoints` | `knowledge_entrypoints` | read | `limit?` | `{knowledgeBase, entrypoints:[{path,title,ref,score,inboundLinks,outboundLinks,headingCount,unresolvedOutboundLinks}]}` | default 10, 1..100 |
| GET | `/kb/v1/bases/{kb}/unresolved` | `knowledge_unresolved_links` | read | `limit?` | `{knowledgeBase, links:[{source,…Link}]}` | default 100, 1..500 |
| GET | `/kb/v1/bases/{kb}/graph` | `knowledge_graph` | read | `type?` | `{knowledgeBase, concepts:[…], edges:[…], truncated}` | ≤500 concepts, ≤2000 edges; local bases only (no `@remote`) |
| POST | `/kb/v1/bases/{kb}/write-page` | `knowledge_write_page` | — | `{kbName, page, content}` | 409 refusal naming the Git write-back path | never writes |
| GET | `/kb/v1/status` | `agentkb_status` | read | — | `{database:{state,error}, bases:[…], memory:{enabled,retentionDays,bases,lastScheduledAt}, remotes?:[…], indexer:{state,current,queued,deferred,failedRecent,lastError,updatedAt}}` | same shape as `KnowledgeStatus` + `indexing()` (`knowledgeService.ts:281-290,589-608`) |
| GET | `/kb/v1/projects` | `agentkb_project_list` | read | — | `{projects:[{id,name,root,ref,path,libraryBase,memoryBase,lastSyncedAt,revision,status}]}` | — |
| POST | `/kb/v1/projects` | `agentkb_project_register` | admin | `{root, name?, ref?, path?, description?}` | `{project, base: KbManifest}` | name slug per `knowledgeBaseSlug`; root must be a Git checkout with the path |
| DELETE | `/kb/v1/projects/{id}` | `agentkb_project_remove` | admin | — | `{removed, base}` | refuses while jobs are open |
| POST | `/kb/v1/bases/{kb}/sync` | `agentkb_sync` | admin | `{force?}` | `{knowledgeBase,synced,revision,result?: KnowledgeSyncResult}` | same as `ensureFresh` (`knowledgeWorkerOps.ts:230-239`) |
| POST | `/kb/v1/bases/{kb}/rebuild` | `agentkb_rebuild` | admin | `{extractorVersion?, reason?}` | `{jobId}` → poll jobs | enqueues a `rebuild` job; generation lifecycle per storage section |
| GET | `/kb/v1/bases/{kb}/generations` | `agentkb_generations` | admin | — | `{knowledgeBase, activeGeneration, generations:[…]}` | last 20 generations (`knowledgeStore.ts:463-475`) |
| GET | `/kb/v1/jobs` | `agentkb_jobs` | read | `limit?`, `status?` | `{counts, jobs:[…]}` | default 50 |
| GET | `/kb/v1/bases/{kb}/content/{path…}` | `agentkb_content_resolve` | read | `revision?` | `{path, content, revision, contentAddress}` | **[inference]** raw file bytes at a revision for the UI's "open source" action; not in Decodex (Decodex reads its own Git) |
| POST | `/kb/mcp` | MCP (streamable-http) | read (memory per call) | JSON-RPC 2.0 | MCP responses | same tools; `agentkb_*` admin tools gated by `admin` |

Remote federation: Decodex federates to Arboretum remotes
(`knowledgeRemote.ts:190-238`). **[inference]** the standalone service has no
remotes in v1: the base name space is local, and `partialFailures` is
retained in the shapes (always empty or naming a local base whose search
failed) so the shape stays compatible if federation returns. The `@remote`
suffix and `arboretum://` scheme remain accepted in reference parsing only to
produce a named 404 ("no such base") rather than a parse error.

**Result envelope (every result carries).** Decodex spreads these across
fields; the standalone service should make them explicit and uniform:

| Field | Meaning | Source in Decodex |
|---|---|---|
| `class` | `"knowledge"` or `"memory"` (memory bases, turn hits, turn reads, memory backlinks) | FR-KG7; `knowledgeMemoryNames.ts:41-49`; manifest `class` |
| `authority` | `"local"` for every base served here (kept for compatibility). Authority *state* (which document governs) is owned by a separate rulings engine, out of scope for this spec; this field is never populated from it (owner ruling 2026-12-30). | `knowledgeContract.ts:55-57`; `knowledgeStore.ts:405` |
| `ref` | canonical reference of the hit/page/turn | `knowledgeDocRef`; memory URI |
| `contentRef` | `ref` pinned with `~sha256:<hex>` to the cited unit (section if anchored, else page; turn for memory) | FR-KG16; `knowledgeContentAddress.ts:35-41` |
| `base` | knowledge base name | `kbName` |
| `generation` | the index generation the result was read from | `KbManifest.indexGeneration` (`knowledgeContract.ts:60`) |

**[inference]** Add `base` and `generation` to each hit and to each single
read response (Decodex returns `generation` only on discovery snapshots and
the manifest; the explorer's inspector reports generation per FR-KG15). A
reader that got a hit from generation N can tell when the base has moved on
(`generation` differs from the current manifest) and re-read if needed.

**JSON error shape.** Adopt llmproxy's envelope verbatim so one client
error-handler covers both services (`ocaml/llmproxy/lib/proxy.ml:268-271`):

```json
{"error":{"message":"…","type":"kb_error","code":"unknown_field"}}
```

`type` is `kb_error` (llmproxy uses `proxy_error`). `code` is the stable
machine name; `message` is human text; both may name the offending field
(`knowledge_search does not accept "foo" (accepted: kbName, query, limit)`).

### 5.1.2 HTTP status mapping

Decodex returns `{error, status}` with the Arboretum-style status
(`knowledgeService.ts:358-369`). The HTTP face uses the status as the HTTP
status code:

| Status | Meaning | Examples |
|---|---|---|
| 400 | argument or reference invalid | unknown field, wrong type, out-of-range integer, missing required, bad ref grammar, empty query, memory URI in a hypertext tool |
| 401 | missing / unknown / revoked key | `missing_key`, `unknown_key`, `key_revoked` (llmproxy parity) |
| 403 | capability refusal | `capability_required` (memory/admin); a remote base's write refusal (`knowledgeService.ts:469`) if remotes are ever added |
| 404 | not found | unknown base, page, turn, thread, discovery snapshot |
| 409 | superseded / read-only conflict | pinned ref whose content changed; write to a Git base |
| 413 | request body too large | body > 64 KiB (`retrievalService` request cap) |
| 422 | searchable but base not ready | base registered, no active generation yet **[inference]**; alternatively 503 with the base named in `message` |
| 429 | rate limit | per-key search rate (llmproxy quota convention) **[inference]** |
| 500 | internal | DB error not mapped; logged, message generic |
| 503 | dependency unavailable | retrieval database not ready (Decodex `requireDatabase` 503, `knowledgeService.ts:303-309`); remote unreachable |

Never throw into the harness: the MCP face returns the error as a tool result
with `isError: true` and the JSON text, and the HTTP face returns the JSON
body with the status; neither closes the connection or raises past the
adapter.

## 5.2 Search semantics

### 5.2.1 Query parsing

Decodex's query is a plain string passed to `to_bm25query` (pg_textsearch) and
to a filler stripper; there are **no field filters** today
(`knowledgeStore.ts:243-278,927-985`). The standalone service keeps the plain
string as the default and adds a minimal, opt-in filter grammar
**[inference]**:

| Form | Meaning |
|---|---|
| bare terms | BM25 query, filler-stripped (see 5.2.2) |
| `"phrase"` | exact phrase; passed to BM25 as a quoted phrase and matched as a contiguous substring for the `matches` lines |
| `path:plans/` | restrict to pages whose path starts with the prefix (same as `knowledge_pages_list` scope) |
| `type:plan` | restrict to OKF concepts of that type (uses `knowledge_concepts.type`) |
| `kb:<name>` | restrict to one base in `knowledge_search_all` (equivalent to per-base `knowledge_search`); ignored in `knowledge_search` |

Filters are AND-ed; a term that is not a recognised `prefix:` is a bare term
(a URL `http://…` or `thread:…` stays a term; `thread:` handles are not
search filters). Parse errors (unbalanced quote, empty filter value) are 400
`query_syntax`. Unknown prefixes are not errors — they are terms — so a
query that looks like `C++:` still searches. **[inference]** `kb:` and `path:`
are the two the explorer and agents actually need (FR-KG15 search lens scopes
to a base; path scoping mirrors the library directory).

### 5.2.2 Scoring (BM25 via pg_textsearch)

Decodex's current implementation, to be kept:

- **Index.** Per base and per generation, a `bm25` index over
  `(title || ' ' || content)` with `text_config='english'`, `b=0.2`
  (`knowledgeStore.ts:681`, index kind `per_graph_bm25_title`,
  `knowledgeStore.ts:171-180`). `b=0.2` is a lowered length normalization,
  measured because gold documents for natural queries are 91k–212k chars
  while outranking fragments are 7–15k (`knowledgeStore.ts:172-176`).
- **Query ladder.** The filler-stripped query first; on zero hits, and only
  when the stripped query has more than three tokens, the three longest
  tokens (`knowledgeStore.ts:266-278`). A query that hits pays for one form.
- **Cutoff.** Rows with distance `>= 0` are dropped (pg_textsearch's negative
  distance; lower is better). Noise queries return 0 results.
- **Echo demotion.** For a question-shaped query of ≥4 tokens, documents
  whose body contains the full query string are moved after the others
  (`knowledgeStore.ts:292-298`).
- **Backend label.** `backend: "bm25" | "lexical"`, reported on the response
  and on each hit. `lexical` is the LIKE fallback when the BM25 index is not
  ready or pg_textsearch is missing (`knowledgeStore.ts:962-971,988-991`).
  The fallback is a contiguous-substring match with a coarse score (0 exact
  title, 10 title prefix, 100 body); it is a **degraded** mode and the label
  tells the caller so.
- **Matches.** Up to 3 trimmed lines containing any query token longer than
  one character, each cut to 240 chars; otherwise the first 240 chars
  (`knowledgeStore.ts:229-234`).

Recommendations, tied to the quality findings
(`docs/evaluations/2026-10-02-kb-search-quality.md`):

| Finding | Recommendation |
|---|---|
| 1 identifier search production-grade (100% gold@10) | **Hold**: do not change tokenization/normalization for identifier tokens; re-run the 58-query harness after any change. |
| 3 paraphrase degradation: `retained` vs `retention` stem divergence | **Address**: pg_textsearch's `english` config stems with its own analyzer; the divergence measured is Porter-stem-level (`retention`/`retained` → different stems). Recommendation: add a **second, query-side normalization** — a light suffix normalizer (strip `-ed`, `-ing`, `-s` only when the remaining stem is ≥4 chars) applied to both query and index text, or use a language config with a wider stemmer. **[inference]** pg_textsearch exposes `text_config` only; a second expression column `search_text = normalize(title||' '||content)` built at index time is the low-risk way. Keep identifier tokens untouched (they rarely carry those suffixes). Target: paraphrase gold@3 from 41% to 70%+ (`2026-10-02-kb-search-quality.md:151-152`). |
| 3 dilution by filler (`how long is`) | **Address**: keep `stripBm25QueryFiller` (already in code, `knowledgeStore.ts:243-258`), and make it the documented query normalizer; expose the stripped form in the response (`query` is the raw; add `queryNormalized`) so callers can debug. **[inference]** |
| 4 length normalization favours fragments | **Address**: keep `b=0.2`; add a **title/heading field weight** — currently title is concatenated with no weight. pg_textsearch v1.3 does not expose per-field weights in one index expression; the workable form is a separate title index and a merged score (`score = min(title_score, body_score)` or a weighted sum), or a title-only boost applied in SQL (`CASE WHEN title ILIKE … THEN score * 0.8`). **[inference]** Recommend the SQL boost first (cheap, no new index), then measure. |
| 5 terminology-confusable queries (0/4 @1) | **Defer**: the distinction document is not lexically distinctive; the fix is discovery/entrypoints orientation, already in the tool guidelines (`knowledgeTools.ts:97-103`). No scoring change; keep the guideline. |
| 6 cross-base selection works | **Hold**: per-base grouping + rank interleave (5.2.3). |
| 7 session-memory turn search topically sound | **Hold**: turn granularity (request+response one document) is the retrieval unit. |

**Embedding/vector channel.** **Recommend no for v1.** Rationale: (a) the
quality findings show recall is complete and the gap is ranking on
natural-language phrasing, which a title/heading weight and stem
normalization address without a model; (b) a vector channel needs a local
embedding model (a new runtime, GPU or CPU budget, model storage) or a remote
API (cost, secrets, data egress of personal session memory); (c) the corpus
is small (hundreds of pages per base) and BM25 over pg_textsearch is already
the fast path; (d) hybrid ranking was explicitly left unbuilt in Decodex
(`retrieval-postgres-backend.md:255-258`). **Pluggable hook:** define a
`SearchBackend` interface (`search(query, scope, limit) -> hits`) with the
BM25 implementation as the default and an optional `vector` implementation
that, when configured, adds a second channel whose hits are merged by
reciprocal-rank fusion with the BM25 hits; the response's `backend` becomes
`"bm25" | "bm25+vector" | "lexical"`. The hook is specified but not
implemented in v1; a base can opt in later without changing the API.

### 5.2.3 Result bounds and grouping

- `knowledge_search`: `limit` default 20, max 100 (`KNOWLEDGE_LIMITS.searchDefault/Max`,
  `knowledgeStore.ts:149-152`); `total` = number returned (not a corpus
  count; `knowledgeStore.ts:985`).
- `knowledge_search_all`: `limit` default 50 (60 when memory is requested),
  max 100; `perKbLimit` default 5 (8 memory), max 50 (`knowledgeService.ts:473-484`;
  the tool schema says max 50, the store constant `perKbMax` is 20 —
  **use 50** as the schema is the agent contract, and note the discrepancy).
  Memory defaults are raised because a memory search federates ~10 session
  bases and a rank-r gold surfaces around merged position r×N
  (`knowledgeService.ts:477-482`).
- **Per-base grouping, not comparable scores.** `groups: [{knowledgeBase,
  results}]`; scores are BM25 distances within one base only. Federation
  merges by **per-base rank round-robin**: every base's rank-1 before any
  base's rank-2, until `limit` is reached (`knowledgeService.ts:533-556`).
  This is the contract the tool description states (`knowledgeTools.ts:70`).
- **`partialFailures`**: `[{knowledgeBase:{name}, message}]` for a base that
  could not be searched (not ready, sync failed, query error). A group with
  zero hits is omitted; `searched` counts bases actually searched.
- **Memory exclusion by default.** `knowledge_search_all` searches memory
  only when `boundaryType: "personal"` or `sourceMode: "session"`, and never
  when `boundaryType: "shared"` or `sourceMode: "git"` is also given
  (`knowledgeService.ts:474-476`; FR-KG7). `knowledge_search` on a memory
  base name (`<project>-sessions`) is allowed with the `memory` capability.
  Discovery never includes memory (`knowledgeTools.ts:55-56`).
- **Turn-level hits.** A hit from a memory base is a turn: `class: "memory"`,
  `ref: decodex://memory/<base>/threads/<threadId>/turn-<n>`,
  `handle: thread:<threadId>#turn-<n>`, and `contentRef` pinned to the turn
  when the hit carries its content address (`knowledgeMemoryNames.ts:41-49`;
  `knowledgeStore.ts:973-984`). The memory URI scheme is kept verbatim so
  existing skills keep working; **[inference]** a new `agentkb://memory/…`
  alias is not added in v1 (one canonical form is simpler).

### 5.2.4 Snippets

`matches` is the Decodex shape: ≤3 trimmed lines containing a query token,
≤240 chars each. **[inference]** Add a `matchLine` (the first match) with
`line` number and a byte range so a UI can highlight; keep `matches` for
compatibility. Highlighting markup is a client concern (the API returns
offsets, not HTML).

## 5.3 Read API

- **Read page** (`knowledge_read_page`, `/bases/{kb}/pages/{path}`): returns
  `path`, `content`, `modifiedAt`, `contentAddress`, `contentRef`,
  `truncated?`, `byteLength?` (`knowledgeStore.ts:892-898`). Content is
  bounded by `maxBytes` (default 49152, min 1024, max 524288; the schema says
  max 524288, the store clamps to 512 KiB — same value). Truncation is
  reported as `truncated: true` plus `byteLength` (the full byte length), and
  the cut never splits a UTF-8 sequence (`knowledgeStore.ts:885-890`).
- **Read by ref** (`knowledge_read_ref`, `/refs/resolve`): resolves
  `<kb>:<path>[#anchor]`, `decodex://knowledge/<kb>/pages/<path>[#anchor]`,
  and (compatibility) `arboretum://…`; returns the page with `headings`
  (`[{level, text, anchor}]`), `contentAddress` (page), `sectionAddress`
  when an anchor is given (sha256 of the section's bytes from its heading to
  the next heading of the same or higher level), and `contentRef` (the ref
  pinned to the cited unit) (`knowledgeStore.ts:903-920`;
  `knowledgeContentAddress.ts:51-95`). A pinned ref (`~sha256:<hex>` before
  the anchor) returns the cited content only, or **fails closed 409**
  `superseded: <ref> now holds other content (cited ~X; current is ~Y)` /
  404 `unavailable` (`knowledgeContentAddress.ts:103-109`; FR-KG16).
- **Read turn** (`knowledge_read_ref` with `thread:<id>#turn-<n>` or
  `decodex://memory/<base>/threads/<id>/turn-<n>`): returns `class: "memory"`,
  `ref`, `handle`, `contentAddress`, `contentRef`, `title`, `content`
  (bounded, with `…[truncated]`), `metadata`, `previous` and `next` (the
  neighbouring turns in the same thread, `{path, ref, title}` or null)
  (`knowledgeMemoryStore.ts:281-313`; neighbours ±1). A bare `thread:<id>`
  lists the thread's turns (`knowledgeMemoryStore.ts:315-329`). A memory URI
  in any other tool is 400 (`knowledgeService.ts:431-433`).
- **Browse pages** (`knowledge_pages_list`): one directory level, sorted
  directories-first; `{pages:[{name,type,path,modifiedAt?}]}`
  (`knowledgeStore.ts:857-877`). **[inference]** add `limit`/`offset` for
  large bases; Decodex returns the whole listing (the explorer caps display
  at 300 rows, `knowledgeExplorerModel.ts:30`).
- **Manifest** (`knowledge_get`): `KbManifest` (`knowledgeContract.ts:40-64`)
  plus `class: "memory"` for memory bases; `authority: "local"`,
  `indexGeneration`, `stats`.

## 5.4 Graph and discovery API

- **Links** (`knowledge_links` / `links_ref`): outbound links of a page,
  `{source, links:[{kind, raw, label, target, targetRef, anchor, line,
  context, resolvedTarget?}]}` (`knowledgeStore.ts:1022-1039`). `resolve:
  true` adds `resolvedTarget` for internal page links.
- **Hypertext** (`knowledge_hypertext_ref`): headings with anchors, links
  with resolution state, backlinks (`knowledgeStore.ts:1041-1059`).
- **Backlinks** (`knowledge_backlinks_ref`): `{source, backlinks,
  memoryBacklinks?}` — memory backlinks are their own group, never mixed
  (`knowledgeService.ts:396-402`; `knowledgeMemoryStore.ts:256-279`). A
  memory backlink carries `class: "memory"`, `memoryBase`, `ref`, `handle`,
  `mention`, `origin`, `engine`, `startedAt`.
- **Unresolved links** (`knowledge_unresolved_links`): links whose target
  page or anchor does not exist, `{knowledgeBase, links:[{source, …Link}]}`
  (`knowledgeStore.ts:1108-1117`), limit default 100, max 500.
- **Entrypoints** (`knowledge_entrypoints`): ranked by
  `inbound×5 + outbound×1.5 + min(headings,20) − unresolvedOutbound×3`
  (`knowledgeStore.ts:1079-1106`), limit default 10, max 100.
- **OKF concept graph** (`knowledge_graph`): concepts (id, path, ref, type,
  title, description, tags) and typed edges (`supersedes`, `depends_on`,
  `relaxes`, `library_link`, `markdown_link`, `citation`), bounded to 500
  concepts and 2000 edges with `truncated: true` when either bound is hit
  (`knowledgeStore.ts:1119-1138`; `KNOWLEDGE_LIMITS.graphMaxConcepts/Edges`).
  `type` filters concepts by OKF type. Local bases only; a remote name is a
  400.
- **Discovery** (`knowledge_discovery`): `{knowledgeBase, status,
  extractorVersion, configHash, generation, contentRevision, generatedAt,
  updatedAt, metadata, discovery:{catalog, topConcepts, conceptMap,
  clusters, entrypoints}}` (`knowledgeStore.ts:993-1010`). `refresh: true`
  rebuilds the snapshot; `reindex: true` syncs the source first then
  rebuilds (`knowledgeService.ts:388-391`). `discovery_all` groups per base,
  never memory (`knowledgeService.ts:560-585`).

## 5.5 Errors and validation

Strict validation, ported from `validateKnowledgeToolArgs`
(`knowledgeTools.ts:115-142`):

- unknown field → `does not accept "<key>" (accepted: …)`;
- wrong type → `must be a string|integer|boolean`;
- enum miss → `must be one of …`;
- integer out of range → `must be at least N` / `must be at most N`;
- missing required (or empty string) → `requires "<key>"`;
- string longer than 16 384 chars (except `content`) → `is too long`.

Nothing is coerced. The same validator serves the HTTP query/body and the MCP
arguments; a bad argument is a named error, never a silent default. Body
limit 64 KiB; a larger body is 413. **[inference]** The HTTP face validates
query parameters against the same property table (so `limit=abc` is
`knowledge_search.limit must be an integer`, not a clamped default).

Error codes (stable `code` values, `type: "kb_error"`): `unknown_tool`,
`unknown_field`, `wrong_type`, `enum_value`, `out_of_range`, `missing_required`,
`too_long`, `bad_reference`, `query_syntax`, `not_found`, `capability_required`,
`missing_key`, `unknown_key`, `key_revoked`, `superseded`, `unavailable`,
`read_only`, `not_ready`, `unreachable`, `internal`.

## 5.6 CLI

`agentkb` mirrors the `kb` CLI at `~/.agents/knowledge` (`kb.py:507-539`):
`search`, `keyword`, `sql`, `show`, `links`, `tags`, `clusters`, `stats` —
with `--json` on the query verbs and `--limit` on the list verbs. The
standalone CLI maps onto the HTTP API:

```
agentkb search "qemu vm" [--kb NAME] [--limit 20] [--json]   # knowledge_search(_all)
agentkb keyword "isolated" [--kb NAME] [--json]              # phrase query
agentkb show <ref|kb:path|thread:id#turn-n> [--max-bytes N]   # read_ref
agentkb links <ref>                                           # links + backlinks
agentkb clusters [--kb NAME]                                  # discovery clusters
agentkb stats [--kb NAME]                                     # status / manifest
agentkb sql "<SELECT …>" [--json]                             # see below
agentkb mcp [--stdio]                                         # MCP over stdio
```

- `agentkb` connects to `http://127.0.0.1:<port>` (or `AGENTKB_URL`), using
  `AGENTKB_TOKEN` or a key file (0600). Without a token and with the service
  absent, `search/show/links` fall back to a local read-only SQLite snapshot
  **[inference]** — this is the same design as `kb.py` (canonical Markdown,
  derived index), so a human without the service can still browse. If the
  snapshot is absent the CLI exits 2 with `no index; run agentkb index`.
- **Read-only SQL escape hatch: recommend yes, as an admin-only, local-only
  verb.** The `kb` CLI's `sql` is a first-class mode (`kb.py:407-432`), and
  humans use it for structured filters the API doesn't expose. In the
  service it must not be an unauthenticated HTTP endpoint: the database
  holds personal session memory (FR-KG7) and arbitrary SQL would bypass the
  `memory` capability. Recommendation: `agentkb sql` runs only when the CLI
  holds an `admin` key **and** the query is a single `SELECT`/`WITH`/`EXPLAIN`
  statement with no `;` inside, executed through a read-only Postgres role
  (`SET default_transaction_read_only = on`) with a statement timeout and a
  row cap (1000). It is **not** exposed over HTTP/MCP. **[inference]** This
  matches `kb.py`'s statement guard (`only SELECT/WITH/EXPLAIN allowed`,
  `only one statement allowed`) and adds the Postgres role as the real
  boundary.

## 5.7 Open questions

1. **MCP transport default.** Streamable-http at `/kb/mcp` or stdio
   (`agentkb mcp`)? DSH plugins that register MCP servers (Codex in Decodex
   uses a stdio ux-mcp server; the OS has no MCP plugin yet — the existing
   `dsh/plugins/*` are a sandbox provider and an XMPP wake, not MCP) —
   which does the DSH integration section expect? The API is the same; the
   transport is the integration's choice. **unverified** what DSH's plugin
   API exposes for MCP today.
2. **Key issuance.** llmproxy's keys live in its state dir with its own
   `key issue`; does the knowledge service get its own key store, or reuse
   the broker's agent tokens (whose SHA-256 hashes are already in the
   controller SQLite, `src/agentosd.py:81-90`)? Reusing broker tokens gives
   free agent identity but couples the two services' lifecycles.
3. **`perKbLimit` max.** The tool schema says 50, the store constant says 20
   (`knowledgeTools.ts:73`, `knowledgeStore.ts:155`). Which is the contract?
   This section recommends 50 (the agent-facing schema).
4. **`generation` on every result.** Add it (recommended) or keep Decodex's
   placement (manifest + discovery only)? Adding is a small widening of the
   hit shape; check no existing skill does strict shape validation.
5. **Filters in the query grammar** (`path:`, `type:`, `kb:`, phrases) are
   new; confirm no existing skill sends a literal `path:foo` as a term
   (a search for the string `path:` would now filter). Mitigation: only
   recognise a prefix when the value is non-empty and the prefix is one of
   the known three.
6. **Vector hook.** The interface is specified; who owns the embedding model
   when it is enabled (the OS flake, a local model, or a remote API)? Not in
   v1.
7. **Remote federation.** v1 has none; does the spec want the `@remote`
   suffix reserved for a future Arboretum federation, or removed from
   reference parsing entirely?
