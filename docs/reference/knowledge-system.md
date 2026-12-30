---
type: reference
title: Knowledge system architecture
description: The agentkb library and session-memory service behind the dsh-knowledge plugin.
tags: [reference, knowledge, agentkb, memory, okf, search]
status: current
supersedes: [doc:knowledge-system]
last_verified: 2026-12-30
links:
  plugin: [doc:dsh-integration]
---

# Knowledge system architecture

**Status:** Current contract
**Last verified:** 2026-12-30 — summary checked against `ocaml/agentkb/` (`lib/*.ml`, `bin/main.ml`, `test/`), `dsh/plugins/dsh-knowledge/`, `systemd/agentkb*.service|timer` and `scripts/provision-knowledge.sh` at `master` `8f99f7d`; the original page below was moved unchanged and its verification results were not re-run.
**Decision:** [ADR-0006](../adr/0006-okf-front-matter-for-library.md) — target: whole-repository library; current code defaults to `docs/` (see the library row below).

The agentos knowledge system gives agents two kinds of remembered context — the project's curated **library** and the **session memory** of past sessions — behind one OCaml service (`ocaml/agentkb`), one HTTP/MCP API, and a DSH plugin (`dsh/plugins/dsh-knowledge`) that mounts it as tools, a skill, a prompt section and a session-start memory wake. `ocaml/agentkb` owns exact routes, tables and CLI flags; the target design is [spec/knowledge/SPEC.md](../../spec/knowledge/SPEC.md) (a draft specification — the implementation status is recorded below).

## Two classes of base

| Base | Content | Authority |
|---|---|---|
| **Library** | a path under the Git default branch of a registered project — `docs/` by default (`path` option; the ADR-0006 target is the whole repository, `whole_repo`, which `project_register` currently always sets `false`); plans, decisions, evaluations, guides | authoritative within its scope |
| **Memory** | session turns from DSH, Codex, Pi and Omp transcripts | useful history, never authority; the library wins |

Each base has **generations**: a rebuild builds a new generation and swaps it in atomically; the previous generation can still be read for provenance. A manifest records the revision, generation and stats.

## Pipeline

- **Library sync**: read the Git default branch at the registered path (`docs/` by default; whole repository only if registered so); parse Markdown including OKF front matter (`type`, `title`, `description`, `tags`, `status`, `supersedes`, `depends_on`, `relaxes`, `links`, `derived_from`, `promoted_from`; library references `doc:`/`decision:`/`plan:`/`evaluation:` resolve to concept paths — `doc:` ids are paths under `docs/`); index with BM25; build the discovery snapshot (RAKE phrases, concept aggregation, typed edges `supersedes`, `depends_on`, `relaxes`, `library_link`, `markdown_link`, `citation`, `derived_from`, `promoted_from`, clusters, entrypoints). Worktree edits are current in the checkout, not in the library, until merged.
- **Memory sync**: discover harness session logs, reduce events into turns (redact, bound, 400 most recent turns per thread), index into the central `sessions` base with project/engine/origin as metadata. Runs on a systemd timer (`systemd/agentkb-memory-sync.timer`, every 20 minutes) and on a DSH `session/event` `turn/end` nudge (throttled, needs the memory token).
- **Turn summaries**: extractive, not distilled.
- **Jobs**: sync, rebuild and memory-sync are leased jobs; backup is a `pg_dump` unit (`systemd/agentkb-backup.timer`); `systemd/agentkb*.service|timer`.

## API and capabilities

HTTP under `/kb/v1/*` and MCP under `POST /kb/mcp`; the CLI is `agentkb`. A token carries capabilities (`read`, `memory`, `admin:register` — the `Admin_register` constructor — `admin:tokens`, `admin:memory`, `admin`); project registration is `admin:register`-gated. `GET /kb/v1/memory/wake?project=&cwd=&maxLines=&maxBytes=&verbatimLines=` serves the session-start wake.

## Authority model

- The library is the authority within its scope; memory is provisional history.
- A project's knowledge is a Git change in the repository (edit, commit, PR) — the library indexes the default branch.
- There is no LLM distillation of memory into the library: write-back is a human or agent action.

## Verification

Recorded at the time of the original page: OCaml `dune runtest --force` (unit suites plus a live-PG store contract that skips without `pg_textsearch`; 15/15 with the PG binaries); plugin `node --test` 22/22; live scratch PG + service runs, memory sync from real and synthetic DSH logs, wake injection on new and resumed sessions, and real-model evals. These are historical results, not re-run for this page.

## Limits and known gaps

- Turn summaries are extractive; a fact deeper in a turn needs `knowledge_search_memory`.
- The wake is recency, not relevance; keep `maxLines`/`maxBytes`/`verbatimLines` bounded.
- The wake refreshes on the DSH `session/event` `turn/end` and `compaction/end`; it is a snapshot, not a live feed mid-turn.
- Library pages are indexed at the default branch; worktree edits are not in the library until merged.
- The knowledge graph and hypertext edges are derived deterministically from pages.

## Related

[Documentation policy](../DOCUMENTATION.md) · [DSH integration](dsh-integration.md) · [spec/knowledge/SPEC.md](../../spec/knowledge/SPEC.md) · [Provisioning runbook](operations/provisioning.md)

---

## Original page (moved 2026-12-30)

The page previously at `docs/knowledge-system.md` follows unchanged. Where it and the contract above differ, the contract above governs.

# Knowledge system architecture

The agentos knowledge system gives agents two kinds of remembered context —
the project's curated **library** and the **session memory** of past
sessions — behind one OCaml service (`ocaml/agentkb`), one HTTP/MCP API, and
a DSH plugin (`dsh/plugins/dsh-knowledge`) that mounts it as tools, a skill,
a prompt section and a session-start memory wake.

This document describes the structure, the data flow, the capability model
and what is verified.

## At a glance

```
                 Git repo docs/                  session logs (DSH, Codex, Pi, Omp)
                       │                                     │
                   sync job                             memory-sync job
                       │                                     │
                 ┌─────▼──────┐                     ┌────────▼─────────┐
                 │  Library   │                     │     Memory       │
                 │  base      │                     │  base            │
                 │  pages     │                     │  turns           │
                 └─────┬──────┘                     └────────┬─────────┘
                       │                                     │
        BM25 index + discovery snapshot          BM25 index + phrase candidates
                       │                                     │
                       └──────────────┬──────────────────────┘
                                      │
                          ┌───────────▼───────────┐
                          │  agentkb service      │  HTTP /kb/v1/*  +  MCP /kb/mcp
                          │  (unix socket / TCP)  │  +  CLI (`agentkb`)
                          └───────────┬───────────┘
                                      │
                          ┌───────────▼───────────┐
                          │  DSH plugin           │
                          │  dsh-knowledge        │
                          │  · 12 knowledge_*     │
                          │    tools              │
                          │  · knowledge skill    │
                          │  · prompt section     │
                          │  · memory wake        │
                          └───────────────────────┘
```

## Two classes of base

| Class | Name | Source | Authority |
|---|---|---|---|
| **Library** | `<project>` | Git repo `docs/` (plans, decisions, evaluations, guides) | authoritative within its scope |
| **Memory** | `sessions` (central) | Session transcripts from every harness; project/engine/origin are metadata dimensions | provisional history, never authority |

A **project** ties a root path to a library base; session memory is one
central `sessions` base shared by all projects, and a turn's `project` (its
cwd's project slug, or null), `engine` and `origin` are metadata dimensions
that search and wake filter on. Both base classes are stored the same way
(bases → generations → documents → BM25 index), but they are read differently:

- the library is what the project has settled on: plans are intent,
  evaluations are evidence, accepted decision records bind within their scope;
- memory is what was said in past sessions: useful history, never authority.
  When the two disagree, the library wins.

Each base has **generations**: a rebuild builds a new generation and swaps it
in atomically; the previous generation is retired (and can still be read for
provenance). A manifest records the revision, generation and stats.

## The data pipeline

### Library sync

1. Read the Git default branch at the registered path (`docs/` by default).
2. Parse Markdown, including OKF frontmatter (`title`, `type`, `status`, `tags`).
3. Write pages into the active generation and index them with BM25.
4. Build the **discovery snapshot**: deterministic RAKE phrase extraction
   (`Extractor.rake_v2`), concept aggregation (a concept needs ≥ 2 pages and
   ≥ 3 occurrences; relaxed for small corpora), typed edges (`supersedes`,
   `depends_on`, `relaxes`, `library_link`, `markdown_link`, `citation`),
   clusters, and entrypoints.

A page edited in a worktree is current in the checkout, not in the library,
until it merges: the library indexes the default branch.

### Memory sync

1. Discover session logs: `$DSH_HOME/sessions/<cwd-slug>/<id>/session.v4.jsonl.zstd`
   and the other harness adapters (Codex, Pi, Omp).
2. Compare the change key (engine, format version, mtime, size) with the
   recorded state so only changed transcripts are parsed.
3. Reduce the event stream into turns (`Reducer`): redact first, then bound
   (request 6 KiB, response 10 KiB; 400 most recent turns per thread).
4. Write `threads/<threadId>/turn-<n>` documents into the memory base and
   extract phrase candidates (`Extractor.rake_v2_memory`) so memory discovery
   is not structurally empty.

A memory turn document is `## Request\n\n…\n\n## Response\n\n…`. A memory sync
runs automatically two ways: the DSH plugin's `turn/end` nudge (throttled,
`ingest.memorySyncMinSeconds`, best effort, needs the memory token) and a
systemd timer (`agentkb-memory-sync.timer`, every 20 minutes, so transcripts
from harnesses that do not nudge — and sessions of a closed DSH — are indexed
too). `POST /kb/v1/memory/sync` and `agentkb memory-sync` enqueue the same
job; the service dedupes an already-queued sync.

### Turn summaries

`Turn_summary` (pure OCaml, no model call) produces a deterministic one-line
summary of a stored turn: the first substantive sentence of the request and of
the response (plan/preamble sentences like "I'll look at…" are skipped, fenced
code and noise lines dropped), bounded and reproducible. It feeds the memory
wake's older-turn tier.

### Jobs

Sync, rebuild and memory-sync run as leased jobs in the store's job queue
(`knowledge_index_jobs`); the indexer loop claims a job, runs it, and records
the result. Two indexers are safe (leases).

## Storage

PostgreSQL 17, schema `agentos_knowledge`. The tables are:

| Table | Holds |
|---|---|
| `knowledge_project` | project → root, ref, path, library/memory bases |
| `knowledge_bases` | base manifest (class, authority, generation) |
| `knowledge_index_generations` | generations of a base |
| `knowledge_search_documents` | pages and turns (path, title, content, hash, metadata) |
| `knowledge_concepts`, `knowledge_edges` | discovery catalog |
| `knowledge_hypertext_documents`, `knowledge_hypertext_links` | hypertext graph |
| `knowledge_discovery_snapshots` | discovery snapshots per generation |
| `knowledge_memory_files` | memory source state (change key per transcript) |
| `knowledge_memory_grant` | who may read a principal's memory base |
| `knowledge_principal`, `knowledge_principal_tokens` | principals and tokens (hashed) |
| `knowledge_index_jobs` | leased job queue |
| `knowledge_phrase_candidates` | RAKE phrases per document |
| `knowledge_content_ledger` | content addresses seen per base/path/anchor |

The store interface is `Store_sig.S` with two implementations: `Store_pg`
(production) and `Store_fake` (tests). The service is parameterised over the
store (`Service.Make(S)`), so the same logic is tested against both.

## API

### HTTP (`/kb/v1/...`)

Bases, pages, search, discovery, refs (resolve / links / backlinks /
hypertext), graph, entrypoints, unresolved, projects, jobs, status, memory
sync, memory wake. Transport is a unix socket or TCP; auth is
`Authorization: Bearer <token>`. MCP is available at `POST /kb/mcp`
(streamable HTTP) and `agentkb mcp --stdio` (newline-delimited stdio).

### CLI

`agentkb serve | migrate | doctor | project | token | sync | rebuild | search |
keyword | show | links | clusters | stats | memory-sync | sql | mcp`.

### References

- `agentos://knowledge/<kb>/pages/<path>[~sha256:<hex>][#anchor]`
- `agentos://memory/<base>/threads/<id>/turn-<n>[~sha256:<hex>]`
- short handles `<kb>:<path>[#anchor]` and `thread:<id>[#turn-<n>]`
- `decodex://` is accepted as an input alias.

A result's **`contentRef`** is the ref pinned to the exact bytes (section
bytes when anchored, turn bytes for memory). A pinned read **fails closed**:
`superseded` (HTTP 409) names the current address, `unavailable` (HTTP 404)
means the bytes can no longer be produced. An unpinned ref is navigation to
the current content, not provenance.

## Capabilities and gating

A token carries a set of capabilities — `Read`, `Memory`, `Admin_register`,
`Admin_tokens`, `Admin_memory`, `Admin` — plus an optional project scope and
memory owner. Memory reads require the `Memory` capability and an owner/grant
(`memory_base_allowed`). Discovery refresh/reindex are admin writes.

The service enforces this server-side from the token scope. The DSH plugin
adds a UX gate: a memory call (`sessions` base, a `thread:` or
memory-URI ref, `boundaryType: "personal"`, `sourceMode: "session"`, or the
memory tool) is refused unless `memory.enabled` is true and the memory token
env var holds a token; admin writes are refused unless the memory token
carries admin.

## DSH plugin (`dsh/plugins/dsh-knowledge`)

The plugin registers:

- **12 tools**: `knowledge_list`, `knowledge_search`, `knowledge_search_all`,
  `knowledge_read_ref`, `knowledge_links_ref`, `knowledge_backlinks_ref`,
  `knowledge_pages_list`, `knowledge_discovery`, `knowledge_entrypoints`,
  `knowledge_graph`, `knowledge_hypertext_ref`, and the memory-only
  `knowledge_search_memory` (registered and guided only when memory is
  enabled).
- **The `knowledge` skill** (single source in `skills/knowledge/`, bundled at
  `dsh/plugins/dsh-knowledge/skills/knowledge/`): when-to-use, the tool
  table, the workflow, library-and-memory authority, extraction, budget/stop
  rules, and references (`refs.md`, `writing-back.md`, `extraction.md`).
- **A prompt section** (`<knowledge_service>`): library-first guidance, the
  authority model, the wake explanation, and the skill pointer.
- **The memory wake**: a runtime-context provider (`systemPrompt.context`,
  name `knowledge:memory-wake`) that injects a bounded cover of the project's
  session memory at session start.

### Memory wake

- `GET /kb/v1/memory/wake?project=<slug>&cwd=<cwd>&maxLines=&maxBytes=&verbatimLines=`
  returns the newest turns first: the newest `verbatimLines` (default 6) are
  verbatim (handle + title + request excerpt, `tier: "verbatim"`); older turns
  in the cover are `tier: "summary"` with a one-line deterministic summary and
  distinctive words. `maxLines` (default 24) and `maxBytes` (default 8000) bound
  the view; the budgets are view parameters, so changing them recomputes
  nothing.
- The provider is synchronous, so the wake is prefetched into a per-session
  cache: `agent/created` (new, resumed, cleared, compacted sessions) awaits
  the fetch before the first pre-step, so a new session's first prompt already
  carries the wake with no tool call; `turn/end` and `compaction/end` refresh
  it. The DSH runtime-context projection re-emits a snapshot only when its
  text changed, and after compaction the new snapshot replaces earlier
  versions (including those retained in summaries).
- A missing token, unreachable service or error yields no wake and never
  throws into the harness.
- Config: `wake.enabled` (default true, needs `memory.enabled`),
  `wake.maxLines` 24, `wake.maxBytes` 8000, `wake.verbatimLines` 6.

## Authority model

- **Library**: plans are intent, evaluations are evidence, accepted decision
  records bind within their scope; the PRD, terminology and architecture
  specification govern.
- **Memory**: provisional history, never authority. A session statement is
  not a decision until a library page says so.
- **Together**: a question about what is true/decided/measured → the library;
  a question about what happened → memory; a question spanning both → library
  for the decision, memory for the follow-through, citing both. On
  disagreement the library wins.
- **Write-back**: there is no write tool for Git libraries; adding or changing
  knowledge is a Git change in the repo's `docs/` (edit, commit, PR) and the
  library picks it up after merge. `references/writing-back.md` and
  `references/extraction.md` describe the path and the conventions.

## Evals

Two standalone scripts (not unit tests; they spawn DSH headless):

- **`test/eval-wake.mjs`** — wake-injected vs query-only memory on a mock LLM
  and a stand-in agentkb service (or `EVAL_SERVICE=live`). On the mock, the
  wake arm delivers a seeded fact with 0 memory tool calls and 2 model
  requests; query-only needs 1 memory tool call and 3 requests. A real-model
  run (llmproxy Fireworks `deepseek-v4p1-flash-1214-ultrafast`) answered an
  older-turn fact from the summary tier in 1 step with 0 tool calls, vs 5
  steps / 4 tool calls for query-only.
- **`test/eval-knowledge.mjs`** — can an agent extract from library **and**
  memory and keep authority straight? Fixture: an accepted decision record, a
  plan, and two memory turns (one carrying a superseded 30-day claim). Arms
  `full`, `no-memory`, `no-library` (memory tools only, run in a bare cwd so
  the library cannot leak through the filesystem). Real-model result:
  `full` 3/3; `no-memory` fails the migration-date question; `no-library`
  fails `combine` and `authority`.

Caveat: these are discriminating smoke tests (one fixture, one model), not
benchmarks; the mock LLM only checks mechanics, not answer quality.

## Verification

- OCaml: `dune runtest --force` (unit suites plus a live-PG store contract
  that skips when `pg_textsearch` is unavailable); the live-PG contract runs
  15/15 with the PG binaries.
- Plugin: `node --test` 22/22 (tools, skill single-source, config, wake
  registration/prefetch/refresh, rendering, capability gating).
- Live: scratch PG + service, memory sync from real and synthetic DSH logs,
  wake injected on new and resumed sessions, real-model evals above.

## Limits and known gaps

- Turn summaries are extractive (first substantive sentence), not distilled;
  a fact buried deeper in a turn still needs `knowledge_search_memory`.
- The wake is recency, not relevance: per-project, bounded, and may not match
  the current task on a busy project; keep `maxLines`/`maxBytes`/
  `verbatimLines` bounded.
- The wake refreshes on `turn/end` and `compaction/end`; it is a snapshot, not
  a live feed mid-turn.
- Library pages are indexed at the default branch; worktree edits are not in
  the library until merged.
- The `knowledge_graph`/hypertext edges are derived deterministically from the
  pages; there is no LLM distillation of memory into the library (memory is
  input to a human/agent write-back, not an automatic writer).

## Key files

| Path | What |
|---|---|
| `ocaml/agentkb/lib/service.ml` | service operations, `memory_wake` |
| `ocaml/agentkb/lib/store_sig.ml`, `store_pg.ml`, `store_fake.ml` | store interface and implementations |
| `ocaml/agentkb/lib/reducer.ml`, `harness_*.ml`, `memory_source.ml` | session-log → turn reduction and discovery |
| `ocaml/agentkb/lib/extractor.ml`, `discovery.ml`, `hypertext.ml`, `okf.ml` | discovery, graph, hypertext, OKF |
| `ocaml/agentkb/lib/turn_summary.ml` | deterministic turn summaries |
| `ocaml/agentkb/lib/http.ml`, `mcp.ml` | HTTP and MCP transports |
| `ocaml/agentkb/bin/main.ml` | CLI |
| `dsh/plugins/dsh-knowledge/index.js` | plugin tools, skill, prompt, wake |
| `skills/knowledge/` | skill source (bundled into the plugin) |
| `dsh/plugins/dsh-knowledge/test/` | plugin tests and the two evals |
