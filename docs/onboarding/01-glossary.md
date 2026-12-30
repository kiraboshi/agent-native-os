---
type: onboarding
title: Glossary
description: Shared vocabulary for Agent Native OS.
tags: [onboarding, glossary]
status: current
last_verified: 2026-12-30
---

# Glossary

| Term | Meaning |
|---|---|
| agent | A registered broker caller: id, role (`agent` or `profile`), token hash, quota. |
| broker (`agentosd`) | Root systemd service on `/run/agent-native-os/broker.sock`; authority for agents, tokens, grants, quotas and session accounts. |
| client (`agentos`) | CLI talking JSON to the broker socket; the `agent_desktop` tool is another client. |
| controller (`agentctl`) | Creates, starts, stops and destroys sessions; runs demos, approvals, audit and toolchain commands. |
| session | One agent-owned desktop: display, ports, private HOME, private D-Bus, cgroup, audit chain. |
| host | One controller state root with its own `runtime/`, sessions, displays and ports (nested host). |
| cell | A commissioned isolated agent system: own account, netns, cgroup, comms fabric (Prosody XMPP), DSH profile, quota. |
| grant | Explicit `fs` (`ro`/`rw`), `device` or `network` capability stored by the broker. |
| sandbox policy | Backend-neutral document (`sandbox/config.py`): resources, mounts, network, ports. |
| backend | `display` (bwrap + netns), `qemu`, `unkernel` (wasm Linux). |
| toolchain | Immutable Nix store path published at provision time; sessions prepend it to `PATH`. |
| bounded CUA runtime | Cua Driver v3 daemon restricted by a capability manifest (browser-only or desktop-only). |
| llmproxy | OCaml LLM gateway: provider registry, proxy keys, quotas, ledger, dashboard. |
| agentkb | OCaml knowledge service: library and session-memory bases, HTTP/MCP API. |
| OKF | Open Knowledge Format front matter that turns a page into a concept in the knowledge graph. |
| evidence | A dated, host-bound observation kept in `evidence/` or a report. |
