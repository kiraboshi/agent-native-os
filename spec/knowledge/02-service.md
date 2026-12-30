---
type: spec
title: "2. The knowledge service in OCaml"
description: Design section of the knowledge system specification: 2. The knowledge service in OCaml.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 2. The knowledge service in OCaml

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

## 2.0 Recommendations at a glance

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

## 2.1 Architecture

### 2.1.1 Decodex's shape, and why it does not port

Decodex runs two `worker_threads` — a query worker and an indexer worker, each
with its own pool — behind Electron main (`retrieval-postgres-backend.md:143-149`;
FR-RD5, FR-KG10). The reason is the desktop app: the main thread must stay
responsive, and index work must not queue behind agent reads (K39). There is
no Electron here; the question is only whether to run one process or several.

### 2.1.2 The three options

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

### 2.1.3 Eio concurrency model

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

### 2.1.4 Leased jobs in a single-host OS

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

### 2.1.5 Module layout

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

## 2.2 PostgreSQL

### 2.2.1 Ownership and migrations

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

### 2.2.2 Table set ported from Decodex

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

### 2.2.3 pg_textsearch and the BM25 SQL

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

### 2.2.4 Where the database runs on this host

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

## 2.3 OCaml data access

### 2.3.1 caqti-eio vs pgx vs raw postgresql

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

### 2.3.2 Transactions and advisory locks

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

### 2.3.3 Typed domain notes (short; full model in §04 §6)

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

## 2.4 HTTP API framework (service side)

The endpoint table, argument validation and result shapes are §05's. This
section fixes the choices the service makes around them.

### 2.4.1 Process and listener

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

### 2.4.2 Versioning and auth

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

### 2.4.3 Error model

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

### 2.4.4 MCP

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

## 2.5 Packaging and operations

### 2.5.1 Flake package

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

### 2.5.2 systemd units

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

### 2.5.3 State directories, logs, health, backups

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

### 2.5.4 Provisioning script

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

## 2.6 Testing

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

## 2.7 Open questions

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
