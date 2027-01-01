---
name: hs-migration-rehearsal
description: Staging-first upgrade, migration, and rollback rehearsals for Headscale (patch and minor hops, 0.29 -> 0.30 breaking changes, checksum verification, irreversible DB restore proof).
---

# Migration & Rehearsal Playbook (migration-engineer)

## 1. Isolation & non-negotiables

- Run all rehearsals in fresh `mktemp -d` workspaces with `chmod 0700` (prefer `/dev/shm` tmpfs for decrypted
  DB copies containing sensitive node metadata) and **loopback-only** `listen_addr: "127.0.0.1:<random_port>"`
  and `unix_socket` inside the workspace.
- Track every background server PID you spawn and terminate + `wait()` all of them before returning.
  Never leave an orphan `headscale serve` process running (0.30 refuses to start if another instance holds
  the DB lock or unix socket — orphans also break subsequent rehearsals).
- Never run `headscale` CLI commands against `/etc/headscale/config.yaml` without explicit temp overrides,
  and **never run 0.29 `configtest` against a production config file**:
  - Verified live: `headscale_0.29.9 -c cfg configtest` **opens SQLite, runs migrations, and creates a
    Noise private key file** (`db_before=False -> db_after=True`).
  - Verified live: `headscale_0.30.0-beta.1 check all <file>` (and `check config <file>`, `check policy <file>`)
    **needs no server and no DB and writes nothing**, and `check config`/`check all` take a **positional file
    path and ignore `--config`**.
  - Therefore ALWAYS use `"$HS_OPS_HOME/scripts/hs_ctl.sh" --bin <binary> --config <cfg> config-check <cfg>`:
    it routes 0.30 to offline `check all` and 0.29 to `binary_preflight_029_isolated` which deep-copies and
    rewrites `database.sqlite.path`, `noise.private_key_path`, `unix_socket`, `listen_addr`, `grpc_listen_addr`,
    and hermetic DERP into a fresh `0700` temp dir before calling `configtest` (with temp path confinement asserts).

## 2. Step 1 — Acquire and verify candidate binary (pin hashes, no `curl | sh`)

Official releases publish raw binaries and `checksums.txt` (verified for `v0.29.9` and `v0.30.0-beta.1`).

```sh
VER=0.29.9   # exact version without leading v, or keep both forms explicit
mkdir -p "$STAGE/dl" && cd "$STAGE/dl"
curl -fsSL --max-time 30 -o checksums.txt \
  "https://github.com/juanfont/headscale/releases/download/v${VER}/checksums.txt"
curl -fsSL --max-time 120 -o "headscale_${VER}_linux_amd64" \
  "https://github.com/juanfont/headscale/releases/download/v${VER}/headscale_${VER}_linux_amd64"
grep -E " headscale_${VER}_linux_amd64$" checksums.txt | sha256sum -c -
chmod 0755 "headscale_${VER}_linux_amd64"
```
If `sha256sum -c` does not print `<name>: OK`, **stop immediately** — do not execute the binary.
Record the exact SHA-256 hex (from verified checksums file, then also recompute with
`approval_gate.py hash-file <binary>` and assert they match) into the manifest draft.

Check the binary's own reported version JSON:
- `0.29` prints `{"version": "v0.29.9", "commit": ..., "buildTime": ..., "go": {"version": "go1.27.5"}}` (lowercase keys).
- `0.30` prints `{"Version": "v0.30.0-beta.1", ...}` (Go field names, uppercase — verified live).
`hs_ctl.sh` `detect_series` handles both and fails closed (`exit 3`, JSON error) on any series other than
`0.29` or `0.30` — do not force `HS_SERVER_SERIES` in production to bypass an unknown-series refusal;
instead verify CLI behavior for the new series in staging first.

## 3. Step 2 — Fleet preconditions before upgrade

Gather pre-change baseline into `$evidence_dir`:
- `hs_ctl.sh --bin <current> --config <prod cfg> health` (HTTP `/health` 200 `{"status":"pass"}` on both).
- `hs_ctl.sh --bin <current> --config <prod cfg> nodes-summary` (node count, names, tagged/untagged counts)
  and save canonical baseline summary.
- Current server version (`version -o json` — parse `version` or `Version`) and systemd properties:
  `systemctl show headscale -p ActiveState -p SubState -p NRestarts -p ExecMainStatus -p ExecStart`.
- Client versions from read-only inventory: if target release's `min_client_version` exceeds any client
  version in fleet, **halt** and return `clients-below-floor` blocker (client upgrades must complete first
  on the old coordinator).
  - Verified floors: 0.29 (`minimum_version=v1.80` in startup log) vs 0.30 (`minimum_version=v1.86`).

## 4. Step 3 — Pre-upgrade verified backup snapshot (via root backup service / wrapper)

Run `hs_backup.py create` (with `--age-recipient` in real ops; staging temp bundle acceptable in local
rehearsal with explicit `encrypted: false` handling) including `db.sqlite`, `noise_private.key`,
`config.yaml`, `policy.hujson`, and DERP key if enabled. Record `manifest_sha256` and verify the archive/bundle
with `hs_backup.py verify` before proceeding. Never use `cp` of live `db.sqlite` (WAL).

If `policy.mode: database` on a legacy system (our standard is `file`), also export policy history before
upgrade — 0.30 changelog warns *"A policy write deletes the older policies in the database. Export the
policy history before you upgrade, and keep policy files in version control."* For `policy.mode: file`,
commit `policy.hujson` to git and save its SHA-256.

## 5. Patch vs minor upgrades

| Dimension | Patch upgrade (`0.29.x` → `0.29.y`) | Minor upgrade (`0.29` → `0.30`) |
|---|---|---|
| Typical scope | Go toolchain CVEs (`net/http`, `encoding/json` — e.g. v0.29.9 Go 1.27.5), bug fixes, small behavior tweaks | Irreversible DB migrations, CLI rewrite, strict typed config, gRPC removal, new minimum client version |
| DB rollback by binary swap alone | **Do not assume** — check changelog for schema migrations; prove restore in rehearsal | **Never**: migrations irreversible; 0.30 only upgrades from `0.29.x` (`Migrations for older releases are removed`); rollback = stop + restore pre-migration SQLite snapshot + matching old config/binary |
| Config compatibility | Still run `configtest` in temp copy — invalid values can still break boot | `check all` strict validation; unknown/removed keys exit 78; `RestartPreventExitStatus=78` in new systemd unit |
| Canary / verification | Smoke health + policy + node count + canary login | Full isolated rehearsal with client version floor check + staged login test + post-restore old-version boot proof |

## 6. 0.29 → 0.30 specific checklist (every item verified against upstream 0.30.0-beta.1 / CHANGELOG)

Run every check and record pass/fail in `rehearsal-report.json`:

1. **Minor source check:** source must be `0.29.x` (recommend latest `0.29` stable, e.g. `v0.29.9` or newer
   `0.29` patch verified). If source is `0.28` or older, refuse direct upgrade and build a multi-hop plan
   with separate rehearsals per hop.
2. **Policy history export + `nodes backfillips` on 0.29:**
   - If `prefixes` in `config.yaml` were ever changed after nodes registered, run `headscale -c <cfg> nodes backfillips`
     **on 0.29 before upgrade** — CLI command removed in 0.30.
   - Ensure **every node currently in DB has an IP inside configured `prefixes`** — 0.30 startup refuses a
     node with no address or duplicate address, and refuses nodes holding addresses outside `prefixes`
     (`Headscale 0.30 does not start while a node holds an...`). Also `prefixes.v4` must be inside
     `100.64.0.0/10` and outside `100.115.92.0/23` (ChromeOS reserved — full `100.64.0.0/10` allowed).
3. **Pre-validate stored policy on 0.30 binary — stored policy failure STOPS 0.30 startup:**
   Verified live on `0.30.0-beta.1`:
   - Policy file with `ssh` `dst: ["autogroup:member"]` → 0.30 **exits at startup** (`Error: initializing: ...
     parsing policy: [ssh] invalid dst "autogroup:member"`, exit 1). On 0.29 it started fine — a ticking upgrade bomb.
   - `policy.mode` invalid value → 0.30 exits **78** (`policy.mode has an unsupported value`); on 0.29 starts allow-all.
   - `policy.path` pointing to nonexistent file → both refuse startup exit 1 (`loading policy: ... no such file`).
   - Policy file `{}` or `policy.path: ""` → both start allow-all (our lint blocks!).
   - Run both `hs_policy_lint.py` AND candidate binary offline policy check:
     `headscale-0.30 check policy <policy.hujson>` (offline symbolic rules + tests; verified outputs
     `Policy is valid (N tests passed)` or line/column errors).
   - Also run live-resolution test on staging server (`hs_ctl.sh policy-dry-run <file>` on 0.30 staging or
     `hs_ctl.sh policy-check <file>` on 0.29 staging) so `tests` that reference zero-node tags/users are caught
     before production (`source "tag:..." resolved to no IP addresses`).
4. **Config migration — strict typed config rejects unknown/removed keys (exit 78):**
   Copy prod `config.yaml` to `<tmp>/candidate-config.yaml` and edit:
   - `disable_check_updates: true` → `check_updates: false` (**opposite** polarity — verified hint from
     real binary: `hint: use check_updates, with the opposite value`). `check_updates` controls Headscale
     checking for newer **Headscale** releases when `serve` and `version` start.
   - Delete `grpc_listen_addr` and `grpc_allow_insecure` (gRPC API, Protobuf, grpc-gateway **removed in 0.30**;
     also close `tcp/50443` in host firewall). Note programmatic access moves to HTTP API v0
     `/api/headscale/v0` (and local `unix_socket` — verified 0.30 `config.yaml` comment: *"Where the server
     serves the API without authentication, for the CLI on the same host. The CLI connects to it when
     `cli.address` is empty"*).
   - Delete `derp.auto_update_enabled` and `derp.update_frequency` → set `derp.refresh_interval: "3h"` (or `0`
     to disable refresh). Verified hint: `derp.refresh_interval reloads the DERP map, and 0 turns that off`.
   - Rename `derp.server.automatically_add_embedded_derp_region` → `derp.server.add_region_to_map`.
   - Remove `derp.server.stun.*` subkeys if any (never read; STUN always served with embedded DERP via `stun_listen_addr`).
   - Remove `database.gorm.prepare_stmt` (removed in 0.30).
   - Move top-level `tls_cert_path`/`tls_key_path` → `tls.cert_path`/`tls.key_path`, and `tls_letsencrypt_*` /
     `acme_url`/`acme_email` under `tls.acme.*` (or omit all `tls.*` when Caddy terminates TLS on 443).
   - `oidc.client_secret_path` → `oidc.client_secret: "file:${CREDENTIALS_DIRECTORY}/oidc_client_secret"`
     paired with systemd `LoadCredential=`. Any inline secret literal rejected by linter. Also verify 0.30's
     shortened OIDC key names by running `check all` and following its exact `hint:` lines (0.30 renamed
     `oidc.only_start_if_oidc_is_available` etc. — never guess new spellings when binary hints give exact names).
   - Check other 0.30-changed defaults and explicitly set keys you care about:
     - `listen_addr` (default now `0.0.0.0:8080` — always set `127.0.0.1:8080` explicitly behind proxy).
     - `dns.base_domain` (default now `tailnet.internal`, still must not equal or contain `server_url` host).
     - `node.ephemeral.inactivity_timeout` (`30m`, must exceed `65s`).
     - `prefixes.v4`/`v6` defaults (`100.64.0.0/10` and `fd7a:115c:a1e0::/48`; with one family configured 0.30
       gives new nodes both families by default per changelog — set both explicitly if you want both).
     - `database.sqlite.path` literal filename in 0.30 (no `?`/`#` query decoding); `write_ahead_log: false`
       disables WAL in 0.30 (keep `true`).
     - `derp.urls` refresh via `derp.refresh_interval`; `derp.urls: []` behavior (0.30.0-beta.1 treated empty
       `urls` as unset → default Tailscale DERP map with warning; to omit Tailscale DERP map use own regions +
       policy `derpMap` `OmitDefaultRegions: true` — verify on target release).
   - Run `./headscale-0.30 check all <tmp>/candidate-config.yaml` (offline, no server/DB writes) and require
     exit `0`. `check all` also checks `policy.path` existence, DERP map files, extra records files, TLS
     cert/key files, and private key file validity (output lines `ok ...`, `skip noise.private_key_path ...
     (missing; startup creates it)` — `skip` on a *not-yet-created* noise key is normal on fresh staging).
5. **Client version floor check:** 0.30 requires `v1.86.0+` clients. Upgrade all clients below `1.86` on the
   old `0.29` server first and confirm they reconnect cleanly. Also note 0.30 has `auto_update` client update
   settings and OAuth client join support (`tskey-client-...?baseURL=<headscale>`) for containers/`tsnet`.
6. **CLI & script compatibility sweep (zero old flags tolerated on 0.30):**
   | 0.29 command (verified) | 0.30 equivalent (verified from CHANGELOG / binary help) |
   |---|---|
   | `headscale help <cmd>` | **REMOVED** (`Error: unknown command "help"`, exit 1) — use `<cmd> --help` |
   | `headscale configtest` (opens/migrates DB!) | `headscale check all <file>` or `headscale check config <file>` (offline file check; **positional arg, ignores `--config`**) |
   | `headscale policy check -f p.hujson` | `headscale check policy p.hujson` (offline) or `headscale policy set p.hujson --dry-run` (live users/nodes, non-mutating, works in file mode) |
   | `headscale policy set -f p.hujson` | `headscale policy set p.hujson` (DB mode); for file mode edit file + `headscale policy reload` or `systemctl reload` |
   | `headscale dumpConfig` (0.29 wrote `/etc/headscale/config.dump.yaml`!) | `headscale generate config --running` (stdout YAML; never run `dumpConfig` in read-only checks) |
   | `headscale health` | `headscale debug health` — **prefer HTTP `GET /health`** via `hs_ctl.sh health` (route unchanged; returns 200 `{"status":"pass"}` or 503 with warnings/reasons) |
   | `headscale preauthkeys list/create/expire/delete` | `headscale auth keys list/create <owner>/delete <id>` (`create` takes owner name/email/ID positional — 0.29 `--user` was numeric ID only; `expire` and `delete` → `delete` revokes immediately, state `revoked`) |
   | `headscale apikeys ...` | `headscale api keys ...` (`expire -p <prefix>` → `delete <prefix>` or ID) |
   | `headscale nodes list -u alice` | `headscale nodes list --filter owner=alice` |
   | `nodes list-routes` / `approve-routes -i 12 -r X` | `nodes routes list` / `nodes routes set 12 X` (`nodes routes clear 12` for clearing) |
   | `nodes tag -i 13 -t a,b` | `nodes tags set 13 a,b` |
   | `nodes rename -i 12 new` | `nodes set 12 --name new` |
   | `nodes expire -i 12` / `-e <t>` / `--disable` | `nodes expire 12` / `nodes set 12 --expiry <date>` / `nodes set 12 --expiry never` |
   | `nodes delete -i 12` | `nodes delete 12` (also accepts node name or IP; destructive prompts without `--force`) |
   | `nodes register --user u --key k` | `headscale auth register <auth-id> <user>` (already deprecated in 0.29 help) |
   | `nodes backfillips` | **REMOVED** (run on 0.29 before upgrade; `/api/v1/node/backfillips` remains only until 0.33) |
   | `auth register --auth-id X --user Y` | `headscale auth register X Y` (positional on 0.30 — verified live!) |
   | `--bypass-grpc-and-access-database-directly` | `--bypass-server-and-access-database-directly` (never run DB-direct against live prod DB!) |
   | `-o yaml` / `-o json-line` / `-ojson` | Only `-o json` or `-o=json` supported (`--columns` only on tables, not with `-o json`) |
   - JSON parsing in automation: 0.30 emits camelCase fields and string IDs (`id` string, `name`/`hostname`,
     `addresses`, `connectedToControl`, `owner`, `enabledRoutes`, `expiry` RFC3339 or `null`), and **errors are
     plain text on stderr** (not JSON error objects like 0.29's `{"error": ...}`). `hs_nodes_summary.py` and
     `live_policy_summary.py` already normalize both — use them rather than hand-written `jq` filters.
   - Never build new scripts on `/api/v1` (removed in **0.33**); use `/api/headscale/v0` (paged lists!) or local
     socket CLI via `hs_ctl.sh` wrappers. Set `TZ=UTC` for scripts parsing timestamps (0.30 prints local-time
     relative dates in human output).
7. **Systemd unit & binary layout migration:**
   - Never mix 0.30 binary with hand-modified old unit blindly: 0.30 binary is tested with `Type=notify`
     (`READY=1` after all listeners bound — avoids health-check races right after start) and
     `RestartPreventExitStatus=78` (bad config/policy exits `EX_CONFIG` 78 and **stops systemd auto-restart**).
     0.29 unit is `Type=simple` with `CAP_CHOWN`; 0.30 drops `CAP_CHOWN`, adds `MemoryDenyWriteExecute=true`
     and `DevicePolicy=closed`, `ExecStart=... headscale serve` on both.
   - Recommended deployment layout avoids dpkg conffile prompts and gives atomic symlink rollback:
     - `/opt/headscale/releases/<ver>/headscale` (`0755 root:root`) + `/opt/headscale/current` symlink
       updated atomically (`ln -s <newdir> <tmp> && mv -T <tmp> /opt/headscale/current`).
     - Repo-managed hardened systemd unit in `/etc/systemd/system/headscale.service` pointing
       `ExecStart=/opt/headscale/current/headscale serve` with `Type=notify`, `RestartPreventExitStatus=78`
       on 0.30 (or condition via drop-in per release), `StateDirectory=headscale`, `LoadCredential=` for
       OIDC secret. Keep `headscale.service` from `.deb` masked/disabled if using `/opt` unit so only ONE
       unit starts headscale (two instances on same DB/socket cause lock contention or split-brain risk).
     - If installing via `.deb` instead: pin exact `.deb` SHA-256, use `DEBIAN_FRONTEND=noninteractive`
       `apt-get install -y --no-install-recommends ./<file>.deb`, back up `/etc/headscale/config.yaml`
       first and verify after install that config was not overwritten (`sha256sum` before/after, and
       `hs_config_lint.py` + `check all` before restart).
8. **Policy history & startup validation behavior in 0.30:**
   - Remember stored policy that fails 0.30 validation **stops startup**. Even with `RestartPreventExitStatus=78`,
     that means outage until fixed — our pre-checks prevent this exact scenario.
   - Policy writes in DB mode delete older DB policy rows; stick to `file` mode and git history.

## 7. Rehearsal sequence (in isolated temp dir, all loopback)

1. Copy pre-change snapshot via `hs_backup.py create` (online backup of staging copy, or prod snapshot
   decrypted into temp dir).
2. Start current-version binary on the restored snapshot in `<tmp>/old-live` with hermetic config. Confirm
   healthy + `nodes-summary` baseline (`total_nodes == expected`). Stop cleanly.
3. Build `<tmp>/candidate-config.yaml` from candidate version rules and run `hs_ctl.sh config-check` with
   candidate binary + policy checks → all pass.
4. **Fresh online snapshot of step 2's DB** into `<tmp>/premig-backup` (simulates the exact pre-migration
   backup that `approval_gate.py` binds to). Record its `manifest.json` SHA-256.
5. Start candidate binary with migrated config on the snapshot DB copy (migrates the copy only). Verify:
   - becomes healthy (`hs_ctl.sh health` ok);
   - `hs_ctl.sh live-policy-check --file <candidate policy>` passes;
   - `hs_ctl.sh nodes-summary` reports **the same node names and count** as step 2 baseline;
   - register a synthetic test user + debug node and verify it appears (proves writes work on migrated DB).
6. **Rollback proof on a SEPARATE copy of the pre-migration snapshot from step 4** (never try to run old binary
   on the migrated DB):
   - Restore `<tmp>/premig-backup` DB into `<tmp>/rollback-restore` fresh dir (fresh socket/ports/DB path).
   - Boot **old** binary (`<old binary> -c <rollback-old-config> serve`) → verify `/health` 200,
     `live-policy-check` matches pre-upgrade policy, and `nodes-summary` matches **original pre-upgrade**
     node baseline (proving clean rollback restore works and documenting that nodes registered during
     the post-migration window would be absent — quantify RPO loss!). Record `rollback_restore_rto_seconds`.
7. Stop all staging processes, verify none remain, write `rehearsal-report.json` with:
   ```json
   {
     "ok": true,
     "current_version": "v...",
     "target_version": "v...",
     "series_target": "0.29",
     "binary_sha256": "<64 hex>",
     "candidate_config_sha256": "<64 hex>",
     "policy_sha256": "<64 hex>",
     "premigration_backup_manifest_sha256": "<64 hex>",
     "baseline_nodes": 0,
     "migrated_nodes": 0,
     "rollback_restore_nodes": 0,
     "rollback_restore_ok": true,
     "config_check_ok": true,
     "policy_checks_ok": true,
     "checks": [],
     "notes": []
   }
   ```

## 8. Rollback decision rules during real execution (teach `lead` and `operator` via plan)

- **Config error before DB migration / binary failed health before accepting writes:** restore last-known-good
  config and binary symlink, start service, run `verifier`. Never loop restarts on exit code `78`.
- **Bad policy reload (0.30 or pre-checked 0.29):** restore previous `policy.hujson` file from backup/git,
  run `policy check` (0.29) / `check policy` (0.30), reload again via approved gate, verify `live-policy-check`.
  On 0.30 an invalid file on disk that was refused is still on disk — after a **restart**, 0.30 startup would
  re-read that invalid file and fail! So restoring valid policy file on disk after a refused reload is **mandatory**,
  not optional. (`verifier` checks disk policy matches live policy via `live-policy-check` and hash check.)
- **Post-DB-migration failure (irreversible migration):**
  - **Never** flip binary symlink back alone onto migrated DB.
  - **Never** silently auto-restore pre-migration SQLite snapshot once production clients may have written
    new state (new nodes, rotated keys, tags, routes). Restoring silently deletes that state and breaks clients.
  - Correct procedure: stop service immediately to freeze divergence (`operator` via approved `rollback`
    manifest or emergency human stop), preserve forensic copy of current stopped DB (`db.sqlite` plus `-wal`
    only while stopped — after clean stop copy `db.sqlite` safely or run `hs_backup.py` online backup BEFORE
    stopping if service still runs; if crashed, after systemd confirms inactive copy all `db.sqlite*` files
    into root-only evidence dir), compute data-loss delta since pre-upgrade snapshot, get **human-signed
    `operation: "rollback"` manifest** binding `backup_manifest_sha256`, then restore snapshot + old config +
    old binary and verify with `verifier` against pre-upgrade baseline.
