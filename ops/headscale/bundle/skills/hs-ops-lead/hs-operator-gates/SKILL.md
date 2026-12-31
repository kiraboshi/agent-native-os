---
name: hs-operator-gates
description: Production execution rules for operator — human-signed Ed25519 manifests or GitHub Environment approvals, root wrapper boundaries, replay prevention, and atomic apply steps.
---

# Operator Execution & Human Gates (operator)

## 1. Your authority boundary

You are trusted to **invoke** production deployments, never to **authorize** them yourself.

- You cannot approve your own plan: a human's Ed25519 private key (not on this machine) signs the canonical
  JSON of `release-manifest.json`, or a human clicks **Approve** on GitHub's `environment: production`
  deployment review screen. Both are outside LLM control.
- Never run production-affecting commands directly with `bash` (`systemctl restart`, `systemctl reload`,
  `kill -HUP`, `sqlite3` writes, `cp`/`mv` into `/etc/headscale`, `headscale` CLI writes, `dsh` config edits).
  Only call the two sanctioned paths:
  - **Mode A (`ci-gated`, default):** dispatch the infra repo's GitHub Actions workflow (using `gh workflow run`
    with exact reviewed commit ref and manifest artifact digest) and monitor run status until GitHub
    `environment: production` approval completes and the job finishes. You never hold SSH keys to the VPS.
  - **Mode B (`local-wrapper`, on-prem):** run `sudo -n /usr/local/libexec/hs-ops/<wrapper> <args>` — where
    `<wrapper>` is only `apply-release.sh`, `apply-policy.sh`, or `restart-approved.sh` owned by `root:root`
    with mode `0755`. These wrappers themselves invoke `approval_gate.py verify --mark-consumed`.

If `sudo -n` fails (non-interactive password prompt / sudoers not configured), do **not** run interactive
`sudo` loops or try to bypass — report `gate-unavailable` to `lead` and stop.

## 2. How `approval_gate.py` works (verified offline with OpenSSL 3.5.9 on this host)

Uses OpenSSL CLI Ed25519 (`openssl dgst -sign` / `openssl dgst -verify`) and Python stdlib only — no PyYAML,
no ssh-keygen dependency (note: `ssh-keygen` is not installed on the reference Debian 13 host, whereas
`openssl` is). Canonical payload is `json.dumps(obj, sort_keys=True, separators=(",", ":"))` UTF-8 bytes —
so formatting/whitespace changes do NOT invalidate a signature, but **any semantic field change does**.

Manifest required fields (`schema_version: "hs-ops-change/v1"`):
- `operation`: `"upgrade" | "rollback" | "policy-sync" | "restart"`
- `target_version`: exact tag string (e.g. `"v0.29.10"`, or `"none"` for policy-only)
- `run_id`: `[A-Za-z0-9_-]{8,128}` (generate via `python3 -c 'import secrets; print(secrets.token_hex(16))'`)
- `host_id_sha256`: from `python3 approval_gate.py fingerprint-host` on target host (`sha256` of stripped
  `/etc/machine-id`) — prevents replaying a staging approval on prod
- `issued_at`, `expires_at`: ISO-8601 UTC (e.g. `2026-12-31T02:15:00Z`) — gate checks `issued_at` not in future
  (>300s skew), `age <= max_age_seconds` (default 3600), `0 < expires-issued <= max_age_seconds`, and `expires > now`
- `binary_sha256`: 64-hex (mandatory for `upgrade` and always passed to verify with `--binary-file`)
- `policy_sha256`: 64-hex (mandatory non-empty for `policy-sync` via `--policy-file`; if non-empty on `upgrade`,
  also verify with `--policy-file` when policy changes in upgrade)
- `backup_manifest_sha256`: 64-hex SHA-256 of pre-change verified backup `manifest.json` (mandatory for both
  `upgrade` and `rollback` and verified against `--backup-manifest-file`)

Helper commands:
```sh
python3 "$HS_OPS_HOME/scripts/approval_gate.py" hash-file <file>                  # SHA-256 hex
python3 "$HS_OPS_HOME/scripts/approval_gate.py" fingerprint-host                  # host_id_sha256
python3 "$HS_OPS_HOME/scripts/approval_gate.py" pubkey-fingerprint human.pub      # SPKI DER SHA-256 (pinned!)
# Human runs on their own workstation (private key never leaves human custody):
python3 approval_gate.py sign release-manifest.json --private-key human-ed25519.pem --out release-manifest.sig
# Prints pubkey_spki_sha256 so human double-checks the fingerprint they pinned.
```
Note: `sign` does **not** modify `manifest.json` — it signs the canonical JSON of the exact JSON file.
If anyone edits `manifest.json` (even changing `target_version` or `expires_at`) after signing, `verify` fails
`SIGNATURE_INVALID`. Never sign an *unmerged* draft manifest and then change hashes afterwards — compute all
artifact hashes first, freeze `manifest.json`, then have human sign that exact file.

## 3. Root wrapper security invariants (`local-wrapper` mode)

Installed by root (never by agents) at `/usr/local/libexec/hs-ops/`:
- Directory `root:root 0755`, scripts `root:root 0755` — agents cannot write them (an agent that could edit
  `apply-release.sh` or `hs_config_lint.py` could trivially bypass every check).
- Root-owned trust config:
  - `/etc/headscale-ops/human.pub` (`root:root 0644`, pinned human public key PEM)
  - `/etc/headscale-ops/config` (`root:root 0644`) containing `HS_PUBKEY_SHA256=<pinned SPKI DER hex>`,
    `HS_APPROVAL_MAX_AGE=3600`, allowed paths (`/etc/headscale`, `/var/lib/headscale`, `/opt/headscale/current`).
    Agents never read secrets from it (there are none — hashes/paths only) and cannot edit it.
- Replay ledger: `/var/lib/headscale-ops/approval-ledger.jsonl` inside root-owned `0750` directory —
  `approval_gate.py` opens `a+` and takes `fcntl.flock(LOCK_EX)`, re-reads ledger **under lock** to avoid
  TOCTOU double-consumption, appends `run_id` + `consumed_at` + fsync before declaring approval valid.
  In strict-perms mode (default — `--no-strict-perms` omitted) it refuses group/world-writable ledger or
  pubkey files and requires pubkey owned by UID 0.
- Sudoers file `/etc/sudoers.d/headscale-ops` (`root:root 0440`, validated with `visudo -cf` before install):
  grants only the specific `hsops-operator` Unix account `NOPASSWD:` for exact wrapper paths with **no
  wildcard arguments** if wrappers take fixed paths, or validated arguments inside wrapper (wrapper rejects
  flags like `--no-strict-perms`, `--no-verify`, path overrides outside allowed root — `apply-release.sh`
  hardcodes root paths and ignores/rejects caller overrides for safety-critical flags).

## 4. `apply-release.sh` pre-apply sequence (what root wrapper does — see `scripts/wrappers/apply-release.sh`)

1. Validate exactly the expected arguments and root/permissions checks (`flock` deployment lock
   `/run/lock/headscale-deploy.lock` so two deploys can never run concurrently — critical with single-writer SQLite).
2. Run `approval_gate.py verify --mark-consumed` with `--manifest`, `--signature`, `--pubkey`,
   `--pubkey-sha256` (from root config), `--binary-file`, `--backup-manifest-file` (and `--policy-file` if
   `policy_sha256` non-empty). Refuse if exit != 0 — **consuming `run_id` happens even before artifact checks
   are done by root wrapper?** Note: our `approval_gate.py` marks consumed inside `verify` only when all its
   own checks pass. Root wrapper must perform cheap environment checks (backup freshness `< 30 min`,
   `policy check` dry-run, staging server smoke) BEFORE calling `verify --mark-consumed`, OR call `verify`
   without `--mark-consumed` after successful staging checks (atomic mark on apply). See wrapper source for
   exact order: prechecks → `verify` (dry check) → snapshot/apply critical section → `verify --mark-consumed`
   right before destructive step under lock. Keep it simple and race-safe with deployment lock held throughout.
3. Confirm pre-upgrade backup freshness and integrity: `manifest.created_at` younger than e.g. 30 minutes
   (upgrade must not use last night's backup — RPO would be a full day!), `hs_backup.py verify` passes.
4. Verify staged binary at `/opt/headscale/releases/<target>/headscale` (mode `0755`, root-owned, sha256 matches
   manifest and official checksums recorded at rehearsal). For `0.30` series target: run `<new binary> check all <candidate config>`
   (and `check policy` on policy) offline before stopping service. For `0.29` target config changes: run
   `hs_ctl.sh config-check` (isolated temp `configtest`) before stopping service.
5. Atomic symlink flip `/opt/headscale/current` (`ln -s ... tmp && mv -T tmp`) after `systemctl stop headscale`
   only as late as possible (minimize outage window). Copy staged `config.yaml` / `policy.hujson` to root-only
   `.prev-<run_id>` backup copies and install atomically (`install -m 0644` / `chown root:headscale` as
   appropriate — never leave policy unreadable or world-writable; state dir owned `headscale:headscale`).
6. Start service (`systemctl start headscale`); wait up to 15s for `GET /health` HTTP 200 and
   `live-policy-check` against newly applied policy file. Capture `systemctl show headscale -p ExecMainStatus -p NRestarts`.
7. **Pre-traffic failure handling:**
   - If exit status `78` (0.30 `EX_CONFIG` — bad config/policy): do NOT retry-loop. Stop unit, restore previous
     config/policy files, flip symlink back to old binary (if DB schema unchanged — for patch/config-only
     applies yes; for minor upgrades with irreversible DB migration **do not auto-rollback DB** — see step 8),
     start old version only if safe.
   - For minor upgrades with irreversible DB migration: once `headscale` has started and opened/migrated DB,
     **root wrapper must NOT auto-restore DB snapshot**. Restore old config file only if needed, keep service
     in failed/stopped state, page human with exact forensic DB location and pre-upgrade backup manifest hash
     and instruct `lead` to start human-gated `rollback` workflow (`operation: "rollback"` with fresh human
     signature and explicit RPO acknowledgement). Silent auto-restore would destroy registrations/keys
     created during the failed test window.

## 5. `apply-policy.sh` sequence (policy-only changes — no binary change)

1. Deployment lock + prechecks before consuming `run_id`:
   - Current live policy snapshot backup (`policy.hujson` copy saved into run evidence dir + quick
     `hs_backup.py` DB snapshot if policy changes tags referenced by auth keys).
   - Run `hs_policy_lint.py --strict-warnings` (or lint without allow-all flags — never `--allow-allow-all`).
   - Verify `policy_sha256` of the staged policy file equals `manifest.policy_sha256`.
   - **Live pre-check before touching active policy file:**
     - `0.29`: run `hs_ctl.sh policy-check <staged policy>` — must exit 0 (`policy check --file` on running
       server is verified non-mutating and catches failed live `tests`). Since 0.29 SIGHUP *applies* policies
       with failing tests, this pre-check is what makes 0.29 policy apply safe.
     - `0.30`: run `headscale check policy <staged>` AND `hs_ctl.sh policy-dry-run <staged>` — both exit 0
       (dry-run tests live users/nodes without applying).
2. Call `approval_gate.py verify --mark-consumed` (bound to `policy_sha256`, `host_id_sha256`, `run_id`,
   expiry, pubkey fingerprint).
3. Backup current policy file to `.prev-<run_id>`, atomically install staged policy to `policy.path`
   (write temp file in same filesystem `/etc/headscale/.policy.new` then `mv -T` atomic rename — avoids
   partial writes during SIGHUP read; on 0.30 symlinked directories handled but atomic rename in `/etc` is
   cleanest when parent dir is a real directory, keep inode/permissions mode `0644 root:headscale`).
4. Reload:
   - `0.30`: `headscale -c /etc/headscale/config.yaml policy reload` (or `systemctl reload headscale` via
     root wrapper — both run server-side policy checks).
   - `0.29`: `systemctl reload headscale` (SIGHUP). Because step 1 pre-check passed `policy check`, tests
     were verified against live users/nodes.
5. Immediately run `hs_ctl.sh live-policy-check --file /etc/headscale/policy.hujson`:
   - If reload failed or live policy does NOT match staged file: **immediately restore `.prev` policy file
     atomically and reload again** (this is automatic policy-file rollback and is safe because it reverts to
     previously active policy, NOT to a database schema snapshot!). Verify live-policy-check passes on the
     restored file, and report rollback status to `lead`/`verifier`. Never leave an invalid or unreloaded
     policy file on disk — a later restart would re-read it.

## 6. GitHub Environment `production` gate (Mode A — recommended default)

- Infra repo has `.github/workflows/headscale-prod-apply.yml` (reference at `${HS_OPS_HOME}/examples/github-workflow-production.yml`)
  with:
  - `on: workflow_dispatch` inputs `manifest_commit` and `manifest_sha256`;
  - `concurrency: { group: headscale-prod, cancel-in-progress: false }` — never cancel an in-flight DB migration;
  - `environment: production` (configured in GitHub repo settings with **Required reviewers** = human(s),
    and `prevent_self_review: true` if enterprise/plan supports);
  - Runner holds a narrowly scoped deployment credential (or self-hosted runner on isolated management host
    with root wrapper access) — agents never see it;
  - Job re-verifies checkout commit SHA == input `manifest_commit`, runs `approval_gate.py verify` (or verifies
    GitHub deployment approval token + signed manifest), runs prechecks, applies atomically, and runs
    `verifier`-equivalent read-only smoke checks before marking job green.
- `operator` triggers only `gh workflow run ... -f manifest_commit=<40-hex> -f manifest_sha256=<64-hex>` from
  the reviewed commit and returns the run URL (`gh run watch` with timeout or poll read-only `gh run view`).
  Never pass `--ref` pointing to an unreviewed branch of your own writing.
