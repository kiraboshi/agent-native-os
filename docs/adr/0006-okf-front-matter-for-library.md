---
type: adr
title: "ADR-0006: Every maintained page carries OKF front matter and the whole repository is the library"
description: The knowledge service indexes the default branch repository; maintained pages use OKF front matter with a status vocabulary.
tags: [adr, knowledge, okf, front-matter]
status: accepted
date: 2026-12-30
---

# ADR-0006: Every maintained page carries OKF front matter and the whole repository is the library

**Status:** Accepted
**Date:** 2026-12-30
**Confidence:** firm
**Depends-on:** [ADR-0001](0001-documentation-as-context-architecture.md)
**Constraints-established:** The knowledge service indexes a registered project's path at the default branch (`docs/` unless registered otherwise; `project_register` currently sets `whole_repo = false`) and treats every Markdown file except `index.md` and `log.md` as an OKF concept; maintained pages declare `type`, `title`, `description`, `tags` and `status`, and `last_verified` where they describe implementation; library references (`doc:`, `decision:`, `plan:`, `evaluation:`) are written repo-root-relative (`doc:docs/reference/sandbox`, `decision:docs/adr/0002-broker-as-sole-authority`) so they resolve under the whole-repository registration; `library_resolve` treats the id as a concept path from the library root, so under the current `docs/`-only registration they do not resolve until the registration is changed.
**Supersedes:** none

## Context

The knowledge service (`ocaml/agentkb`) registers a project with a docs path (default `docs/`) or the whole repository and builds a concept graph from OKF front matter: a page with a non-empty `type` becomes a concept; `supersedes`, `depends_on`, `relaxes`, `links`, `derived_from` and `promoted_from` become typed edges. Some pages already carried front matter, most did not. A library rooted at `docs/` would miss `spec/` and `AGENTS.md`, which agents need.

## Decision

- The target is that the project is registered for the whole repository (`docs_path` set to the repository root) so `docs/`, `spec/` and `AGENTS.md` are indexed. Current code: registration takes an optional `path` (default `docs/`) and always stores `whole_repo = false`; `agentkb project add` passes no path. Indexing `spec/` and `AGENTS.md` therefore needs a code change or a registration with `path: ""`, and until then those pages carry front matter but are not in the library.
- Every maintained Markdown file starts with front matter: `type`, `title`, `description`, `tags`, `status`; `last_verified` where implementation is described; optional `supersedes`, `depends_on`, `links`.
- Types and statuses follow the list in the [documentation policy](../DOCUMENTATION.md#front-matter).
- Library references in `docs/` documents name paths under `docs/` (the library root is the repository, but library kinds resolve under `docs/`, as in `library_resolve`).

## Consequences

- New pages that miss front matter fail `scripts/check-docs.py`.
- The concept graph gains typed edges from front matter instead of only Markdown links.

## Constraints established

- Front matter is the machine-readable contract of the library; status text in the body must agree with `status`.
