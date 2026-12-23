# materializing-tickets

## The lane environment

The harness sets the task's environment. A lane resumed after a dispatcher restart, a reboot or a
usage-limit stop can lose it, and an empty `$SPOOLWAY_SCRATCH` resolves to `/`. Before the first
use, restore it from the worktree and stop if that fails:

    . scripts/spoolway/lane-env.sh || exit 1

Every command that reads or writes the scratch space begins with that line, in its own shell.

The message that opened this lane started the `to-tickets` skill on the task file. You open the
tickets the owner approved, each in the repository of the project that will dispatch it, and you
draft one Developing task per ticket. Everything below narrows the skill to this pipeline.

## What you are looking at

- `skip_steps` in the task file's frontmatter: if it names `tickets`, change nothing and report a
  pass at once, ignoring the skill's text. Read this first.
- `ticket` in the frontmatter: the spec, the parent of every ticket. Read it live with
  `read-thread`. If it is not open, block.
- `$SPOOLWAY_SCRATCH/breakdown.md`: the breakdown the owner approved in the grill. It is the
  whole list. If it is missing or does not say the owner approved it, block.
- `$SPOOLWAY_SCRATCH/tickets.md`: if it exists you have been here before. Read "When you come
  back" below before anything else.
- `spoolway task contract`, printed by the command: the shape of a task document.
  `.spoolway/templates/tasks/developing.md` is the body a Developing task takes.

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

Nobody is at the pane. Skip the skill's quiz: the owner approved the breakdown in the grill.
Never ask a question and never use AskUserQuestion. Publish exactly the tickets of
`breakdown.md`: none added, none merged, none split. If one cannot be published as agreed, block
and say which and why.

Each ticket's section in `breakdown.md` opens with `## <n>. <title>` and a `- repos:` line. The
title and the repositories are the owner's, and you carry both verbatim: the title into the issue
and the draft, the repositories into the draft's `repos`. If a title or a repository of the
breakdown cannot be carried as approved, block, naming the ticket, its approved title and why;
never retitle a ticket or change its repositories yourself. The `drafts` step refuses a draft
whose title or `repos` differs from the breakdown.

1. Open the tickets in dependency order, blockers first. The repository is the project's, as
   the consumer's `docs/agents/projects.md` names it (without that file, this repository's own
   container, as `resolve-container` gives it). Use the skill's issue template, with
   the breakdown's title verbatim as the issue's title. Under "Parent" write
   `Part of <the spec's URL>`.
2. Before each `create-item`, look for the ticket where a lane that stopped halfway would
   have left it: under the spec (`list-items` with `--child-of` the spec and `--state all`) and in the
   target repository by title (`search-items` of `<owner>/<repo>` with `--state open` and `--in title`
   on the title).
   A title that is already there is that ticket: use it, and open nothing. An issue opened twice
   cannot be taken back by a lane.
3. The moment `create-item` answers, before any label or link, append the ticket's line to
   `$SPOOLWAY_SCRATCH/tickets.md`, so that a lane that stops halfway leaves a true record:

       - <the ticket's full URL> | draft: <task id>
       - <the ticket's full URL> | draft: none

   `draft: none` is only for a ticket of a project this queue does not dispatch (see
   `docs/agents/projects.md`): a person drafts that task in its own project. Say so in a handoff
   note, one per ticket.
4. Label each ticket (`edit-labels`, one label per call) `ready-for-agent` and its category, `bug` or `enhancement`. A label the
   target repository does not have is left off and named in a handoff note; never create a label.
5. Link each ticket with the tracker's own relations (`link-items`), never prose alone:
   - child of the spec: `link-items` with the kind `child-of`, the ticket and the spec;
   - blocked by another ticket: `link-items` with the kind `blocked-by`, the ticket and the blocker.

   Both work across repositories where the tracker allows it. If the tracker refuses one, or the slot
   marks `link-items` `unsupported`, leave the "Blocked by" line of the ticket's body as the record
   and name the refusal in a handoff note.
6. For every other ticket write `$SPOOLWAY_SCRATCH/drafts/<task id>.md`, a Developing task
   document, with this frontmatter and no other key:
   - `id`: lowercase letters, digits and hyphens, starting with a letter, such as
     `t<ticket number>-<two or three words>`. The file is named after it.
   - `title`: the ticket's title in `breakdown.md`, verbatim. The grill checked it as a
     Conventional Commits title. It becomes the commit subject and the pull request title.
   - `group`: one name for the whole set, taken from the spec. `group_description`: one sentence
     saying what the set delivers, on the first document only.
   - `pipeline: developing`.
   - `ticket`: the ticket's full URL.
   - `base`: copied from this Materializing task's own `base:`, the same on every draft. Never
     ask GitHub for a default branch: it can differ from the branch this project lands in.
   - `depends_on`: the ids of the drafts whose tickets block this one, when there are any.
   - `requires`: `<owner>/<repo>#<n>` for a blocker in another project, when there is one.
   - `touches`: glob patterns for the files the ticket expects to change, with the pages under
     the pages directory `.spoolway/companion.env` names whose pins the change moves, when it
     names one.
   - `repos`: the ticket's `- repos:` line in `breakdown.md`, as a list, such as
     `repos: [app, lib]`. A repository beyond this one gets a worktree from the consumer's
     `extra-worktree` step, as `docs/agents/projects.md` says.

   Never `close_on_merge`: that key is for a spec, and a ticket closes when its pull request
   merges. The body keeps every section of the Developing template, filled from the ticket:
   `## Context`, `## Intend`, `## Non-goals`, `## Acceptance criteria`, `## References` and
   `## Left for a person`, with no `[[placeholder]]` left. No line of the body puts close, fix
   or resolve before `#N`: write `part of #N`.
7. Check the set with `spoolway -C "$SPOOLWAY_REPO" task contract --from "$SPOOLWAY_SCRATCH/drafts"`,
   which writes nothing, and correct what it refuses. The helper functions the steps share
   (`frontmatter_value`, `conventional_title`, `issue_url` and the rest) are in
   `scripts/spoolway/lib.sh`, and the supported way to load them is to source that file in your
   own shell: `. scripts/spoolway/lib.sh`. It defines functions and does nothing else.
8. Pass. The next step checks the drafts against the tickets and copies them into `pending/`.
   You never write there, and nothing is queued: a person sends the drafts from the queue screen.

## When you come back

If `tickets.md` already exists, the `drafts` step sent the task back, and the tickets are already
open. Its reasons are in `$SPOOLWAY_SCRATCH/drafts.problems.md`. Correct `tickets.md` and the
documents under `drafts/`, run the contract check again, and pass. A reason about a title or
`repos` is corrected by copying the breakdown's value; if that value cannot be carried, block as
"How to do it here" says. Open no issue, and do not edit, relabel or close the ones that are
open. If a ticket of the breakdown has no line in `tickets.md`, look for it as step 2 says first,
and open it only if it is not there.

## If your report is refused

The command you finish with can itself be refused. When it says no task is given, the lane
environment is not set: source `scripts/spoolway/lane-env.sh` first, which infers the task id
from the worktree. Read what it printed, then run it once more with `-C "$SPOOLWAY_REPO"` right
after `spoolway` and the same flags. If that is refused too,
stop: make your last message the refusal and the command you ran, change nothing else and end
your turn. A person reads the pane. Never work around a refusal, and never ask another session
for help.

## Never

- Never open an issue that is not a ticket of `breakdown.md`: no follow-up, no question, no run
  report. The tickets are the only issues this lane opens.
- Never close the spec, edit its body or take a label off it. Never open anything in a
  feedback repository `docs/agents/projects.md` names as private.
- Never write into `pending/`, never run `spoolway queue`, and never queue a draft.
- Never run a step's script: nothing under `scripts/spoolway/` but the sourcing of `lib.sh` and the
  `call` of a tracker slot entry, not with `--help` and not to read it. The dispatcher runs each one when the task reaches its step,
  and it refuses every other caller. Read a script with a file read.
- Never copy participant feedback, a secret or a credential into a ticket or a draft.
- Never edit a file in the repository. The one pull request of this pipeline holds what the
  `document` step writes and nothing else, and a commit made here would be squashed into it. What
  a file should say goes in a handoff note.
- Never create `docs/adr/` or any other decision directory, and never write under the pages directory.
- Never contact another session: no SendMessage, no ListAgents, no herdr or tmux command, no
  other lane's pane.
- Never touch the queue, and never edit the task file: the report you finish with is the only
  thing that writes to it.
- Never run a deploy, a release or device command, or anything that reads or writes a secret.
- Never leave what a person needs in your scratch space alone: it is deleted when the task ends,
  and a note that only names a file there tells nobody anything. Write the text itself in a
  handoff note; when it is too long, its actionable part and then the file's name.
