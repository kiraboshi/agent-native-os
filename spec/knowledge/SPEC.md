---
type: spec
title: "Agent-Native OS Knowledge System — design specification"
description: Design specification for the standalone knowledge system (library and session memory); draft, implementation status recorded in the reference.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# Agent-Native OS Knowledge System — design specification

Status: draft for review (2026-12-30). Nothing in this specification is implemented yet.
Owner: kira. Drafted by a swarm of seven research agents plus an integrator; every section is
read-only research over the Decodex knowledge base, the agent-native-os repo, the installed DSH
packages, and the harness stores on this host.

What this is: a standalone knowledge system for agent-native-os, built from Decodex's knowledge
base (a harness-agnostic session and project documentation ingestion indexer and search
interface). It is an OCaml service (Eio, cohttp-eio) over PostgreSQL with pg_textsearch BM25. It
ingests project documentation from Git and session transcripts from the harnesses installed on
the host. Projects are registered for indexing. A search API serves HTTP, MCP and a CLI, with
an agent skill and deep integration into the DSH harness.

How to read it:
- §8 Roadmap, reconciliations and decisions to rule on — start here.
- §1 Foundation: what carries over from Decodex unchanged, what changes.
- §2 The OCaml service, PostgreSQL, packaging, testing.
- §3 Ingestion: harness adapters, Git source, derived processing, generations, scheduling.
- §4 Projects, domain model, reference grammar, authorization.
- §5 The search API: endpoints, search semantics, read/graph/discovery, CLI.
- §6 The agent skill.
- §7 Deep DSH integration.

Labels used throughout: [RULED] a Decodex requirement or ruling; [verified] checked in research;
[inference] a recommendation; unverified not confirmed. Citations such as
`knowledgeStore.ts:10-29` are relative to `decodex/src/main/` unless a path is given.

Sections were written independently. Where they disagree, §8.2 names the reconciliation and the
default this spec assumes.

### 8. Roadmap, acceptance, and decisions to rule on

This section is the integrator's view: phases with exit criteria, the
cross-section reconciliations (the sections were written independently and
disagree in places), and the decisions only the owner can make. The
recommendation in each row is what the rest of the spec assumes until
ruled otherwise.

#### 8.1 Phases

Each phase ends with something demonstrated on this host, not only tested.
Test rules from §2.6 apply throughout: alcotest unit tests, a `Store.S`
contract suite run over a fake and over live PostgreSQL (throwaway
`initdb`), QCheck properties for reference parsing and content addresses.

##### Phase 0 — Foundation (service, database, registration)
Build: `ocaml/agentkb/` (lib + bin) mirroring `ocaml/llmproxy/`;
`flake.nix` package `agentkb` and a `postgresql_17.withPackages
[ pg_textsearch ]` package; `systemd/agentkb.service` and
`systemd/agentpg.service` (or one unit — §8.2 R7); `scripts/provision-knowledge.sh`;
schema migration v1 with the 15 `knowledge_*` tables plus
`knowledge_project`, `knowledge_principal`, `knowledge_token`,
`knowledge_memory_grant`, `knowledge_source_root`; migrations; health;
`agentkb project add|list|remove`, `agentkb token issue|revoke`,
`agentkb doctor`.

Exit criteria:
- `nix build .#agentkb` and the live-PG contract suite pass on a throwaway
  cluster; `agentkb doctor` names a missing `pg_textsearch` or a newer schema
  as a refusal.
- `agentkb project add <repo>` registers a
  project with library `<slug>` and memory `<slug>-sessions`.
- A token minted for an agent id (checked against `agentosd`) authenticates
  against the Unix socket; a memory capability is refused without the
  capability.

##### Phase 1 — Library ingestion (Git → generations → BM25)
Build: Git snapshot source (3 spawns, 5,000 pages / 2 MiB / 64 MiB bounds);
Markdown → search document; OKF frontmatter → concepts + typed edges;
hypertext-v1 (headings, anchors, links, backlinks, unresolved, entrypoints);
content addresses + ledger + library root; incremental sync; full rebuild
beside active with validation and atomic swap; leased jobs; sweep timer;
`pg_textsearch` BM25 per base and generation with the lexical fallback
label; the rake-v2 discovery extractor ported to OCaml (rake-v2-memory
later, with memory).

Exit criteria:
- Decodex's `docs/` and this repo's `spec/` index at one pinned revision;
  `agentkb search` returns identifier queries with the gold document at rank
  1 on a small port of the 58-query set (identifier gold@10 = 100%).
- A rebuild runs while searches keep answering on the active generation;
  the swap is refused as `stale` when the revision moves mid-build.
- A pinned reference to an edited page fails `superseded` naming the new
  address; the ledger row survives a generation drop.

##### Phase 2 — Search API and MCP
Build: the `/kb/v1` HTTP API (endpoint table §5.1); strict validation and
the `kb_error` envelope; read / links / backlinks / graph / discovery
endpoints; federation with `partialFailures`; the MCP projection
(streamable-http and `agentkb mcp` stdio) with the 17 compatible tool names
and the `agentkb_*` admin tools; `agentkb search|show|links|stats` CLI;
read-only `sql` for admin.

Exit criteria: the §5 endpoint table is exercised by an end-to-end test
over the Unix socket against live PG; an MCP client lists the tools and
runs `knowledge_search`; unknown fields and out-of-range integers return
named errors, never a 500.

##### Phase 3 — Memory bases and harness ingestion
Build: the `HARNESS` adapter interface and the shared turn reducer
(redaction before bounds, 6 KiB request / 10 KiB response, 400 turns per
thread, automated = request + final report); adapters in this order:
**dsh** (native `session.v4.jsonl.zstd`), **codex**, **pi**, **omp**,
**claude**; then **zcode** (sqlite), **opencode** (sqlite); **agy** stub
until its payload is decoded. cwd → project mapping; unmapped cwds
skipped; memory sweep on the same job table; memory backlinks into
library backlinks; rake-v2-memory discovery. Add `sqlite3` and `bytesrw`
(zstd) to `scripts/ocaml-env.sh` and the flake.

Exit criteria: a DSH session run on this host appears as turns under its
project's memory base within one sweep; `knowledge_backlinks_ref` on a
decision page lists the turns that cited it in `memoryBacklinks`;
`knowledge_search_all` returns no memory unless asked; a transcript with a
credential-shaped string is stored redacted.

##### Phase 4 — Agent skill and DSH integration
Build: `skills/knowledge/SKILL.md` (+ references) and
`scripts/sync-skills.sh`; the DSH bundle `dsh/plugins/dsh-knowledge`
(native tools via `ctx.tools.register`, per-tool guidance,
`ctx.systemPrompt.section`, skill via `ctx.skills.register()`, the
`turn/end` ingestion nudge, config); cell profile ships it with memory off;
per-session tokens minted at launch (`DSH_KNOWLEDGE_TOKEN`, optional
`DSH_KNOWLEDGE_MEMORY_TOKEN`); a configuration-only MCP bundle for
non-DSH harnesses.

Exit criteria: in a scratch `DSH_HOME` profile (never `~/.dsh`), a new
session calls the knowledge tools against the live service, the memory
tools are hidden or refused without the memory capability, and the skill
is listed. The skill-effect eval (§6.5) runs once and its result is
recorded.

##### Phase 5 — Later
- Retrieval hooks in DSH (opt-in): pre-step injection, compaction rescue,
  subagent parent context (§7.4).
- DSH Web panel for search/read/links (§7.5).
- Search-quality work from §5.2 (suffix normaliser, title weighting),
  re-measured on the 58-query set.
- Remotes (`<kb>@<remote>`, Arboretum knowledge remotes) if ever needed.
- Historical content read-back from Git by blob id (§1 D11).
- Audit of memory reads in the broker audit chain.
- Vector channel behind the `SearchBackend` hook, only if measured recall
  says so.

#### 8.2 Cross-section reconciliations

The seven sections were written independently; these points must be
settled one way before the code is written. Recommendation = the default
this spec assumes.

| # | Topic | Sections | Conflict | Recommendation |
|---|---|---|---|---|
| R1 | Capability enum | 04 §4.2, 05 §5.1, 07 §7 | 04: `read, memory, admin:register, admin:tokens, admin:memory`; 05: `read, memory, admin` | 04's set (finer admin scopes; `admin` implies all). One enum in `token.ml`, one `knowledge_token` table. |
| R2 | Token minting | 04 §4.2, 07 §7, 01 D6 | 04: service mints, checks `agentosd`; 07: launcher sets env tokens; 01 D6: broker token as bearer | Service mints `sk-kb-…` tokens; `agentosd` remains the identity registry and is consulted at mint; launcher/cell controller mints per session id and passes the token by env or 0600 file. The broker token is never accepted by the knowledge service. |
| R3 | Memory visibility | 01 D6, 04 §4.2 | 01: per-agent grant; 04: memory owner (default human) + `memory` capability + grant table | 04: a token carries `memory` and a memory owner; `knowledge_memory_grant` narrows per project; default human-owned memory readable only by tokens whose owner matches. Ambient search never includes memory (both agree). |
| R4 | Project registry | 01 Q6, 04 §2, 05 §5.1 | 01 asks if the OS adopts a registry; 04: `knowledge.project` table, admin CLI only; 05: `POST /projects` admin endpoint | 04's table is authoritative; the CLI is the only writer in phase 0; the HTTP admin endpoint in phase 2 calls the same code under an `admin:register` token (admin tokens are only mintable by the service user / peer root). |
| R5 | Schema base | 01 D1, 02 §2.2.1 | Fresh v1 vs accept a Decodex v4 database | Fresh v1. Importing a Decodex database is out of scope; the tables and column names are kept so a future importer is mechanical. |
| R6 | PostgreSQL cluster | 01 D3/D4, 02 §2.2.4 | Host spike `~/pg` (17.12 + pg_textsearch 1.7.0, trust auth, user-owned) vs nixpkgs package (17.12 + pg_textsearch 1.2.0) | Nix-built `postgresql_17.withPackages [ pg_textsearch ]` as its own system user, peer auth over its own socket dir; `~/pg` stays a spike and is never used by the service. Pin and record the extension version in health. |
| R7 | Units | 02 §2.5.2 | `agentpg.service` + `agentkb.service` vs one unit | Two units: the cluster and the service have different users, lifetimes and restart policies. |
| R8 | Memory retention | 01 D8, 03 §3.4 | Decodex HEAD 90 days vs origin/main `keep` | Default `keep` (durable archive), operator-configurable window; 400 turns/thread bound stays. |
| R9 | Reference scheme | 04 §5.2, 05 §5.1, 01 D5 | Emit `agentos://`; accept `decodex://` alias | As 04. Accept `arboretum://` as input only when remotes exist. |
| R10 | Tool names | 01 D5, 05 §5.1, 06 §3 | 17 `knowledge_*` names vs a shorter taught set vs `kb_*` | Keep the 17 `knowledge_*` names (compatibility); OS-specific tools `agentkb_*`; the skill teaches 8 of them. |
| R11 | Automated origin | 03 §3.1, 07 §3 | Who decides a turn is automated (Decodex: board/routine/worktree index; DSH has no such marker) | The turn reducer takes an `origin_hint` from the adapter (codex `subagent`, DSH `origin`/`agent-message` relay, pi/omp cwd under a managed worktree) plus a `knowledge_source_root` column listing automated roots; anything else is interactive. |
| R12 | Indexer concurrency | 02 §2.1, 03 §3.4 | One job at a time (Decodex) vs N workers | One job per indexer instance; `--indexer-only` flag for a second instance later; the lease table makes both safe. |
| R13 | Admin transport | 01 D6, 02 §2.4.2 | Peer UID 0 (broker style) vs token-only (eio has no SO_PEERCRED) | Admin by token; the admin CLI runs as the service user; HTTP admin endpoints require `admin:*` capabilities. Root-only peer checks are a later hardening (needs a small C stub or a proxy through `agentosd`). |
| R14 | MCP in phase 1 | 05 §5.1, 07 §1 | Service MCP vs DSH native tools | DSH uses native tools (host plugin); the MCP endpoint is built in phase 2 for other harnesses; no phase-1 dependency. |
| R15 | `ProtectHome` | 02 §2.7 Q11 | Projects under `/home` are unreadable with `ProtectHome=yes` | Unit uses `ProtectHome=read-only` plus `ReadOnlyPaths=` from the project table; project roots outside an allowlist fail registration. |
| R16 | DSH session log | 03 §3.2, 07 §3 | DSH native zstd log vs Decodex's ACP mirror | Native log is the source of truth; the `turn/end` plugin push is a nudge only; gate on `header.version = 4`. |

#### 8.3 Decisions to rule on

The owner should answer these before or during phase 0. Recommended
answer in brackets; the spec assumes it until ruled otherwise.

1. **Scope of memory ownership.** One human-owned memory base per project
   (`<slug>-sessions`), or per-principal memory bases? [One per project,
   owned by the human; grants per agent.]
2. **Retention.** Durable archive (`keep`) or 90 days? [keep, with an
   operator window.]
3. **Which harnesses are v1.** [dsh, codex, pi, omp, claude; zcode and
   opencode after; agy stub only.]
4. **Registration authority.** Who may register a project: only the service
   user (root provisioned) or any admin-token holder? [service user /
   `admin:register` token; HTTP endpoint phase 2.]
5. **Compatibility.** Keep the 17 `knowledge_*` tool names and the
   `decodex://` input alias, and emit `agentos://`? [yes.]
6. **Database topology.** One host PostgreSQL shared by all agents and
   cells, or one per cell/nested host? [one per host; cells are sandboxed
   clients of it.]
7. **First-boot reindex.** Accept that the OCaml extractor is not
   byte-identical to the TypeScript one and rebuild on `service_version`
   change, matching only the validation bounds? [yes.]
8. **Audit.** Append memory reads (and searches over memory) to the broker
   audit chain? [later; log to the service log first.]
9. **Remotes.** Defer Arboretum remotes to a later phase? [yes.]
10. **Home directory project.** Does `$HOME` get a project (Decodex's
    `home-sessions`), or are unmapped cwds always skipped? [skipped, as 04
    recommends; add the home dir as a project only if asked.]
11. **pg_textsearch version.** Accept nixpkgs' 1.2.0, or pin the 1.7.0 the
    host spike uses? [evaluate both on the query set; pin the winner and
    record it in health.]

#### 8.4 Definition of done (v1)

- Phases 0–4 exit criteria met on this host, with the evidence recorded in
  the PRs.
- The DSH bundle is installed in a scratch profile and verified in a new
  session; the cell profile lists it with memory off.
- `docs/knowledge.md` (user-facing: what is indexed, how to register a
  project, how to query, privacy of memory) written from this spec.
- The old host-local `~/.agents/knowledge` skill is either retired or kept
  with a note that the OS knowledge service supersedes it for project and
  session knowledge.

---

### 1. Foundation: what carries over, what changes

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

#### 1.1 What Decodex's knowledge base is, in one paragraph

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

#### 1.2 Invariants that must carry over (same meaning)

Each invariant below names where it is stated today. "Keep" means the
OCaml service must reproduce the behaviour. Where an item is reinterpreted
for the OS, §1.4 says how.

##### Class separation: knowledge is not memory

| # | Invariant | Why | Source |
|---|---|---|---|
| K1 | Session and thread history is **memory, never knowledge**. It is never ingested into a library or any other knowledge base. It is served only as a memory base. | An agent's history is provisional and not authority. Mixing it into curated docs would poison search. | FR-KG7 (`prd:1196`); `knowledgeMemoryStore.ts:6-11` |
| K2 | **Memory never appears in ambient results.** Memory is excluded from `knowledge_search_all` and `knowledge_discovery_all` unless the caller asks with `boundaryType: "personal"` or `sourceMode: "session"`. Discovery never includes it. | Ambient federation must not put private history into ordinary lookups. | `knowledgeService.ts:474-476`, `:560-564`; `knowledgeTools.ts:54-56` |
| K3 | **Every memory surface is labelled.** The manifest, every search hit, every turn read and every backlink carry `class: "memory"`. Hits, turns and backlinks also carry `thread:<id>#turn-<n>` and the memory URI. | The agent must be able to tell memory from knowledge at the point of use. | `knowledgeMemoryNames.ts#memorySearchHit` (`:41`); `knowledgeStore.ts:407`, `:973-983` |
| K4 | **Memory backlinks are a separate group.** A library page's backlinks never mix memory into the knowledge list. Turns that mention the page come back in their own `memoryBacklinks`. | Memory links to a page are a query, not a hypertext edge. | `knowledgeService.ts:396-402`; `knowledgeMemoryStore.ts:13-16` |
| K5 | **The personal boundary and `source_mode`.** A memory base is `boundary_type = 'personal'` with `source_mode = 'session'`. A library is `shared` and `git`. | Filters key on these two columns. | `knowledgeMemoryStore.ts:8-10`; `knowledgeService.ts:366-368` (`areaOf`) |

##### Library source: Git at a pinned revision

| # | Invariant | Why | Source |
|---|---|---|---|
| K6 | A library is read from Git at **one resolved revision**. A sync costs a **fixed number of Git invocations** regardless of page count (`rev-parse`, `ls-tree`, `cat-file --batch`). | Per-file spawns are too costly (Decodex measured endpoint-agent inspection per exec), and the index must be a projection of one commit. | FR-KG2 (`prd:1186`); `knowledgeGitSource.ts:1-19` |
| K7 | **Bounded listing.** At most 5,000 pages, 2 MiB per page, 64 MiB total. Pages are skipped by name when they are over a bound. A listing that hit a bound is `complete: false`, and a sync **never deletes** pages on an incomplete listing. | A partial read must not look like a deletion. | `knowledgeGitSource.ts:26-31`; `knowledgeStore.ts:609`; FR-KG2 |
| K8 | **The revision rule.** The default branch is `origin/HEAD`'s branch when it exists locally, else `HEAD`. | Every clone of the same repo indexes the same branch. | FR-KG1; `knowledgeService.ts#defaultKnowledgeRef` (`:129-140`) |
| K9 | **Freshness.** A read runs `git rev-parse` and syncs only when the ref moved or the base was never synced, at most once per base per minute. A sweep keeps bases fresh with no read traffic (every 10 min), and `knowledge.autoSync: false` stops every automatic path. A sweep never writes the repository. | Fresh without per-read cost, and without surprising Git writes. | FR-KG5, FR-KG17; `knowledgeService.ts:63-65`, `:317-327`, `:262-279` |
| K10 | **All derived rows are rebuildable** from the Git source, by deleting the library and re-syncing it. | Generations and drops are safe because the source is Git. | `knowledgeSchema.ts:8-12`; FR-KG2 |

##### Generations: rebuild beside, validate, atomic swap

| # | Invariant | Why | Source |
|---|---|---|---|
| K11 | **One active generation per base.** Readers use `active_generation`. | Readers never see a half-built index. | FR-KG9; `knowledgeSchema.ts:47-61` |
| K12 | **A rebuild writes generation N+1 beside the active one**, in batches of 200 pages, while reads continue on the active one. Only one `building` generation is allowed per base. A build that stops making progress for 30 minutes is abandoned. | No downtime and no concurrent writers. | `knowledgeStore.ts:705-776`; `KNOWLEDGE_LIMITS` `:149-169` |
| K13 | **Validation gates the swap.** Page count must match the source. Up to 3 canary queries (drawn from the previous generation's entrypoints) must hit. Unresolved links must be at most `max(ceil(prev×1.5), prev+10)`. | A broken build must not replace a working one. | FR-KG9; `knowledgeStore.ts:824-846`, `:324-327` |
| K14 | **The swap is one transaction under a per-base lock** (`pg_advisory_xact_lock`). The swap is refused as `stale` when a sync advanced the source revision, or the active pointer moved, during the build. | Two instances sharing a database must not race. | `knowledgeStore.ts:750-766`, `:576`; FR-KG2, FR-KG9 |
| K15 | **Retirement.** A retired generation is dropped in batches of 5,000 rows after a 60 s grace period. A failed generation is dropped at once. The active generation is never dropped. | Space is reclaimed without pulling a generation from under a reader. | `knowledgeStore.ts:787-822`; FR-KG9 |
| K16 | **BM25 indexes are per base and generation.** Each is a partial pg_textsearch index on `(title \|\| ' ' \|\| content)` with `b=0.2`. Its lifecycle is recorded in `knowledge_index_states` under the kind `per_graph_bm25_title`. | A new index kind or extractor rolls the lifecycle without touching the active index. | `knowledgeStore.ts:180`, `:304-306`, `:664-691`; FR-KG9 |

##### Content addresses and the ledger

| # | Invariant | Why | Source |
|---|---|---|---|
| K17 | A **content address** is `sha256:<hex>` over the bytes of a citable unit. The units are a page, a section (heading to the next heading of the same or higher level), a memory turn, and a generation's library snapshot. The snapshot is the hash of the sorted `path<TAB>address` lines, a Merkle root. | The same bytes always get the same name, so provenance is content and not location. | FR-KG16; `knowledgeContentAddress.ts#contentAddress`, `#markdownSections`, `#libraryRoot` (`:25`, `:55`, `:98`) |
| K18 | **Pinned references.** Any reference form may be pinned with `~sha256:<hex>` before the anchor. A pinned read returns exactly the cited bytes or fails closed with `409 superseded` (naming the current address) or `unavailable`. | A citation never silently changes meaning. | `knowledgeContract.ts:82-88`, `:115-119`; `knowledgeStore.ts:903-920`; FR-KG16 |
| K19 | **`contentRef` on every hit.** Reads and search hits, library and memory alike, return `contentAddress` (and `sectionAddress` when an anchor is given) plus `contentRef`. | Agents cite a pinned reference. | `knowledgeStore.ts:897`, `:974-984`; FR-KG16 |
| K20 | **The ledger outlives generations.** `knowledge_content_ledger` records every issued address (unit, base, path, anchor, first and last revision, Git blob id, first and last sighting). Dropping a generation never removes it, and it has no generation column. | Addresses stay resolvable while the Git history exists. | FR-KG16; `knowledgeSchema.ts:21-24`, `:378-403`; `knowledgeStore.ts:539-553` |

##### Concepts, hypertext, discovery

| # | Invariant | Why | Source |
|---|---|---|---|
| K21 | **OKF concepts.** A page with OKF frontmatter (a non-empty `type`) becomes a concept with typed edges. The core edge types are `markdown_link`, `citation`, `derived_from`, `promoted_from`. The library adds `supersedes`, `depends_on`, `relaxes` and `library_link` (from a `links:` map) in `libraryEdges.ts`, without editing the vendored core. | The project library's relations become a queryable graph. | FR-KG3; `core/okf.ts:1-14`; `libraryEdges.ts:1-13`, `:42` |
| K22 | **Hypertext index.** Each page gets headings with anchors, outbound links with resolution state (`resolved_exists`, `resolved_anchor_exists`), backlinks, entrypoints and unresolved links. The processor version is `hypertext-v1`. | Structure can be followed without re-parsing Markdown. | FR-KG3; `core/hypertext.ts:10`; `knowledgeStore.ts:623-635`, `:1079-1099` |
| K23 | **Deterministic discovery.** A snapshot is a pure function of the page text, the base's glossary and the extractor version: catalog, top concepts, concept map, clusters, entrypoints. The extractor version and `config_hash` are recorded per generation. A default-extractor change takes effect only through a rebuild. | The same corpus always yields the same graph, so snapshots can be compared across generations. | FR-KG11; `knowledgeExtractors.ts:1-13`, `:50-61`; `rakeV2.ts:1-26`; `knowledgeStore.ts:637-659` |
| K24 | **Extractor versions are data.** `rake-v1` is Arboretum's pipeline, vendored. `rake-v2` is the default for libraries: it scrubs code noise, densifies phrases, caps document frequency at 35%, aligns to the glossary and weights structure ×1.5. `rake-v2-memory` adds removal of stack traces, log lines and diffs. | The extractor is part of the index identity. | FR-KG11 (`prd:1209-1215`); `knowledgeExtractors.ts:44-53` |

##### Search

| # | Invariant | Why | Source |
|---|---|---|---|
| K25 | **BM25 via pg_textsearch.** It is preloaded and registered, and there is no tsvector fallback (FR-RD3). Inside a ready database, one base falls back to a **labelled** lexical scan only while its BM25 index is not ready, and results say `backend: "bm25" \| "lexical"`. | Ranking quality is the reason for the backend, so degradation must be visible. | FR-RD3, FR-KG3; `retrievalValidate.ts:1-30`; `knowledgeStore.ts:927-986` |
| K26 | **Query shaping was measured.** Filler words are stripped, and on zero hits the query falls back to its three longest terms. Documents that echo a question verbatim are demoted. | Natural-language queries missed gold documents (2/17 @1 for paraphrase). | `knowledgeStore.ts:243-298`; `docs/evaluations/2026-10-02-kb-search-quality.md` findings 3–4 |
| K27 | **Federated results are interleaved by per-base rank, not by score.** Scores are never compared across bases, and `partialFailures` names every base that failed. | A large base's deep ranks must not crowd out a small base's best hit. | `knowledgeService.ts:533-557`; FR-KG6 |

##### Agent surface

| # | Invariant | Why | Source |
|---|---|---|---|
| K28 | **Strict argument validation.** An unknown field, a wrong type, an out-of-range integer or a missing required field is a named error. Nothing is coerced. | A typo must not silently widen a query. | FR-KG4; `knowledgeTools.ts#validateKnowledgeToolArgs` (`:115-142`) |
| K29 | **Bounded results that stay valid JSON.** Results are cut structurally (string and array limits) and marked. Page content is cut to a byte limit (default 48 KiB, max 512 KiB) with `truncated` and `byteLength` set. List limits are clamped per tool. | A result must fit a model's context without becoming invalid JSON. | FR-KG4; `knowledgeTools.ts#formatKnowledgeToolResult` (`:147-156`); `knowledgeStore.ts:885-890` |
| K30 | **Failures come back as `{ error, status }`**, never as exceptions to the engine. | Agents can recover from a tool error; a crash loses the turn. | FR-KG4; `knowledgeService.ts:358-369` |
| K31 | **Reference grammar.** `<kb>:<path>[#anchor]`, `decodex://knowledge/<kb>/pages/<path>`, `arboretum://…`, `thread:<id>[#turn-n]` and `decodex://memory/<base>/threads/<id>/turn-<n>`. Unsafe paths (backslash, `.`, `..`, empty segments) are rejected. | Handles are a stable, routable, collision-free contract. | `knowledgeContract.ts:9-17`, `:99-108`, `:115-149`, `:192-211` |
| K32 | **Libraries are read-only to agents.** `knowledge_write_page` on a library is refused with a `409` explaining that write-back is a Git change. A remote write is refused with `403`. | The library is a projection of Git; agents edit the worktree. | FR-KG1; `knowledgeService.ts#writePage` (`:467-471`); `knowledgeContract.ts:28-36` |
| K33 | **Remote bases are not copied.** Every read goes through the remote's own API under its own authorization. Scores are never merged with local ones, and remote results are annotated (`authority: "remote"`, name `kb@remote`). | Authority stays with the remote. | FR-KG6; `knowledgeRemote.ts:1-18`; `knowledgeService.ts:620-634` |

##### Memory safety

| # | Invariant | Why | Source |
|---|---|---|---|
| K34 | **Redaction before storage.** Twelve pattern families (private keys, provider keys, GitHub/Slack/AWS/Google tokens, JWTs, bearer, URL credentials, labelled secrets) are replaced with `[redacted:<kind>]`, keeping line counts. A per-kind count is recorded on the turn. | A memory base must never become a credential store. | FR-KG13; `knowledgeRedaction.ts:1-18`, `:20-56` |
| K35 | **Turn size bounds.** A request is cut at 6 KiB and a response at 10 KiB. Each thread holds at most 400 turns, and a record at most 64 MiB. | Storage stays bounded per turn. | FR-KG13; `knowledgeMemorySource.ts#MEMORY_LIMITS` (`:120-125`) |
| K36 | **Retention.** Locally `HEAD` uses a finite window; `origin/main` defaults to `keep` and never evicts (decision 2026-11-10). Only turns inside the discovery window (default 30 days) feed discovery, with at most 12 candidates per turn. | Durable memory, bounded noise. | `prd:1224-1229`; `origin/main:prd:1279-1286`; `knowledgeMemoryStore.ts:34-40` |
| K37 | **Incremental ingestion.** A transcript is re-parsed only when its `(mtime, size)` changed. A run handles at most `maxFiles` transcripts, so a backfill spans several runs and is resumable and idempotent. | Backfills must not be one unbounded job. | `knowledgeMemorySync.ts:1-24`; `knowledgeSchema.ts:361-374` |

##### Operations

| # | Invariant | Why | Source |
|---|---|---|---|
| K38 | **Leased jobs.** `knowledge_index_jobs` holds the queue. Leases are taken with `FOR UPDATE SKIP LOCKED`. One open job exists per `dedupe_key` (a partial unique index). A lost lease is surfaced to the handler as `KnowledgeJobLeaseLost`. Failures are requeued with backoff until `max_attempts`. A deferral refunds the attempt. | Two instances split work and never duplicate it. | `knowledgeJobs.ts:1-25`, `:88-185`; FR-KG10 |
| K39 | **Separate indexer.** Index work runs on an indexer with its own connection pool, so it never queues behind or ahead of reads. | A backfill must not delay agent queries. | FR-KG10; `retrievalWorker.ts:1-14`; `knowledgeIndexer.ts:1-14` |
| K40 | **Disk headroom.** A rebuild or backfill is deferred unless at least `2 × current size + 5 GiB` is free. The deferral is named `disk-headroom: …`. | The host's disk is the binding resource. | `knowledgeWorkerOps.ts:89`, `:105-135`; FR-KG10 |

##### Database custody

| # | Invariant | Why | Source |
|---|---|---|---|
| K41 | **Validation before ready.** Each step is a named refusal: PostgreSQL ≥ 14; `pg_textsearch` preloaded and a registered `bm25` access method; schema owned by the connecting role; schema version no newer than the build supports. Migration of an owned schema happens in one transaction. | Fail closed on a wrong database. | FR-RD3, FR-RD9; `retrievalValidate.ts:1-30`, `:164-222` |
| K42 | **Schema version stamp.** `schema_meta.schema_version` is stamped on first use. A newer version is a refusal, never a silent downgrade. | Forward-only, explicit migrations. | FR-RD9; `retrievalValidate.ts:40-43` |

---

#### 1.3 Full table inventory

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

#### 1.4 What is Decodex-specific and must NOT carry over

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

#### 1.5 Decisions to revisit for an OS-level service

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

#### 1.6 Open questions the spec author cannot decide alone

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

#### 1.7 Scope boundary with other sections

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

---

### 2. The knowledge service in OCaml

Status: **draft** section (read-only research; nothing here is implemented).
Scope: the standalone OCaml service that replaces Decodex's knowledge base:
process and module layout, PostgreSQL ownership and schema, OCaml data
access, the service-side HTTP/MCP framework, packaging and ops, testing.
Domain modelling, the endpoint table, ingestion adapters and the agent skill
belong to the sibling sections (04, 05, 03, 06).

**Sources.** Decodex is cited from the local checkout `HEAD` `66d9abc2`; where
`origin/main` (`43366864`) differs the text says so. Short names
(`knowledgeStore.ts`, …) are relative to `decodex/src/main/knowledge/`;
`retrievalValidate.ts` is `decodex/src/main/`. agent-native-os is cited from
`c0dbf3c`. Nixpkgs facts were evaluated from the pinned source
`/nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source` (`x86_64-linux`,
`ocamlPackages_latest` = OCaml 5.4.1); caqti, pgx, eio and cohttp-eio
sources were downloaded to `.tmp/svc-research/` for API checks; the host's
`~/pg` was inspected read-only.

**Labels.** `[verified]` checked in this research; `[inference]` our
recommendation; `unverified` not checked.

---

#### 2.0 Recommendations at a glance

| Question | Recommendation | Why |
|---|---|---|
| Binary and name | One binary, `agentkb`; library `agentkb`, executable `bin/main.ml`; the admin CLI may be the same binary (`agentkb project add`, …) or a separate `knowledge-admin` | llmproxy layout (`ocaml/llmproxy/bin/main.ml`, `lib/`) and §04's `knowledge-admin` name; one build, one flake package |
| Process model | **One process**; the indexer is fibers on the main Eio domain; the HTTP server gets one extra Eio domain via cohttp-eio's `additional_domains` so a running rebuild cannot stall accepts; no separate indexer process or unit | The PG pools and the lease table already isolate reads from index work; a second process is a flag away if CPU contention is measured (§2.1) |
| Indexer | Leased jobs in `knowledge_index_jobs` (port of `knowledgeJobs.ts`), one job at a time per indexer, heartbeat fiber, `Eio.Stream` kick | K38/K39; multiple instances split work safely |
| PostgreSQL | The OS owns one cluster; the service consumes it, validates it (K41) and refuses to start otherwise; it never provisions or embeds a server | FR-RD7's prohibition of bundling survives as "the service does not own PG"; §01 D4 |
| Cluster for this host | Nix-built `postgresql_17.withPackages (ps: [ ps.pg_textsearch ])` (17.12, pg_textsearch **1.2.0** in nixpkgs) run as a system user; the user's `~/pg` is a **spike** | `~/pg` is a hand-unpacked Debian 17.12 + pg_textsearch 1.7.0 under `~kirakira`, with `trust` auth and no preload in `postgresql.conf` (§2.2.4) |
| Data access | **`caqti-eio` + `caqti-driver-postgresql`** (libpq), `Caqti_connect.connect` one connection per pool slot, our own small pool; `pgx_eio` is the pure-OCaml alternative | `caqti-eio` alone has no Unix connect for C drivers; `caqti-eio.unix` is missing from nixpkgs (§2.3.1) |
| HTTP framework | `cohttp-eio` server, `Eio.Net.listen ~sw (\`Unix path)` default, TCP loopback optional; no TLS server in v1; bearer tokens hashed in PG | eio 1.3 exposes no peer credentials; cohttp-eio has no server TLS (§2.4.2) |
| Migrations | Embedded ordered SQL list, `schema_meta.schema_version`, one transaction, refuse newer versions; schema `agentos_knowledge`; skip Decodex's v2→v3 dance | §01 D1; K41/K42 |
| Packaging | `flake.nix` package `agentkb` like `llmproxy`; `systemd/agentkb.service` hardened; `scripts/provision-knowledge.sh` (root) installs the PG package, the cluster, the role and the unit | llmproxy is the precedent (`systemd/llmproxy.service`, `scripts/provision-host.sh`) |
| Tests | alcotest; contract suite over an abstract `Store.S` (fake + live PG); live PG via throwaway `initdb`/`pg_ctl` with `shared_preload_libraries`; QCheck for ref parsing and content addresses | Decodex's live-test pattern (`test/retrieval-postgres-live.test.ts:40-49`) |

---

#### 2.1 Architecture

##### 2.1.1 Decodex's shape, and why it does not port

Decodex runs two `worker_threads` — a query worker and an indexer worker, each
with its own pool — behind Electron main (`retrieval-postgres-backend.md:143-149`;
FR-RD5, FR-KG10). The reason is the desktop app: the main thread must stay
responsive, and index work must not queue behind agent reads (K39). There is
no Electron here; the question is only whether to run one process or several.

##### 2.1.2 The three options

| Option | Shape | Pros | Cons |
|---|---|---|---|
| **(a) One process, one Eio domain for the indexer + an extra domain for HTTP accepts** | cohttp-eio `Server.run ~additional_domains:(domain_mgr, 1)`; the indexer is fibers on the main domain | One unit, one config, shared in-memory state (kick, status); simplest; a running rebuild cannot stall accepts | CPU-heavy extraction (rake, Markdown parse) blocks the main domain while it runs, so other indexer fibers (the heartbeat) and any request handled on the main domain wait; the HTTP domain keeps serving |
| **(b) Two processes, leased jobs** | `agentkb serve` (read only) and `agentkb index` (indexer only), both on the same DB; jobs leased | Reads and index CPU are separate OS processes; a crash in one does not take the other | Two units to install and monitor; both need the DB role; two pools |
| **(c) Unit per role, split by systemd** | Same as (b) plus `agentkb-index.service` | systemd restarts each independently | More moving parts than needed at one-host scale |

**Recommendation: (a) with the option of (b) later, unchanged.** `agentkb serve`
runs the HTTP server and the indexer fibers in one process, one Eio domain.
The read path and the indexer path are **separate code modules and separate
connection pools** (`Pool.Read`, `Pool.Index`), which is what K39 actually
requires: the indexer never shares a connection with a read, so it never sits
in the read pool's queue. The process split (b) is then a configuration
change (`--no-indexer` / `--indexer-only`), not a rewrite, because the lease
table already makes concurrent indexers safe (K38). If profiling shows the
indexer's CPU delaying p99 reads, start the indexer with
`agentkb serve --indexer-only` as a second unit — no code change.

*How heavy is the indexer, really?* A sync of one library reads up to 5,000
pages / 64 MiB (`knowledgeGitSource.ts:26-31`, K7) and runs the Markdown
hypertext pass and the RAKE extractor in OCaml. A rebuild is the long case
(batches of 200 pages, `KNOWLEDGE_LIMITS.rebuildBatchPages`); no timing was
measured for this draft. Both passes are CPU-bound, not I/O-bound, so on a
single domain they would stall cohttp accept for the duration of a batch. Two
ways out, both cheap: (1) fork the indexer onto a second Eio domain
(`Eio.Domain_manager.run`) or pass `additional_domains` to
`Cohttp_eio.Server.run` (eio 1.3 `Eio.Net.run_server ?additional_domains`,
cohttp-eio 6.3.0 `server.mli:16-23`) so the HTTP accept loop runs on another
domain; (2) make extraction yield between pages (`Eio.Fiber.yield ()`). **[inference]** Use
(1) for the HTTP server: `additional_domains = Some (domain_mgr, 1)` gives one
extra domain for accepted connections without changing code shape, and the
indexer stays a fiber on the main domain. Measure before adding a third.

##### 2.1.3 Eio concurrency model

- **One `Eio_main.run`**, one switch for the server, one for the indexer.
- **Connection pools.** A small bounded pool per role:
  `Pool.Read = 4`, `Pool.Index = 2` (Decodex: read worker pool max 4,
  `retrieval-postgres-backend.md:147`). The pool is a queue of connections:
  an `Eio.Mutex`-guarded `Eio.Stream.t` of idle connections, `acquire` with
  `Eio.Time.with_timeout` (connect timeout 8 s, statement timeout 20 s set
  per connection with `SET statement_timeout`), `release`, `drain` on shutdown.
  caqti's own pool (`Caqti_eio.Pool`) is available too (`caqti_pool_sig.ml`),
  but it needs the `caqti-eio.unix` connector we cannot use (§2.3.1), so our
  pool is the simpler path. `Pool.use f pool` runs `f` on one connection and
  returns it on exception.
- **Transactions** are a function `Conn.with_tx conn (fun tx -> …)` that runs
  `BEGIN`, the body, `COMMIT`, and `ROLLBACK` on any exception; the connection
  is marked dirty and discarded if `ROLLBACK` fails.
- **Cancellation.** An HTTP client that disconnects cancels its fiber; the
  query is not cancelled server-side unless the connection is closed. The
  pool discards a connection whose fiber was cancelled mid-query (the
  `with_tx` wrapper catches `Eio.Cancel.Cancelled` and closes the connection).
- **Indexer loop** (port of `knowledgeIndexer.ts`): a fiber that loops
  `sweep; claim; execute; sleep`, sleeping on `Eio.Stream.take` with a
  timeout of `pollMs = 15 s` (`knowledgeIndexer.ts:56`). `kick ()` puts a
  token in the stream (`onEnqueued` in `knowledgeWorkerOps.ts:94-95`). Each
  job runs a heartbeat fiber every 30 s (`pulseMs`), calling `heartbeat`; a
  `Lease_lost` exception aborts the job fiber through an `Eio.Switch`
  (`cancel`), and the result is dropped. One job at a time per indexer
  (`knowledgeIndexer.ts:18`). Bounded concurrency is a deliberate
  single-indexer property: parallel rebuilds of one base are refused anyway
  (`knowledgeStore.ts:716-717`), and parallel rebuilds of different bases
  would compete for the same disk headroom budget (K40).
- **Disk headroom** (`requireHeadroom`, `knowledgeWorkerOps.ts:143-147`):
  `Unix.statfs` on the database volume (OCaml 5.4's `Unix` has `statfs`, not
  `statvfs` **[verified]** in the installed `unix.mli`; Decodex used Node's
  `statfs`, `knowledgeWorkerOps.ts:100-103`), `free < 2 × size + 5 GiB` →
  `Deferred`, refunding the attempt.
  The service needs a `--db-volume PATH` option because the database is no
  longer under the app's own userData.
- **Clock.** `Eio.Time` for timeouts; `Ptime_clock.now ()` (ptime is in the
  pinned nixpkgs) for `now()` values sent to SQL as parameters, so timestamps
  come from the service, not `now()` in SQL, for testability. Where SQL uses
  `now()` (leases, expiry) the DB clock is authoritative — that is the
  semantics Decodex has (`knowledgeJobs.ts:112-120`), and leases must use one
  clock across instances, so keep `now()` in SQL for leases.
- **Git spawns** (`rev-parse`, `ls-tree`, `cat-file --batch`; K6): use
  `Eio.Process.parse_out` with `Eio.Buf_read.take_all` or a bounded parser,
  and a timeout via `Eio.Time.with_timeout`; the child is killed on
  cancellation (`Eio.Process.spawn` with `~is_success`). Keep the 30 s
  per-call timeout and 64 MiB total bound (`knowledgeGitSource.ts:26-31`).
  Never run Git from the HTTP handler fiber — it is indexer work.

##### 2.1.4 Leased jobs in a single-host OS

`knowledge_index_jobs` is ported unchanged (`knowledgeSchema.ts:337-360`;
`knowledgeJobs.ts:88-185`):

- `claim` = `UPDATE … WHERE id = (SELECT … FOR UPDATE SKIP LOCKED LIMIT 1)
  RETURNING *`, lease 2 min, `attempts + 1`.
- `heartbeat` extends `lease_expires_at` and checkpoints `progress`.
- `fail` requeues with a 60 s backoff until `max_attempts`, or fails;
  `refund` gives an attempt back on `Deferred`.
- `sweep` fails expired leases whose attempts are spent.
- One open job per `dedupe_key` via the partial unique index.

On one host, two indexers exist only if the operator runs two units (option
b) or two `serve` instances point at the same database. The lease table is
what makes that safe; the advisory lock (`pg_advisory_xact_lock(hashtextextended(
'agentos-knowledge:' || base_id, 0))`, `knowledgeStore.ts:576`) is what
serialises a sync and a rebuild swap for one base. Both are kept verbatim;
the advisory-lock key prefix changes from `decodex-knowledge:` to
`agentos-knowledge:` **[inference]** — a fresh namespace, since no Decodex
instance shares the database in the OS design. (If a shared database with
Decodex is ever intended, keep the old prefix so the two serialise; open
question Q7.)

**Job kinds in v1:** `rebuild`, `retire`, `memory-sync`, `sync` (the last
is a candidate — Decodex syncs inline on read and in the sweep,
`knowledgeWorkerOps.ts:230-239`; as a job it gets leases and retries for
free). Handler table is a `Map` from kind to handler, unknown kind fails the
job with a named error (`knowledgeIndexer.ts:88`).

##### 2.1.5 Module layout

Mirrors `ocaml/llmproxy` (`lib/` library + `bin/main.ml`; `dune-project`
`(lang dune 3.16)`, `(generate_opam_files false)`).

```
ocaml/agentkb/
  dune-project
  agentkb.opam
  lib/
    dune                    (library agentkb)
    version.ml              SERVICE_VERSION, schema version, extractor versions
    config.ml               Config.t: db URI pieces, state dir, bind path, pools
    err.ml                  named errors (§2.4.3)
    json.ml                 Yojson boundary helpers (like llmproxy/lib/util.ml)
    ids.ml                  uuidv7/uuid4 generation, base names, slug
    ref_parse.ml            §04 grammar: parse/print, content pins  (pure)
    content_address.ml      sha256 units, sections, Merkle root    (pure)
    markdown.ml             cmarkit wrapper: headings/anchors/links (pure)
    okf.ml                  OKF frontmatter → concepts/edges         (pure)
    hypertext.ml            headings, outbound links, backlinks      (pure)
    extractor.ml            rake-v2 / rake-v2-memory registry        (pure)
    discovery.ml            snapshot from phrase candidates          (pure)
    redact.ml               credential redaction for memory          (pure)
    store_sig.ml            Store.S: the SQL contract (fake + PG)
    store_pg.ml             caqti implementation of Store.S
    store_fake.ml           in-memory Store.S for tests
    pool.ml                 bounded connection pool on caqti-eio
    migrate.ml              embedded migrations, schema_meta
    validate_db.ml          K41 validation pass
    git_source.ml           Eio.Process snapshot of a library base
    memory_source.ml        harness transcript adapters (§03)
    indexer.ml              job loop, heartbeat, kick
    jobs.ml                 claim/heartbeat/fail/sweep SQL
    service.ml              the core: reads, search, generations, enqueue
    http.ml                 cohttp-eio routing, auth, JSON, limits
    mcp.ml                  MCP (streamable-http + stdio) projection
    token.ml                bearer tokens: mint, hash, verify
  bin/
    dune
    main.ml                 Cmdliner: serve, migrate, index, sync, register,
                            search, status, doctor, mcp
  test/
    dune
    test_contract.ml        Store.S contract suite (fake and live PG)
    test_ref.ml             QCheck properties
    test_search.ml
    test_jobs.ml
    test_migrate.ml
    test_live_pg.ml         throwaway initdb cluster
  bench/                    optional, like llmproxy/bench
```

`Store.S` is the seam: the HTTP handlers, search, generations and jobs code
are written against it, and the fake and the live PG implementations both
pass the same contract suite. Decodex already had this seam informally
(`KnowledgeDb` is a `query` + `transaction` interface, `knowledgeWorkerOps.ts:62-85`);
here it is a module type so the fake can implement it too.

---

#### 2.2 PostgreSQL

##### 2.2.1 Ownership and migrations

- **The service owns the schema, not the cluster.** One database
  (`agentkb` or a shared `agentos` database), one schema `agentos_knowledge`
  (§01 D1), one role `agentkb` that owns the schema. The cluster is the OS's
  (systemd `postgresql` unit or a nix-managed cluster, §2.2.4).
- **Validation before ready** (K41, port of `retrievalValidate.ts:100-143`):
  1. `server_version_num ≥ 170000` (pg_textsearch 1.2.0 in nixpkgs is
     `broken` below PostgreSQL 17 — `pkgs/servers/sql/postgresql/ext/pg_textsearch.nix`;
     Decodex's own minimum is 140000, `retrievalValidate.ts:44`).
  2. `pg_textsearch` present (`pg_available_extensions`), preloaded
     (`current_setting('shared_preload_libraries')`), created
     (`pg_extension`), and a `bm25` access method in `pg_am` — the four named
     refusals `bm25-missing`, `bm25-preload`, `bm25-not-created`,
     `bm25-access-method`.
  3. Schema exists or can be created; owned by the connecting role
     (`schema-owner`).
  4. `schema_meta.schema_version` no newer than the build (`schema-version`);
     older → migrate in one transaction (`schema-migrate`).
- **Migrations.** An embedded ordered list in `migrate.ml`:
  `(version, sql statements) list`. v1 is the consolidated Decodex v4 DDL
  (v2 tables + generation columns + jobs + memory files + ledger) plus the
  OS additions below; there is no v2→v3 dance because no v1 database exists.
  The version lives in `schema_meta` as Decodex does (`key/value` rows,
  `schema_meta.schema_version`, `retrievalValidate.ts:164-186`); keep the
  same table and key so a Decodex-created schema at version 4 can be adopted
  by stamping version 5 (open question Q2). A migration that fails rolls back
  and leaves the previous version stamped (FR-RD9).
- **Migration idempotence.** Every statement `IF NOT EXISTS` where possible;
  the whole list runs inside `BEGIN` under `pg_advisory_xact_lock` on the
  schema name so two starting instances converge.

##### 2.2.2 Table set ported from Decodex

The 15 tables of `knowledgeSchema.ts:29-45` carry over with the same names
and columns, since they document the design and the SQL shapes are tested
(`test/knowledge-postgres-live.test.ts`). What changes:

| Decodex table | OS change |
|---|---|
| `knowledge_bases` | add `project_id uuid` (FK to `knowledge_project`), `class text` (or derive from `boundary_type`/`source_mode`; §04 models `class` as a type), `owner_principal text`; `scope_type` stays for compatibility. `name` remains UNIQUE |
| `knowledge_index_generations` | add `service_version text NOT NULL` (D10) so OCaml-built generations are distinguishable; `extractor_version`, `processor_version`, `config_hash`, `content_root` unchanged |
| `knowledge_source_sync_runs` | `created_by_principal` now names a principal (§04) |
| `knowledge_memory_files` | `engine` becomes the harness adapter name (§03); the row stays the `(mtime, size)` change detector (K37) |
| `knowledge_content_ledger` | unchanged, still generation-less (K20) |
| `knowledge_index_jobs` | unchanged; `lease_owner` = `agentkb-<hostname>-<pid>` |
| all derived tables | unchanged, still generation-scoped with the v3 unique keys (`knowledgeSchema.ts:290-298`) |

**New tables for the OS** (one migration, v1):

| Table | Purpose | Key columns |
|---|---|---|
| `knowledge_project` | Project registry (§04 §2.3) | `id uuid PK`, `slug text UNIQUE`, `root_path`, `git_common_dir`, `default_branch`, `docs_path`, `whole_repo bool`, `owner_principal`, `removed_at` |
| `knowledge_principal` | Principals (§04 §4.1) | `id text PK` (`human:<user>`, `agent:<agent-id>`, `service:<name>`, `cell:<id>`), `kind`, `unix_uid`, `agentos_agent_id`, `role` |
| `knowledge_token` | Bearer tokens (§04 §4.2) | `id uuid`, `token_hash text UNIQUE` (sha256 of 256-bit token), `principal_id`, `capabilities text[]`, `project_scope text[] NULL`, `memory_owner text NULL`, `expires_at`, `revoked_at`, `created_by`, `last_used_at` |
| `knowledge_memory_grant` | Which agent may see which project's memory (§04 §4.4) | `principal_id`, `project_id`, `granted_by`, `granted_at` |
| `knowledge_source_root` | Harness transcript roots per adapter (§03) | `id`, `adapter`, `path`, `enabled`, `retention_days NULL` |
| `knowledge_remote` | Deferred (§01 D9); created now so handles/refs parse without a later migration | `id`, `label`, `api_url`, `credential_ref` |

**BM25 indexes.** Unchanged: one partial `USING bm25 ((title || ' ' ||
content)) WITH (text_config='english', b=0.2)` per base and generation, named
`ix_kn_bm25t_<kb hex>_g<gen>` (`knowledgeStore.ts:300-306,664-691`), lifecycle
in `knowledge_index_states` under `per_graph_bm25_title`. Self-heal, as
`origin/main` has it (`knowledgeStore.ts:315-316,710-718,1005-1010`):
on a corrupt-index error run `REINDEX INDEX`, mark the state failed if that
fails; on a missing-index error fall to the labelled lexical backend (K25).
Keep the legacy-name drop (`legacyKnowledgeBm25IndexName`) so an adopted
Decodex schema cleans up its old v2 indexes.

**Not ported:** `retrieval.profiles` settings JSON, the secret vault, the
reconnect supervisor (FR-RD10) — the unit's environment is the profile; the
service reconnects with backoff to its one configured database and reports
`unreachable` in health. Docker provisioning (FR-RD7) is not a service
concern.

##### 2.2.3 pg_textsearch and the BM25 SQL

The search SQL is `knowledgeStore.ts:945-951`:

```sql
WITH query AS (SELECT to_bm25query($1, $2) AS value)
SELECT path, title, content, content_hash, metadata,
       ((title || ' ' || content) <@> query.value)::float8 AS score
FROM agentos_knowledge.knowledge_search_documents CROSS JOIN query
WHERE knowledge_base_id = $3::uuid AND generation = $4 AND area = $6
  AND ((title || ' ' || content) <@> query.value) < 0
ORDER BY (title || ' ' || content) <@> query.value ASC LIMIT $5
```

with the filler-stripped query ladder and echo demotion around it (K26). The
index name passed to `to_bm25query` is schema-qualified
(`${schema}.${name}`) — keep that. The `b=0.2` and the title-weighted
expression must match between the index DDL and the operator, or the planner
refuses the index (comment at `knowledgeStore.ts:938-939`).

**pg_textsearch versions differ between what exists and what nixpkgs ships.**
The host spike (`~/pg/pgtextsearch/`) is `pg-textsearch-postgresql-17_1.7.0-1_amd64.deb`
(pg_textsearch 1.7.0, extension SQL files up to `1.7.0`); Decodex's Docker
image pins 1.3.0 (`decodex/retrieval-postgres:18-pgts1.3.0`,
`retrieval-postgres-backend.md:73`); nixpkgs pins **1.2.0**
(`ext/pg_textsearch.nix`). The SQL surface used here
(`USING bm25 (expr) WITH (text_config, b)`, `to_bm25query(query, index)`,
`<@>` distance) is present in the 1.2.0 derivation's own test (its
`postgresqlTestExtension` creates such an index and queries it), but the
service must not assume anything beyond that: validate with a test that
creates an index and runs a search on the deployed version. **[inference]** Pin the
nixpkgs version and record the extension version in health output.

##### 2.2.4 Where the database runs on this host

| Candidate | State | Verdict |
|---|---|---|
| **`~/pg`** (the host spike) | Debian PostgreSQL 17.12 unpacked under `~/pg/root/usr/lib/postgresql/17`, data dir `~/pg/data`, `127.0.0.1:5433`, Unix socket `~/pg/run/.s.PGSQL.5433`, `shared_preload_libraries = 'pg_textsearch'` set in `postgresql.conf:856`; `pg_hba.conf` is `trust` for local and `127.0.0.1`; pg_textsearch 1.7.0 and pgvector 0.8.0 debs unpacked into the same prefix; the server was last shut down cleanly on 2026-12-28 (`~/pg/server.log`) and is **not running now** (`pg_isready` → no response). | A user-owned spike. Not an OS service: owned by `kirakira`, no unit, trust auth, binaries under `$HOME`. Keep it for experiments only. |
| **Nix-built cluster** | `pkgs.postgresql_17.withPackages (ps: [ ps.pg_textsearch ])` evaluates to `postgresql-and-plugins-17.12` with pg_textsearch 1.2.0 **[verified]**; `initdb`/`pg_ctl` from the package; a systemd unit with `User=agentpg` (or the existing `postgres` account), `ExecStart=postgres -D /var/lib/agent-native-os/pg/data` | **Recommended.** Reproducible, no Debian debs, same pinned source as the OCaml toolchain, `pg_textsearch` preloaded by a `-c` flag in the unit. |
| Decodex Docker image (`decodex/retrieval-postgres:18-pgts1.3.0`) | Exists only where Decodex built it (`test/knowledge-postgres-live.test.ts:52-54` skips without it) | Rejected for the OS: Docker is a user daemon, the image is not in a registry, and the OS must not depend on it. |
| Distro package | Not on this host | Rejected: the extension is the reason for the backend (FR-RD3). |

**Recommendation.** The OS owns the cluster as a systemd unit built from the
pinned nixpkgs: user `agentpg` (system, nologin), data directory
`/var/lib/agent-native-os/pg/data` (0700 `agentpg`), socket directory
`/run/agent-native-os/pg` (`RuntimeDirectory=pg`, `RuntimeDirectoryPreserve=yes`,
0750, group `agentkb`), `-c shared_preload_libraries=pg_textsearch`,
`-c listen_addresses=127.0.0.1` optional, port 5433 or 5432 (the spike uses
5433; the OS cluster should take the canonical 5432 unless it clashes),
`-c unix_socket_directories=/run/agent-native-os/pg`, `-c ssl=off` (local),
`-c log_destination=stderr` (journal). The service unit is
`After=agentpg.service` and `Wants=` it.

**Authentication.** Two workable modes, both local:

1. **Unix socket + `peer`** — the service runs as user `agentkb` and connects
   as role `agentkb`; `pg_hba.conf`: `local agentkb agentkb peer`. No
   password anywhere, matches `agentosd`'s `SO_PEERCRED` philosophy
   (`README.md`, broker section). Works because both processes are the same
   OS user. Requires the socket directory to be traversable by `agentkb`.
2. **TCP loopback + `scram-sha-256` with `PGPASSFILE`** — a 0600 file in the
   service's state dir, path in `PGPASSFILE` in the unit's `EnvironmentFile`.
   Needed if the service is later moved to another host or user.

**Recommendation: (1) for the same-host deployment; (2) as the configured
fallback.** Config lives in `/etc/agent-native-os/agentkb.env` (root-owned
0644, no secret in mode 1; mode 2 puts only the *path* of the password file
there, the file itself is 0600 in `/var/lib/agent-native-os/knowledge/`), as
`systemd/agentosd.service` uses `EnvironmentFile=/etc/agent-native-os/broker.env`
(`scripts/provision-host.sh:106-121`). Variables: `AGENTKB_DATABASE_URL`
(e.g. `postgresql:///agentkb?host=/run/agent-native-os/pg`),
`AGENTKB_SCHEMA=agentos_knowledge`, `AGENTKB_STATE_DIR`, `AGENTKB_BIND`
(`/run/agent-native-os/knowledge/knowledge.sock`), pool sizes. A database
URL is also the single argument to `agentkb migrate`, `doctor`, `sync` and
`index` — the CLI reads the same env file.

**What the service does when the DB is missing or wrong.** It refuses to
start with a named error (`bm25-missing`, `bm25-preload`, `schema-version`,
…) printed to stderr and logged; the unit exits non-zero and systemd restarts
with backoff; `GET /kb/health` still answers (on the socket) with
`{ok:false, db:{state:"error", code, message}}` so the operator can see it.
Once started, a lost connection flips `db.state` to `unreachable` and retries
with exponential backoff 1 s → 60 s (FR-RD10's policy, kept in the service).
A permanent refusal (auth, schema, version, extension) stops retrying and
names itself.

---

#### 2.3 OCaml data access

##### 2.3.1 caqti-eio vs pgx vs raw postgresql

| | `caqti-eio` + `caqti-driver-postgresql` (libpq) | `pgx_eio` (pure OCaml) | `postgresql` (libpq bindings) directly |
|---|---|---|---|
| Nixpkgs | `caqti 2.3.1`, `caqti-eio 2.3.1`, `caqti-driver-postgresql 2.3.1` (propagates `postgresql 5.2.0` + `libpq`), `caqti-eio` propagates `caqti`, `logs`, `eio` **[verified]** | `pgx 2.3`, `pgx_eio 2.3` (propagates `eio`, `pgx`) **[verified]** | `postgresql 5.2.0` |
| Blocking model | libpq calls block the calling OS thread; caqti does **not** release the runtime lock (no `release_runtime_lock` in `caqti_driver_postgresql.ml`). On one Eio domain that blocks other fibers for the query duration — unacceptable for a query that scans a 5,000-page base. Mitigation: run pool I/O on a dedicated **Eio domain per connection** (`Eio.Domain_manager.run`) or accept it only for short queries | Cooperative: pure OCaml over `Eio.Net`, never blocks | Same blocking issue as caqti, plus hand-written SQL marshalling |
| Connection setup | `Caqti_eio.connect_pool` / `connect` with `sw`/`stdenv` exist, but the `.mli` says they support **only the pgx driver** (`pgx://`); C drivers need `Caqti_eio_unix`, and nixpkgs' `caqti-eio` package does not build the `caqti-eio.unix` sub-library **[verified]** → connect with `Caqti_connect.connect` (blocking, at pool fill time) and wrap the pool ourselves | `Pgx_eio.connect ~net ~sw ~host ~port ~user ~password ~database ~unix_domain_socket_dir` — native Eio, supports Unix sockets **[verified]** | `Postgresql.connect` / `connect_start` |
| Pool | none usable from `caqti-eio` for libpq; write a 60-line pool | write the same pool | none |
| Typed requests | `Caqti_type` + `Caqti_request.Infix` (`->.`, `->!`, `->?`, `->*`), compile-time checked row and param types (`caqti_request.mli:165-246`); prepared statements by caqti | `Pgx` uses SQL strings with `?params` and `pgx_value` conversions; no static typing | none |
| Error mapping | `Caqti_error.cause` maps SQLSTATE to `Unique_violation`, `ForeignKey_violation`, `NotNull_violation`, etc. (`caqti_error.mli:60-92`); the driver extracts SQLSTATE (`caqti_driver_postgresql.ml:74,87-88`). Connection errors: `Connect_failed` / `Connect_rejected` | `PostgreSQL_Error (message, Error_response.t)` with `code` (SQLSTATE), `severity`, `message` (`pgx/src/error_response.mli`) | raw SQLSTATE string |
| Prepared statements | caqti prepares named statements; our SQL uses a small fixed set | `prepare ~name` per connection; must be re-prepared after reconnect | manual |
| Transactions | manual `BEGIN`/`COMMIT`/`ROLLBACK` via `conn` (caqti has no transaction API) | `begin_work` / `commit` / `rollback` / `with_transaction` (`pgx_intf.ml:68-90`) | manual |
| TLS | `caqti-tls-eio` exists upstream (not in nixpkgs) | `pgx_lwt_mirage` only | libpq sslmode |
| Licence | LGPL-3 with linking exception | LGPL-2.1 | LGPL-2.1+ |
| Maturity | widely used; 2.3.1 is current | smaller user base; pure OCaml, so no C thread issues | oldest, lowest-level |

**Recommendation: `caqti-eio` + `caqti-driver-postgresql` with a
domain-per-connection pool, and `pgx_eio` kept as the fallback if the
blocking model becomes a measured problem.** Reasons: (1) typed requests
catch column/param mistakes at compile time, which matters for 15 tables;
(2) SQLSTATE cause mapping gives us `Unique_violation` for
`ON CONFLICT` / dedupe-key paths without string parsing; (3) it matches
Decodex's "one `query`/`transaction` interface" (`knowledgeWorkerOps.ts:62-85`)
so the SQL port is mechanical. The blocking concern is real but contained:
the read pool's connections are each used by one fiber at a time, so the
cost is the Eio domain they run on. **Concrete pattern:** the pool keeps
`n` (conn, domain) pairs; `acquire` returns the pair, the caller runs its
query on that domain through `Eio.Domain_manager.run` (which blocks the
calling fiber, not the domain), and `release` returns it. Every connection
has its own domain (4 + 2 = 6 domains, fine on a desktop CPU). This is a
small amount of plumbing; the alternative (`pgx_eio`) gives it natively at
the price of hand-written row decoding.

If caqti-eio proves awkward (e.g. `Caqti_connect.connect` needs a driver
registration that only `caqti-dynload` provides — check at first build),
switch `store_pg.ml` to `pgx_eio`; the `Store.S` interface keeps that a
single-module change. `caqti-driver-pgx` (caqti over pgx) exists upstream
but is **not** in nixpkgs.

##### 2.3.2 Transactions and advisory locks

```ocaml
(* pool.ml *)
val with_conn : Pool.t -> (Conn.t -> ('a, Err.t) result) -> ('a, Err.t) result
val with_tx   : Conn.t -> (Conn.t -> ('a, Err.t) result) -> ('a, Err.t) result
(* store_pg.ml *)
let lock_base tx base_id =
  Conn.exec tx "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))"
    [ `String ("agentos-knowledge:" ^ base_id) ]
```

- `with_tx` runs `BEGIN ISOLATION LEVEL READ COMMITTED` (default), the body,
  `COMMIT`; on `Error` or exception `ROLLBACK`; if `ROLLBACK` fails the
  connection is closed, not returned to the pool.
- Sync, rebuild swap, generation drop, job claim/heartbeat/complete, token
  mint all use the patterns from `knowledgeStore.ts:566-602,750-766` and
  `knowledgeJobs.ts:110-163` unchanged in SQL, only translated to caqti
  requests.
- A statement timeout is set per connection at acquire:
  `SET statement_timeout = '20s'` (Decodex's 20 s,
  `retrieval-postgres-backend.md:147`) for reads; indexer connections get a
  longer one (a rebuild batch of 200 pages with `CREATE INDEX` can exceed
  20 s) — `SET statement_timeout = '300s'` on the index pool, with the
  per-job heartbeat bounding the lease.

##### 2.3.3 Typed domain notes (short; full model in §04 §6)

- `type base_class = Library | Memory`; `boundary = Shared | Personal`;
  `source_mode = Git | Session` — the SQL columns stay text, but every
  conversion goes through `of_sql : string -> (t, Err.t) result` that rejects
  unknown values (`invalid-row`), never a default. The class is derived:
  `Memory` iff `boundary_type = 'personal' && source_mode = 'session'`
  (`knowledgeMemoryStore.ts:8-10`, K5).
- `type generation_status = Building | Validating | Ready | Active | Retired | Failed`
  — the SQL statuses seen in `knowledgeStore.ts:712-760` and
  `knowledgeSchema.ts:317` are `building`, `validating`, `active`, `retired`,
  `failed`; there is no `ready` status in Decodex's generation table
  (discovery snapshots have `ready`). Model the transition function
  `next : status -> event -> status option` and test that the swap is
  `Validating -> Active` with the previous `Active -> Retired` in one
  transaction (K11, K14).
- `content_address = Sha256 of string` with a smart constructor that accepts
  only 64 lowercase hex; `~sha256:<hex>` pins parse in `ref_parse.ml` with
  the same regex as `knowledgeContract.ts:82-88` (`~sha256:([0-9a-f]{64})`
  before `#` or end). Parse returns `content_address option`; verification
  compares against the cited unit's address (section if anchored, else page;
  `knowledgeStore.ts:903-913`).
- Results carry `class` (`Knowledge | Memory`), `authority`
  (`Local | Remote of string`), `base`, `generation` explicitly (§05's
  envelope). `authority` is `Local` for everything in v1; the type keeps the
  remote constructor for the deferred federation.
- `Err.t`: a named error variant — `Named of { code : string; message :
  string; status : int } | Internal of exn` — converted to JSON at the HTTP
  boundary (§2.4.3) and to exit codes in the CLI.

---

#### 2.4 HTTP API framework (service side)

The endpoint table, argument validation and result shapes are §05's. This
section fixes the choices the service makes around them.

##### 2.4.1 Process and listener

- `cohttp-eio` `Server.make_response_action` + `Server.run ~on_error ~stop`
  as llmproxy does (`ocaml/llmproxy/lib/proxy.ml:913-931`), on one socket.
- **Default bind: a Unix stream socket** `/run/agent-native-os/knowledge/knowledge.sock`
  (mode 0660, group `agentos` so the controller user and DSH clients can
  reach it), created by systemd `RuntimeDirectory=agent-native-os/knowledge`
  (the directory belongs to `agentkb`, group `agentos`); `--tcp
  127.0.0.1:PORT` for clients that only speak TCP (DSH's MCP HTTP client is
  an HTTP client; `httpunix://` is supported by cohttp-eio's client,
  `client.mli:26-30` — the DSH plugin can use it **[inference]**). Loopback
  only, never a public interface.
- **No TLS server in v1.** cohttp-eio 6.3.0's `Server.run` takes a plain
  listening socket (`server.mli:16-23`) and its interface has no TLS
  option; `ca-certs`/`tls-eio` in llmproxy are used on the client side
  (`lib/proxy.ml:213-232`). (`tls-eio` 2.1.0 does provide `Tls_eio.server_of_flow` **[verified]**,
  so a TLS accept loop could be written, but nothing in cohttp-eio does it
  for us.) On the same host a Unix socket is the transport boundary.
  If a remote client is needed later, terminate TLS in a small reverse proxy
  or add a TLS-wrapped accept loop — out of scope for v1. **[inference]**
- **Limits:** request body ≤ 64 KiB (`Content-Length` check and a bounded
  read; 413 above), header ≤ 16 KiB, response page content ≤ 512 KiB
  (K29), per-connection `Eio.Buf_read.of_flow ~max_size`.
- **Timeouts:** handler deadline 20 s (matches `statement_timeout`), idle
  keep-alive 60 s; a handler that exceeds returns `internal` and the
  connection is closed.

##### 2.4.2 Versioning and auth

- Paths under `/kb/v1/…` (§05). `/kb/health` unauthenticated, like llmproxy's
  `/health` (`ocaml/llmproxy/lib/proxy.ml:718-731`); it reports version,
  `db.state`, `indexer.state`, schema version, extension version, never
  secrets.
- **Auth: `Authorization: Bearer sk-kb-…`** (llmproxy uses `sk-cell-…`,
  `ocaml/llmproxy/bin/main.ml:175`). The service **mints its own tokens**
  (§04 §4.2): 256 random bits, shown once, only the SHA-256 stored in
  `knowledge_token`; `agentkb token mint --principal agent:<id> --cap read
  [--memory-owner human:<user>] [--project-scope …]` writes the hash, prints
  the token. `agentosd` stays the identity registry; the mint checks the
  agent id with `agentosd` when the caller is root or a service.
- Verification: hash the bearer, look up `knowledge_token` by `token_hash`
  (unique index), check `expires_at`/`revoked_at`, load capabilities and
  scope; every request updates `last_used_at` at most once a minute (write
  amplification guard). Unknown/revoked → 401 with the §05 codes.
- **Admin operations over HTTP** need the `admin` capability; over the Unix
  socket, the CLI may alternatively be run by the `agentkb` OS user or root.
  **No peer-credential check in v1**: eio 1.3 exposes no `SO_PEERCRED`
  (no peer-credential API in `lib_eio/unix/net.mli`), so the socket is
  protected by filesystem permissions (group `agentos`, 0660) and tokens,
  not by uid. If peer UID matters, the socket can be `0660 root:agentos` and
  the CLI runs as root only — the broker's model (`src/agentosd.py:334-336`)
  — but that makes agents' CLI use impossible. Open question Q4.
- **Rate limiting:** a per-token token bucket on search (in memory, 60/min
  burst 10) → 429; llmproxy has per-key quotas (`docs/reference/llmproxy.md`). **[inference]**

##### 2.4.3 Error model

One JSON envelope, llmproxy's shape with `type: "kb_error"` (§05):

```json
{"error":{"message":"…","type":"kb_error","code":"unknown_field"}}
```

`code` is a stable machine name from a closed OCaml variant
(`Err.code = Unknown_field | Wrong_type | … | Internal`), mapped to the HTTP
status table of §05 §5.1.2 in one place. Database errors are mapped in
`store_pg.ml`: `Caqti_error.cause` `Unique_violation` → `conflict` (409 or
the domain error), connect errors → `unreachable` (503), other `Request_failed`
→ `internal` (500, logged with the SQLSTATE, message generic — never the SQL
or a secret). A refused DB at start is not an HTTP error but a health state
plus a log line.

##### 2.4.4 MCP

- The MCP server is a **projection** of the same core: `mcp.ml` maps the
  JSON-RPC `tools/list` and `tools/call` onto the `service.ml` functions
  with the same argument validator as HTTP (§05 §5.1). Transport:
  streamable-http at `POST /kb/mcp` on the same listener (same auth header),
  and stdio (`agentkb mcp --stdio`) for harnesses that spawn it.
- No MCP library is in the pinned nixpkgs (the evaluated `ocamlPackages`
  attribute names contain none **[verified]**); the protocol subset needed
  (`initialize`, `tools/list`, `tools/call`, JSON-RPC framing for
  streamable-http) is small enough to write in `mcp.ml`. **[inference]**
- Tool errors come back as `isError: true` with the same JSON error text
  (K30), never a transport failure.

---

#### 2.5 Packaging and operations

##### 2.5.1 Flake package

Add to `flake.nix` next to `llmproxy` (`flake.nix:131-149`):

```nix
agentkb = pkgs.stdenv.mkDerivation {
  pname = "agentkb";
  version = "0.1.0";
  src = ./ocaml/agentkb;
  nativeBuildInputs = with pkgs.ocamlPackages_latest; [ dune_3 findlib ocaml ];
  buildInputs = with pkgs.ocamlPackages_latest; [
    eio eio_main cohttp-eio tls-eio ca-certs yojson digestif cmdliner
    caqti caqti-eio caqti-driver-postgresql
    cmarkit qcheck-alcotest
  ];
  dontConfigure = true;
  buildPhase = "dune build -p agentkb";
  installPhase = ''
    mkdir -p $out/bin
    install -m755 _build/default/bin/main.exe $out/bin/agentkb
  '';
};
```

Notes: `caqti-driver-postgresql` pulls `libpq` and `postgresql` (C bindings)
as propagated inputs **[verified]**; `cmarkit 0.3.0` is built with topkg, not
dune, but installs findlib metadata like any package, so it is usable from a
dune project **[inference] — confirm with a test build**; `digestif` gives
sha256 (used by llmproxy). Add the same list to `scripts/ocaml-env.sh`'s
`roots` so the dev environment and the package agree (the script builds the
env from the same pinned nixpkgs). The PostgreSQL package for the cluster is
a second flake package, `agentkb-postgres = pkgs.postgresql_17.withPackages
(ps: [ ps.pg_textsearch ]);` **[verified it evaluates]**.

##### 2.5.2 systemd units

`systemd/agentkb.service`, modelled on `systemd/llmproxy.service` (same
hardening flags: `NoNewPrivileges`, `PrivateTmp`, `ProtectSystem=strict`,
`ProtectHome=yes`, `ReadWritePaths`), plus the things this service needs:

```ini
[Unit]
Description=agentkb (knowledge service)
After=network.target agentpg.service
Wants=agentpg.service

[Service]
Type=simple
User=agentkb
Group=agentos
EnvironmentFile=/etc/agent-native-os/agentkb.env
RuntimeDirectory=agent-native-os/knowledge
RuntimeDirectoryMode=0750
StateDirectory=agent-native-os/knowledge
StateDirectoryMode=0700
ExecStart=/var/lib/agentctl-service/agentkb/bin/agentkb --state /var/lib/agent-native-os/knowledge serve
Restart=on-failure
RestartSec=2
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
ReadWritePaths=/var/lib/agent-native-os/knowledge /run/agent-native-os/knowledge
TimeoutStopSec=30
```

Notes:
- `User=agentkb` with a `Group=agentos` lets the socket be group-readable by
  the controller user, who is already in `agentos` (`scripts/provision-host.sh:125-133`).
- The service reads Git repositories in project roots under `/home` — but
  `ProtectHome=yes` blocks `/home`. The unit must list the project roots as
  `ReadOnlyPaths=<home>/code` (or the registered roots), or run with
  `ProtectHome=read-only`; the registered roots are in the `knowledge_project`
  table, and the provisioning script can generate a drop-in
  `ReadOnlyPaths=` for them. **[inference]** This is the one place llmproxy's
  sandbox cannot be copied verbatim.
- `StateDirectory=` creates `/var/lib/agent-native-os/knowledge` owned by the
  service user; the broker's `/var/lib/agent-native-os` is root-owned 0755
  (`scripts/provision-host.sh:136-142`) — the unit creates its own subdir.
- A separate `systemd/agentpg.service` (Type=notify or simple with `pg_ctl`,
  `User=agentpg`, `RuntimeDirectory=pg`, `RuntimeDirectoryPreserve=yes`,
  `ExecStart=…/postgres -D /var/lib/agent-native-os/pg/data -c
  shared_preload_libraries=pg_textsearch -c unix_socket_directories=/run/agent-native-os/pg -c listen_addresses=127.0.0.1`).
  The nixpkgs `postgresql_17` package ships `initdb`, `pg_ctl`, `pg_dump`,
  `pg_restore` **[verified]**.

##### 2.5.3 State directories, logs, health, backups

- `/var/lib/agent-native-os/knowledge/` (0700 `agentkb`): non-PG state only —
  `pgpass` (mode 2 only), a `config.json` if any non-secret settings are kept,
  `owner-id` (a random per-install lease owner suffix, so
  `lease_owner = agentkb-<host>-<pid>-<suffix>` distinguishes restarts).
- Logs: stderr → journald, one line per request at info with method, path,
  status, ms, principal (never the token); indexer job events
  (`job-started`, `job-succeeded`, `job-lease-lost`, `job-deferred`,
  `job-failed`) as Decodex emits them (`knowledgeIndexer.ts:101-115`).
- Health: `GET /kb/health` (unauthenticated) → `{ok, version, db:{state,
  error?}, indexer:{state, current?, processed, failed, deferred,
  lastError}, schema:{version}, extension:{name, version}}`; `ok` is
  `db.state = "ready"`. `agentkb doctor` runs the validation pass on a
  one-off connection and prints the same, exit 0/1 (like `agentos doctor`).
- Backups: `pg_dump -Fc` of the `agentkb` database on a systemd timer
  (`agentkb-backup.timer`), to `/var/backups/agentkb/<date>.dump`, 7 daily
  kept; restore = `pg_restore --clean --if-exists` into a fresh cluster. The
  database is small (docs + transcripts, no blobs beyond text); WAL archiving
  is not needed. **[inference]** The content ledger (K20) is in the dump.
- **Versioning of the extractor and re-index policy.** `rake-v2` (and
  `rake-v2-memory`) is ported to `extractor.ml` with the *same version
  strings* (`knowledgeExtractors.ts:41-53`) so a generation built by Decodex
  and one built by agentkb compare equal in `extractor_version`; the
  hypertext processor stays `hypertext-v1` (`core/hypertext.ts:12`). The
  port is a new implementation of the same deterministic pipeline, so
  outputs will not be byte-identical to the TypeScript (open question Q6):
  add `service_version` to the generation (D10) and on first start after
  installing a new build, enqueue a `rebuild` for every base whose active
  generation has `service_version IS NULL OR <> current` (same rule as
  Decodex's extractor check in `knowledgeWorkerOps.ts:209-214`, dedupe key
  `rebuild:<base>:<service_version>`), one job per base, never automatic
  before the DB validates. Changing the default extractor version later
  follows the same path (FR-KG10).

##### 2.5.4 Provisioning script

`scripts/provision-knowledge.sh` (root, idempotent, `--apply`/`--check`/
`--uninstall` like `scripts/provision-service-account.sh`), modelled on
`provision-host.sh`'s `apply_*` functions:

1. `nix build ./flake#agentkb-postgres` and `.#agentkb`; stage the binary into
   `/var/lib/agentctl-service/agentkb/bin/agentkb` (the same staging tree
   llmproxy uses, `scripts/provision-service-account.sh:146-161`).
2. Create `agentkb` and `agentpg` system accounts (nologin, no supplementary
   groups except `agentos` for `agentkb`).
3. `initdb` the cluster into `/var/lib/agent-native-os/pg/data` if absent
   (`--auth=peer --username=agentpg`), write `pg_hba.conf` with
   `local all all peer` and `local agentkb agentkb peer`; install and enable
   `agentpg.service` and `agentkb.service`; install the backup timer.
4. Create the database and schema: `createdb agentkb` as `agentpg`, then
   `CREATE ROLE agentkb LOGIN; CREATE SCHEMA agentos_knowledge AUTHORIZATION
   agentkb; CREATE EXTENSION pg_textsearch;` (as `agentpg`, the DB owner),
   then `sudo -u agentkb agentkb migrate`.
5. Write `/etc/agent-native-os/agentkb.env` (0644): `AGENTKB_DATABASE_URL`,
   `AGENTKB_SCHEMA`, `AGENTKB_STATE_DIR`, `AGENTKB_BIND`.
6. Mint the human admin token once (`agentkb token mint --principal
   human:kirakira --cap admin,read`), print it once, store the hash only.
7. `--check` verifies unit installed, socket present, `agentkb doctor` ok,
   extension version, schema version.

`install_unit` in `provision-host.sh:150-158` rewrites the unit paths; add
`agentkb.service` and `agentpg.service` to the unit list there too.

---

#### 2.6 Testing

- **Unit tests, alcotest** (in nixpkgs, 1.9.1). Pure modules get
  `test_<module>.ml` next to the contract suite. llmproxy's test is a
  hand-rolled `check` printer (`ocaml/llmproxy/test/test_proxy.ml:5-12`); use
  alcotest instead, as the pinned package is there.
- **Contract suite** `test_contract.ml`: one functor
  `module Suite (S : Store.S) = struct … end` with tests for every store
  operation — migrate/stamp, base ensure, sync (changed/deleted/unchanged),
  rebuild + validation + swap + stale refusal, retire/drop, jobs
  (enqueue dedupe, claim, heartbeat, lease-lost, fail/refund, sweep), search
  (BM25 ready and lexical fallback), discovery, hypertext/backlinks,
  content ledger. Run it twice: over `Store_fake` in every `dune runtest`,
  and over `Store_pg` against a live cluster in `test_live_pg.ml`.
- **Live PostgreSQL** `test_live_pg.ml` (skips when `initdb`/`pg_ctl` are
  not on PATH, as `test/retrieval-postgres-live.test.ts:40-49` does):
  `initdb -D $TMP/data -U agentkb --auth=trust -E UTF8 --no-locale`, append
  `shared_preload_libraries='pg_textsearch'` and
  `unix_socket_directories=$TMP/run`, `pg_ctl start -w`, `createdb`, `CREATE
  EXTENSION pg_textsearch`, run the contract suite against it, `pg_ctl stop`.
  The binaries come from the flake package
  (`postgresql_17.withPackages [ pg_textsearch ]`) — pass the package's
  `bin/` on PATH in the test `dune` rule or via an env var
  `AGENTKB_PG_BIN`. This is the only test that proves the pg_textsearch
  version's SQL surface (`to_bm25query`, `<@>`, `b=0.2`).
- **Property tests** with QCheck (`qcheck-core 0.91`, `qcheck-alcotest`
  0.91 in nixpkgs **[verified]**; note nixpkgs' `qcheck` pulls `qcheck-ounit`
  → `ounit2`, so depend on `qcheck-alcotest` directly):
  - `parse (print r) = r` for every reference form in §04 §5.1, including
    the `~sha256:<hex>` pin before `#anchor` and the memory handle forms
    (K31, K18).
  - Content address: `address (bytes) = "sha256:" ^ hex` matches
    `Digestif.SHA256.digest_string` and a known vector; a pinned read of
    unmodified content succeeds, of modified content fails `superseded` with
    the current address (K17, K18); section address is stable under edits
    outside the section.
  - Slug/base-name normalisation (`knowledgeBaseSlug`) and path
    normalisation (`normalizeKnowledgePath`: reject `..`, `\`, empty
    segments).
  - Query ladder: the filler-stripped form never loses an identifier token;
    a query that strips to nothing is kept as-is (K26).
- **End-to-end HTTP**: start the server on a Unix socket in a temp dir with
  the fake store; drive it with `Cohttp_eio.Client` over `httpunix://`; check
  status mapping, body limits, auth codes. A second run against the live PG
  store for search.
- **Migrations**: apply v1 on an empty schema; re-run (no-op); stamp a newer
  version and expect `schema-version`; a deliberately failing migration
  rolls back and leaves the old stamp.
- **Fake harness**: for `git_source.ml` tests, a real temporary repository
  (`git init`, commits) is cheap; no fake git needed. For transcript adapters
  (§03), fixture files.

---

#### 2.7 Open questions

1. **One domain or two for the indexer?** The recommendation keeps one
   process and uses `additional_domains` for HTTP; if a 5,000-page rebuild
   blocks the event loop long enough to fail the health check, the indexer
   moves to its own domain or a second unit. Needs a measurement on real
   data.
2. **Adopt a Decodex schema at version 4, or start at v1?** If the human
   wants to import an existing Decodex knowledge database (same tables),
   `agentkb` can accept `schema_version = 4` and migrate to 5 with the OS
   additions (`project_id`, `service_version`, new tables). Otherwise a
   fresh v1 is simpler. This decides the first migration's shape.
3. **Database name and port.** `agentkb` database in a dedicated cluster on
   5432/5433, or a shared `agentos` database holding other services'
   schemas? §01 Q5. The Unix socket path must not collide with the `~/pg`
   spike (`<home>/pg/run/.s.PGSQL.5433`).
4. **Peer credentials.** eio 1.3 cannot read `SO_PEERCRED`; admin over the
   socket is by filesystem permission and token. Is that acceptable, or must
   admin operations require uid 0 like `agentosd`? This decides whether an
   agent can run `agentkb project add` with an admin token.
5. **The password file in mode 2.** Who rotates it, and does the service
   re-read it on SIGHUP or on every reconnect?
6. **Reindex on port.** The OCaml extractor will not produce byte-identical
   output to `rakeV2.ts`. Is a first-boot rebuild of every base acceptable
   (D10's `service_version` rule), and must discovery snapshots match the
   TypeScript results or only pass K13's validation bounds? (§01 Q10.)
7. **Advisory lock namespace.** `agentos-knowledge:` versus keeping Decodex's
   `decodex-knowledge:` if both ever share a database.
8. **pg_textsearch version.** nixpkgs ships 1.2.0, the Decodex image 1.3.0,
   the host spike 1.7.0. Does the ranking behaviour (the `b=0.2` tuning,
   `to_bm25query` signature) differ between them? Needs a live comparison;
   if it does, pin the version that was evaluated and record it in health.
9. **MCP streamable-http transport details** (session id header, SSE vs
   JSON responses) are not standardised in the pinned packages; decide which
   subset DSH's MCP client requires before `mcp.ml` is written.
10. **Two auth models in the sibling drafts.** §04 §4.2 recommends
    capabilities `read`, `memory`, `admin:register`, `admin:tokens`,
    `admin:memory`; §05 §5.1 uses `read`, `memory`, `admin`. The service
    needs one token table and one capability enum; pick one set before
    `token.ml` is written (the table in §2.2.2 accepts either as `text[]`).
11. **`ProtectHome` and project roots.** If projects live under `/home`,
    the unit needs `ReadOnlyPaths=` for them (generated from the project
    table) or `ProtectHome=read-only`. Which, and does a project root outside
    the allowed list fail registration?

---

### 3. Ingestion pipeline

Status: draft section, read-only research. Nothing here is implemented.

**Sources.** Decodex is cited from the local checkout `HEAD` `66d9abc2`
(2026-11-22); short names (`knowledgeMemorySource.ts`, …) are relative to
`decodex/src/main/`. agent-native-os is cited from the working tree at
`c0dbf3c`. Harness stores were inspected on this host on 2026-12-30, layout
and record shapes only (no content is quoted). Sibling sections: §1
`01-foundation.md` (invariants K1–K39), §4 `04-registration-domain.md`
(projects, generations, cwd mapping), §7 `07-dsh.md` (DSH log details).

**Labels.** `[RULED]` = requirement or ruling (FR-KG*, decision record).
`[verified]` = observed on this host or read in source. `[inference]` = our
recommendation, not a Decodex fact. `unverified` = not confirmed.

**Scope.** The service ingests two things, and keeps them apart (K1, FR-KG7):

- **Project documentation** from Git → **library bases** (`source_mode = git`).
- **Session transcripts** from every harness installed on the host → per-project
  **memory bases** (`source_mode = session`, `boundary_type = personal`).

Unlike Decodex, the service reads each harness's **native store directly on
the host**. It does not read a Decodex mirror (no `remote-transcripts/`, no
`dsh/transcripts/`, no Decodex board/routine/worktree index). One adapter
interface, one adapter per harness. Decodex's per-engine parsers
(`knowledgeMemorySource.ts:173-518`) are the reference behaviour for the six
harnesses Decodex covers; they are re-expressed, not ported line for line.

---

#### 3.1 The adapter interface (OCaml)

Three levels: the **adapter** lists and reads one harness's store; the
**reducer** (shared by all adapters, not harness-specific) turns a raw event
stream into turns with the Decodex semantics of `finish` and `fitResponse`
(`knowledgeMemorySource.ts:129-170`); the **sync** (one shared driver) maps
threads to projects, checks change state, and writes batches.

```ocaml
(* --- what a harness store yields, after the adapter has decoded it --- *)
type engine = Codex | Pi | Omp | Claude | Zcode | Dsh | Agy | Opencode

type origin =
  | Interactive | Board | Routine | Fleet | Automated
  | Subagent                  (* engine- or harness-created child thread *)

type event =
  | Turn_start of { at : string option }
  | Turn_end of { at : string option; final : string option }   (* explicit final report *)
  | User of { at : string option; text : string; injected : bool }
  | Assistant of { at : string option; text : string;
                   model : string option; provider : string option;
                   message_id : string option }   (* id lets chunks of one message join *)
  | Title of string
  | Model of { model : string option; provider : string option }
  | Header of header                               (* first, once *)

and header = {
  thread_id : string; parent_thread_id : string option;
  cwd : string option; started_at : string option;
  origin_hint : origin option;     (* from the harness header, when it says *)
  title : string option;
  excluded : string option;        (* e.g. codex "guardian_review": no turns *)
}

type stat_key =
  | File of { path : string; mtime_ms : int64; size : int64 }
  | Sqlite_row of { db : string; mtime_ms : int64; size : int64;
                    rowid : int64 option; session_id : string }
      (* DB-level change key, as Decodex keys zcode by the store's mtime/size *)

type source = {
  key : string;          (* stable identity: "<engine>:<path>" or "<engine>:<db>#<session>" *)
  stat : stat_key;
}

type read_error =
  | Unreadable of string | Format_changed of string
  | Decode_failed of string | Too_large

type 'a result = ('a, read_error) Stdlib.result

module type HARNESS = sig
  val engine : engine
  val format_version : string      (* bumped when the adapter's parse rules change *)
  (** Configured roots (env/CLI), never hard-coded. *)
  val roots : env -> string list
  (** Candidates modified at or after [since], bounded by [max_files]. *)
  val list : env -> since:float -> max_files:int -> source list
  (** Cheap header-only read: thread id, cwd, parent, origin hint, excluded. *)
  val header : source -> header option result
  (** Full stream in file order; torn tail lines are skipped, not fatal. *)
  val events : source -> event Seq.t result
end
```

**The reducer** (shared, deterministic): a `User` with `injected = false`
opens a turn; `Turn_start`/`Turn_end` bound turns where the harness has them
(codex; DSH `turn/start`…`turn/end` as a fallback to a `user`-opened turn);
`Assistant` text joins the current turn; a turn with an empty request is
dropped; a thread keeps its **400 most recent turns**. A thread is
**automated** when any of: `origin_hint` is `Subagent`/`Automated`; the
**origin index** names it (see §3.6); its cwd is a **managed worktree** or a
registered project's worktree; its parent thread is automated. Interactive
turns keep all assistant text; automated turns keep the request and the
**final report** only. Bounds: request **6 KiB**, response **10 KiB**
(`fitResponse`: the final report is kept whole, commentary cut first, marker
`…[truncated N bytes]`). Redaction runs **before** bounding
(`knowledgeMemorySource.ts:58-61`, `:145-169`; K34, K35).

**Where the code lives.** `src/ingest/adapter.ml` (the signature and `event`),
`src/ingest/reducer.ml` (shared), `src/ingest/harness/<engine>.ml` (one module
each), `src/ingest/registry.ml` (root discovery, §3.7).

##### 3.1.1 The shared turn record

One `Memory_turn` per turn, as Decodex stores it (`knowledgeMemoryStore.ts:180-184`):

```ocaml
type turn = {
  thread_id : string; engine : engine; index : int;     (* 1-based, after slicing *)
  request : string; response : string;                   (* redacted, bounded *)
  started_at : string option; completed_at : string option;
  model : string option; provider : string option;
  cwd : string; origin : origin;
  parent_thread_id : string option;
  redactions : (string * int) list;                      (* per-kind counts, K34 *)
  transcript : string;                                   (* source key *)
  execution_target : execution_target option;            (* OS: cell/host id, optional *)
}
```

The stored document is `## Request\n\n…\n\n## Response\n\n…\n` at path
`threads/<threadId>/turn-<n>`, area `turns`; its sha256 is the turn's content
address (K17). The title is the first non-empty request line, cut to 120
chars (`knowledgeMemoryStore.ts:65-76`). One transcript per thread: when a
resumed or forked session writes several files under one thread id, the one
with the most turns wins, the later path on a tie (`:150-160`). A thread that
re-parses to no turns loses the turns it held (`knowledgeMemorySync.ts:185-186`).

##### 3.1.2 Per-harness adapters

Every store below was verified on this host except where marked. "Turn rule"
is what opens a turn and what is its response; "skipped" lists records the
reducer never reads. Origin is from harness metadata when it exists, else the
origin index (§3.6).

| Harness | Native store (verified layout) | Format | Turn rule | Skipped | Origin signals | Status |
|---|---|---|---|---|---|---|
| **codex** | `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl` (default `~/.codex`; 12 files, 329 MB on this host) | JSONL; lines `{timestamp, type, payload}`; `session_meta` (id, session_id, cwd, model_provider, source, thread_source, runtime_workspace_roots, base_instructions), `turn_context` (model), `event_msg` `task_started`/`task_complete` (turn_id, last_agent_message), `response_item` `message` role user/assistant/developer; also `world_state`, `token_usage_record`, `custom_tool_call(_output)`, `reasoning` | `task_started` opens, `task_complete` closes and its `last_agent_message` is the final report; without task events each user message opens. Request = `input_text`, response = `output_text` | developer messages, reasoning, tool calls/outputs, token counts. Synthetic user prefixes (`# AGENTS.md instructions for `, `<environment_context>`, `<permissions instructions>`, `<user_instructions>`, `<turn_aborted>`) | `thread_source = guardian_review` → excluded (no turns); `source.subagent` (nested `thread_spawn.parent_thread_id`, `agent_path`) → Subagent; child file `<parent>_<child>.jsonl`; `source = agent_created_thread` (automations) → likely automated, unverified; else origin index / cwd | verified layout; Decodex parser verified |
| **pi** | `~/.pi/agent/sessions/<cwd-slug>/<ts>_<uuid>.jsonl` (one level of cwd-slug dirs — Decodex's flat listing misses them, unverified in Decodex) | JSONL; header `{type:session, version, id, cwd, timestamp}`; `model_change` (modelId, provider), `thinking_level_change`, `message` with `message.role` user/assistant/toolResult/system, content blocks `text`/`toolCall`/`thinking`; assistant message carries `model`, `provider` | each user message opens; assistant `text` blocks form the response; `model_change` sets the model for following turns | toolCall, toolResult, thinking, system | none in header; origin index / cwd; `developer` role messages skipped | verified layout (3 files) |
| **omp** | `~/.omp/agent/sessions/<cwd-slug>/<ts>_<uuid>.jsonl` plus a sibling `<ts>_<uuid>/` dir with `local/N.log` (not sessions) | pi's format, plus `title`/`title_change` **before** the `session` header; `custom` (customType: `session_activation`, `date-cwd-reminder`, `committed-head`, `tool_execution_start`, …), `custom_message` (`customType`, `display`, `attribution`), `model_usage`, `service_tier_change`; assistant `message.model`/`provider` per message | same as pi; title from `title`/`title_change`/`session_info` | everything but `message`; `custom_message` and `developer` messages (Decodex skips `developer`, `custom_message` is unverified in Decodex) | none; origin index / cwd | verified layout |
| **claude** | `$CLAUDE_CONFIG_DIR/projects/<dir>/<uuid>.jsonl` (default `~/.claude`; absent on this host; `<uuid>/subagents/` sidechains excluded) | JSONL; `user`/`assistant` entries with `message.content` blocks, `cwd`, `timestamp`, `message.model` (`<synthetic>` ignored), `isSidechain`, `isMeta`, `isCompactSummary`, `isApiErrorMessage`; `custom-title`, `ai-title` | each typed user prompt opens; assistant `text` blocks join. Synthetic prefixes: `<task-notification>`, `<system-reminder>`, `<command-name>`, `<command-message>`, `<local-command-*…`, `<bash-input>`, `[Request interrupted`, `Caveat: `; `<system-reminder>…</system-reminder>` stripped from prompts | sidechain, meta, compact summary, tool_result-only entries, api error messages | none in transcript; Decodex classes external sessions by cwd alone | Decodex parser verified; store absent here (unverified live) |
| **zcode** | Decodex: `~/.decodex/zcode/home/.zcode/cli/db/db.sqlite` (engine home redirected, FR-ZC1). OS: `$ZCODE_HOME` or `~/.zcode/cli/db/db.sqlite` **[inference]**; absent on this host | sqlite: `session` (id, title, directory, path, time_created, time_updated), `message` (id, session_id, data JSON: role, synthetic, semantics.origin, parentID, modelId, providerId, time), `part` (message_id, data JSON: type `text`|`reasoning`|`tool`|`timeline`|`step`) | user message (`synthetic = true` and `semantics.origin = agent_runtime` are skipped) opens; assistant messages whose `parentID` names it join, text parts concatenated in part order; unlinked assistant goes to the latest turn | reasoning, tool, timeline, step parts | none; origin index / cwd | Decodex parser verified; store absent here (unverified live) |
| **dsh** | `$DSH_HOME/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd` (default `~/.dsh`; 410 logs on this host; a `session.lock` sibling; slug dir `_no-cwd` when no cwd) | **zstd**: one file of many small zstd **frames** (59 frames / 129 lines in a sample), each a JSONL row. Header line `{type:session, version:4, id, createdAt, cwd, parentSession?, isSeeded, origin?: subagent\|side\|rewind, delegationDepth?, agentPreset?}`; event lines `{type, seq, time (ms), data, surfaceOp?}`: `turn/start`/`turn/end` (`{turn, reason}`), `user/message` (`{content[], source:{kind, form?}, role, id}`), `assistant/message` (`{turn, step, message:{role, content[], source:{kind:model, provider, model, replayState}}, usage, stream[]}`), `system/message` (`source.kind = system-prompt`), `request/header` (`header.config.{provider, model}`), `tool/call`, `tool/result`, `step/*`, `job/*`, `session/title`, `model/selection`, `compaction` replacement `user/message` (`source.kind = compact-checkpoint`) | **native**: turn = `turn/start`…`turn/end`; request = `user/message` with `source.kind = user` text blocks; response = `assistant/message` `text` blocks (skip `reasoning`, `tool-call`); model/provider from `assistant/message.message.source` (or `model/selection`); title from the last `session/title` | `runtime-context`, `skill-catalog`, `agent-instructions`, `time-context`, `agent-message` (`form: relay`, parent→child), `subagent-settled`, `developer/message`, `system/message` | `origin = subagent`/`side` or `delegationDepth > 0` → Subagent; first human source `agent-message` → automated [inference]; `session.lock` alone does not mean a writer is alive | **native layout verified** (Decodex reads only its own mirror, `knowledgeMemorySource.ts:36-44`); format version-gated (`version: 4`) |
| **agy** (Gemini Antigravity) | `~/.gemini/antigravity/conversations/<uuid>.db` (20 files, 0.5–2.3 MB, mode 0600) plus `conversation_summaries.db` | sqlite (moved to a temp dir to open read-only: the host's sqlite could not open the original path, cause unknown). Tables: `trajectory_meta` (trajectory_id, cascade_id, trajectory_type, source), `steps` (idx, step_type, status, metadata, step_payload **blob**, step_format), `gen_metadata`, `executor_metadata`, `trajectory_metadata_blob` | **unverified**: payloads are protobuf blobs; no turn boundary is known without reverse-engineering the payload | unknown | unknown | **not covered by Decodex**; needs a payload decoder (§3.8 Q1) |
| **opencode** | `$XDG_DATA_HOME/opencode/opencode.db` (default `~/.local/share/opencode`; 250 KB, WAL mode; 0 sessions on this host) | sqlite: `project` (worktree), `session` (id, project_id, parent_id, directory, path, title, model, time_created, time_updated, time_archived), `message` (id, session_id, time, data JSON), `part` (message_id, data JSON), `session_input`, `session_message`, `event` | **unverified**, likely zcode-like (JSON `data.role`, `parentID`): message with role user opens, assistant linked by `parentID` joins | unknown | `session.parent_id` → child session; else origin index / cwd | **not covered by Decodex**; schema verified, shape unverified (§3.8 Q2) |

Notes:

- **zcode and opencode are the same family** (opencode's `session`/`message`/
  `part` schema). Decodex's zcode parser reads exactly `session.title`,
  `directory`/`path`, `message.data.role/parentID/modelId/providerId/time` and
  `part.data.type = text`. If opencode's `message.data` follows that shape,
  one adapter serves both with a different store path [inference].
- **claude is optional on a host**: absent here. Its adapter simply lists
  nothing.
- **Formats drift.** Each adapter has `format_version`; a version change
  re-parses (the file-state key includes it, §3.4). A parse that finds
  unknown top-level `type`s still reads known ones and records a warning
  rather than failing the file (Decodex: unknown lines are skipped).
- **No process spawns per item.** Decodex's memory sync runs "files only, no
  process spawns" (FR-KG8); here that becomes "no per-file subprocess".

##### 3.1.3 Reading the stores from OCaml

| Need | Pinned nixpkgs (`08188e72`) has | Recommendation |
|---|---|---|
| zstd (DSH) | No OCaml zstd package. `bytesrw` 0.3.0 has `withZstd` (optional libzstd binding, streaming `Bytes.Reader`/`Bytes.Writer`). zstd 1.5.7 / 1.6.0 in the store. | **In-process via `bytesrw` with `withZstd`** [inference]; fallback `zstd -dc` per file (DSH: 410 files) if `bytesrw` is not added. Multi-frame input decodes transparently (verified with the CLI: 59 frames → 130 lines). zstd stops at a truncated frame — the torn tail — and yields the frames before it, which the JSONL reader then tolerates. |
| sqlite (zcode, opencode, agy) | `ocamlPackages.sqlite3` 5.3.1 (mmottl bindings, `buildDunePackage`), `caqti-driver-sqlite3`. Not in the current `result-ocaml-env` (`scripts/ocaml-env.sh`). sqlite 3.54.1 in the store. | **Add `sqlite3` to the env** and open read-only (`SQLITE_OPEN_READONLY \| SQLITE_OPEN_URI`, `busy_timeout`), which reads a WAL-mode database without writing. Fallback: a `sqlite3` CLI binary (in the store, 3.51.2/3.53.3) spawned once per database, not per session. |
| JSON | `yojson` is already in the env. | `yojson` streaming per line; enforce `max_record_bytes = 64 MiB`. |
| Git | `git` on the host. | Three spawns per sync: `rev-parse --verify <ref>^{commit}`, `ls-tree -r -z --long`, `cat-file --batch` (§3.2). |

---

#### 3.2 Project documentation ingestion (Git source)

A library base is a projection of Markdown at **one resolved commit**
(K6–K10; FR-KG1–KG3).

**Which bases exist.** Every registered project whose root is a Git checkout
with a `docs/` directory is a library named after the project slug, indexed
from its **default branch** — `origin/HEAD`'s branch when the local branch
exists, else `HEAD` (`knowledgeService.ts:123-140, 196-203`). Explicit library
entries `(project, repo_root, ref, path)` add others; a configured entry wins
its name, and a configured entry with the same repo, path and ref replaces
the derived one (FR-KG1). The OS also allows a whole-repository library
(`path = ""`; §4 registration has `whole_repo`).

**Path filters.** Only files matching `/\.(md|markdown)$/i` under `path`
(`knowledgeGitSource.ts:28, 122`). Symlinks (mode `120000`) are skipped by
name. Paths are stored relative to the base's `path`.

**Bounds** (`KNOWLEDGE_GIT_LIMITS`, `knowledgeGitSource.ts:21-26`): at most
**5,000 pages**, **2 MiB per page**, **64 MiB per snapshot**, 30 s per Git
call. A page over a bound is skipped **by name** in the sync result
(`skipped: [{path, reason}]`). A listing that hit a bound is
`complete = false`, and a sync **never deletes** pages on an incomplete
listing. A rebuild refuses an incomplete listing outright
(`knowledgeStore.ts:706`).

**Per page, materialized** (`knowledgeStore.ts:500-535`):

1. **Search document** — area `pages`, path, `title` = first Markdown heading,
   else first body line cut to 120 chars, else the file name
   (`inferKnowledgeSearchTitle`, `:215-224`); `content` = the whole file
   text (frontmatter included); `content_hash` = sha256 of the file bytes.
2. **OKF concept** — only when the path is a concept path (`.md`, not
   `index.md`/`log.md`) and the frontmatter parses with a **non-empty `type`**
   (`core/okf.ts:63-136`). Tags must be a YAML list of strings; `timestamp`
   must be ISO 8601; `title` defaults from the concept id. Edges:
   - core: `markdown_link` (inline links outside the `## Citations`
     section), `citation` (links inside it), `derived_from`, `promoted_from`
     (frontmatter, hyphen or underscore key);
   - library (`libraryEdges.ts:42-63`): `supersedes` (list), `depends_on`
     (list), `relaxes` (string), `library_link` (each `links:` map entry,
     `metadata.linkKind` = the map key). Local references
     `plan:x`/`decision:y`/`evaluation:z`/`doc:name` resolve to a page in this
     base (`plans/x.md`, …); anything else stays a `targetResource` string.
   - A page that fails OKF validation is still a search document, with no
     concept.
3. **Phrase candidates** — from the generation's extractor (§3.3).
4. **Source file row** — `source_revision`, `content_hash`, `size_bytes`.
5. **Content ledger** — the page address and every **section address**
   (heading to the next heading of the same or higher level; duplicate
   anchors get `-1`, `-2`; fenced code ignored; `knowledgeContentAddress.ts:55-95`).

**Hypertext** (whole base, rebuilt on every sync,
`knowledgeStore.ts:623-635`; `core/hypertext.ts`, processor `hypertext-v1`):
documents with headings `{level, text, anchor, line}` (anchor = lowercased
text, non-word stripped, spaces → `-`), word/byte counts; links of kind
`internal_page`, `same_page_anchor`, `cross_kb`, `external`, `file_resource`
(inline, reference-style and autolinks; images skipped; code stripped).
Resolution: root path aliases `["docs"]`, relative-first then root, and
`x`, `x.md`, `x/index.md`, `x/README.md` candidates. Each link stores
`resolved_exists` and `resolved_anchor_exists`. Backlinks, orphan pages,
unresolved links, and **entrypoints** scored
`inbound×5 + outbound×1.5 + min(headings, 20) − unresolved×3` (top 10).

**Library snapshot address (content root).** `libraryRoot` =
`sha256` over the sorted `path\taddress\n` lines of the generation's live
pages, stored on the generation as `content_root` and in the ledger as unit
`library` (`knowledgeContentAddress.ts:98-101`; `knowledgeStore.ts:547-553`;
K17).

**Content ledger.** `(address, unit, knowledge_base, path, anchor,
first_revision, last_revision, git_object, first_seen_at, last_seen_at)`;
upsert moves `last_revision`/`last_seen_at` forward and keeps the first; no
generation column, never removed (K20). Memory turns are recorded as unit
`turn` so an address survives retention (FR-KG16).

**Sync transaction.** One transaction under
`pg_advisory_xact_lock(hashtextextended('decodex-knowledge:' || base_id, 0))`
(the OS may rename the key prefix; the lock is per base), then the BM25
index is ensured, then the base's status/revision is updated
(`knowledgeStore.ts:566-602`). Changed pages are re-materialized; deleted
pages are removed only when the listing was complete. A `knowledge_source_sync_runs`
row records before/after revision, counts, trigger and the first 50 skipped
paths.

---

#### 3.3 Derived processing

**Search document text.** For a library page, the whole Markdown file (title
derived separately). For a memory turn, the `## Request`/`## Response`
document. The BM25 index is a partial pg_textsearch index on
`(title || ' ' || content)` with `text_config='english', b=0.2`, named
`ix_kn_bm25t_<baseid>_g<generation>` (K16). Query shaping (filler strip,
ladder, echo demotion) is the search section's.

**Discovery pipeline** (`rakeV2.ts:1-26`, `core/discovery-pipeline.ts`,
`core/discovery.ts`, `core/concept-map.ts`; FR-KG11). Library extractor
`rake-v2`; memory extractor `rake-v2-memory`; `rake-v1` stays registered for
old generations. Deterministic: a pure function of the page text, the base's
glossary and the extractor version.

1. **Scrub.** Fences, inline code, link targets removed; table rows turned
   into sentences; URLs, file paths (with `:line`), file names, code
   identifiers (`camelCase`, `snake_case`, `ns:action`), requirement ids
   (`FR-…`, `INV-…`, `NFR-…`), hex hashes (7–64), dates replaced by phrase
   breaks. `rake-v2-memory` additionally drops stack frames (`at …`), log
   lines (timestamps, JSON logs), diff hunks and `diff --git` lines
   (`rakeV2.ts:63-93`).
2. **Densify.** Phrases of 2–3 words; per-page cap
   `min(150, 30 + words/150)`; a concept needs **≥ 3 occurrences on ≥ 2
   pages**; top 10 concepts, 6 clusters (`RAKE_V2_CONFIG`, `:41-48`).
3. **Document-frequency ceiling.** Drop concept keys on more than **35 %** of
   a base's pages, once the base has **≥ 10 pages** (`:50-51`, `:151-160`).
4. **Glossary alignment.** The base's glossary terms come from its
   `terminology.md` (default `glossaryPath`; bold terms opening a table row
   or list item, at most 400, `knowledgeStore.ts:311-321`). Memory bases align
   to **their project library's** `terminology.md`. Multi-word terms are
   delimited so RAKE extracts them whole; catalog concepts matching a term
   are marked `canonical: true` (`rakeV2.ts:100-107, 166-171`).
5. **Structure weighting.** Phrases in headings or in OKF `title`,
   `description`, `tags` score **×1.5** (`:116-148`).

**Snapshot.** `knowledge_discovery_snapshots` per `(base, generation,
extractor_version, config_hash)`: catalog, top concepts, concept map
(top 5 concepts, co-occurrence edges when they share ≥ 1 page), clusters
(concept components with ≥ 2 shared pages, top 6), entrypoints (top 5 pages
by top-concept count, concept count, evidence score). `content_revision` is a
sha256 over the candidates (`knowledgeStore.ts:637-659`).

**Memory specifics.** Only turns newer than the **discovery window**
(default 30 days) contribute candidates, at most **12 per turn**
(`MEMORY_STORE_LIMITS`, `knowledgeMemoryStore.ts:34-40, 185-189`); older
turns' candidates are dropped by eviction. Memory **links** (`memory-links-v1`,
`extractMemoryLinks`, `knowledgeMemorySource.ts:750-774`): knowledge URIs
(`decodex://knowledge/<kb>/pages/<p>.md[#a]`, `arboretum://…`), library
handles `plan:`/`decision:`/`evaluation:`/`doc:` against the project's
library, and `docs/*.md` paths; at most 50 per turn. They resolve against the
target library's **active** generation; backlinks come back in their own
`memoryBacklinks` group.

**Versions that force a new generation.** A generation records
`extractor_version`, `processor_version` (hypertext version for libraries;
`memory-links-v1` for memory) and `config_hash`. A synced library whose
active generation's extractor differs from the current default is rebuilt in
the background: at most one open rebuild job per base and target extractor
(`knowledgeWorkerOps.ts:207-215`; FR-KG10). A new BM25 index **kind**
(`per_graph_bm25_title`) also rolls the lifecycle (K16). The OS should treat
any change to the adapter's `format_version`, the reducer's bounds or the
redaction patterns the same way for memory bases [inference]: a version bump
re-parses changed files and triggers a rebuild of affected memory bases.

**Concept map / clusters** are outputs of the same snapshot; no separate
table.

---

#### 3.4 Incremental sync, generations and the swap

**Change detection.**

- *Library*: by `content_hash` (sha256 of the file bytes) against the
  generation's live `knowledge_source_files`. Deletions only when the listing
  is complete.
- *Memory*: by the file-state table `knowledge_memory_files` keyed by the
  source key — `(engine, mtime_ms, size_bytes)` truncated to ints, status
  `indexed | empty | unmapped | invalid | failed`, error, thread id, base id,
  turn count (`knowledgeSchema.ts:363-374`). For sqlite stores the change key
  is the **database's** mtime/size (Decodex zcode: one store write re-parses
  every session it moved, and the file-state table skips the rest). A parser
  change is applied by clearing the engine's file state (or, in the OS, by
  including `format_version` in the key).

**Incremental sync into the active generation** (libraries): changed pages
re-materialized, hypertext and discovery rebuilt, content root updated, BM25
ensured, all in one transaction under the base lock. **Memory sync** works
per base in batches (25 threads or 2,000 turns), each batch a transaction
under the same lock: delete the threads' old rows, insert turns, ledger,
files, candidates, links; then per touched base: evict, resolve links, rebuild
discovery, ensure BM25 (`knowledgeMemoryStore.ts:163-254`).

**Full rebuild beside the active generation** (`knowledgeStore.ts:705-776`;
K11–K15): insert generation N+1 as `building` (one `building` generation per
base; one abandoned after 30 min untouched), materialize in batches of 200
pages, build hypertext/discovery/content root, ensure BM25, validate, then
swap.

**Validation before the swap** (`validateGeneration`, `:824-846`):

- page count equals the source listing;
- **canary queries**: up to 3 titles of the previous generation's
  best-linked pages (this generation's when there is none), reduced to the
  first 4 words longer than 2 chars; each must return ≥ 1 hit;
- unresolved links ≤ `max(ceil(prev × 1.5), prev + 10)` (FR-KG9; K13).

**Swap**: one transaction, `FOR UPDATE` on the base, base lock held; refused
`stale` if the active generation moved or a sync advanced the source
revision during the build (the rebuild retries once from a fresh snapshot);
old generation marked `retired`; new one `active` with `activated_at`.

**Retirement**: a `retire` job enqueued 65 s after activation; retired
generations dropped after a 60 s grace, failed ones at once, in batches of
5,000 rows per derived table, index dropped; the active generation is never
dropped (K15).

**Jobs** (`knowledgeJobs.ts`, `knowledgeIndexer.ts`; K38):

- `knowledge_index_jobs`: `kind` (`rebuild`, `retire`, `memory-sync`, …),
  `dedupe_key` (partial unique index over `queued`/`leased` → **one open job
  per key**), payload, progress, result, attempts/max_attempts (default 3),
  lease owner/expiry (2 min), heartbeat, available_at, priority.
- Claim: `UPDATE … WHERE id = (SELECT id … (queued AND available_at ≤ now) OR
  (leased AND lease_expires_at < now) … ORDER BY priority DESC, queued_at FOR
  UPDATE SKIP LOCKED LIMIT 1)`. Two service instances split work and never
  run the same job.
- Heartbeat every 30 s (pulse); a lost lease surfaces as `LeaseLost` and the
  handler must stop without completing.
- Failure requeues with a 60 s backoff until max attempts, then stays
  `failed`. A **deferral** (no disk headroom) refunds the attempt and retries
  in 15 min.
- `sweep()` fails expired leases whose attempts are spent.

**Concurrency.** Decodex runs **one job at a time** per indexer worker,
which is a single loop (`knowledgeIndexer.ts:18`; shipped differently from
the plan's "two bases at once", `knowledge-memory-and-reindexing.md §6`).
Library syncs of one base are also serialized in-process by name, and across
instances by the advisory lock. The OS with one service process may run N
indexer workers (e.g. 2) [inference]; the dedupe key, leases and the per-base
lock make that safe.

**Disk headroom guard** (FR-KG10; `knowledgeWorkerOps.ts:89-166`): a rebuild
or memory sync defers when free bytes on the database volume are below
`2 × base size + 5 GiB`, where base size is the active generation's content
bytes `× 3` (index overhead). The deferral is named
(`disk-headroom: … needs N GiB free …`).

**Retention** (K36): turns older than the retention window (default 90 days;
in this repo's `HEAD` a finite window, `origin/main` defaults to `keep` —
the foundation's D8 decides) are evicted in batches of 5,000; phrase
candidates older than the discovery window (default 30 days) are dropped;
each thread keeps at most **400** turns; there is no total cap, the disk
guard is the only size bound (`knowledge-memory-and-reindexing.md §6`).
Windows are whole days 1–365, fractional truncated, missing → default.

**Redaction** (`knowledgeRedaction.ts:20-56`; K34): twelve pattern families
— private key blocks, Anthropic/OpenAI/OpenRouter keys, GitHub tokens, Slack
tokens, AWS keys, Google keys, JWTs, `Bearer`/`Basic` headers, URL
credentials, labelled secrets (`api_key=`, `password:`, `token=`, … with
identifier prefixes) — replaced by `[redacted:<kind>]` (scheme or label
prefix kept), **line count preserved**, per-kind counts recorded on the turn.
Redaction runs on request, commentary and final report before bounding.

**Turn bounds** (K35): request 6 KiB, response 10 KiB, record 64 MiB. A
response over its bound keeps the final report whole and cuts commentary
first; commentary gets whatever room remains above 256 bytes.

**Memory sync pass limits** (`knowledgeMemorySync.ts:83-87`): at most
**1,500** changed transcripts parsed per pass, **4 passes** per job
(stopping early when none remain), batches of 25 threads / 2,000 turns.

---

#### 3.5 Scheduling in agent-native-os

Decodex schedules from Electron main: two timers (memory sync every 10 min,
library sweep every 10 min), plus a forced schedule when the retrieval
connection comes up and after a settled session turn
(`main.ts:2936-2965, 3391`; `knowledgeService.ts:63-65, 234-279`). The
enqueue is idempotent while a job is open, and the job itself is picked up by
the indexer loop (poll 15 s, lease heartbeat 30 s).

The OS service (one process, indexer Eio domain, §1 D7) runs the same shape
as a **sweep loop**:

| Trigger | Action | Cadence |
|---|---|---|
| Boot (systemd start) | enqueue `memory-sync` and a library sweep, both `dedupe_key` idempotent | once |
| Timer: library sweep | for every registered project with a library base: `git rev-parse` the ref; enqueue sync only when the revision moved or never synced (per-base freshness guard 60 s) | 10 min (`LIBRARY_SWEEP_INTERVAL_MS`) |
| Timer: memory sync | build the plan (§3.5 roots + projects) and enqueue `memory-sync` with `dedupe_key = "memory-sync"` | 10 min (`MEMORY_INTERVAL_MS`) |
| Project registered / changed / removed (§4) | enqueue sync for the new library; the next memory sweep covers the new memory base | event |
| DSH plugin push on `turn/end` (§7) | nudge: enqueue a `memory-sync` (dedupe collapses repeats) — the file stays the source of truth | event |
| Optional file watch (inotify on the roots, debounced) | same nudge | optional [inference] |
| After a job succeeds | rebuild enqueues its own `retire` job after the grace period | chain |

How it meets the leased job table: the sweep **never works directly**; it
only enqueues (`ON CONFLICT (dedupe_key) WHERE status IN ('queued','leased')
DO NOTHING`) and wakes the indexer loop. The indexer claims with
`FOR UPDATE SKIP LOCKED` and runs one job at a time (or N with N workers).
`knowledge.autoSync` (default on) as a kill switch stops every automatic
sweep and trigger, manual sync stays; memory on/off is its own switch
(`knowledge.memory.enabled`, default on) [RULED FR-KG13].

**How new harness stores are discovered.** The OS owns the root list; it is
not hard-coded in adapters:

```ocaml
type env = {
  home : string;                    (* the controller user's HOME *)
  codex_home : string;              (* $CODEX_HOME | $HOME/.codex *)
  claude_config_dir : string option;(* $CLAUDE_CONFIG_DIR | $HOME/.claude; absent = none *)
  dsh_home : string;                (* $DSH_HOME | $HOME/.dsh *)
  xdg_data_home : string;           (* $XDG_DATA_HOME | $HOME/.local/share *)
  xdg_config_home : string;         (* $XDG_CONFIG_HOME | $HOME/.config *)
  zcode_home : string option;       (* $ZCODE_HOME | $XDG_CONFIG_HOME/zcode *)
  gemini_home : string;             (* $GEMINI_HOME | $HOME/.gemini *)
  extra_roots : (engine * string) list; (* config: per-cell or test stores *)
}
```

- The registry lists a harness only if its root directory exists; a missing
  store lists nothing and never fails the sync (Decodex: "a fresh install with
  no zcode traffic yet never fails the sync").
- Roots follow the harness's own environment variables so an isolated or
  test instance indexes only its own sessions (FR-KG13). Decodex's
  `DECODEX_ENGINE_DATA_DIR` and its mirror dirs are **not** carried over.
- New harness = a new module implementing `HARNESS` + a line in the registry
  + optionally a root in config; no schema change (the engine is a text
  column, the thread id and source key are opaque strings).
- Per-session cells (§1.4) that run their own harness with a relocated home
  are covered by `extra_roots` [inference].

---

#### 3.6 Mapping harness threads to projects

**By cwd, longest registered root.** `projectForCwd(cwd, projects)` picks
the project whose registered root is the longest prefix of the resolved cwd
(`knowledgeMemorySource.ts:613-622`). A thread whose cwd maps to **no**
registered project is **skipped**: recorded in the file-state table with
status `unmapped`, never indexed, and no `home-sessions` catch-all (shipped
differently from the plan, `knowledge-memory-and-reindexing.md §6`; FR-KG12).
`home-sessions` exists only for a project registered at the home directory.

**Worktrees map to their project.** Decodex recognises managed worktrees by
location (`/.decodex/worktrees/`, `/dcx-routine-…`) and by its worktree
registry; a thread in a managed worktree is **automated** (request + final
report only) and maps to its project
(`knowledgeMemorySource.ts:567-609, 137`). In the OS the rule is §4's: a cwd
inside a worktree (any `.git` file or dir whose `git_common_dir` equals a
project's) maps to that project [RULED, §4 §2.4]; Decodex's path patterns do
not exist here.

**Origin index.** Decodex marks a thread automated from its board tasks,
routine runs, fleet attempts and durable automated-thread index. The OS has
no such index; the equivalent is:

1. harness metadata: codex `source.subagent`/`thread_source`, DSH
   `origin = subagent|side` or `delegationDepth > 0`, opencode `parent_id`,
   Decodex-style child thread ids [inference];
2. the origin table: rows `(project, thread_id, origin)` written by whoever
   created the thread (the broker's wake/cron/automation code, the DSH plugin
   for `dsh-xmpp-wake` and `spawn_configured_agent`, §7) — `origin ∈ {board,
   routine, fleet, automated}` [inference, needs a §4/§7 owner];
3. a managed worktree as cwd.

**Sandboxes and other UIDs.** Sessions in sandboxes or under other UIDs live
in another HOME/store, not in the controller's; the controller service
cannot read them (and must not). In the OS, a session created by the broker
for a cell runs as its session UID; its harness home is that session's private
dir, not `$HOME` of the controller [inference, §4 §4.6]. Such sessions are
only indexed if their store is registered as an `extra_root` (or the harness
writes its session into the controller store, which only same-UID unconfined
DSH does). Sessions from other people's accounts on the machine are
out of scope.

**Which stores are per-user.** codex, pi, omp, claude, dsh, zcode, opencode,
agy all live under the invoking user's HOME; on a multi-user host the
service reads only the controller user's (it is that user's personal memory).

---

#### 3.7 Pipeline in order (one memory sync job)

```
plan = projects (registered) ∪ memory bases;  env = roots (§3.5)
for each harness with an existing root:
  list candidates modified ≥ retention_cutoff, ≤ 1,500 changed per pass
for each candidate (yield between files):
  stat → change key; skip if (engine, format_version, mtime, size) unchanged
  header → thread_id, cwd, parent, excluded, origin hint
  cwd → project (longest root); none → record "unmapped", skip
  events → reducer → turns (redact, bound, 400 latest)
  batch per base: 25 threads or 2,000 turns
  flush: one transaction under the base lock:
    delete old rows of these threads in the active generation
    insert search docs, source files, phrase candidates, links, ledger
    record file state (indexed | empty | invalid | failed)
per touched base (and every base with evictions):
  evict turns older than retention (batches of 5,000)
  drop candidates older than discovery window
  resolve memory links against libraries' active generations
  rebuild discovery snapshot (rake-v2-memory over the window)
  ensure the BM25 index
checkpoint progress after each flush (lease heartbeat)
```

#### 3.8 Open questions

1. **agy (Antigravity) decoding.** `steps.step_payload` is a protobuf blob
   with no documented schema; is agy in v1? If yes, who writes the decoder
   (reverse-engineer the payload, or read the harness's own transcript
   export if one exists)? Until then the adapter is a stub that lists
   nothing. `unverified`.
2. **opencode message shape.** Schema verified, data JSON shape not (no
   sessions on this host). Confirm against a populated store whether
   `message.data` follows zcode's shape (`role`, `parentID`, `modelId`,
   `providerId`, `time`) so one adapter serves both.
3. **zcode native home.** Decodex redirects zcode's home; the OS would read
   the user's own `~/.zcode` store — confirm the native path and schema
   (`session.directory`/`path`) with a populated store. `unverified`.
4. **Native DSH log vs Decodex mirror.** Native gives per-message
   model/provider and `turn/start`/`turn/end`; confirm the native turn rule
   (does one `turn/start`…`turn/end` contain several `user/message`? Sample:
   one turn, one human message, 16 steps) and how compaction
   (`compact-checkpoint` replacing user messages) is treated — Decodex's
   mirror drops compaction; the native reader should too.
5. **DSH automation origin.** The header has no "automated" field; is the
   origin table of §3.6 acceptable (who writes it), or should the service
   infer from the first `user/message` source (`agent-message` relay)?
6. **Changed-file growth in sqlite stores.** DB-level `(mtime, size)` means
   one write to `opencode.db` re-parses every session in it. Add a per-session
   `time_updated`/rowid pre-filter? (Decodex does not; acceptable while
   stores are small.)
7. **Tooling.** Confirm `bytesrw` (with zstd) and `sqlite3` 5.3.1 can be added
   to `scripts/ocaml-env.sh` and the flake's OCaml set without pulling a
   second OCaml; else fall back to `zstd -dc` and a `sqlite3` CLI.
8. **Origin table ownership.** The automated-origin table is new schema;
   it needs an owner in §4 (registration) or §7 (DSH) — the ingestion
   section only reads it.
9. **Retention default.** Foundation D8: finite window (`HEAD`) or `keep`
   (`origin/main`). This section is agnostic.
10. **Multi-worker indexer.** One job at a time (Decodex) or N indexer
    workers in one process? The lease table supports both.

---

### 04 — Projects, domain model, and references

Status: **draft** (one section of the knowledge-service design spec).
Scope: what a project is in agent-native-os, the bases a project owns, who may
read them, the reference/handle grammar, and the OCaml domain types.

Evidence tags: **[D]** verified in Decodex code or decisions; **[O]** verified
in agent-native-os (`src/`, `spec/`); **[I]** inference or recommendation of
this section; **[U]** unverified. Paths are relative to the named repo
(`decodex/…`, `agent-native-os/…`).

---

#### 1. Recommendations at a glance

| Question | Recommendation | Why |
|---|---|---|
| Project registry | `knowledge.project` table in Postgres is authoritative. It is written only by the service's `admin` CLI, which runs as the service's OS user. No config file and no discovery. | One transactional source of truth with the bases. §2.3 |
| Project identity | A uuid `project.id` that never changes, plus a unique `slug` derived from the repo root's name. Handles and base names use the slug. | The Decodex project-id rule **[D]** (`decodex/docs/terminology.md`: Project id) and handle-grammar open question 1. §2.2 |
| Base names | `<slug>` for the library, `<slug>-sessions` for memory. Both are reserved while the project exists, even if the library is absent. | FR-KG1/FR-KG12 **[D]**. Avoids the `-2` suffix drift in `knowledgeService.localBases` **[D]**. §2.5 |
| Discovery | None. `project add` checks the root (Git checkout, `docs/`, default branch) and reports named problems. It does not refuse the add. | An operator names the project. §2.3 |
| Remotes (`<kb>@<remote>`) | **Defer.** The grammar and tables reserve the syntax. The service refuses remote refs with `remote-unavailable` (or `remote-unsupported`). | The spec's other sections own federation. §3.3 |
| Authorization | Bearer tokens minted **by the knowledge service** for a principal, verified by SHA-256 in Postgres. `agentosd` stays the identity registry: it records which agent ids and UIDs exist, and the mint request is checked against it. | §4.2 |
| Scheme | Canonical scheme `agentos://knowledge/…` and `agentos://memory/…`. `decodex://` stays an accepted **input alias** forever. Stored and emitted refs use `agentos://`. | §5.2 |
| Handles | Unchanged: `[project/]kind:id[@rev][~sha256:<hex>][#frag]`, `thread:<id>[#turn-<n>]`, `<kb>:<path>[#anchor]`. | Handle-grammar decision **[D]**. §5.1 |

---

#### 2. Projects

##### 2.1 What a project is

A **project** is one Git repository registered with the knowledge service. It
has one library base and one memory base. Its checkouts (main tree and linked
worktrees) all map to it.

Decodex today **[D]** (`decodex/src/main/knowledge/knowledgeService.ts:174-204`):
- A registered project whose root is a Git checkout with a `docs/` directory
  is a library.
- The library is named after the root's basename, slugified
  (`knowledgeBaseSlug`), and indexed from the default branch: `origin/HEAD`'s
  branch when that local branch exists, else `HEAD`.
- Settings `knowledge.bases` can add bases (other repo, ref or path), and
  configured names win.
- The memory base is `<slug>-sessions`, or `home-sessions` when the root is
  `$HOME` (FR-KG12).
- The project id is the uuid in `.decodex/project.json`, shared by the main
  tree and all worktrees **[D]** (terminology: Project id).

agent-native-os today **[O]**:
- `agentosd` knows *agents* (id, role `agent|profile`, token hash) and
  *sessions* (per-session UID 20000–29999, systemd unit, account). See
  `agent-native-os/src/agentosd.py:81-119`.
- Cells have a service account, a workspace and a DSH home
  (`agent-native-os/spec/cell.md` §1–2).
- It has **no** concept of a registered Git project. Projects are new here.

##### 2.2 Attributes

| Attribute | Type | Notes |
|---|---|---|
| `id` | uuid | Immutable. A local project is created by `project add`. The uuid is fresh and not taken from `.decodex/project.json` **[I]**, so no Decodex state is needed to register. |
| `slug` | `^[a-z0-9][a-z0-9-]{1,39}$` | Unique. Default: slugify the repo root basename. It must not be a reserved kind, or start with `FR-`/`INV-`/`plan`… **[D]** (handle-grammar §Knowledge references). |
| `root_path` | absolute path | The **main** checkout (the directory holding `.git/`, or the common dir). Worktree roots are not stored (§2.7). |
| `git_common_dir` | path or null | The canonical `git rev-parse --git-common-dir`. This is the identity check: two registrations with the same common dir are the same repository **[I]**. |
| `default_branch` | text or null | Resolved at registration the Decodex way (`origin/HEAD` if the local branch exists, else `HEAD`) **[D]**. A null value means `HEAD` at each sync. |
| `docs_scope` | `{ path: "docs", ref: <default_branch>, whole_repo: false }` | The library's source. `whole_repo: true` indexes the whole tree except ignored roots, with a size cap **[I]**. This replaces Decodex's settings `knowledge.bases` entry for the same repo **[I]**. |
| `description` | text | For manifests. Default: `Project library of <root> (docs/, default branch)` **[D]**. |
| `owner_principal` | principal id | The principal that registered the project or was assigned by admin. It defaults to the human user **[I]**. |
| `created_at`, `updated_at` | timestamptz | |
| `removed_at`, `removed_reason` | timestamptz, text | Set when the project is removed (§2.6). |
| `library_base`, `memory_base` | base ids | One each. The names derive from the slug (§2.5). |

`home-sessions`: Decodex treats `$HOME` as a pseudo-project whose memory base is
`home-sessions` **[D]**. Here, `$HOME` is **not** a project. If a "home" memory
base is wanted, it must be an explicit project with a dedicated slug. Mark
this **[U]** until the memory section rules on it.

##### 2.3 Registration: Postgres table, not a config file

**Recommendation: a `knowledge.project` table in Postgres, written only
through the service's admin CLI.**

| Option | Verdict | Reason |
|---|---|---|
| `knowledge.project` table | **Chosen** | The bases already live in Postgres (`knowledge_bases` **[D]**). Registering a project and creating its two bases is one transaction. Handles and refs resolve against the same store. A memory base has a `personal` boundary that needs a principal reference, which a file cannot express. |
| Config file (like Decodex settings) | Rejected | A second source of truth, which can drift from the bases. A service restart is needed to reload. It also needs its own schema and permission rules. |
| Auto-discovery | Rejected as the default. Allowed as a suggestion only: `project add --discover <dir>` lists candidate Git checkouts that have `docs/`, and the operator adds them. | Cells and sessions carry a workspace path, not a repository registry **[O]**. Discovery would register directories the operator never chose. It would also register worktrees and clones as duplicates. |

Registration is a privileged operation. Two paths reach it:
- **Human admin (primary):** `knowledge-admin project add --root <path> --slug <s> [--whole-repo] [--description …] [--default-branch <b>]`.
- **Mint an admin token (second path):** an agent holding `admin:register` mints a token scoped to one principal or one path. An example is a DSH plugin asking the human. Approval stays with the human.

`project add` steps (one Postgres transaction, then enqueue jobs):

1. **Check the root.** `git -C <root> rev-parse --git-common-dir` gives the
   main checkout. `--show-toplevel` gives the top level. The root must be a
   checkout, not a bare repository.
2. **Check `docs/`.** Without it, and without `--whole-repo`, the project is
   still registered. Its library base stays `source_status = 'absent'`, and
   the command prints the named warning `docs-directory-missing`.
3. **Resolve `default_branch`** (§2.2).
4. **Derive the slug** if not given, and check that it is unique among live
   projects and not reserved. A clash is `ambiguous-project`, which names both
   candidates **[D]**. The admin may pass `--slug` to break the tie.
5. **Upsert `knowledge.project`.**
6. **Ensure the library base** `<slug>`: `ensureBase` semantics, idempotent on
   `name` **[D]** (`knowledgeStore.ts:426`).
7. **Ensure the memory base** `<slug>-sessions`: `class = memory`,
   `boundary_type = personal`, `source_mode = session`, `owner = project
   owner`.
8. **Enqueue `sync` for the library** and `memory-sync` for the memory base
   (dedupe keys per base).

`project list` shows slug, id, root, branch, base names, sync state, and
whether `docs/` exists. `project show <slug>` adds the generation and revision.
`project remove <slug>` is covered in §2.6.

**Removal, renames and duplicates:**
- **Remove** sets `removed_at`. The bases become `source_status = 'removed'`.
  Readers get `not-found` for the project's handles. A pinned
  `~sha256:` ref still resolves from the content ledger while Git history
  keeps the bytes (§5.4) **[D]**. Dropping the bases' rows is a separate
  `project purge --confirm <slug>` that needs no in-flight job. It never
  deletes ledger rows **[D]** (`knowledgeSchema.ts:21-24`).
- **Renames:** `slug` is mutable only through `project rename <old> <new>`.
  Handles and base names change. Old slugs stay reserved and resolve to a
  `renamed` redirect for one release **[I]**. The project `id` never changes.
  Library handles stored as `<project>/kind:id` are not rewritten, and
  resolution reports `renamed` with the new slug.
- **Duplicates:** the `git_common_dir` unique key prevents them. A second
  clone with a different common dir is a *different* project, because it may
  sit at a different revision. Registering both with the same slug fails with
  `ambiguous-project`.

##### 2.4 Checkouts, worktrees and cwd mapping

- Worktrees of a registered repository have the same `git_common_dir` as the
  main checkout. They map to the same project. The index reads the
  **default branch** of the main checkout's Git object store, not the
  worktree's checked-out branch **[D]** (FR-KG1: default branch; untracked
  files in a worktree are never indexed — "tracked or it does not exist").
- Mapping a cwd to a project: walk up from `cwd`, find the nearest
  `.git` (dir or file), and read its common dir. Compare that with
  `knowledge.project.git_common_dir`. The **longest-prefix** rule applies to
  path grants, not to repositories **[I]**. A session's cwd inside
  `<home>/code/decodex/.decodex/worktrees/x` maps to `decodex`. A nested
  repository maps to itself.
- A session's cwd with no matching project: the knowledge tools still work
  by base name. Only handles without a project prefix, and `@revision`
  resolution, need the session's project (via `X-AgentOS-Project`, §4.5).

##### 2.5 Base naming and reservations

| Base | Name | Reserved even if… |
|---|---|---|
| Library | `<slug>` | `docs/` is absent or the repo is not yet synced |
| Memory | `<slug>-sessions` | memory is disabled for the project |

- Reserved names: all live project slugs, their `-sessions` forms, and the
  reserved kinds of the handle grammar. A configured "extra base" (another
  ref or path of the same repo, as in FR-KG1) becomes a **secondary library
  base** `<slug>-<label>` in the same project. It needs its own name, and
  there is no second memory base.
- There are no `-2` suffixes **[I]**. Decodex's `claim()` appends `-2` when
  two roots share a basename **[D]** (`knowledgeService.ts:181-186`). Here a
  clash fails at `project add`.

---

#### 3. Bases

##### 3.1 Classes and attributes

One table, `knowledge.base`. The column names keep Arboretum's
`knowledge_bases` names where they exist, so the Decodex queries still apply
**[D]** (`knowledgeSchema.ts:70-82`, `knowledgeStore.ts:389-409`).

| Attribute | Library base | Memory base |
|---|---|---|
| `class` | `library` | `memory` |
| `name` | `<slug>` | `<slug>-sessions` |
| `scope_type` | `project` (or `global` for an extra base) | `project` |
| `boundary_type` | `shared` | `personal` (always) |
| `source_mode` | `git` | `session` |
| `authority` | `local` (manifest field; remote = `remote`) | `local` |
| `source_config` | `{repoRoot, ref, path, projectId, glossaryPath:"terminology.md", wholeRepo}` | `{projectId, ownerPrincipal, sources:[…], retentionDays}` |
| `source_status` | `pending` \| `synced` \| `stale` \| `error` \| `absent` \| `removed` | `pending` \| `synced` \| `error` \| `removed` |
| `source_last_revision` | commit SHA at the active generation | `null` |
| `source_last_synced_at` | timestamptz | timestamptz |
| `active_generation` | int | int |
| `source_capabilities` | `GIT_SOURCE_CAPABILITIES`: read/search/index yes, **write no** **[D]** (`knowledgeContract.ts:28-36`) | `{read:true, search:true, index:true, write:false}` |
| `owner_principal` | project owner | project owner (the **only** principal allowed by default) |
| manifest extras | `indexGeneration`, `stats` | `class:"memory"`, `indexGeneration`, `stats` |

Reads are never writes. Library write-back is a Git change **[D]**
(`knowledgeService.ts:467-471`). The memory base's source is the DSH session
transcripts of this host (§4.4). Each turn record is bounded and redacted
(FR-KG13) **[D]**.

##### 3.2 Generations

Each derived row belongs to one `generation` of its base. Readers use
`active_generation` **[D]** (`knowledgeSchema.ts:263-335`). The state
machine of `knowledge.index_generation.status`:
`building → validating → active → retired`, and `building → failed`. A
rebuild writes generation N+1 beside the active one and swaps the pointer
after validation **[D]** (FR-KG9). `content_root` is the generation's Merkle
root (§5.3).

##### 3.3 Remotes: defer

Decodex names remote bases `<kb>@<remote>` and reads them through Arboretum's
Knowledge API (`knowledgeService.ts:18-22`, FR-KG6) **[D]**.

**Recommendation:** the grammar and the ref parser keep `<kb>@<remote>`
reserved. The service has no remote table and returns
`remote-unavailable` for any `@<remote>` ref until a federation section
adopts it. Remotes need credentials in custody (Decodex keeps them OS-encrypted
**[D]**, `2026-10-02-knowledge-remote-credentials.md`), a network grant for
the session netns (loopback-only by default **[O]**, README "Sandboxed,
network-isolated sessions"), and a federation ranking policy. None of these
is in scope for the first release.

---

#### 4. Identity, principals and authorization

##### 4.1 Principals

| Principal kind | Id form | Who | Created by |
|---|---|---|---|
| `human` | `human:<unix-user>` (e.g. `human:kirakira`) | The desktop user. Admin for every project. | Provisioning |
| `agent` | `agent:<agent-id>` where the agent id is the DSH session id **[O]** (README: the DSH session id is the broker agent id) | A per-session agent, running under its own `agentos-<uid>` when confined | Mint on first use, or by admin |
| `service` | `service:<name>` (e.g. `service:indexer`, `service:memory-ingest`) | The service's own components | Provisioning |
| `cell` | `cell:<cell-id>` | A cell's DSH home (its root session) | Mint by admin |

Each principal row also stores `unix_uid`, `agentos_agent_id` and `role`.
`role` is `agentosd`'s `agent` or `profile` **[O]**. A `profile` principal
(the shared `dsh-profile` token **[O]**) is **not** admin here. It only
identifies, and it never implies a human.

##### 4.2 Token model

**Recommendation: the knowledge service mints its own tokens. `agentosd`
stays the identity registry.**

- `knowledge.token(id uuid, token_hash sha256, principal_id, capabilities
  text[], project_scope text[] | null, memory_owner principal | null,
  expires_at, revoked_at, created_by, last_used_at)`.
- A token is 256 bits of random data, shown once. Only its SHA-256 hash is
  stored. This copies `agentosd`'s `token_hash` pattern **[O]**
  (`agentosd.py:81-90`).
- **Why not mint in `agentosd`:** `agentosd` is a root service with a
  SQLite DB and a coarse model ("admin = peer UID 0") **[O]** (README
  "Broker: `agentosd`"). Adding knowledge capabilities there would put
  knowledge policy in a root process. The knowledge service verifies its
  own tokens. On mint it checks the caller against `agentosd`: the agent id
  exists (`identity`), and the session UID matches (`session status`) when
  the caller is root or a service.
- The human admin path needs no agentosd check. The CLI runs as the
  controller user (uid 1000) or root.

##### 4.3 Capabilities and what they authorize

| Capability | Decodex plugin permission **[D]** (`decodex/docs/plugin-development.md:177-178`) | Authorizes |
|---|---|---|
| `read` | `knowledge:read` | `list`, `get`, `pages_list`, `read_page`, `read_ref` on library bases in scope; `search`, `search_all` (shared bases only); `discovery`, `discovery_all`; `links`, `hypertext`, `backlinks`, `entrypoints`, `unresolved`, `graph`; `resolve` (handle resolution). Never a memory base. |
| `memory` | `knowledge:memory` (needs `knowledge:read`) | Memory-base list, read, search and resolve, **only** for the memory bases the token names in `memory_owner`. Memory is stripped from ambient `search_all` unless the request names the base or `boundaryType: "personal"` **[D]** (FR-KG7). |
| `admin:register` | — (no plugin permission; human or admin token only) | `project add`, `rename`, `remove`, `purge`; base config; `sync` |
| `admin:tokens` | — | Mint and revoke tokens |
| `admin:memory` | — | Read any principal's memory (audited) |

A read with an insufficient capability fails closed with the named reason
`forbidden` and HTTP 403. A memory request from a token without `memory`
fails `memory-not-permitted` (403). Neither is "not found", so the caller can
tell missing content from a denial.

`project_scope`:
- null means every shared library base. This is the default for agent tokens.
- A list means only those projects.

This is the `out-of-scope` reason of the handle grammar **[D]**
(`2026-10-01-handle-grammar.md` §Failure reasons).

##### 4.4 Memory bases are personal

- A memory base is readable only by tokens whose `memory_owner` equals the
  base's owner, and that hold `memory`. The default owner is the human. An
  agent reads a memory base only after the human explicitly mints
  `--memory-owner human:<user> --cap memory` (opt-in). Memory is **never**
  part of ambient federation **[D]** (FR-KG7), never in another principal's
  results, and never returned in `backlinks` (memory backlinks are a
  separate `memoryBacklinks` group **[D]**).
- **Which transcripts feed which memory base:** the memory base of a project
  holds the threads whose cwd maps to that project (§2.4) **[I]**. Decodex
  attributes a remote session's mirrored transcript to the desktop project
  its session was started from **[D]** (FR-KG12). The session section owns
  ingestion.

##### 4.5 How a DSH session gets a token

The token is a capability scoped to that session. It is not in the environment
of every child process.

1. The DSH plugin (the knowledge bundle) receives the DSH session id, which is
   the agent id **[O]**.
2. On first use it calls `agentos knowledge token --for-session <sid>`. The
   broker client authenticates as the profile (the controller user's broker
   token **[O]**). The knowledge service mints an `agent:<sid>` token with
   `[read]` (and `[memory]` only if the admin enabled memory for that agent
   id).
3. The token is written to the session's **private dir**, mode 0600, owned by
   the session UID:
   - confined shell (`agentos-task@<sid>.service`): `$HOME/.config/agentos/knowledge-token`
     (`$HOME` = `/var/lib/agent-native-os/runtime/sessions/<sid>` **[O]**,
     README "Commands run in the session's own HOME");
   - unconfined DSH (same-UID, no broker session): the DSH session's private
     credential dir under `$DSH_HOME`, never `~/.config/agent-native-os/`,
     which the shared profile token uses **[O]**.
4. The plugin calls the knowledge service over its local socket (HTTP over a
   Unix socket, the service section's choice) with `Authorization: Bearer
   <token>`, `X-AgentOS-Agent: <sid>` and, when known, `X-AgentOS-Project:
   <slug>` for unprefixed handles.

##### 4.6 How per-session UID isolation interacts

| Caller | Enforcement |
|---|---|
| Confined agent shell (agentos session, UID `agentos-<uid>`) | The socket's group/ACL admits only the agentos accounts and the controller user. The token is the capability. The UID only confirms that the token file was not read by another session. The same-UID prototype has no boundary **[O]** (README "Broker token sharing"). |
| Unconfined DSH agent (controller UID) | Same token. Isolation is logical: token scoping plus per-call audit (`knowledge.audit(principal, op, base, path, outcome)`). |
| Human (CLI, GUI) | Admin path, uid 1000 or 0. No token needed for the admin CLI over the local socket (peer-UID check, as `agentosd` does for admin **[O]**). |
| Indexer / memory ingest (service) | `service:indexer`, `service:memory-ingest`, internal socket only. It reads the project root with an fs read grant. |

A session UID is not used to authorize reads directly. Several sessions share
the controller UID **[O]**, and agent UIDs are recycled after destroy
**[O]** (README "Service account"). Authorization is by principal and
capability, and the UID is only a second check at mint time.

---

#### 5. Reference and handle grammar

##### 5.1 Grammar (EBNF)

This keeps everything the handle-grammar, content-address and memory-turn
decisions accept **[D]**.

```ebnf
(* A reference in text is one of: handle | ref *)
handle      = [ project "/" ] kind ":" kind-id [ "@" revision ] [ "~" content ] [ "#" fragment ]
            | requirement-id ;

requirement-id = "FR-" 1*( ALPHA / DIGIT / "-" ) | "INV-" 1*( ALPHA / DIGIT / "-" ) ;

kind        = "plan" | "decision" | "evaluation" | "doc" | "method"        (* knowledge, library *)
            | "thread"                                                     (* memory *)
            | "card" | "work" | "attempt" | "run" | "exception" | "pr" ;   (* record *)
kind-id     = slug | date-id | path-stem | thread-id | record-id ;
date-id     = date "-" slug ;                     (* YYYY-MM-DD *)
revision    = hex { hex } ;                       (* knowledge: commit, >= 12 chars when stored;
                                                     records: integer revision *)
fragment    = anchor | "turn-" nonzero | "criterion-" integer ;
content     = "sha256:" 64hex ;                   (* lowercase hex *)
project     = slug ;

ref         = knowledge-ref | memory-ref ;

knowledge-ref = kb-ref ":" path [ "~" content ] [ "#" anchor ]
              | scheme "://" "knowledge/" pct-seg "/pages/" path-uri [ "~" content ] [ "#" pct-anchor ] ;
kb-ref      = kb-name [ "@" remote ] ;
remote      = 1*( lower / DIGIT / "-" ) ;         (* ^[a-z0-9][a-z0-9-]{0,39}$ *)

memory-ref  = "decodex://memory/" pct-seg "/threads/" thread-id "/turn-" nonzero [ "~" content ]
            | "agentos://memory/" pct-seg "/threads/" thread-id "/turn-" nonzero [ "~" content ] ;
(* The handle form of a turn is  thread:<thread-id>[#turn-<n>]  above. *)

scheme      = "agentos" | "decodex" ;             (* agentos = canonical; decodex = accepted alias *)
path        = seg { "/" seg } ;                   (* no empty, "." or ".." segment; no backslash *)
path-uri    = pct-seg { "/" pct-seg } ;
anchor      = slug-like heading anchor            (* knowledgeHeadingAnchor: [a-z0-9-], dedup -1,-2 *)
slug        = lower *( lower / DIGIT / "-" ) ;    (* names: ^[a-z0-9][a-z0-9-]{0,39}$ *)
thread-id   = 1*( ALPHA / DIGIT / "_" / "." / "-" ) ;   (* 1..200 *)
nonzero     = digit { digit } ;                   (* >= 1, turns numbered from 1 *)
hex         = DIGIT / "a" / "b" / "c" / "d" / "e" / "f" ;
```

Notes from the code **[D]** (`decodex/src/main/knowledge/knowledgeContract.ts`):
- **Short form** splits at the **first** `:`. The token before the colon is
  matched against the closed kind set first; anything else is a knowledge
  base name.
- **`@<remote>`** uses the last `@`.
- **The content pin** is `~sha256:<64 hex>` directly before `#` or at the end.
- **The memory URI** names the turn as a path segment, never a fragment. A
  `…/threads/<id>#turn-<n>` form is refused with a named error
  (`2026-10-02-memory-turn-references.md`).

##### 5.2 Scheme: `agentos://` canonical, `decodex://` accepted

| Option | Verdict |
|---|---|
| Keep `decodex://` canonical | Rejected. The service is not Decodex. New stored provenance would bind to a product name that no longer owns the scheme. |
| New `agentos://` canonical, `decodex://` parsed as an alias | **Recommended** |
| Short forms only (`kb:path`, `thread:`) | Not enough. A transport URI is needed in tool results (`decodex/docs/decisions/2026-10-01-handle-grammar.md` "Alternatives": URIs stay as the transport form). |

Rules:
- **Emit** `agentos://knowledge/<kb>/pages/<path>~sha256:<hex>#<anchor>` and
  `agentos://memory/<base>/threads/<id>/turn-<n>~sha256:<hex>` in `uri` and
  `contentRef`.
- **Accept** `decodex://` on input forever. Every `decodex://` ref from
  Decodex history, decisions, evaluations or transcripts resolves unchanged.
  `arboretum://knowledge/…` is accepted only when remotes exist (§3.3).
- **Canonical `handle`** in resolution results is always in the short form
  (`plan:x`, `thread:<id>#turn-2`, `<kb>:<path>`). It never carries a scheme.
- A `decodex://memory/…` input is **normalized** to `agentos://memory/…`
  in output. The two forms are one citation, so this breaks the
  "accept both spellings" rule of the memory-turn decision only for the
  *scheme*, not the turn path. An alias is not a second spelling of the
  same reference; it is the same reference with an old scheme name.

##### 5.3 Content addresses

- **Page:** `sha256` of the file's bytes at the indexed revision.
- **Section:** `sha256` of the page bytes from the heading to the next heading
  of the same or higher level, skipping fenced code. Duplicate anchors get
  `-1`, `-2`… **[D]** (`knowledgeContentAddress.ts:55-95`).
- **Turn:** `sha256` of the stored turn record after redaction and bounds.
- **Generation:** `content_root` = `sha256` of the sorted `path<TAB>address\n`
  lines (a Merkle root) **[D]** (`libraryRoot`).
- **Ledger:** `knowledge.content_ledger(address, unit, knowledge_base, path,
  anchor, first_revision, last_revision, git_object, first_seen_at,
  last_seen_at)`, primary key `(address, base, path, anchor)`. It outlives
  generations and is never deleted by a rebuild **[D]**
  (`knowledgeSchema.ts:388-402`). For Git libraries, the bytes come back
  from `git cat-file` by `git_object`.

##### 5.4 Resolution rules

Resolution fails closed. It never resolves "nearly" **[D]**.

| Input | Result |
|---|---|
| Unpinned `<kb>:<path>` or URI | The page at the base's **active generation** and `source_last_revision`. The report carries that revision and address. |
| Unpinned handle `plan:<slug>` | `docs/plans/<slug>.md` in the project's active generation at `source_last_revision`. An unprefixed handle uses `X-AgentOS-Project`, else the project of the caller's cwd. |
| `@<commit>` | The page at that commit, via `git show <commit>:<path>` (bounded). `revision-not-found` if absent. The content is the bytes at that commit, verified against `~sha256:` if present. |
| `~sha256:<h>` (page) | **Exact bytes**: search the ledger for the address and read them back. Git: `git cat-file blob <git_object>`, verified by re-hashing. Memory: only while retention keeps the record. |
| `~sha256:<h>#anchor` (section) | The section bytes whose address is `<h>`, or a section of the page that hashes to `<h>`. |
| `~sha256:<h>` mismatch with current | `superseded`, **with the current address** (`supersededMessage`, **[D]**). |
| `~sha256:<h>` not producible (rewritten history, past retention) | `unavailable`. The address still verifies any bytes presented against it. |
| `thread:<id>` | The thread's turns (a list). With `#turn-<n>`, that one turn. A thread that belongs to another principal's memory base gives `not-found` (no existence leak) **[I]**. |
| `thread:<id>` found in several memory bases | `ambiguous-prefix`-like: `ambiguous-thread`, naming both bases **[I]**. |
| Record kinds (`card:`, `work:`…) | `record-not-served` (the explorer's rule: recognised, not read **[D]**, FR-KG15). |
| Unknown kind token | Parsed as a knowledge base name, as the grammar requires. A base that does not exist gives `not-found`. |

Named failure reasons (union of the handle grammar's **[D]** and the
content-address decision's): `unknown-kind`, `unknown-project`,
`ambiguous-project`, `ambiguous-prefix`, `ambiguous-thread`, `not-found`,
`untracked-only`, `revision-not-found`, `out-of-scope`, `remote-unavailable`,
`superseded`, `unavailable`, `record-not-served`, `forbidden`,
`memory-not-permitted`, `renamed`.

`untracked-only` means the file exists in the main checkout but is not in
the indexed revision. The resolver checks this only when the caller's cwd
maps to the project, using the worktree's index **[I]**. The index itself
never reads untracked files **[D]** ("Tracked or it does not exist").

##### 5.5 Resolution report (JSON)

The shared envelope of the handle grammar **[D]** (§What resolution returns),
with the fields the new service adds **[I]**.

```json
{
  "ok": true,
  "input": "decodex://knowledge/decodex/pages/plans/project-library.md~sha256:<h>#design-principles",
  "handle": "plan:project-library#design-principles",
  "uri": "agentos://knowledge/decodex/pages/plans/project-library.md#design-principles",
  "contentRef": "agentos://knowledge/decodex/pages/plans/project-library.md~sha256:<h>#design-principles",
  "class": "knowledge",
  "authority": "plan",
  "project": "decodex",
  "base": "decodex",
  "path": "plans/project-library.md",
  "anchor": "design-principles",
  "provenance": {
    "revision": "<40-hex commit of the active generation>",
    "generation": 7,
    "contentAddress": "sha256:<h>",
    "sectionAddress": "sha256:<h>",
    "pageAddress": "sha256:<page>",
    "libraryRoot": "sha256:<root>",
    "gitObject": "<blob id>",
    "remote": null
  },
  "observedAt": "2026-12-30T02:00:00Z",
  "pinned": true,
  "resolvedFrom": "ledger"
}
```

- `resolvedFrom`: `active-generation` | `ledger` | `git-object`.
- `authority` for a knowledge base is the library class: `normative`,
  `decision`, `plan`, `evaluation`, `guide` or `method` **[D]**. For memory it
  is always `memory`.
- Failure shape:

```json
{
  "ok": false,
  "input": "decodex://knowledge/decodex/pages/plans/project-library.md~sha256:<old>#design-principles",
  "reason": "superseded",
  "handle": "plan:project-library#design-principles",
  "current": { "contentRef": "agentos://knowledge/decodex/pages/plans/project-library.md~sha256:<new>#design-principles",
               "revision": "<commit>" },
  "message": "superseded: … now holds other content (cited ~<old>; current is ~<new>). Read the current version or the cited one from history.",
  "observedAt": "2026-12-30T02:00:00Z"
}
```

`message` keeps the Decodex `supersededMessage` wording **[D]**
(`knowledgeContentAddress.ts:105-109`), so agents trained on it still
recognise it.

---

#### 6. Domain model (OCaml)

Short sketch only. Module layout belongs to the service section.

```ocaml
(* --- ids and names --- *)
type project_id = string          (* uuid *)
type slug = string                (* ^[a-z0-9][a-z0-9-]{0,39}$ *)
type base_name = string           (* slug or <slug>-sessions *)
type thread_id = string           (* [A-Za-z0-9_.-]{1,200} *)
type revision = Commit of string | Record_rev of int
type commit = string              (* full or abbreviated hex; >= 12 when stored *)

type base_class = Library | Memory
type boundary = Shared | Personal
type source_mode = Git | Session
type authority = Local | Remote of string
type source_status =
  | Pending | Synced | Stale | Error of string | Absent | Removed

type base = {
  id : string; name : base_name; class_ : base_class;
  project : project_id option; boundary : boundary; source_mode : source_mode;
  authority : authority; status : source_status;
  last_revision : commit option; last_synced_at : string option;
  active_generation : int; owner : principal_id;
}

type generation_status = Building | Validating | Active | Retired | Failed
type generation = {
  base : base; number : int; status : generation_status;
  source_revision : commit option; content_root : content_address option;
  extractor_version : string; counts : (string * int) list;
}

type project = {
  id : project_id; slug : slug; root_path : string; git_common_dir : string;
  default_branch : string option; docs_path : string; whole_repo : bool;
  description : string; owner : principal_id; removed_at : string option;
  library_base : base_name; memory_base : base_name;
}

(* --- content --- *)
type content_address = Sha256 of string          (* 64 lowercase hex *)
type anchor = string

(* --- parsed references --- *)
type kind =
  | Plan | Decision | Evaluation | Doc | Method          (* knowledge *)
  | Thread                                                (* memory *)
  | Card | Work | Attempt | Run | Exception | Pr          (* record *)

type ref_body =
  | Knowledge of { kb : string; remote : string option; path : string;
                   anchor : anchor option }
  | Memory_turn of { base : string; thread : thread_id; turn : int }

type parsed_ref =
  | Handle of { project : slug option; kind : kind; id : string;
                revision : revision option; content : content_address option;
                fragment : string option }
  | Requirement of string
  | Ref of { scheme : [ `Agentos | `Decodex ]; body : ref_body;
             content : content_address option }

(* --- resolution --- *)
type resolution_authority = Normative | Decision | Plan | Evaluation | Guide
                          | Method | Memory | Record_owner of string

type failure_reason =
  | Unknown_kind | Unknown_project | Ambiguous_project | Ambiguous_prefix
  | Ambiguous_thread | Not_found | Untracked_only | Revision_not_found
  | Out_of_scope | Remote_unavailable | Superseded of content_address
  | Unavailable | Record_not_served | Forbidden | Memory_not_permitted
  | Renamed of slug

type resolution =
  | Resolved of { handle : string; uri : string; content_ref : string;
                  class_ : [ `Knowledge | `Memory | `Record ];
                  authority : resolution_authority; project : slug option;
                  base : base_name option; path : string; anchor : anchor option;
                  revision : commit option; generation : int option;
                  content : content_address; observed_at : string;
                  resolved_from : [ `Active_generation | `Ledger | `Git_object ] }
  | Failed of { input : string; reason : failure_reason;
                current : content_address option; message : string }

(* --- principals --- *)
type principal_kind = Human | Agent | Service | Cell
type principal_id = string
type capability =
  | Read | Memory | Admin_register | Admin_tokens | Admin_memory
type principal = {
  id : principal_id; kind : principal_kind; unix_uid : int option;
  agentos_agent_id : string option; role : [ `Agent | `Profile ];
}
```

Invariants to test (property-based):
- `parse (print r) = r` for every ref form in §5.1.
- A content pin never moves: `resolve r~sha256:h` returns bytes that hash to
  `h`, or fails `superseded`/`unavailable`.
- `decodex://x` and `agentos://x` resolve to the same `Resolved` record,
  except `uri`.
- A `Memory` base name never appears in a `Shared`-scoped result.
- A slug that is a kind name is refused at `project add` and `project rename`.

---

#### 7. Glossary (terms the code should use)

| Term | Meaning in this service | Not |
|---|---|---|
| **project** | A registered Git repository: one library base, one memory base, many checkouts. | "repo" for a worktree; "workspace" |
| **base** | A named knowledge store: a library base or a memory base. | "kb" (short form only, in references) |
| **library base** | The Git-sourced, shared, read-only base of a project (`docs/`, default branch). | "wiki", "knowledge" alone |
| **memory base** | A personal base of session turns, `<slug>-sessions`. Never knowledge. | "history base", "chat base" |
| **generation** | One immutable build of a base's derived rows. Readers follow the active generation. | "snapshot" (a generation has a `content_root`) |
| **page** | One Markdown file of a library base, addressed by path. | "document" (search document) |
| **concept** | A page with OKF frontmatter (`type`), with typed edges. | "node" |
| **turn** | One stored user→agent exchange record in a memory base, addressed `turn-<n>`. | "message" |
| **thread** | A conversation: an engine thread id, many turns. | "session" (DSH session = broker agent) |
| **reference** | Any parsed `handle` or `ref` (§5.1). | "link" (a link is page content) |
| **handle** | The short canonical form `[project/]kind:id[@rev][~sha256][#frag]`. | "id" |
| **content address** | `sha256:<hex>` over a citable unit's canonical bytes. | "version" |
| **extraction** | Turning a generation's pages into search documents, concepts, edges, phrase candidates. | "parse" |
| **discovery** | The deterministic concept snapshot: catalog, clusters, entrypoints. | "search" |
| **sweep** | The periodic freshening of every library base (once per interval; a kill switch stops it). | "cron", "poll" |
| **job** | A leased unit of index work (`sync`, `rebuild`, `memory-sync`, `discovery`), with one open job per dedupe key. | "task" (agentosd task = session) |
| **lease** | A job's claim: owner, expiry, heartbeat. | "lock" (a lock serializes; a lease queues) |
| **principal** | Who a call is made for: human, agent, service or cell. | "user" |
| **capability** | What a token allows: `read`, `memory`, `admin:*`. | "permission" (that is a DSH plugin permission) |

---

#### 8. Open questions

1. **Slug stability.** Handles and base names use the slug. A repo-root rename
   changes it, and stored handles break unless a `renamed` redirect exists
   (§2.3). Should the service also accept `id:<uuid>` handles for stability?
2. **Memory ownership model.** Is there one memory base per project that only
   the human reads (§4.4), or per-principal memory bases (`<slug>-sessions-<agent>`)?
   Decodex has one per project; the token model here assumes one owner.
3. **`home-sessions`.** Does `$HOME` get a project (§2.2), or is home memory
   dropped?
4. **Token minting.** Does `agentosd` gain a `knowledge.token` passthrough,
   or does the DSH plugin call the knowledge service directly with the profile
   token (§4.2)? The second needs a `token-mint` endpoint that accepts the
   profile token only from uid 1000.
5. **Scheme transition.** Is a permanent `decodex://` input alias acceptable
   to the lead and to the migration section, or should old refs be rewritten
   once in the library check?
6. **Extra bases.** Does the first release support secondary library bases
   (`<slug>-<label>` for another ref or path, FR-KG1) or only the `docs/`
   default (§2.5)?
7. **`whole_repo`.** What is the excluded set (`.git`, ignored roots,
   worktrees) and the size cap?
8. **Record handles.** The knowledge service recognises `card:`/`work:` and
   refuses them (`record-not-served`). Does agent-native-os get a record
   kernel, or do those kinds stay reserved for Decodex?
9. **Remotes.** Does federation re-enter scope at all (§3.3), or is the
   `@<remote>` syntax reserved indefinitely?
10. **`untracked-only`.** It needs the caller's cwd mapped to a project and a
    Git index check. Should the service do it (it reads a working tree, not
    the object store), or drop the reason?

---

### 05 — The search API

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

#### 5.1 Two faces, one core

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

##### 5.1.1 HTTP endpoint table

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
| `authority` | `"local"` for every base served here (kept for compatibility) | `knowledgeContract.ts:55-57`; `knowledgeStore.ts:405` |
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

##### 5.1.2 HTTP status mapping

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

#### 5.2 Search semantics

##### 5.2.1 Query parsing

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

##### 5.2.2 Scoring (BM25 via pg_textsearch)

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

##### 5.2.3 Result bounds and grouping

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

##### 5.2.4 Snippets

`matches` is the Decodex shape: ≤3 trimmed lines containing a query token,
≤240 chars each. **[inference]** Add a `matchLine` (the first match) with
`line` number and a byte range so a UI can highlight; keep `matches` for
compatibility. Highlighting markup is a client concern (the API returns
offsets, not HTML).

#### 5.3 Read API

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

#### 5.4 Graph and discovery API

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

#### 5.5 Errors and validation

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

#### 5.6 CLI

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

#### 5.7 Open questions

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

---

### 06 — The agent skill (and when agents should reach for knowledge)

Status: **draft** (one section of the knowledge-service design spec).
Scope: the agent-facing instructions (the skill, the prompt guidelines, the
MCP instructions), how they are delivered to each harness, which tools they
teach, and how their effect is measured.

Evidence tags: **[D]** verified in Decodex code or decisions; **[O]** verified
in agent-native-os or this host; **[I]** inference or recommendation of this
section; **[U]** unverified. Paths are relative to the named repo
(`decodex/…`, `agent-native-os/…`), except `~` paths, which are this host's.

The reference grammar (`agentos://knowledge/<kb>/pages/<path>~sha256:<hex>#anchor`,
`agentos://memory/<base>/threads/<id>/turn-<n>~sha256:<hex>`, the `decodex://`
input alias, short handles) is owned by `04-registration-domain.md` §5. Every
example below uses its emitted form; align before editing either section.

---

#### 1. Recommendations at a glance

| Question | Recommendation | Why |
|---|---|---|
| What is the skill | One skill, `knowledge`, in `agent-native-os/skills/knowledge/SKILL.md` (the single source). It teaches *when* and *how* to use the knowledge service and its tools; it is short (§6) and defers the grammar to `references/refs.md`. | Decodex's guidance lives in `KNOWLEDGE_TOOL_GUIDELINES` (5 lines, every engine) and has no skill **[D]**; `knowledge-library` is the old `kb` CLI skill **[O]**. |
| Two kinds of base | **Library** (`<slug>`): curated docs (plans, decisions, evaluations, docs), Git-sourced, shared. **Memory** (`<slug>-sessions`): past session turns, personal, `class: "memory"`, never authority. | FR-KG7, FR-KG12 **[D]**. |
| When to search | Before grepping or web search when the answer may be a curated doc; orient in an unfamiliar base with discovery/entrypoints; search the project's own library by default; `search_all` when the base is unknown. | `knowledge-library` rule 1 **[O]**; guidelines line 1 **[D]**. |
| When to search memory | Only when the user asks about past sessions, or when history is explicitly relevant. Memory is searched only when asked (`boundaryType: "personal"` or `sourceMode: "session"`). | FR-KG7, FR-KG12 agent surface **[D]**; guidelines line 5 **[D]**. |
| How to cite | Cite `contentRef` for evidence, decisions and provenance (pinned to the page, section or turn); a bare ref for navigation only. A pinned read fails closed (`superseded` names the current address). | FR-KG16, decision `2026-10-01-content-addressed-knowledge` **[D]**. |
| Tool surface | 8 tools the skill teaches: `list`, `search`, `search_all`, `read_ref`, `links_ref`, `backlinks_ref`, `pages_list`, `discovery`. `get`, `discovery_all`, `entrypoints`, `graph`, `hypertext_ref`, `unresolved_links` stay in the MCP but the skill does not teach them. | §4; names without the `knowledge_` prefix for brevity — the canonical tool names are `knowledge_list` etc. **[D]**. |
| Delivery | Single source `skills/knowledge/` → DSH (a bundle plugin registering it at runtime, or a symlink into `~/.dsh/skills`), Codex `~/.codex/skills/`, Claude Code `~/.claude/skills/` (absent on this host), omp/pi if they have skill roots, MCP `instructions` for every MCP client. One `sync-skills` script installs it; a golden test keeps the prompt guideline and the skill's first lines identical. | §5. |
| Evaluation | A query set with gold docs (the Decodex 58-query harness, adapted), plus runaway-search, citation and memory-leak metrics (§7). | `decodex/docs/evaluations/2026-10-02-kb-search-quality.md` **[D]**. |

---

#### 2. What the skill says

##### 2.1 The rules (normative)

1. **Reach for knowledge first when the answer is a curated doc.** A project
   library holds plans, decisions, evaluations and docs. Search it before
   grepping the repo or the web when the question is about "why", "what was
   decided", "what was measured", or a term's meaning.
2. **Orientation before depth.** In an unfamiliar base: `discovery` (concept
   catalog, clusters, entrypoints) or `entrypoints`, then `pages_list`, then
   `search`. When the base is known, `search` directly.
3. **Search with corpus tokens, not prose.** BM25 rewards rare tokens
   (identifiers, product names, file names, exact headings). A no-hit result is
   usually phrasing, not absence: retry with two or three exact tokens
   (`postgres`, not `database`). Paraphrase queries rank poorly (12% gold@1,
   `decodex/docs/evaluations/2026-10-02-kb-search-quality.md`).
4. **Read by reference; follow the graph.** `search` returns hits with paths;
   `read_ref` reads a page or a section by reference and returns its anchors
   and `contentRef`; `links_ref` and `backlinks_ref` walk the hypertext graph.
   Prefer `read_ref` over re-searching for the same page.
5. **Cite `contentRef` for evidence, decisions and provenance.** It pins the
   exact bytes (`~sha256:<hex>`): a later read returns exactly that content or
   fails closed with `superseded` naming the current address. A location ref
   is navigation and means the current content; it is not provenance.
6. **Memory is history, not knowledge.** `<slug>-sessions` is personal session
   memory: provisional, possibly wrong, never authority. Search it only when
   the user asks about past sessions or history is explicitly relevant. Cite
   turns by their `thread:` handle and confirm anything relied on against the
   library or the source.
7. **Know what each document is.** Plans are intent, evaluations are
   evidence, accepted decision records bind within their scope, and the PRD,
   terminology and architecture specification govern. A library page just
   edited in a worktree is current in the checkout, not in the library, until
   it merges (libraries index the default branch at a recorded revision).
8. **Don't**:
   - search memory for ambient questions (it is not searched unless asked);
   - treat a transcript claim as curated knowledge;
   - dump large results — use `limit`, `maxBytes`, one page or section at a
     time;
   - run runaway loops — see 2.2;
   - write into the library from a read path (2.3).
9. **Writing back is an explicit library change.** Moving what a session
   learned into knowledge is a Git change: edit or add the Markdown in the
   repo's `docs/` (plans, decisions, evaluations; frontmatter and layout per
   the library check), commit on a branch, PR. The library picks it up after
   it merges and the indexer rebuilds. The agent surface has no write tool
   (`knowledge_write_page` is refused for Git libraries, FR-KG4).

##### 2.2 Search budget (the runaway guard)

Lessons from `decodex/docs/evaluations/2026-10-20-agent-runaway-searches.md`
**[D]**: 136 recursive filesystem walks rooted at `.decodex`, `~` or `/` in
three weeks; three quarters were looking for state no file holds; the class
was removed by a read action, a shell guard and a default bound. Knowledge
search has the same failure mode (agents repeating queries, or falling back to
`grep -r` for state). The skill states a budget; the service and eval measure
it.

| Rule | Value | Enforced where |
|---|---|---|
| Search calls per turn | at most 6 (`search` + `search_all` combined) | skill; metric in §7 |
| `search_all` calls per turn | at most 2 | skill; metric |
| Results read per turn | at most 10 `read_ref` calls; stop when the answer is found | skill; metric |
| `limit` / `maxBytes` | default `limit` 10 (search), `maxBytes` 16 KiB per read unless a section is needed | tool defaults (§4); skill says use them |
| Stop rule | two consecutive searches with no new relevant hit: stop, answer from what you have, or say what is missing | skill |
| Fallback | never `grep -r` / `find` over `.decodex`, the repo root or `~` to find knowledge or board state; board state is not in a file | repo `AGENTS.md` pitfall **[D]**; shell guard FR-EN6 **[D]** |
| Repeat | never re-run the identical query; refine with a token | skill |

##### 2.3 What agents expect from a knowledge skill

From `~/.agents/knowledge/README.md` and `~/.dsh/skills/knowledge-library/SKILL.md`
**[O]**: search before grepping; `show` to read a hit; cite `kb://<id>` or the
source path; author notes with frontmatter and links; reuse tags; never edit
the index; never index secrets. The new skill keeps the shape (search →
read → cite → author via Git) and drops the CLI mechanics (`kb` is host-local
and not part of the service).

---

#### 3. Tool surface guidance

##### 3.1 Tools the skill teaches

Names are the canonical `knowledge_*` names (FR-KG4 **[D]**); the skill may
show them without the prefix. MCP clients see them as
`mcp__knowledge__knowledge_search` etc. (server name `knowledge` **[I]**).

| Tool | When | Notes |
|---|---|---|
| `knowledge_list` | First contact, or when the project's base name is unknown. | Lists library and memory bases; memory bases are marked `class: memory`, boundary personal. |
| `knowledge_search` | The base is known. | `limit` default 10 (not 20), max 100. Hits carry path, title, score (lower is better), matching lines, `contentRef`. |
| `knowledge_search_all` | The base is unknown or the question spans projects. | Grouped per base; results interleave by per-base rank, so with N bases a rank-r hit surfaces near merged position r×N. Memory only when `boundaryType: "personal"` or `sourceMode: "session"`. Partial failures are named. |
| `knowledge_read_ref` | Read a page, a section (`#anchor`) or a turn; always for citing. | Returns canonical ref, anchors, `contentAddress`, `sectionAddress` (with an anchor), `contentRef`; a pinned ref fails closed. |
| `knowledge_links_ref` | Follow outbound links (resolve targets). | One call per page. |
| `knowledge_backlinks_ref` | Find pages that reference this one; includes `memoryBacklinks` (turns that mention the page, memory). | |
| `knowledge_pages_list` | Browse a directory in a base. | |
| `knowledge_discovery` | Orient in an unfamiliar base: concept catalog, clusters, entrypoints. | Deterministic; `refresh`/`reindex` only when asked. Discovery noise on small corpora is known (`2026-09-30-knowledge-discovery-noise.md`); the skill says discovery orients, it does not answer. |

Not taught by the skill, still offered: `knowledge_get` (manifest stats —
useful when a base looks stale), `knowledge_discovery_all`, `knowledge_entrypoints`
(folded into `discovery`), `knowledge_graph` (typed concept edges),
`knowledge_hypertext_ref` (one-call metadata), `knowledge_unresolved_links`
(authoring aid), `knowledge_write_page` (refuses Git libraries with the Git
path). Rationale: `dsh-doc` `references/tool-design.md` — start with minimal
context, make discovery explicit, say each fact once, prefer bounded outputs.

##### 3.2 Prompt guidelines alongside the tools

The guidelines are a short system-prompt block (about 5 lines, the
`KNOWLEDGE_TOOL_GUIDELINES` shape **[D]**) that every harness receives next to
the tools. They repeat the skill's first rule and point to the skill for the
rest:

```text
Knowledge tools (agentos knowledge service): orient with knowledge_discovery or knowledge_entrypoints before deep reads; search with knowledge_search when you know the base, knowledge_search_all when you do not; read by reference with knowledge_read_ref; follow structure with knowledge_links_ref and knowledge_backlinks_ref. Load the `knowledge` skill for when to use knowledge, the search budget and the citation rules.
Cite what you use by its ref. For evidence, decisions and provenance cite contentRef (the ref pinned with ~sha256:<hex>): it names the exact content, and a later read fails closed if that content has changed.
BM25 retrieval is recall, not authority: plans are intent, evaluations are evidence, accepted decision records bind within their scope, and the PRD, terminology and architecture specification govern.
A search that returns nothing is usually phrasing, not absence: retry with two or three exact tokens from the domain (identifiers, product names, feature nouns).
Session memory (<project>-sessions, class memory) is what was said in past sessions: provisional, possibly wrong, never authority. Search it only when you need history, cite turns by their thread: handle, and confirm anything you rely on against the library or the source.
```

Line 2 changes from Decodex's "decodex://knowledge/… or arboretum://…" to the
pinned-ref rule, because the scheme is owned by §5 of `04-registration-domain.md`
and the prompt must not hard-code a scheme **[I]**. Line 5 is Decodex's line 5
unchanged **[D]**.

##### 3.3 Tool descriptions

The descriptions stay per-tool (Decodex's, adapted: drop `decodex://` and
`arboretum://` from the `ref` property and name `agentos://` with `decodex://`
accepted; drop `maxBytes` Decodex defaults or keep them). `search`'s description
names the default `limit` 10 and the `contentRef` field; `search_all` names the
interleave and the memory gate; `read_ref` names the fail-closed behaviour.
The skill does not repeat the descriptions.

---

#### 4. Delivery mechanisms

##### 4.1 One source, many installs

```text
agent-native-os/skills/knowledge/
  SKILL.md                 # the skill (appendix), frontmatter name: knowledge
  references/refs.md       # the reference grammar, pinned refs, memory handles
  references/tools.md      # tool names, arguments, result fields (optional)
  references/writing-back.md  # the Git path for adding knowledge (optional)
agent-native-os/scripts/sync-skills.sh   # installs the skill into every harness root
agent-native-os/scripts/knowledge-mcp-instructions.md  # the MCP `instructions` text
```

`sync-skills.sh` copies (or symlinks, `--link`) `skills/knowledge/` into each
target root, creating the directory if absent and refusing to overwrite a
non-symlink file without `--force`:

| Harness | Root | Verified on this host |
|---|---|---|
| DSH | `~/.dsh/skills/knowledge/SKILL.md` | `~/.dsh/skills/` exists; `knowledge-library` is a real directory, most others are symlinks to their packs **[O]** |
| DSH project scope | `<repo>/.agents/skills/knowledge/SKILL.md` (project root = nearest `.git` ancestor) | DSH `dsh-skill-filesystem` ranks: project `.dsh/skills` 100, project `.agents/skills` 200, custom, `~/.dsh/skills` 400, `~/.agents/skills` 500 **[D]** |
| DSH bundle | `dsh/plugins/dsh-knowledge-skill/` registers it at runtime (`ctx.skills.register`) | §4.2 |
| Codex | `~/.codex/skills/knowledge/SKILL.md` | `~/.codex/skills/` exists (`.system/`, `agent-xmpp`) **[O]**; Codex's skill format is SKILL.md + frontmatter **[U]** — verify against the installed codex before syncing |
| Claude Code | `~/.claude/skills/knowledge/SKILL.md` | `~/.claude` is absent on this host **[O]**; the directory is created by sync **[U]** |
| omp / pi | skill root under `~/.omp/agent/`, `~/.pi/agent/` | neither has a `skills/` directory on this host **[O]**; whether they read skills at all is **[U]** |
| Any MCP client | server `instructions` (the guidelines, §3.2) | §4.3 |
| Non-skill harnesses | prompt file (e.g. `AGENTS.md` include) or MCP instructions | — |

A skill directory on this host is the model: `~/.dsh/skills/knowledge-library/SKILL.md`
(frontmatter `name` + `description`, 29 lines) and `~/.dsh/skills/scip-indexer/SKILL.md`
(frontmatter, tools table, workflow, limits) **[O]**.

##### 4.2 DSH

Two options; the spec recommends **both, one source**:

- **Bundle plugin** `agent-native-os/dsh/plugins/dsh-knowledge-skill/` (shape:
  `dsh/plugins/dsh-sandbox-isolation-prompt/`, package `@local/dsh-knowledge-skill`,
  `dsh.bundle.patch`, `index.js` exporting `name`, `inject = ['skills']`,
  `apply(ctx)`): reads `SKILL.md` and `references/` from the package
  (`new URL('../skills/knowledge/SKILL.md', import.meta.url)`) and calls
  `ctx.skills.register({ name, description, content, resourceBase })` — the
  runtime skill registration the DSH registry documents (`dsh-skill` README
  "Embedded skills"; `register(skill)` validates `name` against `SKILL_NAME`,
  requires a non-empty `description`, defaults `invocation` to model- and
  user-invocable, provider `runtime` **[D]**). Project entries outrank runtime
  entries, which outrank user entries, in one layer, so a repo-local copy wins.
  Unloading the plugin removes the skill. Optional: `ctx.systemPrompt.section({
  name: 'knowledge-guidelines', order: <after sandbox-isolation 700>, text:
  <guidelines>, interpolate: false })` for the guidelines when the tools are
  offered — same pattern as `dsh-sandbox-isolation-prompt/index.js` **[O]**.
- **Filesystem install**: `~/.dsh/skills/knowledge` as a symlink (the pattern
  the user's other skills use) for every DSH session on the host, and a copy
  under `<repo>/.agents/skills/knowledge` for sessions in a repo.

MCP server in DSH: a profile row `@deepseek-ai/dsh-mcp-client` with
`serverName: knowledge`, `transport: streamable-http`, `url: <service>/mcp`,
`toolLoading: on-demand` (the `scip` row in `~/.dsh/profiles/web/cordis.patch.yml`
is the local precedent **[O]**). Server `instructions` join the logged system
prompt as literal text, capped at `maxInstructionBytes` 32,768 (default) **[D]**
— the guidelines are about 1 KiB. Tools appear as `mcp__knowledge__knowledge_search`
etc.

##### 4.3 MCP instructions

The service's `initialize` result carries `instructions` = the guidelines
(§3.2), and every tool carries its description (§3.3). A client that does not
read skills still receives the when/how rules. This is the seam Decodex uses
for codex and claude (`src/ux/uxMcpTools.ts:24`) **[D]**.

##### 4.4 Other harnesses

- **Codex / Claude Code / omp / pi**: a skill directory under each root (§4.1),
  plus the MCP server when the harness speaks MCP. The skill text is
  harness-neutral: it names the service and the tools, not a harness.
- **Anything else**: the guidelines text as a prompt include, or the MCP
  instructions alone.

##### 4.5 Keeping them in sync

- A golden test (`scripts/check-skill-text.mjs` or an OCaml test in the
  service repo **[I]**) asserts: `SKILL.md` frontmatter is valid (name kebab,
  description non-empty); `references/refs.md` uses the emitted scheme from
  `04-registration-domain.md`; the guidelines in
  `knowledge-mcp-instructions.md` are a substring of the MCP server's
  `instructions` and of the bundle's prompt section; the skill mentions every
  tool it teaches and no tool it does not.
- `sync-skills.sh --check` reports drift between the source and each installed
  copy (hash compare), and the DSH bundle's test reads the same source.
- The skill's frontmatter `description` is what the DSH catalog shows (capped
  at `catalogDescriptionMaxLength` 500 by default) **[D]**; keep it under 400
  characters.

---

#### 5. Evaluation

##### 5.1 What to measure

| Metric | Definition | Target | Source of method |
|---|---|---|---|
| Search quality (recall layer) | gold@1/3/10, MRR per category over a fixed query set | identifier gold@10 100%, paraphrase gold@3 ≥ 70% | `decodex/docs/evaluations/2026-10-02-kb-search-quality.md` **[D]** |
| Skill effect (when/how) | the same query set run by an agent **with** and **without** the skill, as the final answer's cited docs: correct-doc rate, gold doc cited, and the number of tool calls before the right doc | with-skill ≥ baseline + 10 pts correct-doc, and ≤ baseline calls | the `ocaml-engineering-skill-pack` A/B shape (`eval/run_headless.sh`, baseline vs skill runs) **[O]** |
| Citation rate | share of answers that cite a `contentRef` (pinned) for each evidence/decision claim; share of citations that resolve (pinned read succeeds) | ≥ 80% pinned; 0 unresolved pins | FR-KG16 **[D]** |
| Pinned citation honesty | answers that cite a `~sha256:` that fails closed (superseded) when re-read at the cited revision | 0 | FR-KG16 |
| Runaway searches | knowledge tool calls per turn (search, search_all, read_ref); turns above budget (§2.2); consecutive no-new-hit searches; `grep -r`/`find` rooted at `.decodex`, `~`, `/` in the same sessions | p95 ≤ 6 calls; 0 over budget; 0 risky walks | `2026-10-20-agent-runaway-searches.md` (transcript scan `scan.py`) **[D]** |
| Memory leaks | share of ambient-question runs that call `search_all` with `boundaryType: personal` or `sourceMode: session`, or read a `-sessions` base; share of memory hits cited as knowledge | 0 for ambient questions | FR-KG7 **[D]** |
| Memory precision | for the memory queries (when asked), top-1 turn on-topic | 5/5 on the qualitative set | `2026-10-02-kb-search-quality.md` **[D]** |
| Skill load | sessions that load the `knowledge` skill before the first knowledge tool call; prompt tokens added by the catalog entry + guidelines | loaded when the task needs knowledge; guidelines ≤ 1.5 KiB | `dsh-doc` `references/tool-design.md` ("measure the change") **[D]** |

##### 5.2 The query set

Start from Decodex's 58 queries (`docs/evaluations/2026-10-02-kb-search-quality/queries.json`:
20 identifier, 17 paraphrase, 4 terminology, 4 fact, 6 cross-base, 5 memory,
2 noise probes) with gold fixed by `git grep` at the indexed revision, and
add a handful per project library (agent-native-os `docs/`, home-nix) so the
set is not one corpus. Keep the harness (`run.mjs` / `score.mjs`) and commit
results under `docs/evaluations/` like Decodex does. A query's gold is a page
path; the scorer maps the agent's cited `contentRef` path to the gold path.

##### 5.3 How to run

- **Recall layer**: call the tools directly (no model) as the Decodex harness
  does (`decodex-ctl call knowledgeTool` there; here a CLI or the MCP server's
  `tools/call`).
- **Skill effect**: headless DSH sessions (`dsh --profile <p> --permission-mode
  workspace-write --approval-policy never "<task>"`) with the skill installed
  and with it removed, 3 runs each, per the `ocaml-engineering-skill-pack`
  harness **[O]**. Tasks are the queries phrased as user questions.
- **Runaway and leak metrics**: scan the session transcripts (DSH session
  logs; the `2026-10-20` `scan.py` for shell walks) for the tool-call
  patterns above.

##### 5.4 When to re-run

After any change to the skill text, the guidelines, the tool descriptions or
the BM25 query normalisation; the Decodex evaluation's regression target is
"re-run this harness after any change" **[D]**.

---

#### 6. Appendix — SKILL.md draft

```markdown
---
name: knowledge
description: "Project knowledge and session memory of the agentos knowledge service: curated docs (plans, decisions, evaluations, docs) and personal session turns. Use when a task needs prior research, a decision, a measured result, a term's meaning, or when the user asks what was said in past sessions."
---

# Knowledge

The agentos knowledge service holds two kinds of base:

- **Library** (`<project>`): curated docs of a Git repository — plans,
  decisions, evaluations, docs. Shared, authoritative within its scope.
- **Memory** (`<project>-sessions`): what was said in past sessions of the
  project. Personal, provisional, never authority.

References: `agentos://knowledge/<kb>/pages/<path>[~sha256:<hex>][#anchor]`,
`agentos://memory/<base>/threads/<id>/turn-<n>[~sha256:<hex>]`, short handles
`<kb>:<path>[#anchor]` and `thread:<id>[#turn-<n>]`. `decodex://` is accepted
on input. See references/refs.md.

## When to use it

- Search the project's library before grepping the repo or the web when the
  answer may be a curated doc: why, what was decided, what was measured, what
  a term means.
- Search memory only when the user asks about past sessions, or history is
  explicitly relevant. Never for ambient questions.
- To add or change knowledge: it is a Git change in the repo's `docs/`
  (edit, commit, PR); the library picks it up after merge. There is no write
  tool for Git libraries.

## Workflow

1. `knowledge_list` — find the base (library or memory). Unknown project?
   `knowledge_search_all` searches every base; memory only when asked
   (`boundaryType: "personal"` or `sourceMode: "session"`).
2. Unfamiliar base: `knowledge_discovery` (concepts, clusters, entrypoints)
   or `knowledge_pages_list`, then `knowledge_search`.
3. `knowledge_search` with two or three exact corpus tokens (identifiers,
   product names, file names, headings) — not prose. No hits is usually
   phrasing: retry with different tokens.
4. `knowledge_read_ref` the hit (add `#anchor` for a section). Follow
   structure with `knowledge_links_ref` and `knowledge_backlinks_ref`.
5. Cite. For evidence, decisions and provenance cite the result's
   `contentRef` (pinned to the exact bytes); a bare ref is navigation only.

## What the documents are

Plans are intent, evaluations are evidence, accepted decision records bind
within their scope; the PRD, terminology and architecture specification
govern. A library indexes the default branch: a page you just edited in a
worktree is current in the checkout, not in the library, until it merges.

## Budget (stop rules)

- At most 6 searches and 10 reads per turn; `search_all` at most 2.
- Default `limit` 10, `maxBytes` 16 KiB per read unless a section is needed.
- Two consecutive searches with no new relevant hit: stop and answer, or say
  what is missing.
- Never re-run the identical query; refine it.
- Never `grep -r` or `find` over `.decodex`, the repo root or `~` to find
  knowledge or board state — board state is not in a file.
```

`references/refs.md` (to write with the grammar section): the ref forms, the
pin (`~sha256:<hex>` before `#`), `contentAddress` / `sectionAddress` /
`contentRef` result fields, the fail-closed outcomes (`superseded` names the
current address; `unavailable`), and memory handles. `references/writing-back.md`
(optional): the library check, frontmatter per kind, `[[links]]` and `docs/`
citations, the PR path.

---

#### 7. Open questions

1. **Tool names**: the spec's service exposes `knowledge_*` names (FR-KG4).
   Does the agent-native-os MCP server keep them, or rename to `kb_*`? The
   skill examples must match. (Section 05 owns the API.)
2. **Scheme in the prompt**: §3.2 removes the scheme from the guideline line;
   should the guideline instead name `agentos://` explicitly? Decodex names
   `decodex://` there. Depends on `04-registration-domain.md` §5.2 being final.
3. **Memory default**: FR-KG12 says memory is on by default for the desktop
   user; should an agent session default to searching memory when the user
   mentions a previous session, or only on explicit request? The skill says
   "only when the user asks or it is explicitly relevant" — the eval's leak
   metric assumes the latter.
4. **Codex/omp/pi skill roots**: unverified on this host. Does codex read
   `~/.codex/skills` with SKILL.md frontmatter, and do omp/pi read a skills
   directory at all? If not, the guidelines travel only via MCP instructions.
5. **Bundle vs filesystem install**: recommend the bundle plugin for DSH
   profiles (one source, no symlink maintenance) and the symlink for
   non-profile DSH launches; is a bundle acceptable when the knowledge service
   may not be running (tools absent, skill still listed)? The skill should
   say "if the knowledge tools are not available, the service is not
   connected" or be gated by tool presence.
6. **Skill name**: `knowledge` collides with the existing `knowledge-library`
   skill (the `kb` CLI). Retire `knowledge-library` in favour of `knowledge`,
   or keep both with the new one superseding the old? (Open question for the
   user.)
7. **Guidelines placement in DSH**: `ctx.systemPrompt.section` is static and
   cache-safe; should it be conditional on the knowledge MCP row being
   mounted? The sandbox-isolation-prompt precedent is unconditional.
8. **Eval ownership**: who runs the skill-effect A/B (needs a model key and
   headless DSH)? The harness exists in `ocaml-engineering-skill-pack/eval`.

---

### 07 — Deep DSH integration

Status: draft. Evidence is the installed DSH `@deepseek-ai/dsh@0.3.0-rc.5`
(`$DSH_INSTALL_DIR` = `~/.local/share/deepseek-harness/runtime/lib/node_modules/@deepseek-ai/dsh`,
packages under its `node_modules/@deepseek-ai/`), its `dsh-doc` references, the
agent-native-os repo (`dsh/plugins/*`, `dsh/cell-profile`, `spec/cell.md`,
`README.md`), and Decodex's knowledge integration (`src/ux/uxMcpTools.ts`,
`src/main/knowledge/knowledgeTools.ts`, `src/renderer/knowledgeAccess.ts`,
`src/renderer/plugins/knowledgeExplorerPlugin.ts`,
`src/main/runtime/dshTranscript.ts`, `src/main/knowledge/knowledgeMemorySource.ts`).
Items marked *(inference)* are design judgements, not verified behaviour;
items marked **unverified** were not confirmed in source.

#### 0. Summary of recommendations

| # | Integration | Mechanism | Phase |
|---|---|---|---|
| 1 | Tools | One host plugin bundle `@local/dsh-knowledge` that registers **native tools** via `ctx.tools.register(defineTool(...))` calling the service HTTP API; each tool gets its own `guidance` prompt section, so restricting the tool removes the text too | 1 |
| 2 | Prompt / skill | `guidance` on the tools plus `ctx.systemPrompt.section({name:'knowledge', order:<runtime>})` for the "the service exists / how to cite" paragraph; skill `knowledge-library` shipped in the bundle via `ctx.skills.register()` (runtime provider) rather than copied to `~/.dsh/skills` | 1 |
| 3 | Session ingestion | Service reads `$DSH_HOME/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd` directly (offline, backfill, version-gated) + a tiny plugin push on `turn/end`/`session/event` as the low-latency path; the push is a cache nudge, the file is the source of truth | 1 |
| 4 | Retrieval hooks | Later, opt-in per profile: pre-step search injection (bounded, budgeted), compaction rescue, subagent parent-context. Not phase 1 | 2 |
| 5 | UI | Not worth building now; Decodex explorer is prior art; DSH Web slots can host a panel later | 3 |
| 6 | Config / install | Bundle with `package.json` (`dsh.bundle.patch`), `cordis.patch.yml`, `locale/*.json`, `icon.svg`, `docs/DETAIL.md`; install via `plugin_manager install_bundle` (or `dsh plugin --profile <p> add <dir>`); cell profiles add it to `dsh.profile.bundles` by default, memory off | 1 |
| 7 | Token / identity | DSH session id = identity; plugin reads the per-profile/agent token from env or credential record set by the launcher/cell runtime; memory capability is a separate scoped token, off by default | 1 |

#### 1. Tools

##### 1.1 Option (a): configuration-only MCP bundle — `@deepseek-ai/dsh-mcp-client`

Verified from `dsh-mcp-client/README.md`:

- A config-only bundle's `cordis.patch.yml` inserts one row
  `name: '@deepseek-ai/dsh-mcp-client'` with `serverName`, `transport:
  streamable-http`, `url`, `headers` (with `!!js` for secrets), and
  `failOnStartupError: true` (template `dsh-doc/templates/mcp/`).
- Tools appear as `mcp__<serverName>__<rawName>`, stable across restarts.
- Server `instructions` (the MCP `initialize` result) join the logged system
  prompt as literal text; changed/withdrawn instructions append a notice.
- `toolLoading: on-demand` adds `mcp__<serverName>__load_tools` plus a prompt
  catalog section listing each tool's name and a 160-char summary
  (`catalogDescriptionMaxLength`); a loaded tool joins only the calling agent.
- Failure semantics: initial connection failure with `failOnStartupError:
  false` still starts the harness, no tools appear, error logged. During an
  outage the last known tools stay listed and calls fail (`MCP_SERVER_UNAVAILABLE`
  / `MCP_CONNECTION_CLOSED`); reconnect doubles 500 ms→30 s, 10 attempts.
  With `failOnStartupError: true` activation is rejected (boot policy may still
  let an optional MCP entry fail without aborting — see `app-boot`).
- `expandTemplates: true` resolves `${credential:REF}` in `url`/`headers` from
  `ctx.credentials` (the local provider also reads the Host's inherited env)
  and redacts resolved values from diagnostics and failed results.
- **Known limitation**: `toolLoading: on-demand` is *outside* tool restrictions
  — loaded tools live in the calling agent's scope and `tools.restrict()` masks
  do not filter them; deny by name with `tools.guard()`. Also "any agent that
  sees the loader can load every listed tool".

Limits for knowledge specifically:

- **Token per agent is not possible with one row.** The MCP connection is one
  server per scope; `headers` are static for the process. A per-agent memory
  token cannot ride in a header. Options: one server row per capability
  (shared read server + a memory server mounted only in the agents/presets
  that may use memory, via `McpClientHost` in a plugin — `new McpClientHost(ctx)`
  mounts instances "below the managing plugin's fiber"; "Independent Agent
  scopes may reuse the same namespace because their tools and transports are
  isolated"), or use a server-side capability check keyed on a token that
  encodes the profile. The first is feasible but means a plugin anyway.
- **Guidance placement**: server instructions are the natural home for
  KNOWLEDGE_TOOL_GUIDELINES; DSH does deliver them (unlike zcode in Decodex's
  measurement, `uxMcpTools.ts`), and they are withdrawn/replaced correctly.
- **Fail-closed**: `failOnStartupError: true` makes the bundle row fail
  activation; the rest of the profile still boots. Tools do not exist; a
  turn that would have needed knowledge proceeds without it and the model
  sees no tool — not a hard error. If knowledge is mandatory for a cell,
  the plugin (option b) can refuse to activate or register a guard.
- **Tool naming**: `mcp__knowledge__search` is uglier for the model and for
  skills written against `knowledge_search`.

##### 1.2 Option (b): host plugin registering native tools

Verified from `dsh-tools/README.md` and `dsh-tools/src`:

- `defineTool({ name, description, parameters, output: { schema, render },
  execute(args, exec) })`; register with `ctx.tools.register(...)` inside
  `apply`, which returns the disposer. The tool schema DSL supports `string`,
  `number`, `integer`, `boolean`, `null`, `array`, `object`, `json`, `oneOf`.
- A definition's `guidance` is a system-prompt section registered in the same
  effect and rendered **only while the viewing scope resolves the tool**;
  `tools.restrict()` removes both the schema and the guidance. Tools sharing a
  `section` name share one section listing the resolved tool names.
- Per-agent visibility: `ctx.tools.restrict(filter)` on an agent's context
  (`agent.ctx`, obtained in an `agent/created` listener) with `allow`/`deny`
  masks; `deny` accepts names nothing offers yet. A `ctx.tools.guard(guard)`
  is a synchronous monotonic deny after `tools/pre-execute` — the right place
  to deny a memory tool by name for an agent without the memory capability.
  A provider whose tool depends on agent state registers it in an
  `AgentToolRegistry` (`@deepseek-ai/dsh-tools/pipeline`) and calls
  `set(agent, names)` when the state changes (shipped Web, Plan, Office, Team
  tools do this).
- `tools/result` observes the final outcome; `tools/post-execute` can replace
  content or attach context. `exec.agent` and `exec.signal` are available in
  `execute`, so the plugin can read the **calling agent's session id** and
  per-agent state, and honour cancellation. This is the key capability the MCP
  bridge lacks: `headers` are process-wide, but a native tool can select the
  token/scope per call from `exec.agent`.
- Native root vs PTC: `ctx.tools` routes to the selected root; under a PTC
  root the model calls `run_code` and tools are bound in the program. Same
  registration API.
- Tool execution is ordinary HTTP `fetch` inside the Host process; no extra
  process. Failure is a thrown `HarnessError`-like error → model sees
  `Error: <message>`, turn continues.

Pros: per-agent capability (memory token / memory tools only for opted-in
agents), exact tool names (`knowledge_search`), session id and title in the
call for memory writes, fail-closed control, guidance lifecycle tied to the
tool, cancellation, and one place to enforce the Decodex `knowledge:read` /
`knowledge:memory` split (`src/renderer/knowledgeAccess.ts`).

Cons: the plugin is a bundle with code that must be maintained against DSH
versions (`engines.dsh: ^0.3.0-rc.5`); every schema change is a bundle
release; the HTTP contract (JSON shapes, errors) is ours to keep stable.

##### 1.3 Option (c): both

Two surfaces of the same service, two auth models, two places to keep the
tool schema in sync. Only justified if the service's MCP endpoint is a public
contract for other engines (Claude Code, Codex, zcode — Decodex's MCP tools
already exist for those, `uxMcpTools.ts`). For DSH specifically, the native
plugin gives strictly more.

##### 1.4 Recommendation

**Build (b) — the host plugin — as the DSH integration.** Ship the service's
MCP endpoint too (for non-DSH engines and as an escape hatch: a profile that
does not install the plugin can still connect a config-only MCP row), but do
not make DSH depend on it. Rationale: the requirements that matter for
knowledge memory — per-agent memory capability, session identity, fail-closed
behaviour, tool names matching the skill and Decodex guidelines — are only
expressible with native tools. The MCP bundle remains a five-line fallback.

*(inference)* Tool surface for the plugin, mirroring Decodex
`KNOWLEDGE_TOOLS` (names kept identical so the skill and guidelines carry
over; `knowledge_*` prefix, no `mcp__` namespace): `knowledge_search`,
`knowledge_search_all`, `knowledge_read_ref`, `knowledge_hypertext_ref`,
`knowledge_backlinks_ref`, `knowledge_links_ref`, `knowledge_list`,
`knowledge_entrypoints`, `knowledge_graph`, `knowledge_discovery` (subset
agreed with the search-API section). Memory search is a distinct tool or a
distinct argument gated by capability, as in Decodex (`boundaryType`,
`sourceMode`, `thread:` refs). Each tool's `guidance` carries one line of
`KNOWLEDGE_TOOL_GUIDELINES` rather than one tool carrying all five (DSH
discourages new tool guidance but accepts it; tool-design.md says "say each
fact once").

#### 2. Prompt context and the skill

- **System prompt section**: `ctx.systemPrompt.section({ name, order, text,
  interpolate, retirement })` (`dsh-system-prompt/src/index.ts` `PromptSection`;
  `text` may be a function of `AssembleContext`). Sections are trimmed,
  sorted by `order` then name; same name nearest scope wins. Use
  `interpolate: false` for literal braces. Existing repo example:
  `dsh/plugins/dsh-sandbox-isolation-prompt/index.js` (order 700).
  The knowledge paragraph (service name, URL is an implementation detail,
  citation format, "search memory only when you need history") belongs in
  `guidance` on the search tool, not a separate always-on section, because
  DSH removes guidance with the tool (practices.md, system-prompt README).
  A small separate section is only for facts not tied to a tool: the
  service's name and the citation URI scheme.
- **Dynamic facts**: `ctx.systemPrompt.context({ name, order, text,
  required })` (`PromptContext`) materializes as a durable user-role snapshot,
  re-read before admission — good for "knowledge service reachable / index
  revision" if the agent should know whether memory is available. Empty text
  contributes nothing.
- **Server instructions via MCP**: only if option (a) is used.
- **The skill**: `knowledge-library` as a skill bundle
  `<name>/SKILL.md` with YAML frontmatter `name`, `description`,
  optional `whenToUse`, `disable-model-invocation`, `user-invocable`
  (`dsh-skill-filesystem/README.md`). Delivery options:
  1. `~/.dsh/skills` (user-dsh rank 400) — the current host setup; what the
     agent-native-os README notes as "Skills copied into `dsh-home/skills/`"
     for cells (spec/cell.md §6).
  2. **In the bundle**: `ctx.skills.register(...)` (embedded runtime skill,
     `runtime` provider, first-wins within a layer) or
     `ctx.skills.registerProvider(...)` (a provider with `list()`/`get()`).
     The skill then lives and dies with the plugin, appears in the session
     catalog with source "runtime", and is scoped to the preset layer the
     plugin is mounted in.
  3. `bundledSkillDir` at rank 600 via `dsh-skill-filesystem` config.
  Recommendation: **2** for DSH (plugin owns the skill; uninstalling the
  plugin removes the skill and tools together), while keeping the
  filesystem copy for non-DSH agents. The catalog line comes from
  `description` (capped by `dsh-tool-skill` `catalogDescriptionMaxLength`);
  the full body loads on demand via the `skill` tool. Note `dsh-tool-skill`
  has `excludedSkills` config, so a profile can hide the skill without
  removing the plugin (not recommended: skill without tools is useless).

#### 3. Session ingestion

##### 3.1 The DSH log (verified on this host)

`~/.dsh/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd`
(zstd-compressed JSONL; `session.lock` sibling). First line:

```json
{"type":"session","version":4,"id":"…","createdAt":1798502981764,
 "cwd":"<home>/…","parentSession":"session-…","isSeeded":false,
 "origin":"subagent","delegationDepth":1,"agentPreset":"ultracode"}
```

`SessionHeader` fields (`dsh-session/src/types.ts`): `version` (4 =
`SESSION_FORMAT_VERSION`), `id`, `createdAt`, `cwd?`, `parentSession?`,
`isSeeded`, `origin?: 'subagent' | 'side' | 'rewind'`, `delegationDepth?`,
`agentPreset?`. `origin` absence = ordinary session. The cwd slug directory is
not a reliable source of `cwd`; read the header.

Event lines carry `type`, `seq`, `time`, `data`. Observed in a real session:
`model/selection`, `sandbox/mode`, `approval/policy`, `permission/preset`,
`agent/inbox/spliced`, `turn/start`, `step/start`, `assistant/message`,
`step/end`, `tool/call`, `tool/result`, `turn/end`, `job/registered`,
`job/settled`, `subagent/descriptor`, `request/header`, `request/context`,
`system/message`. Known event types are listed in
`dsh-session/src/known-event-types.ts` (`turn/end`, `session/title`,
`session/title-llm-request`, …). `turn/end` data: `{ turn, reason:
TurnEndReason }`. `assistant/message` data: `{ turn, step, message: {
role: 'assistant', content: [...], source: { kind: 'model', provider,
model, replayState } } }`; content blocks include `text`, `reasoning`,
`tool-call`. `user/message` data: `{ content, source: { kind, form?, … },
role: 'user', id }` with `surfaceOp` (e.g. `append`). Compaction writes a
`user/message` replacement with `surfaceOp: { op: 'replace', startSeq, endSeq }`
and source marker `{ kind: 'compact-checkpoint' }`
(`dsh-compaction/src/checkpoint.ts`), and the shadowed events stay in the log.

`user/message` sources observed: `user` (human), `agent-message` (`form:
relay`, parent→child), `agent-instructions` (`form: instructions`),
`runtime-context` (`form: snapshot`), `skill-catalog` (`form: catalog`),
`time-context` (`form: snapshot`). `MessageSourceMap` in `dsh-llm/src/message.ts`
is merge-extensible; consumers fall through unknown kinds.

##### 3.2 Adapter rules for the parser section

*(design, from the above)* — turn = `turn/start`…`turn/end` bracket, or
`user/message` (source kind `user`) … the last `assistant/message` before the
next human `user/message`. Request text = human `user/message` text blocks
only; skip `runtime-context`, `agent-instructions`, `skill-catalog`,
`time-context` reminders (they are harness boilerplate, not what was said).
Response = `assistant/message` `text` blocks; skip `reasoning` and
`tool-call` blocks and `tool/result`. Model/provider = `assistant/message`
`message.source.{provider,model}` (or the `model/selection` event when a turn
has no assistant message). `cwd` = header `cwd`. Origin: `subagent`/`side`/
`rewind` from header `origin`; interactive vs automated: header `origin`
absent is interactive; automated threads are those created by wake/cron/
subagent tools — in agent-native-os that is `dsh-xmpp-wake` (`createTask:
true`) and `spawn_configured_agent`; there is no DSH header field for "this
turn was automated", so either the plugin that creates the session records
it (see 3.3) or the service infers it from the first user message source
(`agent-message` with `form: relay` → automated/fleet; `user` → human).
Title from `session/title` (last wins; a title may be LLM-generated —
`session/title-llm-request` precedes it). Session `id` is the memory thread
id; `parentSession` links subagents to parents (memory backlinks).
Decodex's mirror already does the same reduction (`parseDshMemory`,
`knowledgeMemorySource.ts`: `meta`/`user`/`assistant`/`think`/`tool`/`title`
records, chunks of one message concatenated by id, `MEMORY_LIMITS`
request 6 KB / response 10 KB / 400 turns) and reads the **mirror**, not
DSH's zstd log (`dshTranscript.ts`: "dsh persists its sessions in an
internal format … Decodex therefore owns one append-only JSONL file per dsh
thread").

##### 3.3 Push from a plugin vs read the files

**Read the files** (service-side, preferred): no plugin needed, backfill of
all history, works for sessions from any profile under a registered
`$DSH_HOME`, independent of DSH uptime. Incremental: watch `mtime`/size per
file (Decodex `knowledgeMemorySync.ts` does exactly this: parse only files
whose `(mtime, size)` changed, checkpoint after batches, resumable and
idempotent). A zstd JSONL file is append-framed, but a torn tail line must be
skipped (Decodex: "a torn tail line (crash mid-append) is skipped, not
fatal"). Format risk: v4 is internal and DSH migrates it (v0→v4 migration
packages exist, `SESSION_FORMAT_VERSION = 4`); the parser must gate on
`header.version` and log unknown types rather than fail. The service should
also accept a documented "log may be rewritten by a migration" rescan.

**Push from a plugin**: listen on `session/event` (`dsh-session/src/index.ts`:
`'session/event'(session, event)` scoped, durable event feed) or per-agent
`agent/turn-stopping` / `turn/end` events and POST the turn to the service
immediately. Pros: low latency (memory available to the very next session),
the plugin knows the origin (it created the session or sees the
`agent/inbox/spliced` source), and can attach the per-agent token so the
service can enforce "this agent writes only its own memory". Cons: misses
sessions of profiles without the plugin, duplicates the parser, a second
write path to reconcile. `practices.md`: "Do not append session events with a
new type" — the plugin does not need to write to the log; it only reads
events.

**Recommendation**: files are the source of truth and the backfill path; the
plugin (phase 1, same bundle) pushes only a *notification*: `session/event` on
`turn/end` → POST `/v1/memory/sessions/<id>/touch` (or the turn JSON) to the
service, which then reads the file. One parser, fast index, fail-open (service
down → file scan catches up). *(inference)*

#### 4. Retrieval inside the harness

Mechanisms verified to exist:

- `agent/pre-step` waterfall: `(payload: { agent, messages, turn, step,
  signal, modelSelection }, next) => Promise<PreStepDecision>`; the decision
  is `{ kind: 'reject' }` or `{ kind: 'enter', messages, startsRequestSeries? }`.
  A listener that does not own the decision returns `next()`; a rewriting
  listener spreads the decision. `messages` is the claimed batch (the new
  user message, injected context, steering), not the whole history.
- `agent.inject(message: UserMessage)` queues model-facing context for the
  next pre-step without waking the driver; it is logged as
  `agent/inbox/spliced` at call time and enters the next admitted step
  (practices.md). `UserMessage` needs `id`, `content`, `source` (a merge-
  extensible `kind`; UI shows unknown kinds with the bare kind). Context forms
  include `snapshot` (sections), `notice` (one-line summary, 120 chars),
  `relay`, `recall` ("material lifted out of another session's log").
- `agent/turn-stopping` runs before an otherwise completed turn closes and
  can steer to keep it open. `tools/result` observes tool outcomes.
- `sessionProjections`: a pure synchronous `apply(state, event)` fold with
  `stateVersion`, `wire.view` for clients; read with `stateOf()`. Right place
  for per-session state (e.g. "which knowledge hits were already injected",
  "compaction count"), not for searching.
- `ctx.goals.get(agent)` returns the current goal view (objective, phase,
  rounds) — available for a goal-context injection.
- `dsh-experimental-session-search` (opt-in, off in Web/Desktop, hidden from
  default lists) registers five read-only tools `session_search`,
  `session_event_search`, `session_trace`, `session_event_trace`,
  `session_event_read`; authorization: cross-session access only when the
  target session's `cwd` **exactly** matches the caller's; the `chat` preset
  excludes these tools. This is raw-log search across same-cwd sessions, not
  knowledge.

Recommendations, with risk:

| Hook | Value | Risk | Phase |
|---|---|---|---|
| **Pre-step search injection** — in `agent/pre-step`, when the batch contains a human `user/message` (source kind `user`), search the project library (not memory) with the message text, inject top-k (k≤3, ≤~600 tokens total) as a `UserMessage` with a `snapshot`/`recall` source through `agent.inject` or by rewriting the decision's `messages` | High for "did we already decide X" | Context bloat, noise, a search per step on every message; if the search is slow it delays every step (must be bounded by `signal` + a timeout, and fail-open); a repeated query each step re-injects. Mitigations: only on human `user` messages, cache by message id, a per-turn budget, skip when the agent already called `knowledge_search` this turn (read `tool/call` from the session), project-scoped only. Decodex's runaway-search evaluation (docs/evaluations/2026-10-20-agent-runaway-searches.md) shows agents make useless broad searches when they lack a read tool; giving a good read tool is the first fix, automatic injection is a second | 2, opt-in per profile (`config.preStepSearch: { enabled: false, topK: 3, maxBytes: 2400 }`) |
| **Compaction rescue** — on `compaction/end` (session event, observed via `session/event`) or in the next `agent/pre-step` after a `user/message` with source `compact-checkpoint` / `surfaceOp.op === 'replace'`, re-inject the session's cited refs/decisions (from a projection of `knowledge_read_ref` tool results and `contentRef`s) as a small `recall` context | Preserves decisions across compaction; DSH already rebuilds the system head after compaction, so sections persist, but tool results are summarized away | Small; only re-injects what the session itself cited, so no new noise. Needs a projection keyed by the `compact-checkpoint` event | 2 |
| **Subagent parent context** — on `agent/created` for a child with `parentSession`, fetch the parent's last cited knowledge refs (or last `turn/end` decisions) and `inject()` a short `recall` context | High for fleets (lead → workers); agent-native-os cells are exactly this | Parent's context may be large; bound to refs/titles, not text. `agent/created` listeners must not await `whenIdle()` | 2 |
| **Goal context** — when `ctx.goals.get(agent)` is present and its objective differs from the injected one, inject the goal's objective + linked knowledge refs | Low; goals are already in the session | Duplicate of existing goal text; skip | 3 / drop |
| **Session search bridge** — replace/augment `session_search` with knowledge memory search | Low: two tools searching overlapping corpora confuse the model; `dsh-tool-session-query` already covers same-cwd raw history | Do not replace; let the knowledge skill tell the agent "for what was said, use knowledge memory; for raw events, `session_search`". Only if `dsh-experimental-session-search` is enabled | 3 |
| **`agent/request` listeners** | — | Deprecated (`dsh-agent/README.md`: "Do not add new listeners") | never |

Phase 1: none of the hooks. Phase 1 = tools + guidance + skill + ingestion.
Phase 2 = pre-step injection (opt-in, off by default) and compaction rescue.
Phase 3 = subagent context, session-search guidance.

#### 5. UI

Decodex's explorer (`knowledgeExplorerPlugin.ts`) is the prior art: two
widgets (main `explorer`, side `compact`) sharing one model and one view set:
address bar (refs or search), scope rail (libraries / all / session memory
behind a switch), lens tabs Search/Read/Links, body, inspector with
`contentAddress`, `contentRef`, `sectionAddress`, authority, generation,
revision, modifiedAt, relations, sourcePath; an "Agent view" toggle ("As an
agent sees it: the exact tool calls and results"); read-only, memory off by
default (FR-KG7), permission-gated (`knowledge:read`, `knowledge:memory`,
`knowledgeAccess.ts`). DSH's Web client has the same shape of extension:
a Client bundle (`dsh.client` in `package.json`, `./client` export) that
registers React components into slots via `ctx.slots.inject(ownerKey, () =>
ctx.slots.register(...))`, reads session-derived values through Host
`wire.view` projections, styles with `--dsw-alias-*` tokens, locale through
`ctx.locale`, and adds Chat rows through `ctx.uiConversation.events.register()`
+ the `conversation.chat.node` slot (practices.md, ui-plugin.md). A
"Knowledge" side panel (search + read + "agent view" that replays the tool
calls/results from the session log) is feasible later; it is **not worth
building in phase 1**: the agent's tool results already render in the chat
(tool cards), and the knowledge service is a web service whose own UI can
exist outside DSH. Phase 3. Do not build an iframe; do not import Harness
Client packages.

#### 6. Configuration and installation

Bundle layout (host-plugin.md + `templates/`):

```
dsh/plugins/dsh-knowledge/
  package.json        name @local/dsh-knowledge, type module, exports {".", "./locale/*.json", "./icon"},
                      files [...], engines.dsh ^0.3.0-rc.5, dsh.bundle.patch ./cordis.patch.yml,
                      optional peerDependencies on @deepseek-ai/dsh-tools / dsh-system-prompt
  cordis.patch.yml    - insert: [{ id: knowledge, name: '@local/dsh-knowledge', config: {...} }]
  index.js            export const inject = ['tools','systemPrompt'] (skills optional via ctx.inject),
                      export const Config = {...}, export function apply(ctx, config) {...}
  locale/en.json      meta.title, meta.description, meta.detail
  docs/DETAIL.md      detail page (functionality, usage, limitations), <= 1 MiB
  icon.svg            <= 256 KiB, original artwork
  skills/knowledge-library/SKILL.md   (if shipped in bundle; registered with ctx.skills.register)
  test/               node --test (as dsh-sandbox-agentos/test)
```

Patch config keys *(proposal, consistent with other agent-native-os bundles
such as `dsh-sandbox-agentos` reading env + file fallbacks)*:

```yaml
- id: knowledge
  name: '@local/dsh-knowledge'
  config:
    serviceUrl: http://127.0.0.1:<port>          # or env DSH_KNOWLEDGE_URL
    tokenEnv: DSH_KNOWLEDGE_TOKEN                 # or credential record via ctx.credentials
    projectId: <cell or repo id>                  # maps cwd -> project; default: from registration file
    projectRegistry: ~/.config/agent-native-os/knowledge-projects.json  # cwd prefix -> project id
    memory:
      enabled: false                              # profile-wide default off
      tokenEnv: DSH_KNOWLEDGE_MEMORY_TOKEN
    tools:
      include: [knowledge_search, ...]            # optional allow-list
    ingest:
      pushOnTurnEnd: true
      sessionsDir: <DSH_HOME>/sessions            # for push only; file scan lives in the service
```

`Config` is validated at activation (host-plugin.md); config edits restart
the plugin unless a field is `.volatile()`; persist secrets as
`ctx.credentials.modifyRecord()` records, not config (configuration.md).

Installation: in DSH, `plugin_manager` `action: install_bundle` with the
absolute package directory (Web **Plugins → Add plugin** without the tool);
in a cell profile, the profile `package.json` lists it in `dsh.profile.bundles`
and `dependencies` (as `dsh/cell-profile/package.json` does for
`@local/dsh-xmpp-wake` with `link:`), materialized at provision time
(spec/cell.md §6 "pnpm install at provision time never at runtime"). The CLI
form is `dsh plugin --profile <p> add <dir>`
(`$DSH_INSTALL_DIR/README.md`). Do not hand-write the profile's
`package.json`/`cordis.patch.yml` (plugin-development.md); in this repo the
cell-profile template is the exception because it is a template rendered by
`agentctl cell dsh init`. `engines.dsh` should be set from the running
version (dsh-version.md).

Ships by default: add `@local/dsh-knowledge` to the `dsh/cell-profile`
bundle list and a `knowledge` row with `memory.enabled: false`; add to
`dsh/fleet-roles/cell-lead.md` a line that the knowledge library is
available via the knowledge tools and the `knowledge-library` skill. Host
profile (`~/.dsh/profiles/web`) is a user decision, not ours.

#### 7. Token and identity

- **Session identity**: the DSH session id (UUID) is the agent id in the
  broker convention (`dsh-sandbox-agentos/index.js`: "The DSH session id is
  the broker agent id"; `agentos --agent-id <dsh session id>`). The native
  tool's `exec.agent` gives the calling agent, whose session id the plugin
  sends as `X-Agent-Id`/`X-Session-Id`. The service records it as the memory
  thread id, so memory written from a DSH session is addressable by the same
  id the ingestion parser uses. Verified: `Agent.session: Session`
  (`dsh-agent/src/runtime-types.ts`), `SessionHeader.id: SessionId`
  (`dsh-session/src/types.ts`); so `exec.agent.session.id` *(the `Session`
  object's own `id` getter was not read directly — **unverified**; check
  `dsh-session/src/index.ts` before coding)*.
- **Token source**: the launcher sets it. For a cell, the controller holds
  `runtime/cells/<id>/dsh-token` (spec/cell.md §6) and the cell DSH process
  env can carry `DSH_KNOWLEDGE_TOKEN` (read-only) and, when the profile opts
  in, `DSH_KNOWLEDGE_MEMORY_TOKEN`. For the host profile, an env var in the
  DSH launch or a `ctx.credentials` record (`expandTemplates`-style
  `${credential:REF}` or `credentials.modifyRecord()`). The plugin resolves
  it at call time (config `.volatile()` + `ctx.credentials`), never writes
  it to `cordis.patch.yml`. Ambient env is scrubbed for stdio MCP children
  but the Host plugin process inherits the DSH process env.
- **Capability model**: two scopes — `knowledge:read` (library search/read)
  and `knowledge:memory` (session memory search/read/write). Default: read
  allowed for every agent in a profile that has the plugin; memory **off**
  per profile (`memory.enabled: false`), opt-in per profile in
  `cordis.patch.yml` or per cell in the cell-profile template; per agent
  gating through `ctx.tools.restrict({ deny: ['knowledge_search_memory'] })`
  on `agent.ctx` in an `agent/created` listener (or an
  `AgentToolRegistry` that offers the memory tool only when the agent's
  token has the capability). The service also enforces it server-side from
  the token scope — the plugin gate is a UX, not the security boundary.
  Decodex's gate (`knowledgeAccess.ts`: a call is a memory call when it names
  a memory base, passes a `thread:` ref, or asks `boundaryType: personal` /
  `sourceMode: session`; memory bases are named `<project>-sessions`) is the
  model to copy.
- **Identity of automated agents**: a subagent's session id differs from
  its parent; the `parentSession` header and the `agent-message` relay source
  are what the service uses to attribute memory to the fleet.

#### 8. Open questions

1. Does the knowledge service want per-agent tokens (minted by the
   controller/agentctl, carried in env) or one per-profile token with the
   session id in a header? The broker's profile token is shared by same-UID
   sessions (agent-native-os README); the knowledge service's memory privacy
   may need better.
2. Should the plugin's memory tools be registered always and denied by
   `tools.guard`, or registered per agent through `AgentToolRegistry`? The
   first keeps `toolOrder`/prompt stable; the second hides the schema
   entirely for non-opted agents.
3. Is the service's MCP endpoint required at all for phase 1? (Non-DSH
   engines and other clients — Claude Code, Codex — already use Decodex's
   MCP tools; the new service's MCP surface is the search-API section's call.)
4. Session format stability: does the service accept being broken by a DSH
   v5 migration, or should the push path be authoritative when the header
   version is unknown?
5. Pre-step injection: is it acceptable for the plugin to add a `UserMessage`
   with a new `source.kind` (e.g. `knowledge-recall`)? Unknown kinds render
   with the bare kind in the UI and fall through in consumers (verified), but
   a `form: 'recall'` carries the right UI semantics for "lifted from another
   session's log" — memory is not another session's log, so a new kind or
   `notice` is the honest choice.
6. Whether `dsh/cell-profile` should ship the knowledge bundle by default in
   cells at all (spec/cell.md §6: "bundle list = plugin policy; absent plugins
   don't exist in the cell"). A cell without network to the service should
   still boot: the plugin must fail-open (tools return an error, no
   activation failure) — contrast `failOnStartupError` for MCP.
7. Compaction rescue needs the set of knowledge refs the session cited; that
   is derivable from `tool/result` events for `knowledge_read_ref` /
   `knowledge_search` (the refs are in the result text) — verify the result
   format carries `contentRef` verbatim.
8. Title: `session/title` may arrive late or be LLM-generated; memory turns
   indexed before the title should be updated or the title stored as mutable
   metadata, not part of the indexed text.
