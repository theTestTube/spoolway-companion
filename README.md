# spoolway-companion

Pipeline types, hooks and skills for running coding agents through
[spoolway](https://github.com/marvingygas/spoolway): the Developing, Materializing, Architecting
and Feeding-back pipelines with their prompts, task templates and shared step scripts, a Claude Code
plugin that writes them into a repository and records the revision it took, and a repair skill for a task
that got stuck.

The companion knows nothing of any one project. A repository that consumes it fills in what is
its own behind named extension points: scripts of fixed names, a `companion.env` file and a
`docs/agents/projects.md` catalogue. Its own knowledge-base pages live only in `.wiki/`, holding
the companion's design decisions and generic lessons on the harness's failures, never a consumer's
domain knowledge, a product name or quoted third-party text.

The project's vocabulary is in [GLOSSARY.md](GLOSSARY.md).

## Layout

- `claude-plugin/` is the Claude Code plugin **`spoolway-companion`**.
  - `skills/spoolway-types/` (`/spoolway-companion:spoolway-types`) writes the pipeline types into
    a consumer.
  - `skills/setup/` (`/spoolway-companion:setup`) sets a consumer up for the companion, moves it
    to a new companion revision, or reviews and drafts the move of spoolway itself to another
    release.
  - `skills/unblock/` (`/spoolway-companion:unblock [<task>]`) says why a task stopped and who acts
    next, read-only.
  - `skills/spoolway-repair/` (`/spoolway-companion:spoolway-repair <task-id>`) repairs a stuck task.
  - `skills/gh-report/` (`/spoolway-companion:gh-report owner/repo ...`) writes one HTML page of issue
    line charts (created and open, 2 weeks and 3 months) for a list of repositories, plus one small
    chart per label with the open issues carrying it across those repositories, read-only.
  - `skills/worktree-prune/` (`/spoolway-companion:worktree-prune`) audits the workspace
    manager's linked worktrees and classes each one, read-only.
  - `skills/pr-prune/` (`/spoolway-companion:pr-prune --repos <repo>,...`), which only a person can
    start, brings every open pull request of the repositories named to merged, closed or held, in
    step with the spoolway tasks that own them.
  - `skills/spoolway-model-sync/` (`/spoolway-companion:spoolway-model-sync --model opus --target 5.6`)
    moves a model family to another version in the types, then drafts the task that takes it in each
    consumer named by `--instances`.
  - `hooks/pin-drift` asks the pin-verdict module whether the installed plugin matches, is newer
    than or is older than the version the consumer's `.spoolway/plugin.lock` records.
  - `hooks/session-facts` prints where the session is in a spoolway project, read-only.
  - `spoolway/types/` is the one definition of the pipeline types.
  - `templates/` holds files a consumer copies once and owns from then on, laid out like the
    consumer with `setup/` for `.spoolway/`, `github/` for `.github/` and `claude/` for `.claude/`: the `github.sh`
    issue-tracking hook, the `spoolway-issues.yml` workflow that closes a task's issue when its
    pull request merges, the `checks`, `handover` and `extra-*` consumer scripts, the
    `missing-plugin.sh` SessionStart hook (see Install), and the tracker slots of an issue tracker
    other than GitHub under `tracker-slots/`, which a consumer copies to `.spoolway/tracker-slots/`
    by hand (see Extension points).
    `/spoolway-companion:setup` copies them, except the tracker slots, which a person copies; nothing
    ever updates a copy.
- `tests/` holds the tests. They are outside `claude-plugin/`, so they are not installed.
- `.spoolway/`, `scripts/` and `.github/` make this repository a consumer of its own types.

## Install

The repository publishes one catalogue, `.claude-plugin/marketplace.json`, named
`spoolway-companion`, with two plugins: `spoolway-companion` and `wiki` (the
[llm-wiki](https://github.com/nvk/llm-wiki) plugin, as a `git-subdir` source pinned at a ref and a
sha). A consumer keeps no plugin list and no pin: its `.claude/settings.json` holds only the github
pointer to the catalogue and the ids to enable, and the revision it took is the one
`.spoolway/plugin.lock` records.

```json
{
  "enabledPlugins": { "spoolway-companion@spoolway-companion": true },
  "extraKnownMarketplaces": {
    "spoolway-companion": {
      "source": { "source": "github", "repo": "theTestTube/spoolway-companion" }
    }
  }
}
```

The install is the person's, once per machine, at user scope, so every checkout and worktree of
the machine shares one copy:

```bash
claude plugin marketplace add theTestTube/spoolway-companion --scope user
claude plugin install spoolway-companion@spoolway-companion --scope user
```

Then enable it per project (the `enabledPlugins` line above), restart Claude Code, and run
`/spoolway-companion:spoolway-types`, which writes the types at the installed revision and records
that revision in `.spoolway/plugin.lock`.

The companion's revision is every merge to `main`. To move a consumer to a newer one, update the
catalogue and the plugin, restart Claude Code, and retake the types:

```bash
claude plugin marketplace update spoolway-companion
claude plugin update spoolway-companion@spoolway-companion --scope user
```

`/spoolway-companion:setup` does the consumer's side for a person: on a first install it interviews
them and writes the pointer, the id, the types and the consumer files below, and prints the two
install commands; `bump` runs the two update commands, retakes the types and never edits
`.claude/settings.json` (see Skills). An inline `spoolway-companion` marketplace of an older
consumer (`source: settings`, with a plugin list and a `sha`) is reported and left as it is: it
collides with the catalogue's name, so the consumer replaces it by the pointer by hand.

A plugin that is not installed cannot ship the hook that says so, so a consumer owns that hook:
`claude-plugin/templates/claude/hooks/missing-plugin.sh` is copied to
`.claude/hooks/missing-plugin.sh` and registered as a SessionStart hook in `.claude/settings.json`
(the snippet is in the file's header). When a plugin the project enables is not installed, it tells
the person the `claude plugin marketplace add` and `claude plugin install … --scope user` commands.
It writes nothing and never blocks the session. Its test is `tests/spoolway-missing-plugin.test.sh`.

### Before the first run in a new clone

A lane starts Claude Code with nobody at the pane, so a question at startup stops it. On spoolway
0.21.0, a Claude lane that opens on a trust dialog keeps its pane open and the task waits for your
answer: the board's NEXT reads ``trust <folder>: press Yes in pane `<task> · <step>` ``, and the
lane gets its opening prompt once you have answered. To answer it ahead of time, start `claude` once
in each of these folders, accept its trust question and leave:

- the clone itself, which also covers the worktrees spoolway cuts from it;
- the project's home, `~/.spoolway/<repository>-<suffix>`, which spoolway creates on its first use
  and passes to every lane with `--add-dir`. Trust given inside a lane holds for that session only.

The clone must also ignore `.scratch/` (in `.gitignore` or `.git/info/exclude`): the `collect` step,
the last one, stops the task without it.

## Extension points

The pipelines name behaviours, never repositories. A consumer fills them in. The full contract of
each, the four-form rule behind them and how `companion.env` is read are in
[docs/extension-points.md](docs/extension-points.md); multi-repo tasks in
[docs/multi-repo.md](docs/multi-repo.md); the GitHub issue hook in
[docs/issue-tracking.md](docs/issue-tracking.md); the contract an issue tracker other than GitHub
implements in [docs/tracker-slot.md](docs/tracker-slot.md); the setup skill in
[docs/setup.md](docs/setup.md).

| Extension point | What the consumer provides | Without it |
|---|---|---|
| `scripts/spoolway/checks.sh` | the repository's checks, the same lines as its CI | required |
| `scripts/spoolway/handover.sh` | push the branch and open the pull request | required |
| `scripts/spoolway/extra-worktree.sh`, `extra-handover.sh`, `extra-cleanup.sh` | a worktree, a pull request and a cleanup in each extra repository a task's `repos` names | write them to pass at once and block a task naming more than one repository, as this repository's own do |
| `.spoolway/companion.env` | `KEY=value` lines read by the shipped scripts (below); an environment variable that is set and not empty wins, and is named on standard error when the file says otherwise; the pin-drift escape hatch is read from the file alone | each key's own, in the table below |
| `docs/agents/projects.md` | the projects, the rule for `repos`, and any private feedback repository | the project is the repository itself |
| the tracker slot: `TRACKER_SLOT` and `TRACKER_MCP_PREFIX`, `TRACKER_PROVIDER` | a Markdown file that maps each neutral tracker operation to a call, for the lanes, and a provider command that serves them to the shell steps ([docs/tracker-slot.md](docs/tracker-slot.md)); a slot for the remote Azure DevOps MCP server is a template, `claude-plugin/templates/tracker-slots/azure-devops-remote-mcp.md`, copied once | GitHub through `gh` |
| `.spoolway/hooks/github.sh` | the issue-tracking hook, copied from `claude-plugin/templates/` | tasks still run; no `spoolway:*` labels, no close on merge, no issue reads |
| `.claude/hooks/missing-plugin.sh` | the SessionStart hook that names a required plugin that is not installed, copied from `claude-plugin/templates/claude/hooks/` and registered in `.claude/settings.json` | nothing says a plugin is missing: the session just lacks it |

`companion.env` keys:

| Key | Read by | Meaning |
|---|---|---|
| `PAGES_DIR` | `pins.sh`, the prompts | a directory of pages that cite code and carry pins; unset means no page step runs and `pins.sh` passes at once |
| `PAGES_GATE` | `pins.sh` | the command that emits the drift record contract (default `scripts/spoolway/stale-pages.sh`); a repo with no wiki names `scripts/spoolway/stale-pages-stub.sh` |
| `PAGES_LOG`, `PAGES_COMPILE_PATTERN` | `pins.sh` | the log a page compile writes, and the pattern of its entry; no log means no check that a page was compiled, not edited by hand |
| `PAGES_COMMIT_PREFIX` | `pins.sh` | the subject prefix of the pin commit |
| `PIN_DRIFT_PROTECTED` | `hooks/pin-drift` | the path writes are denied under while the install is older than the lock or cannot be ordered; unset means no denial |
| `RUN_REPORT_REPO` | `run-report.sh` | for run reports only: where they are filed; unset means the run's own repository. A repository without the `run-report` label is refused, on GitHub and on a tracker with a catalogue of labels; a tracker whose labels are free-form tags applies it |
| `OWNER_LANGUAGE` | the prompts that ask the owner, and the `pr-prune` skill | the language and regional variety a lane writes its questions in; unset means Spanish from Spain, with no Rioplatense forms |
| `FINDINGS_REPO` | `findings.sh` | where the weekly digest lives; unset means the run's own repository |
| `MATERIALIZING_REPO` | `/spoolway-companion:setup` only | the repository of Materializing's specs; the prompts read it from `docs/agents/projects.md`, where setup writes it too |
| `MATERIALIZING_GATES` | `materializing-gates.sh` | the gate command, as words, that the `gates` step runs on what `document` wrote (for example `scripts/gates/run.sh lint links`); unset means no gate command runs |
| `MATERIALIZING_ALLOWED` | `materializing-gates.sh` | the paths the Materializing pull request may change, space-separated (default `CONTEXT.md`); a directory is its path with a trailing slash, and `PAGES_DIR` and `PAGES_LOG` are added |
| `DEVELOPING_PIPELINE` | `materializing-drafts.sh` | the consumer's name for its Developing pipeline (a consumer that takes the `developing-pi` variant sets `developing-pi`); unset means `developing` |
| `TRACKER_SLOT` | the lane prompts, per the slot contract | the Markdown file that maps each tracker operation to a call, a path relative to the root or absolute; unset means GitHub through `gh`, by the default slot `.spoolway/tracker-slots/github.md` the types ship |
| `TRACKER_MCP_PREFIX` | the lane prompts, through the slot file | the prefix of the tool names of the installed MCP server, which a slot file writes as `${TRACKER_MCP_PREFIX}`; never part of the slot file |
| `TRACKER_PROVIDER` | `tracker.sh`, per the slot contract | the command that serves the tracker operations to the shell steps, called `<command> <operation-id> <args...>`; unset means GitHub through `gh` |

`COMPANION_ENV_FILE` names another file than `.spoolway/companion.env`, and replaces it: the named
file is the only one read, so it holds every key the machine needs, the private `TRACKER_*` values
among them.

## Hooks

`claude-plugin/hooks/lane-env` restores the lane environment on **SessionStart** (startup, resume,
clear, compact). A lane started by the dispatcher is handed `SPOOLWAY_TASK`, `SPOOLWAY_TASK_FILE`,
`SPOOLWAY_SCRATCH`, `SPOOLWAY_WORKTREE` and `SPOOLWAY_REPO`; a lane resumed after a dispatcher
restart, a reboot or a usage-limit stop can lose them, and an empty `SPOOLWAY_SCRATCH` resolves to
`/`. The hook infers them from the worktree path (`<home>/worktrees/task-<id>`) and writes them to
`CLAUDE_ENV_FILE`, which Claude Code sources into the lane's Bash tool. It does nothing outside a
lane worktree, keeps any value already set, and never blocks the session. The same resolver ships
as `scripts/spoolway/lane-env.sh` for a prompt or a script to source. Run the tests with
`tests/spoolway-lane-env.test.sh` (needs `bash`, `git` and `jq`).

In a lane the same hook also lists, by name and never by value, each inherited variable that differs
from `.spoolway/companion.env`: a key the file sets and the environment sets otherwise, and any
variable whose name holds `PIN_DRIFT` that the file does not set to the same value, and
`COMPANION_ENV_FILE` when it names another file. A dispatcher or
a terminal server started long ago can carry such a value. It prints nothing when none differs.

`claude-plugin/hooks/pin-drift` asks `scripts/spoolway/pin-verdict.sh` (shipped in the
companion's types beside `lib.sh`) one question: does the installed `spoolway-companion` match the
project's `.spoolway/plugin.lock`, is it newer, or is it older? The verdict is one of `match`,
`install newer`, `install older`, `undecidable`. Order comes from the monotonic version in the
plugin's `.claude-plugin/plugin.json`: `types.sh write` records it in the lock as a `version` line
beside `revision`, and Claude Code records it as the `version` of the plugin's user-scope install
record in `$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json`. One record-picking rule serves every
caller: the newest user-scope record by `lastUpdated`; project-scope records are ignored, and no
user-scope record is undecidable. The hook reads nothing from `.claude/settings.json`. A project
with no lock, or a lock of another plugin, has nothing to compare and the hook stays silent.

- **match**: the installed version equals the lock's; nothing is denied.
- **install newer**: the install is ahead of the lock, so the update commands would be no-ops.
  SessionStart names `/spoolway-companion:setup bump` and says not to lower or repoint the
  user-scope record, which serves every consumer; PreToolUse warns and never denies, because the
  install is ahead.
- **install older**: SessionStart and PreToolUse keep the user-scope `claude plugin marketplace
  update` and `claude plugin update … --scope user` commands, and PreToolUse denies writes under
  `PIN_DRIFT_PROTECTED`.
- **undecidable**: the lock carries no `version` line, or no user-scope record can be ordered.
  SessionStart and PreToolUse show both remedies, name `setup bump` first when the lock has no
  version, and PreToolUse denies writes under `PIN_DRIFT_PROTECTED`.

`SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false` in the project's `.spoolway/companion.env` turns
the deny for an older or undecidable install into a warning that names the drift and the remedy;
any other value, or none, denies. The hook reads it from that file alone: the environment variable
of that name no longer opens it, and a session that carries it is told that it is ignored. An
install that is merely newer is always a warning. The hook recomputes the verdict on each call, so
the gate lifts once the install matches.

The hook never blocks the session. It cannot report its own missing install, because no hook runs
until the plugin is installed: that is the consumer-owned `missing-plugin.sh` hook of Install. Run
the tests with `tests/pin-drift.test.sh` and `tests/pin-verdict.test.sh` (need `bash` and `jq`).

`claude-plugin/hooks/session-facts` prints where the session is, on **SessionStart**, so that it is
in view before any failure is reasoned about. In a checkout with `.spoolway/` it adds at most eight
lines to the context, and elsewhere it prints nothing:

- the session's current path;
- the branch, or the commit of a detached `HEAD`;
- the project's registered checkout: `root` in the lane home's `project.toml`, else the
  `spoolway-root` spoolway keeps in the repository's common git directory;
- in a lane, the task and the step its task file names;
- the dispatcher, from `spoolway queue list`: stopped, or running since when;
- the pin verdict of `pin-verdict.sh`: `match`, `install newer`, `install older` or
  `undecidable`. The remedy stays `pin-drift`'s.

It writes nothing and always exits 0. A fact it cannot read is `unknown`: a missing tool (without
`timeout` nothing external is run), a missing lock, or a call that fails or outlasts its few
seconds. A dispatcher whose pid is alive and whose start time cannot be read is `running since
unknown`. A checkout with no registered path is not handed to `spoolway`, so its dispatcher is
`unknown` too. It repairs nothing. Run the tests with
`tests/session-facts.test.sh` (needs `bash`, `git`, `jq` and `timeout`).

## Skills

**`/spoolway-companion:setup [bump | spoolway [<version>]]`**, which only a person can start, sets a consumer up. Detection runs
first and every question the disk answers is skipped; the interview then goes topology, pipelines,
issue tracking, destinations, wiki, then the `checks` and `handover` commands, and ends with a
summary the person confirms. It never overwrites a consumer file: in an existing
`.claude/settings.json`, `.spoolway/config.toml` or `.spoolway/companion.env` it only adds missing
keys or entries, and reports a differing value. It never writes a path `plugin.lock` lists but
through `types.sh write`, and leaves everything uncommitted on a branch. A consumer whose types
another plugin owns is reported, and the companion goes in beside it without touching that
plugin, its entry, its lock or its gate. It adds to a new consumer's settings only the github
pointer to the catalogue and the `enabledPlugins` id, when missing, and prints the user-scope
install commands; an inline entry is reported and left as it is. Given `bump`, it updates the
catalogue and the plugin at user scope, retakes the types, adds what is missing and prints a diff
for every copied template that changed, and it never edits `.claude/settings.json`. Given `spoolway` or a release
number instead, it changes no file of the checkout: it reads the gap between the installed spoolway and the latest
release (or the one named, forward or back), probes that release's binary against the checkout
without installing it, maps the breaking changes onto the checkout's files, and drafts the runs
the gap needs (Developing, Materializing, Architecting or Feeding-back) under `./.scratch/`. A
rollback first proposes unqueueing every task and stops unless the person opts in in words. The
install, the dispatcher, the `sync` and the reload stay the person's, and so is every override but
one: after a first install or a spoolway update on 0.21.0 or later, a blank `shared.dir` makes the
skill ask for the folder and run `spoolway config override --set 'shared.dir=<folder>'` on the
person's yes. Its mechanical half is
`skills/setup/setup.sh` (`detect`, `plan`, `apply`, `labels`, `shared-dir`, `bump`); a consumer that
takes Materializing gets its five `materializing-*` scripts with the types.

**`/spoolway-companion:unblock [<task>]`**, which a person, a session or a pipeline step can start,
says why a task stopped, quoting the output that stopped it, and gives the next actor (`claude` or
`human`), the exact command or action and how to verify it. With no task it covers every stopped
task of the project. It changes nothing and asks nothing. Its facts come from `stopped.sh`,
`pin-verdict.sh`, `spoolway queue route` and, for a task on `blocked`, `repair.sh diagnose`; a doomed
task is handed to `spoolway-repair`. Its own script, `skills/unblock/probe.sh <project> [<dispatcher
pid>]`, prints the two pin-drift variables, and nothing else of any environment, as the caller, the
dispatcher and the terminal session manager (`herdr` or `tmux`) hold them, and whether the dispatcher
started, or last loaded, before the newest pipeline, `config.toml` or override file. It reads Linux
`/proc` and needs `bash`, `jq`, `pgrep`, `ps`, `timeout` and `spoolway` 0.21.0.
`tests/spoolway-unblock.test.sh` runs it offline.

**`/spoolway-companion:spoolway-repair <task-id>`**, which only a person can start, diagnoses a doomed spoolway task, salvages what cleanup would destroy, and advances or retreats it with the person. has no description and is hidden from the model, so a session that
never invokes it carries no trace of it. Its mechanical reads live in
`skills/spoolway-repair/repair.sh`, which the skill calls:

- `repair.sh diagnose <task>` writes nothing and prints the stage, loops, plain-resume route,
  handoff notes for a person, criteria, branch state, scratch files, dispatcher and keep-open marker
  as one JSON object.
- `repair.sh salvage <task>` copies the task's scratch space and command-step logs to
  `<main checkout>/.scratch/spoolway/<task>/{scratch,commands}` (the folder must be git-ignored),
  and drafts under `drafts/` every handoff note that asks a person to post or open something.
  It keeps the task document there too, as `task.md`, and, while the task stands on `blocked`, its
  diagnosis as `first-diagnosis.json`: written once, never replaced by a later salvage, and read
  back by `record`. Nothing is posted.
- `repair.sh choose <task>` writes nothing and prints the recommended road, advance or retreat, with
  its reason and conditions, the open findings and the step an advance resumes at.
- `repair.sh advance <task> [<step>] [--confirmed "<words>"]` prints the resume command at that step
  with its status-log message, or why it is refused. A step past a judgment that has not passed is
  the one-way door: no command until salvage is complete and the person's words are passed.
- `repair.sh retreat <task>` prints the retreat's steps in order (comment, commit of loose work, push, check that the
  remote holds the tip, plain `queue unqueue`, check, label) and what the unqueue will leave. Under
  0.21.0, as its help text states it (not observed), the unqueue deletes the worktree and the local
  branch with no commit first, hence the order; it is refused while a dispatcher runs.
- `repair.sh pushed <task>` says whether the remote branch holds every commit of the local one.
- `repair.sh record <task> <advance|retreat|door>` drafts the bound issue's comment, the pull
  request's repair section and one finding per pipeline or task-document defect. The cause is the
  one in `first-diagnosis.json`, whatever the task's stage is by then.

A subcommand that can read its call prints one JSON object. A refusal carries `refused` and exits
1, a task spoolway does not hold included (`unknown-task`); a call that cannot be read at all
(usage, a malformed id, an unknown step) prints one line on stderr and exits 2. `salvage` has stops
of its own, listed in the skill's step 2 (exit 3 when its folder is not git-ignored), and `pushed`
exits 1 with `ok: false` until the remote holds every commit.

The script resumes, unqueues, pushes and posts nothing: it prints commands, each checked against the
binary's `--help` at run time, and the skill runs them on the person's word.

It reads spoolway's formats from the binary and needs `bash`, `jq`, `git` and `spoolway` 0.19.0 or later. What it
says of an unqueue and of a cleanup hold describes 0.21.0, from its help text, docs and release
notes, not observed.
`tests/spoolway-repair.test.sh` replays it offline on a fixture of the 2026-10-07 incident task and
on two synthetic tasks written as the Developing task template writes them
(`tests/fixtures/spoolway-repair/`), under a stub `spoolway` and `gh`.

**`/spoolway-companion:spoolway-model-sync --model <family> --target <version> [--source <version>]
[--instances <name|path>,...] [--sync-running]`**, which only a person can start, moves a model
family up or down in the types, in one pull request, and drafts one Developing task per named
consumer to take it, queued once the pull request has merged and the install carries it. With
`--sync-running` it also proposes the overrides that move the unfinished tasks before the take. Its
mechanical half, `skills/spoolway-model-sync/model-sync.sh`, has three subcommands: `apply` writes in
the companion's checkout, `instance` and `running` only read a consumer. It needs `bash`, `git`, and
`jq` and `spoolway` for `running`. `tests/spoolway-model-sync.test.sh` drives it offline.

## Stopped tasks

`scripts/spoolway/stopped.sh [<task>] [--all]`, shipped with the types, prints every stopped task
(`blocked`, `paused` or `hook_failed`) as one JSON object, with the facts a diagnosis needs and no
judgement about them. It reads the spoolway project of the current directory, or with `--all` every
`~/.spoolway/*/project.toml` whose `root` exists. It resumes, edits, posts and writes nothing.

```json
{
  "projects": [{"project": "/path/to/checkout", "dispatcher": {"running": true, "pid": 4242}}],
  "tasks": [{
    "project": "/path/to/checkout", "id": "t1-example", "step": "dod", "state": "paused",
    "time": "2026-12-01 10:00", "reason": "`dod` reminded 3 times and never reported", "times": 2,
    "handoff": [{"step": "implement", "text": "needs a person: ..."}],
    "document": "<home>/queue/t1-example.md", "log": "<home>/commands/t1-example · ci.log",
    "worktree": {"path": "<home>/worktrees/task-t1-example", "present": true},
    "pull_request": {"state": "MERGED", "url": "https://github.com/owner/repo/pull/1"},
    "extra_pull_requests": [{"repo": "lib", "state": "OPEN", "url": "https://github.com/owner/lib/pull/2"}]
  }],
  "errors": []
}
```

- `project` is the checkout's root, and `dispatcher` is told per project; `pid` is `null` unless the
  process runs.
- `step` is the step `spoolway queue list` gives.
- `time` and `reason` are those of the last stop line of the document's Status Log. The reason
  leaves out the pane id; a stop with no reason takes the `` `<step>` exited <n> `` line just before
  it, or before the loop-cap line that precedes it, and is `null` without one. `times` counts how many stops in a row, the last one included, had
  that reason; it is 1 when there is no reason.
- `handoff` holds the Handoff notes that ask a person, told apart as `spoolway-repair` tells them.
- `log` is the command-step log of that stop: that of the step the task stopped at, or the path an
  exit line of that step names. It is `null` when the stop has none, as one in an agent step.
- `worktree` is `null` when the document names none.
- `pull_request` is that of the task's branch in this repository. `state` is `OPEN`, `MERGED`,
  `CLOSED`, `none` when there is no pull request, or `unknown` when it cannot be asked, which is
  never `none`.
- `extra_pull_requests` is that of the same branch in each repository of `EXTRA_REPOS` that the
  task's `repos` names, from the checkout beside the main one, as `merge.sh` resolves it; a missing
  checkout is `unknown`. It is empty in a mono-repo project. With `--all`, `EXTRA_REPOS` is read from
  each project's `.spoolway/companion.env` alone.

`errors` lists what could not be read, as `{project, error}`, with `task` where one is named: a
project that does not answer, a home whose checkout is now bound to another one, a task document spoolway cannot parse, or a task no read project
holds. The object is still printed with everything that was read, and the exit is 1. A usage error
or a missing `jq` exits 2 and prints no object. A task that exists and is not stopped gives no task
and exit 0. Each `spoolway` and `gh` call has a time limit of 30 seconds (`STOPPED_TIMEOUT`).

It needs `bash`, `jq`, `gh`, `timeout` and `spoolway` 0.21.0. `tests/spoolway-stopped.test.sh`
runs it offline, under a stub `spoolway` and the fake `gh`.

### The daily stopped-task triage

The `stopped-triage` pipeline leaves one local report of every stopped task of the project: its
cause, its evidence, and whether Claude or a person acts next. It resumes, repairs and posts
nothing. Its steps:

1. `select`, a command: `stopped.sh`, the run's own task left out. With no stopped task read, it
   goes to `publish`, so no agent runs. The read is `failed` when no project was read, and `partial`
   when one was and something was not.
2. `diagnose`: an agent that starts `/spoolway-companion:unblock` over those tasks, read-only.
3. `publish`, a command: replaces `latest.json` and `latest.md` in `.scratch/spoolway/stopped/` of
   the main checkout, each in one move. It does so on every run, saying that nothing is stopped or
   that the read failed or was incomplete. Every selected task has a row; one the agent missed is marked "needs a
   person". It refuses a path that is not git-ignored: put `.scratch/` in `.gitignore` or
   `.git/info/exclude`, which `collect` needs too.
4. `collect`.

The report carries the time it was written and each task's stop time, and `unblock` reuses a row
only while the stop time and the state of its pull requests are the same. It quotes lane logs, so it is never posted.

What queues it is a routine and a job, both the consumer's. The routine is a folder holding the
task template as it is, without its comment:

```text
.spoolway/routines/daily-stopped-triage/stopped-triage.md   from .spoolway/templates/tasks/stopped-triage.md
```

The job goes in the machine's jobs file (bare `spoolway`, routines tab, writes it; add `base` by
hand):

```toml
[jobs.daily-stopped-triage]
schedule = "0 8 * * *"
pipeline = "stopped-triage"
routine = "daily-stopped-triage"
base = "main"
```

A job is fired by the dispatcher, and on spoolway 0.21.0 that sets three limits:

- It fires only while `spoolway dispatch` runs.
- A window missed with the dispatcher down is not caught up when it starts.
- A window is skipped while the previous copy is still queued. No step here is gated and every
  expected failure has a route, but a lane that stops on its own (a usage limit, an unanswered
  prompt) leaves the task queued and the report old until a person resumes or unqueues it.

## Pipeline types

spoolway reads only the checkout, so each consuming repository carries a tracked copy of the
types, written by the plugin at the revision it records in `.spoolway/plugin.lock`:

- `claude-plugin/spoolway/types/` mirrors the consumer path for path, except that `setup/` is the
  consumer's `.spoolway/`: a nested `.spoolway/` would be refused once this repository is a
  spoolway project itself. `types.manifest` lists every path with its mode and SHA-256, as
  `git ls-tree` does; regenerate it with
  `bash claude-plugin/spoolway/types.sh manifest > claude-plugin/spoolway/types.manifest`.
- **`/spoolway-companion:spoolway-types`**, started by a person in the consumer's checkout, runs
  `types.sh write`. It takes the revision from the install record of the copy it runs from and
  reads nothing from `.claude/settings.json`, so a newer revision needs the install updated and
  Claude Code restarted first. It writes every path, deletes the ones the previous lock listed and this
  revision dropped, and records the revision and each path's hash in `.spoolway/plugin.lock`.
  The lock carries no date: the same revision written twice changes nothing.
- **A consumer that runs only some of the types** declares them in `.spoolway/types.subset`, one
  consumer path per line (`#` starts a comment, blank lines are ignored). `types.sh write` then
  writes, locks and deletes only those paths, and refuses a path the shipped `types.manifest` does
  not list. The file belongs to the consumer: `types.sh` never writes it, and the setup skill adds
  only the paths a later revision ships that it lacks; without it every path is taken.
- The pipeline files are identical in every consumer. A repository's differences live behind the
  extension points above.

`tests/spoolway-setup.test.sh` runs `setup.sh` against throwaway consumers with a stub `claude`
in a throwaway `CLAUDE_CONFIG_DIR` and a fake `gh` whose calls it compares byte for byte.
`tests/spoolway-extra-repos.test.sh` runs the `extra-*` templates in a task worktree of a consumer
with an extra repository, against bare remotes and a fake `gh`.

Run the tests with `tests/spoolway-types.test.sh` (needs `bash`, `git`, `jq` and `sha256sum`).

### This repository is a consumer of its own types

- **The take is a subset.** `.spoolway/types.subset` names the three pipelines this repository
  dispatches (developing, developing-sonnet-review and materializing), with their prompts and task
  templates and the shared scripts.
- **The lock names an earlier commit.** A lock cannot name the commit that contains it, so
  `.spoolway/plugin.lock` names a commit already on `main`, the one the install was at when the
  types were taken. A change to `claude-plugin/spoolway/types/` therefore lands in two steps: that
  pull request, then a retake (the new `main`, the install updated at user scope, a restart,
  `/spoolway-companion:spoolway-types`) in the next.
- **What stays this repository's own:** `checks.sh` (`tests/*.test.sh` and
  `spoolway pipeline check`), `handover.sh`, the three `extra-*.sh` (this repository has no extra
  repository, so they pass at once and block a task whose `repos` names more than one), and
  `scripts/gates/run.sh`.
- **CI.** The `Gates` job of `.github/workflows/ci.yml` installs the spoolway release and runs the
  lines of the `gates` block of `scripts/spoolway/checks.sh`; `tests/spoolway-developing.test.sh`
  fails when the two differ.

### The weekly Feeding-back batch

The `feeding-back` pipeline turns the week's run reports and findings into triage issues. Its
`rotate` step (`scripts/spoolway/feeding-back.sh rotate`, a command with no model, shipped from
`claude-plugin/spoolway/types/scripts/spoolway/` like `collect.sh`: this repository's copy comes
back from `types.sh write` at the next retake, so none is checked in until then) runs after
`counts`: it opens the next "Weekly digest <ISO week>" issue in the project's repository unless a digest
other than the processed one is open, then closes the processed one (the issue the task is bound
to by `ticket:`). Each project therefore has one digest open, no lane opens or closes one, and a
rerun changes nothing. `findings.sh` finds the digest as the open issue whose title starts with
"weekly digest". The first digest of a project is opened by a person, once.

Between `intake` and `route`, the `architecture` step runs `improve-codebase-architecture` over the
grouped signals (Opus, high effort). It writes the HTML report to the scratch space and holds the
interview over the chosen candidate in the lane's pane; with nothing architectural it passes and
asks nothing. `route` marks the groups the review answers `architecture: yes`, and
`feeding-back.sh apply` appends the review's summary to the issue it opens from them.

Participant feedback is one more source (version 1.3): `intake` reads every open issue of the public
feedback repository, those created since the digest was opened, without the `run-report` ones, and
the project's `relayed` issues, named in the task document's Context, as data, and lists them in `participants.md` by reference alone.
`feeding-back.sh reply`, run by `route`, answers them under the relay rule: one fixed
acknowledgement with the AI-generated disclaimer on a public issue, labels and no comment on a
`relayed` issue, `ready-for-human` and no reply for a case needing judgment. `apply`, `reply` and
`counts` refuse to run when a line of a participant issue's body appears in a ledger or in a body
they would post, so no participant text reaches a finding, a routed issue, the counts or the log.

An open participant issue is carried until the fix behind it closes (version 1.7). `route` names the
issue that mirrors it, and `feeding-back.sh reply` writes the public URL in an `Origin` list there. A
thread the team has already commented on gets no acknowledgement. `feeding-back.sh counts` lists each
open public issue with its mirrors, their state and labels and its age in weekly batches, and from 4
batches says it needs a person. When every mirror is closed as completed it posts one fixed,
AI-disclaimed reply and closes the public issue as completed; a mirror closed otherwise puts the
issue on `ready-for-human` for a person to answer. A mirror counts only in a repository of the
digest's owner, with the `Origin` line written by the team. No other step writes to the public
repository.

Open pull requests are summarised on the digest (version 1.4): `intake` lists every open pull
request of the project's repositories, those `docs/agents/projects.md` names and the digest's
repository without that file, in `pulls.md`, each with its age, merge state, last activity, the task
or issue behind it and what it waits on. `feeding-back.sh counts` appends the list to its comment
on the digest, so a pull request nobody has touched for months surfaces in the weekly batch. A pull
request is not a finding: it is counted in neither `received:` nor the route, and no lane writes on
one.

What queues the batch is a job in the machine's jobs file, never tracked
(`~/.spoolway/<project>/jobs.toml`; `timeout 30 spoolway jobs contract < /dev/null` prints the
format). A person writes it from the jobs screen for this project:

```toml
[jobs.weekly-feeding-back]
schedule = "0 7 * * mon"
pipeline = "feeding-back"
routine = "weekly-feeding-back"
base = "main"
```

`routine` is a folder under `.spoolway/routines/` (or a `.md` file there) holding the Feeding-back
task document from `.spoolway/templates/tasks/feeding-back.md`, bound by `ticket:` to the open
digest. The routine's task names a fixed digest, so each week's `ticket:` must be that week's
digest: until the job can name "the open digest", a person points the routine at it after the
first run, or the batch is queued by hand.

### Run reports: closed and triaged

A run report is closed by a command, never by a lane (version 1.6 of `feeding-back`). The weekly
`counts` step closes, as completed, every open `run-report` issue cited in at least one `Origin`
list (the lines `- https://github.com/<repo>/issues/<n>` of an issue's body or of any comment,
`#issuecomment-` URLs excluded) all of whose citing issues are closed, with a comment naming those
issues and the batch's digest, and lists each close in the counts comment. A close the tracker
refuses is a note on that comment, not a stop. `apply` closes a report it drops as not planned,
with its reason. Both remove the queue-state labels; `run-report` stays. The intake and route
prompts still forbid the agent to close or label an existing issue.

The `feeding-back-urgent` pipeline is the daily out-of-cycle batch. Its `select` step is a command:
it selects the open `run-report` issues labelled `P1-high` or `bug` that no `Origin` list cites, and
with none the task goes straight to `collect` and `done`, so no agent runs. With some, `intake` and
`route` run over only those reports, and `notify` comments on the open weekly digest instead of
opening its own, listing as "needs a person" any selected report that was not routed; the next
day's run selects it again. It reads no pull request and no participant feedback, and closes nothing
but a report it drops. `route` proposes for a target a priority at least as high as its most urgent
report's. What queues it is a second job in the machine's jobs file, beside the weekly one:

```toml
[jobs.daily-feeding-back-urgent]
schedule = "0 6 * * *"
pipeline = "feeding-back-urgent"
routine = "daily-feeding-back-urgent"
base = "main"
```

`routine` holds the task document from `.spoolway/templates/tasks/feeding-back-urgent.md`, bound by
`ticket:` to any issue of the repository that holds the digests; the batch finds the open weekly
digest itself.

## Dependencies

| Dependency | Licence | Used for | Required |
|---|---|---|---|
| [spoolway](https://github.com/marvingygas/spoolway) | MIT | the dispatcher that runs the pipelines | yes |
| [mattpocock/skills](https://github.com/mattpocock/skills) | MIT | the skills the lanes start (`wayfinder`, `grilling`, `code-review`, `implement`, …) | yes |
| [memex](https://github.com/nicosuave/memex) | MIT | the read-only session-history search of the `recall` steps | no: a recall step passes without it |
| [llm-wiki](https://github.com/nvk/llm-wiki) | MIT | the page write path, when `companion.env` names a pages directory | no |
| [herdr](https://github.com/herdrdev/herdr) | Apache-2.0 | the terminal panes spoolway opens its lanes in | as spoolway needs |

## Licence

MIT, see [LICENSE](LICENSE). Contributions are accepted under the same licence (inbound =
outbound); see [CONTRIBUTING.md](CONTRIBUTING.md), which also holds the content rule.
