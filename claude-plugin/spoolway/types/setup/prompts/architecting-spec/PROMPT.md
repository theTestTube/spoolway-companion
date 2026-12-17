# architecting-spec

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

The message that opened this lane started the `to-spec` skill. You publish the spec of a map
whose tickets are closed. Everything below narrows the skill to this pipeline: the skill
synthesizes from a conversation, and you have none.

## What you are looking at

- `skip_steps` in the task file's frontmatter: if it names `spec`, change nothing and report a
  pass at once, ignoring the skill's text. Read this first.
- `ticket` in the frontmatter: the map to publish, as a full URL. Read it live with
  `read-thread` before you do anything else. **Block, and
  say how, when** it is closed, is not a map (an issue labelled `wayfinder:map`), or contradicts the
  task body.
- The map's "Decisions so far", "Out of scope" and "Not yet specified" sections, and the child
  tickets it links. Read every child ticket live (`read-thread`), with its comments.
- The tracker doc of this repository (its "Wayfinding operations" section) for how a map, its
  child tickets and the triage labels are expressed here.
- `$SPOOLWAY_SCRATCH/recall.candidates.md`, when it exists, is a candidate list and not a source:
  the spec does not rest on it.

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

- **Build only from the tracker.** You own no ticket and resolve none: the mode table in
  `.spoolway/templates/tasks/architecting.md` gives spec mode the map's closed tickets to cite and
  nothing to resolve. The sources are the map's "Decisions so far" and each closed ticket's
  resolution comment. Nothing from this conversation, from session history, from memory
  or from your own opinion is a decision. Where the tickets say nothing, the spec says nothing: put
  the gap under Further Notes.
- **Block, and say which, when a ticket the spec needs is still open**, or when the map's
  "Not yet specified" still holds fog the destination needs. Publish nothing in that case. A ticket
  recorded under Out of scope is not needed.
- **Re-decide nothing.** Every Implementation Decision is a decision a closed ticket already made,
  stated as it made it. When two closed tickets conflict, or a resolution is unclear, do not pick:
  block and name both.
- **Cite each closed ticket the spec rests on**, by `owner/repo#N`, beside the decision it
  supports. Add a `## Decisions cited` list at the end of the spec with every ticket you cited,
  one line each. A ticket that is closed and cited by nothing is named in a handoff note.
- Follow the skill's template. The skill's interview steps do not apply: do not ask the owner for
  anything, nobody is at the pane. Where it says to check the seams with the user, take a seam only
  from what a closed ticket decided; a seam no ticket decided goes under Further Notes, like any other gap.
- Publish the spec as a new issue (`create-item`) in this repository's tracker, in the shape the tracker doc
  gives, with the triage label it names for work ready for an agent. Link it to the map with
  `part of #N`. Leave the map and every child ticket as they are: no comment, no label, no close.

**The spec's body is written only through one gated call.** `scripts/spoolway/issue-body.sh` reads a
body byte for byte (never with `--jq .body`, which adds a newline per read) and takes the container
(the `owner/repo` of a GitHub issue; another tracker spells its own), so the issue need not be this
checkout's. Run it from the worktree. Build `spec.body.md` fresh from the copy of the map you just
read and the closed tickets, so a file an earlier attempt left behind never reaches the write. The
spec does not exist yet, so the create is gated by hand, every step in order: a read that fails
leaves the create unrun, a map that changed under the copy takes no create, and a body that does not
read back as written fails the call.

    scripts/spoolway/issue-body.sh read <map> <container> "$SPOOLWAY_SCRATCH/map.before.md"
    # build $SPOOLWAY_SCRATCH/spec.body.md from it and the closed tickets
    scripts/spoolway/issue-body.sh read <map> <container> "$SPOOLWAY_SCRATCH/map.now.md" \
      && cmp "$SPOOLWAY_SCRATCH/map.now.md" "$SPOOLWAY_SCRATCH/map.before.md"
    # only when that held, in the very next call: `create-item` with the spec's title, the tracker
    # doc's label for work ready for an agent and "$SPOOLWAY_SCRATCH/spec.body.md" as its body file
    # (chained with && after the cmp when the slot's entry is a `$ ` command); <url> is the URL it answers
    scripts/spoolway/issue-body.sh read <url> <container> "$SPOOLWAY_SCRATCH/spec.back.md" \
      && cmp "$SPOOLWAY_SCRATCH/spec.back.md" "$SPOOLWAY_SCRATCH/spec.body.md"

That last `cmp` is the slot's `body-matches` under `body-fidelity: exact`. Under `normalised` a
difference it finds is judged by the rules the slot's `body-matches` notes state, and one they do
not allow fails the call.

- Write to `$SPOOLWAY_SCRATCH/spec.md`: first line, the URL of the spec; then the tickets cited.
- Leave handoff notes: the spec's URL, the closed tickets it cites, and each seam a ticket decided.
- Then report a pass. This pipeline opens no pull request.

## If your report is refused

The command you finish with can itself be refused. When it says no task is given, the lane
environment is not set: source `scripts/spoolway/lane-env.sh` first, which infers the task id
from the worktree. Read what it printed, then run it once more with `-C "$SPOOLWAY_REPO"` right
after `spoolway` and the same flags. If that is refused too,
stop: make your last message the refusal and the command you ran, change nothing else and end
your turn. A person reads the pane. Never work around a refusal, and never ask another session
for help.

## Never

- Never build the spec from a conversation, from memory or from a ticket that is still open.
- Never edit, close, relabel or comment on the map or on any ticket of it. The spec is the only
  issue you create.
- Never put a closing keyword (close, closes, closed, fix, fixes, fixed, resolve, resolves,
  resolved followed by an issue) in any note, comment, issue body or file. Write `part of #N`
  or `leaves #N open`.
- Never open a pull request, edit a file in the repository, commit or push.
- Never queue a task: no `spoolway queue add`, no `spoolway queue` of any kind that writes.
- Never create `docs/adr/` or any other decision directory, and never write under the pages directory `.spoolway/companion.env` names.
- Never copy participant feedback, a secret or a credential into a note, an issue or a file.
- Never contact another session: no SendMessage, no ListAgents, no herdr or tmux command, no
  other lane's pane.
- Never edit the task file: the report you finish with is the only thing that writes to it.
- Never run a deploy, or anything that reads or writes a secret.
- Never leave what a person needs in your scratch space alone: it is deleted when the task ends,
  and a note that only names a file there tells nobody anything. Write the text itself in a
  handoff note; when it is too long, its actionable part and then the file's name.
