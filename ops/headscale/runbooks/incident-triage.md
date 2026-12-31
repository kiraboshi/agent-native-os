# Runbook: Incident Triage, Escalation, and Alert Wake Wiring

Scope: production anomalies detected by `headscale-probe.timer`, human reports ("can't connect / phone can't
join"), or post-change verification failures.

## 1. How deterministic probe wakes agents (no LLM polling loop)

Every 3 minutes, `headscale-probe.timer` runs `hs_probe.sh` (as root sandboxed by systemd unit with writes
confined to `/var/lib/hs-ops-export`). It checks:
- HTTP `GET /health` on local loopback (`hs_ctl.sh health`);
- **Live policy loaded & matching file on disk** (`live-policy-check --file <policy.path>` — catches allow-all
  from empty/`{}` policy and catches 0.30 refused-reload disk/live drift and live mismatch);
- systemd `is-active`, `NRestarts`, `ExecMainStatus` (flags exit **78** `EX_CONFIG` specially — `config_exit_78: true`);
- free bytes on `/var/lib/headscale` filesystem and `db.sqlite`/`db.sqlite-wal` sizes;
- newest backup manifest `created_at` age vs threshold (default 26h) and optional TLS cert expiry (`-checkend`).

It atomically writes `/var/lib/hs-ops-export/probe.json` (mode `0644`, non-secret) and exits `0` iff `severity == "ok"`.

### Wiring `OnFailure=` to human alert + agent wake (human sets up once as root)

`examples/systemd/headscale-probe.service` ships with `# OnFailure=...` commented by default so enabling
timers does not fire surprise messages during initial setup. To enable alerting:

1. Write a root-owned alert/wake script `/usr/local/libexec/hs-ops/probe-alert-bridge.sh` (mode `0755 root:root` —
   never writable by agent users) that:
   - Reads `/var/lib/hs-ops-export/probe.json` via Python `json` (never `eval` on JSON), formats a concise summary
     (`severity`, `critical_reasons`, `warn_reasons`, `exec_main_status`, `unit_active`).
   - Sends direct human alert via your preferred channel (e.g. XMPP to `#alerts` using your existing local
     Prosody `agent-xmpp` CLI — check `agent-xmpp --help` on your installed CLI for exact subcommand syntax
     before wiring; or `curl -fsS` to an internal ntfy topic over loopback/VPN).
   - Optionally triggers an agent wake by posting an XMPP mention message into the room watched by
     `dsh-xmpp-wake` for your dedicated `hs-ops` DSH profile (your setup already uses XMPP wake plugins),
     **with a cooldown marker file** (`/var/lib/hs-ops-export/.last-alert-epoch` — skip agent re-wake if an
     identical `severity`+`critical_reasons` alert fired within last 30 minutes, while still sending human
     alerts on escalation or hourly reminders). Cooldown prevents an ongoing outage from spawning an LLM
     session every 3 minutes and burning tokens.
2. Create `/etc/systemd/system/headscale-ops-wake.service` (non-template oneshot unit, `0755` script path above):
   ```ini
   [Unit]
   Description=Headscale anomaly alert and agent wake bridge
   [Service]
   Type=oneshot
   ExecStart=/usr/local/libexec/hs-ops/probe-alert-bridge.sh
   ProtectSystem=strict
   ReadWritePaths=/var/lib/hs-ops-export
   ```
3. Attach it to probe failures via drop-in `/etc/systemd/system/headscale-probe.service.d/20-alert.conf`:
   ```ini
   [Unit]
   OnFailure=headscale-ops-wake.service
   ```
   Then `systemctl daemon-reload`. Test `probe-alert-bridge.sh` manually once on a sample JSON to verify
   formatting and cooldown before relying on it. (`OnFailure=` on a `Type=oneshot` service triggers whenever
   the probe exits nonzero — which `hs_probe.sh` does whenever severity is warning or critical.)

## 2. Severity levels and response expectations

| Severity | Definition & examples | Who acts first | Target response |
|---|---|---|---|
| **P1 — Security / trust** | Allow-all policy active (`live-policy-check` `loaded: false` while `policy.mode: file`), mass unexpected node additions, leaked Noise/OIDC/signing private key, public exposure of `9090`/`8080` found externally | **Human immediately** via OOB SSH/console; agents only read/diagnose | Minutes. Consider isolating affected nodes/host from public network if compromise suspected |
| **P1 — Control plane down with operational impact** | `ActiveState != active` and not self-recovered, or `/health` non-200 persistently, blocking needed joins/approvals/revocations. (Existing peer tunnels continue!) | `verifier` diagnoses read-only in parallel with human OOB login | 15–30 min (restore last-known-good config/policy or approved restart/restore) |
| **P2 — Degraded / policy drift** | Live policy ≠ disk policy (`matches_file: false`), policy tests failing at boot/reload, cert expiring `<7d`, DERP/relay ratio abnormal, clients failing on NAT traversal | `verifier` triage report → human approved fix via runbooks | Same day / few hours |
| **P2 — Data protection risk** | Backup stale (`>26h` or missing), off-box sync failed, **restore drill failed** | `migration-engineer` / `verifier` diagnose; human informed | Same day for backups; **immediate** if restore drill failed |
| **P3 — Hygiene / informational** | `WRN failed to parse node.expiry` in logs, pre-auth key expiring in 30 days, minor release available | Fold into weekly `release-intel` / maintenance batch | Weekly |

## 3. Step-by-step triage procedure (for `verifier` and human)

1. **Read probe and systemd state first (read-only):**
   ```sh
   cat /var/lib/hs-ops-export/probe.json
   systemctl show headscale -p ActiveState -p SubState -p Result -p NRestarts -p ExecMainStatus -p ExecStart
   ```
   - `ExecMainStatus == 78`: **config or stored policy rejected on 0.30** (`RestartPreventExitStatus=78` keeps it
     from looping). Do **not** run `systemctl restart` repeatedly — each retry re-runs same bad file. Read last
     config/policy errors in journal, restore last-known-good config/policy via runbook, start once.
2. **Inspect recent logs safely (redact tokens & long key-like strings):**
   ```sh
   journalctl -u headscale --no-pager --since "-20 min" -n 200 \
     | sed -E 's/(hskey-[A-Za-z0-9_-]+|tskey-[A-Za-z0-9_-]+)/<REDACTED-KEY>/g'
   ```
   Match against verified log markers:
   - `failed to parse node.expiry, defaulting to no expiry` → `node.expiry` missing unit / bad format on 0.29
     (fix quoted `"4320h"` string via approved config change!).
   - `policy tests failed at boot; server starting anyway` → policy active at boot but its live `tests` failed;
     run `hs_ctl.sh policy-check /etc/headscale/policy.hujson` to confirm (`rc=1` means tests currently failing).
   - `the policy file changed and is refused; the last valid policy stays in force` (0.30) → active policy OK,
     **disk policy file differs and is bad**. Restore valid policy file on disk immediately (via `apply-policy.sh`
     or root restore of last-known-good file) so next restart doesn't fail. `live-policy-check --file` will show
     `matches_file: false` until disk file fixed.
   - `ERR reloading policy` (0.29) → check `policy get` / `live-policy-check --file` to see which policy is
     actually active (0.29 applies test-failing policies on SIGHUP!). If wrong policy active, re-run
     `apply-policy.sh` with last-known-good policy file and fresh human signature.
   - `listening without TLS but ServerURL does not start with http://` → `server_url` scheme mismatch (usually
     reverse proxy terminates TLS on 443 and backend HTTP on loopback is expected — warning appears when
     `server_url` is `https://` while headscale itself listens plain HTTP; that warning is expected behind
     TLS-terminating reverse proxy and benign IF `listen_addr` is loopback-only. Confirm loopback bind before ignoring!).
3. **Correlate with recent changes:** check latest `evidence_dir` / git log of policy & config repo for commits
   or reloads in last hour (`git log --since="1 hour ago" --oneline` in infra repo). If failure began immediately
   after a policy/config change, rollback path is fast and well-defined (see runbooks above).
4. **If issue is network reachability not coordinator process:** run external checks from a client outside
   server LAN:
   - `curl -Iv https://hs.example.com/health` (DNS resolves? cert valid? reverse proxy up? HTTP 200?)
   - `tailscale netcheck` (`UDP: true`? nearest DERP latency reasonable? `MappingVariesByDestIP: true` symmetric NAT?)
   - `tailscale status` (peers showing `direct <ip>:<port>` vs `relay "<region>"` — some relay use is normal
     behind CGNAT; all-relay is a signal).
   - On VPS verify IPv4 **and IPv6** firewall rules for 80/443 (and 3478 if embedded DERP) and `ss -tulpn`
     (`127.0.0.1:8080` listening; no public `8080`/`9090`).
5. **Decide next action and execute ONLY via human gate:**
   - Policy rollback / re-apply → `runbooks/policy-change.md` via `apply-policy.sh` with fresh human signature.
   - Config restore → `runbooks/policy-change.md` §5 (config-only change sequence).
   - Binary/DB rollback → `runbooks/upgrade.md` §6 decision tree (never flip binary alone across minor migration).
6. **Record incident summary:** `verifier` returns structured JSON verdict & findings; `lead` writes
   `<evidence_dir>/incident-report.json` and concise post-incident note for human (timeline, root cause,
   impact window including confirmation that data-plane WireGuard tunnels kept flowing if coordinator-only
   outage, fix applied, follow-up item to prevent recurrence — e.g. add a linter rule or test for it!).

## 4. Quick reference — "Do NOT" list during stress

- Do NOT restart-loop an exit-78 failed unit (`RestartPreventExitStatus=78` is there to protect you).
- Do NOT run `sqlite3 /var/lib/headscale/db.sqlite` write statements by hand on a live database.
- Do NOT `cp` a live `db.sqlite` or delete `-wal`/`-shm` files to "fix size" (WAL holds committed transactions).
- Do NOT "fix" an allow-all alert by deleting `policy.hujson` or setting `policy.path: ""` — that keeps allow-all!
  Replace with valid explicit policy file (even temporary `{"grants": []}` deny-all closes lateral traffic while
  you prepare correct policy — verify clients' essential flows before leaving deny-all active).
- Do NOT paste pre-auth keys, `noise_private.key`, OIDC secrets, or full raw `nodes list -o json` into XMPP rooms,
  GitHub issues, or chat. Use `nodes-summary` and hash/fingerprint metadata only.
