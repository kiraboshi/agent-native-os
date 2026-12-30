---
type: reference
title: Knowledge system architecture
description: The agentkb library and session-memory service behind the dsh-knowledge plugin.
tags: [reference, knowledge, agentkb, memory, okf, search]
status: current
supersedes: [doc:docs/reference/knowledge-system]
last_verified: 2026-12-30
links:
  plugin: [doc:docs/reference/dsh-integration]
---

# Knowledge system architecture

**Status:** Current contract
**Last verified:** 2026-12-30 — summary checked against `ocaml/agentkb/` (`lib/*.ml`, `bin/main.ml`, `test/`), `dsh/plugins/dsh-knowledge/`, `systemd/agentkb*.service|timer` and `scripts/provision-knowledge.sh` at `master` `8f99f7d`; the original page below was moved unchanged and its verification results were not re-run.
**Decision:** [ADR-0006](../adr/0006-okf-front-matter-for-library.md) — target: whole-repository library; current code defaults to `docs/` (see the library row below).
**Design:** [spec/knowledge/SPEC.md](../../spec/knowledge/SPEC.md) (draft; not implemented in full).

The agentos knowledge system gives agents two kinds of remembered context — the project's curated **library** and the **session memory** of past sessions — behind one OCaml service (`ocaml/agentkb`), one HTTP/MCP API, and a DSH plugin (`dsh/plugins/dsh-knowledge`) that mounts it as tools, a skill, a prompt section and a session-start memory wake. `ocaml/agentkb` owns exact routes, tables and CLI flags; the target design is [spec/knowledge/SPEC.md](../../spec/knowledge/SPEC.md) (a draft specification — the implementation status is recorded below).

## Two classes of base

| Base | Content | Authority |
|---|---|---|
| **Library** | a path under the Git default branch of a registered project — `docs/` by default (`path` option; the ADR-0006 target is the whole repository, `whole_repo`, which `project_register` currently always sets `false`); plans, decisions, evaluations, guides | authoritative within its scope |
| **Memory** | session turns from DSH, Codex, Pi and Omp transcripts | useful history, never authority; the library wins |

Each base has **generations**: a rebuild builds a new generation and swaps it in atomically; the previous generation can still be read for provenance. A manifest records the revision, generation and stats.

## Pipeline

- **Library sync**: read the Git default branch at the registered path (`docs/` by default; whole repository only if registered so); parse Markdown including OKF front matter (`type`, `title`, `description`, `tags`, `status`, `supersedes`, `depends_on`, `relaxes`, `links`, `derived_from`, `promoted_from`; library references `doc:`/`decision:`/`plan:`/`evaluation:` resolve to concept paths — written repo-root-relative (`doc:docs/reference/sandbox`, `decision:docs/adr/0002-...`), which is how the whole-repository registration (ADR-0006) resolves them; under the current `docs/`-only registration a root-relative reference does not resolve); index with BM25; build the discovery snapshot (RAKE phrases, concept aggregation, typed edges `supersedes`, `depends_on`, `relaxes`, `library_link`, `markdown_link`, `citation`, `derived_from`, `promoted_from`, clusters, entrypoints). Worktree edits are current in the checkout, not in the library, until merged.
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

## Storage and API details

PostgreSQL 17, schema `agentos_knowledge`: projects, bases, generations, search documents, concepts and edges, hypertext documents and links, discovery snapshots, memory file state, memory grants, principals and hashed tokens, the leased job queue, phrase candidates and a content ledger. The store is `Store_sig.S` with `Store_pg` (production) and `Store_fake` (tests); the service is `Service.Make(S)`.

HTTP `/kb/v1/*` covers bases, pages, search, discovery, refs (resolve, links, backlinks, hypertext), graph, entrypoints, unresolved, projects, jobs, status, memory sync and memory wake; MCP is `POST /kb/mcp` and `agentkb mcp --stdio`. CLI: `agentkb serve | migrate | doctor | project | token | sync | rebuild | search | keyword | show | links | clusters | stats | memory-sync | sql | mcp`. Auth is `Authorization: Bearer <token>`.

References: `agentos://knowledge/<kb>/pages/<path>[~sha256:<hex>][#anchor]`, `agentos://memory/<base>/threads/<id>/turn-<n>[~sha256:<hex>]`, short handles `<kb>:<path>[#anchor]` and `thread:<id>[#turn-<n>]`; `decodex://` is accepted as an input alias. A result's `contentRef` is pinned to the exact bytes; a pinned read fails closed (`superseded` 409 names the current address, `unavailable` 404).

## DSH plugin

`dsh/plugins/dsh-knowledge` registers 12 `knowledge_*` tools (`knowledge_search_memory` only when memory is enabled), the `knowledge` skill (source in `skills/knowledge/`, bundled copy in the plugin), the `<knowledge_service>` prompt section, and the memory wake (`systemPrompt.context`, name `knowledge:memory-wake`). The wake is prefetched on `agent/created` (new, resumed, cleared, compacted) and refreshed on `turn/end` and `compaction/end`; a missing token or unreachable service yields no wake and never throws. Config: `wake.enabled` (default true, needs `memory.enabled`), `wake.maxLines` 24, `wake.maxBytes` 8000, `wake.verbatimLines` 6. The plugin adds a UX gate: memory calls need `memory.enabled` and a memory token; admin writes need a token with admin.

## Evals

Two standalone scripts (not unit tests; they spawn DSH headless): `test/eval-wake.mjs` (wake vs query-only on a mock LLM, or `EVAL_SERVICE=live`) and `test/eval-knowledge.mjs` (library + memory authority fixture; arms `full`, `no-memory`, `no-library`). Recorded results at the time of the original page: mock wake 0 memory tool calls / 2 requests vs 1 call / 3 requests; real-model wake 1 step / 0 calls vs 5 steps / 4 calls; eval-knowledge `full` 3/3, `no-memory` fails the migration-date question, `no-library` fails `combine` and `authority`. These are discriminating smoke tests, not benchmarks, and were not re-run for this page.

## Key files

| Path | What |
|---|---|
| `ocaml/agentkb/lib/service.ml` | service operations, `memory_wake` |
| `ocaml/agentkb/lib/store_sig.ml`, `store_pg.ml`, `store_fake.ml` | store interface and implementations |
| `ocaml/agentkb/lib/reducer.ml`, `harness_*.ml`, `memory_source.ml` | session-log to turn reduction and discovery |
| `ocaml/agentkb/lib/extractor.ml`, `discovery.ml`, `hypertext.ml`, `okf.ml` | discovery, graph, hypertext, OKF |
| `ocaml/agentkb/lib/turn_summary.ml` | deterministic turn summaries |
| `ocaml/agentkb/lib/http.ml`, `mcp.ml` | HTTP and MCP transports |
| `ocaml/agentkb/bin/main.ml` | CLI |
| `dsh/plugins/dsh-knowledge/index.js` | plugin tools, skill, prompt, wake |
| `skills/knowledge/` | skill source (bundled into the plugin) |
| `dsh/plugins/dsh-knowledge/test/` | plugin tests and the two evals |

## Related

[Documentation policy](../DOCUMENTATION.md) · [DSH integration](dsh-integration.md) · [spec/knowledge/SPEC.md](../../spec/knowledge/SPEC.md) · [Provisioning runbook](operations/provisioning.md)
