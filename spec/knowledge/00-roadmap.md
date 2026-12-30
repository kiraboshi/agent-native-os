---
type: spec
title: "8. Roadmap, acceptance, and decisions to rule on"
description: Design section of the knowledge system specification: 8. Roadmap, acceptance, and decisions to rule on.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 8. Roadmap, acceptance, and decisions to rule on

This section is the integrator's view: phases with exit criteria, the
cross-section reconciliations (the sections were written independently and
disagree in places), and the decisions only the owner can make. The
recommendation in each row is what the rest of the spec assumes until
ruled otherwise.

## 8.1 Phases

Each phase ends with something demonstrated on this host, not only tested.
Test rules from §2.6 apply throughout: alcotest unit tests, a `Store.S`
contract suite run over a fake and over live PostgreSQL (throwaway
`initdb`), QCheck properties for reference parsing and content addresses.

### Phase 0 — Foundation (service, database, registration)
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

### Phase 1 — Library ingestion (Git → generations → BM25)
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

### Phase 2 — Search API and MCP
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

### Phase 3 — Memory bases and harness ingestion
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

### Phase 4 — Agent skill and DSH integration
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

### Phase 5 — Later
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

## 8.2 Cross-section reconciliations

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

## 8.3 Decisions to rule on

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
    `home-sessions`), or are unmapped cwds always skipped? [**Resolved
    2026-12-30:** neither — there is one central `sessions` memory base that
    indexes every transcript; project is a metadata dimension on each turn
    (filter by project/engine/origin). See 04 §4.4.]
11. **pg_textsearch version.** Accept nixpkgs' 1.2.0, or pin the 1.7.0 the
    host spike uses? [evaluate both on the query set; pin the winner and
    record it in health.]

## 8.3.1 Owner rulings (2026-12-30)

All open questions were ruled by the owner on 2026-12-30. These override any
earlier recommendation that differs.

| # | Ruling | Effect on the spec |
|---|---|---|
| 1 | **One human-owned memory base per project** (`<slug>-sessions`), with per-agent grants. An **independent rulings engine for authority state** is out of scope for this spec: the knowledge service stores content and class (library vs memory) but does not decide what is authoritative. A seam is reserved for it (a `authority` field is not populated by this service). | §4 memory ownership as ruled; §8.3 Q1 closed. |
| 2 | **Permanent retention.** No age-based eviction; memory is a durable archive. The 400-turns-per-thread bound stays (it is a per-thread cap, not eviction by age). | D8 final: `keep` is the only default. |
| 3 | **Harnesses in v1: dsh, codex, pi, omp.** claude, zcode, opencode and agy are out of v1 (adapters can be added later behind the same `HARNESS` interface). | Phase 3 adapter order: dsh, codex, pi, omp only. |
| 4 | **Any admin may register a project.** | §4 registration via `admin:register` token or the admin CLI; no root-only restriction. |
| 5 | **Keep the 17 `knowledge_*` tool names and the `decodex://` input alias; emit `agentos://`.** | §5, §6 as written. |
| 6 | **One database for now, easy to change.** A single Postgres cluster/database serves the host; all database access goes through one config point (`AGENTKB_DATABASE_URL` + schema) and the schema is a named schema inside the database, so a per-cell or per-host cluster is a configuration change. | D3/D4, R6: one cluster now; no code may assume a single cluster beyond the config. |
| 7 | **No TypeScript parity testing.** The service is tested against its own inferred invariants (the K-invariants of §1.2 as executable property/contract tests); it is not compared against Decodex's TypeScript outputs. | §2.6 tests; first boot may rebuild generations on `service_version` change. |

## 8.4 Definition of done (v1)

- Phases 0–4 exit criteria met on this host, with the evidence recorded in
  the PRs.
- The DSH bundle is installed in a scratch profile and verified in a new
  session; the cell profile lists it with memory off.
- `docs/knowledge.md` (user-facing: what is indexed, how to register a
  project, how to query, privacy of memory) written from this spec.
- The old host-local `~/.agents/knowledge` skill is either retired or kept
  with a note that the OS knowledge service supersedes it for project and
  session knowledge.
