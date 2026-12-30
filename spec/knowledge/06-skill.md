---
type: spec
title: "06 — The agent skill (and when agents should reach for knowledge)"
description: Design section of the knowledge system specification: 06 — The agent skill (and when agents should reach for knowledge).
tags: [spec, knowledge, agentkb]
status: draft
last_verified: 2026-12-30
---

# 06 — The agent skill (and when agents should reach for knowledge)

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

## 1. Recommendations at a glance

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

## 2. What the skill says

### 2.1 The rules (normative)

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

### 2.2 Search budget (the runaway guard)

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

### 2.3 What agents expect from a knowledge skill

From `~/.agents/knowledge/README.md` and `~/.dsh/skills/knowledge-library/SKILL.md`
**[O]**: search before grepping; `show` to read a hit; cite `kb://<id>` or the
source path; author notes with frontmatter and links; reuse tags; never edit
the index; never index secrets. The new skill keeps the shape (search →
read → cite → author via Git) and drops the CLI mechanics (`kb` is host-local
and not part of the service).

---

## 3. Tool surface guidance

### 3.1 Tools the skill teaches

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

### 3.2 Prompt guidelines alongside the tools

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

### 3.3 Tool descriptions

The descriptions stay per-tool (Decodex's, adapted: drop `decodex://` and
`arboretum://` from the `ref` property and name `agentos://` with `decodex://`
accepted; drop `maxBytes` Decodex defaults or keep them). `search`'s description
names the default `limit` 10 and the `contentRef` field; `search_all` names the
interleave and the memory gate; `read_ref` names the fail-closed behaviour.
The skill does not repeat the descriptions.

---

## 4. Delivery mechanisms

### 4.1 One source, many installs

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

### 4.2 DSH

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

### 4.3 MCP instructions

The service's `initialize` result carries `instructions` = the guidelines
(§3.2), and every tool carries its description (§3.3). A client that does not
read skills still receives the when/how rules. This is the seam Decodex uses
for codex and claude (`src/ux/uxMcpTools.ts:24`) **[D]**.

### 4.4 Other harnesses

- **Codex / Claude Code / omp / pi**: a skill directory under each root (§4.1),
  plus the MCP server when the harness speaks MCP. The skill text is
  harness-neutral: it names the service and the tools, not a harness.
- **Anything else**: the guidelines text as a prompt include, or the MCP
  instructions alone.

### 4.5 Keeping them in sync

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

## 5. Evaluation

### 5.1 What to measure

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

### 5.2 The query set

Start from Decodex's 58 queries (`docs/evaluations/2026-10-02-kb-search-quality/queries.json`:
20 identifier, 17 paraphrase, 4 terminology, 4 fact, 6 cross-base, 5 memory,
2 noise probes) with gold fixed by `git grep` at the indexed revision, and
add a handful per project library (agent-native-os `docs/`, home-nix) so the
set is not one corpus. Keep the harness (`run.mjs` / `score.mjs`) and commit
results under `docs/evaluations/` like Decodex does. A query's gold is a page
path; the scorer maps the agent's cited `contentRef` path to the gold path.

### 5.3 How to run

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

### 5.4 When to re-run

After any change to the skill text, the guidelines, the tool descriptions or
the BM25 query normalisation; the Decodex evaluation's regression target is
"re-run this harness after any change" **[D]**.

---

## 6. Appendix — SKILL.md draft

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

## 7. Open questions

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
