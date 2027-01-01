# Handoff

A prompt that lets a fresh session settle one item this run desisted from. One item, one file: `./.scratch/pr-prune/handoff-<task>.md`, in the owner's language (see the skill), and shown to the owner with the command that starts it:

`cd <where> && claude "$(cat <absolute path of the file>)"`

`<where>` is the task's worktree when the fix edits it, else the main checkout of the repository that owns the task document or the issue. A lane that is waiting for the owner already has a session: give the pane and the answers to type there, and no new session.

Verify every fact you write against the live state, the refusing script included: the remedy an error message suggests may be refused by the next check. A prompt holds:

1. **What is stuck**: the task, its step, the exact reason, and what waits behind it.
2. **What is known**: the facts already checked, with file and line or URL, and roads found closed.
3. **The decision**, when there is one: the options, your recommendation and its reason. The new session asks the owner before acting.
4. **Limits**: read the live state first; what stays untouched.
5. **Done when**: a condition this run's `watch` will see, such as the task leaving `blocked`. Say who runs the resume.

Under 250 words: point at files instead of copying them.
