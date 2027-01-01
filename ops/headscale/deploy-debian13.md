# Production Deployment Guide — Headscale on Debian 13 + Agent Maintenance Team

This guide deploys a production Headscale coordinator on a fresh **Debian 13 (trixie)** VPS (systemd),
behind Caddy TLS on port 443, with deterministic backup & probe timers and the human-gated agent team.

Conventions used throughout (must stay consistent for wrappers to work):
- Release binary layout: `/opt/headscale/releases/<ver>/headscale` with active symlink **`/opt/headscale/current`**.
  (Our `apply-release.sh` wrapper manages this symlink; `hs_ctl.sh` and backup/probe scripts automatically prefer
  `/opt/headscale/current/headscale` when present, else `/usr/bin/headscale`.)
- Config: **`/etc/headscale/config.yaml`**; policy: **`/etc/headscale/policy.hujson`** with `policy.mode: file`
  (`policy.path` is absolute and must exist **before** starting headscale).
- Agent tooling installed root-owned read-only at **`HS_OPS_HOME=/opt/headscale-ops`**.
- Root wrappers installed at **`/usr/local/libexec/hs-ops/`**.
- Root wrapper config at `/etc/headscale-ops/wrapper.conf`; backup config at `/etc/headscale-ops/backup.conf`.

> **Lockout prevention rule #1:** Do all setup from an SSH session connected to the VPS **public IP** while
> keeping that initial root/admin SSH session open until firewall, sshd, and tailnet access are each verified
> from a **second** terminal. Confirm your provider's out-of-band web/serial console login works **before**
> touching firewall rules or ACLs.

---

## 0. Prerequisites & DNS

- VPS with public IPv4 (and optionally public IPv6), Debian 13, root SSH access via provider key.
- Domain name you control: create DNS `A` record `hs.example.com → <VPS IPv4>` (and `AAAA` if IPv6 configured).
  In all files below, replace `hs.example.com` with your domain and `example.com` base domains consistently.
- Choose overlay IPv4/IPv6 prefixes (default `100.64.0.0/10` and `fd7a:115c:a1e0::/48` are fine and verified
  with clients; custom subsets must avoid `100.115.92.0/23` on 0.30 and stay inside CGNAT/ULA).
- Human admin user name inside Headscale: reference policy uses `admin1` (policy selector `"admin1@"`).
  If you prefer a different name/email, update `groups.group:admins` in `policy.hujson` **before** starting.

---

## 1. Install OS packages, create users and directories

```sh
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  ca-certificates curl openssl python3 age rsync util-linux openssh-server ufw

# Dedicated system account for the Headscale server:
if ! id -u headscale >/dev/null 2>&1; then
  useradd --system --home-dir /var/lib/headscale --shell /usr/sbin/nologin headscale
fi

# Unprivileged Unix user(s) for agents. hsops-operator is the ONLY one allowed to sudo wrappers.
useradd --system --create-home --home-dir /var/lib/hsops --shell /usr/sbin/nologin hsops 2>/dev/null || true
useradd --system --create-home --home-dir /var/lib/hsops-operator --shell /bin/bash hsops-operator 2>/dev/null || true

install -d -m 0750 -o root -g headscale /etc/headscale
install -d -m 0750 -o headscale -g headscale /var/lib/headscale
install -d -m 0755 -o root -g root /opt/headscale/releases /opt/headscale-ops
install -d -m 0755 -o root -g root /usr/local/libexec/hs-ops
install -d -m 0750 -o root -g root /etc/headscale-ops /var/lib/headscale-ops /var/backups/headscale
# Export dir readable by unprivileged agents (contains ONLY non-secret probe/inventory JSON):
install -d -m 0755 -o root -g root /var/lib/hs-ops-export

# Human private age identity stays OFF the VPS; generate a backup recipient keypair on your laptop/ops host:
#   age-keygen -o age-backup-identity.txt      # contains public age1... recipient on first line ("Public key: age1...")
```

Verify Python stdlib has `sqlite3` on system `/usr/bin/python3` (no PyYAML needed — our scripts never import it):
```sh
/usr/bin/python3 -c 'import sqlite3, ssl, json, hashlib; print("python stdlib OK:", sqlite3.sqlite_version)'
```

---

## 2. Break-glass SSH and firewall (both IPv4 and IPv6)

1. **Key-only `sshd` on public IP** (independent of tailnet — never rely solely on Tailscale SSH which dies
   if Headscale or policy breaks). Drop a config snippet `/etc/ssh/sshd_config.d/10-breakglass.conf`:
   ```
   PasswordAuthentication no
   KbdInteractiveAuthentication no
   PermitRootLogin prohibit-password
   AllowUsers hsops-admin root
   ```
   Create `hsops-admin` with `sudo` for humans (`useradd -m -s /bin/bash hsops-admin && usermod -aG sudo hsops-admin`,
   install your public key into `/home/hsops-admin/.ssh/authorized_keys` with `0700`/`0600` perms and correct ownership).
   Validate and reload:
   ```sh
   sshd -t && systemctl reload ssh
   ```
   **From a second laptop terminal**, confirm `ssh hsops-admin@<VPS_IP>` works and `sudo -v` works. Only then continue.

2. **Firewall (UFW)** — allow only SSH (restrict source IP if you have a static IP), HTTP-01 ACME, and HTTPS.
   If you plan to enable **embedded DERP** (`derp.server.enabled: true`), also allow UDP `3478`.
   ```sh
   ufw default deny incoming
   ufw default allow outgoing
   # Restrict SSH to your admin IP(s) if static:
   # ufw allow from 203.0.113.10 to any port 22 proto tcp
   ufw allow 22/tcp
   ufw allow 80/tcp
   ufw allow 443/tcp
   # Only if embedded DERP enabled:
   # ufw allow 3478/udp
   ufw status verbose   # verify IPv6 entries appear too (check /etc/default/ufw IPV6=yes)
   ```
   Apply after verifying `ufw status` looks right: `ufw enable` (confirm `y`).
   Explicitly **do not** allow public `8080` (Headscale HTTP), `9090` (`/metrics` + `/debug`), or `50443` (0.29 gRPC).
   Headscale also binds only `127.0.0.1:8080` in our config, giving defense in depth. If IPv6 is active on your
   VPS, verify from an external IPv6-capable host that `8080` and `9090` are unreachable over IPv6 too.

---

## 3. Download and SHA-256 verify Headscale binary (`/opt` layout)

Use a `stable` release. At verification date `v0.29.9` is the latest stable (`v0.30.0-beta.1` is a beta —
use 0.30 only once stable is released and after full rehearsal per `runbooks/upgrade.md`).

```sh
VER=0.29.9   # set exact stable version (e.g. 0.29.9 -> tag v0.29.9)
STAGE="$(mktemp -d)"
curl -fsSL --max-time 30 -o "$STAGE/checksums.txt" \
  "https://github.com/juanfont/headscale/releases/download/v${VER}/checksums.txt"
curl -fsSL --max-time 120 -o "$STAGE/headscale_${VER}_linux_amd64" \
  "https://github.com/juanfont/headscale/releases/download/v${VER}/headscale_${VER}_linux_amd64"
(cd "$STAGE" && grep -E " headscale_${VER}_linux_amd64$" checksums.txt | sha256sum -c -)
# Expected output line: headscale_0.29.9_linux_amd64: OK

install -d -m 0755 -o root -g root "/opt/headscale/releases/$VER"
install -m 0755 -o root -g root "$STAGE/headscale_${VER}_linux_amd64" "/opt/headscale/releases/$VER/headscale"
ln -s "/opt/headscale/releases/$VER" /opt/headscale/.current.new
mv -Tf /opt/headscale/.current.new /opt/headscale/current
rm -rf "$STAGE"
/opt/headscale/current/headscale version -o json
```
Do **not** install a second copy via `.deb` afterwards (that would create `/usr/lib/systemd/system/headscale.service`
running `/usr/bin/headscale` — though our `/etc/systemd/system/headscale.service` overrides it by systemd's unit
precedence, avoid confusion and run **one** unit and **one** installation method).

---

## 4. Install root-owned agent scripts & config/policy

```sh
# Copy ops/headscale directory contents from your trusted repo checkout into root-owned /opt/headscale-ops.
# Set REPO_SRC to your checkout path:
REPO_SRC=/tmp/hs-repo/ops/headscale
rsync -a --delete --exclude='__pycache__' "$REPO_SRC/" /opt/headscale-ops/
chown -R root:root /opt/headscale-ops
chmod -R go-w /opt/headscale-ops          # ensure group/other cannot write
chmod 0755 /opt/headscale-ops/scripts/*.py /opt/headscale-ops/scripts/*.sh

# Verify scripts still pass self-checks on this VPS's /usr/bin/python3:
/opt/headscale-ops/scripts/hs_policy_lint.py /opt/headscale-ops/examples/policy.example.hujson --strict-warnings >/dev/null
/opt/headscale-ops/scripts/hs_policy_lint.py /opt/headscale-ops/examples/policy.bad-allow-all.hujson >/dev/null && exit 1 || true  # must fail (exit 1)
```

Install config and policy. Customize `server_url` and policy `group:admins` first on a staging copy or via an editor:
```sh
# 1. Install policy FIRST (nonexistent policy.path prevents startup!):
install -m 0644 -o root -g headscale /opt/headscale-ops/examples/policy.example.hujson /etc/headscale/policy.hujson
# 2. Install config and edit server_url to your https domain:
install -m 0640 -o root -g headscale /opt/headscale-ops/examples/config.0.29.example.yaml /etc/headscale/config.yaml
sed -i 's#https://hs.example.com#https://YOUR-DOMAIN.example#g' /etc/headscale/config.yaml

# 3. Lint config + policy + isolated binary preflight before first start:
/opt/headscale-ops/scripts/hs_ctl.sh --bin /opt/headscale/current/headscale --config /etc/headscale/config.yaml \
  config-check /etc/headscale/config.yaml
# Must exit 0 with "ok": true and zero errors/warnings from static lint (binary preflight also ok).
# Note: if linter warns about anything, fix config before starting. Never use --allow-http or --allow-public-listen here.
```

Install systemd unit:
```sh
install -m 0644 /opt/headscale-ops/examples/systemd/headscale.service /etc/systemd/system/headscale.service
systemctl daemon-reload
# Do NOT enable/start yet until Caddy TLS is ready and policy check is clean (or start now on loopback and verify local health):
systemctl enable headscale
systemctl start headscale
sleep 2
systemctl is-active headscale
curl -fsS http://127.0.0.1:8080/health    # expected: {"status":"pass"}
/opt/headscale-ops/scripts/hs_ctl.sh --bin /opt/headscale/current/headscale live-policy-check --file /etc/headscale/policy.hujson
# Must print "ok": true, "matches_file": true — proves policy actually loaded, not allow-all!
```

---

## 5. TLS reverse proxy on 443 with Caddy

Install Caddy using the official instructions (`https://caddyserver.com/docs/install#debian-ubuntu-raspbian`)
so APT upgrades and ACME renewal timers come from Caddy's maintained repo.

Write `/etc/caddy/Caddyfile` (replace domain):
```
hs.example.com {
    encode zstd gzip
    # Immediate flush helps long-poll/map streaming responsiveness:
    reverse_proxy 127.0.0.1:8080 {
        flush_interval -1
    }
}
```
Validate and apply:
```sh
caddy validate --config /etc/caddy/Caddyfile
systemctl reload caddy
```
**From your laptop (external network)**, verify:
```sh
curl -fsS https://hs.example.com/health
echo | openssl s_client -connect hs.example.com:443 -servername hs.example.com 2>/dev/null | openssl x509 -noout -dates -subject
```
Expect `{"status":"pass"}` and a Let's Encrypt (or your CA) cert with ≥30 days validity. Caddy renews ACME
automatically via HTTP-01 (port 80) or TLS-ALPN-01 (port 443); keep `ufw` port 80 open if using HTTP-01.

---

## 6. Create users and enroll first nodes (0.29 verified commands)

Our reference policy allows:
- `autogroup:member` (untagged human user devices) → `tag:server` on `tcp:443`
- `tag:client` → `tag:server` on `tcp:443`
- `group:admins` (`admin1@`) → `tag:server` on `tcp:22` and SSH `action: check` (`autogroup:nonroot`).

### Create the admin user
```sh
HSCTL=/opt/headscale-ops/scripts/hs_ctl.sh
/opt/headscale/current/headscale -c /etc/headscale/config.yaml users create admin1
/opt/headscale/current/headscale -c /etc/headscale/config.yaml users list -o json
# Note the numeric user ID from users list (user 1 if first). Policy user selector "admin1@" matches username admin1.
```
*(Caution: `users list -o json` is fine to view locally as root — it does not print pre-auth key secrets, but keep terminal private.)*

### Enroll a human laptop or phone (untagged user device — no pre-auth key needed)
Install official Tailscale client from `https://tailscale.com/download` (or distro repo — ensure client ≥
`v1.80.0` for 0.29). Then:
- **Linux CLI:** `sudo tailscale up --login-server https://hs.example.com`
  → prints an authentication/registration URL (`https://hs.example.com/register/...` or similar). Open that
  URL in a browser signed into Headscale (or use the printed auth identifier). To approve via local CLI on
  0.29, `tailscale login` prints the node/auth key ID — check `headscale auth --help` and `headscale nodes --help`
  on your exact version for the current registration subcommand (`headscale auth register --auth-id <id> --user admin1`
  is verified syntax on `0.29.9`; note `nodes register` is deprecated on 0.29).
- **iOS / Android:** open Tailscale app settings → **Use custom coordination server** (iOS: top-right options;
  Android: ⋮ → Accounts → Use an alternate server) → enter `https://hs.example.com` → log in. Verified Headscale
  docs note Android forgets alternate server on logout and auth key on re-login — re-enter server URL if that happens.
  *(On 0.30 the server minimum client version is v1.86.0 — check app version on older phones.)*

### Enroll a tagged server (`tag:server`) with a short-lived pre-auth key
Run on the Headscale VPS as root (pre-auth key strings are **secrets** — never `echo` them or paste them into chat,
tickets, or LLM prompts):
```sh
CFG=/etc/headscale/config.yaml
HS=/opt/headscale/current/headscale

# 0.29 syntax (verified live on v0.29.9):
#   --user takes numeric user ID (1 = first user); default --expiration is 1h;
#   without --reusable the key is single-use; -o json returns {"key": "hskey-auth-...", "id": ..., "expiration": ...}.
#   Note: 0.29 does NOT reject tags missing from tagOwners at key-creation time (verified) — keep tags aligned with tagOwners.
KEY="$("$HS" -c "$CFG" preauthkeys create --user 1 --tags tag:server --expiration 1h -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["key"])')"

# Transfer over a trusted root SSH channel directly into tailscale up on target host, without writing to disk:
# Cleanest stdin pattern (key never appears in remote argv, remote shell history, or logs):
printf '%s' "$KEY" | ssh root@<target-node-ip> 'read -r K; tailscale up --login-server https://hs.example.com --auth-key "$K"'
unset KEY

# Revoke an unused key on 0.29 by numeric key ID (from preauthkeys list -o json):
#   "$HS" -c "$CFG" preauthkeys expire -i <key_id>     (0.30 equivalent: headscale auth keys delete <id>)
```
For reusable enrollment keys, add `--reusable` explicitly, store the value only in a root-only `0600` file or
secret manager (consumed via systemd `LoadCredential` on the client host), and track expiry timestamps in a
non-secret inventory note. On **0.30** the command changes to `headscale auth keys create <owner>` where `<owner>`
can be a username/email/ID or comma-separated tags (which must be in `tagOwners`), `-e`/`--expiry` sets lifetime
(default `1h`), `-o json | jq -r .key` extracts the key (verified from 0.30.0-beta.1 `--help`).

### Verify from a client
On an enrolled `admin1` client:
```sh
tailscale status
tailscale ping <server-node-name>
# Verify policy gates: test allowed vs denied port (adjust <server> name/IP from tailscale status):
curl -I --max-time 5 https://<server-overlay-ip>/   # or your service port
```

---

## 7. Deterministic backup and probe timers (no LLM tokens on cron)

### Backups (`age` encryption required)
Install `age` (already installed in §1). Put public `age1...` recipient in `/etc/headscale-ops/backup.conf`:
```sh
cat > /etc/headscale-ops/backup.conf <<'EOF'
# Root-only (0600 root:root) config for hs_root_backup.sh — NEVER write this script for agents via sudo.
HS_BACKUP_AGE_RECIPIENT="age1replace-with-your-public-recipient-key"
# Off-box sync command (recommended): rclone config kept OUTSIDE /root because systemd unit sets ProtectHome=true.
# Example:
# HS_BACKUP_OFFBOX_CMD='rclone --config /etc/rclone/rclone.conf copyto "$BACKUP_ARCHIVE" remote:headscale-backups/ && rclone --config /etc/rclone/rclone.conf copyto "$BACKUP_MANIFEST" remote:headscale-backups/'
HS_BACKUP_OFFBOX_CMD=""
EOF
chmod 0600 /etc/headscale-ops/backup.conf

install -m 0644 /opt/headscale-ops/examples/systemd/headscale-backup.service /etc/systemd/system/
install -m 0644 /opt/headscale-ops/examples/systemd/headscale-backup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now headscale-backup.timer

# Run once manually NOW to verify end-to-end (never assume timer works before first backup):
systemctl start headscale-backup.service
systemctl status headscale-backup.service --no-pager
ls -la /var/backups/headscale/
cat /var/lib/hs-ops-export/inventory.json
```
Check that `inventory.json` contains counts, `db_integrity_on_snapshot: "ok"`, `config_summary`, and
`nodes_summary` — and **no** Noise key bytes or machine keys. Keep the corresponding `age` private identity
file **offline / on your laptop/staging verifier host**, never on the production VPS.

Verify a backup off-host on your staging machine (copy `.tar.age` + `.manifest.json` + your identity file):
```sh
/opt/headscale-ops/scripts/hs_backup.py verify \
  --archive /path/to/<label>.tar.age --identity-file /path/to/age-backup-identity.txt
# Expect exit 0 and "ok": true (runs PRAGMA integrity_check and compares table counts on decrypted temp copy).
```

### Probe timer (every 3 minutes, read-only)
```sh
# Edit HS_PROBE_CERT_HOST in a drop-in to your real domain (default example unit has hs.example.com):
install -d -m 0755 /etc/systemd/system/headscale-probe.service.d
cat > /etc/systemd/system/headscale-probe.service.d/10-domain.conf <<'EOF'
[Service]
Environment=HS_PROBE_CERT_HOST=YOUR-DOMAIN.example
EOF
install -m 0644 /opt/headscale-ops/examples/systemd/headscale-probe.service /etc/systemd/system/
install -m 0644 /opt/headscale-ops/examples/systemd/headscale-probe.timer /etc/systemd/system/
systemctl daemon-reload
systemctl start headscale-probe.service || true   # exits 1 on warning (e.g. backup age warning if none yet — now we have a fresh backup so should exit 0)
cat /var/lib/hs-ops-export/probe.json
systemctl enable --now headscale-probe.timer
```
Expected: `"severity": "ok"`, `"policy": {"ok": true, "loaded": true, "matches_file": true, ...}`.

**Optional anomaly wake hook (connect probe to agent team + XMPP / webhook without LLM polling):**
Create a template failure unit `/etc/systemd/system/headscale-ops-wake@.service` (activated when probe exits
nonzero via `OnFailure=` uncommented in a drop-in) that runs a small root-owned script `probe-alert.sh` (you write
and review it once — outside agent reach) which:
1. Sends the `probe.json` summary (already non-secret) to your human notification channel (ntfy, email, Slack,
   or XMPP `#alerts` using `agent-xmpp` CLI — user already has local Prosody & `agent-xmpp` skill).
2. Optionally posts a message mentioning the ops agent to wake `lead`/`verifier` via `dsh-xmpp-wake` (user already
   runs this pattern on their DSH host). Alert the **human in parallel** — never rely solely on an LLM waking up.

---

## 8. Human signing key & root operator wrappers (`local-wrapper` Mode B)

(If choosing Mode A `ci-gated` GitHub Environment approvals instead, install `examples/github-workflow-production.yml`
into your infra repo and still use root wrappers on the self-hosted runner or skip local-wrapper sudoers for agents.)

### 8.1 Generate human Ed25519 keypair on your laptop/workstation (never on the VPS)
```sh
mkdir -p ~/.keys && chmod 700 ~/.keys
# -aes256 passphrase-protects private key at rest; openssl prompts you on TTY when signing:
openssl genpkey -algorithm ed25519 -aes256 -out ~/.keys/headscale-human-ed25519.pem
openssl pkey -in ~/.keys/headscale-human-ed25519.pem -pubout -out headscale-human.pub
```
Compute the public key SPKI fingerprint on your laptop with `approval_gate.py`:
```sh
python3 /path/to/ops/headscale/scripts/approval_gate.py pubkey-fingerprint headscale-human.pub
# -> 64-hex SHA-256 of SPKI DER. Copy this exact hex into wrapper.conf on VPS.
```
Copy `headscale-human.pub` to the VPS at `/etc/headscale-ops/human.pub` (`root:root`, `0644`).

### 8.2 Install wrappers, config and sudoers on VPS
```sh
install -m 0755 -o root -g root /opt/headscale-ops/scripts/wrappers/apply-policy.sh /usr/local/libexec/hs-ops/apply-policy.sh
install -m 0755 -o root -g root /opt/headscale-ops/scripts/wrappers/apply-release.sh /usr/local/libexec/hs-ops/apply-release.sh

cat > /etc/headscale-ops/wrapper.conf <<'EOF'
HS_PUBKEY_PATH="/etc/headscale-ops/human.pub"
HS_PUBKEY_SHA256="REPLACE-WITH-64-HEX-SPKI-FINGERPRINT-FROM-LAPTOP"
EOF
chmod 0644 /etc/headscale-ops/wrapper.conf

# Verify pubkey fingerprint file matches config:
python3 /opt/headscale-ops/scripts/approval_gate.py pubkey-fingerprint /etc/headscale-ops/human.pub

cat > /etc/sudoers.d/headscale-ops <<'EOF'
# Only hsops-operator may invoke root wrappers (and nothing else via sudo).
# Wrappers strictly reject unknown flags, refuse --test-root as root (EUID check), enforce non-root test dir ownership,
# and verify human signature + artifact hashes + expiry + replay ledger.
hsops-operator ALL=(root) NOPASSWD: /usr/local/libexec/hs-ops/apply-policy.sh, /usr/local/libexec/hs-ops/apply-release.sh
EOF
chmod 0440 /etc/sudoers.d/headscale-ops
visudo -cf /etc/sudoers.d/headscale-ops
```

### 8.3 Negative test gates (prove an agent without private key CANNOT apply)
Run as `hsops-operator` with a manifest claiming `policy-sync` that you did **not** sign:
```sh
sudo -u hsops-operator python3 - <<'PY'
import hashlib, json, os, subprocess, tempfile
from datetime import datetime, timezone
with tempfile.TemporaryDirectory() as td:
    pol = os.path.join(td, "p.hujson")
    open(pol, "w").write('{"grants": []}\n')
    sig = os.path.join(td, "sig")
    open(sig, "wb").write(b"not-a-signature")
    mp = os.path.join(td, "m.json")
    now = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
    pol_sha = hashlib.sha256(open(pol, "rb").read()).hexdigest()
    h_sha = hashlib.sha256(open("/etc/machine-id", "rb").read().strip()).hexdigest()
    json.dump({
        "schema_version": "hs-ops-change/v1", "operation": "policy-sync", "target_version": "none",
        "run_id": os.urandom(12).hex(), "host_id_sha256": h_sha,
        "issued_at": now, "expires_at": "2099-01-01T00:00:00Z", "policy_sha256": pol_sha,
    }, open(mp, "w"))
    before = hashlib.sha256(open("/etc/headscale/policy.hujson", "rb").read()).hexdigest()
    r = subprocess.run(["sudo", "-n", "/usr/local/libexec/hs-ops/apply-policy.sh",
                        "--manifest", mp, "--signature", sig, "--staged-policy", pol], capture_output=True, text=True)
    after = hashlib.sha256(open("/etc/headscale/policy.hujson", "rb").read()).hexdigest()
    print("wrapper exit code (expect non-zero):", r.returncode)
    print("active policy unchanged (expect True):", before == after)
    assert r.returncode != 0 and before == after
PY
```
Expected: script exits **non-zero** at `approval-dry-verify` (bad signature and/or expired timestamp) and
`/etc/headscale/policy.hujson` is unchanged (`sha256sum` before == after). Also confirm `hsops-operator`
**cannot** write scripts or config directly:
```sh
sudo -u hsops-operator touch /opt/headscale-ops/scripts/SHOULD_NOT_BE_CREATED 2>&1   # Permission denied expected
sudo -u hsops-operator touch /etc/headscale/policy.hujson 2>&1      # Permission denied expected
```

---

## 9. How a human signs and applies a policy change (Mode B quick walkthrough)

On VPS or agent workspace, prepare the candidate `policy.hujson` (must pass lint) and compute hashes:
1. Compute `policy_sha256` (`sha256sum policy.hujson`), `host_id_sha256` on VPS (`python3 approval_gate.py fingerprint-host`).
2. Create `manifest.json`:
   - `schema_version: "hs-ops-change/v1"`
   - `operation: "policy-sync"`, `target_version: "none"`
   - `policy_sha256`: exact hash above
   - `run_id`: fresh random hex (`python3 -c 'import secrets; print(secrets.token_hex(16))'`)
   - `host_id_sha256`, `issued_at` (now UTC ISO `Z`), `expires_at` (≤1 hour after `issued_at` — default gate max TTL is 3600s).
3. Copy `manifest.json` to your laptop → run:
   `python3 approval_gate.py sign manifest.json --private-key ~/.keys/headscale-human-ed25519.pem --out manifest.sig`
4. Copy `manifest.sig` back to agent-readable run dir (signature and manifest contain **no secrets** — they
   only bind hashes and expiry). Hand paths to `operator` (or run via `sudo -u hsops-operator`):
   `sudo -u hsops-operator sudo -n /usr/local/libexec/hs-ops/apply-policy.sh --manifest <manifest.json> --signature <manifest.sig> --staged-policy <policy.hujson>`
5. Independently verify with `verifier` (`hs_ctl.sh live-policy-check --file /etc/headscale/policy.hujson` etc.).

See `runbooks/upgrade.md` for the full `upgrade` manifest fields (`binary_sha256`, `backup_manifest_sha256`,
optional `config_sha256` + `--config-file` on minor jumps).

---

## 10. Installing the agent team (on management workstation, separate DSH profile)

Follow `README.md` §7:
- Use a dedicated profile from `headless` template (`dsh --profile hs-ops --from-default-profile headless`)
  inside a dedicated `DSH_HOME` (e.g. on management host under `hsops` user or your dedicated `DSH_HOME` path)
  — never modify your live `~/.dsh/profiles/web` for testing.
- Set `HS_OPS_HOME=/opt/headscale-ops` in the environment of the DSH process (or in the service unit that runs
  the ops DSH instance) so agents find `scripts/` and `examples/`.
- Install bundle into that scratch/isolated profile, run `agent-dsl check` (must be `ok: true`), and start in
  **Phase 0 shadow/advisory mode** (`README.md` §8): run `lead` with explicit prompt *"Advisory/staging scope
  only: produce release digest, policy PR branch, and isolated rehearsal report; do NOT delegate to `operator`
  or touch production paths."*
