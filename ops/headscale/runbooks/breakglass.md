# Runbook: Out-of-Band (Break-Glass) Recovery — Lockout & Root-of-Trust Incidents

Use this runbook when normal administration paths fail: locked out of tailnet after an ACL mistake, Headscale
won't start and won't accept connections, corrupted/stuck policy file, expired TLS certificate breaking login
pages, lost `noise_private.key`, or suspected compromise of the VPS or tailnet.

**Key principle:** the break-glass path must be completely independent of the Headscale coordination service
and tailnet policy you are repairing.

## 1. Independent access paths (establish & test BEFORE incidents)

Maintain **two** independent access paths to the Headscale VPS and document them in your password/ops vault:

1. **VPS provider out-of-band console / rescue mode** (web VNC/serial console or provider rescue boot with
   root password/SSH key injection via provider panel). Test logging into it once per quarter (rotate quarterly
   test date note — takes 2 minutes). Provider console survives host firewall misconfigurations (as long as
   console service itself is network-independent serial/VNC) and broken sshd configs.
2. **Public-IP key-only break-glass SSH** (`sshd` bound to public management IP, port `22` or custom port,
   `PasswordAuthentication no`, dedicated `hsops-admin` user in `sudo` group with public key in
   `/etc/ssh/sshd_config.d/10-breakglass.conf` `AllowUsers`). Firewall allows TCP port from your admin IP(s)
   (`ufw allow from <admin-ip> to any port 22 proto tcp`) — or all IPs if you have dynamic home/phone IPs
   (key-only auth keeps brute-force safe; consider Fail2ban optional).
   - Never use Tailscale SSH (`tailscale set --ssh` or policy `ssh` rules) as your *only* admin path to the
     Headscale server: policy errors, OIDC check failures, or headscale outages break tailnet SSH itself.

Also store offline in your vault (encrypted, e.g. age/sops or password manager — **never** in LLM context):
- Server admin credentials / recovery codes for VPS provider and OIDC identity provider admin account
  (so you can recover if OIDC client secret or MFA device is lost — note if OIDC is sole user login method and
  IdP is down, pre-auth keys or existing sessions still work for local admin CLI via unix socket!).
- The `age` **private identity** matching backup `age` recipients (needed to decrypt `db.sqlite` backups).
- Your human Ed25519 signing private key backup (passphrase-protected) — without it you cannot sign new
  manifests for `local-wrapper` gates, though **root via break-glass SSH can always fix files manually** (gates
  protect against autonomous agents, not against human root on the console).

## 2. Scenario A — Locked out by tailnet ACL / policy rule (server itself healthy)

Symptoms: `ssh <node>.<base_domain>` fails or Tailscale SSH times out, DSH Web over tailnet unreachable, but
coordinator `curl -fsS https://hs.example.com/health` from outside returns `200`.

1. Log in via **break-glass public-IP SSH** (`ssh hsops-admin@<VPS_public_ip>`) or provider console.
2. Confirm server and live policy state:
   ```sh
   sudo curl -fsS http://127.0.0.1:8080/health
   sudo /opt/headscale-ops/scripts/hs_ctl.sh --config /etc/headscale/config.yaml live-policy-check
   sudo /opt/headscale-ops/scripts/hs_ctl.sh --config /etc/headscale/config.yaml live-policy-check --file /etc/headscale/policy.hujson
   ```
   - If `matches_file: false` (live policy differs from disk policy file): server is enforcing something
     different from `/etc/headscale/policy.hujson` — check `sudo headscale -c /etc/headscale/config.yaml policy get -o json`
     or recent `journalctl -u headscale` for `the policy file changed and is refused`.
3. Recover to a known-good policy as root (human root action — legitimate break-glass, not agent action):
   - Restore last-known-good policy file from git checkout of policy repo (`git show HEAD~1:policy/policy.hujson`)
     or wrapper backup `/etc/headscale/.policy.prev-<run_id>.hujson` (list with `ls -lt /etc/headscale/.policy.prev-*`
     — `.prev` backups were created by wrapper before change, mode `0600` root-owned!).
   - Validate before reload:
     ```sh
     sudo cp /path/to/good-policy.hujson /etc/headscale/.policy.restore && sudo mv -Tf /etc/headscale/.policy.restore /etc/headscale/policy.hujson
     sudo /opt/headscale-ops/scripts/hs_policy_lint.py /etc/headscale/policy.hujson
     # Pre-check on 0.29 (non-mutating!) before reload:
     sudo /opt/headscale-ops/scripts/hs_ctl.sh --config /etc/headscale/config.yaml policy-check /etc/headscale/policy.hujson
     # Reload and verify live policy matches file:
     sudo systemctl reload headscale   # or on 0.30: sudo /opt/headscale/current/headscale -c /etc/headscale/config.yaml policy reload
     sudo /opt/headscale-ops/scripts/hs_ctl.sh --config /etc/headscale/config.yaml live-policy-check --file /etc/headscale/policy.hujson
     ```
   - If tailnet policy file is missing/corrupt and you need emergency connectivity for specific admin IPs only:
     create a minimal reviewed policy allowing your admin user to your admin node on SSH port 22 (NOT `{}` allow-all
     unless short emergency lab isolation justified — prefer explicit allow for `admin1@` → tag/IP), lint, reload,
     verify. Do **not** leave `{}` or empty policy behind afterwards.
4. Test tailnet SSH from a client, then immediately audit git history for why bad policy reached prod and add
   a `tests` assertion that would have caught it (e.g. test admin group can reach management port, note live
   user/tag test node prerequisites).

## 3. Scenario B — Headscale will not start after config or policy edit (exit 78 or exit 1)

1. Via break-glass SSH:
   ```sh
   sudo systemctl status headscale --no-pager -l
   sudo systemctl show headscale -p ExecMainStatus -p Result -p NRestarts
   sudo journalctl -u headscale --no-pager -n 80
   ```
   - `ExecMainStatus == 78` (0.30): config strict key error or stored policy validation error. Error message
     names exact file, line, `current:` and `hint:` (`check all` error text). Also inspect wrapper's automatic
     backup copies `/etc/headscale/.config.prev-*` and `/etc/headscale/.policy.prev-*`.
   - Exit `1` with `loading policy: ... no such file` → `policy.path` points to missing file — fix path or
     restore file before starting.
2. Run offline preflight as root on candidate fix BEFORE starting again (safe commands):
   - 0.30: `/opt/headscale/releases/<ver>/headscale check all /etc/headscale/config.yaml`
     (offline; reads files, does not touch DB — verified) and `/opt/headscale/current/headscale check policy /etc/headscale/policy.hujson`.
   - 0.29: use `hs_ctl.sh --bin /opt/headscale/current/headscale --config /etc/headscale/config.yaml config-check /etc/headscale/config.yaml`
     (runs isolated temp `configtest` — never raw `configtest` directly on prod config because it opens/migrates DB).
3. Restore previous config/policy from `.prev` backups or git, re-run offline preflight, then start **once**:
   `sudo systemctl start headscale` and run post-change checks (health + `live-policy-check --file`).
4. If unit override drop-in for 0.30 is incompatible while reverting to 0.29 binary: remove
   `/etc/systemd/system/headscale.service.d/20-0.30-hardening.conf` (`mv` into `/root/dropins-backup/`), run
   `sudo systemctl daemon-reload`, restore `config.yaml` 0.29 syntax (`disable_check_updates: true`, gRPC key if
   used — optional to omit), flip `/opt/headscale/current` to old version dir — **only if DB was not migrated**.
   If DB was already migrated by 0.30, follow `runbooks/upgrade.md` §6 Case B snapshot restore procedure.

## 4. Scenario C — TLS certificate expired or DNS broken so phones/laptops can't log in

- Check public reachability from external host: `curl -Iv https://hs.example.com/health`.
- On VPS via break-glass SSH:
  - Check `systemctl is-active caddy nginx`, `caddy validate --config /etc/caddy/Caddyfile` (or `nginx -t`).
  - Check cert files/expiry: `sudo ls -la /var/lib/caddy` (Caddy data dir) and journal for ACME errors
    (`journalctl -u caddy --no-pager -n 100` — look for ACME HTTP-01 port 80 timeout, DNS-01 API credential
    failure, rate limits from Let's Encrypt).
  - Common causes: `ufw` port 80 closed blocking HTTP-01 renewal (open port 80 or switch ACME to DNS-01), DNS `A`
    record changed/VPS IP changed (update DNS provider panel directly — verify `dig +short hs.example.com` from
    external resolver `dig @1.1.1.1 hs.example.com`), Caddy systemd unit failed.
  - Fix Caddyfile with backup copy (`cp /etc/caddy/Caddyfile /root/Caddyfile.bak`), `caddy validate`, `systemctl
    reload caddy`, re-test `curl -Iv https://hs.example.com/health` externally. Never disable TLS validation
    (`insecure` flags) on clients as a permanent workaround — fix cert or DNS properly.

## 5. Scenario D — Lost/corrupted `noise_private.key` (server cryptographic identity lost)

Symptoms: Noise handshake errors from all clients; `/var/lib/headscale/noise_private.key` missing, zero-byte,
or permissions changed after manual root mistake.

1. **Do NOT let Headscale silently auto-generate a fresh key and call it recovered** — auto-generating a new
   Noise key means the server presents a different identity and clients lose their Noise trust association
   (forcing widespread re-login / registration friction).
2. Recover the original key from a verified backup (`hs_backup.py` archives include `noise_private.key`):
   - Stop service: `systemctl stop headscale`.
   - Decrypt backup archive on an offline/staging workstation using your `age` identity (`hs_backup.py verify`),
     securely transfer **only** `noise_private.key` over SSH back to VPS root-only temp file (`0600`).
   - Install with exact ownership and permissions: `install -m 0600 -o headscale -g headscale <keyfile> /var/lib/headscale/noise_private.key`.
   - Verify file non-empty and binary length expected (Ed25519/Curve25519 private key file format as written by
     headscale — compare byte size against `manifest.json` `size_bytes` entry for that file!).
   - Start service, verify `/health` and have 2 test clients reconnect without re-enrollment (`tailscale status`).
3. Only if **no backup of the original Noise key exists**: generate fresh key by letting headscale create it
   (or `headscale generate private-key` — check `headscale generate --help` on your version before using) and
   communicate clearly to all users that nodes will need to re-login (`tailscale login --login-server https://hs.example.com`
   or `tailscale up --force-reauth`). Treat this as a security review trigger too (how did root-only `0600` key
   get lost without tampering?).

## 6. Scenario E — Suspected VPS compromise or rogue node inside tailnet

1. From an **uncompromised** machine, access VPS via provider OOB console (safest if host root might be compromised)
   or clean break-glass host:
   - Snapshot evidence first if forensics desired (`hs_backup.py` online copy or `sqlite3 .backup` via root while
     running — avoid powering off before capturing volatile state if incident response plan requires).
   - Stop `headscale` or firewall-block public ingress temporarily if active exploitation ongoing (remember
     peer-to-peer WireGuard tunnels between already-connected peers may persist until client side keys/netmaps
     expire — blocking coordinator stops new joins and netmap pushes, not existing P2P data paths!).
2. **Remove compromised node from netmap:** on VPS local CLI socket (`unix_socket` root):
   - 0.29: `headscale -c /etc/headscale/config.yaml nodes expire -i <id>` and `nodes delete -i <id>` (verified flags:
     `-i` on 0.29); 0.30: `headscale nodes expire <id>` and `headscale nodes delete <id>` (positional IDs).
   - Removing node updates netmap so healthy peers drop its peer entry when they next sync.
3. **Rotate trust roots if host/keys exposure suspected:**
   - Rotate OIDC client secret / API keys / auth keys (0.29 `preauthkeys expire -i <id>`, 0.30 `auth keys delete <id>`),
     rotate user passwords/IdP sessions, and if VPS OS itself may be compromised **rebuild the VPS from clean
     Debian image** and restore `db.sqlite` + original `noise_private.key` + clean git-reviewed config/policy
     from verified backups onto fresh host — never trust a compromised OS root for a VPN coordinator.
   - Check `noise_private.key` theft impact: if host root was compromised, assume Noise server private key is
     stolen → attackers with that key + network MITM could impersonate coordination server to clients. Plan
     Noise key rotation + node re-authentication under human incident command (thorough procedure requires
     coordinating client re-logins across fleet — document explicit runbook before ever attempting key rotation).

## 7. Post-incident checklist (always finish these)

1. Break-glass access still works from a second terminal (test it again after changes).
2. `hs_probe.sh` returns `severity: ok` (or only expected documented warnings).
3. `live-policy-check --file` shows `loaded: true` and `matches_file: true` and policy passes `hs_policy_lint.py`.
4. Latest backup created and verified post-recovery (`hs_root_backup.sh` manual run by root, then `hs_backup.py verify` on staging).
5. Update post-mortem / lessons-learned with concrete script/linter/test fix (never just "agent should be more careful").
   Add regression tests to `scripts/tests/` and run `scripts/verify_bundle.sh`.
