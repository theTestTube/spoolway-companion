# The task that takes a model move

Reached from step 3. One Developing task per consumer is enough: the decision is made and the change is bounded, so there is no spec for Materializing to cut and no question for Architecting. The one exception is a consumer whose own pipelines (`own .spoolway/pipelines/…`) need a different model per step: that is a question for the person before the draft.

Read `instance`'s output this way:

| Line | In the task |
|---|---|
| `pipeline` | the task's `pipeline:`, the consumer's own Developing variant |
| `base` | the task's `base:` |
| `taken` | arrives with the take; edited by hand it breaks the lock |
| `own` | the consumer's file: the task edits it when it states today's models (`blocked_model`, a doc, a page through the consumer's write path), and names it as staying when it records the past |
| `override` | the person's: the layer masks the take for that key until they drop it |

No `taken` and no `own` line to edit means no task.

Before writing, look for a take already in flight: a queued task, an open pull request or a `spoolway-companion-<rev>` branch that moves `plugin.lock`. One that will carry the source's merge replaces this task.

Write it from the consumer's `.spoolway/templates/tasks/developing.md` into `./.scratch/<issue>-<slug>/`, in a folder of its own per consumer. It needs an issue in `ticket:`: the issue hook refuses a task without one, and `review` and `dod` judge against its criteria. Opening an issue takes the person's yes. Put the source's pull request URL in `requires:`.

What the body has to say, beyond the template:

- **The take.** In the task's worktree, the lane runs `bash <installPath>/spoolway/types.sh write`, with the `installPath` of the user-scope record read when it runs. `setup.sh bump` opens a branch and a pull request of its own, so it stays out of a lane.
- **The precondition, first.** The installed `types.manifest` carries the target; when it does not, block and name the two update commands.
- **The drift gate.** Once the install moves, it is ahead of the consumer's lock until the take merges. Read the consumer's first step and the dispatcher's environment: when a drift check there refuses an install that is ahead, the lane stops before the take, and so does every other task that starts. Then the person takes the types first with `/spoolway-companion:setup bump`, and the task keeps only the consumer's `own` lines.
- **What rides along.** The take brings everything merged since the consumer's lock. Name that range (`git log <lock>..<merge> -- claude-plugin/spoolway/types`), so that the reviewer expects it. A consumer with a `types.subset` adds the paths that range newly ships and its taken prompts read, before the write: `types.sh` takes only what the file names.
- **Criteria:** the lock names a revision that contains the source's merge; no taken pipeline names the old id; the consumer's own lines listed by name hold the target; `pipeline check` passes; every page the take made stale is re-verified or recompiled.

Check with `timeout 60 spoolway -C <root> task contract --from <draft> < /dev/null`, then `queue add --from <draft> --dry-run`.
