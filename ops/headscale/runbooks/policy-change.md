# Runbook: Policy (`policy.hujson`) and Config (`config.yaml`) Changes

Scope: ACL/Grant rules, `groups`/`tagOwners` updates, SSH policy, `tests`, and non-upgrade `config.yaml`
edits (e.g. enabling peer relays, adjusting DERP URLs, DNS settings, `node.expiry`).

## 1. Golden rules (verified failure modes this runbook prevents)

1. **Never allow allow-all.** `{}` or omitting both `grants` and `acls` or `policy.path: ""` all result in
   allow-all. Both 0.29.9 and 0.30.0-beta.1 start **healthy (`/health` 200)** with `policy.path: ""` and `{}`.
   A nonexistent `policy.path` file fails startup (`exit 1`). `policy.mode` typos on 0.29 pass `configtest` and
   boot with no policy. `policy.mode` must be `file` with absolute `/etc/headscale/policy.hujson` path.
2. **Never blind-SIGHUP on 0.29 without a passing `policy check`.** Verified live on `v0.29.9`: a SIGHUP reload
   of a policy whose live `tests` fail **applies that policy anyway** and merely logs `ERR reloading policy`.
   By contrast `headscale policy check --file <f>` on 0.29 returns `rc=1` on failing tests and is **non-mutating**
   (old policy unchanged). `hs_ctl.sh policy-check` wraps exactly this safe behavior.
3. **On 0.30, also restore policy file on disk after a refused reload.** 0.30 `policy reload` / SIGHUP refuses
   failing policy and keeps the last valid policy in memory — good! But the invalid file **stays on disk** and a
   later service restart would read that invalid file and fail startup (0.30 stored-policy validation blocks boot).
4. **Never edit `policy.mode: database` or use `policy set` to mutate DB policy in file mode.** All policy lives
   in git, reviewed via PR and applied via human-gated file replacement + reload.
5. **Config edits run binary preflight before restart.** Use `hs_ctl.sh config-check` (0.30 offline `check all`,
   0.29 isolated temp-dir `configtest`) and check `listen_addr` stays loopback (`127.0.0.1`) unless intentionally
   exposed.

## 2. Authoring & review (`policy-guardian` in isolated worktree — never `/etc`)

1. Create an isolated worktree or branch from the infra/policy repo (`git worktree add .agents/worktrees/<agent>-<task> -b <agent>/<task> origin/main` or follow repo `AGENTS.md`; never commit to `main`/`master` in shared checkout).
2. Edit `policy/policy.hujson` (or `config.yaml`) in worktree.
   - Least privilege: explicit `src` and `dst` and narrow `ip` ports (`"tcp:443"`, `"tcp:22"`), tags declared
     in `tagOwners`, avoid `autogroup:self` at scale (per-node filter compile cost), avoid `autogroup:danger-all`
     unless strictly needed in `src` and justified.
   - Every rule change gets corresponding `tests` entries (remember: live server tests resolve user/tag
     sources to live node IPs — ensure tested tags have nodes and tested users exist and own ≥1 node in
     production, or stage/bootstrap nodes first!).
   - Cross-version safety: never `ssh` `dst: autogroup:member` (breaks 0.30 startup); never `tests` `src:
     autogroup:member` (fails on both).
3. Run linters and record JSON outputs:
   ```sh
   OPS="${HS_OPS_HOME:-/opt/headscale-ops}/scripts"
   python3 "$OPS/hs_policy_lint.py" policy/policy.hujson --strict-warnings > policy-lint.json
   # Only if config changed:
   python3 "$OPS/hs_config_lint.py" config/config.yaml --target <0.29|0.30> --binary <target-binary> > config-lint.json
   ```
4. Run `hs_ctl.sh` policy checks against staging/local server when available (non-mutating):
   - `hs_ctl.sh policy-check <file>` (0.29: live socket `policy check --file` — non-mutating; 0.30: offline `check policy`).
   - On 0.30 staging server with real users/nodes: `hs_ctl.sh policy-dry-run <file>` (`policy set --dry-run`,
     non-mutating live test — verified).
5. Commit on branch and open PR:
   - Summary of who gains / loses access (translate each rule delta into plain language).
   - Linter summary (`0 errors`, warning count 0 with `--strict-warnings`), test summary, `policy_sha256`.
   - Rollback note: previous `policy.hujson` from previous git commit / `.prev` backup.
6. Human reviews and merges PR (or explicitly approves diff). Never have `policy-guardian` merge its own PR.

## 3. Apply via human gate

### Mode B — `apply-policy.sh` wrapper (`local-wrapper`)
1. Create fresh pre-change state backup (root runs `hs_root_backup.sh` or policy-file backup copy — wrapper also
   saves `.policy.prev-<run_id>.hujson` automatically).
2. Create & sign `policy-sync` manifest (`operation: "policy-sync"`, `target_version: "none"`, exact
   `policy_sha256` of staged policy file, `run_id` random hex, `host_id_sha256` on target, `expires_at` ≤1h later).
   Human runs `approval_gate.py sign ...` on laptop with Ed25519 private key.
3. Place staged `policy.hujson` in an operator-readable staging path (`root` or `hsops` owned, `0644`, wrapper
   verifies hash against signed manifest anyway).
4. `operator` invokes:
   ```sh
   sudo -u hsops-operator sudo -n /usr/local/libexec/hs-ops/apply-policy.sh \
     --manifest <manifest.json> --signature <manifest.sig> --staged-policy <policy.hujson>
   ```
   Wrapper performs (under deployment `flock`):
   - `hs_policy_lint.py --strict-warnings` on staged file (blocks allow-all flags).
   - Non-mutating live prechecks: on 0.29 `hs_ctl.sh policy-check` (must pass live tests on current nodes!); on
     0.30 `policy-check` (offline `check policy`) + `policy-dry-run` (`policy set --dry-run` against live users).
   - Dry `approval_gate.py verify` (signature, pubkey fingerprint, host hash, expiry, replay ledger).
   - Atomic `verify --mark-consumed` on ledger under deployment lock, saves `.policy.prev-<run_id>` backup,
     atomic `install` + `mv -Tf` into `/etc/headscale/policy.hujson`, reloads (`policy reload` on 0.30 / `systemctl
     reload` on 0.29), verifies `live-policy-check --file`.
   - On failure: restores `.prev` policy **file** atomically and reloads it; reports `rolled_back_policy_file`.

### Mode A — GitHub Actions `ci-gated`
Dispatch `examples/github-workflow-production.yml` on merged `main` commit (`kind: policy-sync`), where
`environment: production` requires human UI approval before self-hosted runner invokes `sudo -n
/usr/local/libexec/hs-ops/apply-policy.sh`. `concurrency: headscale-prod` prevents overlapping runs.

## 4. Independent post-change verification (`verifier` — never operator self-check)

Run and record in `verdict.json`:
1. `systemctl is-active headscale` → `active`, `ExecMainStatus` != 78.
2. `hs_ctl.sh health` → HTTP 200, `status: pass`.
3. `hs_ctl.sh live-policy-check --file /etc/headscale/policy.hujson` → `ok: true`, `loaded: true`, `matches_file: true`.
4. `hs_ctl.sh policy-check /etc/headscale/policy.hujson` → **exit 0** (on 0.29 proves live `tests` pass now that
   policy is active; on 0.30 runs offline symbolic check — also run `policy-dry-run` on 0.30 for live `tests`!).
5. Negative reachability spot-check from an untrusted test client if authorized (e.g. a node not in allowed
   group cannot reach restricted port; admin client CAN reach intended service). Never rely solely on config
   parse for security intent — verify at least one allowed flow and one denied flow when tags/roles changed.
6. SHA-256 of `/etc/headscale/policy.hujson` equals approved `manifest.policy_sha256` (proves disk matches
   signed artifact AND `live-policy-check` proved server loaded it — three-way consistency: signed = disk = live!).

## 5. Config-only change sequence (restart required)

If `config.yaml` changed (many keys reload only on restart, unlike policy `SIGHUP`):
1. `policy-guardian` produces candidate config → `hs_ctl.sh config-check <candidate>` exit 0 (offline/ isolated).
2. Human signs `restart` or `upgrade` manifest (`restart` operation in `approval_gate.py` binds host, expiry,
   `run_id`; binary/policy files unchanged — verify config manually as root or use wrapper's `apply-release.sh`
   with `operation: upgrade`? No: `apply-release.sh` is for binary version change; for pure config changes use
   a root human step or a reviewed `apply-config` CI job that verifies `config_sha256` from signed manifest via
   `approval_gate.py verify` then atomically installs config and restarts).
3. Root installs config atomically (`.new` temp file + `mv -Tf`), runs `systemctl restart headscale` **once**
   (never restart loops on exit 78 — check `systemctl show headscale -p ExecMainStatus`).
4. If startup fails due to config (0.30 exits 78; 0.29 exits non-zero): restore previous `config.yaml` backup
   file and start once; run §4 verification. Data-plane peer tunnels kept flowing during brief restart.
