---
type: spec
title: "3. Ingestion pipeline"
description: Design section of the knowledge system specification: 3. Ingestion pipeline.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 3. Ingestion pipeline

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

## 3.1 The adapter interface (OCaml)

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

### 3.1.1 The shared turn record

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

### 3.1.2 Per-harness adapters

v1 harnesses (owner ruling 2026-12-30): **dsh, codex, pi, omp**. The other rows are kept for later adapters.
Every store below was verified on this host except where marked. "Turn rule"
is what opens a turn and what is its response; "skipped" lists records the
reducer never reads. Origin is from harness metadata when it exists, else the
origin index (§3.6).

| Harness | Native store (verified layout) | Format | Turn rule | Skipped | Origin signals | Status |
|---|---|---|---|---|---|---|
| **codex** | `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl` (default `~/.codex`; 12 files, 329 MB on this host) | JSONL; lines `{timestamp, type, payload}`; `session_meta` (id, session_id, cwd, model_provider, source, thread_source, runtime_workspace_roots, base_instructions), `turn_context` (model), `event_msg` `task_started`/`task_complete` (turn_id, last_agent_message), `response_item` `message` role user/assistant/developer; also `world_state`, `token_usage_record`, `custom_tool_call(_output)`, `reasoning` | `task_started` opens, `task_complete` closes and its `last_agent_message` is the final report; without task events each user message opens. Request = `input_text`, response = `output_text` | developer messages, reasoning, tool calls/outputs, token counts. Synthetic user prefixes (`# AGENTS.md instructions for `, `<environment_context>`, `<permissions instructions>`, `<user_instructions>`, `<turn_aborted>`) | `thread_source = guardian_review` → excluded (no turns); `source.subagent` (nested `thread_spawn.parent_thread_id`, `agent_path`) → Subagent; child file `<parent>_<child>.jsonl`; `source = agent_created_thread` (automations) → likely automated, unverified; else origin index / cwd | verified layout; Decodex parser verified |
| **pi** | `~/.pi/agent/sessions/<cwd-slug>/<ts>_<uuid>.jsonl` (one level of cwd-slug dirs — Decodex's flat listing misses them, unverified in Decodex) | JSONL; header `{type:session, version, id, cwd, timestamp}`; `model_change` (modelId, provider), `thinking_level_change`, `message` with `message.role` user/assistant/toolResult/system, content blocks `text`/`toolCall`/`thinking`; assistant message carries `model`, `provider` | each user message opens; assistant `text` blocks form the response; `model_change` sets the model for following turns | toolCall, toolResult, thinking, system | none in header; origin index / cwd; `developer` role messages skipped | verified layout (3 files) |
| **omp** | `~/.omp/agent/sessions/<cwd-slug>/<ts>_<uuid>.jsonl` plus a sibling `<ts>_<uuid>/` dir with `local/N.log` (not sessions) | pi's format, plus `title`/`title_change` **before** the `session` header; `custom` (customType: `session_activation`, `date-cwd-reminder`, `committed-head`, `tool_execution_start`, …), `custom_message` (`customType`, `display`, `attribution`), `model_usage`, `service_tier_change`; assistant `message.model`/`provider` per message | same as pi; title from `title`/`title_change`/`session_info` | everything but `message`; `custom_message` and `developer` messages (Decodex skips `developer`, `custom_message` is unverified in Decodex) | none; origin index / cwd | verified layout |
| **claude** (not in v1) | `$CLAUDE_CONFIG_DIR/projects/<dir>/<uuid>.jsonl` (default `~/.claude`; absent on this host; `<uuid>/subagents/` sidechains excluded) | JSONL; `user`/`assistant` entries with `message.content` blocks, `cwd`, `timestamp`, `message.model` (`<synthetic>` ignored), `isSidechain`, `isMeta`, `isCompactSummary`, `isApiErrorMessage`; `custom-title`, `ai-title` | each typed user prompt opens; assistant `text` blocks join. Synthetic prefixes: `<task-notification>`, `<system-reminder>`, `<command-name>`, `<command-message>`, `<local-command-*…`, `<bash-input>`, `[Request interrupted`, `Caveat: `; `<system-reminder>…</system-reminder>` stripped from prompts | sidechain, meta, compact summary, tool_result-only entries, api error messages | none in transcript; Decodex classes external sessions by cwd alone | Decodex parser verified; store absent here (unverified live) |
| **zcode** (not in v1) | Decodex: `~/.decodex/zcode/home/.zcode/cli/db/db.sqlite` (engine home redirected, FR-ZC1). OS: `$ZCODE_HOME` or `~/.zcode/cli/db/db.sqlite` **[inference]**; absent on this host | sqlite: `session` (id, title, directory, path, time_created, time_updated), `message` (id, session_id, data JSON: role, synthetic, semantics.origin, parentID, modelId, providerId, time), `part` (message_id, data JSON: type `text`|`reasoning`|`tool`|`timeline`|`step`) | user message (`synthetic = true` and `semantics.origin = agent_runtime` are skipped) opens; assistant messages whose `parentID` names it join, text parts concatenated in part order; unlinked assistant goes to the latest turn | reasoning, tool, timeline, step parts | none; origin index / cwd | Decodex parser verified; store absent here (unverified live) |
| **dsh** | `$DSH_HOME/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd` (default `~/.dsh`; 410 logs on this host; a `session.lock` sibling; slug dir `_no-cwd` when no cwd) | **zstd**: one file of many small zstd **frames** (59 frames / 129 lines in a sample), each a JSONL row. Header line `{type:session, version:4, id, createdAt, cwd, parentSession?, isSeeded, origin?: subagent\|side\|rewind, delegationDepth?, agentPreset?}`; event lines `{type, seq, time (ms), data, surfaceOp?}`: `turn/start`/`turn/end` (`{turn, reason}`), `user/message` (`{content[], source:{kind, form?}, role, id}`), `assistant/message` (`{turn, step, message:{role, content[], source:{kind:model, provider, model, replayState}}, usage, stream[]}`), `system/message` (`source.kind = system-prompt`), `request/header` (`header.config.{provider, model}`), `tool/call`, `tool/result`, `step/*`, `job/*`, `session/title`, `model/selection`, `compaction` replacement `user/message` (`source.kind = compact-checkpoint`) | **native**: turn = `turn/start`…`turn/end`; request = `user/message` with `source.kind = user` text blocks; response = `assistant/message` `text` blocks (skip `reasoning`, `tool-call`); model/provider from `assistant/message.message.source` (or `model/selection`); title from the last `session/title` | `runtime-context`, `skill-catalog`, `agent-instructions`, `time-context`, `agent-message` (`form: relay`, parent→child), `subagent-settled`, `developer/message`, `system/message` | `origin = subagent`/`side` or `delegationDepth > 0` → Subagent; first human source `agent-message` → automated [inference]; `session.lock` alone does not mean a writer is alive | **native layout verified** (Decodex reads only its own mirror, `knowledgeMemorySource.ts:36-44`); format version-gated (`version: 4`) |
| **agy** (Gemini Antigravity) — **not in v1** | `~/.gemini/antigravity/conversations/<uuid>.db` (20 files, 0.5–2.3 MB, mode 0600) plus `conversation_summaries.db` | sqlite (moved to a temp dir to open read-only: the host's sqlite could not open the original path, cause unknown). Tables: `trajectory_meta` (trajectory_id, cascade_id, trajectory_type, source), `steps` (idx, step_type, status, metadata, step_payload **blob**, step_format), `gen_metadata`, `executor_metadata`, `trajectory_metadata_blob` | **unverified**: payloads are protobuf blobs; no turn boundary is known without reverse-engineering the payload | unknown | unknown | **not covered by Decodex**; needs a payload decoder (§3.8 Q1) |
| **opencode** (not in v1) | `$XDG_DATA_HOME/opencode/opencode.db` (default `~/.local/share/opencode`; 250 KB, WAL mode; 0 sessions on this host) | sqlite: `project` (worktree), `session` (id, project_id, parent_id, directory, path, title, model, time_created, time_updated, time_archived), `message` (id, session_id, time, data JSON), `part` (message_id, data JSON), `session_input`, `session_message`, `event` | **unverified**, likely zcode-like (JSON `data.role`, `parentID`): message with role user opens, assistant linked by `parentID` joins | unknown | `session.parent_id` → child session; else origin index / cwd | **not covered by Decodex**; schema verified, shape unverified (§3.8 Q2) |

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

### 3.1.3 Reading the stores from OCaml

| Need | Pinned nixpkgs (`08188e72`) has | Recommendation |
|---|---|---|
| zstd (DSH) | No OCaml zstd package. `bytesrw` 0.3.0 has `withZstd` (optional libzstd binding, streaming `Bytes.Reader`/`Bytes.Writer`). zstd 1.5.7 / 1.6.0 in the store. | **In-process via `bytesrw` with `withZstd`** [inference]; fallback `zstd -dc` per file (DSH: 410 files) if `bytesrw` is not added. Multi-frame input decodes transparently (verified with the CLI: 59 frames → 130 lines). zstd stops at a truncated frame — the torn tail — and yields the frames before it, which the JSONL reader then tolerates. |
| sqlite (zcode, opencode, agy) | `ocamlPackages.sqlite3` 5.3.1 (mmottl bindings, `buildDunePackage`), `caqti-driver-sqlite3`. Not in the current `result-ocaml-env` (`scripts/ocaml-env.sh`). sqlite 3.54.1 in the store. | **Add `sqlite3` to the env** and open read-only (`SQLITE_OPEN_READONLY \| SQLITE_OPEN_URI`, `busy_timeout`), which reads a WAL-mode database without writing. Fallback: a `sqlite3` CLI binary (in the store, 3.51.2/3.53.3) spawned once per database, not per session. |
| JSON | `yojson` is already in the env. | `yojson` streaming per line; enforce `max_record_bytes = 64 MiB`. |
| Git | `git` on the host. | Three spawns per sync: `rev-parse --verify <ref>^{commit}`, `ls-tree -r -z --long`, `cat-file --batch` (§3.2). |

---

## 3.2 Project documentation ingestion (Git source)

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

## 3.3 Derived processing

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

## 3.4 Incremental sync, generations and the swap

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

**Retention (ruled 2026-12-30: permanent).** Memory is a durable archive:
no age-based eviction and no `retention_days` window (the
`knowledge_source_root.retention_days` column stays unused/NULL). Every
harness transcript candidate is listed regardless of age (`since = 0`).
Phrase candidates older than the discovery window (default 30 days) are
still dropped from discovery; each thread keeps at most **400** turns; the
disk guard is the only size bound (`knowledge-memory-and-reindexing.md §6`).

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

## 3.5 Scheduling in agent-native-os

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

## 3.6 Mapping harness threads to projects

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

## 3.7 Pipeline in order (one memory sync job)

```
plan = projects (registered) ∪ memory bases;  env = roots (§3.5)
for each harness with an existing root:
  list candidates modified ≥ since (0: permanent retention), ≤ 1,500 changed per pass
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
  (no age eviction: permanent retention)
  drop discovery candidates older than the discovery window
  resolve memory links against libraries' active generations
  rebuild discovery snapshot (rake-v2-memory over the window)
  ensure the BM25 index
checkpoint progress after each flush (lease heartbeat)
```

## 3.8 Open questions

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
9. **Retention default.** Ruled 2026-12-30: permanent (`keep`). Closed.
10. **Multi-worker indexer.** One job at a time (Decodex) or N indexer
    workers in one process? The lease table supports both.
