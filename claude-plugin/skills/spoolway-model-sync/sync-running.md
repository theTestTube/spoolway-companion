# Moving the tasks already in the queue

Reached from step 4, with `--sync-running`. A task document names no model: a step's model comes from its pipeline when its lane starts. So there is no task to edit, and an unfinished task moves by a patch in the consumer's **override layer**, which works before the take has merged.

1. `bash <base>/model-sync.sh running … <name|path>` prints one `override` command per step, for the pipelines unfinished tasks use, and one `open` line per task past the queue. It runs none of them.
2. Show the commands and the layer they join (`override list`). On the person's yes, run them, then `pipeline check`; it reads the patch at once.
3. Give the person these `to do:` lines, in order:
   - `spoolway dispatch reload`: the dispatcher keeps the pipelines it loaded. A change to `unattended.blocked_*` needs a restart of the dispatcher instead.
   - For each `open` task whose lane is on a moved step: leave it to finish on the old model, or `spoolway restart <task>`, which discards that step's conversation.
   - Once the consumer's take has merged: `spoolway override drop <target> <key>` for each key set here. Until then the layer masks every later model change.

Done when `pipeline show` prints the target on each patched step, and the person has the three lines.
