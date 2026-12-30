---
type: adr
title: "ADR-0001: Documentation as context architecture"
description: Adopt the four-layer documentation framework, OKF front matter and a structural documentation check.
tags: [adr, documentation, governance, okf]
status: accepted
date: 2026-12-30
links:
  policy: [decision:docs/adr/0006-okf-front-matter-for-library]
---

# ADR-0001: Documentation as context architecture

**Status:** Accepted
**Date:** 2026-12-30
**Confidence:** firm
**Depends-on:** none
**Constraints-established:** Each maintained claim has one owner across four layers (intent, decisions, structure, operations); evidence is not a source of truth; entry points and search results are projections; the documentation check enforces structure but is not approval.
**Supersedes:** none

## Context

The repository's knowledge grew in the README (850+ lines), in `spec/` documents with their own status lines, in dated research notes and in the knowledge service, which indexes a registered path at the default branch (`docs/` by default) and treats every Markdown file as an OKF concept. There was no policy saying which document owns which claim, how a decision is recorded, or what must be reconciled when a boundary changes. Agents and humans had no shared route from a change to its governing artifacts.

## Decision

Adopt the Arboretum-style documentation framework adapted to this repository:

1. A [constitution](../constitution.md) with kernel laws and an amendment standard.
2. A [documentation policy](../DOCUMENTATION.md) with the four layers, authority table, directory structure, front-matter rules, freshness and maintenance obligations.
3. A [development governance framework](../reference/development-governance.md) with change classes, artifact obligations, review boundaries and closure.
4. ADRs in `docs/adr/` with an index and a domain map.
5. `CONTEXT.md` as the compact change-context route, and an onboarding reading path.
6. `scripts/check-docs.py` as a structural gate for front matter, index consistency, links and library references.

## Consequences

- Easier: a change can find its governing set; the knowledge service gets typed concepts and edges from front matter; stale indexes and broken references fail a check.
- Harder: every boundary change carries document reconciliation and a review class; every maintained page needs front matter.
- The check is structural only; semantic accuracy remains the reviewer's job.

## Constraints established

- New policy documents belong to one layer and one owner; overviews link instead of duplicating.
- Criteria used to judge repairs (policy, check script) change only by an ADR-level review.
