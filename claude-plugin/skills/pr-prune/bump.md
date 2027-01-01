# Bump

A companion bump inside a pr-prune run: every consumer of `--repos` whose pin is behind, then every open branch brought up to the new pin. Spoolway runs a task's scripts from the task's own worktree, so a branch cut before the bump keeps running the old ones until its base is merged in. The **resync** is part of the bump.

## 1. Look for one in flight

An open pull request or a branch `spoolway-companion-*`, a checkout under `<git dir>/spoolway-bump/`, a queued task that takes the revision, or another session at it (`herdr agent list`). One at the companion's tip is the bump: carry on from its state. One behind the tip is superseded: a candidate to close, and its checkout goes with `setup.sh bump-finish`.

## 2. Take it

The road is the companion's `setup` skill, section **A bump**. It is user-invoked, so read it and run its script. Both sit in the user-scope install:

`jq -r '.plugins["spoolway-companion@spoolway-companion"][] | select(.scope == "user") | .installPath' ~/.claude/plugins/installed_plugins.json`

- Run `setup.sh bump` for one consumer at a time, from its main checkout: the first one also moves the machine's install. Resolve the path again after it, and read the section at the new revision before going on.
- The page passes of several consumers are independent: one subagent each.
- When that section itself brings open worktrees up to the pin, use it in place of step 4 here.
- Show the owner every `to do:` line.
- Run the consumer's gates and script tests in the bump checkout before `bump-pr`. A red one is usually a fixture of the consumer's that copies the scripts by name and lacks a new one: fix it there, in a commit of its own. Run the tests once more from the main checkout after the merge: one that reads the branch it runs on can pass in the pull request and fail on the base.
- Work an earlier bump left undone is in git: a page recompile of a closed one can be cherry-picked, then brought to the new revision.

Done when each consumer has its pull request open, or `nothing to bump`.

## 3. Land it

A bump's pull request has no task, so the audit classes it `merge` once green. Merge it like any other, then run `setup.sh bump-finish <checkout>` and fast-forward the consumer's main checkout when it is clean and on its default branch.

The owner's, right after: `spoolway dispatch reload` in each consumer, and a restart of Claude Code. A dispatcher keeps the pipelines it loaded, so wait for the reload before any resume.

## 4. Resync the open branches

For each consumer that landed, take every open task branch: the open pull requests of the audit, and the worktrees of its stopped tasks.

| branch | what to do |
|---|---|
| a lane is at work on it | leave it; take it when it stops |
| stopped, or done and waiting for its chain | merge `origin/<base>` in and, when it has a pull request, push |
| stacked on another open branch | resync the parent first, then merge the parent in |
| its pull request has merged | leave it |

- The terms of a repair hold (step 4 of the skill), one subagent per independent unit.
- A conflict in a file `.spoolway/plugin.lock` lists is the companion's: take the base's side whole.
- The wiki's log conflicts on almost every branch, because the bump appends to it: keep both sides. A lane that reaches `pin` after the bump blocks there for the same reason: merge the base by hand, push, then resume with `--stage pin`, which pushes nothing when it has no page to move.
- A page pin that conflicts on its `verified` lines alone belongs to the pipeline's `pin` step: keep the branch's lines. A task already past `pin` has nobody to do it: read the page, then set `verified_commit` to the merge commit in a commit of its own.
- `handover` squashes from the merge base, so merging the base in before it is safe. Check the first one: the files of its pull request are the task's own.

Done when every branch of the table contains its consumer's bump, or is named as skipped with its reason.

## 5. Free what waited for it

After the owner's reload, resume the stopped tasks whose reason names the bump or a file it brought: that is their new fact. Read each task's "Left for a person" for follow-ups the bump unlocks, and name them to the owner.
