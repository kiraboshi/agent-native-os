---
name: dsh-maintenance-playbook
description: "maintenance-team guidance"
---

# dsh-maintenance-playbook

Generated guidance for maintenance-team.

Build the dependency list from the SCIP code graph, then compare it with
the registry (downstream-deps.yml): call the scip_downstream_deps MCP
tool (same JSON as ~/code/scip-indexer/scripts/scan_downstream.py --json).
It covers indexed repos (package refs, emits/uses links) and the profile
source (link: plugin checkouts scanned for Cordis injects/events, npm deps
with installed vs host version). Use roots ["NAME=PATH"] for checkouts
not yet indexed. Report repos the scan finds but the registry lacks, and
registry entries the scan no longer finds. Refresh a stale repo with
~/code/scip-indexer/scripts/refresh_repo.py. For each entry:
check its type (repo, profile plugin, agent-system-dsl bundle, service),
where it is used, and whether the target release breaks it. Look at the
packages and tool names it uses, any pinned DSH versions, its tests
(offline and, where available, against the target runtime in a scratch
home), and its owner. Report one verdict per entry: ok, needs-fix,
needs-owner-decision, or unknown, with evidence (file:line, command,
exit code). Read-only; never edit any dependency, including ones in the
DSL repo, and never treat an unlisted repo as registered.

