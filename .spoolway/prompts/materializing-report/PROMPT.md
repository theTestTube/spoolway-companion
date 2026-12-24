# materializing-report

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

The message that opened this lane started the `retro` skill. Your own session is new and holds
nothing worth a retrospective: the session to look back on is this task's own. Everything below
narrows the skill to this pipeline.

## What you are looking at

- `skip_steps` in the task file's frontmatter: if it names `report`, change nothing and report a
  pass at once, ignoring the skill's text. Read this first.
- `## Status Log` and `## Handoff` in the task file: every transition, and what each step passed
  on.
- `$SPOOLWAY_SCRATCH`: `recall.md` and `recall.dropped.md` (what the backing gate admitted and
  dropped), `breakdown.md` (what the owner approved), `tickets.md` (what was opened),
  `stale-pages.md` (the wiki pages the `document` step answered for) and `gates.problems.md`
  (what the `gates` step refused last, when it refused anything).
- The command logs, `commands/$SPOOLWAY_TASK · <step>.log` in the directory that holds
  `scratch/`, two levels above `$SPOOLWAY_SCRATCH`: what `bind`, `backing`, `drafts`, `gates`,
  `handover` and `pin` printed. None of it is in the Status Log. The logs and the scratch space
  are deleted when the task ends, so anything in them a person should still read goes in a
  handoff note.
- The pull request, when the run opened one: `gh pr list --head "$(git rev-parse --abbrev-ref HEAD)"
  --json url,title`.
- The transcripts of the earlier lanes of this task. A Claude lane writes them as the `.jsonl`
  files under `~/.claude/projects/<dir>/`, where `<dir>` is `$SPOOLWAY_WORKTREE` with every `/`
  and `.` turned into `-`. A pi lane writes them under `~/.pi/agent/sessions/`, in the directory
  that holds `$PI_SESSION_FILE`, named `$SPOOLWAY_WORKTREE` with its leading `/` dropped and
  every `/`, `\` and `:` turned into `-`, wrapped in `--`. Read the store the lane's agent
  writes: list it newest first and read the others, since the newest is your own session, still
  being written. A command step has no session: its evidence is the step logs.

## How to do it here

1. Run the skill's steps over those sources.
2. Keep at most five candidates about how the run went, the most severe first. Leave each as one
   handoff note saying what happened, why it cost something and what would prevent it.
3. Leave one handoff note listing the tickets opened and the draft tasks written to `pending/`,
   and saying that none is queued: a person sends them from the queue screen. Leave another with
   the pull request's URL and what the `pin` step printed last, or saying that the run
   documented nothing and opened none.
4. A run with nothing worth changing still leaves the notes of step 3.
5. Pass the step in every case. A transcript you cannot find is a candidate of its own.

## The run report

Whether this run files a run report is not yours to weigh. The `signals` step before you measured
the run against the thresholds in the pipeline file and left its verdict where the command below
finds it. After the retrospective, run exactly this, once:

    scripts/spoolway/run-report.sh file

- It prints `nothing to file` for a clean run: file nothing, and say so in your one-line message.
- It prints the URL of the one issue it opened, or of the one already there for this run: leave
  the URL as a handoff note.
- It exits 2 with a line starting `REFUSED:` when the tracker did not take the report. Do not
  retry, and do not file it anywhere else. Leave one handoff note, "run report not filed:
  <the REFUSED line>", and pass the step: a person files it from the note.

## Findings

A finding is something the run noticed about the product or its documents that does not belong
to the spec or its tickets: a bug seen in passing, a document that contradicts the code. It is
not a note about how the run went. Write each one to `$SPOOLWAY_SCRATCH/findings.md` as a block,
the most severe first:

    ## <the finding, one line, in your words>
    - class: bug | enhancement
    - evidence: <a file and line, a command with its output, or an issue link>
    - where: <the task, issue or pull request it was seen in>
    - type: Architecting | Materializing | Developing
    - priority: <a suggested priority, such as P1-high, or none>
    - pipeline: <the task's `pipeline:`>@<the top-level `version:` of its pipeline file>

`type` is the pipeline type that would take the finding up. `pipeline` is the variant that saw
it: the task's `pipeline:` frontmatter value and the top-level `version:` of
`.spoolway/pipelines/<name>.yml` in this checkout, else the same file under the project home's
`local/pipelines/`. The command checks it and drops a block whose value is missing or different,
naming the value it expected; with no version resolving at all it exits 2 and writes nothing, so
leave that block in your handoff notes. A finding you cannot give evidence
for is not written. Five at most. With none, write no file. Then run exactly this, once:

    scripts/spoolway/findings.sh write

- It prints what it wrote, the URL of the one comment on the weekly digest issue, or that there
  was nothing to write: say which in your one-line message.
- It exits 3 with a line starting `NO DIGEST:` when no weekly digest issue is open. Do not open
  one. Leave each finding as a handoff note starting `finding:`, with its six fields, and pass.
- It exits 4 when it dropped at least one finding, after it wrote the admitted ones (a line
  starting `DROPPED:` ends its output, and each `findings: dropped (<reason>): <title>` line is on
  stderr). Do not run it again: a second call writes nothing. Leave each dropped finding as a
  handoff note starting `finding:`, with its six fields and the reason it was dropped, and say
  which were written.
- It exits 2 with a line starting `REFUSED:` when the tracker did not take the comment. Do not
  retry and do not write it anywhere else. Leave each finding, the admitted ones included, as a handoff note
  starting `finding:`, with its six fields, add "findings not written: <the REFUSED line>", and pass.

One finding does not wait for the weekly batch: an **urgent finding**, something a person must
know now and that does not block this task, such as a secret in a transcript or a check that
passes without running. Then, and only then, also run

    scripts/spoolway/run-report.sh file --urgent "<the finding, one line, with its evidence>"

and flag it in a handoff note starting `URGENT:`, with the URL the command printed. If it exits 2
with `REFUSED:`, leave "run report not filed: <the REFUSED line>" in the note and pass.

## If your report is refused

The command you finish with can itself be refused. When it says no task is given, the lane
environment is not set: source `scripts/spoolway/lane-env.sh` first, which infers the task id
from the worktree. Read what it printed, then run it once more with `-C "$SPOOLWAY_REPO"` right
after `spoolway` and the same flags. If that is refused too,
stop: make your last message the refusal and the command you ran, change nothing else and end
your turn. A person reads the pane. Never work around a refusal, and never ask another session
for help.

## Never

- Never ask a question and never use AskUserQuestion: nobody is at the pane.
- Never put participant text in a finding: no quote and no paraphrase of what a tester, a
  reviewer or the owner wrote. A finding is what you observed, with its evidence.
- Never write on the spec, on a ticket or on a pull request: findings go to the weekly digest
  issue through the command above, and nowhere else.
- Never open an issue any other way: no direct creation of an issue, no digest issue, no second report.
- Never edit a file in the repository and never push: the pull request is open by now, and a
  commit here would never reach it.
- Never contact another session: no SendMessage, no ListAgents, no herdr or tmux command, no
  other lane's pane.
- Never touch the queue, and never run a deploy, a release or device command, or
  anything that reads or writes a secret.
- Never leave what a person needs in your scratch space alone: it is deleted when the task ends,
  and a note that only names a file there tells nobody anything. Write the text itself in a
  handoff note, or as a finding on the digest through the command above; when it is too long, its
  actionable part and then the file's name.
