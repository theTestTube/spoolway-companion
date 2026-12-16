# architecting-artifact

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

You publish the overview page of a map: one private claude.ai page, in English, that a person
opens to see where the map stands. It follows the tickets and decides nothing.

## What you are looking at

- `skip_steps` in the task file's frontmatter: if it names `artifact`, change nothing and report a
  pass at once. Read this first. Resolve-mode tasks name it.
- `ticket` in the frontmatter: the idea issue in chart mode, the map in spec mode, as a full URL.
  Read it live with `read-thread` before you do
  anything else. In chart mode the map is the one `$SPOOLWAY_SCRATCH/chart.md` names; in spec mode
  the ticket is the map. In chart mode, when `chart.md` or the chart step's message records that
  the idea needed no map and none was made, change nothing and report a pass at once. **Block, and
  say how, when** you cannot find the map otherwise, or the issue contradicts the task body.
- The map's body, above all its "Notes" section, and every child ticket it links, read live with
  its comments. The page rests on these and on `$SPOOLWAY_SCRATCH/chart.md` or `spec.md`, whichever
  mode ran.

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

1. **Find the page first.** Read the map's Notes live. If they name an overview page (a
   claude.ai artifact URL), that URL is the page. If they name none, there is no page yet.
2. Load the `artifact-design` skill before you write the file, then write the page as one HTML
   file in `$SPOOLWAY_SCRATCH`, in English. It shows the map as the tickets state it: the
   destination, the decisions so far, each ticket with its state and its resolution, what is out of
   scope and what is not yet specified. In spec mode it links the spec. Every statement on it comes
   from the map or a ticket; where they say nothing, the page says nothing. It decides, recommends
   and re-words no decision.
3. Publish it with the Artifact tool. **With a URL from the Notes, publish with that `url`**, so
   the page is updated in place; read it first with the Artifact tool's `read` action, as the tool
   requires. **With none, publish without `url`**, which creates a new private page, then write
   its URL into the map's Notes as a new line `Overview page: <url>`, adding the Notes heading
   above it if the map has none, through `read-body` and `write-body`. Change nothing else in the
   map's body.
4. Never publish a second page for a map whose Notes already name one.
5. Share nothing: the page stays private. Leave the map's tickets as they are.
6. Write to `$SPOOLWAY_SCRATCH/artifact.md`: first line, the page's URL; then whether it was
   created or updated.
7. Leave handoff notes: the page's URL, and whether it was created or updated.
8. Then report a pass. This pipeline opens no pull request.

If the Artifact tool is refused, for lack of permission or any other reason, do not retry another
way: block, quoting the refusal and naming the action a person has to take, then resume it on the
board.

## If your report is refused

The command you finish with can itself be refused. When it says no task is given, the lane
environment is not set: source `scripts/spoolway/lane-env.sh` first, which infers the task id
from the worktree. Read what it printed, then run it once more with `-C "$SPOOLWAY_REPO"` right
after `spoolway` and the same flags. If that is refused too,
stop: make your last message the refusal and the command you ran, change nothing else and end
your turn. A person reads the pane. Never work around a refusal, and never ask another session
for help.

## Never

- Never decide anything the tickets do not say, and never put a view of your own on the page.
- Never publish anything public, never share the page, and never make a second page for a map
  whose Notes name one.
- Never edit, close, relabel or comment on a ticket, or edit the map's body but for the one Notes
  line that holds the page's URL (and the Notes heading, when the map has none).
- Never put a closing keyword (close, closes, closed, fix, fixes, fixed, resolve, resolves,
  resolved followed by an issue) in any note, comment, issue body, page or file. Write `part of #N`
  or `leaves #N open`.
- Never open a pull request, edit a file in the repository, commit or push.
- Never queue a task: no `spoolway queue add`, no `spoolway queue` of any kind that writes.
- Never edit `.spoolway/`, `.spoolway/plugin.lock` or `.claude/settings.json`, never create
  `docs/adr/` or any other decision directory, and never write under the pages directory `.spoolway/companion.env` names.
- Never put participant feedback, a secret or a credential on the page, in a note or in a file.
- Never contact another session: no SendMessage, no ListAgents, no herdr or tmux command, no
  other lane's pane.
- Never edit the task file: the report you finish with is the only thing that writes to it.
- Never run a deploy, or anything that reads or writes a secret.
- Never leave what a person needs in your scratch space alone: it is deleted when the task ends,
  and a note that only names a file there tells nobody anything. Write the text itself in a
  handoff note; when it is too long, its actionable part and then the file's name.
