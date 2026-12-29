# The setup skill

`/spoolway-companion:setup` is started by a person in the consumer's checkout. Its mechanical half
is `claude-plugin/skills/setup/setup.sh` (`detect`, `plan`, `apply`, `labels`, `shared-dir`, `bump`,
`memex`, `prune`), tested by
`tests/spoolway-setup.test.sh` (`shared-dir` and the update road's reads by
`tests/spoolway-update.test.sh`). A consumer can still do the same by hand from
[extension-points.md](extension-points.md), [multi-repo.md](multi-repo.md) and
[issue-tracking.md](issue-tracking.md).

The setup skill writes the consumer side of every extension point into a repository, moves an
installed consumer to a newer companion revision, and reviews the move of spoolway itself to another release. One
skill does all three: there is one entry point whether the repository is new to the companion,
already on it, or about to change its spoolway binary.

## What it detects

It reads what is there file by file and key by key; it keeps no marker of its own. A file that
exists is the consumer's: the skill only adds the keys and entries it lacks and never changes a
value already set. A new consumer's `.claude/settings.json` gains two things, each only when
missing: the github pointer to the catalogue (`extraKnownMarketplaces.spoolway-companion`, source
`github`, repo `theTestTube/spoolway-companion`, no plugin list, no `ref` or `sha`) and the
`enabledPlugins` id. An older inline `spoolway-companion` entry is reported and left as it is.
Nothing else in `.claude/settings.json` changes, and a bump never edits it. It never writes a path
`plugin.lock` lists; those go through `types.sh write`.

A repository still on an older plugin is detected and left alone: moving it over is the work of
its own cut-over, not of setup.

## The interview

It asks, in order, one topic at a time, proposing an answer from what it found:

1. **Topology**: which repositories the project spans, and what `repos` means in its tasks
   ([multi-repo.md](multi-repo.md)).
2. **Pipelines**: which ones the repository runs, written to `.spoolway/types.subset`.
3. **Issue tracking**: whether to copy the `github.sh` hook and the workflow, which labels to
   create, and the `[issue_tracking]` keys ([issue-tracking.md](issue-tracking.md)). It checks that
   the repository has `docs/agents/issue-tracker.md` and `docs/agents/triage-labels.md`, and offers
   the skill that writes them when it does not.
4. **Destinations**: `RUN_REPORT_REPO`, `FINDINGS_REPO`, and the repository Materializing opens
   tickets in. A private destination stays out of the tracked file, in the dispatcher machine's
   environment. `RUN_REPORT_REPO` is for run reports only, and its repository must have the
   `run-report` label.
5. **Pages**: the `PAGES_*` keys, and whether to install a page write path such as llm-wiki.
6. **Scripts**: `checks.sh` (with the commands the user's CI runs), `handover.sh` and the
   `extra-*` scripts, each written from a template as a starting point for the consumer to finish.
   The `extra-*` templates serve both topologies: for a multi-repo, setup also writes the
   `extra_repos` and `worktree_root` answers into `.spoolway/companion.env` as `EXTRA_REPOS` and
   `EXTRA_WORKTREE_ROOT`, which they read ([multi-repo.md](multi-repo.md#the-companions-templates)).
   With Materializing taken, the types write its five `materializing-*` scripts.

7. **Memex upkeep**: whether and when `memex index` runs to keep the memory index's vectors
   current (`none`, `hourly`, or `boot`, one pass 3 minutes after the user session starts), and
   the value of `auto_index_on_search`. See [Memex upkeep](#memex-upkeep).

Then it shows a summary of every file and key it will write, and writes nothing until the user
confirms. It creates only the labels that are missing, and leaves its files uncommitted on a
branch for the user to review. It never commits, pushes or opens a pull request; only a
[bump](#a-version-bump) does.

Once the files are written it asks about [the shared folder](#the-shared-folder).

## Memex upkeep

Like [the shared folder](#the-shared-folder), this part is the machine's, not the checkout's: `setup.sh memex plan` and
`setup.sh memex apply` write memex's `~/.memex/config.toml` and the user's systemd timer, and none
of it shows in `git status` or the pull request. The same rule holds: it adds what is missing,
reports a differing value and keeps it, and it never removes a timer. Answers are the lower-case
keys `memex_schedule` and `memex_auto_index_on_search`.

- **Schedule.** `hourly` and `boot` install the timer through `memex daemon enable --interval 3600`
  and a resource-limits drop-in; `boot` adds a timer drop-in that replaces the hourly trigger with
  `OnStartupSec=3min`. Installing the timer starts it, so one pass runs right away. Each pass loads
  the embedding model (about 3 GB of RAM for under a minute with the default model), which is why
  `boot` is the recommended answer on a memory-tight machine. A timer runs plain `memex index`, so
  setup also turns `embeddings` on. An index with fewer than 1000 vectors gets no timer: its first
  pass is a full backfill that the limits would throttle, so setup asks for it by hand first.
- **`auto_index_on_search`.** With `true`, every search re-scans the history and indexes what is
  new; with `false` a search only reads. The default follows the schedule: `false` when a timer
  exists, because the timer is then the one writer (memex's own `daemon enable` adds the same
  value, with the note "Background indexing handles freshness; avoid duplicate scan work during
  search"), and `true` when nothing is scheduled, because nothing else would refresh the index. The
  cost of `false` with `boot` is that a search can miss the current session's work until the next
  login or a manual `memex index`.

## The shared folder

spoolway 0.21.0 added `[shared]`: with `dir` set, a publish copies the spend ledger as CSV, every
finished task file (whole, with its lane text and absolute paths) and the problem log into that
folder, and a running dispatcher publishes when it starts and then every `publish_every`. After a
first install, and after a spoolway update once the person has installed the new binary, the skill
reads the effective value with `setup.sh shared-dir <checkout>`. A value already set is reported
and kept. On a blank one it says what a publish writes, asks for the folder, shows
`spoolway config override --set 'shared.dir=<folder>'` and runs it only on the person's yes. A
spoolway older than 0.21.0 skips the question and says why; a project `spoolway init` has not set
up gets the command as a `to do:` line.

This is the one override the skill writes: every other override is the person's. The folder is a
path on one machine, so it goes in the override layer, never in the tracked `config.toml`, and the
skill writes no folder of its own.

## The user-scope install

The companion is installed by the person, once per machine, at user scope: one copy serves every
checkout and worktree, and a project only enables it. `apply` checks the user-scope install record
and, when there is none, prints the two commands and takes no types until it exists:

```bash
claude plugin marketplace add theTestTube/spoolway-companion --scope user
claude plugin install spoolway-companion@spoolway-companion --scope user
```

Restart Claude Code, run setup again, and it takes the types at the installed revision into
`.spoolway/plugin.lock`, recording the plugin's monotonic version beside the revision. The
revision is every merge to `main`; the lock is the only place a consumer records which one it
took. The `pin-drift` hook asks the pin-verdict module whether the installed plugin matches, is
newer than or is older than the lock, by that version: an install ahead of the lock warns and names
`setup.sh bump` as a pull request in the consumer, an install behind keeps the user-scope update
commands and denies writes under `PIN_DRIFT_PROTECTED`, and a lock with no `version` line (or no
orderable user-scope record) is undecidable and names `setup bump` too. A later merge that ships
the same types still has a newer version, but only warns; `setup.sh bump` says "nothing to bump"
for it because the retake would move only the lock's revision.

A plugin that is not installed cannot report itself, so a consumer owns a SessionStart hook that
does: copy `claude-plugin/templates/claude/hooks/missing-plugin.sh` to
`.claude/hooks/missing-plugin.sh` and register it as its header shows. It names every plugin the
project enables that has no install record and prints the commands above for it.

## Stale project records

Claude Code adds a `scope: "project"` record to `$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json`
the first time a session starts in a directory whose `.claude/settings.json` enables the plugin. It
never removes that record when the directory goes away, and every spoolway lane is a new worktree,
so a machine that runs lanes gathers one record per lane per enabled plugin. `claude plugin list`
then shows the plugin many times, and the pin-drift diagnosis has to pick which copy counts.
Removing `enabledPlugins` from a consumer would stop it but break enablement on a fresh clone, so
the records are expected under the catalogue model, not a misconfiguration.

`setup.sh prune` clears them. It keeps one user-scope record per plugin and, for a plugin with no
user-scope record, keeps a project record only while its `projectPath` still exists. It writes a
timestamped backup (`installed_plugins.json.bak-prune-<timestamp>`) before any change, writes the
result through a temporary file and a rename, and refuses, writing nothing, when the result would
leave a plugin with no record at all. `--dry-run` lists what it would drop and leaves the file
byte-identical. It never reads or edits a `.claude/settings.json`.

Run it by hand when `claude plugin list` shows more than one copy of a plugin, or after a batch of
lanes has finished. To run it without thinking about it, name `setup.sh prune` in a closing hook the
lane runs after its worktree is removed (the dispatcher's closing command) or as an optional step in
a pipeline's closing command. A Claude Code process can rewrite the file at the same time, which is
why the backup and the atomic write are the safety of the change: the worst case is a lost pass, not
a lost registry.

## A version bump

On a repository already on the companion, `setup.sh bump` runs `claude plugin marketplace update
spoolway-companion` and `claude plugin update spoolway-companion@spoolway-companion --scope user`,
then cuts a worktree of its own from origin's default branch, under the git directory. It never
switches the branch of the checkout it ran in: a spoolway task worktree keeps its task branch. In
that worktree it takes the types and the lock again with `types.sh write` at the revision the
update installed, writes any file and key the new version adds, and prints a diff for each copied
template the new version changed, which it does not apply
([issue-tracking.md](issue-tracking.md#keeping-the-templates-current)). It takes no revision: the
update brings the newest `main`. It never edits `.claude/settings.json`, so the file is
byte-identical before and after, and an inline entry it finds there is reported and left. A bump
with no changes creates no branch.

With changes, the bump commits on `spoolway-companion-<rev>` and then leaves nothing behind:

- **Pages.** When `.spoolway/companion.env` names `PAGES_DIR`, `setup.sh pages <checkout>` asks the
  consumer's `PAGES_GATE` (records mode, default `scripts/spoolway/stale-pages.sh`) which pages
  are red, with the `git diff <pin> -- <paths>` to read. The skill reads each against its page;
  `setup.sh pin-pages <checkout> <slug>...` moves the pin of those that still hold (one commit,
  `verified_commit` and `verified:` alone), and a page that no longer holds is recompiled through the
  consumer's own write path (`PAGES_LOG`, `PAGES_COMPILE_PATTERN`, `PAGES_COMMIT_PREFIX`).
- **Pull request.** `setup.sh bump-pr <checkout>` pushes the branch and opens the pull request once
  every page is green. The skill does not merge it: it waits until the person merges or closes it.
- **Cleanup.** `setup.sh bump-finish <checkout>` refuses while the pull request is open; once it is
  merged or closed it deletes the remote branch, the local branch and the bump's checkout.

Restart Claude Code afterwards.

## A spoolway update

Started as `/spoolway-companion:setup spoolway` (the latest release) or `/spoolway-companion:setup
<version>`. It writes nothing outside `./.scratch/` but
[the shared folder](#the-shared-folder) override, on the person's yes; the checkout's files, the
binary, the dispatcher and the queue stay as they are until the person acts.

1. **Review the gap.** The installed release (the As-Is) against the target (the To-Be), forward or
   back, with the notes of every release between them and `docs/migrations.md` read at the tag, never
   at the default branch. Going back, it is read at the installed tag as well, since only that tag
   documents what the undone release changed.
2. **Probe.** On the person's word it downloads the To-Be binary into `./.scratch/`, checks its
   hash and installs nothing. It runs `sync --dry-run`, `pipeline check`, `doctor --no-live` and the
   checkout's own gates and tests under both binaries, and separates new failures from pre-existing
   ones.
3. **Map.** Each breaking change of the gap is matched to the checkout's files and reported as a
   hit or no hit with its evidence, classed **before** (the fix also works under the installed
   binary) or **after** (it needs the new one). Queued tasks, machine-local files `sync` would write
   and active overrides are accounted for.
4. **Propose runs.** When the gap is not empty it drafts Developing, Materializing, Architecting or
   Feeding-back runs from the checkout's own task templates, checks them with `task contract --from`,
   and queues or opens nothing without the person's word. The rule that picks the run is in
   `update-runs.md` beside the skill.
5. **Hand over.** Installing the binary, restarting the dispatcher, taking the `sync` and
   `dispatch reload` are the person's and are named as `to do:` lines in order. Once the new binary
   is installed, it takes [the shared folder](#the-shared-folder) for each confirmed consumer.

A rollback is a flight forward: running processes and tracked files already hold what the newer
binary wrote. The skill lists every task queued or started under the installed release with what
its unqueue destroys, salvages the work first, proposes the unqueue, and goes no further unless the
person writes an opt-in that names the target release (`update-rollback.md`). What earlier gaps
hit, each with the command that shows whether it holds again, is in `update-gotchas.md`.
