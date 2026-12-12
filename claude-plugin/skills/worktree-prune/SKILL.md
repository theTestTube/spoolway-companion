---
name: worktree-prune
description: Use when the owner asks to audit the worktree workspaces a terminal session manager holds. Lists every linked-worktree workspace with its state, so the worked-out ones can be offered for removal. Read-only.
---

# worktree-prune

`audit` lists every workspace that is a linked worktree, except task worktrees, as one
tab-separated line. It writes nothing and runs no mutating command.

1. Run `bash <this skill's base directory>/worktree-prune.sh audit`.
2. Show the person the table. One line per workspace, these fields in order:

   | Field | Meaning |
   |---|---|
   | workspace | the workspace id |
   | repository | `OWNER/REPO` from the checkout's `origin` URL, empty when it is not a hosted repository |
   | checkout | the worktree's path |
   | branch | the branch, or the short commit when detached |
   | changed | changed files outside `.scratch/` |
   | local | commits on no remote |
   | in-base | `yes` when HEAD is an ancestor of the checkout's `origin/HEAD` |
   | requests | `#<number> <state>`, comma-separated, empty when none |
   | class | `pending`, `done` or `ask` |

3. The class is fixed: a change outside `.scratch/`, a commit on no remote or an open request is
   `pending`; a merged or closed request, or a HEAD in the base and behind its tip, is `done`;
   everything else is `ask`, a clean checkout sitting at its base included. Only the class says
   whether a workspace is safe to remove. A `pending` or `ask` workspace is kept.
4. The base is each checkout's `origin/HEAD`, read from the checkout, never a fixed branch name.
   A checkout under a `*/worktrees/task-*` root is left out of the table: the pipeline owns those.
