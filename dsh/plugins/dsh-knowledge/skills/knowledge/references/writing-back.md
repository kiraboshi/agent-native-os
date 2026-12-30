---
type: reference
title: knowledge skill — writing back
description: Writing back to the library (plugin copy).
tags: [dsh, knowledge, skill]
status: current
last_verified: 2026-12-30
---

# Writing knowledge back

The agent surface has no write tool for Git libraries (`knowledge_write_page`
is refused with this explanation). Adding or changing knowledge is a Git
change in the repository that owns the library.

## The path

1. Edit or add the Markdown in the repository's `docs/` directory:
   - `docs/plans/<slug>.md` — intent (what we plan to do, and why)
   - `docs/decisions/<YYYY-MM-DD>-<slug>.md` — accepted decision records
   - `docs/evaluations/<YYYY-MM-DD>-<slug>.md` — measured results
   - `docs/guides/`, `docs/methods/`, `docs/*.md` — docs, methods
2. Commit on a branch and open a PR.
3. After the PR merges, the library picks the page up at the new default
   branch revision (the indexer syncs and rebuilds). A page edited in a
   worktree is current in the checkout, not in the library, until it merges.

## Conventions

- Frontmatter (OKF): `title`, `type` (plan, decision, evaluation, guide,
  method, …), `status`, `tags`, dates where the kind uses them. Reuse the
  frontmatter and tags of neighbouring documents of the same kind.
- Link with relative Markdown links `[label](./other.md#anchor)` and `[[kind:slug]]`
  handles so the hypertext graph and backlinks resolve.
- Cite source documents by their pinned reference when the claim rests on a
  specific version.
- Never put credentials or secrets into a library page or a session that the
  service ingests: transcripts are redacted before storage, but the library
  is indexed verbatim.

## After a merge

If a search still returns the old page, the base is between generations:
the library serves the active generation until the rebuild swaps atomically.
`knowledge_list` shows the manifest (generation, revision) when you need to
check.
