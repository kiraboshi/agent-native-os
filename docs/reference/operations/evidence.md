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
**Last verified:** 2026-12-30 — audit commands, demo `report.json` rules and `evidence/*.txt` checked against `src/agentctl.py`, `src/agentosd.py`, `.gitignore` and the README "Demo path" and "Evidence" sections at `master` `8f99f7d`.

## Audit chains

Every session and cell record carries `seq`, `prev_hash` and `hash`; the controller mirrors session records to the host chain `runtime/audit/audit.jsonl`, which the broker's `broker_*` events are also appended to (the chain `--central` verifies).

```sh
./bin/agentctl audit verify --session <session>    # recompute one session's chain
./bin/agentctl audit verify --central              # the broker's chain
./bin/agentctl audit tail                          # follow the chain
```

`verify` reports the first broken record (`first_bad_seq`).

## Demo evidence

`agentctl demo --out evidence/demo-<name>` (default `evidence/demo-<session>-<timestamp>`; `scripts/run-demo.sh` runs create/start/demo) writes screenshots, an x11grab recording and `report.json`. The report is `ok: true` only when the browser steps verified and the four capture artifacts (`screen-recording.mp4`, `desktop-before.png`, `desktop-after.png`, `window-after.png`) exist and are non-empty; `missing_evidence` lists what is absent. Demo outputs (`evidence/*/`, `*.png`, `*.mp4`, `*.json`, `*.log` under `evidence/`) are gitignored; the small probe notes `evidence/*.txt` are kept in git (`bounded-denial.txt`, `bounded-refusals.txt`, `prototype-checks.txt`, `service-account-preflight.txt`).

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
