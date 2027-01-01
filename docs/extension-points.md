# Extension points

The companion's pipelines name behaviours, never repositories, products or paths of one project.
Whatever is a consumer's own sits behind an extension point, and this page lists every one of them
with what it assumes of the consumer. A consumer that fills them in from this page needs to read
none of the companion's scripts.

Related pages: [multi-repo.md](multi-repo.md) (the `extra-*` steps and `repos`),
[issue-tracking.md](issue-tracking.md) (the `github.sh` hook), [tracker-slot.md](tracker-slot.md)
(the contract an issue tracker other than GitHub implements) and [setup.md](setup.md) (the setup
skill that writes the consumer side).

## The four-form rule

Every consumer-specific thing takes one of four forms, and only these four:

1. **A behaviour is a step with a neutral name that calls a consumer script of the same name.**
   The pipeline says *when* (`checks` after `implement`, `extra-handover` before `handover`); the
   consumer's script says *what*. The companion ships no stub for these scripts, because
   `types.sh write` overwrites every path its manifest lists: a consumer's own copy would be
   replaced at the next pin bump. A consumer with nothing to do there writes a script that passes
   at once.
2. **A task parameter is a pass-through frontmatter key.** spoolway keeps a key it does not know
   verbatim in the task document; the companion's scripts and prompts read it, and so may the
   consumer's scripts. `repos` is the main one (see [multi-repo.md](multi-repo.md)).
3. **A per-consumer value is one `KEY=value` line in `.spoolway/companion.env`**, and an
   environment variable of the same name wins; `companion_env` says so when the two differ, and so does
   the lane-env hook. This is for values that are the same for every
   task of the project: where reports go, where pages live.
4. **A tracker operation is served by a slot.** The pipelines read and change issues through a fixed
   set of neutral operations, each with a stable id ([tracker-slot.md](tracker-slot.md)). An
   implementation of the contract serves them: a Markdown slot file that maps every operation id to
   a call, for the lanes, and a provider command, for the shell steps. Choosing the implementation
   is form 3, three keys of `.spoolway/companion.env`; the form is the contract behind them, which
   several implementations fill. With none of the keys set, the tracker is GitHub through `gh`.

## `.spoolway/companion.env`

A tracked file at the root of the consumer's checkout. It holds no secrets: anything private stays
in the environment of the machine that runs the dispatcher.

How the shipped `lib.sh` reads a key (`companion_env <KEY> [<default>]`):

- An environment variable of that name wins, but only when it is set **and not empty**. When the
  file sets another value, one line on standard error names the variable and the file, never
  either value; standard output holds the value alone.
- Otherwise the **last** line starting `KEY=` in the file gives the value: the text after the
  first `=`, with a trailing carriage return and trailing blanks taken off, then one pair of
  surrounding single or double quotes. Quote a value whose trailing blank matters.
- The file is read with `grep` and never sourced: nothing in it runs, and nothing is expanded
  (`$HOME` stays the four characters `$HOME`). A consumer's own script may expand a value it reads.
- `COMPANION_ENV_FILE` names another file than `<checkout root>/.spoolway/companion.env`. It
  **replaces** the tracked file: `companion_env` opens the one file and never reads the other, so
  a key left out of the named file is unset whatever the tracked file says. The named file must hold
  every key the machine needs, the tracked ones copied in. The variable itself is read from the
  environment only, never from a `COMPANION_ENV_FILE=` line of either file.
- With neither variable nor line, the caller's default is used, or nothing. What "nothing" means
  is the key's own, in the table below: some steps pass at once, some fall back to the run's own
  repository, none falls back to a repository or path the companion names.

The `pin-drift` hook has its own, smaller reader. For `PIN_DRIFT_PROTECTED`: the environment variable
when not empty, else the last `PIN_DRIFT_PROTECTED=` line of `.spoolway/companion.env` in the project
directory, trailing blanks, a leading `./` and a trailing `/` taken off. It does not follow
`COMPANION_ENV_FILE` and does not strip quotes, so write that value unquoted.

The hook's escape hatch, `SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false`, is read from the
project's `.spoolway/companion.env` alone: it does not follow `COMPANION_ENV_FILE`. The environment variable of that name no longer opens it, since a dispatcher
or a terminal server started long ago can carry a value the person has since removed; a session
that carries it is told that it is ignored. A lane whose branch carries an older lock takes the
line in that branch's file. An install that is merely newer is always a warning, never a deny.
Any other value, or none, denies.

### Keys the shipped scripts read

| Key | Read by | Meaning | Without it |
|---|---|---|---|
| `PAGES_DIR` | `pins.sh`, the prompts | the directory of pages that cite code and carry drift pins, relative to the root | no page step runs; every `pins.sh` mode says so and passes at once |
| `PAGES_GATE` | `pins.sh` | the command that reports stale pages ([Pages](#pages)) | `scripts/spoolway/stale-pages.sh` |
| `PAGES_LOG` | `pins.sh` | the log a page compile appends to | none: no check that a recompiled page was compiled, not edited by hand |
| `PAGES_COMPILE_PATTERN` | `pins.sh` | the `sed` pattern that, at the start of a log line the branch added, precedes the compiled page names | `## \[[0-9-]*\] compile \| ` (quote it in the file: it ends in a blank) |
| `PAGES_COMMIT_PREFIX` | `pins.sh` | the subject prefix of the pin commit | `docs(pages):` |
| `PIN_DRIFT_PROTECTED` | `hooks/pin-drift` | the path under which `Write` and `Edit` are denied while the installed plugin does not match `.spoolway/plugin.lock` (its version is older than the lock's, or the two cannot be ordered) | no denial; the drift warning still shows |
| `SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK` | `hooks/pin-drift` | `false` turns the deny of an older or undecidable install into a warning; read from the tracked file only | the deny stands |
| `RUN_REPORT_REPO` | `run-report.sh`, the Feeding-back intake (through `run-report.sh repo`) | for run reports only, no other kind of feedback: the report repository, named `[HOST/]OWNER/REPO` as `gh --repo` takes it (a name, not a path or a URL), that run reports are filed in and read from | the run repository, as `gh` reads it from the checkout (`SPOOLWAY_REPO` when set); the step fails when `gh` cannot tell. on GitHub, `run-report.sh file` refuses a repository that has no `run-report` label before it creates anything. With `TRACKER_PROVIDER` nothing is checked first: a tracker with a catalogue of labels refuses it at `create-item`, and one whose labels are free-form tags applies the label, so the report is created there |
| `OWNER_LANGUAGE` | the prompts that ask the owner (`developing-dod`, `architecting-chart`, `architecting-resolve`, `materializing-grill`, `feeding-back-architecture`) and the `pr-prune` skill | the language and regional variety a lane writes its questions in, as plain words; issues, comments, pull requests and code stay in English | `Spanish from Spain, with no Rioplatense forms` |
| `FINDINGS_REPO` | `findings.sh` | the repository, named `[HOST/]OWNER/REPO` as above, that holds the open "Weekly digest" issue | the run repository, as above; the step refuses when `gh` cannot tell |
| `DEVELOPING_PIPELINE` | `materializing-drafts.sh` | the consumer's name for the Developing pipeline it takes in `.spoolway/types.subset`; a draft whose `pipeline:` is another name is refused | `developing` |
| `TRACKER_SLOT` | the lane prompts, per the slot contract | the Markdown file that maps each tracker operation to a call ([Tracker slot](#tracker-slot)), a path relative to the root or absolute | GitHub through `gh` |
| `TRACKER_MCP_PREFIX` | the lane prompts, through the slot file | the prefix of the tool names of the installed MCP server, written `${TRACKER_MCP_PREFIX}` in the slot file and never in it as a value | no prefix; a slot entry that needs one blocks the lane |
| `TRACKER_PROVIDER` | `tracker.sh`, per the slot contract | the command that serves the tracker operations to the shell steps, called `<command> <operation-id> <args...>` like `PAGES_GATE` | GitHub through `gh` |

The `PAGES_*` keys other than `PAGES_DIR` matter only once `PAGES_DIR` is set.

The three `TRACKER_*` keys are two seams: `TRACKER_SLOT` with `TRACKER_MCP_PREFIX` serves the lanes,
`TRACKER_PROVIDER` the shell steps. Each is chosen on its own, and one left unset stays on GitHub,
so a consumer on another tracker sets both. They are often private (a path outside the repository,
the prefix of a server installed on one machine): put them in the file `COMPANION_ENV_FILE` names,
which holds every key of the machine (see above), not in the tracked file.

`CI_WAIT_SECONDS` (default 2100) and `CI_POLL_SECONDS` (default 30) tune the `ci` step's wait. They
are read from the environment only, not from `companion.env`; keep the `ci` step's `timeout:` above
the first.

### Keys a consumer adds for its own scripts

A consumer may add any key its own scripts read, with the same reader: source `lib.sh` and call
`companion_env MY_KEY`. The companion ignores keys it does not know. Typical ones: the repository
Materializing opens tickets in when it is not the run's own. The `extra-*` templates setup writes
read two: `EXTRA_REPOS`, the extra repositories, and `EXTRA_WORKTREE_ROOT`, the root their
worktrees are cut under ([multi-repo.md](multi-repo.md#the-companions-templates)); setup writes
both for a multi-repo, and with `EXTRA_REPOS` unset those scripts behave as a mono-repo's. When such a script cannot work without its key, it fails
with a line starting `ENVIRONMENT:` naming the key, rather than guessing a value: that way the task
blocks with a reason a person can act on.

## Consumer scripts behind the steps

Every one of these lives at `scripts/spoolway/<name>.sh` in the consumer, is executable, and is
the consumer's: the companion never writes or updates it.

### What every step script must do

- **Exit status.** Exit 0 passes the step. Anything else fails it, and a failure goes where the
  pipeline says: `checks` back to `implement`, `drafts` back to `tickets`, `gates` back to
  `document`. Every other step listed here has no `on_fail`, so a failure parks the task on
  `blocked` for a person (or, in an unattended run, the unblocker).
- **`ENVIRONMENT:` lines.** A failure that is not the code's fault (a missing tool, a missing key,
  no network) is reported on stderr in a line starting `ENVIRONMENT:`. The implementing and
  documenting lanes are told to block on such a line instead of trying to fix it, and the run
  report counts `checks` failures of this kind.
- **Arguments.** A step script takes only the arguments the pipeline passes. `lib.sh` has
  `no_arguments <step> "$@"`, which refuses any other.
- **Only inside its own step.** `own_step <step>` exits unless the task document's `stage:` is that
  step, so neither a lane nor a person runs a step's side effects by mistake. Call it after the
  arguments are read and before anything is written.
- **`skip_steps`.** A task may name steps in its `skip_steps` frontmatter list. A script whose step
  is named passes at once: `step_skipped "$SPOOLWAY_TASK_FILE" <step>`.
- **Environment.** spoolway runs a command step in the task's worktree with `SPOOLWAY_TASK_FILE`
  naming the task document. It does not hand a command step `SPOOLWAY_SCRATCH`; `task_scratch
  "$SPOOLWAY_TASK_FILE"` derives the task's scratch space, where the lanes leave their files. A
  lane resumed after a dispatcher restart, a reboot or a usage-limit stop has neither variable:
  the shipped `scripts/spoolway/lane-env.sh` infers them from the worktree path, and the plugin's
  `lane-env` hook writes them to `CLAUDE_ENV_FILE` before the prompt's first use.
- **`lib.sh`.** The shipped `scripts/spoolway/lib.sh` is meant to be sourced by consumer scripts:
  `companion_env`, `frontmatter_value`, `frontmatter_list`, `frontmatter_list_has`,
  `frontmatter_has_key`, `step_skipped`, `own_step`, `no_arguments`, `lane_root`, `lane_id`,
  `lane_task_file`, `lane_env`, `lane_scratch`, `require_scratch`, `task_scratch`, `task_base`,
  `task_starts_from`, `task_unchanged`, `branch_base`, `on_branch`, `open_pull_request`,
  `conventional_title`, `closing_keywords`, `strip_ai_trailer`, `issue_url` and `issue_repo`, and the
  tracker seam it carries: `tracker_parse_ref` (what a reference to an item is, for the tracker in
  use), `tracker_read_state` (an item's state), `tracker_resolve_container` (the container of the
  run), `tracker_item_exists`, `tracker_require` and `tracker_project_name`; they report through
  globals (`tracker_error`, `tracker_item_state`, `tracker_ref_container`, ...), so call them plain,
  never inside `$( )`. Its header comment on each says what it does.

### Developing

| Script | When it runs | What the consumer provides | Without anything to do |
|---|---|---|---|
| `extra-worktree.sh` | first step | a worktree on the task's branch name in each extra repository `repos` names | pass at once; see [multi-repo.md](multi-repo.md) |
| `checks.sh` | after `implement` | the repository's checks, the same commands its CI runs on a pull request, in the task's worktree; with pages, also `pins.sh check` | required: a repository with no checks still has to say so in a script that passes |
| `extra-handover.sh` | after `review`, before `handover` | push the branch and open the pull request in each extra repository, and wait for what must be green first, within the step's `timeout` (45m, the `ci` step's) | pass at once |
| `handover.sh` | after `extra-handover` | squash, push and open the task's pull request (typically `spoolway stack`), with no AI attribution and no closing keyword in its body; fail when no pull request is open afterwards | required |
| `extra-cleanup.sh` | after `report`, before `collect` | remove the extra worktrees once their branches are on the remote; leave alone a worktree with unpushed work, and still pass | pass at once |

The companion's own `scripts/spoolway/checks.sh` and `handover.sh` are worked examples of both
required scripts. Its own `handover.sh` also refuses a title that is not Conventional Commits and a
body with a closing keyword before anything is pushed, takes spoolway's attribution trailer off the
pull request body, and renders the task's `requires:` as a `## Waits on` section.

The shipped steps `pin` (`pins.sh pin`), `ci` (`ci.sh`), `signals` (`run-report.sh`) and `collect`
(`collect.sh`) need nothing from the consumer beyond the keys above.

### Materializing

The five `materializing-*` scripts ship with the Materializing pipeline in
`claude-plugin/spoolway/types/scripts/spoolway/`, so a consumer that takes the pipeline through
`/spoolway-companion:spoolway-types` has them without writing any. Each exchanges files with a
lane through the task's scratch space; the formats below are what the shipped prompts write and
read. `materializing-gates.sh` reads the consumer's `MATERIALIZING_GATES` and
`MATERIALIZING_ALLOWED`, and `materializing-drafts.sh` its `DEVELOPING_PIPELINE`, all in
`.spoolway/companion.env` ([README](../README.md)).

| Script | Step | Reads | Writes | Fails to |
|---|---|---|---|---|
| `materializing-bind.sh` | `bind` | the task document | nothing | blocked |
| `materializing-backing.sh` | `backing` | `recall.candidates.md` | `recall.md`, `recall.dropped.md` | blocked |
| `materializing-drafts.sh` | `drafts` | `tickets.md`, `drafts/<id>.md`, `breakdown.md` | the drafts into the project's `pending/`, all or none; on failure `drafts.problems.md` | `tickets` |
| `materializing-gates.sh` | `gates` | the branch | on failure `gates.problems.md` | `document` |
| `materializing-handover.sh handover` | `handover` | the branch | the pull request | blocked |
| `materializing-handover.sh pin` | `pin` | the branch | the pin commit | blocked |

- **`bind`** refuses a task that is not bound by `ticket:` to an open issue, or that lacks
  `close_on_merge: false`. A spec outlives the task that cuts it, and spoolway validates no
  pass-through key at queue time, so this is where a mis-queued task stops before any lane spends
  anything.
- **`backing`** is the gate between session history and the interview. The `recall` lane writes
  one candidate per line:

  ```text
  - <the claim, one sentence> | wiki: <page id> | ref: <#N, owner/repo#N, an issue URL, or path[:line]>
  ```

  `wiki:` is a page file name without `.md` under `PAGES_DIR`; `ref:` takes several references
  separated by commas. The script admits a candidate only when the repository backs it (for
  instance, the page exists and at least one reference is a real issue or a tracked file that is
  not itself a page), writes the admitted lines to `recall.md`, which the grill reads, and the
  others with their reason to `recall.dropped.md`. It passes whatever it admits, none included. A
  consumer without pages decides its own backing rule and says so in the script.
- **`drafts`** checks what the `tickets` lane left and copies it into `pending/`. `tickets.md` has
  one line per ticket opened:

  ```text
  - <issue URL> | draft: <task id>
  - <issue URL> | draft: none
  ```

  and `drafts/<task id>.md` holds one Developing task document per `draft: <task id>` line.
  `draft: none` is for a ticket another project dispatches. Worth checking, as a minimum: each
  ticket once and never the spec itself; a draft for every ticket of this project; each draft
  bound by `ticket:` to its ticket's full URL, on the consumer's developing pipeline
  (`DEVELOPING_PIPELINE` in `.spoolway/companion.env`, default `developing`), with `base:`, a
  Conventional Commits title, no `close_on_merge` and no closing keyword; its title and `repos`
  matching the ticket's line in the grill's `breakdown.md`; and `spoolway task contract --from
  <dir>` accepting the set. The shipped script also refuses contradictory acceptance criteria. A
  criterion is machine-checkable when it names a path in backticks and pins backtick-quoted
  `key: value` facts to it; two criteria may not pin one key of one path to different values, and
  a pinned task document (a path with both `id:` and `pipeline:`) must be one `spoolway task
  contract` accepts. The check lives in the cut, not in a separate spec pass: the drafts are in
  hand there, and a refused draft never reaches a lane. It never queues anything. What it refuses goes to `drafts.problems.md`,
  which the lane reads when it is sent back.
- **`gates`** runs the repository's own gates on what `document` wrote, plus guards no gate sees
  from the tree alone (nothing changed outside where decisions and terms are recorded; no lane
  moved a drift pin). With pages, it runs `pins.sh check all`. What failed goes to
  `gates.problems.md`. The `document` lane runs `materializing-gates.sh preview` before it reports:
  the same checks, reported, with nothing written. The pipeline file never passes `preview`.
- **`handover` and `pin`** are one script with two modes, because a run that decided nothing to
  document has an empty diff: both modes then pass at once. Otherwise `handover` runs
  `scripts/spoolway/handover.sh` and `pin` runs `scripts/spoolway/pins.sh pin all`.

The Materializing prompts also read `docs/agents/projects.md` ([below](#docsagentsprojectsmd)).

### Pages

A consumer that keeps pages of prose citing its code (a wiki, design notes) sets `PAGES_DIR`, and
the pipelines then make every run answer for the pages its change made stale. `pins.sh` has three
modes:

- `pins.sh status`: what the gate says about this branch, and what the record says. Always exits
  0; a lane runs it to see what it owes.
- `pins.sh check`: the same, failing unless every red page is declared `holds` in the record at a
  commit its cited paths have not changed since. The consumer's `checks.sh` calls it.
- `pins.sh pin`: the `pin` step after `handover`. One commit that moves `verified_commit` to the
  squashed commit and `verified:` to the day on the pages declared `holds`, and changes nothing
  else, then a plain push.

A second argument `all` runs the full gate instead of the branch's scope: Materializing uses
`check all` and `pin all`, and its `pin` fails unless the full gate ends green.

`PAGES_GATE` is the consumer's command. `pins.sh` runs it in records mode, with
`STALE_PAGES_RECORDS=1` in the environment (`STALE_PAGES_SCOPE=branch`, or unset for the full gate,
and `STALE_PAGES_BASE` the commit to compare against). It prints one record per page, one line of
tab-separated fields, and a closing `=== GREEN` or `=== RED` line:

```text
<slug>\t<pin>\t<pin-in-history>\t<deleted>\t<changed>\t<owed-by>\t<compile-proof>
```

Each `\t` is a literal tab. The fields are:

- `slug` — the page file name without `.md`.
- `pin` — the page's 40-hex pin, or empty.
- `pin-in-history` — `true` or `false`: whether the pin is an ancestor of HEAD. A pin that is not
  is a field, never a cited path.
- `deleted`, `changed` — the cited paths deleted or changed since the pin, `;`-separated, empty
  when none.
- `owed-by` — `branch` (this branch made the page stale), `base` (only the base carries it:
  reported, never blocking) or `none` (not stale). A record is RED when `owed-by` is `branch` or
  `base`, GREEN when it is `none`.
- `compile-proof` — `yes`, `no` or `n/a`.

The closing line and the exit code answer for the branch: the gate exits 1 (`=== RED`) when a record
is owed by `branch`, and 0 (`=== GREEN`) when its red records are all owed by `base`. `pins.sh pin`
runs the gate again after moving the pins and fails on a non-zero exit. It never moves the pin of a
page owed by `base`.

A consumer with pages may take the shipped `scripts/spoolway/stale-pages.sh` as its `PAGES_GATE`,
the default a consumer may take: it reads `PAGES_DIR`, speaks the record contract above, and names
no project, product or repository. A consumer without a wiki names
`scripts/spoolway/stale-pages-stub.sh` as `PAGES_GATE`: it answers the records mode with an empty
page set and GREEN. The record the lanes write is `stale-pages.md` in the task's scratch space, one
line per page:

```text
<page slug> | holds | <commit the page was read at> | <why the page still says what the code does>
<page slug> | no-longer-holds | <commit> | <what the page says that the change made false>
```

The prompts' page-writing text runs only when `PAGES_DIR` is set; without it no lane writes a
page. A page write path such as llm-wiki is an optional dependency.

### Tracker slot

The issues a pipeline reads and changes are reached through neutral operations, and a tracker other
than GitHub implements them in two places: a slot file for the lanes (`TRACKER_SLOT`,
`TRACKER_MCP_PREFIX`) and a provider command for the shell steps (`TRACKER_PROVIDER`). The operation
ids, what each takes and answers, the calling convention and exit statuses of a provider, the
format of a slot file and the open problems an implementation must declare instead of assuming are
all in [tracker-slot.md](tracker-slot.md). Pull requests and CI are outside it: the `gh repo view` in
`merge.sh` deliberately names the code repository, the one the pull requests are in, and is never
the tracker's container, which a provider names for itself.

With `TRACKER_SLOT` empty the lanes read the default slot the types ship, `.spoolway/tracker-slots/github.md`,
which maps every operation to the `gh` command the prompts always used. A slot of another tracker
complements `docs/agents/issue-tracker.md` and `docs/agents/triage-labels.md` and replaces neither:
those documents say what an operation means, the slot says which call performs it.

A slot for a tracker other than GitHub is a template under `claude-plugin/templates/tracker-slots/`,
copied once like the other templates: the consumer copies it to
`.spoolway/tracker-slots/<name>.md`, edits it, owns it, and names it in `TRACKER_SLOT`. The types
never write that file, and nothing updates the copy: `setup.sh bump` prints a diff when the template
it was copied from changes, and `setup.sh detect` lists the copy as present once there is one
(`setup apply` copies none of these, and `detect` does not call one missing, since a slot is the
consumer's choice). The
companion ships one: `azure-devops-remote-mcp.md`, for the
[remote Azure DevOps MCP server](https://learn.microsoft.com/en-us/azure/devops/mcp-server/remote-mcp-server?view=azure-devops),
which serves Azure DevOps Services only, authenticates with Microsoft Entra ID, and documents no
parameters, so every argument it passes is marked unverified and every declaration stays at its least
verified value until a consumer measures it. Its body operations go through `issue-body.sh` and a
provider (`TRACKER_PROVIDER`): a consumer with that slot and no provider can edit no body. Its
operations that no documented tool serves are `unsupported` in it.

## Pass-through frontmatter keys

spoolway's own keys are listed by `spoolway task contract`. These are the companion's, which
spoolway keeps verbatim and never validates:

| Key | Read by | Meaning |
|---|---|---|
| `repos` | the `extra-*` scripts, the Developing prompts, `materializing-drafts.sh` | the repositories the task changes; opaque to the companion ([multi-repo.md](multi-repo.md)) |
| `skip_steps` | every step script and prompt | steps that pass at once for this task. `collect` is never skipped |
| `implementer` | the `implement` and `implement-spec` prompts | which of the two builds the task; the other passes at once |
| `requires` | `handover.sh` | what the task waits on in another project, rendered as `## Waits on` in the pull request body |
| `close_on_merge` | the `github.sh` hook, `materializing-bind.sh` | `false` keeps the bound issue open when the pull request merges (a spec) |

A consumer's own script may read further keys of its own the same way (`frontmatter_value`,
`frontmatter_list`).

## `docs/agents/projects.md`

The project catalogue, read by the Developing and Materializing prompts in place of any list the
companion could carry. Without the file, the project is the repository itself: tickets open in it,
and `repos` names nothing else. With it, it holds:

- **The projects**: one row per project, with its repository, which queue dispatches its tasks
  (this one, this one as an extra repository of a task, or its own), and what it is.
- **The rule for `repos`**: which repository a ticket names when it changes what, and what the
  `extra-*` steps then do for it.
- **Where the extra worktrees live**, so the implementing and reviewing lanes edit each extra
  repository in its worktree and nowhere else.
- **Private repositories**: any feedback or other repository no lane may open an issue in, read
  for a ticket, or copy from.

The Materializing `tickets` lane opens each ticket in the repository of the project that will
dispatch it, as this file says, and leaves `draft: none` for a project dispatched elsewhere.

## `.spoolway/types.subset`

A consumer that runs only some of the pipelines lists the consumer paths it takes, one per line
(`#` starts a comment; blank lines are ignored). `types.sh write` then writes, locks and deletes
only those paths, and refuses a path the shipped manifest does not list. A path the previous lock
listed and the subset no longer names is deleted.

Nothing is pulled in for you: a pipeline's prompts, its task template and every shipped script its
steps run (`lib.sh` always, then `ci.sh`, `collect.sh`, `dod.sh`, `pins.sh`, `run-report.sh`,
`feeding-back.sh`, `findings.sh` as the steps name them) must each be listed. So must the helper
scripts those call: `tracker.sh` for `merge.sh`, `findings.sh`, `run-report.sh`, `dod.sh`,
`feeding-back.sh` and `issue-body.sh`, and `issue-body.sh` for the lanes that read or write an issue
body. A script that sources `tracker.sh` and finds it missing stops, naming the file and this
file; the `materializing-*` scripts need only `lib.sh`, which carries the part of the tracker
module they use. `spoolway pipeline check` reports a step whose script or prompt is missing. Without the file, every path is taken.
The file is the consumer's: `types.sh` never writes it. The setup skill writes it when it is
missing, and on a bump or `apply` it appends every path the consumer's pipelines make it take and
the file lacks (the shipped helper scripts a later revision added), keeping the file's own lines
and comments. The companion's own `.spoolway/types.subset` is a worked example.

## The missing-plugin hook

`.claude/hooks/missing-plugin.sh` is a template under `claude-plugin/templates/claude/hooks/`.
The consumer copies it once and registers it by hand as a `SessionStart` hook in
`.claude/settings.json`; `setup apply` neither copies nor registers it. It reads `enabledPlugins`
in `.claude/settings.json` (a `false` in `.claude/settings.local.json` turns a plugin off), the
user's `installed_plugins.json`, and the `github` pointer of the marketplace for the
`claude plugin marketplace add` command it prints. It writes nothing and never blocks the
session. Without it, nothing tells a person that a plugin the project enables is not installed on
their machine: a missing plugin cannot ship the hook that would report it.

## The issue-tracking hook

`.spoolway/hooks/github.sh` and `.github/workflows/spoolway-issues.yml` are templates under
`claude-plugin/templates/`, copied once. See [issue-tracking.md](issue-tracking.md).
