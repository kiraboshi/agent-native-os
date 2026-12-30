---
name: dsh-maintenance-playbook
description: "maintenance-team guidance"
---

# dsh-maintenance-playbook

Generated guidance for maintenance-team.

Report the installed DSH version (dsh --version, runtime package.json) and
the npm dist-tags for @deepseek-ai/dsh, plus versions of profile-installed
packages that track DSH (e.g. dsh-experimental-session-search). Also list
agent-system-dsl: its version/commit, its last DSH runtime test result,
and the DSH packages it names (from src/compile.js and src/runtime-check.js)
so the guide analyst can check them against the target release. Output a
version gap table. Read-only.

