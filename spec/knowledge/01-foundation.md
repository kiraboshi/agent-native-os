---
type: spec
title: "1. Foundation: what carries over, what changes"
description: Design section of the knowledge system specification: 1. Foundation: what carries over, what changes.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 1. Foundation: what carries over, what changes

Status: draft section. It is read-only research: it describes Decodex and
agent-native-os as they are today and recommends how to port them. Nothing
here is implemented.

**Sources.** Decodex is cited from the local checkout `HEAD` `66d9abc2`
(2026-11-22). Where `origin/main` (`43366864`, 2026-12-22) differs, the text
says so. Citations have the form `path:line` or `file#symbol`. Short names
(`knowledgeSchema.ts`, `retrievalValidate.ts`, …) are relative to
`decodex/src/main/`. agent-native-os is cited from `c0dbf3c`.

**Labels.** `[RULED]` marks a requirement or ruling in
`docs/prd-functional-requirements.md` (FR-KG*, FR-RD*) or in a decision record.
`[inference]` marks our own recommendation or reading, not a Decodex fact.
`unverified` marks something we could not confirm.

---

## 1.1 What Decodex's knowledge base is, in one paragraph

A PostgreSQL schema (`schema_meta` plus 15 `knowledge_*` tables) holds two
kinds of **base**:

- **Project libraries.** A library is Git-sourced, `source_mode = 'git'`, and
  shared by default. Its rows are a rebuildable projection of Markdown pages
  at one recorded revision of a repository's `docs/` path
  (`knowledgeSchema.ts:8-16`).
- **Session memory.** A memory base is `source_mode = 'session'` and
  `boundary_type = 'personal'`. It is projected from agent-engine transcripts,
  never from Git.

Every derived row belongs to one **index generation**. Readers follow
`knowledge_bases.active_generation`, and a rebuild writes the next generation
beside the active one, validates it, then swaps the pointer in one transaction
(`knowledgeStore.ts:10-29`, `knowledgeSchema.ts:263-276`).

Agents reach the data through 17 tools
(`knowledgeTools.ts#KNOWLEDGE_TOOLS`). Their names, arguments and result shapes
are Arboretum's MCP contract, with Decodex additions (`knowledgeTools.ts:4-16`).
A service routes each call to a local base, a memory base, or an Arboretum
**knowledge remote**, and federates across all of them
(`knowledgeService.ts:1-39`).

---

## 1.2 Invariants that must carry over (same meaning)

Each invariant below names where it is stated today. "Keep" means the
OCaml service must reproduce the behaviour. Where an item is reinterpreted
for the OS, §1.4 says how.

### Class separation: knowledge is not memory

| # | Invariant | Why | Source |
|---|---|---|---|
| K1 | Session and thread history is **memory, never knowledge**. It is never ingested into a library or any other knowledge base. It is served only as a memory base. | An agent's history is provisional and not authority. Mixing it into curated docs would poison search. | FR-KG7 (`prd:1196`); `knowledgeMemoryStore.ts:6-11` |
| K2 | **Memory never appears in ambient results.** Memory is excluded from `knowledge_search_all` and `knowledge_discovery_all` unless the caller asks with `boundaryType: "personal"` or `sourceMode: "session"`. Discovery never includes it. | Ambient federation must not put private history into ordinary lookups. | `knowledgeService.ts:474-476`, `:560-564`; `knowledgeTools.ts:54-56` |
| K3 | **Every memory surface is labelled.** The manifest, every search hit, every turn read and every backlink carry `class: "memory"`. Hits, turns and backlinks also carry `thread:<id>#turn-<n>` and the memory URI. | The agent must be able to tell memory from knowledge at the point of use. | `knowledgeMemoryNames.ts#memorySearchHit` (`:41`); `knowledgeStore.ts:407`, `:973-983` |
| K4 | **Memory backlinks are a separate group.** A library page's backlinks never mix memory into the knowledge list. Turns that mention the page come back in their own `memoryBacklinks`. | Memory links to a page are a query, not a hypertext edge. | `knowledgeService.ts:396-402`; `knowledgeMemoryStore.ts:13-16` |
| K5 | **The personal boundary and `source_mode`.** A memory base is `boundary_type = 'personal'` with `source_mode = 'session'`. A library is `shared` and `git`. | Filters key on these two columns. | `knowledgeMemoryStore.ts:8-10`; `knowledgeService.ts:366-368` (`areaOf`) |

### Library source: Git at a pinned revision

| # | Invariant | Why | Source |
|---|---|---|---|
| K6 | A library is read from Git at **one resolved revision**. A sync costs a **fixed number of Git invocations** regardless of page count (`rev-parse`, `ls-tree`, `cat-file --batch`). | Per-file spawns are too costly (Decodex measured endpoint-agent inspection per exec), and the index must be a projection of one commit. | FR-KG2 (`prd:1186`); `knowledgeGitSource.ts:1-19` |
| K7 | **Bounded listing.** At most 5,000 pages, 2 MiB per page, 64 MiB total. Pages are skipped by name when they are over a bound. A listing that hit a bound is `complete: false`, and a sync **never deletes** pages on an incomplete listing. | A partial read must not look like a deletion. | `knowledgeGitSource.ts:26-31`; `knowledgeStore.ts:609`; FR-KG2 |
| K8 | **The revision rule.** The default branch is `origin/HEAD`'s branch when it exists locally, else `HEAD`. | Every clone of the same repo indexes the same branch. | FR-KG1; `knowledgeService.ts#defaultKnowledgeRef` (`:129-140`) |
| K9 | **Freshness.** A read runs `git rev-parse` and syncs only when the ref moved or the base was never synced, at most once per base per minute. A sweep keeps bases fresh with no read traffic (every 10 min), and `knowledge.autoSync: false` stops every automatic path. A sweep never writes the repository. | Fresh without per-read cost, and without surprising Git writes. | FR-KG5, FR-KG17; `knowledgeService.ts:63-65`, `:317-327`, `:262-279` |
| K10 | **All derived rows are rebuildable** from the Git source, by deleting the library and re-syncing it. | Generations and drops are safe because the source is Git. | `knowledgeSchema.ts:8-12`; FR-KG2 |

### Generations: rebuild beside, validate, atomic swap

| # | Invariant | Why | Source |
|---|---|---|---|
| K11 | **One active generation per base.** Readers use `active_generation`. | Readers never see a half-built index. | FR-KG9; `knowledgeSchema.ts:47-61` |
| K12 | **A rebuild writes generation N+1 beside the active one**, in batches of 200 pages, while reads continue on the active one. Only one `building` generation is allowed per base. A build that stops making progress for 30 minutes is abandoned. | No downtime and no concurrent writers. | `knowledgeStore.ts:705-776`; `KNOWLEDGE_LIMITS` `:149-169` |
| K13 | **Validation gates the swap.** Page count must match the source. Up to 3 canary queries (drawn from the previous generation's entrypoints) must hit. Unresolved links must be at most `max(ceil(prev×1.5), prev+10)`. | A broken build must not replace a working one. | FR-KG9; `knowledgeStore.ts:824-846`, `:324-327` |
| K14 | **The swap is one transaction under a per-base lock** (`pg_advisory_xact_lock`). The swap is refused as `stale` when a sync advanced the source revision, or the active pointer moved, during the build. | Two instances sharing a database must not race. | `knowledgeStore.ts:750-766`, `:576`; FR-KG2, FR-KG9 |
| K15 | **Retirement.** A retired generation is dropped in batches of 5,000 rows after a 60 s grace period. A failed generation is dropped at once. The active generation is never dropped. | Space is reclaimed without pulling a generation from under a reader. | `knowledgeStore.ts:787-822`; FR-KG9 |
| K16 | **BM25 indexes are per base and generation.** Each is a partial pg_textsearch index on `(title \|\| ' ' \|\| content)` with `b=0.2`. Its lifecycle is recorded in `knowledge_index_states` under the kind `per_graph_bm25_title`. | A new index kind or extractor rolls the lifecycle without touching the active index. | `knowledgeStore.ts:180`, `:304-306`, `:664-691`; FR-KG9 |

### Content addresses and the ledger

| # | Invariant | Why | Source |
|---|---|---|---|
| K17 | A **content address** is `sha256:<hex>` over the bytes of a citable unit. The units are a page, a section (heading to the next heading of the same or higher level), a memory turn, and a generation's library snapshot. The snapshot is the hash of the sorted `path<TAB>address` lines, a Merkle root. | The same bytes always get the same name, so provenance is content and not location. | FR-KG16; `knowledgeContentAddress.ts#contentAddress`, `#markdownSections`, `#libraryRoot` (`:25`, `:55`, `:98`) |
| K18 | **Pinned references.** Any reference form may be pinned with `~sha256:<hex>` before the anchor. A pinned read returns exactly the cited bytes or fails closed with `409 superseded` (naming the current address) or `unavailable`. | A citation never silently changes meaning. | `knowledgeContract.ts:82-88`, `:115-119`; `knowledgeStore.ts:903-920`; FR-KG16 |
| K19 | **`contentRef` on every hit.** Reads and search hits, library and memory alike, return `contentAddress` (and `sectionAddress` when an anchor is given) plus `contentRef`. | Agents cite a pinned reference. | `knowledgeStore.ts:897`, `:974-984`; FR-KG16 |
| K20 | **The ledger outlives generations.** `knowledge_content_ledger` records every issued address (unit, base, path, anchor, first and last revision, Git blob id, first and last sighting). Dropping a generation never removes it, and it has no generation column. | Addresses stay resolvable while the Git history exists. | FR-KG16; `knowledgeSchema.ts:21-24`, `:378-403`; `knowledgeStore.ts:539-553` |

### Concepts, hypertext, discovery

| # | Invariant | Why | Source |
|---|---|---|---|
| K21 | **OKF concepts.** A page with OKF frontmatter (a non-empty `type`) becomes a concept with typed edges. The core edge types are `markdown_link`, `citation`, `derived_from`, `promoted_from`. The library adds `supersedes`, `depends_on`, `relaxes` and `library_link` (from a `links:` map) in `libraryEdges.ts`, without editing the vendored core. | The project library's relations become a queryable graph. | FR-KG3; `core/okf.ts:1-14`; `libraryEdges.ts:1-13`, `:42` |
| K22 | **Hypertext index.** Each page gets headings with anchors, outbound links with resolution state (`resolved_exists`, `resolved_anchor_exists`), backlinks, entrypoints and unresolved links. The processor version is `hypertext-v1`. | Structure can be followed without re-parsing Markdown. | FR-KG3; `core/hypertext.ts:10`; `knowledgeStore.ts:623-635`, `:1079-1099` |
| K23 | **Deterministic discovery.** A snapshot is a pure function of the page text, the base's glossary and the extractor version: catalog, top concepts, concept map, clusters, entrypoints. The extractor version and `config_hash` are recorded per generation. A default-extractor change takes effect only through a rebuild. | The same corpus always yields the same graph, so snapshots can be compared across generations. | FR-KG11; `knowledgeExtractors.ts:1-13`, `:50-61`; `rakeV2.ts:1-26`; `knowledgeStore.ts:637-659` |
| K24 | **Extractor versions are data.** `rake-v1` is Arboretum's pipeline, vendored. `rake-v2` is the default for libraries: it scrubs code noise, densifies phrases, caps document frequency at 35%, aligns to the glossary and weights structure ×1.5. `rake-v2-memory` adds removal of stack traces, log lines and diffs. | The extractor is part of the index identity. | FR-KG11 (`prd:1209-1215`); `knowledgeExtractors.ts:44-53` |

### Search

| # | Invariant | Why | Source |
|---|---|---|---|
| K25 | **BM25 via pg_textsearch.** It is preloaded and registered, and there is no tsvector fallback (FR-RD3). Inside a ready database, one base falls back to a **labelled** lexical scan only while its BM25 index is not ready, and results say `backend: "bm25" \| "lexical"`. | Ranking quality is the reason for the backend, so degradation must be visible. | FR-RD3, FR-KG3; `retrievalValidate.ts:1-30`; `knowledgeStore.ts:927-986` |
| K26 | **Query shaping was measured.** Filler words are stripped, and on zero hits the query falls back to its three longest terms. Documents that echo a question verbatim are demoted. | Natural-language queries missed gold documents (2/17 @1 for paraphrase). | `knowledgeStore.ts:243-298`; `docs/evaluations/2026-10-02-kb-search-quality.md` findings 3–4 |
| K27 | **Federated results are interleaved by per-base rank, not by score.** Scores are never compared across bases, and `partialFailures` names every base that failed. | A large base's deep ranks must not crowd out a small base's best hit. | `knowledgeService.ts:533-557`; FR-KG6 |

### Agent surface

| # | Invariant | Why | Source |
|---|---|---|---|
| K28 | **Strict argument validation.** An unknown field, a wrong type, an out-of-range integer or a missing required field is a named error. Nothing is coerced. | A typo must not silently widen a query. | FR-KG4; `knowledgeTools.ts#validateKnowledgeToolArgs` (`:115-142`) |
| K29 | **Bounded results that stay valid JSON.** Results are cut structurally (string and array limits) and marked. Page content is cut to a byte limit (default 48 KiB, max 512 KiB) with `truncated` and `byteLength` set. List limits are clamped per tool. | A result must fit a model's context without becoming invalid JSON. | FR-KG4; `knowledgeTools.ts#formatKnowledgeToolResult` (`:147-156`); `knowledgeStore.ts:885-890` |
| K30 | **Failures come back as `{ error, status }`**, never as exceptions to the engine. | Agents can recover from a tool error; a crash loses the turn. | FR-KG4; `knowledgeService.ts:358-369` |
| K31 | **Reference grammar.** `<kb>:<path>[#anchor]`, `decodex://knowledge/<kb>/pages/<path>`, `arboretum://…`, `thread:<id>[#turn-n]` and `decodex://memory/<base>/threads/<id>/turn-<n>`. Unsafe paths (backslash, `.`, `..`, empty segments) are rejected. | Handles are a stable, routable, collision-free contract. | `knowledgeContract.ts:9-17`, `:99-108`, `:115-149`, `:192-211` |
| K32 | **Libraries are read-only to agents.** `knowledge_write_page` on a library is refused with a `409` explaining that write-back is a Git change. A remote write is refused with `403`. | The library is a projection of Git; agents edit the worktree. | FR-KG1; `knowledgeService.ts#writePage` (`:467-471`); `knowledgeContract.ts:28-36` |
| K33 | **Remote bases are not copied.** Every read goes through the remote's own API under its own authorization. Scores are never merged with local ones, and remote results are annotated (`authority: "remote"`, name `kb@remote`). | Authority stays with the remote. | FR-KG6; `knowledgeRemote.ts:1-18`; `knowledgeService.ts:620-634` |

### Memory safety

| # | Invariant | Why | Source |
|---|---|---|---|
| K34 | **Redaction before storage.** Twelve pattern families (private keys, provider keys, GitHub/Slack/AWS/Google tokens, JWTs, bearer, URL credentials, labelled secrets) are replaced with `[redacted:<kind>]`, keeping line counts. A per-kind count is recorded on the turn. | A memory base must never become a credential store. | FR-KG13; `knowledgeRedaction.ts:1-18`, `:20-56` |
| K35 | **Turn size bounds.** A request is cut at 6 KiB and a response at 10 KiB. Each thread holds at most 400 turns, and a record at most 64 MiB. | Storage stays bounded per turn. | FR-KG13; `knowledgeMemorySource.ts#MEMORY_LIMITS` (`:120-125`) |
| K36 | **Retention.** Locally `HEAD` uses a finite window; `origin/main` defaults to `keep` and never evicts (decision 2026-11-10). Only turns inside the discovery window (default 30 days) feed discovery, with at most 12 candidates per turn. | Durable memory, bounded noise. | `prd:1224-1229`; `origin/main:prd:1279-1286`; `knowledgeMemoryStore.ts:34-40` |
| K37 | **Incremental ingestion.** A transcript is re-parsed only when its `(mtime, size)` changed. A run handles at most `maxFiles` transcripts, so a backfill spans several runs and is resumable and idempotent. | Backfills must not be one unbounded job. | `knowledgeMemorySync.ts:1-24`; `knowledgeSchema.ts:361-374` |

### Operations

| # | Invariant | Why | Source |
|---|---|---|---|
| K38 | **Leased jobs.** `knowledge_index_jobs` holds the queue. Leases are taken with `FOR UPDATE SKIP LOCKED`. One open job exists per `dedupe_key` (a partial unique index). A lost lease is surfaced to the handler as `KnowledgeJobLeaseLost`. Failures are requeued with backoff until `max_attempts`. A deferral refunds the attempt. | Two instances split work and never duplicate it. | `knowledgeJobs.ts:1-25`, `:88-185`; FR-KG10 |
| K39 | **Separate indexer.** Index work runs on an indexer with its own connection pool, so it never queues behind or ahead of reads. | A backfill must not delay agent queries. | FR-KG10; `retrievalWorker.ts:1-14`; `knowledgeIndexer.ts:1-14` |
| K40 | **Disk headroom.** A rebuild or backfill is deferred unless at least `2 × current size + 5 GiB` is free. The deferral is named `disk-headroom: …`. | The host's disk is the binding resource. | `knowledgeWorkerOps.ts:89`, `:105-135`; FR-KG10 |

### Database custody

| # | Invariant | Why | Source |
|---|---|---|---|
| K41 | **Validation before ready.** Each step is a named refusal: PostgreSQL ≥ 14; `pg_textsearch` preloaded and a registered `bm25` access method; schema owned by the connecting role; schema version no newer than the build supports. Migration of an owned schema happens in one transaction. | Fail closed on a wrong database. | FR-RD3, FR-RD9; `retrievalValidate.ts:1-30`, `:164-222` |
| K42 | **Schema version stamp.** `schema_meta.schema_version` is stamped on first use. A newer version is a refusal, never a silent downgrade. | Forward-only, explicit migrations. | FR-RD9; `retrievalValidate.ts:40-43` |

---

## 1.3 Full table inventory

Source: `knowledgeSchema.ts`. `RETRIEVAL_SCHEMA_VERSION = 4`
(`retrievalValidate.ts:43`). There is no version 5 or later at `origin/main`
(the schema file is unchanged there). The generation column is added to every
table in `KNOWLEDGE_GENERATION_TABLES` (`knowledgeSchema.ts:50-61`).

| Table (v) | Purpose | Key columns | Generation-scoped? |
|---|---|---|---|
| `schema_meta` (v1) | Schema version stamp | `schema_version` (`retrievalValidate.ts:164-186`) | No |
| `knowledge_bases` (v2; `active_generation` v3) | Base registry | `name` UNIQUE, `scope_type`, `boundary_type`, `source_mode`, `source_config` jsonb, `source_status`, `source_last_revision`, `active_generation` | No. It holds the pointer |
| `knowledge_search_documents` (v2, +v3) | Search document per page (`area` = `pages`) or turn (`turns`) | `area`, `path`, `title`, `content`, `content_hash`, `metadata`; UNIQUE `(kb, gen, area, path)` | Yes |
| `knowledge_index_states` (v2, +v3) | Per-index lifecycle | `index_kind`, `index_name`, `status`, `document_count`, `last_error`; UNIQUE `(kb, gen, kind)` | Yes |
| `knowledge_concepts` (v2, +v3) | OKF concepts | `concept_id`, `path`, `type`, `title`, `description`, `resource`, `tags`, `frontmatter`, `body`, `content_hash` | Yes |
| `knowledge_edges` (v2, +v3) | Typed edges | `source_concept_id`, `source_path`, `edge_type`, `target_concept_id`, `target_path`, `target_resource`, `label`, `metadata` | Yes |
| `knowledge_source_files` (v2, +v3) | Materialized-file ledger for incremental sync | `path`, `source_kind`, `source_revision`, `content_hash`, `size_bytes`, `deleted_at`; UNIQUE `(kb, gen, path, kind)` | Yes |
| `knowledge_source_sync_runs` (v2, +v3) | Sync history | `source_revision_before/after`, `trigger_kind`, `status`, `changed/deleted/unchanged_count`, `created_by_principal` | Yes |
| `knowledge_phrase_candidates` (v2, +v3) | Extracted phrases | `path`, `content_hash`, `extractor_version`, `phrase`, `normalized_phrase`, `concept_key`, `score`, `frequency`, `word_count` | Yes |
| `knowledge_discovery_snapshots` (v2, +v3) | Discovery output | `extractor_version`, `config_hash`, `content_revision`, `status`, `catalog`, `top_concepts`, `concept_map`, `clusters`, `entrypoints` (all jsonb) | Yes |
| `knowledge_hypertext_documents` (v2, +v3) | Per-page hypertext | `path`, `processor_version`, `title`, `content_hash`, `byte_length`, `word_count`, `heading_count`, `headings` jsonb | Yes |
| `knowledge_hypertext_links` (v2, +v3) | Outbound links | `source_path`, `processor_version`, `ordinal`, `kind`, `raw`, `label`, `target`, `target_knowledge_base`, `target_path`, `target_ref`, `anchor`, `line`, `context`, `resolved_exists`, `resolved_anchor_exists` | Yes |
| `knowledge_index_generations` (v3, +v4 `content_root`) | Generation records | `generation`, `status`, `extractor_version`, `processor_version`, `config_hash`, `source_revision`, `reason`, `counts`, `validation`, `started/completed/activated/retired_at`, `content_root` | No. It is the registry |
| `knowledge_index_jobs` (v3) | Leased work queue | `kind`, `status`, `priority`, `dedupe_key`, `payload`, `progress`, `result`, `attempts`, `max_attempts`, `lease_owner`, `lease_expires_at`, `heartbeat_at`, `available_at` | No |
| `knowledge_memory_files` (v3) | Transcript ingestion state | `path` PK, `engine`, `mtime_ms`, `size_bytes`, `thread_id`, `knowledge_base_id`, `turn_count`, `status` | No |
| `knowledge_content_ledger` (v4) | History of issued content addresses | PK `(address, knowledge_base, path, anchor)`, `unit`, `first/last_revision`, `git_object`, `first/last_seen_at` | No. By design it outlives generations |

**BM25 indexes** are not tables. Each is a partial index named
`ix_kn_bm25t_<kb hex>_g<gen>` on `knowledge_search_documents` (version 2's
per-base indexes were dropped by the v3 migration) (`knowledgeSchema.ts:305-311`;
`knowledgeStore.ts:304-306`). `origin/main` also drops the superseded v2
name (`legacyKnowledgeBm25IndexName`, `origin/main:knowledgeStore.ts:309`)
and adds a corrupt-index `REINDEX` path (`isCorruptBm25Error`,
`origin/main:knowledgeStore.ts:316`, `:710-718`). Neither is at `HEAD`.

**Three kinds of row.** The schema header sorts rows by how they are
reproduced (`knowledgeSchema.ts:8-24`):

- Derived rows are rebuildable projections of Git.
- Memory rows project transcripts within the retention window.
- History rows (`knowledge_content_ledger`), bookkeeping rows (generations,
  sync runs) and queue rows are not projections.

---

## 1.4 What is Decodex-specific and must NOT carry over

| Decodex mechanism | Where | Replacement in agent-native-os |
|---|---|---|
| Electron IPC channels (`knowledge:*`, `retrieval:*`) and the renderer plugin runtime permission (`retrieval`, `knowledge:read`, `knowledge:memory`) | FR-RD8, FR-KG15 | HTTP/JSON (or a Unix-socket JSON-RPC) surface plus the CLI, with the auth model of §1.5 D6 [inference]. |
| Two `worker_threads` with own pools; main-thread routing, and sync file probes via `syncFs` | FR-RD5, FR-KG8; `retrievalWorker.ts:1-14` | Eio domains inside one OCaml process, each with its own PG connection pool (§1.5 D7). |
| Retrieval profile store and OS-encrypted secret custody; keychain gate; reconnect supervisor | FR-RD1, RD2, RD10, RD10a; `retrievalStore.ts` | One database configured on the service's systemd unit (`EnvironmentFile`, like `systemd/agentosd.service`). The password lives in a root-readable env file, not in the broker token store. |
| Docker provisioning of PostgreSQL, bind to loopback, "no bundled PostgreSQL" | FR-RD7 | The OS owns PostgreSQL as a package or systemd service. The knowledge service **consumes** it, refuses if `pg_textsearch` is missing, and never provisions. |
| Decodex `userData` paths: `knowledge-remote-secrets.json`, `remote-transcripts/`, per-engine data roots (`~/.codex`, `~/.gemini`, `~/.zcode`, `~/.claude`, DSH transcripts) | `knowledgeRemote.ts:15-17`; `knowledgeService.ts:91-112`; `knowledgeMemorySource.ts:626-730` | **Engine source adapters** registered by path and format. Each engine's own data root is named in its adapter (e.g. a DSH cell's `DSH_HOME`). The mirror and job files of FR-KG12 stay Decodex-specific. |
| Engine parsers (codex, pi, omp, claude, zcode, dsh) and "automated thread" detection from Decodex's board, routines, fleet and worktree registry | `knowledgeMemorySource.ts:75`, `:173-523`, `:523-611` | Generic turn model plus one adapter per harness (§2 of the spec, other section). Automated-origin flags become adapter-supplied metadata. |
| Project registry: `deps.projects()` returning `{id, root}` from Decodex's project store; derived base name from `path.basename(root)`; `projectId` on `source_config` | `knowledgeService.ts:174-204`, `:212-227`; `knowledgeStore.ts:427` | OS-level project registration (§3 of the spec): a `projects` row `(id, name, root, owner_principal)`, plus explicit library entries `(project, repo_root, ref, path, name)`. |
| Windows/macOS specifics: Defender/ThreatLocker per-exec cost, the macOS keychain trust probe (FR-RD10a), `.decodex` worktrees | FR-RD10a; `knowledge-memory-and-reindexing.md §2` | Linux only. The fixed-spawn Git snapshot (K6) is still kept, but for cost and simplicity, not for endpoint AV. |
| Title-bar indexer widget and the knowledge explorer UI | FR-KG14, FR-KG15 | Service status JSON (`/v1/indexer/status` or similar) plus a CLI status command. Any UI is out of scope. |
| Arboretum remote credentials (`ak_…` keys, OIDC JWTs, OpenFGA) | `knowledgeRemote.ts:1-12`; FR-KG6 | Remote sources of the same service type, authenticated by bearer token with the same trust model as broker tokens (§1.5 D6). |
| `decodex://` and `arboretum://` URI schemes | `knowledgeContract.ts:23-24` | Keep as **accepted input** for compatibility; emit one canonical scheme (§1.5 D5). |

---

## 1.5 Decisions to revisit for an OS-level service

Each item gives the Decodex position, a recommendation and why.

**D1. Schema ownership and migrations.**
- Today: the schema lives inside the retrieval schema named by the profile,
  and `schema_meta.schema_version` is stamped (FR-RD9).
- Recommendation: the OCaml service owns the schema and its migrations. Use
  an embedded ordered migration list (each version a fixed set of SQL
  statements) and keep the version integer in `schema_meta`. Reject a schema
  that is newer than the build. Refuse to migrate a schema owned by another
  role.
- Reuse the Decodex DDL as the v1 baseline and skip its v2→v3/v4 dance. Keep
  table and column names, since they document the design.
- Open sub-question: the schema name, and whether one database can be shared
  with a future service. `[inference]` Use a dedicated schema
  `agentos_knowledge`.

**D2. Naming: "knowledge base" vs "library" vs "memory".**
- Today: the word "base" covers both libraries and memory. Only the
  `class` and `source_mode` columns tell them apart.
- Recommendation: model them as two types at the API boundary, `library` and
  `memory`, backed by the existing columns. Keep `class: "memory"` on every
  memory payload (K3). Do not rename `knowledge_bases` or the tools yet.
- Rationale: the FRs and the tool docs already tell agents "memory is not a
  knowledge base", but the data model says otherwise. The API can say it
  plainly at little cost. `[inference]`

**D3. Where state lives.**
- Today: PostgreSQL under the user's profile; settings in `userData`.
- Recommendation: a fixed layout, mirroring `llmproxy`'s state dir
  (`ocaml/llmproxy/README.md`: `/var/lib/agent-native-os/llmproxy`, mode
  0700):
  - `/var/lib/agent-native-os/knowledge/` holds the service's own non-PG
    state: config, the remote token vault (0600), and job leases' owner id.
  - PostgreSQL data lives in the OS's own cluster (packaged path), not under
    the service dir.
  - The service never writes into project repos or engine data roots. Git is
    read-only to it.
- The broker's `/run/agent-native-os/broker.sock` and
  `/var/lib/agent-native-os/runtime/sessions/<sid>` are the precedent
  (`src/agentosd.py:43-45`).

**D4. Database connection.**
- Recommendation: one profile, configured by unit environment: host (unix
  socket or 127.0.0.1), database, schema, role, `PGPASSFILE` (0600). Validate
  with K41 at start and refuse to start without `pg_textsearch`.
- Fail closed as today (FR-RD3: no degraded full-text mode). No provisioning,
  no keychain.
- PostgreSQL password rotation is an operator concern. The service logs a
  named refusal if authentication fails.

**D5. Canonical URI scheme and tool names (Arboretum compatibility).**
- Today: 17 tools carry Arboretum's names; the contract is deliberately
  compatible (`knowledgeTools.ts:4-16`). Decodex extends them with
  `knowledge_hypertext_ref`, `knowledge_backlinks_ref`, `knowledge_entrypoints`,
  `knowledge_unresolved_links` and `knowledge_graph`.
- Recommendation: **keep the 17 tool names and argument schemas** as the
  service's operation names. Skills written for Decodex or Arboretum then
  keep working.
  - Add one canonical scheme, `agentos://knowledge/<kb>/pages/<path>`, and
    accept `decodex://` and `arboretum://` as input aliases.
  - Do not make `decodex://` the emitted form in an OS service.
  - `knowledge_write_page` stays defined and stays refused (K32).
- Mark: this is a compatibility decision the spec author should confirm with
  the user (§1.6 Q1).

**D6. Auth model.**
- Today: the broker authenticates with a per-agent bearer token (SHA-256 in
  SQLite). Admin operations need peer UID 0 (`src/agentosd.py:11-12`,
  `:334-336`, `:392-399`). The knowledge tools trust whatever process calls
  them.
- Recommendation:
  - The service binds 127.0.0.1 (or a Unix socket) and requires the broker
    token as a bearer credential.
  - **Reads of shared libraries** are allowed to any valid agent token.
  - **Memory reads and searches** require an explicit opt-in on the call
    (`boundaryType: personal` / `sourceMode: session`, as K2) **and** a
    per-agent grant. A grant row says which agent may see which project's
    memory.
  - **Admin mutations** (register library, force rebuild, retire) need peer
    UID 0 on a Unix socket, as the broker does.
- Rationale: today memory is gated by "does the caller ask?", which is enough
  for a desktop app where the caller is the human's own agent. In a
  multi-agent OS, the same machine holds other agents' sessions. `[inference]`

**D7. Single process vs separate indexer.**
- Recommendation: one service process with Eio domains. The HTTP
  domain serves reads; a separate indexer domain with its own pool claims
  jobs (K38–K39). Multiple service instances against the same database are
  safe because leases and advisory locks serialize (K14, K38). Leases also
  let a second node take over.
- Do not split the indexer into a second systemd unit. The lease table
  already gives you the option later.
- Note: the indexer domain also runs the schedule (library sweep every 10
  min, memory sync every 10 min, retire job). Today these are timers in
  Electron main (`knowledgeService.ts:63-65`, `:234-279`).

**D8. Memory retention.**
- Today: `HEAD` is finite-window; `origin/main` defaults to `keep`
  (decision 2026-11-10, "durable archive") and evicts only with a finite
  window.
- Recommendation: follow `origin/main`, default `keep`, with an operator-set
  finite window available. The OS archive is the durable record. Evicting by
  default would lose the only copy once an engine's own transcript store is
  rotated or deleted.

**D9. Remote knowledge bases.**
- Recommendation: **defer**. Drop remote federation from v1 of the service.
  The remote contract (Arboretum's Knowledge API, bearer `ak_` keys, OIDC)
  has no counterpart in agent-native-os yet. Keep the `authority` and
  `kb@remote` name shape in the contract so it can be added without breaking
  handles. `[inference]`

**D10. Frozen versions as part of index identity.**
- Today: `extractor_version` and `processor_version` are recorded per
  generation, and `config_hash` identifies the discovery config.
- Recommendation: add a `service_version` (or `indexer_build`) to
  `knowledge_index_generations` so an OCaml port can rebuild everything on
  first start and tell its own generations from Decodex ones. This is a new
  column, hence a new schema version. `[inference]`

**D11. Content-address resolution from Git history.**
- Today: FR-KG16 says resolving a superseded address to its historical bytes
  "follow[s] in later phases". The ledger keeps `git_object` for that
  purpose.
- Recommendation: v1 fails closed on mismatch (K18) and records `git_object`.
  The read-back path (`git cat-file` by blob id) is a later phase, but
  keep the blob id in the ledger from day one.

---

## 1.6 Open questions the spec author cannot decide alone

1. **Tool-name and URI compatibility.** Must the service keep Arboretum's
   and Decodex's tool names, and accept `decodex://`/`arboretum://`? Or
   should it use an `agentos:`-native vocabulary? This decides whether
   existing skills port unchanged.
2. **Memory visibility across agents.** Should any agent holding a valid
   token be able to read any project's memory (with opt-in), or only
   projects the human granted to that agent? (D6.) The broker has per-agent
   grants; whether memory is a grant kind is a product decision.
3. **Durable memory and privacy.** Is the OS the durable archive (default
   `keep`, as `origin/main`)? Or does it keep Decodex's finite retention,
   given the OS has no single user's keychain to hold the archive?
4. **Project ownership of a library.** Who may register a project (and so
   create a library), and under what path bounds? A library reads Git from
   the filesystem, so an agent that can register `/etc` as a "repo" widens
   its own read scope. Does the library registration need admin (peer UID 0)?
5. **Shared vs per-cell database.** One PostgreSQL for the host (one
   library per project, shared by every agent and cell), or one per cell or
   nested host (as §5.5 of `SPEC.md` isolates state roots)? This decides
   whether "the human's library" exists as a single object.
6. **What counts as a project in agent-native-os.** Decodex's projects come
   from its own store. Does the OS adopt a project registry (with Git roots
   and a default branch), or do libraries name repos directly? The memory
   base naming (`<slug>-sessions`) depends on this.
7. **Which harnesses are in v1.** Decodex indexes codex, pi, omp, claude,
   zcode, dsh (plus agy on `origin/main`). Which of these are real engines
   in this OS? Only DSH is proven inside a cell so far (`spec/cell.md:8-14`).
8. **`pg_textsearch` availability.** The OS must ship or pin PostgreSQL with
   `pg_textsearch` (the nixpkgs pin here has OCaml but no PostgreSQL
   packages yet: `flake.nix`, `scripts/ocaml-env.sh`). Is a packaged
   PostgreSQL with the extension acceptable, or does the OS provision it
   (which Decodex's FR-RD7 forbade)?
9. **Audit.** Decodex's audit chain lives in the broker's SQLite and JSONL
   (`SPEC.md` I12). Should knowledge reads (especially memory reads) be
   appended to the OS audit chain? Today they are not audited at all.
10. **Reindex on port.** The OCaml implementation will differ from the
    TypeScript one in discovery and hypertext output. Is a first-boot
    rebuild of every generation acceptable, and must outputs match the
    TypeScript results byte-for-byte, or only within the K13 validation
    bounds?

---

## 1.7 Scope boundary with other sections

- **§2 OCaml service and schema.** Owns D1, D4, D7, D10, the Eio domain
  layout, the `store` module shape and the SQL.
- **§3 Ingestion pipeline.** Owns engine adapters (replacing the table in
  §1.4), the Git snapshot port of K6–K10 and the turn model. It must keep
  K34–K37.
- **§4 Project registration.** Owns D2 and the replacement for
  `localBases()` (`knowledgeService.ts:174-204`) and answers Q4, Q6.
- **§5 Search API.** Owns the operation set (D5), K25–K31 and D6's auth
  enforcement point.
- **§6 Agent skill, §7 DSH integration.** Consume the operation names and
  the memory grant model.

Everything in §1.2 is normative for all of those sections. §1.3 is the
baseline schema they may extend only through the migration table of D1.
