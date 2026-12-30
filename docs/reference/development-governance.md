---
type: reference
title: Development Governance Framework
description: Change classes, artifact obligations, review boundaries and closure for Agent Native OS changes.
tags: [governance, review, change-classes, closure]
status: current
last_verified: 2026-12-30
---

# Development Governance Framework

**Status:** Current
**Last verified:** 2026-12-30 — change classes, obligations and closure.
**Implements:** [constitution](../constitution.md); artifact authority is owned by the [documentation policy](../DOCUMENTATION.md).

This framework defines how a change is classified, which artifacts it must reconcile, who reviews it, and when it is closed. It applies equally to direct work by humans, coding agents, and platform workflows.

## 1. Change Classes

| Class | Examples | Review boundary | Required evidence |
|---|---|---|---|
| **D0 — editorial** | wording, links, typos in non-normative text | PR, author self-review; `check-docs.py` | none beyond the check |
| **D1 — documentation of existing behaviour** | reference, onboarding, diagram, `CONTEXT.md` route reconciled to code that is already merged | PR; one reviewer confirms claims against source at the PR revision | source pointers, `last_verified` date and scope |
| **C1 — code within a contract** | bug fix, test, refactor that keeps the contract | PR with the tests that prove it | focused test output (revision, command) |
| **C2 — contract change** | new or changed command, flag, env var, state field, systemd unit, grant kind, policy key, port allocation, schema | PR; the owning reference, onboarding and diagram are reconciled in the same PR; the author names the governing ADR or writes one | tests for allow and deny paths; evidence for live-dependent behaviour |
| **C3 — decision or authority change** | new or changed primitive, isolation guarantee, authority model, toolchain model, constitution law | PR + human architecture review + ADR | ADR with context, decision, consequences, constraints established; validation plan |
| **C4 — privileged or live change** | provisioning scripts that run as root, broker units, live host state, releases | PR + human review; executed by the owner in a named environment | revision, environment, observation time and result recorded in `evidence/` or a report |

When a change fits more than one class, apply the highest. A C2 change that turns out to need a C3 decision stops and records the open decision rather than proceeding on implementation alone.

## 2. Artifact Obligations

For every class at C1 and above, inspect each affected owner and projection and record one disposition per artifact (see [maintaining current documents](../DOCUMENTATION.md#maintaining-current-documents)):

- the owning reference in `docs/reference/` (or the `spec/` contract when the change is to the target design);
- `docs/onboarding/` explanations that route readers to it;
- contract-bearing diagrams in `docs/diagrams/`;
- `CONTEXT.md` routes if a boundary, owner or decision route changed;
- an ADR if the change is C3, plus its [index](../adr/README.md) row and the [domain map](../onboarding/08-adr-index.md);
- the `spec/` status line and the gap analysis in `docs/notes/` when implementation moves toward or away from the spec;
- skills under `.agents/skills/`, `skills/` and `dsh/plugins/*/skills/` that are independently consumed;
- the front matter `status` and `last_verified` of each touched document.

Run `python3 scripts/check-docs.py` before requesting review. A structural pass is not owner approval.

## 3. Development Lifecycle

1. **Frame.** Select the governing set starting from `CONTEXT.md`: constitution, applicable ADRs, owning references, diagrams, operational preconditions. Classify the change.
2. **Design.** For C2 and above, name the primitive path and the compilation story (constitution). For C3, draft the ADR first.
3. **Implement.** Keep code, tests and reconciled documents in one PR. Preserve unrelated changes.
4. **Validate.** Run the focused tests for the changed boundary and record the command and result. Live-dependent behaviour needs evidence from a named environment.
5. **Review.** The reviewer checks the changed owner, its projections and the evidence against the class threshold.
6. **Close.** A change is closed when its owners, projections and consumers are reconciled and evidence is recorded. A successful agent turn, a green check or a merged PR is not closure by itself. A handoff records recipient, contract, return condition and evidence, and stays open until the return is checked or a human explicitly accepts the remainder.

## 4. Work Record

A PR description or work record states: the class; the governing artifacts read; the artifact dispositions; the validation run; and the open obligations (stale consumers, missing evidence, required human decisions). For C2 and above it also states what the change does **not** prove.

## 5. Review Boundaries

| Boundary | When | Meaning |
|---|---|---|
| author self-review | D0 | check script passes |
| one reviewer | D1, C1 | claims checked against source; tests run |
| contract review | C2 | owner and projections reconciled; negative tests present |
| human architecture review | C3 | ADR accepted by the owner before or with merge |
| owner execution | C4 | privileged or live steps run by the owner, recorded with revision, environment and time |

An agent's confidence or a passing test does not lower a boundary.

## 6. Maintenance and Consumption Closure

- A document that describes implementation is reverified when its owning contract, source behaviour, environment or evidence dependency changes — not by the passage of time.
- A claim about live state names the target, observation time and validity; absent or expired evidence is unknown.
- Recurring drift is reviewed by cause (for example a stale ADR index row or an unverified reference), not by counting edited documents.
- Changes to the criteria used to judge a repair (this framework, the documentation policy, `scripts/check-docs.py`) require a PR at class C3 and must not be made by the repair they judge.
