---
type: spec
title: "04 — Projects, domain model, and references"
description: Design section of the knowledge system specification: 04 — Projects, domain model, and references.
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 04 — Projects, domain model, and references

Status: **draft** (one section of the knowledge-service design spec).
Scope: what a project is in agent-native-os, the bases a project owns, who may
read them, the reference/handle grammar, and the OCaml domain types.

Evidence tags: **[D]** verified in Decodex code or decisions; **[O]** verified
in agent-native-os (`src/`, `spec/`); **[I]** inference or recommendation of
this section; **[U]** unverified. Paths are relative to the named repo
(`decodex/…`, `agent-native-os/…`).

---

## 1. Recommendations at a glance

| Question | Recommendation | Why |
|---|---|---|
| Project registry | `knowledge.project` table in Postgres is authoritative. It is written by the admin CLI or by any token holding `admin:register` over HTTP (owner ruling 2026-12-30: any admin may register). No config file and no discovery. | One transactional source of truth with the bases. §2.3 |
| Project identity | A uuid `project.id` that never changes, plus a unique `slug` derived from the repo root's name. Handles and base names use the slug. | The Decodex project-id rule **[D]** (`decodex/docs/terminology.md`: Project id) and handle-grammar open question 1. §2.2 |
| Base names | `<slug>` for the library, `<slug>-sessions` for memory. Both are reserved while the project exists, even if the library is absent. | FR-KG1/FR-KG12 **[D]**. Avoids the `-2` suffix drift in `knowledgeService.localBases` **[D]**. §2.5 |
| Discovery | None. `project add` checks the root (Git checkout, `docs/`, default branch) and reports named problems. It does not refuse the add. | An operator names the project. §2.3 |
| Remotes (`<kb>@<remote>`) | **Defer.** The grammar and tables reserve the syntax. The service refuses remote refs with `remote-unavailable` (or `remote-unsupported`). | The spec's other sections own federation. §3.3 |
| Authorization | Bearer tokens minted **by the knowledge service** for a principal, verified by SHA-256 in Postgres. `agentosd` stays the identity registry: it records which agent ids and UIDs exist, and the mint request is checked against it. | §4.2 |
| Scheme | Canonical scheme `agentos://knowledge/…` and `agentos://memory/…`. `decodex://` stays an accepted **input alias** forever. Stored and emitted refs use `agentos://`. | §5.2 |
| Handles | Unchanged: `[project/]kind:id[@rev][~sha256:<hex>][#frag]`, `thread:<id>[#turn-<n>]`, `<kb>:<path>[#anchor]`. | Handle-grammar decision **[D]**. §5.1 |

---

## 2. Projects

### 2.1 What a project is

A **project** is one Git repository registered with the knowledge service. It
has one library base. Its checkouts (main tree and linked worktrees) all map
to it. (Owner ruling 2026-12-30: session memory is **not** per project — there
is one central `sessions` memory base holding every transcript, and project is
a metadata dimension on each turn; see §4.4.)

Decodex today **[D]** (`decodex/src/main/knowledge/knowledgeService.ts:174-204`):
- A registered project whose root is a Git checkout with a `docs/` directory
  is a library.
- The library is named after the root's basename, slugified
  (`knowledgeBaseSlug`), and indexed from the default branch: `origin/HEAD`'s
  branch when that local branch exists, else `HEAD`.
- Settings `knowledge.bases` can add bases (other repo, ref or path), and
  configured names win.
- The memory base is `<slug>-sessions`, or `home-sessions` when the root is
  `$HOME` (FR-KG12). (Superseded by the central `sessions` base ruling above.)
- The project id is the uuid in `.decodex/project.json`, shared by the main
  tree and all worktrees **[D]** (terminology: Project id).

agent-native-os today **[O]**:
- `agentosd` knows *agents* (id, role `agent|profile`, token hash) and
  *sessions* (per-session UID 20000–29999, systemd unit, account). See
  `agent-native-os/src/agentosd.py:81-119`.
- Cells have a service account, a workspace and a DSH home
  (`agent-native-os/spec/cell.md` §1–2).
- It has **no** concept of a registered Git project. Projects are new here.

### 2.2 Attributes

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

### 2.3 Registration: Postgres table, not a config file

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

### 2.4 Checkouts, worktrees and cwd mapping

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

### 2.5 Base naming and reservations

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

## 3. Bases

### 3.1 Classes and attributes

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

### 3.2 Generations

Each derived row belongs to one `generation` of its base. Readers use
`active_generation` **[D]** (`knowledgeSchema.ts:263-335`). The state
machine of `knowledge.index_generation.status`:
`building → validating → active → retired`, and `building → failed`. A
rebuild writes generation N+1 beside the active one and swaps the pointer
after validation **[D]** (FR-KG9). `content_root` is the generation's Merkle
root (§5.3).

### 3.3 Remotes: defer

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

## 4. Identity, principals and authorization

### 4.1 Principals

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

### 4.2 Token model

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

### 4.3 Capabilities and what they authorize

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

### 4.4 Memory bases are personal

- A memory base is readable only by tokens whose `memory_owner` equals the
  base's owner, and that hold `memory`. The default owner is the human. An
  agent reads a memory base only after the human explicitly mints
  `--memory-owner human:<user> --cap memory` (opt-in). Memory is **never**
  part of ambient federation **[D]** (FR-KG7), never in another principal's
  results, and never returned in `backlinks` (memory backlinks are a
  separate `memoryBacklinks` group **[D]**).
- **Which transcripts feed which memory base:** there is one **central
  `sessions` memory base** (class memory, `project_id = NULL`, owner = the
  human principal). Every transcript from every harness goes there; the
  session's project is a metadata dimension (`project` = the slug its cwd
  maps to, or null) that search/wake can filter on — project is a dimension
  of a session, not a container. The per-project `<slug>-sessions` bases are
  legacy (used only when no central base exists). Decodex attributed a remote
  session's mirrored transcript to the desktop project its session was
  started from **[D]** (FR-KG12); here that is the `project` metadata field.
  The session section owns ingestion.

### 4.5 How a DSH session gets a token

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

### 4.6 How per-session UID isolation interacts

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

## 5. Reference and handle grammar

### 5.1 Grammar (EBNF)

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

### 5.2 Scheme: `agentos://` canonical, `decodex://` accepted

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

### 5.3 Content addresses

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

### 5.4 Resolution rules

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

### 5.5 Resolution report (JSON)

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
  "kind": "plan",
  "authority": "local",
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
- `authority` is `local` (remote when remotes return). Authority *state* —
  which document governs, whether a decision is accepted or superseded as
  binding — belongs to an independent rulings engine, out of scope here
  (owner ruling 2026-12-30). `kind` names the document kind (`normative`,
  `decision`, `plan`, `evaluation`, `guide`, `method`; for memory `memory`),
  which the rulings engine may later consult.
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

## 6. Domain model (OCaml)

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
type doc_kind = Normative | Decision | Plan | Evaluation | Guide | Method
              | Memory | Record_owner of string

(* Authority state is owned by the separate rulings engine (owner ruling
   2026-12-30); this service reports only where content is served from. *)
type authority = Local | Remote of string

type failure_reason =
  | Unknown_kind | Unknown_project | Ambiguous_project | Ambiguous_prefix
  | Ambiguous_thread | Not_found | Untracked_only | Revision_not_found
  | Out_of_scope | Remote_unavailable | Superseded of content_address
  | Unavailable | Record_not_served | Forbidden | Memory_not_permitted
  | Renamed of slug

type resolution =
  | Resolved of { handle : string; uri : string; content_ref : string;
                  class_ : [ `Knowledge | `Memory | `Record ];
                  kind : doc_kind; authority : authority; project : slug option;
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

## 7. Glossary (terms the code should use)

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

## 8. Open questions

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
