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
