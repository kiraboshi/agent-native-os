# Headscale Maintenance Burden — Analysis & Risk Decomposition

Date of verification: **2026-12-31** (Australia/Sydney). All version numbers, CLI behaviors, config
validation outcomes, reload semantics, and unit-file properties in this document were **verified live on
this machine** against official GitHub release binaries `v0.29.9` and `v0.30.0-beta.1` (SHA-256 verified
against each release's `checksums.txt`) and against the installed DSH runtime `0.3.0-rc.5`. They were not
assumed from memory or older blog posts.

---

## 1. The honest baseline: how hard is Headscale to run yourself?

**Short answer: steady-state Headscale is a light service to run; the burden concentrates in a handful of
high-blast-radius change events and security footguns where a small mistake is silent or irreversible.**

Why the baseline is light:
- **Data plane decoupling.** Traffic between nodes is end-to-end encrypted WireGuard (point-to-point when
  NAT traversal succeeds, DERP/peer relays otherwise). When the coordination server is down, existing
  tunnels keep flowing on cached netmaps and unexpired node keys. What pauses is new node joins, logins,
  key rotation, revocation delivery, route approvals, and ACL/policy pushes. You therefore do **not** need
  active-active multi-master control-plane HA to keep existing VPN traffic moving.
- **Tiny deployment footprint.** One Go binary (`headscale serve`), one SQLite database (single-writer,
  WAL recommended), one Noise private key, one config file, one policy file. Runs comfortably on a $5 VPS
  (1 vCPU, 1 GB RAM is generous for tens of nodes).
- **Upstream is actively maintained** (not abandoned): patch cadence on `0.29` was brisk — `0.29.0` in June
  2026 to `v0.29.9` on 2026-12-22 is 9 patch releases in roughly 6 months (~1–1.5 patches/month), and minor
  releases every ~3–5 months (`0.26` May 2025, `0.27` Oct 2025, `0.28` Feb 2026, `0.29` Jun 2026). Patches
  often include **Go stdlib security fixes** (`v0.29.9` built with Go `1.27.5` fixing `net/http`,
  `encoding/json`, `mime` CVEs).

Why people get burned:
1. **Single-writer SQLite + no supported multi-replica HA.** Multi-replica HA is explicitly `not-planned`
   upstream ([#2695](https://github.com/juanfont/headscale/issues/2695)), SQLite is recommended and
   PostgreSQL is documented in the official config example as *"highly discouraged as it is only supported
   for legacy reasons"*. There is no hot standby coordinator sharing state.
2. **Upgrades have sharp edges, especially minor versions.** Irreversible DB migrations, a hard rule to
   upgrade one minor at a time (`0.30` removed migrations for older releases and refuses older databases —
   [0.30 changelog](https://github.com/juanfont/headscale/blob/main/CHANGELOG.md)), and a **complete CLI,
   config, and JSON schema break between 0.29 and 0.30 with no deprecation period**.
3. **Policy failures can fail *open*, not closed.** Headscale's design and configuration defaults treat
   missing/empty/default policies as allow-all — several misconfigurations produce a server whose health
   endpoint returns `200 {"status":"pass"}` while the tailnet has no effective ACL restrictions. An operator
   watching only uptime dashboards sees "green".
4. **Client minimum-version floors.** Upgrading the coordinator past a client's version strands older
   phones/laptops (0.29 requires ≥ `v1.80.0`; 0.30 requires ≥ `v1.86.0`). Phones on App Store / Play
   release channels lag server package managers.
5. **External infrastructure assumptions.** Default DERP config points at Tailscale Inc's public DERP map
   (`https://controlplane.tailscale.com/derpmap/default`, refreshed every 3h), so even a "self-hosted"
   Headscale setup relays hard-NAT traffic through Tailscale's relays unless you configure your own
   DERP/Peer Relays. Embedded DERP is supported (and needs public UDP 3478 + TLS 443), but upstream's own
   [DERP docs](https://headscale.net/stable/ref/derp/) state it has *"no speed or throughput optimisations"*
   and does not serve HTTP `:80` captive-portal checks. Also 0.30's `auto_update.check_client_versions`
   defaults to fetching `https://pkgs.tailscale.com/stable/?mode=json` every 6 hours (and on CLI startup).

**Churn matters more than raw node count.** For 10–60 human devices and servers joining occasionally,
map updates are infrequent and SQLite is effortless. For thousands of rapidly churning ephemeral sandbox
nodes joining/leaving every few minutes, each map change triggers netmap recompute/distribution across
peers, tags grow, and policy constructs like `autogroup:self` multiply per-node filter compilation
(upstream policy docs explicitly warn `autogroup:self` is inefficient at scale). For your broader agent
platform, keep Headscale identities at the **host/VM boundary**, not per-bwrap-sandbox.

---

## 2. What we found by testing real binaries (the maintenance landmines)

The single biggest source of maintenance anxiety is that documentation, changelogs, and older runbooks
describe *intent* or older versions, while production binaries behave subtly differently. We built a
test suite (`scripts/tests/test_real_binaries.py` plus interactive probes) that ran real `v0.29.9` and
`v0.30.0-beta.1` binaries on loopback and recorded actual outcomes. Every row below is verified fact:

| # | Area | Verified actual behavior | Why a naive agentic setup would fail here |
|---|---|---|---|
| 1 | `0.29 configtest` writes state | `headscale -c cfg configtest` on clean temp config **created `db.sqlite` and generated `noise.key`** (`db_before=False → db_after=True`; logged `Opening database` and `no private key file at path, creating...`). | An agent running "harmless config check" against prod config or a config with prod `database.sqlite.path` can open/migrate the production DB or create a key file in the wrong place. |
| 2 | `0.30 check all` is pure offline | `headscale check all <file>` returned `rc=0` on clean config without creating DB or Noise key; takes **positional file path and ignores `--config`** (upstream CHANGELOG explicitly says so). Also fails on nonexistent `policy.path` (`FAIL policy.path ... no such file`, exit 1) while `serve` on nonexistent file exits 1 too. | Running `configtest` from a 0.29 script against 0.30 binary fails (`configtest` unknown); running `headscale -c file check all` silently ignores `-c` and checks the default `/etc/headscale/config.yaml` instead of your candidate! |
| 3 | Nonexistent `policy.path` vs empty `policy.path` | Nonexistent file → both versions **refuse to start, exit 1** (`loading policy: open ...: no such file or directory`; 0.30 `the policy file cannot be read`). Empty string `policy.path: ""` → both versions **start healthy (`/health` 200 `{"status":"pass"}`) with NO policy active**. | Two opposite failure modes for similar mistakes: one causes an outage on restart, the other silently opens the entire tailnet. |
| 4 | `{}` or missing policy rules = allow-all | Policy file `{}` → `/health` 200 while `policy get` returns `{}` (0.29) / `{"policy":"{}"}` (0.30) and **no policy rules active** (`live-policy-check` detects `loaded: false`, exit 1). Omitting both `grants` and `acls` also defaults to allow-all (official policy docs). | Monitoring that checks only `systemctl is-active` or `/health` never alerts during an allow-all breach. |
| 5 | Invalid `policy.mode` on 0.29 | `policy.mode: bogus` **passes 0.29 `configtest` with rc=0** and **starts a live server (`/health` 200)** that ignores policy (on server `policy get` failed with error; allow-all behavior per bug [#3669](https://github.com/juanfont/headscale/issues/3669) class — policy.mode validation missing). On 0.30 → `exit 78` (`policy.mode has an unsupported value`, allowed `"file"`, `"database"`). | Typo (`filee` instead of `file`) passes preflight on 0.29 and boots open tailnet. |
| 6 | 0.29 SIGHUP applies failing policies | Live test on `v0.29.9`: policy A (`tcp:443`) active. Write policy B (`tcp:22` grant + `tests` that fails live resolution). Run SIGHUP → server stays alive, logs `ERR reloading policy error="setting policy: test(s) failed..."`, **but `policy get` shows policy B is active (`tcp:22` present, `tcp:443` gone)**. HuJSON *syntax* errors do NOT apply (parse fails first). Boot with failing tests → both versions start anyway with `WRN policy tests failed at boot; server starting anyway`. | "Just `systemctl reload` and check systemd exit code" is unsafe on 0.29 — a policy whose tests failed is now live. |
| 7 | Non-mutating live policy gates exist — and differ by version | **0.29 `headscale policy check --file <f>`** (against running server socket) returns `rc=1` on failed tests and **leaves old policy unchanged** (verified: `policy get` unchanged). **0.30 `headscale policy set --dry-run <file>`** works **even in `policy.mode: file`**, returns `rc=1` with line/column error, and **does not apply** (verified). **0.30 `headscale policy reload`** on failing policy returns `rc=1` (`Error: the policy is not valid. The old policy is still in use.`) and keeps old policy. | Correct pre-check differs by version; using 0.30 assumptions on 0.29 breaks. Also on 0.30 a refused reload **leaves the bad file on disk** — restarting later re-reads bad file and fails startup! Must restore valid policy file on disk after refused reload. |
| 8 | `tests` live vs offline resolution | Offline `0.30 check policy` passed tag-selector tests symbolically (`Policy is valid (2 tests passed)`). Against live server (`policy reload`, `policy check`, `policy set --dry-run`) sources resolve to **live IPs**: tag `tag:client` with 0 nodes → `source "tag:client" resolved to no IP addresses`; nonexistent user `admin1@` → `user not found: token "admin1@"`; user `alice` with 0 nodes → `resolved to no IP addresses`. Also `autogroup:member` does NOT match tagged devices or bare IP test sources without matching rule CIDRs. | Policies that pass offline tests in CI can fail live reload on a fresh tailnet or after a tag's nodes are deleted — causing confusion, auto-rollback churn (or silent apply on 0.29!). |
| 9 | 0.29-working policy that kills 0.30 startup | `ssh` rule with `dst: ["autogroup:member"]` started fine on 0.29.9 (`/health` 200). On 0.30.0-beta.1 the **same policy caused immediate startup exit** (`Error: initializing: ... parsing policy: [ssh] invalid dst "autogroup:member"`). Stored policy that fails 0.30 validation stops startup in `file` and `database` mode. | Policy that works in production on 0.29 can brick the 0.30 upgrade. Cross-version linting before minor upgrade is essential. |
| 10 | `node.expiry` silent disable on 0.29 | `"180d"` is valid (`0.30` `generate config --running` showed `expiry: 4320h`; node expiry timestamp ~180 days ahead). Bare unquoted YAML integer `180` → on 0.29 logs `WRN failed to parse node.expiry, defaulting to no expiry value=180` and runs with **no key expiry**; on 0.30 rejects (`node.expiry needs a unit`). Default `node.expiry: 0` in 0.29 = non-tagged nodes **never expire**. | Operator writes `expiry: 180` thinking 180 days, believes tailnet expires keys, while keys never expire and only a log line reveals it. |
| 11 | `prefixes` and octal file mode traps | Omitting `prefixes` on 0.29 → fails `no IPv4 or IPv6 prefix configured` (0.30 supplies defaults). `prefixes.v4: 10.0.0.0/8` on 0.29 → **rc=0** with a `wontfix` ASCII warning banner (0.30 refuses startup). `prefixes.v4: 100.115.92.0/24` on 0.30 → fails `is inside 100.115.92.0/23, which Tailscale reserves for ChromeOS VMs` (full `100.64.0.0/10` passes). Unquoted `unix_socket_permission: 0770` → YAML int **504**: 0.30 rejects (`unix_socket_permission must be quoted ... current: ... 504`), 0.29 `configtest` returned rc=0. | Silent bad IP range allocation (breaks Tailscale client hardcoded CGNAT assumptions), 0.30 startup refusal, or wrong socket permissions. |
| 12 | 0.30 removed keys — exact hints verified | Real `0.30.0-beta.1 check all` errors:
- `disable_check_updates` → `configuration key disable_check_updates was removed in 0.30 ... hint: use check_updates, with the opposite value` (polarity inversion!)
- `tls_cert_path` → `hint: use tls.cert_path`
- `grpc_listen_addr` → removed (gRPC gone; set `check_updates` false doesn't remove config error until removed)
- `derp.auto_update_enabled` → removed, hint `derp.refresh_interval` with `0` turning refresh off. | Keeping 0.29 keys during upgrade causes exit 78 startup refusal — and `disable_check_updates: true` from 0.29 becomes **0.30's unknown key**, or if inverted wrongly re-enables update checks. |
| 13 | `listen_addr` public default & external calls | 0.30 `/etc/headscale/config.yaml` default `listen_addr: 0.0.0.0:8080` (binds IPv4 and IPv6). 0.30 `check_updates: false` stops Headscale self-update checks, **not** client-version fetch: `auto_update.check_client_versions` defaults to `true` (fetches `pkgs.tailscale.com` at start + every 6h — verified in `generate config` and startup log error `fetching client versions: Get "https://pkgs.tailscale.com/stable/?mode=json"` on offline cancel). Also `dns.override_local_dns` default `true` with omitted `nameservers.global` fails startup (`dns.nameservers.global must be set when dns.override_local_dns is true` — verified on 0.29). | Upgrading or omitting keys silently exposes unproxied plain HTTP port on IPv4+IPv6, or makes unexpected outbound calls, or blocks startup. |
| 14 | DERP startup dependency & empty URLs | Omitting `derp` (so `urls` empty and no `derp.paths`) on 0.29 → startup fails `initial DERPMap is empty, Headscale requires at least one entry`. Local-only `derp.paths` file + `urls: []` starts cleanly offline on 0.29. On 0.30.0-beta.1 `derp.urls: []` logged `WRN derp.urls has no value ... takes its default ['https://controlplane.tailscale.com/derpmap/default']` (empty list treated as unset in beta.1) and server started from local `paths`. | Hermetic staging/DR restore drills that set `derp.urls: []` without a local DERP map file either crash on empty map or unexpectedly fetch Tailscale's map. |
| 15 | CLI flags, `help`, and JSON schema breaks (verified live) | - `headscale help ...` on 0.30 → `Error: unknown command "help". Run headscale --help.` exit 1 (`headscale <cmd> --help` works).
- 0.29 `headscale dumpConfig` **writes `/etc/headscale/config.dump.yaml`** on disk (does not print JSON to stdout; failed on our read-only probe with `open /etc/headscale/config.dump.yaml: no such file or directory`)!
- `nodes list -o json` empty → `'null'` on 0.29 vs `'[]'` on 0.30. Non-empty 0.29 keys: `id` (**int**), `name`, `given_name`, `ip_addresses`, `expiry` (`{"seconds":..., "nanos":...}`), `user` — `online` key omitted when false. 0.30 keys: `id` (**string `"1"`**), `name` & `hostname`, `addresses`, `connectedToControl`, `owner`, `expiry` (RFC3339 string), plus `machineKey`, `nodeKey`, `discoKey`.
- `policy get -o json` → 0.29 prints raw policy object (`{"grants": []}`); 0.30 prints wrapper `{"policy": "{\"grants\":...}"}` where `policy` is a JSON-encoded **string**.
- Node bootstrap commands: `debug create-node` needs `-u` on 0.29 (`--user` rejected on 0.30: `--user does not apply`); `--key` expects `hskey-authreq-` + 24 hex = **38 chars** (`auth ID has invalid length: expected 38`); `auth register` is `--auth-id <id> --user <user>` on 0.29 and positional `<id> <user>` on 0.30 (both succeeded in live tests). | LLMs writing raw CLI/`jq` commands from memory will hit wrong flags, parse `null` or wrong key names, leak `machineKey` into logs, or write unexpected files. One tested version-aware wrapper eliminates this entire failure class. |
| 16 | Systemd unit breaking changes (from official `.deb` files) | Extracted `headscale.service` from both `.deb` packages:
- **0.29.9**: `Type=simple`, `ExecStart=/usr/bin/headscale serve`, `AmbientCapabilities=CAP_NET_BIND_SERVICE CAP_CHOWN`, `SystemCallFilter=@chown`.
- **0.30.0-beta.1**: `Type=notify` (`serve` sends `READY=1` once all listeners bound), adds `RestartPreventExitStatus=78` (exit 78 = config/policy rejected → systemd stops restart loop!), drops `CAP_CHOWN`, adds `DevicePolicy=closed`, `MemoryDenyWriteExecute=true`.
- Both: `User=headscale`, `ProtectSystem=strict`, `ReadWritePaths=/var/lib/headscale`, `ProtectHome=true`, `RuntimeDirectoryMode=0750`, `StateDirectoryMode=0750`, `UMask=0077`. | Keeping `Type=simple` + manual health probes on 0.30 creates start-up timing races. Missing `RestartPreventExitStatus=78` makes systemd crash-loop on bad config/policy instead of stopping cleanly for intervention. `ProtectHome=true` means secrets in `/root` or `/home` are invisible to service — use `LoadCredential`. |

**Additional `agent-system-dsl` / DSH runtime facts verified on this host (DSH `0.3.0-rc.5`):**
- `dsh-tool-registry-native` `config.allow` is a hard name intersection over ALL tools (`lib/index.js` filters
  `getAll` by `allowed.has(tool.name)`). We verified in-process (`test_runtime_bundle.mjs`) that leaf roles
  omitting `subagent` from `allow` are offered **no `subagent` tool** and cannot delegate further — giving
  real structural depth-1 delegation in strict mode even though the compiler only writes `maxDepth` into
  `tool-subagent` config in minimal mode.
- `agent-dsl` **strict mode** bundles hand-written `<manifest>/skills/<skill>/SKILL.md` files for every
  listed skill (`src/fs.js` `loadSkillSources`) and mounts `skill-filesystem` + `tool-skill` when `skill` is
  in `allow`. Two traps we avoided by design and regression-tested:
  1. Any skill name listed without a source file gets a **generated placeholder `SKILL.md`** in that preset's
     bundle directory (`src/compile.js` `skillFiles`) — which can shadow a real host skill of the same name.
  2. **`mode: minimal` ignores hand-written skill files entirely** (`compileFile` sets `skillSources = {}`
     for minimal mode and `buildSkillFiles` emits generic placeholders). Our team uses strict mode for
     exactly this reason and tests all 16 bundled skill files at runtime for real marker strings and absence
     of `Generated guidance for headscale-ops`.
- Roles with `bash` mount `@deepseek-ai/dsh-tool-bash`, which waits for Cordis services `shell` and `shellEnv`.
  Both default templates `web` and `headless` provide them (`@deepseek-ai/dsh-base` mounts `bash-sandbox`,
  `shell-env`, `sandbox-local`, `sandbox-policy`, etc. — verified via `--dump-config` for both). Always create
  the ops profile from `--from-default-profile headless` (or `web`), never as an empty `[]` custom profile.
- `agent-dsl check --profile <p>` reads `dsh --profile <p> --dump-config` and looks up your presets inside
  that dump — so `<p>` must already contain the bundle (or be symlinked into a scratch profile). On this
  machine `dsh plugin --profile ... add <dir>` failed inside `pnpm` at `StoreIndex.openDatabase` (pnpm store
  permission/SQLite error in the sandbox), so `verify_bundle.sh` uses a **symlinked scratch `DSH_HOME`**
  (zero pnpm writes, zero live profile edits) and passes `agent-dsl check` cleanly with only the expected
  `W_NO_ENGINE` warning (the compiler does not emit `engines.dsh`).

---

## 3. Maintenance task decomposition: what should run without an LLM vs with an LLM vs by a human

The biggest mistake in "agentic SRE" design is asking LLMs to do jobs that deterministic code does better,
then compensating for LLM flakiness with more LLMs.

| Work type | Deterministic layer (bash/Python/systemd, zero tokens) | LLM agent layer (judgment, synthesis, diagnosis) | Human layer (accountability, irreversible risk) |
|---|---|---|---|
| **Liveness & policy conformance monitoring** | `hs_probe.sh` every 3 min via systemd timer: HTTP `/health`, `live-policy-check --file` (catches allow-all & live-vs-disk policy drift), `systemctl` state/`ExecMainStatus`, disk free/WAL size, backup age, optional TLS cert expiry. Writes `probe.json` atomically; exit 1 on anomaly triggers `OnFailure=` webhook/XMPP wake. | **Not on timer.** Woken ONLY on anomaly. `verifier` reads probe JSON + journal tail + recent changes and produces structured root-cause hypotheses & runbook recommendation. | Acknowledges P1s (allow-all, coord down), executes break-glass if out-of-band lockout. |
| **Backups** | Root systemd timer runs `hs_root_backup.sh` → `hs_backup.py` online SQLite backup API (WAL-safe) + SHA-256 manifest + `PRAGMA integrity_check` + `age` encryption streamed from `/dev/shm` (no plaintext disk staging) + optional off-box sync hook + non-secret `inventory.json` export. | None for nightly execution. On failure, `verifier` diagnoses (disk full, `age` missing, `LoadCredential`/rclone path issue, DB locked). | Holds `age` private identity offline / in secret manager; chooses retention & storage location. |
| **Restore proof (DR drills)** | Scripts spin isolated loopback headscale on restored snapshot copy with hermetic local DERP map + temp socket + temp config and clean up PIDs reliably. | `migration-engineer` orchestrates weekly isolated restore drill (adapting config safely, comparing node counts/names against baseline via `nodes-summary` and policy via `live-policy-check`), records measured RTO. `verifier` audits report. | Investigates immediately if a restore drill fails (un-restorable backup on a single-writer DB is an emergency). |
| **Release & CVE tracking** | Human/systemd schedule triggers a `release-intel` work order weekly (and on advisory webhook). GitHub release pages/checksums fetched read-only. | `release-scout` (**no bash, no write**) reads releases, GHSA advisories, Go toolchain CVEs, Tailscale client bulletins; maps them to local fleet client versions & config/policy surfaces; produces cited compatibility matrix and upgrade chain. | Decides whether to patch now, defer, or run pre-release (default `stable-only`). |
| **Policy & config authoring** | `hs_policy_lint.py` and `hs_config_lint.py` run exact rule checks (`--strict-warnings` in CI) in milliseconds; real `headscale check policy` / `check all` (0.30) or isolated temp `configtest` (0.29) validate syntax/schema. | `policy-guardian` translates intent ("let ops laptops reach DSH on 443 on tag:server") into minimal Grants, writes `tests`, verifies zero lint errors, explains access delta in PR. Never touches prod. | Reviews and merges PR in Git (accountable record of policy intent). |
| **Upgrade & migration rehearsal** | Checksum verification (`sha256sum -c` against official `checksums.txt`), online snapshot copies, offline binary preflights, isolated loopback server boots, scripted DB migration + pre-migration snapshot restore proof on a separate copy. | `migration-engineer` sequences the rehearsal, analyzes changelogs/config renames, constructs migrated `config.yaml` + policy changes, verifies node-state parity across migration and snapshot rollback, writes `rehearsal-report.json` and manifest draft. | Confirms break-glass access works, reviews rehearsal results, signs `release-manifest.json` (or approves CI Environment). |
| **Production apply** | Root wrappers (`apply-release.sh`, `apply-policy.sh`) or GitHub Actions job under `flock` deployment lock: dry `approval_gate.py verify` → prechecks → atomic `--mark-consumed` → atomic file/symlink install → smoke → safe rollback (policy-file rollback on policy apply; symlink rollback ONLY for same-series non-minor-jump failure; leave stopped + page human on minor-jump failure). | `operator` only **invokes** the gate (dispatches reviewed-commit workflow or calls `sudo -n /usr/local/libexec/hs-ops/...`). Refuses and reports on gate failure — cannot edit signed manifest or bypass wrapper. | Provides cryptographic approval (Ed25519 private key on human laptop) or clicks Approve in GitHub UI. |
| **Post-change verification** | Read-only check commands (`hs_ctl.sh health`, `live-policy-check --file`, `nodes-summary`, `systemctl show`, openssl cert checks) executed identically every time. | `verifier` (independent of `operator`, no `write`/`edit` tools) compares against baseline & approved plan and issues `pass`/`fail`/`degraded` JSON verdict. | Receives final status; approves any rollback involving DB restore and RPO loss. |

---

## 4. Failure Mode and Effects Analysis (FMEA)

Severity scale: **S4** = security breach / irreversible data loss / tailnet-wide outage; **S3** = coordinator
unavailable or subset of nodes locked out (data plane mostly up); **S2** = degraded relays / failed automation
without immediate data-plane outage; **S1** = toil / noise.

| ID | Failure mode | Before controls (S / likelihood) | After our design (residual S / likelihood) | Primary control(s) and where implemented |
|---|---|---|---|---|
| F1 | **Silent allow-all tailnet** (`policy.path: ""`, `{}` file, omitted `grants`/`acls`, or invalid `policy.mode` on 0.29) | S4 / Medium | S4 / **Very Low** (detected in ≤3 min, blocked at precheck) | `hs_policy_lint.py` + `hs_config_lint.py` block at source; `hs_ctl.sh live-policy-check` checks live server loaded an explicit policy; `hs_probe.sh` runs policy check every 3 min; `verifier` post-change gate. |
| F2 | **0.29 SIGHUP applies policy whose `tests` fail** | S4 / Medium | S4 / **Low** | Mandatory `hs_ctl.sh policy-check` (`policy check --file` non-mutating — verified) pre-reload gate in runbook and `apply-policy.sh`; never raw SIGHUP by agents. |
| F3 | **0.30 upgrade refuses to boot due to stored policy (`ssh` `autogroup:member` dst) or strict config (`grpc_*`, `disable_check_updates`, etc.)** | S3 / High on unassisted 0.29→0.30 | S3 / **Low** (caught offline pre-apply; systemd won't loop on exit 78) | Cross-version `hs_policy_lint.py` (SSH autogroup:member error); `hs_config_lint.py --target 0.30`; `check all` preflight on candidate config before stopping service; `Type=notify` + `RestartPreventExitStatus=78` drop-in; config restore on pre-migration smoke fail. |
| F4 | **Irreversible DB migration + bad binary rollback to old binary on new DB / silent restore over new writes** | S4 / Medium | S4 / **Low** | Never skip minors; chain rehearsals on real DB copies; `apply-release.sh` forbids cross-series rollback via symlink flip and on failed minor-jump smoke leaves service **stopped** with `manual_rollback_required: true`; rollback requires new human-signed `rollback` manifest bound to `backup_manifest_sha256` + runbook RPO calculation. |
| F5 | **Corrupt/missing backups or backup missing Noise key → forced mass re-enrollment** | S4 / Medium (backups untested until needed) | S4 / **Very Low** | `hs_backup.py` online WAL-safe SQLite backup + `PRAGMA integrity_check` + SHA-256 manifest + `noise_private.key` included encrypted via `age`; weekly restore drill boots real Headscale from backup copy and verifies node counts (integration-tested on real DB!). |
| F6 | **Old clients stranded by new `min_client_version`** (0.29→0.30 raises floor `1.80`→`1.86`) | S3 / Medium | S3 / **Low** | `release-scout` compares target `min_client_version` against `inventory.json` node client versions (or baseline probe); client-first rollout gate in `upgrade.md`; `migration-engineer` refuses rehearsal pass if fleet below floor flagged. |
| F7 | **Lockout of maintainers from VPS after ACL/SSH/network change** | S3 / Medium | S3 / **Very Low** (OOB path always present) | Public-IP key-only break-glass `sshd` restricted by firewall + VPS provider console tested before risky work; never administer solely via tailnet SSH; `breakglass.md` tested procedure. |
| F8 | **Backup age / renewal key expiry surprises** (pre-auth keys default 1–90d, `node.expiry` silent parse fallback, OIDC secret rotation, TLS cert expiry) | S2–S3 / Medium | S2–S3 / **Low** | Config linter catches invalid/bare-int `node.expiry` and inline OIDC secrets; `inventory.json` tracks key expiry timestamps & node expiry horizon (no secret values); `hs_probe.sh` checks TLS cert expiry & backup freshness; `release-scout`/scheduled inventory review flags expiries ≤30d. |
| F9 | **Agent prompt-injection from web content executes commands on VPS** | S4 / Medium | S4 / **Low** | `release-scout` (the role reading external web pages) has **no `bash` and no `write`/`edit` tools** — verified at runtime (`tools.getAll` has none). `policy-guardian` / `migration-engineer` only touch repo/temp work; prod apply only through root-owned non-writable wrappers verifying human Ed25519 signatures or GitHub Environment approval. |
| F10 | **LLM writes wrong `headscale` CLI flags / JSON parsing / leaks node keys into context** | S2–S4 / High (0.30 broke CLI & JSON formats) | S2–S3 / **Low** | All agent shell calls go through `hs_ctl.sh` non-mutating verbs (`timeout`-wrapped, version-detecting, fails closed `exit 3` on unknown series) and `nodes-summary` / `live-policy-check` which strip machine/node/disco keys and raw IPs. Never `help`, never raw `dumpConfig`, never `configtest` on prod paths. |
| F11 | **Watchdog auto-restarts broken config or crash-loops after failed upgrade** | S3 / High | S3 / **Very Low** | Probe is non-mutating by design (no restart logic at all); `verifier` persona & skills forbid blind restart, explicitly check `ExecMainStatus == 78`; systemd `RestartPreventExitStatus=78` on 0.30 stops loops natively. |
| F12 | **Silent NAT/relay degradation (STUN UDP 3478 blocked, IPv6 firewall rule missing, DERP map URL dependency)** | S2 / Medium | S2 / **Medium-Low** (detection improved; network reality still external) | Config linter checks embedded DERP `stun_listen_addr`/`https` requirements; runbook checks IPv4 **and** IPv6 firewall rules, `tailscale netcheck` from external canary, direct-vs-relay ratio in `tailscale status`, DERP map config validation, and documents Tailscale public DERP default dependency vs own DERP/Peer Relays trade-off. |
| F13 | **Supply-chain compromise of downloaded release or community admin UI** | S4 / Low-Medium | S4 / **Low** | Mandatory SHA-256 verification against official `checksums.txt` (tested); versioned root-owned binary directories; recommend against community web UIs by default (Headplane GHSA auth CVEs history) and `policy.mode: file` (so DB-writing UIs aren't needed). |

**Why residual likelihood is never zero:** agents still have `bash` in staging roles, and `operator` has
`bash` to call wrappers — an agent can ignore persona instructions. The reason residual severity likelihood
drops is **enforcement outside the prompt** (Unix permissions, `sudoers`, root-owned scripts, `flock` locks,
`approval_gate.py` OpenSSL signature verification + `flock` replay ledger, GitHub Environment reviewers,
and `agent-dsl` native tool-name intersection for tool availability). Prompts guide behavior; they are never
the security boundary.

---

## 5. What this team costs to run and maintain itself

### Human time saved vs added (estimates, not measurements — label clearly when reporting to stakeholders)

For a small-to-medium deployment (**5–40 nodes, 2–15 humans, 1 coordinator VPS**):
- Unassisted baseline realistic effort: ~3–6 engineer-hours/month average (release reading, policy tweaks,
  pre-auth key renewals, patching & smoke checks, periodic backup checks) plus occasional 4–16 hour
  emergency/migration slogs when an upgrade breaks config/CLI assumptions.
- With this team in Phase 1 (`ci-gated` human approval on prod changes):
  - Routine human effort drops mainly to: **reviewing PRs and signing/approving manifests (~15–30 min per
    change batch)** and handling genuine incidents with an already-diagnosed evidence packet. Realistic
    target: **~1–2.5 engineer-hours/month** in steady state (estimate — depends heavily on how often you
    change ACLs and how clean your tag taxonomy is).
  - The agent team itself needs maintenance: ~1–2 hours per Headscale minor release to update CLI mappings
    in `hs_ctl.sh` and linters, **verified by running `verify_bundle.sh --fetch-test-binaries` with the new
    version binary added**. Because `hs_ctl.sh` fails closed (`exit 3`) on unknown minor series (e.g. a future
    `0.31`), the system refuses to guess new flags and forces an explicit rehearsal update before touching
    prod — turning silent breakage into a safe, bounded maintenance task.

### Infrastructure & token costs (estimates)

- VPS: ~$4–12/month (public IPv4 + IPv6; spec for tens of nodes modest). Domain ~$10–15/year. Off-box backup
  storage ~$1–5/month. `age` encryption and OpenSSL Ed25519 signing are free local tools.
- LLM tokens (highly model-dependent; estimates assuming concise prompts and capped outputs):
  - `hs_probe.sh` continuous polling: **0 tokens**.
  - Weekly `release-intel` run: roughly **40k–120k input tokens** (dominated by `CHANGELOG`/release pages
    fetched by `release-scout`) + small output; avoid fetching full 100k-character `CHANGELOG.md` multiple
    times per run — instruct scout to fetch raw tag release pages or targeted sections once and cache notes
    in evidence dir (`read` reused context).
  - Policy PR review: ~15k–50k tokens depending on policy size.
  - Full minor-upgrade rehearsal orchestration: ~50k–150k tokens for analysis/reporting; the heavy lifting
    (binary runs, SQLite backups, boots, checks) happens inside scripts at $0 token cost.
  - At typical model API prices this is **low single-digit dollars/month** for weekly cadence, **orders of
    magnitude more** if someone foolishly runs `lead` on a 1-minute cron. That's why scheduling triggers are
    systemd timers waking agents only on events/schedules, not LLM self-loops.

### Meta-maintenance choices that keep the team small

1. **Zero PyYAML dependency** in linters/scripts: bare Debian 13 `/usr/bin/python3` (3.13.5 on this host) lacks
   PyYAML (verified `ModuleNotFoundError`). Our `yaml_subset.py` handles standard Headscale configs and
   **fails closed** with a clear `UNSUPPORTED_YAML` error on exotic constructs (anchors, block scalars,
   flow mappings beyond `{}`), while authoritative checks always run the real `headscale` binary (`check all`
   on 0.30, isolated temp `configtest` on 0.29). All tests pass under both Python 3.13.5 (`/usr/bin/python3`)
   and Python 3.14 (`nix` python).
2. **Few moving parts:** 1 manifest, 6 presets (not 15), 7 real skills, stdlib Python + 3 small bash scripts +
   2 reference root wrappers. All covered by offline unit tests, wrapper sandbox tests, real-binary
   integration tests on both versions, and an in-process DSH runtime mount test — all run by one command
   (`scripts/verify_bundle.sh`).

## 6. What this team deliberately will NOT automate away

Even with perfect engineering, keep humans on:
- **Merging ACL/grant policy changes** (who is allowed to reach what is an authorization policy decision,
  and a compromised policy author is the single highest-impact insider/agent threat).
- **Signing `upgrade` and `rollback` manifests**, especially any rollback restoring a database snapshot
  where post-snapshot writes (new nodes, rotated keys, changed routes) will be lost.
- **Changing trust roots or identities**: Noise server key, OIDC issuer/client secrets, tailnet domain/DNS,
  root signing public key, and replay ledger paths.
- **Disabling or weakening gates**: `policy-lint --allow-allow-all`, `approval_gate --no-strict-perms` outside
  tests, `sudoers` edits, or writing directly to `/var/lib/headscale/db.sqlite`.

This division is what makes Headscale safe to run: **the agents absorb reading, linting, rehearsing,
verifying, and diagnosing; humans keep irreversible authorization and root-of-trust custody.**
