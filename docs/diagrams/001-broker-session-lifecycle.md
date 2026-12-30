---
type: diagram
title: "Diagram 001 — Broker session lifecycle"
description: Sequence of client, broker, systemd task unit, controller and session for a broker session.
tags: [diagram, broker, session, lifecycle]
status: current
last_verified: 2026-12-30
---

# 001 — Broker session lifecycle

Contract-bearing projection of [the broker reference](../reference/broker.md) and [the controller reference](../reference/controller.md).

```mermaid
sequenceDiagram
    participant C as agentos / agent_desktop
    participant B as agentosd (broker)
    participant S as systemd
    participant K as agentctl (controller)
    participant X as Session (agentos-<uid>)

    C->>B: request with bearer token (SO_PEERCRED checked)
    B->>B: authenticate; check agent id, quota, grants
    alt session ensure and none exists
        B->>B: allocate UID (20000-29999), display, ports
        B->>S: systemctl start agentos-task@<session>
        S->>K: agentctl create --network isolated --fail-closed --sandbox (+ grants)
        K->>X: Xvfb, xfwm4, Chromium, D-Bus, bounded CUA runtimes, cgroup
        K-->>B: session registered, audit record
    end
    B-->>C: JSON {ok, session.id, status}
    C->>B: session cua / exec / demo
    B->>K: forward to the session under its account
    K->>X: act; append hash-chained audit record
    K-->>C: JSON {ok, result}
    Note over B,K: admin ops (agent add, grant add, doctor) require peer UID 0
    C->>B: session destroy
    B->>S: stop unit; delete account, state dir, DB row
```
