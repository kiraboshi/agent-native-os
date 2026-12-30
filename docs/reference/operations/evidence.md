---
type: guide
title: Evidence and audit runbook
description: Producing, verifying and recording evidence for a revision, environment and time.
tags: [operations, evidence, audit, demo, report]
status: current
last_verified: 2026-12-30
---

# Evidence and audit runbook

**Status:** Current procedure
**Last verified:** 2026-12-30 — commands against the README "Demo path" and "Evidence" sections at `master` `8f99f7d`.

## Audit chains

Every session and cell record carries `seq`, `prev_hash` and `hash`; the controller mirrors them to `runtime/audit/audit.jsonl` and the broker to its central chain.

```sh
./bin/agentctl audit verify --session <session>    # recompute one session's chain
./bin/agentctl audit verify --central              # the broker's chain
./bin/agentctl audit tail                          # follow the chain
```

`verify` reports the first broken record.

## Demo evidence

`agentctl demo --out evidence/demo-<name>` (or `scripts/run-demo.sh`) writes screenshots, an x11grab recording and `report.json`. The report is `ok: true` only when the browser steps verified and the four capture artifacts exist and are non-empty; `missing_evidence` lists what is absent. Demo outputs are gitignored; the small probe notes `evidence/*.txt` are kept in git.

## What an evidence record must contain

- revision (commit) and checkout;
- environment (host, tier: same-UID, service account, broker, cell, VM);
- observation time;
- the command and the observed result;
- limits and gaps (what was not exercised).

## Evidence is not authority

A passing run proves only the behaviour it exercised, for that revision and environment. It does not renew a document's verification, and it is not a new decision ([documentation policy](../../DOCUMENTATION.md#authority-and-responsibility)).

## Related

[Testing](../testing.md) · [Controller](../controller.md)
