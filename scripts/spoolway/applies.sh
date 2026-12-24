#!/usr/bin/env bash
# Whether a step applies to the running task, decided here and nowhere else.
#
#   applies.sh <step> [<task-file>]
#
# Exits 0 when the step applies and 1 when it does not, and prints the reason on one line either
# way. The task file is the second argument, else SPOOLWAY_TASK_FILE; with neither, nothing says
# the step is skipped and it applies. Nothing is stored: every call reads the task document and the
# branch again. A usage error exits 64.
#
# The rules, in this order:
#
#   skip_steps  the task document names the step.
#   implementer the document's `implementer` (absent means `implement`) names the other of
#               `implement` and `implement-spec`.
#   empty diff  `checks`, `handover` and `pin` have nothing to work on when the three-dot diff of the
#               branch against the one it was cut from (`starts_from`, else `base`) is empty. When
#               neither ref resolves the diff cannot be read, and the step applies.
#   trial       `signals` and `pin` do not apply to a task carrying spoolway's `trial:` key: a trial
#               arm publishes nothing, and a deliberate failure files no run report. Nor does
#               `checks` once the Status Log records a send back to `implement` or `implement-spec`:
#               the deliberate failure has run once, and failing it again would loop to the limit.
#
# The branch is the one of the directory the script runs in.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

if [ $# -lt 1 ] || [ $# -gt 2 ] || [ -z "$1" ]; then
  echo "usage: applies.sh <step> [<task-file>]" >&2
  exit 64
fi
step=$1
task_file=${2:-${SPOOLWAY_TASK_FILE:-}}

no() { echo "$1"; exit 1; }

if [ -z "$task_file" ] || [ ! -f "$task_file" ]; then
  echo "$step applies: no task file to say otherwise"
  exit 0
fi

if frontmatter_list_has "$task_file" skip_steps "$step"; then
  no "$step is named in skip_steps"
fi

case $step in
  implement | implement-spec)
    implementer=$(frontmatter_value "$task_file" implementer)
    implementer=${implementer:-implement}
    [ "$implementer" = "$step" ] || no "implementer is $implementer, not $step"
    ;;
esac

# The diff of a step that works on the branch's changes.
diff_empty() {
  local root from ref
  root=$(git rev-parse --show-toplevel 2> /dev/null) || return 1
  from=$(task_starts_from "$task_file")
  from=${from:-$(task_base "$task_file")}
  for ref in "refs/heads/$from" "refs/remotes/origin/$from"; do
    if git -C "$root" rev-parse -q --verify "$ref" > /dev/null; then
      git -C "$root" diff --quiet "$ref...HEAD"
      return
    fi
  done
  return 1
}
case $step in
  checks | handover | pin)
    if diff_empty; then no "the branch holds no change against its base"; fi
    ;;
esac

case $step in
  signals | pin)
    if frontmatter_has_key "$task_file" trial; then no "the task is a trial arm"; fi
    ;;
esac
if [ "$step" = checks ] && frontmatter_has_key "$task_file" trial \
  && awk '/^## /{in_log = ($0 == "## Status Log"); next} in_log' "$task_file" \
  | grep -Eq '^- [0-9: -]+ `checks` exited [0-9]+'; then
  no "the task is a trial arm and its deliberate failure already ran once"
fi
# `pin` follows `handover`: a task that hands nothing over has nothing to pin.
if [ "$step" = pin ] && frontmatter_list_has "$task_file" skip_steps handover; then
  no "handover is named in skip_steps"
fi

echo "$step applies"
