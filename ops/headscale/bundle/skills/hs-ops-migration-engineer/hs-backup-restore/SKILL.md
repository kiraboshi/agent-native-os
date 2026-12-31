---
name: hs-backup-restore
description: SQLite online backups (WAL-safe), age-encrypted archives, secret-free manifests, and hermetic weekly restore drills for Headscale. Use for backups, restore verification, and DR planning.
---

# Backup & Disaster-Recovery Playbook (hs-backup-restore)

## 1. What constitutes a complete, consistent Headscale backup

A database file alone is **not** enough to restore a Headscale service cleanly. A complete backup set pairs:

| Item | Production path (upstream `.deb` defaults) | Why it matters | Secret? |
|---|---|---|---|
| SQLite database | `/var/lib/headscale/db.sqlite` (WAL on) | Nodes, users, tags/keys metadata, route approvals, policies if `database` mode. Must be captured via **SQLite online backup API**, never `cp` while running (WAL `-wal`/`-shm` holds committed data; `cp` can produce torn or stale copies). | Sensitive metadata (no Noise private key inside, but treat DB as confidential) |
| Noise private key | `/var/lib/headscale/noise_private.key` | **Server's cryptographic identity** in TS2021 Noise protocol with clients. Losing it and generating a fresh one breaks trust for every enrolled node. | **YES — never print; always encrypt backups** |
| DERP server private key | `/var/lib/headscale/derp_server_private.key` | Embedded DERP identity (only if `derp.server.enabled: true`). | **YES — never print** |
| Main config | `/etc/headscale/config.yaml` | Server URLs, listen addr, prefixes, DERP map config, OIDC issuer/secret refs, policy path/mode. | Contains no secrets IF `client_secret` uses `file:`/`LoadCredential` — linter enforces this |
| Policy file | `/etc/headscale/policy.hujson` (+ git commit SHA) | Active access control policy. | No (but keep repo private) |
| DERP map files | Any files listed in `derp.paths` (e.g. `/etc/headscale/derp-map.yaml`) | Custom relay map if not using default Tailscale public DERP map. | No |
| Extra DNS records file | `dns.extra_records_path` if set | Custom MagicDNS extra A/AAAA records. | Low |
| TLS material / ACME cache | Reverse proxy certs (Caddy data dir or `/etc/letsencrypt`) OR `/var/lib/headscale/cache` if native `tls.acme` used | Public HTTPS on 443 fails without valid cert. Reverse-proxy certs are usually restored from proxy config or reissued via ACME; still back up config + ACME account state (`/var/lib/headscale/cache`) when native TLS enabled. | Keys yes — encrypt |
| NOT in archive (recoverable from secret store) | OIDC client secret, pre-auth/API keys | Never copy OIDC secrets into backups if avoidable — back up the reference (`LoadCredential` name) and store secrets in your secret manager (sops/age, Vault, 1Password Connect). Individual user node keys live on client devices. | — |

Also record **out-of-band recovery metadata** in non-secret form: reverse proxy config (Caddyfile/nginx conf),
systemd unit drop-ins (especially `LoadCredential=` lines), firewall rules (UFW/nftables), DNS record for
`server_url` A/AAAA, and your human signing public key fingerprint.

## 2. Deterministic nightly backup (runs as root/systemd timer — NOT by an LLM)

Use `$HS_OPS_HOME/scripts/hs_backup.py` on a systemd timer (reference units in `deploy-debian13.md`).
`hs_backup.py` opens the live DB read-only (`mode=ro`) and uses SQLite's online `Connection.backup` API into
a staging copy, then runs `PRAGMA integrity_check` on the copy and records row counts per user table
(schema-agnostic — survives table schema changes between 0.29 and 0.30). It never touches or checkpoints
the live database destructively.

Command shape run by root timer:
```sh
python3 /opt/headscale-ops/scripts/hs_backup.py create \
  --db /var/lib/headscale/db.sqlite \
  --state-file /var/lib/headscale/noise_private.key \
  --state-file /etc/headscale/config.yaml \
  --state-file /etc/headscale/policy.hujson \
  --state-file /var/lib/headscale/derp_server_private.key \
  --out-dir /var/backups/headscale \
  --age-recipient "$HS_BACKUP_AGE_RECIPIENT"
```
- Always pass `--age-recipient` for real backups. `hs_backup.py` stages in `/dev/shm` (RAM tmpfs) when
  writable, streams a tar directly into `age -r <recipient> -o <label>.tar.age` using streaming mode `w|`
  (no pipe seek needed), deletes plaintext staging immediately, and writes:
  - `<label>.tar.age` (mode `0640`, ciphertext) and
  - `<label>.manifest.json` (mode `0640`, **non-secret** manifest: SHA-256 + byte sizes per file, DB
    `integrity_check` result, table row counts, `created_at`, label — never key contents).
- Without `--age-recipient` it writes a plain `0700` directory (`encrypted: false`) — permitted **only**
  for local staging rehearsals in temp dirs, never for off-box transfer or `/var/backups` archives.

Off-box requirement (3-2-1 rule): local backups on the same VPS die with the VPS. The root timer must also
push ciphertext archives + manifests to independent storage (e.g. object storage via `rclone`/`restic`, or
another host over SSH restricted to a write-only backup account) and write a non-secret sync receipt
(`last-offbox-sync.json` with archive filename, remote SHA-256, sync timestamp). Retention cleanup is a
human-owned policy — never have an agent delete the oldest backups during or after a failed upgrade.

## 3. Verifying backups (cheap vs strong)

1. **Nightly deterministic verify (seconds, no key exposure on prod):**
   On an isolated verifier host (or with an `age` identity restricted to an offline/staging host — prefer
   NOT putting the master `age` decryption identity on production! Run decryption + restore drill on a
   **staging/ops machine**, not the production VPS, whenever possible):
   - Check `<label>.manifest.json` hash and file presence on remote storage, and `created_at` age `< 26h`.
   - Run `hs_backup.py verify --archive <file>.tar.age --identity-file <age identity file>` on the ops host:
     decrypts via `age -d -i <identity>`, extracts through a **single-pass streaming validator** (`r|*`)
     that rejects absolute paths, `..` segments, symlinks, hardlinks, devices, and duplicate member names
     (verified by unit tests), checks SHA-256 and byte size of every file, opens restored `db.sqlite`
     read-only, runs `PRAGMA integrity_check == "ok"`, and compares table row counts against manifest.
     Pass `--source-db-to-avoid /var/lib/headscale/db.sqlite` as a guard rail if run on a host that has a
     database — it refuses to ever touch that live path.

## 4. Weekly isolated restore drill (strong proof backups actually boot)

A backup is unproven until a Headscale server actually boots from it and serves the expected nodes. Run this
weekly via `lead` delegating to `migration-engineer` (or a deterministic root script with `hs_ctl.sh` checks),
on a **staging host or local loopback temp dir**, never on production ports/socket.

### Exact hermetic drill procedure

All state goes into a fresh `mktemp -d` directory with mode `0700` (or `/dev/shm` tmpfs). Keep track of every
process PID started and **always terminate and `wait()` it in a cleanup trap/finally block** before finishing.

1. **Extract & verify snapshot** into `<tmp>/extracted` with `hs_backup.py verify --archive ... --identity-file ...`
   (decryption stays in RAM/tmpfs and is deleted on exit). Copy files from the verified extraction (or plain
   rehearsal bundle) into `<tmp>/dr`:
   - `<tmp>/dr/db.sqlite` (from archive `db.sqlite`)
   - `<tmp>/dr/noise.key` (from archive `noise_private.key`; `chmod 0600`)
   - `<tmp>/dr/policy.hujson` (from archive `policy.hujson`)
2. **Build a drill-only `config.yaml` in `<tmp>/dr/config.yaml`** that cannot contact prod or external clients.
   Use `yaml_subset` parse/dump (or write explicitly) with these overrides on the backed-up config:
   - `listen_addr: "127.0.0.1:<free_port_A>"` (loopback only — never `0.0.0.0` or public interface)
   - `server_url: "http://127.0.0.1:<free_port_A>"` — **override server_url to loopback HTTP**, so the drill
     instance never pretends to be `https://hs.example.com` and no node could discover it as prod.
   - `metrics_listen_addr: ""` (disable `/metrics` and `/debug` listener)
   - `grpc_listen_addr` (if present on 0.29): `127.0.0.1:<free_port_C>` (unique loopback port, never prod's)
   - `unix_socket: "<tmp>/dr/hs.sock"` (fresh socket path — never prod's `/run/headscale/headscale.sock`)
   - `noise.private_key_path: "<tmp>/dr/noise.key"`
   - `database.type: "sqlite"`, `database.sqlite.path: "<tmp>/dr/db.sqlite"` (fresh path — 0.29 vs 0.30 lock
     files and WAL must never touch original)
   - `policy.mode: "file"`, `policy.path: "<tmp>/dr/policy.hujson"` (fresh policy copy)
   - `dns.override_local_dns: false` (keep `magic_dns` and `base_domain` as backed up — `base_domain` must still
     be valid and non-conflicting; with loopback `http://127.0.0.1:<port>` server_url and `tailnet.internal`
     base_domain it passes validation)
   - **Update checks & outbound phone-home OFF**:
     - 0.29: `disable_check_updates: true` and `derp.auto_update_enabled: false`
     - 0.30: `check_updates: false`, `derp.refresh_interval: 0`, `auto_update: {enabled: false, check_client_versions: false}`
   - **Local-only DERP map so startup never needs external DERP URLs and never advertises Tailscale public
     relays to anything**:
     - Write `<tmp>/dr/derp.yaml` using `${HS_OPS_HOME}/examples/derp.local-drill.yaml` (local region `999`
       with node hostname `127.0.0.1`, `ipv4: 127.0.0.1`).
     - Set `derp.urls: []` and `derp.paths: ["<tmp>/dr/derp.yaml"]`.
     - Verified caveat: on **0.29** `urls: []` + local `paths` starts cleanly with zero remote URLs; on
       **0.30.0-beta.1** `urls: []` logs `WRN derp.urls has no value... takes its default [Tailscale URL]`
       and skips failed fetch if offline because local `paths` region `999` keeps `initial DERPMap` non-empty
       (we verified server starts healthy with local paths even if the Tailscale map fetch fails). For a
       **guaranteed zero-egress** drill on 0.30, also run inside a loopback-only network namespace
       (`unshare -rn` where unprivileged userns is permitted — inside userns run `ip link set lo up`) or
       apply a drill policy `derpMap` with `OmitDefaultRegions: true` + explicit local region.
   - `logtail.enabled: false`, `auto_update.enabled: false`. If config has `oidc.only_start_if_oidc_is_available`
     set `true`, set to `false` in the drill config so an offline/IdP-down lab still boots.
3. **Boot drill server in background** using the **matching series binary** (or candidate binary to rehearse
   post-upgrade DR):
   ```sh
   headscale -c <tmp>/dr/config.yaml serve > <tmp>/dr/server.log 2>&1 &
   ```
   Poll `http://127.0.0.1:<port>/health` up to ~15s for HTTP 200.
4. **Run `hs_ctl.sh` checks against the DRILL instance** (pass `--config`/`--bin` flags or env):
   ```sh
   HS_HEALTH_URL="http://127.0.0.1:<port>/health" hs_ctl.sh --bin <bin> --config <drill cfg> health
   hs_ctl.sh --bin <bin> --config <drill cfg> nodes-summary
   hs_ctl.sh --bin <bin> --config <drill cfg> live-policy-check --file <tmp>/dr/policy.hujson
   ```
   Pass criteria:
   - `health` `ok: true`
   - `live-policy-check` `ok: true` and `matches_file: true`
   - `nodes-summary` `total_nodes` **equals pre-backup baseline node count** (from `nodes-summary` captured
     at backup time or baseline file) and expected node names are present (`names_truncated` accounted for).
5. **Stop drill server cleanly** (`SIGTERM`, `wait` up to 5s, `SIGKILL` if stuck) and confirm process exited.
   Delete `<tmp>` staging directory. Write `restore-drill-report.json` (via `lead` or root script) containing:
   `{ok, drill_at, source_backup_label, source_created_at, snapshot_age_hours, series, restored_node_count,
   expected_node_count, rto_measured_seconds, notes}`. Never include private key bytes or full paths containing secrets.
6. **Retention & escalation**: if a weekly restore drill fails, treat it as a **high-priority incident**
   (P1 data-protection failure, even if production is currently healthy). Escalate to the human immediately —
   an un-restorable backup with a working production server is a ticking time bomb (single-writer SQLite, no HA).

## 5. RPO and RTO honesty

- Default nightly snapshots imply **RPO up to 24h** of control-plane metadata changes (new registrations,
  route approvals, tag changes) on catastrophic VPS loss — data-plane tunnels to existing peers keep working.
  If RPO of 24h is unacceptable, increase snapshot cadence via systemd timer (online SQLite backup takes
  seconds) or add continuous replication — but note **Headscale has no built-in coordinator HA** (#2695
  `not-planned`, single-writer SQLite), so active-active replicas are NOT a backup substitute.
- Pre-upgrade backups reduce upgrade RPO to the pre-upgrade snapshot point — which is why `approval_gate.py`
  binds every `upgrade`/`rollback` signature to an exact `backup_manifest_sha256` verified before applying.
