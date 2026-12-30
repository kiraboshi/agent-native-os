---
type: adr
title: Architecture Decision Records — index
description: Status and supersession index of all ADRs; the single owner of decision status.
tags: [adr, index]
status: current
---

# Architecture Decision Records

ADRs record significant decisions, their context and consequences. The constitution ([docs/constitution.md](../constitution.md)) defines the ADR standard; the [documentation policy](../DOCUMENTATION.md#maintaining-adrs) says how they are maintained.

## Format

Each ADR is `docs/adr/NNNN-short-title.md` with front matter (`type: adr`, `title: "ADR-NNNN: ..."`, `description`, `tags`, `status`, `date`, optional `supersedes`, `depends_on`, `links`) and a body with:

- `# ADR-NNNN: Title`
- **Status** (the same word as the front matter: `draft` | `proposed` | `accepted` | `superseded` | `deprecated`)
- **Date**, **Confidence**, **Depends-on**, **Constraints-established**, **Supersedes**
- Context, Decision, Consequences

Statuses: `draft` and `proposed` are not binding; `accepted` binds future work; `implemented` is not a status (accepted decisions say in their consequences what is implemented). Accepted does not mean implemented; implemented does not mean live-proved.

## Index

| ADR | Title | Status | Date |
|---|---|---|---|
| [0001](0001-documentation-as-context-architecture.md) | Documentation as context architecture | accepted | 2026-12-30 |
| [0002](0002-broker-as-sole-authority.md) | The broker is the sole authority for agents, tokens, grants and quotas | accepted | 2026-12-30 |
| [0003](0003-isolation-tiers.md) | Isolation is a Linux principal boundary; same-UID mode is fault containment | accepted | 2026-12-30 |
| [0004](0004-sandbox-policy-one-document.md) | One backend-neutral sandbox policy document | accepted | 2026-12-30 |
| [0005](0005-toolchain-built-at-provision.md) | The toolchain is built at provision time, never at agent runtime | accepted | 2026-12-30 |
| [0006](0006-okf-front-matter-for-library.md) | Every maintained page carries OKF front matter and the whole repository is the library | accepted | 2026-12-30 |

ADR-0002 to ADR-0006 record decisions the repository already implements; they were written retroactively when the framework was adopted (ADR-0001).
