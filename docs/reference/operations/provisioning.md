---
type: guide
title: Provisioning runbook
description: Provision, check and remove the host broker, service account, cells and knowledge service.
tags: [operations, provisioning, broker, systemd, host]
status: current
last_verified: 2026-12-30
---

# Provisioning runbook

**Status:** Current procedure
**Last verified:** 2026-12-30 — flags, paths, env vars, `agentos doctor` checks and the provisioning scripts checked against `scripts/provision-*.sh`, `scripts/test-shared-vhost-vm.sh`, `systemd/`, `src/agentosd.py`, `src/agentos.py`, `src/agentctl.py` and README at `master` `8f99f7d`; privileged steps were not executed for this page.

Exact options are owned by each script (`--help`). These steps are class C4 ([development governance](../development-governance.md#1-change-classes)): run by the owner in a named environment and record the result.

## Preconditions

- Root on the target host; the controller user exists and is the human who will run agents.
- The repository checkout at a known revision.
- For the flake toolchain: the `cua-driver` 0.87.0 x86_64-linux release binary (not committed) — `provision-service-account.sh --flake` auto-discovers `vendor/cua-driver/cua-driver`, else `tools/bin/cua-driver`; `CUA_DRIVER_INPUT=<dir>` (a dir holding the binary) or `--override-input cua-driver path:<dir>` points at it elsewhere.

## Broker (recommended deployment)

```sh
sudo scripts/provision-host.sh --apply     # idempotent
sudo scripts/provision-host.sh --check     # OK / FAIL per item, non-zero when any check fails
```

Installs `/opt/agent-native-os`, builds the toolchain to `/var/lib/agentctl-service/current` (recording it in `/var/lib/agentctl-service/current.lock`), creates the `agentos` group, writes `/etc/agent-native-os/broker.env` (`AGENTOS_HOME`, `AGENTOS_STATE_DIR`, `AGENTOS_STAGE_DIR`, `AGENTOS_SOCKET`, `AGENTOS_MAX_SESSIONS`, `AGENTOS_CONTROLLER_USER`, `AGENTOS_DISPLAY_BASE`, `AGENTOS_PORT_BASE`, `AGENTOS_UID_MIN`, `AGENTOS_UID_MAX`), installs `agentosd.service`, `agentos-task@.service`, `llmproxy.service` and the knowledge units, runs `provision-knowledge.sh --apply`, starts the broker on `/run/agent-native-os/broker.sock` and creates the `dsh-profile` token at `~/.config/agent-native-os/token`. `--uninstall [--purge]` removes `agentosd`/task units, wrappers, `broker.env` and the `agentos` group (it leaves `llmproxy.service` installed) and, with `--purge`, the state directory.

## Service account (hardened, without the broker)

```sh
sudo scripts/provision-service-account.sh --apply --user agentctl --controller-user <user> --flake ./flake.nix
sudo ./bin/agentctl service-account-check --account agentctl
```

Creates the `agentctl` account, the root-owned `/var/lib/agentctl-service/bin` staging tree and traverse-only ACLs; with `--flake` it also builds the toolchain to `$STAGE_DIR/current`, `$STAGE_DIR/llmproxy` and the `agentkb`/`agentpg` binaries (`$STAGE_DIR/current.lock` records the toolchain). `--check` reports `OK`/`MISSING`/`DRIFT`; `--uninstall` removes the account, the staging tree and the ACLs (refusing to delete the controller user).

## Cells and knowledge

- `scripts/provision-cell.sh` — per-cell root setup (`--apply|--check|--uninstall --cell c-<8hex>`): the cell's Linux principal, ownership of its state root, its loopback-only network namespace and cgroup node ([cell gap analysis](../../notes/cell-spec-gap.md)).
- `scripts/provision-knowledge.sh` — knowledge service setup: the `agentpg`/`agentkb` accounts, PostgreSQL 17 cluster with `pg_textsearch`, schema and migrations, `/etc/agent-native-os/agentkb.env`, the `agentpg`/`agentkb`/`agentkb-backup` units, and the human admin token in `/etc/agent-native-os/agentkb-admin.token`. It does not register a project (no `agentkb project add`); project registration is a separate admin step; registration defaults to the whole repository (`path` scopes it to a subdirectory, [ADR-0006](../../adr/0006-okf-front-matter-for-library.md)). The memory-sync timer (`systemd/agentkb-memory-sync.{service,timer}`) is not installed by this script or `provision-host.sh`; installing it is a manual step (user units).

## Verification

```sh
agentos health
agentos doctor                       # admin: state dir, agentctl.py, stage manifest, toolchain, binaries, socket, task unit, agentos group, sessions, audit chain, orphan session dirs
./bin/agentctl audit verify --central
```

## Rollback

`--uninstall` for the broker or service account; `agentos session destroy` and `agentos agent remove --id <id> --force` to remove sessions and agents. Removal never deletes the controller user.

## Related

[Broker](../broker.md) · [Controller](../controller.md) · [Evidence runbook](evidence.md)
