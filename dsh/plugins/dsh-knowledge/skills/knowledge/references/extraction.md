---
type: reference
title: knowledge skill — extraction
description: How knowledge is extracted and written back (plugin copy).
tags: [dsh, knowledge, skill]
status: current
last_verified: 2026-12-30
---

# Extracting knowledge

Lookup answers a question; extraction leaves something behind that a later
agent can trust. Use this checklist when a task produces a claim worth
keeping, or when the user asks what we learned.

## 1. Decide the kind

| Kind | Write it when | Path |
|---|---|---|
| Plan | intent: what we will do and why | `docs/plans/<slug>.md` |
| Decision | a binding choice, with its scope | `docs/decisions/<YYYY-MM-DD>-<slug>.md` |
| Evaluation | a measured result, with numbers | `docs/evaluations/<YYYY-MM-DD>-<slug>.md` |
| Guide / method | how to do something, reusable | `docs/guides/`, `docs/methods/` |

If it is none of these, it is probably not worth writing.

## 2. Keep the claim with its evidence

- The claim in one sentence, in the present tense.
- The number, fact or observation it rests on.
- The source `contentRef` (pinned) it came from, and the date.
- What would supersede it.

Drop process narration ("I'll look at…"), tool logs, diffs and superseded
drafts. A summary of a session is not a decision record; it is an input.

## 3. Memory is input, not output

Extract from a turn, then write to the library through a Git PR
(`writing-back.md`). Cite the turn as `thread:<id>#turn-<n>` when it is the
evidence, but the decision's authority is the library page you write. Never
present a session statement as a settled decision.

## 4. State scope and status

- What the decision binds (which component, which team, until when).
- Its status (`proposed`, `accepted`, `superseded`) and the date.
- If it replaces an earlier page, link it with `supersedes` so the graph
  and backlinks show the chain.

## 5. Say what is missing

An unanswered question is a useful output: write "open question: …" rather
than guessing. If the library and memory disagree, record the conflict and
which one you followed (the library wins until a new decision says
otherwise).

## 6. Check before writing

- Does a page already say this? Search first; update it rather than
  duplicating.
- Is the claim backed by a library page or a measurement, not only a turn?
- No credentials, secrets or personal data in the page or the turn.
