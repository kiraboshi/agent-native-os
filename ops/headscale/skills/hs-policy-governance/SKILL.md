---
name: hs-policy-governance
description: Least-privilege HuJSON policy and Headscale config authoring, linting, testing, and git review rules. Use for any ACL/grant, tag, SSH policy, or config.yaml change.
---

# Policy & Config Governance (policy-guardian)

## 1. Non-negotiable policy standards

1. `policy.mode: "file"` and an absolute `policy.path` (production `/etc/headscale/policy.hujson`).
   File mode keeps policy in git with PR review and signed approvals. `policy.mode: database` stores policy
   in SQLite (designed for web UIs like Headplane) and bypasses git review — our linter rejects it unless
   explicitly overridden. Never mix `database`-mode `policy set` calls into a file-mode workflow.
2. **Explicit deny-by-default.** Omitting both `grants` and `acls`, writing `{}`, or setting `policy.path: ""`
   means **allow-all** in Headscale. We verified on live binaries that `policy.path: ""` or `{}` lets the
   server start **healthy (`/health` 200)** with **no policy loaded**. `hs_policy_lint.py` and
   `hs_ctl.sh live-policy-check` exist specifically to block this class of failure.
3. Always write **Grants**, not legacy ACLs (`acls` still work and merge with `grants`, but Tailscale/Headscale
   give new features only to grants). `grants` uses `src`, `dst`, `ip` (e.g. `"tcp:443"`, `"tcp:22"`, port ranges)
   and optionally `app` (application capabilities). Grant has no `action` field in grants syntax (deny-all
   baseline is implicit; adding another rule only *adds* allow). Do not mix `action: accept` ACL syntax inside
   `grants` rules — `hs_policy_lint.py` flags malformed rules and real `headscale check policy` rejects them.
4. Tags: lowercase `tag:<name>` (letters/digits/hyphens). Declare every tag in `tagOwners`. A tag's owner can
   be users, `group:...` groups, or other tags. Tagged devices lose user identity (a device is either tagged
   or user-owned, never both). Tagged nodes have key expiry disabled by default.
5. Keep prefixes inside Tailscale client hardcoded ranges:
   - IPv4 subset of `100.64.0.0/10`, avoiding `100.115.92.0/23` on 0.30 subsets (reserved for ChromeOS VMs —
     full `100.64.0.0/10` default is fine).
   - IPv6 subset of `fd7a:115c:a1e0::/48`.

## 2. Supported vs unsupported selectors & features (verified)

Supported on Headscale 0.29.x (and 0.30 with noted differences):
- `groups` map in policy file (`"group:admins": ["alice@", "bob@"]`) — **file-defined groups work**; what is
  unsupported is mapping **OIDC IdP group claims** directly into ACLs/groups. If you want IdP group membership
  to drive ACLs, your pipeline must render the policy file's `groups` map from reviewed source (not assume
  Headscale reads OIDC `groups`).
- `tagOwners`, `grants` (with `ip` and `app`, `via`), legacy `acls` (avoid), `nodeAttrs` (supported list in
  docs: `drive:access`/`drive:share`, `nextdns:*`, `magicdns-aaaa`, `disable-ipv4`, `randomize-client-port`,
  `disable-captive-portal-detection`, key-only attrs), `ssh` rules (`accept` and `check`), `tests` and `sshTests`
  (since 0.29.0), `randomizeClientPort`, policy `derpMap` (0.30 full validation / supported in 0.29 base).
- Autogroups subset:
  - `autogroup:member` — personal (untagged, user-owned) devices only. **Tagged devices are NOT members** —
    verified when a grant `src: ["autogroup:member"]` did not match a `tag:` test source. Use explicit tags
    or add `autogroup:tagged` where appropriate.
  - `autogroup:tagged` — devices with at least one tag.
  - `autogroup:self` — destination-only, devices where same user is authenticated on src and dst (excludes
    tagged devices). **Performance warning**: compiles per-node filter rules and can degrade coordinator CPU
    on larger tailnets. Prefer explicit user-to-self rules if scale grows.
  - `autogroup:nonroot` — `ssh` `users` field only (all local users except root).
  - `autogroup:danger-all` — **source-only**, resolves to `0.0.0.0/0` and `::/0` including outside tailnet.
    `hs_policy_lint.py` errors if placed in `dst` and warns on `src`.
  - `autogroup:internet` — destination-only, exit-node internet access (`ip: ["*"]` or specific ports).
- `"*"` in `dst`: in 0.29.0+ `*` means tailnet IP ranges (not arbitrary internet/subnet destinations — people
  upgrading from older versions broke exit-node routing with `*`). Use `autogroup:internet` for exit-node
  internet and explicit routes for subnets. Avoid `*` in `dst` unless genuinely intended (linter warns).
- User selector syntax in policies: `"username@"` (e.g. `"alice@"`) or email address (`"alice@example.com"`).
  Headscale 0.30 resolves user references by provider identifier first, then email, then username; a
  reference matching multiple users fails. Prefer canonical user selector and verify against real user list.

NOT supported (linter errors):
- `postures` section and `srcPosture` on grants — silently assuming posture checks protect a rule creates a
  false security boundary.
- `ipsets` / `ipSets` (IP sets) — inline CIDRs/IPs or tags instead.

## 3. Policy `tests` — empirically verified behavior (read this twice!)

We tested `tests` live against real `v0.29.9` and `v0.30.0-beta.1` binaries:

| Context | How `tests` are evaluated | What happens when a test fails |
|---|---|---|
| `headscale check policy <file>` (0.30, offline) | Symbolically on selectors/tags/groups without querying live node IPs. | Exits `1` with line/column error; touches nothing. |
| `headscale policy check --file <f>` (0.29, against running server via socket — wrapped by `hs_ctl.sh policy-check`) | Against live server — resolves user/tag sources to IPs. | Exits `1` with `test(s) failed...`; **NON-MUTATING** — old policy stays active (verified twice!). |
| `headscale policy set --dry-run <file>` (0.30 — wrapped by `hs_ctl.sh policy-dry-run`) | Against live users/nodes without applying. | Exits `1` with line/column error; **old policy stays active** (verified). Works in `policy.mode: file` too. |
| `headscale policy reload` (0.30 CLI) / `systemctl reload headscale` (`SIGHUP`) on **0.30** | Live server load + live tests. | **Refuses and keeps last valid policy** (`Error: the policy is not valid. The old policy is still in use.`; logs `the policy file changed and is refused; the last valid policy stays in force`). |
| `systemctl reload headscale` (`SIGHUP`) on **0.29** | Live server. | **DANGER: 0.29 APPLIES a policy whose `tests` fail and only logs `ERR reloading policy`!** We verified live: an old `tcp:443` grant was replaced by `tcp:22` despite failed `tests` (`ERR reloading policy error="setting policy: test(s) failed..."`). Only HuJSON *syntax* parse failures leave old policy intact on 0.29 SIGHUP. |
| Server **startup** with `tests` failing (both 0.29 and 0.30) | Boot-time tests. | **Starts anyway** with `WRN policy tests failed at boot; server starting anyway, fix the policy and reload` (verified on both!). |

Consequences you must design for:
- **Tag/user sources in `tests` must have ≥1 live node** (and the user must exist in Headscale DB — a user
  selector for a user not yet created fails `user not found: token "alice@"` on server-side check).
  Even `src: "tag:client"` fails with `source "tag:client" resolved to no IP addresses` when zero registered
  nodes carry `tag:client` — even though offline `0.30 check policy` passed!
- For initial tailnet bootstrap (zero tagged nodes yet), either:
  (a) seed at least one tagged test node for each tag referenced in `tests` (e.g. register one staging
      `tag:client` node and one `tag:server` node via tagged auth keys) before enforcing `tests` reloads, or
  (b) temporarily keep `tests` scoped to selectors with live nodes and expand `tests` in a follow-up PR
      once tags are populated. Never just delete safety tests permanently because bootstrap was inconvenient.
- **On 0.29, never rely on SIGHUP to reject a bad policy.** Pre-reload gate on 0.29 is mandatory:
  `hs_ctl.sh policy-check <file>` (which calls non-mutating `headscale policy check --file` against the
  running server) MUST exit 0 before an operator reloads. On 0.30 also run `hs_ctl.sh policy-dry-run <file>`
  (or `hs_ctl.sh policy-check <file>` for pure offline rule checks) before reload; `policy reload` is a
  second safety net because 0.30 keeps last-known-good policy on failed tests.

## 4. SSH policy rules

- Prefer `"action": "check"` (re-auth approval via OIDC or CLI approval; default check period — pin
  `checkPeriod` deliberately if needed rather than assuming defaults) with `"users": ["autogroup:nonroot"]`.
- `ssh` `dst` must NEVER be `autogroup:member` (`hs_policy_lint.py` errors): accepted on 0.29 but **0.30
  refuses startup** with `[ssh] invalid dst "autogroup:member"` (verified live on 0.30.0-beta.1). Use tags,
  `autogroup:self`, or explicit users.
- `ssh` `src` tagged devices: tagged sources can only SSH to tagged devices and cannot use `check` mode —
  avoid tagged source SSH for human agents unless intentionally designed. Also avoid running `tailscaled --ssh`
  on shared multi-agent hosts unless policy tightly restricts `src`, because Tailscale SSH authorizes node
  identity, not which local Unix user initiated the connection.
- `users: ["root"]` and broad `action: "accept"` from `autogroup:member` or `"*"` trigger linter warnings —
  eliminate or justify in PR description.

## 5. Config lint rules you must satisfy

Run `python3 "${HS_OPS_HOME:-/opt/headscale-ops}/scripts/hs_config_lint.py" <config> --target <0.29|0.30> --binary <candidate>` (or `hs_ctl.sh config-check` which wraps this).
It checks (all empirically grounded):
- `server_url` https (loopback HTTP behind local Caddy/nginx reverse proxy on 443 is the standard topology),
  `listen_addr` explicit loopback (`127.0.0.1:8080` — 0.30 omitted default binds `0.0.0.0` on IPv4+IPv6!),
  `metrics_listen_addr` loopback or `""` (`/metrics` and `/debug` must not be public).
- `prefixes` required on 0.29, inside CGNAT/ULA on both, no `100.115.92.0/23` subset overlap on 0.30.
- `database.type: sqlite` (`postgres` marked highly discouraged/legacy upstream).
- `policy.mode: file`, non-empty `policy.path`, file exists (nonexistent file prevents startup; empty path
  starts allow-all), and policy file itself passes `hs_policy_lint.py` with zero errors.
- `node.expiry`: string with unit (`"4320h"`, `"180d"` — verified `180d` expands to `4320h`). Bare YAML int
  `180` is a **trap**: 0.29 logs `WRN failed to parse node.expiry, defaulting to no expiry` and never expires
  nodes; 0.30 rejects with `node.expiry needs a unit`. Default `0` disables expiry for non-tagged nodes —
  recommend `4320h` (180d) to match Tailscale SaaS default unless fleet automation handles re-login.
- `unix_socket_permission` **quoted** (`"0770"`, never unquoted `0770` which parses as 504).
- `oidc`: never inline `client_secret` literal in YAML; use systemd `LoadCredential=oidc_client_secret:...`
  with `oidc.client_secret: "file:${CREDENTIALS_DIRECTORY}/oidc_client_secret"` (0.30) or `client_secret_path`
  (0.29). Warns on `only_start_if_oidc_is_available: true` (IdP outage blocks server restart).
- Version-specific key strictness: 0.30 removes `disable_check_updates` (use inverted `check_updates: false`),
  all `grpc_*`, `derp.auto_update_enabled`/`update_frequency` (use `derp.refresh_interval`, `0` disables),
  `derp.server.automatically_add_embedded_derp_region` (use `add_region_to_map`), `tls_cert_path`/`tls_key_path`
  (use `tls.cert_path`/`tls.key_path` or omit for reverse proxy TLS). 0.29 warns if `disable_check_updates`
  is not `true` because of ~30s CLI hangs when GitHub unreachable (issue #3639). 0.30 warns if
  `auto_update.check_client_versions` is not `false` (default `true` fetches `pkgs.tailscale.com` every 6h).
- `derp.server.enabled: true` requires `https://` `server_url`, `stun_listen_addr` set (with UDP 3478 open in
  firewall), and on 0.30 `private_key_path` distinct from `noise.private_key_path`.
- `dns`: `magic_dns` true → `base_domain` valid FQDN without trailing dot and NOT equal to or a parent of
  `server_url` host (`base_domain` equal to or containing `server_url` fails startup — verified exact error
  `server_url cannot use the same domain as base_domain` / `cannot be part of base_domain`; a *subdomain*
  like `sub.hs.example.com` is accepted by 0.29, though using a separate clean domain like `tailnet.internal`
  avoids confusion). `override_local_dns: true` (default!) requires non-empty `dns.nameservers.global` or
  startup fails (`dns.nameservers.global must be set when dns.override_local_dns is true` — verified).
  Recommend explicit `override_local_dns: false` to avoid rewriting client `/etc/resolv.conf` unexpectedly.
- `logtail.enabled: false`, `auto_update.enabled: false` recommended.

## 6. Required workflow for a policy/config change

1. Work only inside the assigned git worktree or staging directory (`policy-guardian` has no prod rights).
   Copy `${HS_OPS_HOME}/examples/policy.example.hujson` or edit existing repo policy file.
2. Run static linters and capture outputs into evidence JSON files:
   ```sh
   python3 "${HS_OPS_HOME:-/opt/headscale-ops}/scripts/hs_policy_lint.py" policy.hujson --strict-warnings > policy-lint.json
   python3 "${HS_OPS_HOME:-/opt/headscale-ops}/scripts/hs_config_lint.py" config.yaml --target 0.29 --binary /path/to/headscale > config-lint.json
   ```
3. Run binary policy check via wrapper (never raw guess):
   - Always: `hs_ctl.sh policy-check <file>` (offline `check policy` on 0.30; live-socket read-only `policy
     check --file` on 0.29 when server running).
   - On 0.30 against live users/nodes when staging with server: `hs_ctl.sh policy-dry-run <file>`.
4. Commit on a branch (`<agent>/<short-task>` per repo `AGENTS.md`; never commit on `master` in shared
   checkout; never push `master`). Open a PR with:
   - Human-readable summary of who gains/loses which access (derive from diff — explain each grant/SSH delta).
   - Linter outputs summary (`0 errors`), test counts, `policy_sha256` (`sha256sum policy.hujson`),
     config lint result if config touched, and rollback plan (previous policy file in git + pre-reload backup).
5. **You do not reload production.** Hand PR link, branch commit SHA, file `sha256`, and target series to
   `lead`, who follows `runbooks/policy-change.md` through `operator` and independent `verifier`.
