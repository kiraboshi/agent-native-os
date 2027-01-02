---
type: note
title: DSH Web profile validation in the disposable test VM
description: How to validate a DSH Web profile (bundle order and preset composition) in the QEMU test VM before restarting the live dsh-web.service, without touching the live profile.
tags: [dsh, dsh-web, profile, vm, qemu, verification, preflight]
status: implemented (scripts/dsh-web-vm-profile-test.sh)
---

# DSH Web profile validation in the disposable test VM

`scripts/dsh-web-vm-profile-test.sh` validates the live DSH Web profile
(`~/.dsh/profiles/web`) inside the disposable QEMU test VM before any
`dsh-web.service` restart. It never writes to the live profile.

## Why a VM copy, not a plain copy

`~/.dsh/profiles/web/node_modules/@local/*` and `@dsh-local/*` are **relative**
symlinks into `~/.dsh/plugins`, `~/Documents/deepseek-harness/default-workspace`
and `~/code/...`. A copied profile cannot resolve them: `dsh --dump-config`
reports `skipping profile bundle "@local/..."` for every one. So the script:

1. resolves the real link targets on the host (from the live profile),
2. ships the `@local` package sources to the VM (`~/.dsh-vm-profile-test/bundles`),
3. re-points the shipped copy's symlinks at that bundle tree,
4. composes (`dsh --profile web --dump-config`) and optionally boots `dsh web`
   in the VM.

The guest's DSH runtime is used with the **runtime's own node** on `PATH`
(`~/.local/share/deepseek-harness/runtime/bin`); the nix `node` build fails
the `node-addon-require-builtin` loader with "host preparation failed".

## Run

```sh
# from the agent-native-os checkout (host or sandbox; needs ssh.sh to the VM)
scripts/dsh-web-vm-profile-test.sh                # compose + boot + preset API
scripts/dsh-web-vm-profile-test.sh --no-boot      # composition checks only
scripts/dsh-web-vm-profile-test.sh --keep-vm      # leave a VM this script started
```

It starts the VM if it is not reachable (restoring nothing — it only runs
`start.sh`) and stops it again only if it started it. The guest test dir
`~/.dsh-vm-profile-test` is wiped on every exit.

## What it checks (exit 1 on the first failure)

1. `dsh --profile web --dump-config` exits 0 in the VM.
2. Zero `skipping profile bundle` lines (all bundles resolve).
3. `agent-preset-registry` is present and not `disabled: true`.
4. `@deepseek-ai/dsh-base` precedes `@deepseek-ai/dsh-web-app` in
   `dsh.profile.bundles` — the layer order that re-enables the registry.
5. With boot: `dsh web` starts, no `pending (waiting for service:
   agentPresets)`, and `POST /api/agentPresets/list` returns 200.

Exit 0 = the profile is safe to restart the live service with. Exit 1 = do
not restart; fix the profile first.

## Relationship to the live pre-restart gate

`~/.dsh/maintenance/dsh-web-preflight.sh` is the fast, in-place gate that
composes the **real** profile (its symlinks are valid in place) right before a
restart. This VM test is the isolated proof: it runs the same composition and a
real boot against a copy, so a bundle-order regression is reproduced without
touching `~/.dsh` or the live service. Run it first when a profile change is
risky; run the in-place preflight immediately before the restart itself.

The failure class: `@deepseek-ai/dsh-base` declares
`agent-preset-registry: disabled: true`; `@deepseek-ai/dsh-web-app` re-enables
it. If `dsh-base` moves after `dsh-web-app` in `dsh.profile.bundles`, the
registry stays disabled, all `preset-*` rows wait on `agentPresets`, and
`/api/agentPresets/list` returns 404 while systemd and the HTTPS probe still
look healthy. Reproduced in the VM by moving `dsh-base` to the end: 16 pending
presets and API 404.

## Test VM

`/home/kirakira/vms/agent-native-os` (see the "Test VM (QEMU)" section of
`README.md`). Shared host resource: do not `./reset.sh` while another agent is
using it. The VM's DSH runtime is `~/.local/share/deepseek-harness/runtime`
under `/home/kirakira`; `scripts/dsh-web-vm-profile-test.sh` uses
`/home/kirakira` explicitly because the root SSH session's `$HOME` is `/root`.
