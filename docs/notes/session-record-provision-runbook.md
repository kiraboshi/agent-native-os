---
type: doc
title: session.record provisioning — live host runbook
description: Step-by-step runbook to provision `session.record` on a live agent-native-os host (PR #297 / master 5342b7d) from a pristine master export, with expected output at every step and rollback.
tags: [session-record, provisioning, runbook, broker, ffmpeg, x11grab]
links:
  broker: [doc:notes/agent-onboarding]
  gateway: [doc:notes/cells-llmproxy-runbook]
---

# session.record provisioning — live host runbook

Use this when a live host still runs a broker built before PR #297
(`session.record` returns `unknown operation: session.record`) and you need to
install the merged master code, restart the broker, and prove recording works.
Every command below was checked against the scripts in this repo
(`scripts/provision-host.sh`, `scripts/provision-service-account.sh`,
`src/agentosd.py`, `src/agentos.py`, `src/agentctl.py`).

## 0. What is true before you start (verify first)

On the reference host (`kirakira-20urs0dt00`) at the time of writing:

| Fact | How to check | Observed value |
|---|---|---|
| PR #297 is merged | `git log --oneline -1 origin/master` (or the export's file dates) | `5342b7d Merge pull request #297 from kiraboshi/lead/session-video-capture` |
| `/opt` is old | `diff -q /opt/agent-native-os/src/agentosd.py /home/kirakira/.cache/agentos-master-export/src/agentosd.py` | differs |
| broker on old PID | `systemctl show agentosd.service -p MainPID -p ActiveEnterTimestamp` | `MainPID=474157`, started `Fri 2027-01-01 15:47:47 AEDT` |
| `session.record` absent | `agentos session record --session __probe_nonexistent__ --duration 1` | `invalid choice: 'record'` (CLI) / socket: `unknown operation: session.record` |
| root needs a password | `sudo -n true` | `sudo: a password is required` (rc 1) |
| pristine export exists | `ls /home/kirakira/.cache/agentos-master-export/src/agentosd.py` | present, byte-identical to `origin/master` `src/` |
| ffmpeg present | `readlink -f /var/lib/agentctl-service/current/bin/ffmpeg` | `/nix/store/9gdgbqlydri22gy4ji3v6x55s686ysyh-ffmpeg-full-9.1-bin/bin/ffmpeg` (libx264 enabled) |
| ffprobe present | sibling of the ffmpeg realpath | `.../ffmpeg-full-9.1-bin/bin/ffprobe` (executable) |

No new host packages are needed: `session.record` uses ffmpeg `x11grab` from
the already-installed stage toolchain (`/var/lib/agentctl-service/current/bin/ffmpeg`)
and `resolve_ffprobe_binary` takes the sibling `ffprobe` of that realpath
(`src/agentctl.py:3006-3013`).

## 1. What the apply actually does

`sudo scripts/provision-host.sh --apply` from the export runs, in order
(`scripts/provision-host.sh:258-275`):

1. **code** — `install_code` tars the repo into `/opt/agent-native-os`
   (excludes `.git`, `runtime`, `hosts`, evidence dirs, `*.pyc`), then
   `install_wrappers` rewrites `/usr/local/bin/{agentctl,agentos,agentosd}` to
   `exec /usr/bin/python3 /opt/agent-native-os/src/<name>.py`.
2. **configuration** — `apply_config` rewrites
   `/etc/agent-native-os/broker.env` with the same values the host already
   has; `apply_group` ensures the `agentos` group; `apply_state` ensures the
   state dirs (`/var/lib/agent-native-os/{runtime,controller,evidence,llmproxy}`).
3. **toolchain** — `apply_toolchain` runs
   `/opt/agent-native-os/scripts/provision-service-account.sh --apply --user agentctl --controller-user kirakira --flake /opt/agent-native-os/flake.nix`,
   which runs `nix build …#agent-toolchain --out-link /var/lib/agentctl-service/current`.
   This **repoints the shared toolchain** all sessions use; afterwards verify
   `readlink -f /var/lib/agentctl-service/current/bin/ffmpeg` still resolves to
   a store path whose sibling `ffprobe` exists (the flake pins the toolchain,
   so it should be the same `ffmpeg-full-9.1-bin` store path as before).
4. **systemd units** — `install_unit` rewrites
   `/etc/systemd/system/{agentosd,agentos-task@,llmproxy}.service` (and
   `agentpg`/`agentkb*` if present) from the repo templates, runs
   `provision-knowledge.sh --apply` (ignoring failure), `systemctl daemon-reload`,
   `enable` + `restart agentosd.service`, waits for the broker socket,
   then `enable` + `restart llmproxy.service`.
5. **DSH profile token** — `apply_token` reuses
   `~/.config/agent-native-os/token` if it authenticates.
6. **check** — `check_all` prints `OK`/`FAIL` lines and exits 1 on any
   failure. It includes `broker health` and (as root) `controller doctor`.

### Collateral you must know about before running it

The full script is **not** a minimal `session.record` deploy. From the script
and the prior investigation:

- **`llmproxy.service`** is installed/enabled/restarted on
  `127.0.0.1,10.200.0.1:18080` with a fresh empty state dir
  (`/var/lib/agent-native-os/llmproxy`, `scripts/provision-host.sh:140,165,189-190`).
  A user-level llmproxy already listens on those addresses
  (`ss -ltn | grep 18080`). Because llmproxy sets `SO_REUSEPORT`, the system
  unit can bind and take roughly half of new connections → 401s. Treat this
  as a known side effect and verify `ss -ltn` + a gateway call afterwards.
- **`agentpg`/`agentkb*` users and units** are created by
  `provision-knowledge.sh --apply` before it fails if `nix` is not in sudo's
  PATH (`scripts/provision-host.sh:175-177`); the final `check_all` then exits
  1. `/opt` code and the broker restart have already happened by then, so a
  non-zero exit from the script is not by itself a provisioning failure.
- **`agentos-task@.service`** is rewritten from
  `ExecStart=/usr/bin/python3 /opt/agent-native-os/src/agentctl.py …` to
  `ExecStart=/opt/agent-native-os/bin/agentctl …` (`systemd/agentos-task@.service:9`).
  This affects future session starts; running sessions are unaffected until
  they are restarted.
- **Broker restart kills `session.exec` children** in the broker's cgroup
  (`KillMode=control-group`): an in-game `mgba-qt`, a private PulseAudio
  daemon, or a live OBS bridge will die; Xvfb/WM and the
  `agentos-task@session-*.service` units survive. At the time of writing 4
  sessions were running (`session-200/201/202/204`); check with
  `agentos session list` and coordinate before restarting.
- **Master's Python `agentctl.py` has no `audit append`** (only
  `verify|tail`, `src/agentctl.py:4094-4105`), while the master broker's
  `audit()` calls `agentctl audit append …` and swallows failures
  (`src/agentosd.py:207-213`). With no OCaml `_build` in `/opt`, broker audit
  events (`broker_session_record`, …) will stop being written even though
  `doctor` still reports the audit chain from existing records. Known
  regression; do not mistake it for a recording failure.

### Why you cannot avoid the interactive tty

- `sudo -n true` fails (`a password is required`). The only NOPASSWD rule is
  `/etc/sudoers.d/agentos-provision`, which covers only
  `/opt/agent-native-os/scripts/provision-host.sh --apply` — and running the
  script from `/opt` is a **no-op for code** (`REPO == HOME_DIR` returns early
  at `scripts/provision-host.sh:80-82`).
- The tool shell cannot read a password from `/dev/tty`; the agent must not
  run the apply itself. A human runs the commands below on a real tty.

## 2. Step-by-step

All commands are run by a human at a terminal on the host. `KIRA` is
`kirakira`. The export path is `/home/kirakira/.cache/agentos-master-export`.

### Step 1 — Record the pre-change state (unprivileged, any shell)

```sh
systemctl show agentosd.service -p MainPID -p ActiveEnterTimestamp
diff -q /opt/agent-native-os/src/agentosd.py /home/kirakira/.cache/agentos-master-export/src/agentosd.py; echo "diff rc=$?"
agentos health
```

Expected:

```text
MainPID=474157
ActiveEnterTimestamp=Fri 2027-01-01 15:47:47 AEDT
Files /opt/agent-native-os/src/agentosd.py and .../agentosd.py differ
diff rc=1
{
  "ok": true,
  "service": "agentosd",
  "version": "0.1.0",
  "sessions": 4,
  "max_sessions": 8
}
```

Save the old PID (`OLD_PID=474157`) and the old timestamp; the verification
step compares against them. `agentos health` passing on the old broker is
normal — health does not list operations.

### Step 2 — Check who is live and warn about the restart

```sh
agentos session list
```

Expected: a JSON `{"ok": true, "sessions": [...]}` with 4 entries
(`session-204` `pokemon-arena`, `session-202`, `session-200`, `session-201`).
If `session-204` is actively playing a game or has a live bridge, decide with
its owner first: the restart in step 4 kills `session.exec` children in the
broker's cgroup.

### Step 3 — Authenticate sudo (the interactive step)

In a terminal on a real tty (e.g. `Ctrl+Alt+F1` text login, or an XFCE
terminal on `:0`; `tty8` is the LightDM greeter and cannot be driven from
here):

```sh
sudo -v
```

Expected: the password prompt, then no output and rc 0. This caches the sudo
credential for the next ~15 minutes. Re-run `sudo -v` if you pause.

> Do **not** run `sudo -n scripts/provision-host.sh --apply` from the export:
> it fails with `sudo: a password is required` because the NOPASSWD rule
> covers only `/opt/agent-native-os/scripts/provision-host.sh`.

### Step 4 — Apply from the pristine export

```sh
cd /home/kirakira/.cache/agentos-master-export
sudo scripts/provision-host.sh --apply
```

Expected output, in this order (labels from `say()`):

```text
=== code ===
=== configuration ===
=== toolchain ===
APPLIED toolchain /nix/store/<hash>-agent-toolchain (recorded in /var/lib/agentctl-service/current.lock)
=== systemd units ===
=== DSH profile token ===
reused DSH profile token (dsh-profile)
=== check ===
OK   code dir /opt/agent-native-os
OK   stage manifest /var/lib/agentctl-service/manifest.sha256
OK   toolchain /var/lib/agentctl-service/current
OK   agentos group
OK   controller kirakira in agentos
OK   broker socket /run/agent-native-os/broker.sock
OK   agentosd.service active
OK   agentos-task@.service installed
OK   llmproxy.service installed
OK   llmproxy.service active
OK   broker health
OK   controller doctor
OK   DSH token file /home/kirakira/.config/agent-native-os/token
DONE: host provisioned.
```

Notes on the exact output:

- The `APPLIED toolchain …` line comes from `provision-service-account.sh`
  (`apply_flake`). If nix fails to build, the script exits non-zero here and
  `/opt` is already updated; see rollback.
- `check_all` also prints `OK   agentkb.service installed/active` and
  `OK   agentpg.service active` when `/etc/systemd/system/agentkb.service`
  exists (`scripts/provision-host.sh:239-243`). If `provision-knowledge.sh`
  failed on `nix` not in sudo's PATH, those lines read `FAIL` and the script
  exits 1 — this is the known non-fatal path. Code is installed and the
  broker is already restarted.
- If `sudo` asks for the password again, the cache expired; re-run `sudo -v`.
- If a prompt says `NEEDS_ROOT`, you are not root — go back to step 3.

### Step 5 — (Only if step 4 exited before the restart) restart the broker

The apply restarts `agentosd.service` itself (`scripts/provision-host.sh:180`).
If you saw `FAIL broker socket did not appear` or the apply aborted after
`=== systemd units ===`, restart it explicitly:

```sh
sudo systemctl restart agentosd.service
```

Expected: no output, rc 0. Do not restart it a second time if the apply
already did — the restart kills `session.exec` children each time.

### Step 6 — Verify (run from an unprivileged shell; the doctor line is root)

```sh
# 1. PID changed
systemctl show agentosd.service -p MainPID -p ActiveEnterTimestamp

# 2. /opt now matches master
diff -q /opt/agent-native-os/src/agentosd.py /home/kirakira/.cache/agentos-master-export/src/agentosd.py && echo "OPT_IS_MASTER"

# 3. CLI and broker know session.record
/usr/local/bin/agentos session record --help | head -3
agentos session record --session __probe_nonexistent__ --duration 1

# 4. health
agentos health

# 5. doctor (admin, peer UID 0 — must be root)
sudo agentos doctor
```

Expected, in order:

1. `MainPID=` is **different** from `OLD_PID` (`474157`), and
   `ActiveEnterTimestamp` is now. (The unit's `Restart=on-failure` only
   restarts on failure; the apply's `systemctl restart` is what gives a new
   PID.)
2. `OPT_IS_MASTER` printed (diff rc 0).
3. The `--help` shows `usage: agentos session record [-h] [--session SESSION]`
   (the first 3 lines also list `--agent-id`), and the full help includes
   `--out OUT`. The probe against a nonexistent session now reaches the
   broker and returns a broker-level error, e.g.
   `{"ok": false, "error": "no session"}` — **not**
   `unknown operation: session.record`. The CLI exits 1 for any `ok: false`
   response (`src/agentos.py:408`); read the JSON, not the exit code. (The
   probe is side-effect-free: the broker looks the session up before touching
   ffmpeg.)
4. `{"ok": true, "service": "agentosd", "version": "0.1.0", "sessions": N, "max_sessions": 8}`.
5. `sudo agentos doctor` (run as root; as `kirakira` it returns
   `{"ok": false, "error": "admin operation requires peer UID 0"}` and exit 1).
   Expected shape:

```json
{
  "ok": true,
  "checks": {
    "state_dir": {"ok": true, "path": "/var/lib/agent-native-os"},
    "agentctl_py": {"ok": true, "path": "/opt/agent-native-os/bin/agentctl"},
    "stage_manifest": {"ok": true, "path": "/var/lib/agentctl-service/manifest.sha256"},
    "toolchain": {"ok": true, "path": "/nix/store/<hash>-agent-toolchain"},
    "binaries": {"ok": true, "missing": []},
    "socket": {"ok": true, "path": "/run/agent-native-os/broker.sock"},
    "systemd": {"ok": true, "task_unit": true},
    "group_agentos": {"ok": true, "gid": <gid>},
    "sessions": {"count": N, "max": 8, "rows": [ ... ]},
    "audit": {"ok": true, "records": <n>, "reason": null},
    "orphan_session_dirs": []
  },
  "version": "0.1.0"
}
```

If `checks.audit.ok` is `false` with a `reason` like `audit log does not
exist`, that is the known master audit-append regression (section 1), not a
recording failure — check that `sessions.rows` shows the live sessions and
that step 6.3 succeeded.

`checks.agentctl_py.path` is `/opt/agent-native-os/bin/agentctl` (the wrapper
`_resolve_agentctl_bin` selects from `src/agentosd.py:43-56`), not
`src/agentctl.py`; the field name is historical.

### Step 7 — Prove a recording with ffprobe (non-root)

Pick an existing live session from step 2 (e.g. `session-204`; use a
non-destructive one you own, or create a throwaway with
`agentos --agent-id <id> session ensure --label runbook-check` and destroy it
afterwards). Run:

```sh
agentos --agent-id <your-id> session record --session session-204 --duration 2 --out /tmp/runbook-check.mp4
```

`--agent-id` is the profile token's agent id (`agentos --agent-id <id> identity`
shows it); a non-profile token may only record its own session.

Expected: JSON with `"ok": true`, a `path` under
`/var/lib/agent-native-os/evidence/record-session-204-<ts>-<hex>/screen.mp4`
(broker archive), and `"output": "/tmp/runbook-check.mp4"` (client copy), plus
`result.frames > 0`, `result.width`/`result.height` (e.g. `1280`/`800`),
`result.codec: "h264"`, `result.verified: true`, `result.duration` ≈ 2.
Exit code 0.

Then the explicit frame check (the same fields the controller verifies at
`src/agentctl.py:3016-3058`):

```sh
FFPROBE="$(dirname "$(readlink -f /var/lib/agentctl-service/current/bin/ffmpeg)")/ffprobe"
"$FFPROBE" -v error -select_streams v:0 -count_frames \
  -show_entries stream=codec_name,width,height,r_frame_rate,nb_read_frames:format=duration \
  -of json /tmp/runbook-check.mp4
```

Expected:

```json
{
  "streams": [
    {
      "codec_name": "h264",
      "width": 1280,
      "height": 800,
      "r_frame_rate": "30/1",
      "nb_read_frames": "<N>"
    }
  ],
  "format": { "duration": "2.0..." }
}
```

Pass criteria: `codec_name == "h264"`, `width`/`height` match the session
screen, `nb_read_frames > 0` (≈ `duration × fps`, e.g. ≈ 60 at 30 fps for 2 s),
and `duration` ≈ the requested `--duration`. A 48-byte header-only file or
`nb_read_frames: 0` is a failure (the controller would have rejected it; see
`verify_mp4_file`). A missing `ffprobe` sibling means the toolchain repointed
to a store path without ffprobe — re-run step 4's toolchain check.

### Step 8 — Post-checks for the known side effects

```sh
# gateway still healthy on its addresses (expect listeners; no 401 storm)
ss -ltn | grep 18080

# optional: list the new evidence dir
ls -la /var/lib/agent-native-os/evidence/ | tail -3
```

`ss` should still show `127.0.0.1:18080` (and `10.200.0.1:18080`) listeners;
if the system `llmproxy.service` took over and the gateway returns 401s, see
rollback for llmproxy.

## 3. Verification checklist (copy-paste, unattended)

Run as the human; each line has an explicit pass condition.

| # | Command | Pass condition |
|---|---|---|
| 1 | `systemctl show agentosd.service -p MainPID` | value ≠ pre-change `OLD_PID` (was `474157`) |
| 2 | `diff -q /opt/agent-native-os/src/agentosd.py /home/kirakira/.cache/agentos-master-export/src/agentosd.py` | rc 0 (no output) |
| 3 | `agentos session record --help \| grep -q 'session record'` | rc 0 |
| 4 | `agentos session record --session __probe_nonexistent__ --duration 1` | JSON `ok:false`, error ≠ `unknown operation: session.record` (e.g. `no session`); exit 1 expected |
| 5 | `agentos health` | `ok:true`, `service:agentosd`, `version:0.1.0` |
| 6 | `sudo agentos doctor` | `ok:true`, every `checks.*.ok` true, `orphan_session_dirs: []` (audit exception: section 1) |
| 7 | `agentos --agent-id <id> session record --session <live> --duration 2 --out /tmp/runbook-check.mp4` | rc 0, `ok:true`, `result.verified:true`, `result.frames>0`, `result.codec:h264` |
| 8 | `FFPROBE="$(dirname "$(readlink -f /var/lib/agentctl-service/current/bin/ffmpeg)")/ffprobe"; "$FFPROBE" -v error -select_streams v:0 -count_frames -show_entries stream=codec_name,width,height,r_frame_rate,nb_read_frames:format=duration -of json /tmp/runbook-check.mp4` | `codec_name:h264`, `nb_read_frames>0`, width/height match session screen, duration ≈ 2 |
| 9 | `ss -ltn \| grep 18080` | listeners present; gateway still answering |

## 4. Rollback

There is no scripted rollback for a provision; the old code is still in
`/opt` until step 4 overwrites it, so **snapshot before you apply**:

```sh
# before step 4 (as root)
sudo cp -a /opt/agent-native-os /opt/agent-native-os.pre-record
sudo cp -a /etc/systemd/system/agentosd.service /etc/systemd/system/agentosd.service.pre-record
sudo cp -a /etc/systemd/system/agentos-task@.service /etc/systemd/system/agentos-task@.service.pre-record
```

To roll back after a bad apply:

```sh
sudo rm -rf /opt/agent-native-os && sudo mv /opt/agent-native-os.pre-record /opt/agent-native-os
sudo mv /etc/systemd/system/agentosd.service.pre-record /etc/systemd/system/agentosd.service
sudo mv /etc/systemd/system/agentos-task@.service.pre-record /etc/systemd/system/agentos-task@.service
sudo systemctl daemon-reload
sudo systemctl restart agentosd.service
agentos health && systemctl show agentosd.service -p MainPID
```

Expected after rollback: `agentos health` ok, `session.record` again returns
`unknown operation: session.record`, and the broker PID changed again.

Rollback caveats:

- **Toolchain**: `apply_toolchain` repointed
  `/var/lib/agentctl-service/current` to a new store path. Rolling back `/opt`
  does not repoint it; after the `mv` above, re-run
  `sudo /opt/agent-native-os/scripts/provision-service-account.sh --apply --user agentctl --controller-user kirakira --flake /opt/agent-native-os/flake.nix`
  (the `--flake` flag is required; `FLAKE_REF` defaults to empty and
  `apply_flake` returns early without it), or accept the new toolchain
  (ffmpeg/ffprobe are present either way).
- **llmproxy**: if the system `llmproxy.service` took over `:18080` and broke
  the user gateway, `sudo systemctl disable --now llmproxy.service` (the user
  unit keeps serving) — confirm with the gateway owner first.
- **Unit rewrite**: rolling back `agentos-task@.service` restores the Python
  `ExecStart`; already-running session units are not restarted by this.
- **State**: `/var/lib/agent-native-os` state (sessions, evidence, audit) is
  untouched by provisioning except the new `llmproxy/` dir; do not delete it.
  A recording made during verification stays in `evidence/record-*` and is
  safe to remove by hand.
- **Secrets**: `apply_token` reuses the existing token; rollback does not
  change it.

## 5. Reference: where each fact comes from

- `scripts/provision-host.sh` — `install_code` (79-95), `install_wrappers`
  (97-106), `apply_config` (108-123), `apply_state` (134-141),
  `apply_toolchain` (143-149), `apply_units` (160-191), `apply_token`
  (193-214), `check_all` (216-256), `apply` case (259-276).
- `scripts/provision-service-account.sh` — `apply_flake` (nix build to
  `$STAGE_DIR/current`, `APPLIED toolchain` line).
- `src/agentosd.py` — `session_record` (692-798), `doctor` (883-926),
  `health` (930-933), `audit` (207-213), dispatch of `session.record` (975-976).
- `src/agentos.py` — `_add_record_options` (84-97), `_record_request`
  (99-105), record timeout/client copy (376-406), exit code (408).
- `src/agentctl.py` — `build_x11grab_ffmpeg_argv` (2890-2910),
  `resolve_ffmpeg_binary` (2982-3003), `resolve_ffprobe_binary` (3006-3013),
  `verify_mp4_file` (3016-3058), record result shape (3440-3532).
- `systemd/agentosd.service`, `systemd/agentos-task@.service`,
  `systemd/llmproxy.service`.
- README "Recording session displays to video" (lines 307-360).
