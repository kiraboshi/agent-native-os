---
name: knowledge
description: "Project knowledge and session memory of the agentos knowledge service: curated docs (plans, decisions, evaluations, docs) and personal session turns. Use when a task needs prior research, a decision, a measured result, a term's meaning, or when the user asks what was said in past sessions."
type: guide
title: knowledge skill
tags: [skill, knowledge]
status: current
last_verified: 2026-12-30
---

# Knowledge

The agentos knowledge service holds two kinds of base:

- **Library** (`<project>`): curated docs of a Git repository — plans,
  decisions, evaluations, docs. Shared, authoritative within its scope.
- **Memory** (`sessions`, the central base; project/engine/origin are filter dimensions): what was said in past sessions of the
  project. Personal, provisional, never authority.

References: `agentos://knowledge/<kb>/pages/<path>[~sha256:<hex>][#anchor]`,
`agentos://memory/<base>/threads/<id>/turn-<n>[~sha256:<hex>]`, short handles
`<kb>:<path>[#anchor]` and `thread:<id>[#turn-<n>]`. `decodex://` is accepted
on input. See references/refs.md.

## When to use it

- Reach for the project's library first when learning about this project:
  before grepping the repo, reading the web, or answering from memory, when
  the question is why, what was decided, what was measured, or what a term
  means. A library page edited in a worktree is current in the checkout, not
  in the library, until it merges.
- Session memory is woken at session start: when memory is enabled, the
  newest turns of the project's memory base are injected as a runtime context
  snapshot (a bounded cover, newest first). The newest turns are verbatim;
  older turns in the cover are one-line deterministic summaries (request
  sentence — response sentence) with distinctive words. Treat it as
  provisional history, never authority; confirm what you rely on against the
  library or source.
- Use `knowledge_search_memory` for targeted recall of older turns (when the
  prompt names a past PR, issue, branch or component), and `knowledge_read_ref`
  on a `thread:` handle to read a full turn.
- To add or change knowledge: it is a Git change in the repo's `docs/`
  (edit, commit, PR); the library picks it up after merge. There is no write
  tool for Git libraries.

## Tools

The knowledge tools are named `knowledge_*`. Not every harness offers all of
them; if the knowledge tools are not available, the service is not connected
or the profile does not include the bundle.

| Tool | Use it for |
|---|---|
| `knowledge_list` | Find the base (library or memory). |
| `knowledge_search` | Search one known base; returns hits with path, title, score, matching lines and `contentRef`. |
| `knowledge_search_all` | Search every base when the base is unknown or the question spans projects. Memory only when asked (`boundaryType: "personal"` or `sourceMode: "session"`). |
| `knowledge_read_ref` | Read a page, a section (`#anchor`) or a turn by reference; returns anchors and `contentRef`. |
| `knowledge_links_ref` | Follow a page's outbound links. |
| `knowledge_backlinks_ref` | Find pages that reference this one (memory backlinks are a separate group). |
| `knowledge_pages_list` | Browse a directory in a base. |
| `knowledge_discovery` | Orient in an unfamiliar base: concept catalog, clusters, entrypoints. |
| `knowledge_entrypoints` | Ranked entrypoint pages (inbound/outbound links, headings); use when the base is unfamiliar or discovery is empty. |
| `knowledge_graph` | The OKF concept graph of a base: typed concepts and edges (`supersedes`, `depends_on`, `relaxes`, `library_link`, `markdown_link`, `citation`). Use it for structure, then read the page. |
| `knowledge_hypertext_ref` | A page's hypertext document in one call: title, headings with anchors, links with resolution state, backlinks. Prefer it over `links_ref` + `backlinks_ref` when orienting in a page. |
| `knowledge_search_memory` | Targeted recall of session memory beyond the session-start wake. Memory only; cite turns by their `thread:` handle. |

## Workflow

1. `knowledge_list` — find the base (library or memory). Unknown project?
   `knowledge_search_all` searches every base; memory only when asked
   (`boundaryType: "personal"` or `sourceMode: "session"`).
2. Unfamiliar base: `knowledge_discovery` (concepts, clusters, entrypoints).
   An empty snapshot means the corpus is too small or has no shared concepts:
   use `knowledge_entrypoints` (ranked entry pages) or `knowledge_pages_list`,
   then `knowledge_search`.
3. `knowledge_search` with two or three exact corpus tokens (identifiers,
   product names, file names, headings) — not prose. No hits is usually
   phrasing: retry with different tokens.
4. `knowledge_read_ref` the hit (add `#anchor` for a section). Follow
   structure with `knowledge_links_ref` and `knowledge_backlinks_ref`, or
   read a page's whole hypertext document with `knowledge_hypertext_ref`.
   For typed structure across a base use `knowledge_graph`.
5. Cite. For evidence, decisions and provenance cite the result's
   `contentRef` (pinned to the exact bytes); a bare ref is navigation only.

## Library and memory together

The library is what the project has settled on; memory is what was said in
past sessions. They answer different questions, and they can disagree.

- **A question about what is true, decided or measured** → the library
  first. Read the page; the library is authoritative within its scope.
- **A question about what happened or what was tried** → memory (the wake,
  then `knowledge_search_memory`). Memory is history, not authority.
- **A question that spans both** ("what did we decide, and did we follow
  through?") → library for the decision, memory for the follow-through.
  When they disagree, the library wins; say so, and cite both.
- **Never promote memory to authority.** A session statement is not a
  decision until a library page says so. If memory holds something the
  library lacks, say what the library is missing and propose the write-back.
- The library indexes the default branch: a page edited in a worktree is
  current in the checkout, not in the library, until it merges.

## Extracting knowledge

Extraction is a separate job from lookup: turning what you read (a page, a
turn, a whole session) into something durable and cited. See
references/extraction.md for the checklist; the short form:

- **Decide the kind first** — a plan (intent), a decision (binding, with its
  scope), an evaluation (measured result), or a note. If it is not one of
  those, it is probably not worth writing.
- **Keep the claim and its evidence together**: the claim, the number or
  fact it rests on, the source `contentRef` it came from, and the date.
  Drop process narration, tool logs and superseded drafts.
- **Memory is input, not output.** Extract from a turn, then write to the
  library through a Git PR (references/writing-back.md). Do not cite a turn
  as the authority for a decision.
- **State the scope and the status**: what this binds, for how long, and
  what would supersede it.
- **Say what is missing** rather than guessing: an unanswered question is
  a useful output.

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
