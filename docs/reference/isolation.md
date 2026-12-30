---
type: reference
title: Isolation model
description: The isolation tiers, their principals, what each guarantees and what it does not.
tags: [reference, isolation, security, principals, namespaces, egress]
status: current
last_verified: 2026-12-30
depends_on: [adr/0003-isolation-tiers]
---

# Isolation model

**Status:** Current contract
**Last verified:** 2026-12-30 — checked against `src/agentctl.py` (bwrap args, `child_cmd`, `NEEDS_ROOT`, `apply_egress_policy`, `start_netns`, host policy ceiling, `cua_bounded_failed`), `src/agentctl_cell.py` / `src/cell_seccomp.py` / `src/cell_supervisor.py`, `scripts/provision-*.sh`, `docs/notes/cell-spec-gap.md` and `spec/SPEC.md` at `master` `8f99f7d`; not a live check.
**Decision:** [ADR-0003](../adr/0003-isolation-tiers.md).

## Tiers

| Tier | Principal | Boundary | Guarantee |
|---|---|---|---|
| same-UID | human user | private display, profile, sockets, ports | fault containment only |
| service account | `agentctl` system account | `setpriv --reuid --regid --clear-groups --no-new-privs`; staging tree with copies of tools; traverse-only ACLs | session children are a separate Linux principal |
| broker session | `agentos-<uid>` (20000–29999) | per-session account and `agentos-task@` unit; bwrap sandbox; unshared netns | separate principal, no `/home` or `/root`, loopback-only by default |
| nested host | host state root, optional own account | own `runtime/`, displays, ports; UID and state-root ownership, not process ancestry | one privilege tier per nesting level; host network policy is a ceiling |
| cell | cell account (`same-uid` default, `service-account` with root) | netns, cgroup, seccomp, egress allowlist, comms fabric (XMPP Prosody + msgboard) | commissioned isolated system; the service-account tier is the one with the full boundary |

## Sandbox contents

Broker sessions run the browser and CUA children inside bubblewrap with private `/usr`, `/bin`, `/sbin`, `/lib*`, `/etc`, `/nix`, `/opt`, `/sys`, `--proc /proc`, `--dev /dev` (plus a tmpfs `/dev/shm`), the session directory, `/tmp`, the evidence directory and granted paths; no `/home`, no `/root`. The network namespace has only `lo`. `--fail-closed` makes a failed bounded CUA runtime a hard error.

## Grants

Grants are stored by the broker and passed by the controller: `fs` `ro`/`rw` become `--ro-bind`/`--bind`, `device` grants `--dev-bind`, `network` `isolated` (default) or `host` (any other network grant value is refused). The mount guard refuses read-write mounts of system or private trees ([sandbox reference](sandbox.md#mount-guard)).

## Egress

An isolated session's netns loads an nftables `inet agentos_egress` output chain (policy drop, loopback allowed) applied by `agentctl start`. `network.mode == "egress"` opens only the `allow` list (IP/CIDR or host names resolved to /32 rules); `host` is deliberately unfiltered. The host network policy is a ceiling: a session cannot widen it.

## Fail-closed rules

- A controller asked for a service account without root exits 3 (`NEEDS_ROOT`) with the exact command; no silent fallback to the human UID.
- A broker session that cannot start bounded CUA runtimes is audited as `cua_bounded_failed`; with `--fail-closed` (the broker always passes it) the start is a hard error, otherwise it falls back to the standard daemon + existing-profile grant.
- A missing account, staging tree or ACL is reported `MISSING`/`DRIFT` by provisioning checks.

## Known limits

Same-UID mode is not a security boundary. The profile token is shared by same-UID agents. Tokens are per agent, not per task. The kernel exposes no device cgroup controller, so device denial is not enforced; device grants are additive mounts. The bubblewrap sandbox covers the browser and CUA children, not arbitrary shell commands an agent runs outside the session. Policy is coarse: admin is peer UID 0.

## Related

[Controller](controller.md) · [Sandbox](sandbox.md) · [Security model](../onboarding/11-security-model.md) · [Diagram 002](../diagrams/002-isolation-tiers.md)
