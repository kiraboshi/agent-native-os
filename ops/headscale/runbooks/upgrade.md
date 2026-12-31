# Runbook: Headscale Upgrades, Migrations, and Rollbacks

Audience: human admin, `lead` coordinator, `migration-engineer` (rehearsal), `operator` (apply via gate),
`verifier` (independent post-change verification). All technical facts below were verified on real
`v0.29.9` and `v0.30.0-beta.1` binaries on 2026-12-31 (see `../maintenance-analysis.md` §2 for full evidence).

---

## 1. Decision gate — should we upgrade now?

- **Patch upgrade (`0.29.x → 0.29.y`):** recommended promptly for Go stdlib / Headscale security fixes
  (e.g. `v0.29.9` built with Go 1.27.5). Still rehearse — patches have changed policy/config semantics before.
- **Minor upgrade (`0.29 → 0.30`):** only to a **stable** `0.30` release by default (as of verification date
  `v0.30.0-beta.1` was still a pre-release beta). Never skip minors (`0.28 → 0.30` refused by 0.30).
- **Pre-release (`alpha`/`beta`/`rc`):** never apply to production by default. Lab/staging only unless a
  human explicitly overrides in writing and accepts recovery cost.

### Hard preconditions before any minor upgrade
1. **Out-of-band break-glass access verified in this session:** VPS provider console reachable AND/OR
   public-IP key-only break-glass SSH (`ssh hsops-admin@<public-ip>`) tested from a second terminal. Never
   perform upgrades reachable only via the tailnet being upgraded.
2. **Client minimum floor satisfied on the OLD server:** get target `min_client_version` from release notes
   (verified: 0.29 → `v1.80.0`, 0.30 → `v1.86.0`). Upgrade lagging clients (especially iOS/Android and pinned
   desktops) **before** touching the coordinator and confirm they reconnect and pass traffic.
   Keep `auto_update.enabled: false` unless intentionally changing client auto-update policy.
3. **Policy history exported and policy file committed:** with `policy.mode: file`, commit exact
   `policy.hujson` to git and save its SHA-256. (On legacy `database` policy mode: export DB policy history —
   0.30 policy writes delete older DB policies.)
4. **Verified fresh backup:** create a fresh online backup `< 1 hour` old before applying (our `apply-release.sh`
   refuses `upgrade` when backup manifest `created_at` age >3600s). Never use `cp` of live `db.sqlite` (WAL).

---

## 2. Pre-staging and rehearsal (`migration-engineer`, in isolated temp dirs)

Delegate to `migration-engineer` with exact `target_version`, current version, paths to prod snapshot copy,
and evidence directory. Require all of the following before human review:

1. **Binary acquisition & SHA-256 verification** against official release `checksums.txt` (never `curl | sh`):
   ```sh
   VER=0.29.10   # example patch; for minor use exact verified stable version
   curl -fsSL -o checksums.txt "https://github.com/juanfont/headscale/releases/download/v${VER}/checksums.txt"
   curl -fsSL -o "headscale_${VER}_linux_amd64" \
     "https://github.com/juanfont/headscale/releases/download/v${VER}/headscale_${VER}_linux_amd64"
   grep -E " headscale_${VER}_linux_amd64$" checksums.txt | sha256sum -c -
   ```
   Record `binary_sha256` via `approval_gate.py hash-file`.

2. **0.29 → 0.30 data & prefix pre-checks (on prod snapshot, before upgrade):**
   - **Policy history export** done (and policy file in git).
   - **If `prefixes` were ever changed after nodes registered**, run `headscale -c <cfg> nodes backfillips`
     on **0.29** first — `nodes backfillips` CLI is **removed** in 0.30. Even if prefixes never changed, verify
     in restored snapshot that every node has an IP inside configured `prefixes` (0.30 refuses startup on
     missing/duplicate/out-of-range node addresses) and no two nodes share an address.
   - Check `prefixes.v4` inside `100.64.0.0/10` (and not a subset overlapping `100.115.92.0/23` ChromeOS
     reserved range — full `100.64.0.0/10` allowed) and `prefixes.v6` inside `fd7a:115c:a1e0::/48`.

3. **Policy pre-check with the CANDIDATE binary (offline symbolic + live staging dry-run):**
   - Run `hs_policy_lint.py policy.hujson --strict-warnings` → 0 errors.
   - Run **candidate binary** offline policy check:
     - Target 0.30: `<candidate-headscale> check policy policy.hujson` (offline; checks rules and `tests`
       symbolically — verified output `Policy is valid (N tests passed)`).
   - Catch the classic 0.30 startup killer: `ssh` `dst` containing `autogroup:member` (accepted on 0.29,
     **0.30 exits at startup** with `[ssh] invalid dst "autogroup:member"`). Replace with explicit user group,
     tag, or `autogroup:self` **before** upgrading. Also ensure `policy.mode: "file"` (`bogus` mode on 0.29
     boots allow-all; 0.30 exits 78).
   - On an isolated loopback staging server running the candidate binary on the snapshot copy, verify live
     `tests` resolution (`policy set --dry-run` via `hs_ctl.sh policy-dry-run` or `policy reload`) — remember
     `tests` sources referencing tags/users with **zero nodes** fail with `resolved to no IP addresses`.

4. **Config migration & candidate `check all` (offline, no DB writes on 0.30):**
   Build `<staging>/candidate-config.yaml` and run `hs_ctl.sh --bin <candidate-binary> --config <staging> config-check <staging>/candidate-config.yaml`
   — for 0.30 this runs `<candidate> check all <candidate-config.yaml>` **offline** (positional file arg,
   ignores `--config`, touches no DB). For 0.29 patch upgrades it runs `configtest` **only inside an isolated
   temp copy with rewritten DB/socket/key paths** (never run 0.29 `configtest` directly on prod paths — it opens
   and migrates the DB and creates a Noise key).

   0.29 → 0.30 config changes to apply (all verified against real 0.30 `check all` hints and 0.30 config example):
   - `disable_check_updates: true` → **`check_updates: false`** (inverted name & polarity; verified hint).
   - Remove `grpc_listen_addr` and `grpc_allow_insecure` (**gRPC removed in 0.30**). Close `tcp/50443` in firewall.
     Update remote scripts to HTTP API v0 `/api/headscale/v0` or local socket CLI (`unix_socket`). Never build
     new automation on `/api/v1` (removed in **0.33**).
   - Remove `derp.auto_update_enabled` & `derp.update_frequency` → `derp.refresh_interval: "3h"` (`0` disables).
   - Rename `derp.server.automatically_add_embedded_derp_region` → `derp.server.add_region_to_map`.
   - Remove `derp.server.stun.*` subkeys (`stun_listen_addr` remains) and `database.gorm.prepare_stmt`.
   - Move `tls_cert_path`/`tls_key_path` → `tls.cert_path`/`tls.key_path` and `tls_letsencrypt_*`/`acme_*` under
     `tls.acme.*` (omit all `tls.*` when Caddy terminates TLS on 443).
   - Replace `oidc.client_secret_path` with `oidc.client_secret: "file:${CREDENTIALS_DIRECTORY}/oidc_client_secret"`
     and systemd `LoadCredential=oidc_client_secret:...`. Also run `check all` and apply exact `hint:` text for
     renamed OIDC flags (0.30 shortened several names — never guess spellings; `check all` errors print exact
     `current:` and `hint:`).
   - Set explicit `listen_addr: "127.0.0.1:8080"` (0.30 default omitted is `0.0.0.0:8080` all interfaces!),
     explicit `dns.base_domain` (default `tailnet.internal`), `unix_socket_permission: "0770"` **quoted**
     (unquoted 0770 → 504 rejected on 0.30), `node.ephemeral.inactivity_timeout` `>65s`, `node.expiry` quoted
     with unit (`"4320h"` — bare int `180` rejected on 0.30 / silently disables expiry on 0.29).
   - Optional network privacy: set `auto_update: {enabled: false, check_client_versions: false}` so 0.30
     does not call `https://pkgs.tailscale.com/stable/?mode=json` every 6h. Keep `logtail.enabled: false`.
   - Note behavior changes: `database.sqlite.path` is a literal filename in 0.30; `write_ahead_log: false`
     disables WAL in 0.30 (keep `true`); `database.type` defaults to `sqlite` (set explicitly).
   - If disabling Tailscale Inc public DERP map (`derp.urls`), verify exact behavior on target 0.30 release —
     `0.30.0-beta.1` treated `urls: []` as unset and fell back to default Tailscale URL (warning). Provide
     local `derp.paths` and/or policy `derpMap` with `OmitDefaultRegions: true` + explicit region, then verify
     with `tailscale netcheck` / `tailscale debug derp-map` on a canary node.

5. **Automation & script sweep for 0.30 CLI rewrite** (old names/flags removed **without deprecation**):
   - Update healthchecks: replace `headscale health` (`headscale debug health` on 0.30) with HTTP `GET /health`
     via `hs_ctl.sh health` (works identically on both series).
   - Replace `headscale configtest` with `headscale check all <file>` (`hs_ctl.sh config-check` wraps both).
   - Never call `headscale help` (removed on 0.30) — use `<cmd> --help` during staging discovery.
   - Never use 0.29 `dumpConfig` (writes `/etc/headscale/config.dump.yaml` to disk) — on 0.30 use
     `headscale generate config --running` if config dump needed.
   - Update key/node commands (`preauthkeys` → `auth keys` with owner positional and `-e/--expiry` instead of
     `--expiration`; `policy check -f` → `check policy` / `policy set --dry-run`; `-i <id>` flags → positional
     node ID/name/IP; `--bypass-grpc-and-access-database-directly` → renamed bypass flag — avoid DB bypass entirely).
   - Update JSON parsers for camelCase + string IDs + `connectedToControl` + plain-text stderr errors (use
     `hs_nodes_summary.py` and `live_policy_summary.py` instead of hand-written `jq`).

6. **Systemd drop-in update staged for 0.30:** install `examples/systemd/headscale-0.30-dropin.conf` to
   `/etc/systemd/system/headscale.service.d/20-0.30-hardening.conf` (`Type=notify`, `RestartPreventExitStatus=78`,
   drop `CAP_CHOWN`, `MemoryDenyWriteExecute=true`, `DevicePolicy=closed`) **before** starting 0.30 binary.
   Remove that drop-in if ever rolling back to 0.29 (0.29 unit uses `Type=simple` with `CAP_CHOWN`).

7. **Rehearse full migration AND rollback-restore on isolated temp copies:**
   - Boot old binary on snapshot copy → record baseline `nodes-summary` (`total_nodes`, `names`) and
     `live-policy-check --file`.
   - Fresh online snapshot of that snapshot (the exact rollback point). Save its `manifest.json` and SHA-256.
   - Boot candidate binary on migrated copy → check `/health` 200, `live-policy-check` matches, node count &
     names match baseline, register a synthetic node to prove writes work.
   - On a **separate fresh copy of the pre-migration snapshot**, boot **old** binary with old config → confirm
     it boots healthy and returns exact baseline node names (proves rollback restore path and measures RTO).
   - Stop and `wait()` **every** staging server process started. Write `rehearsal-report.json` with `ok: true`
     and all hashes.

---

## 3. Human approval & manifest freeze

Once rehearsal passes and human reviews `plan.md` + `rehearsal-report.json`:

1. Create a **fresh** pre-upgrade backup on production (via `hs_root_backup.sh` run by root timer/manual root
   run, or `hs_backup.py create` under root with `--age-recipient`). Save its `manifest_file` path (`<label>.manifest.json`
   sidecar for encrypted archives — `apply-release.sh --backup-manifest` reads its `created_at` freshness)
   and `manifest_sha256` (`sha256sum` of that `.manifest.json` file). Ensure `< 1 hour` old at apply time.
2. Freeze `/opt/headscale/releases` staging: place verified binary into a staging path root-owned (e.g.
   `/root/hs-staging/vX.Y.Z/headscale` `0755 root:root` — `operator` wrapper reads it via sudo; ensure directory
   `0700 root:root` is fine because wrapper runs as root).
3. Build `release-manifest.json` (fields in `approval_gate.py` doc & skill `hs-operator-gates`):
   ```json
   {
     "schema_version": "hs-ops-change/v1",
     "operation": "upgrade",
     "target_version": "v0.30.0",
     "binary_sha256": "<64 hex of staged binary>",
     "config_sha256": "<64 hex of staged migrated config.yaml — REQUIRED on minor jump>",
     "policy_sha256": "<64 hex of staged policy.hujson if policy changes, else \"\">",
     "backup_manifest_sha256": "<64 hex sha256sum of pre-upgrade .manifest.json>",
     "run_id": "<32 random hex>",
     "host_id_sha256": "<output of approval_gate.py fingerprint-host on target VPS>",
     "issued_at": "<UTC ISO Z>",
     "expires_at": "<UTC ISO Z within <= 3600s after issued_at>"
   }
   ```
   Note `config_sha256` is an extra field carried inside manifest — `approval_gate.py` signs canonical JSON of
   the entire object (all fields included) and `apply-release.sh` verifies `sha256sum --config-file` matches
   `config_sha256` before applying. If `policy_sha256` is non-empty, pass `--policy-file` to `apply-release.sh`.
4. Human signs on their workstation (`private key` never on VPS):
   `python3 approval_gate.py sign release-manifest.json --private-key ~/.keys/headscale-human-ed25519.pem --out release-manifest.sig`
   Copy `manifest.json` and `manifest.sig` (non-secret) into an operator-readable run dir (`0700 hsops-operator:hsops-operator`
   or specific file `0644` inside). **Do not edit `manifest.json` after signing.**

In **Mode A (`ci-gated`)**, merge manifest + `.sig.b64` (base64-encoded `.sig` so text-reviewable in git) to
`main` via PR and dispatch `examples/github-workflow-production.yml` (`environment: production` human UI approval).

---

## 4. Production apply (`operator` via gate)

### Mode B (`local-wrapper`):
Run as `hsops-operator` (wrapper executes as root via narrow `sudoers` rule):
```sh
sudo -n /usr/local/libexec/hs-ops/apply-release.sh \
  --manifest <run_dir>/release-manifest.json \
  --signature <run_dir>/release-manifest.sig \
  --staged-binary <staged>/headscale \
  --backup-manifest /var/backups/headscale/<label>.manifest.json \
  --config-file <staged>/config.yaml \
  --policy-file <staged>/policy.hujson   # omit --policy-file if policy unchanged
```
What the wrapper guarantees (tested in `test_wrappers.py`):
- Acquires exclusive `flock` (`/run/lock/headscale-deploy.lock`, non-blocking — refuses concurrent runs).
- Checks staged binary's `version -o json` equals `manifest.target_version` and `binary_sha256` matches hash;
  checks `config_sha256` matches staged config file; runs static + binary config preflight **before** stopping service.
- Dry `approval_gate.py verify` checks signature, pinned pubkey fingerprint, host machine-id hash, expiry,
  ledger replay. Only after all dry checks pass (and still holding deployment lock) does it call `verify --mark-consumed`
  to record `run_id` — a failed apply therefore **cannot be retried blindly with the same manifest**.
- Stops unit, atomically flips `/opt/headscale/current`, installs config/policy atomically, starts unit, runs smoke.
- On **minor-jump** smoke failure: **stops unit and returns `manual_rollback_required: true`** — never flips
  old binary onto migrated DB and never silently restores old DB over post-migration writes.
- On **same-series** smoke failure (patch upgrade, no schema jump): flips symlink & previous config/policy back
  and restarts old binary, reporting `same_series_rollback_ok`.

After wrapper returns (success OR failure), `lead` delegates to `verifier` to run independent verification
(runbook `../runbooks/incident-triage.md` §1 gates) and writes `verdict.json`.

---

## 5. Post-upgrade verification (`verifier` — independent)

Require ALL to pass before declaring success:
1. `systemctl show headscale -p ActiveState -p SubState -p NRestarts -p ExecMainStatus` → `active/running`,
   `ExecMainStatus` not 78.
2. `hs_ctl.sh health` → HTTP 200 and `"status":"pass"`.
3. `hs_ctl.sh live-policy-check --file /etc/headscale/policy.hujson` → `ok: true`, `loaded: true`, `matches_file: true`.
   On **0.29** also run `hs_ctl.sh policy-check /etc/headscale/policy.hujson` → exit 0 (confirms live `tests` pass).
4. `hs_ctl.sh version` → reports `target_version` approved (`version` key on 0.29, `Version` on 0.30).
5. `hs_ctl.sh nodes-summary` → `total_nodes` equals baseline (or baseline + expected joins; investigate any
   disappeared names). `nodes_without_expiry` / `expiry` values as expected (no `failed to parse node.expiry` warnings).
6. External HTTPS check from a client not on LAN: `curl -fsS https://hs.example.com/health` and client
   `tailscale status` / `tailscale netcheck` / `tailscale ping` to a critical peer. Check logs for unexpected
   `WRN`/`ERR` (redacted) over the last 15 minutes (`journalctl -u headscale --since "-15 min" --no-pager`).

---

## 6. Rollback decision tree (human-owned, especially on DB migrations)

### Case A — Patch / config-only change failed before schema migration or policy reload failed
- **Policy reload failed / drift detected:**
  - `apply-policy.sh` already restores the previous policy **file** and reloads automatically. Confirm
    `live-policy-check --file /etc/headscale/policy.hujson` returns `matches_file: true`.
  - If manual intervention needed: restore previous git-reviewed `policy.hujson` into `/etc/headscale/policy.hujson`,
    run `hs_policy_lint.py` and `hs_ctl.sh policy-check` (0.29) / `check policy` (0.30), reload via
    `sudo systemctl reload headscale` (0.30 also `headscale policy reload`) by root human, verify `live-policy-check`.
  - **Critical on 0.30:** never leave a rejected/invalid policy file on disk — on restart 0.30 validates stored
    file policy and will refuse to start if file is invalid!
- **Same-series binary smoke failure:** `apply-release.sh` already rolls symlink/config back. If still unhealthy,
  human flips `/opt/headscale/current` back to previous version directory (`ln -s ... .tmp && mv -Tf .tmp ...`),
  restores previous `config.yaml` (and removes `20-0.30-hardening.conf` if reverting from 0.30 unit override),
  `systemctl daemon-reload && systemctl restart headscale`, then runs full §5 verification.

### Case B — Minor upgrade DB migration happened and new version failed (or rollback requested later)
**Never** run the old binary against the migrated database. 0.30 migrations are irreversible and old binaries
cannot read newer schema safely. Also **never** restore the pre-migration snapshot blindly over production
once new nodes registered or keys/routes/tags changed — that erases post-snapshot control-plane state.

1. **Freeze writes immediately (root human via break-glass SSH):**
   `systemctl stop headscale` — stops further divergence while data-plane WireGuard tunnels keep flowing on
   cached peer netmaps!
2. **Preserve forensic current state:** after systemd confirms `ActiveState=inactive` and process exited
   (check `systemctl status headscale`), make a root-only copy of current `db.sqlite` (and any remaining `-wal`/`-shm`
   after clean shutdown) plus `config.yaml` into `/var/backups/headscale/forensic-<UTC timestamp>/` (`0700`) for
   later inspection/recovery of specific keys or registrations created during the failed window.
3. **Quantify RPO loss for human decision:** time window `now - pre_upgrade_backup.created_at` and which
   control-plane changes occurred in that window (compare node list/count against pre-upgrade `nodes-summary`
   baseline saved in evidence dir; for keys/tags/routes changed within window check forensic DB via `hs_backup.py`
   online copy + sqlite read-only query). Write a one-page summary for human: *"Restoring pre-upgrade snapshot
   from `<timestamp>` will lose these changes: ... Nodes that joined after snapshot will need to re-authenticate."*
4. **Get NEW human approval:** human signs a fresh manifest with `"operation": "rollback"`, `"target_version": "<old exact version>"`,
   new `run_id`, current `host_id_sha256`, short expiry, `backup_manifest_sha256` equal to the chosen pre-migration
   `.manifest.json` hash, `binary_sha256` of the staged **old** binary (verified via `hash-file`).
   (`apply-release.sh` refuses cross-series `rollback` by symlink flip alone — restore DB snapshot explicitly
   as root using the steps below, then use `apply-release.sh` only for a subsequent same-series binary correction
   or do full controlled binary+DB restore as root.)
5. **Restore pre-migration snapshot as root (isolated rehearsal of restore first while prod is stopped):**
   - Decrypt/verify backup on restore workspace (`hs_backup.py verify --archive ... --identity-file ...`).
   - Extract `db.sqlite` and backed-up `noise_private.key` into a fresh root-owned dir (`0700`), and run
     `hs_backup.py verify` on extracted bundle to re-confirm SHA-256 & `PRAGMA integrity_check == "ok"`.
   - Install restored `db.sqlite` to `/var/lib/headscale/db.sqlite` atomically (`install -m 0600 -o headscale -g headscale ...`)
     with no stale `-wal`/`-shm` files from failed version remaining (remove/move stale `-wal`/`-shm` into
     forensic dir while service is stopped — stale WAL from a different DB generation can corrupt restore!).
   - Restore `noise_private.key` if key was rotated/replaced (normally server key never rotates across minor
     upgrade — restoring backed-up key from same host matches it anyway).
   - Restore pre-upgrade `config.yaml` and `policy.hujson` (`hs_policy_lint.py` + `hs_config_lint.py` verify),
     remove `/opt` minor drop-in if reverting 0.30→0.29, flip `/opt/headscale/current` to old version dir atomically.
   - `systemctl daemon-reload && systemctl start headscale` (never restart-loop exit 78 — check logs if exit !=0).
6. **Verify restored old service (§5 checks adapted to old version):**
   - `health` 200, `live-policy-check` matches restored policy, `nodes-summary` matches pre-upgrade baseline
     node names/counts (differences only for nodes added post-snapshot — already disclosed to human).
   - Test from two real clients (`tailscale status` / `tailscale ping`) and inspect netmap updates. Clients whose
     registration state changed or were created after snapshot may need `tailscale up --login-server ...` re-login —
     instruct affected users explicitly from the RPO loss list.
