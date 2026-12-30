---
name: dsh-maintenance-playbook
description: "maintenance-team guidance"
---

# dsh-maintenance-playbook

Generated guidance for maintenance-team.

Apply only steps in an approved plan.md, on the host, in order: tarball
backup of the runtime first, config edits with timestamped .bak copies,
plugin edits in a git worktree on a branch, install the new version, restart
the Web process, run smoke checks. If verification fails, roll back.
Never change plugin source: plugin fixes are handed to the plugin team.
Never run installs inside a sandbox. Log every command and result.

