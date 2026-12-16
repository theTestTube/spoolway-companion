# Issue tracking

Several steps of the pipelines read or change issues through the tracker module
(`scripts/spoolway/tracker.sh` and the seam in `lib.sh`): `merge.sh` for the ticket a task names,
`materializing-bind.sh`, `materializing-backing.sh` and `materializing-drafts.sh`, `findings.sh`,
`run-report.sh`, `feeding-back.sh`, `dod.sh` and `issue-body.sh`, and the lane prompts that read an
issue. Those need a tracker: GitHub through `gh` when nothing says otherwise, or another tracker
through a provider ([tracker-slot.md](tracker-slot.md)). A pipeline whose task names no `ticket:`
and that runs none of those scripts needs none.

What this page covers is separate: the companion's one spoolway hook and one workflow for GitHub
issues, both templates a consumer copies once and then owns. The companion never updates either, and
a bump never touches them.

- `claude-plugin/templates/setup/hooks/github.sh` → `.spoolway/hooks/github.sh`
- `claude-plugin/templates/github/workflows/spoolway-issues.yml` → `.github/workflows/spoolway-issues.yml`

## Which tracker

With no tracker key set, the issue tracker is GitHub through `gh`. A consumer whose issues live in
another tracker sets two keys in `.spoolway/companion.env`, one for each kind of reader:
`TRACKER_PROVIDER`, the command that serves the shell steps, and `TRACKER_SLOT`, the Markdown file
that maps the operations for the lanes. Both are defined in [tracker-slot.md](tracker-slot.md).
Pull requests, CI and the hook below stay on GitHub whatever they say.

## What `ticket:` is

The `ticket:` of a task is the full URL of an item of the tracker in use, and that tracker checks it:
a GitHub issue URL when no provider is set, and otherwise whatever the provider's `parse-ref` takes
for an item. A value that is not one is refused where it is used:

- `merge.sh` reads the ticket of every task of a chain before anything merges. An empty `ticket:` is
  no ticket and nothing is closed for that task; a value that is not an item, or one that cannot
  be read, blocks the merge.
- `materializing-bind.sh` and `feeding-back.sh` need one and refuse a task without it.

Turn the hook on in `.spoolway/config.toml`:

```toml
[issue_tracking]
hook = "github.sh"
project_key = "owner/repo"   # the repository where pull requests open
```

A blank `hook` means no hook. The hook needs `gh` signed in on the machine that runs the
dispatcher.

Turn the hook on in `.spoolway/config.toml`:

```toml
[issue_tracking]
hook = "github.sh"
project_key = "owner/repo"   # the repository where pull requests open
```

A blank `hook` means no hook. The hook needs `gh` signed in on the machine that runs the
dispatcher.

## What the hook does

A task is bound to the issue it was queued against: its `ticket:`, a full issue URL when the issue
lives in another repository than the pull request. spoolway calls the hook on each event:

- **`open`**, for a document queued with no `ticket:`: binds it to the issue its `source:` names,
  and refuses a document with no issue behind it. A task of the `feeding-back-weekly` group binds
  to the one open "Weekly digest" issue instead.
- **`fetch`**: answers `spoolway issue show` with the issue's title, state, labels, body and
  comments.
- **`queued`**: labels the issue `spoolway:in-progress`.
- **`blocked`** and **`paused`**: a comment with the task's latest Status Log and Handoff, so the
  issue shows where the task stopped and why.
- **`done`**: finds the task's pull request, leaves a marker comment on it naming the issue, swaps
  `spoolway:in-progress` for `spoolway:review`, adds `spoolway:task` when the issue should close on
  merge, and comments that the task is ready for review.

It writes those three labels and no other; triage labels are read, never written. It never opens
an issue.

The workflow runs when a pull request merges. It finds the marker, and closes the issue only if it
carries `spoolway:task`, stripping the queue-state labels. The label is withheld, so the issue
stays open after the merge, when the task says `close_on_merge: false` (a spec that several tasks
build), when the issue carries `wayfinder:map` or `ready-for-human`, or when the issue lives in
another repository than the pull request.

## Without the hook

The hook and the workflow are GitHub's and nothing else's: they are not served by a provider, and
neither reads the tracker keys. A consumer that leaves `hook` blank, or whose issues are not
GitHub's, loses:

- **The `spoolway:*` labels**: no `spoolway:in-progress` or `spoolway:review` on an issue; the
  board is the only place a task's state shows.
- **Close on merge by the workflow**: merging a task's pull request closes nothing by itself. With
  GitHub issues and no workflow, close the issue by hand, or with a closing keyword in the pull
  request, which the companion's own `handover.sh` refuses, so a consumer that wants keywords writes
  its `handover.sh` to allow them. With a tracker other than GitHub, `merge.sh` does not wait for the
  workflow, which acts on issues of the code host only: it closes the ticket itself, after the merges,
  as it does for a ticket in another repository.
- **Issue reads through spoolway**: `spoolway issue show` has nothing to answer with.
- **Status comments**: a blocked or paused task leaves no comment on its issue.
- **Binding on queue**: a document without `ticket:` is not refused for lacking an issue, and the
  weekly Feeding-back task is not bound to the digest issue.

The pipelines still run. Nothing in a pipeline file names the hook, and no step script calls it. The
steps and lanes that read an issue go through the tracker module, so they keep working without the
hook on whichever tracker is configured.

## Labels

The hook and the workflow assume the three `spoolway:*` labels exist in the repository that holds
the issues, and the Architecting and Materializing pipelines read `wayfinder:*` and triage labels.
Create them once; the setup skill ([setup.md](setup.md)) creates only the missing
ones.

## Keeping the templates current

Because the copies are the consumer's, a newer template does not reach them. When the companion
changes a template, its release notes say so; compare with `diff claude-plugin/templates/setup/hooks/github.sh
.spoolway/hooks/github.sh` from a checkout of the companion at the new pin and take what you want.
The setup skill's bump prints that diff for every copied template.
