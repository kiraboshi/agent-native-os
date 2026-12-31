---
name: hs-maintenance-playbook
description: Shared operating contract for the Headscale maintenance team — boundaries, secret hygiene, work-order envelopes, human gates, and deterministic triggers. Load for every task.
---

# Headscale Maintenance Team — Shared Playbook

## 1. Why this team exists (and what it must never do)

Headscale is a single Go coordinator process with a single-writer SQLite database, a Noise keypair, a config
file, and (in our standard) a git-tracked HuJSON policy file. Data-plane WireGuard tunnels are end-to-end
encrypted and continue flowing between peers using cached netmaps when the coordinator is unreachable.
What breaks when the coordinator is mismanaged is **control-plane trust**: new joins, key rotation,
revocation, route/tag/policy updates — or worse, an unnoticed allow-all policy or an unrecoverable
irreversible DB migration.

Two hard truths drive every rule in this bundle:

1. **Agent presets are NOT sandboxes.** `agent-dsl` tool allowlists only filter tool names. An agent with
   `bash` has every OS permission of the Unix user it runs as. Real isolation comes from:
   - separate Unix accounts (`headscale` runs the server with state dir `0750` and `UMask=0077`; agents run
     as unprivileged `hsops-*` users with **no write access** to `/etc/headscale` or `/var/lib/headscale`);
   - **root-owned, read-only scripts** at `$HS_OPS_HOME` (agents can execute but never edit `hs_ctl.sh`,
     `approval_gate.py`, or wrappers);
   - **human-held Ed25519 signing keys** (never on the server, never readable by agents) verified by
     `approval_gate.py`, or **GitHub Environment `production` required-reviewer approvals** in GitHub's UI
     (outside LLM reach);
   - narrow `sudoers` rules pointing ONLY to root-owned wrapper paths (`/usr/local/libexec/hs-ops/*.sh`).
2. **The maintenance plane must not depend on the control plane it maintains.**
   Never access the Headscale VPS *only* through the tailnet coordinated by that Headscale server. Before
   any risky action, confirm an independent path exists: VPS provider serial/web console (out-of-band) or
   ordinary key-only `sshd` on the VPS public/management IP restricted by firewall (break-glass user), not
   `tailscale ssh` over the Headscale tailnet (if ACLs or headscale break, tailnet SSH breaks with it).

## 2. Canonical paths and environment

- `HS_OPS_HOME` — directory containing `scripts/`, `examples/`, `runbooks/` (production install:
  `/opt/headscale-ops`, owned `root:root`, directories `0755`, files `0644`/`0755`, **never writable by
  `hsops-*` users**). Always use `"${HS_OPS_HOME:-/opt/headscale-ops}/scripts/..."`.
- `HS_OPS_STATE` — agent-writable state root for evidence (`/var/lib/hs-ops-state` or task-specified
  workspace dir, mode `0750`/`0700`). Write plans, unsigned manifest drafts, and reports **only** inside
  your assigned evidence/run directory under this root (or the worktree path given in your task).
- Production paths **off-limits to direct agent writes**:
  - `/etc/headscale/` (`config.yaml`, `policy.hujson`)
  - `/var/lib/headscale/` (`db.sqlite`, `db.sqlite-wal`, `noise_private.key`, `derp_server_private.key`, `cache/`)
  - systemd unit files, `/usr/bin/headscale`, `/opt/headscale/` symlinks, `sudoers`, and `$HS_OPS_HOME` scripts.
- Local CLI socket `/run/headscale/headscale.sock` (upstream `unix_socket_permission: "0770"` under `0750`
  `/run/headscale` owned `headscale:headscale`) is a full-power local admin socket: anyone who can reach it
  can create auth keys, delete nodes, and change tags. Do **not** put agents in the `headscale` group for
  general access. Agents use `hs_ctl.sh` read/validate verbs via a narrow wrapper or staging configs only.

## 3. Secret & metadata hygiene (strict)

Never read into context, print, or write into manifests/reports/prompts:
- `noise_private.key` or `derp_server_private.key` contents;
- `preauthkey` / `auth keys create` / API key secret strings (`tskey-...`, `hskey-...` secret parts);
- OIDC `client_secret` values or `~/.dsh/.credentials.yaml` or any credentials file;
- raw `headscale nodes list -o json` output (contains `machine_key`/`node_key`/`disco_key` or camelCase equivalents).

Use instead:
- `"$HS_OPS_HOME/scripts/hs_ctl.sh" nodes-summary` — bounded counts + names (keys and IPs stripped).
- `"$HS_OPS_HOME/scripts/hs_ctl.sh" live-policy-check --file <expected_policy>` — proves an explicit policy
  is loaded and matches the reviewed file (`/health` 200 alone does **NOT** prove policy is loaded).
- Inventory export JSON produced by the root backup/monitor service containing counts, versions, tag names,
  key IDs/prefixes only, and **expiry timestamps** (never secret material).

## 4. Work-order contract (`lead` → subagents)

Every delegated task prompt must be self-contained and include:
1. `work_order_id` and `kind`: one of `release-intel`, `policy-change`, `upgrade`, `incident-triage`.
2. `evidence_dir`: absolute path under `$HS_OPS_STATE` (or task worktree) where inputs/outputs live.
3. `target_series`: `0.29` or `0.30` (callers must never guess; `hs_ctl.sh series` detects and fails closed
   on unknown future series).
4. Exact input paths (candidate binary path, policy file path, config file path, backup manifest path).
5. Explicit scope boundary: `read-only`, `staging-tempdir-only`, `repo-worktree-only`, or `ci-gated-prod`.
6. Expected deliverable format and filenames.

Return/handoff JSON conventions:
- Every script in `$HS_OPS_HOME/scripts/` prints JSON on stdout and uses exit codes consistently:
  `0` = pass/ok, `1` = check failed / rejected, `2` = IO/parse/internal error, `64` = bad usage,
  `3` = unsupported Headscale series (fail closed).
- `verifier` and `release-scout` have **no `write` tool**: they return their structured JSON/markdown report
  in their final message; `lead` persists it verbatim to `$evidence_dir` (`verdict.json`, `release-digest.md`).

Standard evidence directory layout (owned by `lead`):
```
<evidence_dir>/
  work-order.json              # intake envelope (no secrets)
  release-digest.md            # from release-scout
  release-manifest.json        # canonical hs-ops-change/v1 manifest (signed externally)
  release-manifest.sig         # human OpenSSL Ed25519 signature bytes
  plan.md                      # ordered runbook steps + rollback triggers
  policy-lint.json             # hs_policy_lint.py output
  config-lint.json             # hs_config_lint.py output
  rehearsal-report.json        # migration-engineer isolated test results
  backup-create.json           # hs_backup.py create result (manifest_sha256)
  approval-verify.json         # gate verdict (or CI approval reference URL)
  apply-log.txt                # operator wrapper stdout/stderr log (redacted check)
  verdict.json                 # verifier independent pass/fail/degraded verdict
  restore-drill-report.json    # weekly restore drill results
```

## 5. Human approval gate model (`hs-ops-change/v1`)

Canonical manifest fields (all bound by the signature — changing any byte invalidates signature):
- `schema_version`: `"hs-ops-change/v1"`
- `operation`: `"upgrade" | "rollback" | "policy-sync" | "restart"`
- `target_version`: exact semver tag like `"v0.29.10"` (or `"none"` for policy-only sync)
- `binary_sha256`: 64-hex SHA-256 of staged binary (`""` when no binary change)
- `policy_sha256`: 64-hex SHA-256 of exact policy file to apply (`""` if not changing policy)
- `backup_manifest_sha256`: 64-hex SHA-256 of verified pre-change backup `manifest.json` (required for
  `upgrade` and `rollback`)
- `host_id_sha256`: output of `approval_gate.py fingerprint-host` on the target host (binds to `/etc/machine-id`)
- `issued_at`, `expires_at`: RFC3339 UTC timestamps; gate enforces short TTL (default ≤1h) and age
- `run_id`: random 16+ hex string; recorded in an `flock`-protected JSONL replay ledger on first successful use

Two execution modes:
- **`ci-gated` (recommended default):** PR to infra repo merges scripts/config/policy/manifests → human
  merges (and approves GitHub Actions `environment: production` deployment in browser). Runner verifies
  `approval_gate.py` signature + hashes, takes fresh pre-upgrade online backup, deploys atomically, and
  runs smoke gates. Agents open PRs and dispatch workflows; **only humans approve deployments**.
- **`local-wrapper` (on-prem without GitHub):** `operator` runs `sudo -n /usr/local/libexec/hs-ops/apply-release.sh ...`
  or `apply-policy.sh ...`. Root wrapper verifies signature + replay ledger via `approval_gate.py verify --mark-consumed`
  (strict root-owned permissions on pubkey and ledger) before touching anything. Agent runs on the machine
  with no write access to pubkey, ledger, scripts, or config — only `bash` to invoke wrapper commands.

## 6. Deterministic automation vs LLM judgment (do not use LLMs for polling)

Never run an LLM loop checking `/health` every 30–60s — it is slow, costly, non-deterministic, and prone to
hallucinated restarts. Use deterministic systemd timers on the VPS to collect signals and wake an agent
only on anomaly or schedule:

| Cadence / trigger | Deterministic layer (always-on scripts) | Agent action when woken |
|---|---|---|
| Every 2–5 min (systemd timer) | `hs_ctl.sh health` + `systemctl is-active` / `ExecMainStatus` + disk space on `/var/lib` + TLS cert days-to-expiry + `live-policy-check` (policy still loaded & matching file). Emits JSON state; on threshold breach runs a local webhook / `agentos session prompt` / XMPP wake to notify `verifier` + human. | `verifier` triages read-only and returns diagnosis JSON + severity; lead escalates to human with runbook link. **No auto-restart by default** (especially never on exit code 78). |
| Nightly (systemd timer, root) | `hs_backup.py create --age-recipient ...` + `verify` on produced archive + off-box sync. | None unless backup job fails → `lead` dispatches `verifier` to diagnose backup failure. |
| Weekly (systemd timer / calendar) | Off-box copy freshness check; write latest backup metadata into inventory export. | `migration-engineer` runs isolated loopback restore drill on a decrypted copy and writes `restore-drill-report.json`; `verifier` checks node counts/policy and signs off. |
| Weekly (human or scheduled task) | None — `lead` runs scheduled work order `release-intel`. | `release-scout` researches releases/advisories; `lead` writes digest and opens an issue if action needed. |
| On release advisory / CVE alert (event) | GitHub release watch / RSS / email-to-webhook or `agent-xmpp` mention. | `lead` fast-tracks `release-scout` → `migration-engineer` rehearsal → human approval. |

## 7. Universal red lines (every role)

1. Never build or run anything on the live desktop (`:0`) or disturb unrelated services; test locally on
   loopback in temp dirs.
2. Never print or commit secrets. If a secret appears in logs, redact it (`sha256` prefix / `<REDACTED>`) and
   flag credential rotation to the human.
3. Never use `headscale help` (removed in 0.30) — use `headscale <cmd> --help` during discovery in staging.
4. Never run 0.29 `configtest` against a live/prod config path — it opens and migrates the DB and creates a
   Noise private key. Use `hs_ctl.sh config-check` which isolates it in a temp dir.
5. Never `cp` a running SQLite database (WAL mode). Always use `hs_backup.py` (SQLite online backup API).
6. Never apply a policy via blind SIGHUP on 0.29 without passing `hs_ctl.sh policy-check` first (0.29
   applies policies whose tests fail; verified empirically on v0.29.9).
7. Never skip minor Headscale upgrades (0.28 → 0.30 is refused by 0.30); never treat a DB migration as
   reversible by binary symlink alone; never auto-restore an old DB over new production writes without
   human approval and explicit RPO acknowledgement.
8. Never declare your own work verified: `operator` executes, `verifier` independently verifies, human owns
   irreversible decisions.
