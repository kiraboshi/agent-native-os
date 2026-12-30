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
**Last verified:** 2026-12-30 — commands and preconditions against `scripts/provision-*.sh`, `systemd/` and README at `master` `8f99f7d`; privileged steps were not executed for this page.

Exact options are owned by each script (`--help`). These steps are class C4 ([development governance](../development-governance.md#1-change-classes)): run by the owner in a named environment and record the result.

## Preconditions

- Root on the target host; the controller user exists and is the human who will run agents.
- The repository checkout at a known revision.
- For the flake toolchain: the vendored `cua-driver` 0.87.0 x86_64-linux release placed outside the repository and passed as a path input (`CUA_DRIVER_INPUT=<dir>` or `--override-input cua-driver path:<dir>`).

## Broker (recommended deployment)

```sh
sudo scripts/provision-host.sh --apply     # idempotent
sudo scripts/provision-host.sh --check     # OK / MISSING / DRIFT per item, non-zero on drift
```

Installs `/opt/agent-native-os`, builds the toolchain to `/var/lib/agentctl-service/current`, creates the `agentos` group, writes `/etc/agent-native-os/broker.env`, installs `agentosd.service` and `agentos-task@.service`, starts the broker on `/run/agent-native-os/broker.sock` and creates the `dsh-profile` token at `~/.config/agent-native-os/token`. `--uninstall [--purge]` removes units, wrappers and, with `--purge`, the state directory.

## Service account (hardened, without the broker)

```sh
sudo scripts/provision-service-account.sh --apply --user agentctl --controller-user <user> --flake ./flake.nix
sudo ./bin/agentctl service-account-check --account agentctl
```

Creates the `agentctl` account, the root-owned `/var/lib/agentctl-service/bin` staging tree and traverse-only ACLs. `--check` reports `OK`/`MISSING`/`DRIFT`; `--uninstall` removes them.

## Cells and knowledge

- `scripts/provision-cell.sh` — cell prerequisites and provisioning ([cell gap analysis](../../notes/cell-spec-gap.md)).
- `scripts/provision-knowledge.sh` — knowledge service setup (PostgreSQL, `agentkb` units, project registration with the whole repository as the library, [ADR-0006](../../adr/0006-okf-front-matter-for-library.md)).

## Verification

```sh
agentos health
agentos doctor                       # admin: state dir, toolchain, binaries, socket, units, group, sessions, audit chain
./bin/agentctl audit verify --central
```

## Rollback

`--uninstall` for the broker or service account; `session destroy` and `agent remove --force` to remove sessions and agents. Removal never deletes the controller user.

## Related

[Broker](../broker.md) · [Controller](../controller.md) · [Evidence runbook](evidence.md)
