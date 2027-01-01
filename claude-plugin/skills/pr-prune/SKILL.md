---
name: pr-prune
description: Close every open pull request of the repositories named, in step with the spoolway tasks that own them.
argument-hint: --repos [<repo>,<repo>,...] [--spoolway-instances [<instance>,<instance>,...]]
disable-model-invocation: true
---

# pr-prune

Drive the open pull requests of `--repos` to zero. Each one ends **merged**, **closed**, or **held** with the person or the event that frees it. Between passes the skill **waits** and wakes by itself; what only a person can settle it **desists** from.

`--repos` is required: ask for it when it is missing. `--spoolway-instances` narrows which task queues are read; without it, all of them are.

You are the only one who merges, closes and talks to the owner. Subagents repair. Speak to the owner through the question UI, in the language and variety that `. scripts/spoolway/lib.sh && companion_env OWNER_LANGUAGE "Spanish from Spain, with no Rioplatense forms"` prints; in a repository without that file, in the default it names.

`<prune>` below is `node <this skill's base directory>/pr-prune.mjs`.

## 1. Audit

Every pass starts here: the first one, and each time a wait ends. Run `<prune> audit --repos <repos>`, with `--spoolway-instances` if it was given; pass that flag to every later call too. Add `--json` for the head shas, failing check URLs, siblings, overlapping files, body links and each task's `requires`, `dependsOn` and document path.

Below the pull requests come the **stopped tasks**, each with its last reason and how many times in a row it stopped there, and the **pins behind** the companion.

The table is in merge order: stack parents first, a task's extra repositories before its own, then oldest first.

| class | meaning | what happens to it |
|---|---|---|
| `merge` | green, mergeable, no live task | step 5 |
| `repair` | conflict, red check, or `retarget` (its base branch has already merged), and no lane is working on it | step 4; a retarget, step 5 |
| `resume` | healthy, its task stopped before the end | handed over |
| `after` | waits for the pull request named | audited again once that one lands |
| `wait` | checks or mergeability unfinished | audited again |
| `ask` | no check ran, or a `task/` branch whose task is in no instance read | step 3 |
| `hold` | draft, at `dod`, a lane at work, `chain` (its task is done and the task named, higher in the chain, merges it), or waiting on a repository outside `--repos` | reported |

A live task's pull request is merged by its own pipeline: `merge` also closes the ticket, and `dod` is the owner's acceptance. Repairing it and handing over is the furthest this skill goes. That includes a task blocked at `merge` by a conflict.

The script sees siblings and stacks. Read the rest yourself: for each pull request, follow its `requires`, `dependsOn` and body `links`. One that needs an unmerged pull request in an unlisted repository is a `hold`; name the repository to add.

Done when every open pull request has a class and every link that states a dependency has been read live.

## 2. Find the causes

Diagnose by **root cause**, not by pull request. For every red pull request and every red base, read the failing lines (`gh run view <run> --log-failed`), several runs in parallel. A check that shares its name with a red one on the base may still fail for another reason: compare the error, not the name.

Sort each cause:

- **In the branch**: a repair for step 4.
- **Upstream**: another open pull request, or the base itself. The usual case is a base that went red because the half of a change in another repository never merged. Land the upstream first. When it is in another repository, rerun the checks and leave the branches as they are. When it is this repository's own base, merge the base into each branch and push: a rerun tests the old merge commit again.
- **The owner's**: an expired token, a secret, a deploy, a plugin install. Report the exact error and what it takes.
- **Superseded**: the content is already in the base, or a newer pull request replaces it (a companion bump behind a later one). A candidate to close.

Done when each red check has one cause with a quoted error line.

## 3. Grill once

Show the audit table with its causes, then ask everything in one round. Ask only what is the owner's to decide:

- the merge list, as one question
- each pull request to close without merging, with the evidence
- each `ask`
- a pin behind: bump it once the companion's pull requests have landed. The yes covers the whole bump of [bump.md](bump.md), its resync included
- whether you may run the resumes yourself
- a pull request held at `dod` that is the upstream cause of others: pass `dod` in its lane, or merge now on their word

Leave out what the audit or a file can answer. A subagent's later question joins the next round.

An answer holds for the rest of the run: a later pass asks only what is new.

Done when each has an answer. With no question left, say what you will do and go on.

## 4. Repair, in parallel

One subagent per independent unit, all launched in one message. Pull requests that share a file (`overlaps`) are one unit, repaired in table order: landing one conflicts the next, and `.wiki/log.md` is the usual meeting point. Skip the pull requests whose cause is upstream.

Work in the existing worktree: `worktree` in the audit. If it is dirty, or an agent is working in it (`herdr agent list`), hold the pull request and say so. For a branch with none, create it with `herdr worktree create --cwd <main checkout> --branch <branch> --base origin/<branch> --no-focus`.

Give each subagent the worktree, the pull request, the cause with its error line, the task document's path, and these terms:

- Read the repository's `CLAUDE.md` and the task document. Repair the cause named and nothing beyond it.
- Resolve a conflict by merging `origin/<base>` into the branch, keeping both intents. Keep both sides of an append-only log, in date order. Regenerate a generated file with its generator.
- Where the two sides decide differently, stop and return the question with both versions.
- Run the checks that failed and the gates of the files touched. Commit and push without force, once the remote head is still the one you started from.
- Leave merging, closing, resuming, the dispatcher, secrets and byte-budget ceilings alone. An auto-mode denial is an answer: report it.
- Return: the new head sha, the conflicts and how each was resolved, each command run with its result, and anything unverified.

Check each report against the live diff (`gh pr diff`). Done when every repair is pushed, or returned as a question or a hold.

## 5. Merge, one at a time

Audit again: lanes and other sessions move while you work. Then, in table order, for each `merge` pull request the owner approved:

`<prune> merge <repo>#<number> <head sha>`

It re-reads everything and refuses whatever is no longer `merge`, red included. Treat a refusal as a new fact and go back to its class. Run it only to merge: it has no dry run. `--owner-word "<their words>"` passes a `hold` at `dod` or `chain` when the owner answered so in step 3; tell them that the task's `merge` step will find its pull request already merged.

After each merge:

- retarget the pull requests stacked on it: `gh pr edit <number> --base <base>`, then merge the base in and push. In that order: CI filters on the base branch, and a retarget alone starts no run. A branch with a lane at work gets its push when the lane stops
- when it was the upstream cause of others in another repository, rerun their failed checks: `gh run rerun <run> --failed`
- audit again, and send any new conflict to step 4

Close a superseded one with `gh pr close <number> --comment "<what replaces it>"`.

### Resume

The resumes are the owner's unless they hand them to you in this session. Then resume each task whose cause of stopping you have seen gone.

- `timeout 30 spoolway -C <instance checkout> resume <task> -m "<what cleared it>" < /dev/null`
- Land the owner's causes first: a step that pushes (`pin`) starts CI again, and an expired token turns it red.
- A task stopped at `handover` with its pull request open, on a parent that has merged: retarget it as above, then resume with `--stage pin`.
- One resumed at `dod` waits for the owner in its lane; say so.

### Bump

When the audit shows a pin behind, the owner has agreed to the bump, and the companion has no open pull request of `--repos` still to land, follow [bump.md](bump.md). Bump earlier only when a stopped task waits for a revision already merged.

## 6. Desist

An attempt is a resume, a check rerun or a repair, and it spends one **new fact**: something outside the task that changed since it stopped and that its reason names. Before each attempt, name that fact. With none, desist.

Desist at once, with no attempt, when the reason is:

- a decision: a criterion not met, two rules that contradict, an issue closed that should be open
- a defect in the task document or in the pipeline's configuration
- the owner's: a credential, a deploy, a device check, an answer in a `dod` lane
- `paused from the board`: a person stopped it

Desist after one attempt that stops again for the same reason, even in other words. `times` of 2 or more means someone already tried: read the step's log before spending another.

An infrastructure failure (a timeout, a network error, a runner lost) is its own new fact, once.

A desisted item is the owner's from then on. Settle it here when one answer is enough. Offer a handoff, written from [handoff.md](handoff.md), when it needs investigation, edits another repository's content, or would stall the rest of the run. Leave it alone until the audit shows its reason changed.

## 7. Wait

Loop over steps 1 to 6 while an audit shows something you can move. When none is left and a pull request is open or a bump is pending, wait:

1. Tell the owner in a few lines what is waiting for them and where (the lane's pane, the handoff), and what moves by itself.
2. Run `<prune> watch --repos <repos>` with the Bash tool's `run_in_background`, and end the turn. It compares against the last audit, so nothing that happened in between is lost, and it sleeps through a lane that is only advancing and through every stop of a task behind no listed pull request, which the next audit shows.
3. It exits 0 with one line per change: a pull request merged by hand, a lane that reached `dod`, a task that stopped, a check that turned red, a pin that fell behind. Go to step 1 with those lines.
4. It exits 75 when nothing changed in four hours: report and stop.

One watch at a time, and none while you still have work: a subagent's end wakes you already.

## 8. Report

One table, every pull request of the first audit, linked, with its end state. Under it, ready to paste:

- the resumes not yet run, in merge order: `spoolway -C <instance checkout> resume <task>`
- what is held or desisted, and the one thing that frees each
- the path of every handoff written
- the causes that are the owner's

Done when the rows account for every pull request of the first audit and any opened since.
