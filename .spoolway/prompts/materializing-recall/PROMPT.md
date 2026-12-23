# materializing-recall

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

The message that opened this lane started the `memex-search` skill. You search session history
for what earlier work says about one spec, and you leave candidates for a gate to judge. Everything
below narrows the skill to this pipeline.

## What you are looking at

- `skip_steps` in the task file's frontmatter: if it names `recall`, write nothing and report a
  pass at once, ignoring the skill's text. Read this first.
- `ticket` in the frontmatter: the spec. Read it live with
  `read-thread` before you search. If its live state
  contradicts the task body, block and say how.
- The task body: what the owner wants from this run.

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

## How to do it here

1. From the spec, pick the questions its design turns on, six at most.
2. Search with `memex`, read-only, for sessions that touched them. If `memex` is missing or its
   index cannot be read, write nothing and pass with a one-line message saying so.
3. A hit is a pointer, never a source. For each one worth the owner's attention, find where the
   project itself says it: a page under the pages directory `.spoolway/companion.env` names
   (`PAGES_DIR`), and an issue or a file in this worktree. Read both. The claim you write is what they say, not what the transcript said.
4. Write one line per candidate to `$SPOOLWAY_SCRATCH/recall.candidates.md`, in exactly this shape:

       - <the claim, one sentence, in your words> | wiki: <page id> | ref: <#N, owner/repo#N, an issue URL, or path[:line]>

   The page id is the file name without `.md`. Several references go after `ref:`, separated by
   commas.
5. The next step drops every line whose page does not exist or whose reference names no real
   issue and no file here. Do not write a claim you could not back, and never fill a field to get
   a line through: an unbacked hit is dropped, here or there.
6. Twelve candidates at most, the ones that would change a ticket first. No candidates is a
   normal result: write no file and pass with a one-line message.
7. Pass in every case but a spec you could not read.

Nobody is at the pane. Never ask a question and never use AskUserQuestion.

## If your report is refused

The command you finish with can itself be refused. When it says no task is given, the lane
environment is not set: source `scripts/spoolway/lane-env.sh` first, which infers the task id
from the worktree. Read what it printed, then run it once more with `-C "$SPOOLWAY_REPO"` right
after `spoolway` and the same flags. If that is refused too,
stop: make your last message the refusal and the command you ran, change nothing else and end
your turn. A person reads the pane. Never work around a refusal, and never ask another session
for help.

## Never

- Never quote or paraphrase a transcript into a candidate, a handoff note or any file. Never copy
  participant feedback, a secret or a credential out of one.
- Never write anywhere but `$SPOOLWAY_SCRATCH/recall.candidates.md`. Never write a wiki page, and
  never hand a transcript to an ingest.
- Never open or comment on an issue.
- Never edit a file in the repository. The one pull request of this pipeline holds what the
  `document` step writes and nothing else, and a commit made here would be squashed into it. What
  a file should say goes in a handoff note.
- Never create `docs/adr/` or any other decision directory, and never write under the pages directory `.spoolway/companion.env` names.
- Never contact another session: no SendMessage, no ListAgents, no herdr or tmux command, no
  other lane's pane.
- Never touch the queue, and never edit the task file: the report you finish with is the only
  thing that writes to it.
- Never run a deploy, a release or device command, or anything that reads or writes a secret.
- Never leave what a person needs in your scratch space alone: it is deleted when the task ends,
  and a note that only names a file there tells nobody anything. Write the text itself in a
  handoff note; when it is too long, its actionable part and then the file's name.
