#!/usr/bin/env bash
# Offline test for claude-plugin/spoolway/types/scripts/spoolway/applies.sh: fake task files and a
# throwaway git repository, no network. Usage: tests/spoolway-applies.test.sh (needs bash and git)

set -u

unset "${!SPOOLWAY_@}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

repo="$(cd "$(dirname "$0")/.." && pwd)"
shipped="$repo/claude-plugin/spoolway/types/scripts/spoolway"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

app="$work/app"
mkdir -p "$app"
git -C "$app" init -q -b main
git -C "$app" commit -q --allow-empty -m init
git -C "$app" checkout -q -b task/demo

# task <name> <frontmatter line>...: a task file in $work, its path in $tf.
task() {
  local name=$1; shift
  tf="$work/$name.md"
  { echo "---"; echo "id: demo"; echo "base: main"; printf '%s\n' "$@"; echo "---"; echo; echo "## Context"; } > "$tf"
}
# applies <step>: runs the script in the repository; leaves rc and the output in $rc and $out.
applies() { out=$(cd "$app" && bash "$shipped/applies.sh" "$@" 2>&1) && rc=0 || rc=$?; }
one_line() { [ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]; }

task plain
applies checks "$tf"
check "an empty branch: checks does not apply, with one line of reason" '[ $rc -eq 1 ] && one_line && grep -q "no change" <<< "$out"'
applies handover "$tf"
check "an empty branch: handover does not apply" '[ $rc -eq 1 ]'
applies pin "$tf"
check "an empty branch: pin does not apply" '[ $rc -eq 1 ]'
applies implement "$tf"
check "an empty branch: implement applies" '[ $rc -eq 0 ] && one_line'

echo change > "$app/f"; git -C "$app" add f; git -C "$app" commit -q -m change
applies checks "$tf"
check "a branch with a change: checks applies" '[ $rc -eq 0 ] && one_line'
applies handover "$tf"
check "a branch with a change: handover applies" '[ $rc -eq 0 ]'

task skipped "skip_steps: [checks, extra-worktree]"
applies checks "$tf"
check "skip_steps naming the step: it does not apply" '[ $rc -eq 1 ] && one_line && grep -q skip_steps <<< "$out"'
applies extra-worktree "$tf"
check "skip_steps in the block spelling reads too" '[ $rc -eq 1 ]'
task skipped_list "skip_steps:" "  - handover"
applies handover "$tf"
check "skip_steps as a list" '[ $rc -eq 1 ]'
applies checks "$tf"
check "a step skip_steps does not name applies" '[ $rc -eq 0 ]'

task default_impl
applies implement "$tf"
check "no implementer: implement applies" '[ $rc -eq 0 ]'
applies implement-spec "$tf"
check "no implementer: implement-spec does not apply" '[ $rc -eq 1 ] && one_line && grep -q implementer <<< "$out"'
task spec_impl "implementer: implement-spec"
applies implement-spec "$tf"
check "implementer implement-spec: implement-spec applies" '[ $rc -eq 0 ]'
applies implement "$tf"
check "implementer implement-spec: implement does not apply" '[ $rc -eq 1 ]'

task trial "trial: arm-a"
applies signals "$tf"
check "a trial arm: signals does not apply" '[ $rc -eq 1 ] && one_line && grep -q trial <<< "$out"'
applies pin "$tf"
check "a trial arm: pin does not apply" '[ $rc -eq 1 ]'
applies checks "$tf"
check "a trial arm: checks still applies" '[ $rc -eq 0 ]'
printf -- '## Status Log\n- 2026-01-01 00:00 → `extra-worktree`\n- 2026-01-01 00:00 → `implement`\n- 2026-01-01 00:01 → `implement-spec`: built it\n' >> "$tf"
applies checks "$tf"
check "a trial arm, forward pass logged and checks not yet run: checks applies" '[ $rc -eq 0 ]'
printf -- '- 2026-01-01 00:02 `checks` exited 2 — see x.log\n- 2026-01-01 00:02 → `implement`\n' >> "$tf"
applies checks "$tf"
check "a trial arm sent back to implement: checks does not apply" '[ $rc -eq 1 ] && one_line && grep -q trial <<< "$out"'
task plain_sent_back
printf -- '## Status Log\n- 2026-01-01 00:02 `checks` exited 2 — see x.log\n- 2026-01-01 00:02 → `implement`\n' >> "$tf"
applies checks "$tf"
check "no trial, sent back: checks still applies" '[ $rc -eq 0 ]'
task notrial
applies signals "$tf"
check "no trial: signals applies" '[ $rc -eq 0 ]'

task pinned "skip_steps: [handover]"
applies pin "$tf"
check "handover skipped: pin does not apply" '[ $rc -eq 1 ]'

task unresolved "base: no-such-branch"
applies checks "$tf"
check "a base that does not resolve: the diff cannot be read and checks applies" '[ $rc -eq 0 ]'

SPOOLWAY_TASK_FILE="$work/skipped.md" applies checks
check "the task file falls back to SPOOLWAY_TASK_FILE" '[ $rc -eq 1 ]'
applies checks "$work/missing.md"
check "no task file: the step applies" '[ $rc -eq 0 ]'
applies
check "no step is a usage error" '[ $rc -eq 64 ]'

# step_skipped in lib.sh delegates.
check "step_skipped delegates to applies.sh" \
  '(cd "$app" && . "$shipped/lib.sh" && task_f="$work/skipped.md" && step_skipped "$task_f" checks && ! step_skipped "$task_f" ci)'

[ "$failures" -eq 0 ] && echo "all passed" || { echo "$failures failed"; exit 1; }
