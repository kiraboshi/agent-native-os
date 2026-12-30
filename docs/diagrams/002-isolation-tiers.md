---
type: diagram
title: "Diagram 002 — Isolation tiers"
description: Principals, namespaces, sandbox and mounts for each isolation tier.
tags: [diagram, isolation, sandbox, security]
status: current
last_verified: 2026-12-30
---

# 002 — Isolation tiers

Contract-bearing projection of [ADR-0003](../adr/0003-isolation-tiers.md) and [the isolation reference](../reference/isolation.md).

```mermaid
flowchart TB
    H[Human user UID 1000, display :0]
    subgraph same[Same-UID tier - fault containment only]
        A1[agentctl as human user] --> D1[Xvfb :98, private HOME, ports]
    end
    subgraph svc[Service-account tier]
        A2[agentctl root] -->|setpriv --no-new-privs| SA[agentctl account] --> D2[Session children]
    end
    subgraph broker[Broker session tier]
        BR[agentosd] -->|agentos-task@ unit| U[agentos-<uid> account] --> D3[bwrap sandbox: no /home, /root] --> N3[isolated netns + egress chain]
    end
    subgraph cell[Cell tier]
        CC[cell account] --> D4[netns + cgroup + seccomp] --> N4[egress allowlist] --> CM[XMPP comms fabric + DSH profile]
    end
    H -.->|never inherited| same
    H -.->|never inherited| svc
    H -.->|never inherited| broker
    H -.->|never inherited| cell
    MG[Mount guard: rw refused under system and private trees] --- D3
```
