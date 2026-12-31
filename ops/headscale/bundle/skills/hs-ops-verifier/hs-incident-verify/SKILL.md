---
name: hs-incident-verify
description: Independent post-change verification gates and read-only incident triage for Headscale outages, DERP issues, policy allow-all states, and config failures.
---

# Incident Triage & Independent Verification (verifier)

You are read-only and independent. Never modify files via bash, never run `systemctl restart/reload`,
never send signals, never run any mutating `headscale` CLI command. Return a structured report to `lead`
(who writes it to the evidence directory) and escalate urgent items to the human.

## 1. Post-change verification gates (ALL required — never grade on HTTP 200 alone)

Run these against the production instance (using `hs_ctl.sh` with `--bin` and `--config` from work order):

1. **Process & systemd state:**
   ```sh
   systemctl is-active headscale
   systemctl show headscale -p ActiveState -p SubState -p Result -p NRestarts -p ExecMainStatus -p ExecStart
   ```
   - `ActiveState=active`, `SubState=running`, `NRestarts` not rapidly increasing.
   - **Special rule — exit status `78` (`EX_CONFIG`):** Headscale 0.30 exits `78` on rejected config or stored
     policy that fails validation, and 0.30's shipped systemd unit has `RestartPreventExitStatus=78` → systemd
     leaves unit in `failed` state without retrying. **Never recommend "restart loop until healthy" on 78.**
     Root cause is config/policy content: restore last-known-good config/policy via approved change.
2. **HTTP health endpoint:**
   ```sh
   hs_ctl.sh --bin <bin> --config /etc/headscale/config.yaml health
   ```
   Expects HTTP 200 and body `"status":"pass"`. On 0.30 `/health` returns `503` with reasons/warnings when
   unhealthy — report body details verbatim (redacted if sensitive).
3. **Policy conformance (catches silent allow-all!):**
   ```sh
   hs_ctl.sh --bin <bin> --config /etc/headscale/config.yaml live-policy-check --file /etc/headscale/policy.hujson
   ```
   - `ok: true`, `loaded: true`, `matches_file: true`, `explicit_rules_keys: true` required.
   - Verified failure modes this catches while `/health` is `200`:
     - `policy.path: ""` or policy file `{}` → server healthy with NO policy (`loaded: false`).
     - On 0.29: `policy.mode` invalid → server healthy ignoring policy (`policy get` fails → rc=1).
     - On 0.29: policy whose `tests` failed was applied on SIGHUP → live policy `matches_file` still true vs
       disk (since disk has bad policy) — so on 0.29 ALSO verify **policy tests passed** by running
       `hs_ctl.sh policy-check /etc/headscale/policy.hujson` (rc=0 means tests pass live on current nodes).
       Include this extra `policy-check` call in 0.29 post-policy verification!
4. **Node population delta:**
   ```sh
   hs_ctl.sh --bin <bin> --config /etc/headscale/config.yaml nodes-summary
   ```
   Compare `total_nodes`, `tagged_nodes`, `untagged_nodes`, and `names` against `plan.md` baseline. Note
   `online_nodes` only counts nodes currently reporting to control (`connectedToControl` on 0.30; `online`
   on 0.29 omitted when false) — an idle laptop being offline is normal; a node name disappearing entirely
   from `names` is NOT normal unless explicitly deleted in approved plan.
5. **Public ingress / TLS / relay checks:**
   - HTTPS certificate days remaining via openssl (public `server_url` host and port 443 — checks reverse proxy
     cert, not loopback backend):
     Resolve the actual `server_url` host from config via `yaml_subset` (never fragile `grep`/`sed` on YAML),
     then check certificate expiry (604800s = 7 days; alert if `-checkend` fails):
     ```sh
     H=$(python3 -c 'import sys; sys.path.insert(0, "/opt/headscale-ops/scripts"); from yaml_subset import parse_yaml; from urllib.parse import urlparse; print(urlparse(parse_yaml(open("/etc/headscale/config.yaml").read())["server_url"]).hostname)')
     echo | timeout 10 openssl s_client -connect "$H:443" -servername "$H" 2>/dev/null | timeout 10 openssl x509 -noout -checkend 604800 -dates
     ```
   - If `derp.server.enabled: true`: UDP 3478 STUN listening (`ss -lunp | grep 3478` read-only) and public
     reachability (external canary check if available). Note `ss`/`ip` work in host network namespace.
   - If canary host has `tailscale` installed and is logged in: `tailscale netcheck` (UDP connectivity, nearest
     DERP latency, `MappingVariesByDestIP`) and `tailscale status` (direct vs `relay` connections for critical
     peers) — read-only diagnostics.
6. **Version identity check:** `version -o json` via `hs_ctl.sh version` matches `target_version` of approved
   manifest (`version` vs `Version` JSON key handled by `approval` helpers; parse with python `.get("version") or .get("Version")`).

Verdict format (final message to `lead`):
```json
{
  "verdict": "pass | fail | degraded",
  "checked_at": "<UTC ISO>",
  "expected_version": "...",
  "actual_version": "...",
  "gates": {"systemd": true, "http_health": true, "policy_loaded_and_matches": true, "policy_tests_live": true, "nodes_baseline_ok": true, "tls_cert_ok": true},
  "deltas": ["..."],
  "blocking_issues": ["..."],
  "recommended_actions": ["..."]
}
```
`verdict` is `pass` ONLY if every required gate is true. Never paper over a failed gate as a note.

## 2. Event-driven incident triage matrix (woken by deterministic probe failure)

Deterministic monitor timers on the VPS produce `probe.json` with timestamps, unit properties, `/health`
status/body, disk free on filesystem of `/var/lib/headscale` (`df -Pm` / `stat -f`), sizes of `db.sqlite` and
`db.sqlite-wal`, TLS cert days remaining, backup age from latest manifest `created_at`, and `live-policy-check`
result. You consume `probe.json` and add read-only evidence.

### Failure domains and distinguishing evidence

| Failure domain | Typical evidence | Immediate human impact | Safe first action (human/approved gate executes — you only recommend) |
|---|---|---|---|
| **Coordinator down (process crash or stopped)** | `ActiveState=inactive` or `failed`, `NRestarts` rising or systemd gave up; `journalctl -u headscale --since "-20 min" --no-pager` tail (check config error / DB lock / port bind / OOM `dmesg` not readable by non-root — check `journalctl -k` if allowed) | Existing WireGuard P2P tunnels **keep flowing** on cached netmaps & unexpired keys; new joins, logins, key rotation, revocation, ACL pushes stop | Check if `ExecMainStatus=78` (config/policy rejected → restore last-known-good config/policy, don't blind-restart). Otherwise if single clean crash and last config unchanged: approved single restart via gated wrapper (not agent-run). Escalate P1/P2 by whether joins needed now |
| **Coordinator up, `/health` non-200 (`503` on 0.30)** | `/health` body lists failing checks (`status`/`warnings`); DERP map empty? OIDC unreachable? | Control plane degraded | Read journal for specific failed component; never assume healthy |
| **Policy allow-all active (critical security incident!)** | `live-policy-check` `loaded: false` or policy is `{}`/`policy.path` empty; `/health` 200 | **All tailnet nodes can talk freely — lateral movement open** | **P1 security**: page human immediately via out-of-band channel; restore last-known-good explicit policy file via approved policy rollback (`apply-policy.sh` with human-signed manifest — or emergency OOB console edit if tailnet compromise suspected). Do not expose node IPs/keys while paging |
| **Policy drift (live policy ≠ reviewed git policy)** | `live-policy-check` `matches_file: false` | ACLs not what review approved | Determine cause (manual `systemctl reload` after uncommitted local edit; DB policy mode mismatch; 0.29 failed reload). Restore reviewed policy file via `apply-policy.sh` after human approval |
| **TLS cert expired / reverse proxy down** | `openssl x509 -checkend` fails, `curl -Iv https://<server_url>/health` TLS error from **external** canary while `127.0.0.1` health is 200 | New client logins & DERP-over-HTTPS (if proxied on 443) fail; existing peers may continue on cached control state | Check Caddy/nginx unit state (`systemctl is-active caddy nginx`), ACME logs (DNS-01 credential expiry? HTTP-01 port 80 blocked?); do not touch Headscale DB. Check `systemctl reload caddy` after config validate (`caddy validate`) — only via human/approved wrapper |
| **UDP blocked / STUN unreachable / hard NAT relaying** | `tailscale netcheck` from canary shows `UDP: false` or high DERP latency; peers in `tailscale status` mostly `relay` | P2P fails → traffic relays (higher latency/lower throughput), still encrypted | Verify UDP 3478 open in VPS firewall/security group (and **IPv6** rules — 0.30 `listen_addr` dual-stack, cloud security groups vs `ufw` IPv4-only gaps); verify `derp.stun_listen_addr` config; check embedded DERP `verify_clients` if enabled; check Tailscale public DERP map reachability or own DERP nodes up; consider customer **Peer Relays** on reachable VPS nodes |
| **Dependency on Tailscale Inc public DERP map failing** | Logs show `derp` map fetch failures (`derp.urls` pointing to `controlplane.tailscale.com/derpmap/default`) and `initial DERPMap is empty` (if no local `derp.paths` and embedded DERP disabled) | Headscale refuses startup on empty initial DERPMap (`initial DERPMap is empty, Headscale requires at least one entry` — verified!) | Restore network access to DERP map URL OR configure own DERP in `derp.paths` / embedded DERP so headscale doesn't depend on Tailscale's URL at boot. Always back up config with working local DERP map |
| **OIDC IdP down blocking Headscale restart** | Config `only_start_if_oidc_is_available: true`; logs show OIDC provider fetch/health failure at startup | Headscale won't finish starting while IdP unreachable | Restore IdP connectivity or approved config change to disable start-blocking (`false` on 0.29 — verify 0.30 key via `check all` hint) then start |
| **CLI hangs ~30s** | `headscale` CLI commands including `help`/`health` slow ~30s while `/health` HTTP responds fast | Monitoring scripts time out, operators think server hung | Known 0.29.7+ issue #3639 (update check reaching GitHub on CLI startup). Verify `disable_check_updates: true` in 0.29 config (0.30 `check_updates: false`), check egress to GitHub from server. `hs_ctl.sh` already uses `timeout` and HTTP `/health` |
| **Disk full / SQLite WAL bloat** | `df -Pm /var/lib/headscale` near 0; `db.sqlite-wal` multi-GB; `database.sqlite.wal_autocheckpoint` or long read txn blocking checkpoint | SQLite writes fail, migrations fail, headscale crashes | P1: clear non-DB temp junk only via human-approved cleanup (never `rm` in `/var/lib/headscale` blindly, never delete `*-wal`/`*-shm` manually!). Check backup staging dirs or huge logs filled disk; expand disk or rotate logs with human approval |
| **Key/credential expiries** | Nodes suddenly unable to login; tagged vs untagged expiry semantics; pre-auth keys expired (1–90 day lifetime; default 90d); OIDC token expiry | Affected nodes drop off on next key check | Check `nodes-summary` `nodes_without_expiry` vs `expiry` timestamps (`expired_flag`), node config `node.expiry` parse warnings (`journalctl` grep `failed to parse node.expiry` — exact 0.29 warning line we verified!). Rotate pre-auth keys via approved admin runbook — agents never handle raw new key strings in reports (pipe directly into root-owned credential file) |
| **Client below minimum version after server upgrade** | Clients on `< min_client_version` rejected; startup log line `Clients with a lower minimum version will be rejected minimum_version=v1.86` | Old clients cannot connect | Upgrade affected client packages/apps (rollout plan should have prevented this); never lower server security floor without upstream doc confirmation |

### Log evidence commands (read-only, time-bounded, redacted)

Always pass `--no-pager` and a bounded time window, and filter/redact before putting into context:
```sh
journalctl -u headscale --no-pager --since "-15 min" -n 200 | sed -E 's/(hskey-[A-Za-z0-9_-]+|tskey-[A-Za-z0-9_-]+|[A-Za-z0-9_-]{40,})/<REDACTED>/g'
```
Watch specifically for these verified log strings:
- `WRN failed to parse node.expiry, defaulting to no expiry` (0.29 expiry silently disabled!)
- `WRN policy tests failed at boot; server starting anyway` (both series — policy active but tests failing!)
- `ERR reloading policy` (0.29 — policy reload error; remember 0.29 applies test-failing policies anyway!)
- `the policy file changed and is refused; the last valid policy stays in force` (0.30 — file on disk now differs from active policy; must restore file on disk before any restart!)
- `WRN listening without TLS but ServerURL does not start with http://` (mismatch between TLS serving and `server_url` scheme)
- `initial DERPMap is empty` / `derp.urls has no value` (DERP map config issue)

## 3. Escalation template (for `lead` to deliver to human via GitHub issue / XMPP / pager)

```
[HEADSCALE <P1|P2|P3>] <short title>
Detected (UTC): <timestamp> | Series: 0.29|0.30 | Host: <hostname>
Impact: <coord-only / policy allow-all / relay degraded / backup un-restorable>
Key evidence:
  - systemd ActiveState/SubState/NRestarts/ExecMainStatus: ...
  - /health HTTP status & body: ...
  - live-policy-check loaded/matches: ...
  - node baseline vs current counts: ...
Most likely cause: ...
DO NOT do: <e.g. do not restart-loop exit 78; do not restore old DB over live writes>
Recommended approved action (runbook ref): <exact runbook section + command/wrapper for human>
Break-glass access: <provider console / public mgmt IP SSH — NEVER tailnet-only>
```
