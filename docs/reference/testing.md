---
type: reference
title: Testing and evidence
description: What can be tested hermetically, what needs the QEMU test VM, and what evidence must record.
tags: [reference, testing, evidence, qemu, vm]
status: current
last_verified: 2026-12-30
---

# Testing and evidence

**Status:** Current contract
**Last verified:** 2026-12-30 — test files, classes and commands checked against `sandbox/test_*.py`, `src/test_agentctl_*.py`, `ocaml/*/test/`, `dsh/plugins/*/package.json`, `scripts/test-shared-vhost-vm.sh` and `scripts/check-docs.py` at `master` `8f99f7d`; tests were not re-run.

## Tiers

| Tier | Runs | Where |
|---|---|---|
| Policy unit tests | `sandbox/test_policy.py`, `sandbox/test_config.py` (run from `sandbox/` with `python3 -m unittest`, which imports `config.py`: `validate`, `qemu-argv`, `display-plan`, `policy`, system-tree mount guard); `sandbox/mount_e2e.sh` is a separate 9p mount e2e that needs node/QEMU | host, no privileges |
| Controller and cell unit tests | `src/test_agentctl_policy.py`, `src/test_agentctl_cell.py` (`python3 -m unittest`; the VM classes in `test_agentctl_cell.py` skip without a reachable VM) | host, no privileges |
| OCaml tests | `dune runtest` in `ocaml/agentkb` (unit suites plus `test_live_pg`, a throwaway-cluster contract that skips without PostgreSQL binaries and skips the bm25 test without `pg_textsearch`), `ocaml/llmproxy` (`test_proxy`) | host |
| Plugin tests | `node --test` from the plugin directory (`npm test` in `dsh-knowledge`, `dsh-sandbox-agentos`, `dsh-xmpp-wake`; `dsh-sandbox-isolation-prompt` has no tests) | host, scratch `DSH_HOME` |
| Documentation check | `python3 scripts/check-docs.py` | host |
| VM tests | shared-vhost e2e, tier-2 `cell provision`, quota module: `scripts/test-shared-vhost-vm.sh` (`SharedVhostVmTests`, `Tier2VmTests`, `SharedVhostQuotaVmTests`) | QEMU test VM (prosody, bubblewrap, nftables in its `nix-install` snapshot); the script restores the `nix-install` snapshot when the VM is unreachable, runs the three classes, and stops the VM again unless it was already running or `--keep-running`; the classes skip without a reachable VM |
| Live evidence | demo runs, probes | a named host and revision; recorded in `evidence/` |

## Rules

- Never touch the live desktop (`:0`) or the live DSH profile for tests. Use a scratch `DSH_HOME` (`.dsh-dev`) and a scratch profile, and destroy any broker session created for a smoke test.
- Privileged or live checks run on the host-local QEMU test VM, not on the user's desktop.
- Tests cover allow and deny paths ([constitution](../constitution.md#validation-standard)).

## Evidence

A claim about behaviour is proved by a run whose revision, environment and time are recorded. Evidence notes live in `evidence/*.txt` (small, human-written); demo outputs (screenshots, recordings, `report.json`) are gitignored. See the [evidence runbook](operations/evidence.md).

## Related

[Development governance](development-governance.md) · [Controller](controller.md) · [Cell gap analysis](../notes/cell-spec-gap.md)
