---
name: worktree-prune
description: Use when the owner asks to audit or remove the worktree workspaces a terminal session manager holds. Lists every linked-worktree workspace with its state and live agents, then removes only the finished ones the owner names, keeping their .scratch/.
---

# worktree-prune

`audit` lists every workspace that is a linked worktree, except task worktrees, as one
tab-separated line. It writes nothing and runs no mutating command. It may end with a section of
stale per-path plugin records; those are the owner's to clean, never the script's.

## Audit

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
   | agents | each live agent as `kind · session id · title`, comma-separated, empty when the workspace holds none |
   | class | `pending`, `done` or `ask` |

3. Read every live agent in a `done` workspace before you trust its class. For each agent the
   `agents` field lists, take its live name or pane id from `herdr agent list` and run
   `herdr agent read <target> --source recent-unwrapped --lines 120`. Completion criterion: every
   live agent in a `done` workspace has been read.
4. Move a `done` workspace to `ask` when one of its agents is mid-task or its last screen
   ends in a question. Completion criterion: every `done` workspace still in the table has no
   agent mid-task and none waiting on a question.
5. Write the notes table to `./.scratch/worktree-prune-notes.md` before any `remove` step, and
   name that path to the owner. Create `./.scratch/` when it is missing. One row per workspace:
   workspace, worktree, branch, pull request, and each agent's kind, session id and title, so a
   session closed with its workspace can still be resumed by id.
6. The class is fixed: a change outside `.scratch/`, a commit on no remote or an open request is
   `pending`; a merged or closed request, or a HEAD in the base and behind its tip, is `done`;
   everything else is `ask`, a clean checkout sitting at its base included. Only the class says
   whether a workspace is safe to remove. A `pending` or `ask` workspace is kept.
7. The base is each checkout's `origin/HEAD`, read from the checkout, never a fixed branch name.
   A checkout under a `*/worktrees/task-*` root is left out of the table: the pipeline owns those.
8. `audit` may end with a `# stale plugin records` section: the per-path `project` records in
   Claude Code's plugin registry `$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json` whose
   `projectPath` no longer exists, one line each as plugin id, project path and revision. These
   records are the owner's to clean, by hand or with the setup skill's `prune`, and this skill
   never edits that file: the script reads it only. No stale record, or no file, means no section.

## Remove

`remove` takes workspace ids, re-reads each one, and removes only the `done` ones.

1. After the notes table is written, ask the owner about every `ask` workspace in the table
   through the question UI, one question naming the workspace, its checkout and what closing it
   would end. Completion criterion: each `ask` workspace has an answer.
2. Run `bash <this skill's base directory>/worktree-prune.sh remove <workspace>…` with the
   `done` workspaces plus only the `ask` workspaces the owner named. Never pass a workspace the
   owner did not name, and never pass `--force` to anything.
3. `remove` re-classifies each named workspace at the moment it runs, so one that became dirty
   since the audit is refused; it never removes a `pending` or `ask` workspace. The exit is
   non-zero when any named workspace was refused.
4. Each removed workspace has its non-empty `.scratch/` archived under the main checkout's
   `.scratch/worktree-prune/<workspace>/` before the worktree goes. Say that path to the owner.
   A removal that leaves the directory or the git worktree entry behind is reported on stderr as
   a failure.
