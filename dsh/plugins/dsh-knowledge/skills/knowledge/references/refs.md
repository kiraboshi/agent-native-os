---
type: reference
title: knowledge skill — references
description: Reference syntax for the knowledge skill (plugin copy).
tags: [dsh, knowledge, skill]
status: current
last_verified: 2026-12-30
---

# References and handles

A reference in text is one of a **handle** (short form) or a **ref**
(transport URI). The service emits `agentos://` and accepts `decodex://` as
an input alias (the two spellings name the same reference).

## Forms

| Form | Example | Notes |
|---|---|---|
| Knowledge URI | `agentos://knowledge/<kb>/pages/<path>[~sha256:<hex>][#anchor]` | Emitted form. `<path>` is the page path inside the base, e.g. `plans/project-library.md`. |
| Knowledge short ref | `<kb>:<path>[~sha256:<hex>][#anchor]` | e.g. `agent-native-os:plans/project-library.md#design-principles`. Split at the first `:`. |
| Kind handle | `plan:<slug>`, `decision:<slug>`, `evaluation:<slug>`, `doc:<slug>`, `method:<slug>` | Resolves to the kind's directory in the project's library (`docs/plans/<slug>.md`, …). Optional `@<commit>` revision and `~sha256:` pin. |
| Memory turn URI | `agentos://memory/<base>/threads/<id>/turn-<n>[~sha256:<hex>]` | Turn as a path segment, never a fragment. `decodex://memory/…` input is normalised to `agentos://memory/…` on output. |
| Thread handle | `thread:<thread-id>` or `thread:<thread-id>#turn-<n>` | A bare thread lists its turns; `#turn-<n>` reads one turn. |
| Requirement id | `FR-…`, `INV-…` | Resolved against the governing specification. |
| Record kinds | `card:`, `work:`, `attempt:`, `run:`, `exception:`, `pr:` | Recognised, not served (`record-not-served`). |

The token before the colon is matched against the closed kind set first;
anything else is a knowledge base name. `@<remote>` (remotes are deferred in
v1) uses the last `@`. Anchors are heading anchors: lowercase letters,
digits and `-`, duplicates suffixed `-1`, `-2`, …

## The content pin

`~sha256:<64 lowercase hex>` directly before `#anchor` or at the end pins the
exact bytes:

- On a page ref it pins the page bytes; on a section ref (`#anchor`) it pins
  the section bytes (from the heading to the next heading of the same or
  higher level).
- On a memory ref it pins the stored turn record (after redaction and bounds).
- A pinned read returns exactly the cited content or **fails closed**:
  - `superseded` (HTTP 409): the ref now holds other content; the error names
    the current address (`… now holds other content (cited ~X; current is ~Y)`).
  - `unavailable` (HTTP 404): the cited bytes can no longer be produced
    (history rewritten, past retention).
- An unpinned ref is navigation and means the **current** content. It is not
  provenance.

## Result fields

Tool results carry (on hits, reads and resolution reports):

| Field | Meaning |
|---|---|
| `ref` | Canonical reference of the hit/page/turn (current content). |
| `contentRef` | The ref pinned with `~sha256:<hex>` to the cited unit (section if anchored, else page; turn for memory). **Cite this** for evidence, decisions and provenance. |
| `contentAddress` | `sha256:<hex>` of the page (or turn) bytes. |
| `sectionAddress` | `sha256:<hex>` of the section bytes, when an anchor is given. |
| `handle` | Canonical short form (`plan:x`, `thread:<id>#turn-2`, `<kb>:<path>`); never carries a scheme. |
| `class` | `knowledge` or `memory`. |
| `authority` | `plan`, `decision`, `evaluation`, `guide`, `method`, `normative` for libraries; `memory` for memory. The service never decides authority; the document kind does. |
| `base`, `generation` | Base name and index generation the result was read from. |

Resolution failures use named reasons: `not-found`, `out-of-scope`,
`superseded`, `unavailable`, `revision-not-found`, `ambiguous-thread`,
`ambiguous-prefix`, `record-not-served`, `forbidden`, `memory-not-permitted`,
`untracked-only`.

## Memory handles

Memory is history, not knowledge: the central `sessions` base holds past
session turns, personal and provisional. Search memory only when the user
asks about past sessions or history is explicitly relevant — the service
never includes memory in an ambient search (`knowledge_search_all` includes
it only with `boundaryType: "personal"` or `sourceMode: "session"`). Cite a
turn by its `thread:<id>#turn-<n>` handle or `contentRef`, and confirm
anything you rely on against the library or the source.

## Errors

HTTP errors use one envelope:
`{"error":{"message":"…","type":"kb_error","code":"…"}}` with a stable
`code` (`not_found`, `capability_required`, `superseded`, `unavailable`,
`missing_key`, `unknown_key`, `key_revoked`, `bad_reference`, `not_ready`,
`unreachable`, `internal`, …). A missing memory capability is
`capability_required` (403), never "not found".
