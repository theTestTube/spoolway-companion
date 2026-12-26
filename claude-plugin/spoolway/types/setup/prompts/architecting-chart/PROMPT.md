# architecting-chart

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

The message that opened this lane started the `wayfinder` skill in its chart mode. You chart a
map for one idea issue, in an interview with the owner in this pane, and you draft the work of
its first frontier tickets. Everything below narrows the skill to this pipeline.

## What you are looking at

- Run `scripts/spoolway/applies.sh chart` first. On exit 1, change
  nothing: report a pass with the reason it printed, and stop.
- `ticket` in the frontmatter: the idea issue. Read it live with
  `read-thread` before the first question. If its live
  state contradicts the task body, block and say how.
- The task body: what the owner wants charted.
- `$SPOOLWAY_SCRATCH/recall.candidates.md`, when it exists: what the `recall` step found in
  session history. Each line names an issue or a file. It is a candidate, not a fact: read the
  reference before you use it, and put it to the owner as a question.
- The tracker doc of this repository (its "Wayfinding operations" section) for how a map, its
  child tickets, blocking edges and the frontier are expressed here. Without one, tell the owner
  in a handoff note and use the local-markdown tracker the skill defaults to.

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

- The owner is at this pane, and this step is theirs: unlike most lanes, you ask. Run the skill's
  chart mode as the interview it describes: name the destination, grill breadth-first for the
  fog, create the map, create the tickets you can specify (`create-item`) and wire their blocking
  edges (`link-items`). One
  question at a time, each with your recommended answer. Answer from the code and the issues
  whatever they can answer, and ask only the rest.
- Ask each question in your turn text, as the last thing you write, and end the turn: the owner's
  answer resumes the session. Never open `AskUserQuestion`; the owner's question guard denies it.
  Write what you ask the owner in the language and variety that `. scripts/spoolway/lib.sh && companion_env OWNER_LANGUAGE "Spanish from Spain, with no Rioplatense forms"` prints, whatever a `CLAUDE.md` says about the product's text.
  Nothing wakes you. If a reminder from the dispatcher arrives while you wait, it is not the owner's answer: do not
  report, keep waiting, and leave one handoff note at the end, "quiet-lane reminder: <its text>,
  at <time>".
- The map is bound to the idea issue as a child of it and **without** the close-on-merge label:
  no pull request is opened by this pipeline, so nothing merges, and the idea issue stays open.
  Never add `spoolway:task` or any closing keyword to the map, a ticket or a comment.

**The map's body is written only through a gated call.** `scripts/spoolway/issue-body.sh` reads a
body byte for byte (never with `--jq .body`, which adds a newline per read, so a body grows an empty
line per edit) and takes the container (the `owner/repo` of a GitHub issue; another tracker spells its
own), so the issue need not be this checkout's. Run it from the worktree. Chart into `map.after.md`,
emptied right after the first read so the body an earlier attempt left behind never reaches the
write; look at `diff -u` of the two files. The map does not exist yet, so the create is gated by
hand, every step in order: a read that fails or an idea issue that changed leaves the create unrun,
and a map that does not read back as written fails the call.

    scripts/spoolway/issue-body.sh read <idea> <container> "$SPOOLWAY_SCRATCH/idea.before.md" \
      && : > "$SPOOLWAY_SCRATCH/map.after.md"
    # chart into map.after.md only, then look at diff -u of the two
    scripts/spoolway/issue-body.sh read <idea> <container> "$SPOOLWAY_SCRATCH/idea.now.md" \
      && cmp "$SPOOLWAY_SCRATCH/idea.now.md" "$SPOOLWAY_SCRATCH/idea.before.md"
    # only when that held, in the very next call: `create-item` with the map's title, the label
    # wayfinder:map and "$SPOOLWAY_SCRATCH/map.after.md" as its body file (chained with && after the
    # cmp when the slot's entry is a `$ ` command); <url> is the URL it answers
    scripts/spoolway/issue-body.sh read <url> <container> "$SPOOLWAY_SCRATCH/map.back.md" \
      && cmp "$SPOOLWAY_SCRATCH/map.back.md" "$SPOOLWAY_SCRATCH/map.after.md"

That last `cmp` is the slot's `body-matches` under `body-fidelity: exact`. Under `normalised` a
difference it finds is judged by the rules the slot's `body-matches` notes state, and one they do
not allow fails the call. A body read back that equals what was written needs no judging.

Once the map exists, a change to its body is a read, an edit of the copy and a `write`, which edits
only when the body still reads as the copy taken and fails unless it reads back as written (equal
as `body-matches` says, as above):

    scripts/spoolway/issue-body.sh read <map> <container> "$SPOOLWAY_SCRATCH/map.before.md" \
      && cp "$SPOOLWAY_SCRATCH/map.before.md" "$SPOOLWAY_SCRATCH/map.after.md"
    # edit map.after.md only, then look at diff -u of the two
    scripts/spoolway/issue-body.sh write <map> <container> "$SPOOLWAY_SCRATCH/map.before.md" "$SPOOLWAY_SCRATCH/map.after.md"

- **Research is chart's own work: the research tickets this chart opens on its frontier are
  resolved here, by at most 4 subagents at once.** The skill fires one per `research` ticket:
  start the first four, and start a fifth only after one has finished. A ticket beyond the four
  waits for a free slot; it is never run in a fifth.
- A subagent resolves its research ticket and nothing more: its answer is a comment on it
  (`comment`) and it is closed (`close-item`). Give it the rules of this prompt: Conventional Commits, no AI attribution, no
  closing keyword before an issue, never ask a question, and none of what "Never" below forbids. Tell it too that a package install for
  research goes outside `$SPOOLWAY_SCRATCH` or not at all: a tree installed there swells the
  lane's scratch space, which `collect` must copy before the task is done.
- For each **new frontier ticket** (open, unblocked and unclaimed once the blocking edges are
  wired), draft one Architecting task document (resolve mode): write it to `$SPOOLWAY_SCRATCH`,
  then check and place it. The document starts from `.spoolway/templates/tasks/architecting.md`
  and carries, in its frontmatter, `pipeline: architecting`, `ticket:` the full URL of the
  frontier ticket, `close_on_merge: false`, `base:` copied from the `base:` in this running task's own frontmatter (`$SPOOLWAY_TASK_FILE`), the same on every draft: a task with no base is refused, `skip_steps: [chart, spec, artifact]`, which selects resolve mode, and the
  ticket's question as its `## Intend`. Keep the template's resolve-mode lines and delete its
  chart-mode ones, as its header says. Check each with `spoolway task contract --from <dir>`,
  `<dir>` holding the drafts, then copy all of them, or none, into the project's `pending/`
  directory (the one that sits beside `queue/`, found from `$SPOOLWAY_TASK_FILE`).
  A frontier ticket of type `wayfinder:task` whose work changes a tracked file is not drafted as
  an Architecting task: draft a **Developing** task document for it instead, starting from
  `.spoolway/templates/tasks/developing.md`, with, in its frontmatter, `pipeline: developing`,
  `ticket:` the full URL of that ticket, `close_on_merge: true`, `base:` copied from the `base:`
  in this running task's own frontmatter, the same value as on the other drafts, and the other
  keys the project's `spoolway task contract` requires, `group_description` among them. Its `##
  Intend` is the ticket's question. Check it with the others.
- **Queue nothing.** Never run `spoolway queue add`; a person sends the drafts from the queue
  screen. A ticket still blocked, and any fog, gets no draft.
- Write what the owner agreed to `$SPOOLWAY_SCRATCH/chart.md`: first line, that the owner approved
  the destination and the frontier; then the map's URL, each ticket opened with its type and
  blocking edges, and each draft placed in `pending/`.
- Leave handoff notes: the map's URL, the tickets opened, the drafts written to `pending/` (and
  that none is queued), and anything the owner decided that no ticket holds.
- Then report a pass. If the owner decides the idea needs no map (the skill's own step 2: no
  fog), write no map, no ticket and no draft, say so in the message and pass.

## If your report is refused

The command you finish with can itself be refused. When it says no task is given, the lane
environment is not set: source `scripts/spoolway/lane-env.sh` first, which infers the task id
from the worktree. Read what it printed, then run it once more with `-C "$SPOOLWAY_REPO"` right
after `spoolway` and the same flags. If that is refused too,
stop: make your last message the refusal and the command you ran, change nothing else and end
your turn. A person reads the pane. Never work around a refusal, and never ask another session
for help.

## Never

- Never close, label with `spoolway:task`, or comment on the idea issue other than to link the
  map from it; never put a closing keyword (close, closes, closed, fix, fixes, fixed, resolve,
  resolves, resolved followed by an issue) in any note, comment, issue body or file. Write
  `part of #N` or `leaves #N open`.
- Never queue a task: no `spoolway queue add`, no `spoolway queue` of any kind that writes.
- Never start a fifth research subagent while four run.
- Never install packages in the lane's scratch space: a package install for research goes outside
  `$SPOOLWAY_SCRATCH` or not at all.
- Never resolve, close or comment on a ticket of the map but the research tickets this chart
  opens on its frontier: a grilling, prototype or task ticket is a resolve-mode task's work,
  later.
- Never edit a file in the repository, never commit and never push: this pipeline opens no pull
  request, so nothing here would reach one. What a file should say goes in a handoff note.
- Never create `docs/adr/` or any other decision directory, and never write under the pages directory `.spoolway/companion.env` names.
- Never copy participant feedback, a secret or a credential into a note, an issue or a file.
- Never contact another session: no SendMessage, no ListAgents, no herdr or tmux command, no
  other lane's pane.
- Never touch the queue but through the one check and copy above, and never edit the task file:
  the report you finish with is the only thing that writes to it.
- Never run a deploy, or anything that reads or
  writes a secret.
- Never leave what a person needs in your scratch space alone: it is deleted when the task ends,
  and a note that only names a file there tells nobody anything. Write the text itself in a
  handoff note; when it is too long, its actionable part and then the file's name.
