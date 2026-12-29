# Agent instructions

## Git workflow: one isolated worktree and branch per task

`master` is integration-only. Never commit or push directly to `master` from an
agent workspace or a shared checkout. Every task lands through a pull request.

1. Start from a fresh `origin/master`:

       git fetch origin

2. Create an isolated worktree on a new branch for your task — one worktree and
   one branch per task/agent. Do not reuse another agent's worktree or branch,
   and do not switch branches in a shared checkout.

   - With DSH's worktree tools (`Change requests & worktrees` enabled):

         enter_worktree({ name: "<agent>-<task>" })

     This creates the checkout under `.agents/worktrees/<name>` and enters it.
   - Otherwise:

         git worktree add .agents/worktrees/<agent>-<task> -b <agent>/<task> origin/master

3. Do all edits, builds and tests inside that worktree, and commit there.

4. Push the branch and open a PR against `master`:

       git push -u origin <agent>/<task>
       gh pr create --base master --fill

   Never push `master` directly, and never force-push a shared branch.

5. If `origin/master` moves, rebase your branch inside your worktree:

       git fetch origin && git rebase origin/master

   Resolve conflicts there, then update the PR.

6. After the PR merges, clean up: `exit_worktree()` if you entered with the DSH
   tool, otherwise `git worktree remove .agents/worktrees/<name>` and
   `git branch -d <agent>/<task>`. Delete the remote branch if it remains.

Notes:

- The main checkout stays on `master` and clean; use it only to fetch/pull and
  to create or remove worktrees.
- `.agents/worktrees/` is the worktree pool and is ignored by Git.
- Branch names use `<agent>/<short-task>`, for example `lead/agents-md-worktree-rule`
  or `cell/comms-fabric`.
- Multiple agents may share this repository. Run `git worktree list` and
  `git fetch origin` before starting, and claim your branch name so two agents
  do not collide.
- Never edit files in another agent's worktree or checkout; coordinate with the
  owning agent instead (a session message or a PR comment).
- The same rule applies to any other clone of this repository: before starting
  work, move to a worktree and branch as above; never work on `master` in a
  clone other agents use.

## Isolated testing

For tests that need a clean, disposable machine (provisioning, hardened demos,
desktop/browser checks), use the host-local QEMU test VM instead of this
machine's live desktop. Its location, access, lifecycle and fresh-build steps
are in the "Test VM (QEMU)" section of `README.md`.
