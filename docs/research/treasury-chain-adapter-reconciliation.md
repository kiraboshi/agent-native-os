---
type: research
title: "Retired: treasury-chain-adapter reconciliation (see canonical treasury and research docs)"
description: Redirect notice. Cross-document reconciliation and the landing plan now live in docs/treasury-bank.md and docs/research/crypto-wallet-integration.md.
tags: [treasury, custom-currency, chain-adapter, redirect]
links:
  treasury: [doc:treasury-bank]
  research: [doc:research/crypto-wallet-integration]
---

# Retired bridge: treasury-chain-adapter reconciliation

**Retired redirect — not a normative document.** This file was added by
[PR #294](https://github.com/kiraboshi/agent-native-os/pull/294) (merged into
`master` as `e702ef9` on 2027-01-01) to coordinate two concurrent branches
without editing a sibling agent's worktree. All four stack PRs
([#292](https://github.com/kiraboshi/agent-native-os/pull/292),
[#294](https://github.com/kiraboshi/agent-native-os/pull/294),
[#293](https://github.com/kiraboshi/agent-native-os/pull/293), and
[#296](https://github.com/kiraboshi/agent-native-os/pull/296)) are now merged,
and its rules and mapping tables were duplicated across three documents with
drifting status and line references.

To eliminate competing authorities, **all normative content has been folded into
exactly two canonical documents**. Use only these:

1. **[`docs/treasury-bank.md`](../treasury-bank.md)** — canonical contract for the
   implemented `treasuryd`, `treasuryctl`, `@local/dsh-treasury`, `Ledger`,
   approvals, recovery, HTTP/CLI schemas, `ChainAdapter` / `CurrencySpec` /
   `CustomChainAdapter` ([section 10](../treasury-bank.md#10-custom-currency-profile-and-the-chainadapter-seam)),
   and operator/regtest runbook.
2. **[`docs/research/crypto-wallet-integration.md`](crypto-wallet-integration.md)**
   — canonical crypto payment rail research, pre-flight security audit and
   track-specific P0/P1 gates, greenfield `walletd` design, and:
   - **[Appendix A: currency specification worksheet and canonical 16-row answer
     status](crypto-wallet-integration.md#appendix-a--fill-in-specification-worksheet-for-your-theoretical-cryptocurrency-system-and-wallet)**;
   - **[Section 16.5: canonical post-stack landing plan and merged PR
     record](crypto-wallet-integration.md#165-canonical-post-stack-landing-plan-and-merged-pr-record)**.

Fixture-specific contracts live in
[`docs/research/fixtures/wallet-reference-prototype/README.md`](fixtures/wallet-reference-prototype/README.md),
and the shipped DSH bundle contract lives in
[`dsh/plugins/dsh-treasury/README.md`](../../dsh/plugins/dsh-treasury/README.md).

The filename is kept only so existing GitHub `blob/master/...` links do not 404.
The pre-merge review checklist, pinned `137d574` line references, and historical
test-run notes remain available in Git history at merge commit `e702ef9`
(versions through PR #294 commit `5c0180d`) and earlier branch commits `b175a14`
and `872ae6c`; they are historical records, not open tasks.
