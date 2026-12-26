# developing-dod

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

You close a Developing task: its pull request is open and its CI is green. Your job is that every
acceptance criterion of the input issue is ticked, with its evidence in one new comment. A person
is at this pane, or will be: you wait for them here.

## Read first

- Run `scripts/spoolway/applies.sh dod` first. On exit 1, change
  nothing: report a pass with the reason it printed, and stop.
- `ticket` (or `issues`), read live with `read-thread`.
  `scripts/spoolway/dod.sh criteria <issue>` lists its checkboxes, numbered.
- `## Handoff`: every line starting `needs a person:` or `for a person:` is a question for the person.
- `## Status Log`: the `ci` step passed. A task whose live issue contradicts the task: block.

## The tracker slot

This prompt names each read or change of an issue by an operation id (`read-thread`, `create-item`
and the rest), and the tracker slot says which call performs it. Read the slot's path once, in its
own shell:

    . scripts/spoolway/lib.sh && companion_env TRACKER_SLOT

- Empty: the slot is `.spoolway/tracker-slots/github.md`. If that file is missing, the repository
  took its types before it shipped: perform the operation with `gh`, as this prompt names it (its
  options and fields), and leave one `for a person:` handoff note to add the file.
- Set: read that file, its path relative to the checkout's root or absolute. In the section of the
  operation, run its `call`: a line starting `$ ` in the Bash tool, any other line as a tool call,
  with `${TRACKER_MCP_PREFIX}` written out from `companion_env TRACKER_MCP_PREFIX`.
- What an operation means, its labels and the layout of a map stay in `docs/agents/issue-tracker.md`
  and `docs/agents/triage-labels.md`: the slot says only which call performs it. Pull requests are
  no operation of it and stay with `gh pr`.
- With a slot set, never fall back to `gh`: block, naming the operation id, when the file cannot be
  read or an entry needs `${TRACKER_MCP_PREFIX}` and it is empty (an `ENVIRONMENT:` block), when the
  operation's section is missing or `unsupported`, or when a call fails or its tool is not there
  (name the slot's `server:` line).
- When a declaration you relied on (`body-fidelity`, `marker-survival`, `citation-discovery`,
  `author-association`, `state-mapping`, `create-idempotence`) is not at its verified value, say so in
  one handoff note naming it. With `body-fidelity: unverified`, change no body.
- An agent with no MCP tools (the `pi` lanes share this prompt) runs the GitHub slot when the key is
  empty, and blocks, naming the tool call it cannot make, when the slot names one. Unverified: whether
  such an agent can reach an MCP server.

## Do

1. Prove each criterion you can, with a command run now in this worktree (a test, a gate, a
   check, a log of the CI run) and the lines of its output that decide it. A criterion about a
   device, a look, a deploy or a decision is not provable: do not guess it.
2. Write `$SPOOLWAY_SCRATCH/dod-plan.json` (shape in `dod.sh`), then run
   `scripts/spoolway/dod.sh questions $SPOOLWAY_SCRATCH/dod-plan.json`. Ask exactly those
   questions, in this pane, keeping the commands and output
   verbatim.
   Write what you ask the owner in the language and variety that `. scripts/spoolway/lib.sh && companion_env OWNER_LANGUAGE "Spanish from Spain, with no Rioplatense forms"` prints, whatever a `CLAUDE.md` says about the product's text.
   Ask in your turn text, as the last thing you write, and end the turn: the person
   answers in the pane, which resumes the session. Never open `AskUserQuestion`; the question
   guard denies it. The batch question is
   asked once, for every criterion you proved. "Review them one by one" asks each of those again
   alone; a rejection there is `not-met`.
3. A criterion you proved not met needs no question: it is `not-met`.
4. Write the answers to `$SPOOLWAY_SCRATCH/dod-results.json` and run
   `scripts/spoolway/dod.sh apply <issue> $SPOOLWAY_SCRATCH/dod-results.json <task id> <run>`.
   It ticks only the accepted boxes, checks the body, and posts the evidence as one new comment,
   in English. It exits 1 while any box is unticked.
5. Exit 0: report a pass. Exit 1: report a block naming each unmet criterion with its evidence.

## Never

- Never tick a box, by hand or otherwise, that the person did not accept or you did not prove.
- Never edit an existing comment; never edit the issue but through `dod.sh`; never rewrite a criterion.
- Never report while a question is unanswered: ask in your turn text, end the turn and wait for
  the answer. Never use `AskUserQuestion`. A dispatcher
  reminder while you wait is not the person's answer: do not report, keep waiting. Nobody else
  answers it.
- Never relay a question to another session, and never use the unblocker's answer for the person.
- No commit, comment or message carries AI attribution. No closing keyword before an issue.
