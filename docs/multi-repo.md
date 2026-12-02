# Multi-repo pipelines

Some changes span repositories: an app and the library it builds against, a service and its
infrastructure. spoolway runs a task in one worktree of one repository; the companion adds what a
task needs to change others alongside it, without knowing which ones or how they are related.

The pieces are three steps of the Developing pipeline, one frontmatter key, and the consumer's
scripts behind the steps ([extension-points.md](extension-points.md)).

## The pieces

- **`repos`**: a frontmatter list on the task naming the repositories it changes. The companion
  never interprets it: it passes it through to the consumer's scripts and to the prompts, and the
  consumer decides what an entry means (a repository name, a directory, a short alias). A task
  with no `repos`, or one naming only its own repository, is a single-repo task.
- **`extra-worktree`** (first step): the consumer's `scripts/spoolway/extra-worktree.sh` cuts a
  worktree on the task's branch name in each extra repository `repos` names. It fails, and the
  task blocks, when a repository cannot be reached or a worktree cannot be cut.
- **`extra-handover`** (after `review`, before `handover`): the consumer's script pushes each extra
  repository's branch and opens its pull request, then waits for whatever must be green before the
  task's own pull request opens. It runs first because a consumer's CI often resolves the sibling
  repositories by the branch name: the extra branches have to exist on the remote before the main
  pull request's CI starts. The step's `timeout` is the `ci` step's, 45 minutes, sized for one
  wait of `CI_WAIT_SECONDS`; a script that waits on several extra repositories one after another
  raises it on its own machine with
  `spoolway pipeline override developing --set extra-handover.timeout=<n>m` (spoolway 0.17.0 or
  later), and the same for every other Developing pipeline it runs.
- **`extra-cleanup`** (after `report`, before `collect`): the consumer's script removes the extra
  worktrees. It leaves alone a worktree holding work the remote does not have, says so, and still
  passes, so nothing unpushed is lost and the task still finishes.

Every one of the three passes at once for a task whose `repos` names no extra repository. That
check is the consumer's: the companion's types have no list of repositories to compare against.
The templates setup writes keep that list in `.spoolway/companion.env` ([below](#the-companions-templates)).

## What the shipped steps assume

- The `ci` step (`ci.sh`) waits only on the task's own pull request in the run's repository. The
  extra pull requests and their CI belong to `extra-handover`.
- A task that changed only extra repositories leaves its own branch with nothing to merge.
  `task_unchanged` in `lib.sh` tests for exactly that: the consumer's `handover.sh` uses it to open
  no pull request and pass, and `ci` uses it to pass with no pull request to wait on.
- The implementing and reviewing lanes edit an extra repository only in its worktree. They read
  where those worktrees are from the consumer's `CLAUDE.md` or `docs/agents/projects.md`
  ([extension-points.md](extension-points.md#docsagentsprojectsmd)).
- Materializing's `tickets` lane writes `repos` on each draft from the grill's breakdown, and the
  consumer's `materializing-drafts.sh` may check the two agree.

## A worked example

`acme/shop` is a web shop; its UI components come from `acme/shop-lib`, a library checked out
beside it and built from source in CI. Tasks are queued in `acme/shop`. A task that changes a
component and the page using it carries:

```yaml
---
id: t42-checkout-button
title: "feat(checkout): show the total on the pay button"
group: checkout
pipeline: developing
ticket: https://github.com/acme/shop/issues/42
base: main
repos: [shop, shop-lib]
---
```

`acme/shop` keeps where the library's worktrees go as a key of its own:

```text
# .spoolway/companion.env
SHOP_LIB_WORKTREES=../shop-lib-worktrees
```

and its `scripts/spoolway/extra-worktree.sh` reads it:

```bash
#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"

no_arguments extra-worktree "$@"
own_step extra-worktree
step_skipped "$SPOOLWAY_TASK_FILE" extra-worktree && exit 0
frontmatter_list_has "$SPOOLWAY_TASK_FILE" repos shop-lib || { echo "extra-worktree: no extra repository"; exit 0; }

root=$(companion_env SHOP_LIB_WORKTREES)
[ -n "$root" ] || { echo "ENVIRONMENT: SHOP_LIB_WORKTREES is not set in .spoolway/companion.env" >&2; exit 1; }
[ -d ../shop-lib ] || { echo "ENVIRONMENT: no shop-lib checkout beside this repository" >&2; exit 1; }

branch=$(git branch --show-current)
git -C ../shop-lib fetch origin
git -C ../shop-lib worktree add -B "$branch" "$root/$branch" origin/main
```

The run then goes:

1. `extra-worktree` cuts `../shop-lib-worktrees/<branch>` on the task's branch name.
2. `implement` changes the component there and the page in the task's worktree, as `CLAUDE.md`
   tells it where the library's worktree is. `checks` runs `acme/shop`'s checks, which build the
   library from the sibling worktree.
3. `review` reads both diffs.
4. `extra-handover` pushes the library branch, opens its pull request in `acme/shop-lib`, and waits
   for its CI.
5. `handover` opens the `acme/shop` pull request. Its CI checks out `acme/shop-lib` at the branch of
   the same name, which now exists. `ci` waits on this pull request only.
6. After `report`, `extra-cleanup` removes the library worktree once its branch is on the remote.

Who merges the two pull requests, and in what order, is `merge`'s job once the chain's top task has
the person's acceptance in `dod` — a task that changes extra repositories is merged bottom-up
there. A task that waits on another project's work names it in `requires:`, which `handover.sh`
renders as a `## Waits on` section of the pull request body (for people), and `merge.sh` reads as
the gate below.

## The closing step, `merge`

`merge` runs after `dod` and before `signals` in every Developing pipeline, as a command step
with `last: true`: only the highest task of a chain runs it, and every task below walks past to
`signals`. It merges nothing until its whole pre-flight has passed, then closes the tickets the
workflow cannot reach.

- **The order is fixed, never read from prose.** The top task walks `depends_on` down through the
task files in the queue or the archive. For each task, bottom-up, it takes the extra repositories
its `repos` lists, in that order, and finds each pull request by the task's branch name there.
Last comes the top task's own pull request, merged through GitHub's asynchronous merge endpoint
(`merge_method=merge`, the head just read as `sha`), which also merges the whole downstack. The
`Merge order:` line and the `## Waits on` section `handover.sh` writes into the pull request body
are informational; `merge.sh` reads neither. A task that needs another order is merged by a
person by hand.
- **The pre-flight.** Every pull request of the chain (each task's extras, then the top task's
own) is re-read through the `check_target` verdict of `ci.sh`: green, open, not a draft, on the
head the worktree is on. Only `pending` waits inside the step, up to 35 minutes
(`CI_WAIT_SECONDS`); a head not yet the pushed commit (`stale`) counts as pending. A red check, a
conflict beyond the pages' pin lines, a draft, a closed pull request or no check at all blocks.
- **A partial merge.** If a merge fails after an earlier one went in, the step blocks naming every
pull request that merged and the one that failed. Nothing is reverted. The script is idempotent:
a resume at `merge` skips what merged, re-reads the rest and continues.
- **A pin-lines-only conflict.** A conflict on the task's own pull request that touches only the
pages' `verified_commit:`/`verified:` lines exits non-zero without reporting, and the step's
`on_fail` sends the task to `repin` (`pins.sh pin`), which merges the base keeping this branch's
pins and moves them. A pin-line conflict on an extra repository's pull request blocks: `repin`
acts on this worktree only.
- **`requires:` is a list of full URLs.** For every task of the chain the pre-flight checks each
value: a pull request URL must be merged, an issue URL must be closed. Only an open one waits,
within the same 35 minutes, so an unmet `requires:` never leaves a partial merge. Any value that
is not a readable URL — `owner/repo#12`, free text — always blocks. Write the full URL:
`https://github.com/<owner>/<repo>/pull/<n>` or `https://github.com/<owner>/<repo>/issues/<n>`.
- **The tickets.** After the merges, `merge.sh` closes each chain task's `ticket:` when the task's
frontmatter does not say `close_on_merge: false` and the issue carries neither `wayfinder:map` nor
`ready-for-human`, in whatever repository it lives. It re-reads the body and blocks if a `- [ ]`
remains, then closes like `.github/workflows/spoolway-issues.yml` does: a comment naming every
merged pull request, `completed`, and the same queue-state labels removed. Only when the issue
lives in the project's own repository does it wait up to 2 minutes for the workflow first. A
ticket that must stay open is never touched; found closed, it blocks and is not reopened.

## The companion's templates

`/spoolway-companion:setup` writes the three scripts from
`claude-plugin/templates/scripts/spoolway/extra-*.sh`, once; they are the consumer's from then on.
The same three serve a multi-repo and a mono-repo, and read two keys of `.spoolway/companion.env`,
which setup writes from the `extra_repos` and `worktree_root` answers of a multi-repo:

```text
EXTRA_REPOS="acme/shop-lib acme/shop-infra"
EXTRA_WORKTREE_ROOT=../worktrees
```

- **The extra repositories.** `EXTRA_REPOS` names them, `owner/name` or `name`, separated by blanks
  or commas. A `repos` entry names one by either spelling. Any other entry is this repository,
  under whatever name the task gives it; a second such entry blocks the step with an
  `ENVIRONMENT:` line, so a typo never skips a pull request.
- **Where things are.** Each extra repository's checkout is beside the main checkout under its own
  name, `../shop-lib`. Its worktree for a task is `<EXTRA_WORKTREE_ROOT>/<name>/<branch>`, a `/` in
  the branch written `-`. A relative root is read from the main checkout, not from the task's
  worktree, which spoolway cuts elsewhere; a leading `~` or `$HOME` is expanded. A missing key or
  checkout blocks with an `ENVIRONMENT:` line.
- **`extra-worktree`** cuts each worktree with `git worktree add` from the task's `base`, or from
  that repository's default branch when it has no such branch. A worktree already on the branch
  passes, as on a resume.
- **`extra-handover`** checks the task's title and body as `handover.sh` does, and refuses
  uncommitted changes before anything is pushed. For each extra repository whose branch changes
  something, it squashes to one commit titled with the task's `title:`, pushes with
  `--force-with-lease` and opens the pull request, naming the task's issue by its full URL and
  never with a closing keyword. Then it waits for the checks of all of them together, within one
  `CI_WAIT_SECONDS`: a red check blocks, and so does a pull request with no check at all once the
  wait is over. A task that changed only extra repositories gets one comment on its issue naming
  their pull requests, since no merge in this repository reaches it.
- **`extra-cleanup`** removes each worktree and its local branch. A worktree with uncommitted
  changes, files under `.scratch/`, the task's home or the collect folder inside it, or commits its
  origin lacks is left alone, and the step still passes.

A consumer whose layout differs (checkouts elsewhere, a worktree manager, CI that must be green in
a particular order) edits its copies: that is what they are for.

## A consumer with one repository

It still owns the three scripts, because the steps are in the pipeline. With `EXTRA_REPOS` unset,
the templates (and the companion's own `scripts/spoolway/extra-*.sh`) are the shape: each passes
at once, and blocks only when a task's `repos` names more than one repository, so a task meant for
another project is not silently built in this one.
