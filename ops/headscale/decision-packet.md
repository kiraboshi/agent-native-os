# Headscale agentic ops team — decision packet

Date: 2027-01-02. Branch `lead-headscale-ops-team` (commit `ec58992`), worktree
`.agents/worktrees/lead-headscale-ops-team`. Re-read from the committed tree on
this date.

## Verified state (2026-12-31 → 2027-01-02)

- **Branch:** `lead-headscale-ops-team` @ `ec58992` — 65 files under `ops/headscale/`
  (6-role Agent System DSL v1 team, 7 SKILL.md playbooks, stdlib guardrail scripts,
  wrappers, runbooks, examples, bundle). Worktree clean, **not pushed**; no remote
  branch exists. Merges cleanly into current `origin/master` (`fd382f0`) — no
  conflicts (306 commits behind, all in unrelated areas).
- **Tests (re-run 2027-01-02):**
  - `test_offline.py` — 26 tests OK.
  - `test_wrappers.py` — 3 tests OK.
  - `test_runtime_bundle.mjs` — 1/1 pass (in-process DSH mount, scripted adapter).
  - `agent-dsl validate` → `{"ok":true,"errors":[]}`; `build --check` → up to date.
  - `test_real_binaries.py` (7 suites, 0.29.9 + 0.30.0-beta.1) was NOT re-run here
    (binaries not present in `/tmp` anymore); it was run at commit time and is
    skipped unless `--real-binaries-dir`/`--fetch-test-binaries` is passed.
- **Headscale versions:** `v0.29.9` (stable) and `v0.30.0-beta.1` were both
  downloaded from official releases, SHA-256 verified against `checksums.txt`,
  and exercised directly on this machine. No Headscale binary or service is
  installed on the host now.
- **Open questions from the prior session** are still unanswered (below).
- **Merge-queue design thread (updated while this packet was being written):**
  `docs/plans/mq-and-deployment-policies-design.md` in worktree
  `.agents/worktrees/sg-ff91cd73-b71381` (branch `lead/mq-ci-policy`) now has
  **D1–D4 locked in the doc** (`50251be`, `5d6d730`, `f00958a`). The user also
  answered **D5: defaults** at 2027-01-02 04:53 (session record seq 2610); the
  MQ session is mid-recording of D5, so D5 is **not yet in the file**. Next
  walkthrough question is D6. So the "waiting on D4" premise is stale — D4 is
  recorded; D5 is answered but unrecorded. None of D1–D5 touches Headscale.

## Decision 1 — Target version

**Question:** run Headscale `0.29.9` stable now with a rehearsed 0.30 path, or
target `0.30.0-beta.1` in a staging lab first?

**Recommended default:** **`0.29.9` stable in production; 0.30 only in an
isolated staging lab.** All scripts already handle both versions (version-aware
`hs_ctl.sh`, 0.29 configtest vs 0.30 offline `check all`, distinct example
configs and systemd drop-in).

**Consequence:** production stays on the released minor; the upgrade runbook
(`runbooks/upgrade.md`) is the rehearsed path when 0.30 goes stable. Choosing
0.30 beta first means running a beta coordination server in front of the
tailnet — acceptable only in the disposable lab, not for live nodes.

## Decision 2 — Approval mode

**Question:** `ci-gated` (GitHub `environment: production` human approval) or
`local-wrapper` (Ed25519 human-signed approval gate)?

**Recommended default:** **Mode A `ci-gated` via GitHub Environment `production`
approval**, with Mode B `local-wrapper` (OpenSSL Ed25519 signature +
machine-id/expiry/flock replay ledger) as the fallback for an on-prem host
without GitHub.

**Consequence:** Mode A gives an auditable approval trail and keeps the
private key out of the host; it requires GitHub repo/environment setup and
works best with the merge-queue work (D1–D5) landing first. Mode B has no
GitHub dependency but the human key lives on the operator's machine, so the
key is the sole boundary.

## Decision 3 — What may be touched now

**Question:** (a) push branch + open PR, and/or (b) isolated scratch-`DSH_HOME`
smoke run of `hs-ops-lead` + `release-scout` release-intel check?

**Recommended default:** **both, in this order:** push `lead-headscale-ops-team`
and open a PR against `master` (a PR only — no merge, no GitHub settings
writes), then run the scratch-`DSH_HOME` smoke run (temp dir, symlinked bundle,
no `~/.dsh` edits, no services restarted, no Headscale install).

**Consequence:** the PR makes the work reviewable without touching prod; the
smoke run proves the presets mount in a scratch profile. Neither installs
Headscale, edits `~/.dsh`, or restarts anything. If the PR is deferred instead,
the branch stays local and unpushed and the smoke run is the only step.

## Not decided here (separate thread)

Merge-queue/deployment-policy **D5 is answered but not yet recorded** in
`docs/plans/mq-and-deployment-policies-design.md`; **D6** (binary cache /
release bundle caching for QEMU batch guests) is the next walkthrough question.
This packet does not change those decisions.
