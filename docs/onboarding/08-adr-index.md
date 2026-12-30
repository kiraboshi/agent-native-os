---
type: onboarding
title: ADR domain map
description: Domain-oriented map for recalling decisions; status lives only in the ADR index.
tags: [onboarding, adr, decisions]
status: current
last_verified: 2026-12-30
---

# ADR Domain Map

This is a selected domain map for finding decisions, not a second status registry. [The ADR index](../adr/README.md) owns status; each record owns its rationale. The map is updated in the same change that accepts an ADR.

| Domain | Decisions |
|---|---|
| Documentation and knowledge | [ADR-0001](../adr/0001-documentation-as-context-architecture.md) documentation as context architecture · [ADR-0006](../adr/0006-okf-front-matter-for-library.md) OKF front matter; whole-repository library (default) |
| Authority | [ADR-0002](../adr/0002-broker-as-sole-authority.md) broker as sole authority |
| Isolation | [ADR-0003](../adr/0003-isolation-tiers.md) isolation tiers and same-UID limits |
| Sandbox | [ADR-0004](../adr/0004-sandbox-policy-one-document.md) one backend-neutral policy document |
| Toolchain | [ADR-0005](../adr/0005-toolchain-built-at-provision.md) toolchain built at provision time |
