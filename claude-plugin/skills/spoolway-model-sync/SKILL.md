---
name: spoolway-model-sync
argument-hint: "--model <family> --target <version> [--source <version>] [--instances <name|path>,...] [--sync-running]"
disable-model-invocation: true
---

# spoolway-model-sync

Moves one model family (`--model opus`) to a version (`--target 5.6`, higher or lower than today's) in the pipeline types, then in the consumers that take them. `--source` limits the move to one version; without it every version of the family moves. Several families in one request are several `--model`/`--target` pairs: run each script call once per pair, and keep one pull request and one task per consumer.

The types have one **source**, `claude-plugin/spoolway/types/` in the companion. Every `.spoolway/pipelines/` file `plugin.lock` lists is a **take** of it, the companion's own included: it changes only through `types.sh write`, at a revision the source has already merged. So the order is source, merge, install, take.

`<base>` is this skill's base directory. Every spoolway call is `timeout <n> spoolway … < /dev/null`.

## 1. Check the target

Run `claude -p "Reply OK" --model claude-<family>-<target> < /dev/null` and `timeout 60 spoolway models < /dev/null`. Read the target's migration guide for what changes at the same `effort:`, since the steps keep theirs.

Done when the target has answered. If it has not, stop: nothing is written for a model this machine cannot run.

## 2. Move the source

1. From a branch of a companion checkout cut from its up-to-date default branch: `bash <base>/model-sync.sh apply --model … --target … [--source …]`. It rewrites the pipelines, raises each moved file's `version:` once per pull request and regenerates `types.manifest`.
2. Settle every `left` line: an assertion about today's pipelines follows the move, its `version:` literals too; a recorded incident, an example price table or an archived source keeps its old id.
3. Compare the new `version:` lines with every open pull request that edits the same pipeline. Two changes that raise a file to the same number merge without a conflict and leave one version with two contents: raise this one past it.
4. Run every test, commit, push and open the pull request.

Done when the tests pass, a second `apply` prints `nothing`, and the pull request is open. Without `--instances` the skill ends here.

## 3. Draft one task per consumer

For each consumer, run `bash <base>/model-sync.sh instance … <name|path>`, then write the task from [take-task.md](take-task.md).

Done when every consumer has a draft that passes `task contract --from` and `queue add --dry-run`, or a stated reason it needs none.

## 4. Move what is running (`--sync-running` only)

It works before the source has merged, so do it now, not after the queue: read [sync-running.md](sync-running.md).

## 5. Queue

A lane that starts before the merge and the install finds nothing to take, and `requires:` holds only the merge step. So queue once all three hold:

- the source's pull request is merged;
- the user-scope install carries it: the `types.manifest` under the companion's user-scope `installPath` in `$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json` equals the merged one. Moving the install is the person's: `claude plugin marketplace update spoolway-companion`, then `claude plugin update spoolway-companion@spoolway-companion --scope user`;
- the person has said yes to the drafts, with each consumer's active overrides (`override list`) in front of them.

Then `timeout 60 spoolway -C <root> queue add --from <draft> < /dev/null` for each.

Done when `queue list` shows each task, or the person has the list of what is drafted, not queued, and what it waits on.

## 6. Hand over

Give the person, as `to do:` lines: `spoolway models refresh` when `spoolway models` shows the target as `unknown` or lacks it (its runs have no known cost until then); and in each consumer, once its task merges, `spoolway dispatch reload`, or a dispatcher restart when `unattended.blocked_*` changed.
