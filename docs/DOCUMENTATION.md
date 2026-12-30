---
type: policy
title: Documentation Framework
description: Rules for authoring, classifying, consuming and maintaining Agent Native OS documentation.
tags: [documentation, governance, policy, okf]
status: current
last_verified: 2026-12-30
---

# Documentation Framework

**Status:** Current documentation policy
**Last verified:** 2026-12-30 — rules, directory structure and check script.
**Decision:** [ADR-0001](adr/0001-documentation-as-context-architecture.md).

This document owns the rules for authoring, classifying, consuming and maintaining documentation. The [constitution](constitution.md) is the binding development standard; the [development governance framework](reference/development-governance.md) owns change classes, review thresholds and closure. The rules apply to humans, direct coding agents and platform workflows alike.

## Core Principle

Documentation is context engineering: author what source cannot reconstruct, especially intent, constraints, rejected alternatives and cross-boundary relationships. Derive inventories, internal API shapes, schemas and command options from their owners. A larger bundle is not a better one; a reader must be able to tell what governs a decision from what merely describes a past observation.

## Authority and Responsibility

Durability, authority and evidence are different properties. A durable research note can remain exploratory; a fresh implementation can violate an accepted constraint; a passing test proves only the behaviour it exercised.

| Artifact | Owns | Does not establish |
|---|---|---|
| [Constitution](constitution.md) | Kernel laws and amendment standard | Whether existing code complies |
| Accepted, applicable [ADRs](adr/README.md) | Decisions, rationale, constraints and explicit exceptions | Deployment or validation success |
| [Architecture](platform-architecture.md) | Durable direction and responsibility boundaries | A live service inventory or readiness |
| [Development governance](reference/development-governance.md) | Change classes, required artifact review and closure | Permission to bypass human decisions |
| Maintained reference contracts (`docs/reference/`) | Cross-boundary semantics for the named surface | Authority to revise an ADR |
| Onboarding and diagrams (`docs/onboarding/`, `docs/diagrams/`) | Navigation and structural/visual contract projections | Independent competing policy |
| `spec/` design contracts | The target design for a component (what it must be) | What is implemented; see the gap and status notes |
| `README.md`, `AGENTS.md`, skills | Entry points and working instructions | Policy |
| Code, `sandbox/config.py`, systemd units, `flake.nix` | Executable behaviour and exact configuration | Normative correctness merely because it is implemented |
| Tests and VM test classes | Executable acceptance criteria | Proof that a check ran or passed |
| Dated evidence, probe notes, reports | Evidence for a stated revision, environment and scope | Timeless health or new architectural authority |
| `docs/plans/`, `docs/notes/` | Proposed work and verified observations, by explicit status | Accepted direction without a linked decision |

Apply the constitution first, then the applicable accepted decisions and their explicit supersessions. Use maintained contracts to interpret the boundary. If a contract, intent statement or implementation conflicts with those authorities, record the conflict and seek the decision governance requires. Newer text does not win by date. Never rewrite intent to make a defect appear compliant.

## The Four Layers

Each maintained claim has one owner.

| Layer | Author | Where it belongs | Maintenance trigger |
|---|---|---|---|
| Intent | Purpose, non-negotiable properties and constraints | Constitution and architecture | Explicit approved change of direction |
| Decisions | Chosen alternatives, dependencies and consequences | `docs/adr/` | New decision, narrowing or supersession |
| Structure | Cross-boundary contracts, responsibility, sequence and lifecycle | Owning reference; onboarding; contract diagrams; `spec/` for the target design | Affected boundary or behaviour changes |
| Operations | Minimum procedure, preconditions, failure and rollback guidance, source pointers | `docs/reference/operations/` and guides | Command, environment, authority or recovery path changes |

Evidence is an output of these layers, not a fifth source of normative truth. Keep run IDs, timestamps, environment identity and limits in the evidence record; entry documents link to evidence instead of copying a green status.

## Directory Structure

The knowledge system indexes the **registered path of a project at the default branch** (`docs/` unless registered with another path) and treats every Markdown file there except `index.md` and `log.md` as a concept. Every maintained document in the repository carries OKF front matter (below) so a whole-repository registration (the ADR-0006 target) needs no rework.

| Location | Role |
|---|---|
| `README.md` | Human overview, quick start and the documentation map |
| `AGENTS.md` | Repository working instructions (git workflow, toolchain, safety) |
| `docs/constitution.md`, `docs/platform-architecture.md`, `docs/DOCUMENTATION.md` | Binding laws, durable direction, documentation policy |
| `docs/adr/` | Decision records; `README.md` indexes status and supersession |
| `docs/onboarding/` | First reading path and explanation |
| `docs/reference/` | Maintained contracts (broker, isolation, sandbox, cells, llmproxy, knowledge system, testing) and `operations/` runbooks |
| `docs/diagrams/` | Contract-bearing visual models (sequence, state, topology) |
| `docs/plans/` | Implementation plans; `docs/plans/drafts/` is exploration |
| `docs/reference/research/`, `docs/notes/` | Exploration and verified observations; not governing |
| `docs/archive/` | Retired documents with pointers to successors |
| `spec/` | Target design contracts for a component; status line states the implementation state |
| `evidence/` | Small human-written probe notes kept in git; demo outputs are gitignored |
| `docs/presentations/` | Human-facing communication; not agent governing context |

Do not add per-file inventories here. When introducing a directory, update the check script's classification in the same change.

## Front Matter

Every maintained Markdown file starts with YAML front matter so the knowledge service can index it as an OKF concept:

```yaml
---
type: reference            # one of the types below
title: Sandbox isolation model
description: One sentence for search results and the concept graph.
tags: [sandbox, qemu, unkernel, policy]
status: current            # current | proposed | draft | superseded | historical | evidence
last_verified: 2026-12-30  # required where the document describes implementation (scope in the body)
supersedes: [adr/0004]     # optional; library reference kind:path
depends_on: [adr/0002]     # optional
links:                     # optional typed library links (kind:path; kind is doc, decision, plan, evaluation)
  policy: [reference/sandbox]
---
```

Types: `constitution`, `policy`, `architecture`, `adr`, `reference`, `guide`, `onboarding`, `diagram`, `spec`, `plan`, `research`, `note`, `evaluation`, `evidence`, `archive`, `presentation`.

Library references (`doc:`, `decision:`, `plan:`, `evaluation:`) are resolved relative to the library root by the knowledge service (`ocaml/agentkb/lib/okf.ml`, `library_resolve`). They are written **repo-root-relative**, so they work unchanged under a whole-repository registration (the ADR-0006 target): `doc:docs/reference/sandbox`, `decision:docs/adr/0002-broker-as-sole-authority`. Under the current `docs/`-only registration a root-relative reference does not resolve until the project is registered with the whole repository; use relative Markdown links for any other link.

## Consumption Before Action

1. Start at [CONTEXT.md](../CONTEXT.md), select the affected boundary and read its governing decision and maintained contract. Retrieve relevant diagrams and operational preconditions when the change crosses components.
2. Identify the checkout and revision, and any uncommitted edits. The knowledge library indexes the default branch: a worktree edit is current in the checkout, not in the library, until it merges. Treat library freshness as unknown unless the manifest revision matches.
3. Separate accepted constraints, proposed direction, observed behaviour and unproved claims. Search snippets and summaries are pointers, not substitutes for the load-bearing sections.
4. Record the small governing set in the work or review record. If a governing dependency changes while work is underway, reread it and reassess.

Direct file reading is valid. A workflow that requires an executable gate must still respect its fail-closed behaviour.

## Maintaining Current Documents

The contributor changing a boundary owns reconciliation of its documents in the same change: the changed owner and its independently consumed projections. A future stocktake does not discharge that obligation.

For each affected artifact, record one disposition: updated; reviewed unchanged with a reason; superseded with a successor; or unresolved with an owner and the required evidence or decision. Check incoming links when moving files or headings; keep a compatibility pointer when a stable entry point is consumed elsewhere.

### Freshness and Verification

Use `status` to separate current, proposed, draft, superseded and historical documents. Where a document describes implementation, `last_verified` names the date; the body names the scope and cites the source, test, evidence or review record. Changing wording does not reverify a subsystem; preserve older dates when only a bounded portion was checked. Time alone does not renew a claim. For live readiness include the target, observation time and validity; absent or expired evidence is unknown, not healthy. A merge is not deployment proof.

### Maintaining CONTEXT.md

Keep only a system paragraph, compact invariant reminders, boundary owners, selected decision routes and evidence pointers. No service counts, package trees, ports or copied API flows. An accepted decision that changes a boundary updates the route; the decision text stays in its owner.

### Maintaining References, Onboarding and Diagrams

Update the owning reference first, then the onboarding explanation and the diagram; link instead of repeating option lists and source-derived inventories. A diagram that encodes cross-boundary ordering, state, authority or cleanup is a contract-bearing projection and is reconciled in the same change. `spec/` documents keep a status line that says what is implemented; the gap analysis in `docs/notes/` records the difference.

### Maintaining ADRs

Preserve accepted reasoning. Change a decision through a new ADR or an explicit, reviewed amendment; do not silently rewrite the outcome. Add each ADR to [the index](adr/README.md) with the same status as its own `status` field, and to the domain map where one exists. Status annotations may be updated to point to a successor while preserving the original reasoning. Accepted does not mean implemented; implemented does not mean live-proved.

### Plans, Research, Notes and Evidence

Retain dated research and notes as written; promote a reusable conclusion into its owning decision or reference, with a source link. Drafts state the unresolved decision. Completed plans link the delivered change and remaining limits. A draft realised in an ADR receives a dated pointer. Evidence notes keep their run time, host and revision.

## Maintenance Closure

Close a documentation repair only when the owning claim, affected projections and consumers are reconciled. Review recurring drift by cause: stale index rows, contradictory owners, failed evidence or boundary violations. Counts of documents edited or checks passed are activity, not improvement. Changes to the criteria used to judge a repair require separate review; a repair must not certify itself by weakening its criterion.

## Executable Check

`scripts/check-docs.py` (run it with `python3 scripts/check-docs.py`, `--root DIR` to check another tree) fails when:

- a maintained Markdown file lacks OKF front matter (`type`, `title`, `description`, `tags`, `status`) or uses an unknown type or status;
- a document in `docs/reference/` or `docs/onboarding/`, or a document whose `status` is `current`, describes implementation without `last_verified`;
- an ADR file has no index row, the index row status differs from the file's `status`, an ADR number is duplicated or skipped, or an ADR heading does not start `# ADR-NNN`;
- a relative link or a `doc:`/`decision:`/`plan:`/`evaluation:` library reference in a maintained file does not resolve;
- a maintained file contains an absolute `/Users/` or `/home/` path.

The check is structural. Passing it is not approval and does not prove a claim is true.

## Decision: Should I Write This?

Author durable intent, reasoning or an independently consumed boundary contract. Link to executable definitions for types, flags, env vars and schemas. Preserve irreconstructible preconditions and recovery decisions. Before adding a file, identify its consumer, owner, invalidation trigger and the existing document it replaces or extends. If no distinct responsibility remains, consolidate into that owner.
