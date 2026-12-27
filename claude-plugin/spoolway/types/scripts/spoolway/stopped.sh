#!/usr/bin/env bash
# The one read-only reader of stopped tasks: the facts a diagnosis needs, with no judgement about
# them. It resumes, edits, posts and writes nothing.
#
#   stopped.sh [<task>] [--all]
#
# Without `--all` it reads the spoolway project of the current directory; with it, every
# `~/.spoolway/*/project.toml` whose `root` exists. It prints one JSON object:
#
#   projects  per project read: `project` (its root), `dispatcher` ({running, pid})
#   tasks     per `blocked`, `paused` or `hook_failed` task: project, id, step, state, time,
#             reason, times, handoff (the notes for a person, {step, text}), document, log,
#             worktree ({path, present}), pull_request ({state, url}; state is OPEN, MERGED,
#             CLOSED, `none` or `unknown`) and extra_pull_requests ([{repo, state, url}])
#   errors    what could not be read: {project, error}, with `task` when it names one
#
# `pull_request` is that of the project's own repository. `extra_pull_requests` has one entry per
# repository of EXTRA_REPOS that the task's `repos` names, resolved as merge.sh resolves it: the
# checkout beside the main one. With no such checkout the state is `unknown`. EXTRA_REPOS is each
# project's own: with `--all`, its settings file alone, never the caller's environment.
#
# `log` is the log of that stop, and null when there is none: that of the step the task stopped at
# (an agent step has none). When the task names no step, that is the step the loop-cap line names,
# else that of the exit. The path an exit line names is taken only when that exit is of this step.
#
# `time` and `reason` are those of the last stop line in the document's Status Log. The reason
# leaves out the pane id, and a stop with no reason takes the `<step> exited <n>` line just before
# it, or before the loop-cap line that precedes it. `times` counts how many stops in a row, the last one included, had that reason.
#
# Exit 0: everything was read. Exit 1: `errors` is not empty. Exit 2: the call or `jq` is wrong,
# and nothing is printed. STOPPED_TIMEOUT: seconds for each `spoolway` and `gh` call (default 30).
set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() { echo 'usage: stopped.sh [<task>] [--all]' >&2; exit 2; }

task= all=
for arg in "$@"; do
  case $arg in
    --all) all=1 ;;
    -* | '') usage ;;
    *) [ -z "$task" ] || usage; task=$arg ;;
  esac
done
command -v jq > /dev/null || { echo 'stopped: jq is not on PATH' >&2; exit 2; }

call() { timeout -k 5 "${STOPPED_TIMEOUT:-30}" "$@" < /dev/null; }

# One compact JSON record per line, `{kind, value}`, assembled at the end. Nothing goes through a
# file or a single argument, which the system caps below the size of a long note.
records=
found=

# error <project or ""> <text> [<task>]
error() {
  records+=$(jq -cn --arg p "$1" --arg e "$2" --arg t "${3:-}" \
    '{kind: "error", value: ({project: (if $p == "" then null else $p end), error: $e}
      + (if $t == "" then {} else {task: $t} end))}')$'\n'
}

# The task document: its last stop and the handoff notes for a person. The notes are told apart
# as `skills/spoolway-repair/repair.sh` tells them.
read -r -d '' JQ_DOC <<'JQ' || true
def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
def section($body; $name):
  ($body | to_entries | map(select(.value | test("^## " + $name + "\\s*$"))) | .[0].key) as $s
  | if $s == null then []
    else $body[($s + 1):]
      | ((to_entries | map(select(.value | test("^## "))) | .[0].key) as $e | if $e == null then . else .[:$e] end)
    end;
def entries($lines; $start):
  reduce $lines[] as $ln ([];
    if ($ln | test($start)) then . + [$ln]
    elif length > 0 and ($ln | test("\\S")) and ($ln | test("^- ") | not) then .[-1] += "\n" + $ln
    else . end);
def stop: [capture("^- (?<time>\\S+ \\S+) → `(blocked|paused|hook_failed)`(: (?<reason>[\\s\\S]*))?$")] | first;
def exited: [capture("^- \\S+ \\S+ (?<r>`(?<step>[^`]+)` exited [0-9]+)( — see (?<log>[\\s\\S]+))?$")] | first;
def capped: [capture("^- \\S+ \\S+ `(?<from>[^`]+)` may not send this to `")] | first;
# The exit that led to the stop at $i: the line before it, or before the loop-cap line that a step
# at its cap adds, past the bare line that routed the exit to that step.
def led($log; $i):
  def line($n): if $i >= $n then $log[$i - $n] else "" end;
  (line(1) | capped) as $c
  | if $c == null then line(1) | exited
    else (line(2) | exited)
      // (if (line(2) | test("^- \\S+ \\S+ → `" + $c.from + "`$")) then line(3) | exited else null end)
    end;

(split("\n") | map(rtrimstr("\r"))) as $body
| entries(section($body; "Status Log"); "^- [0-9]{4}-") as $log
| [range(0; $log | length) as $i | ($log[$i] | stop) as $s | select($s != null)
   | {time: $s.time,
      reason: (($s.reason // "" | gsub("\\s*(—|-)\\s*its pane is `[^`]*`"; "") | trim) as $r
        | if $r != "" then $r else led($log; $i).r // null end)}] as $stops
| ($stops | last) as $last
| ([range(0; $log | length) | select($log[.] | stop)] | last) as $at
| (if $at == null then null else led($log; $at) end) as $exit
| (if $at != null and $at >= 1 then $log[$at - 1] | capped else null end) as $cap
| {time: ($last.time // null),
   reason: ($last.reason // null),
   times: (if $last == null then 0 elif $last.reason == null then 1
     else reduce ($stops | reverse[]) as $s ({n: 0, on: true};
       if .on and $s.reason == $last.reason then .n += 1 else .on = false end) | .n end),
   from: ($exit.step // null),
   stopped: ($cap.from // $exit.step // null),
   see: ($exit.log // null),
   handoff: [entries(section($body; "Handoff"); "^- `[^`]+` — ")[]
     | [capture("^- `(?<step>[^`]+)` — (?<text>[\\s\\S]*)$")] | first // empty
     | select(.text | test("for a person|needs a person|a person (must|may|has to|should|who)|before the task ends"; "i"))]}
JQ

# pull_request <root> <branch>: {state, url}. `unknown` whenever `gh` does not answer.
pull_request() {
  local url= state=unknown
  if [ -n "$2" ]; then
    if url=$(cd "$1" && GH_PROMPT_DISABLED=1 call gh pr list --head "$2" --state all --json url --jq '.[0].url // empty' 2> /dev/null); then
      if [ -z "$url" ]; then
        state=none
      else
        state=$(cd "$1" && GH_PROMPT_DISABLED=1 call gh pr view "$url" --json state --jq .state 2> /dev/null) || state=unknown
        case $state in OPEN | MERGED | CLOSED) ;; *) state=unknown ;; esac
      fi
    else
      url=
    fi
  fi
  jq -cn --arg s "$state" --arg u "$url" '{state: $s, url: (if $u == "" then null else $u end)}'
}

# extra_repos <root>: the names of the project's extra repositories, one per line.
extra_repos() {
  if [ -n "$all" ]; then
    companion_file_value "$1/.spoolway/companion.env" EXTRA_REPOS
  else
    (cd "$1" && companion_env EXTRA_REPOS)
  fi | tr ', \t' '\n\n\n' | sed '/^$/d' | sed 's#.*/##'
}

# extra_pull_requests <root> <doc> <branch> <id>: sets `extras_json` to one JSON object per line.
# Not called in a subshell: an error it records would be lost there.
extra_pull_requests() {
  local root=$1 doc=$2 branch=$3 id=$4 extras main checkout entry name others= pr
  extras_json=
  [ -n "$doc" ] || return 0
  extras=$(extra_repos "$root") || extras=
  if main=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2> /dev/null); then
    main=$(dirname "$main")
  else
    main=$root
  fi
  while IFS= read -r entry; do
    name=${entry##*/}
    if [ -n "$extras" ] && grep -qxF -- "$name" <<< "$extras"; then
      checkout=$(dirname "$main")/$name
      # Without its `.git`, `gh` would answer for whatever repository holds the directory.
      if [ -e "$checkout/.git" ]; then pr=$(pull_request "$checkout" "$branch"); else pr=$(pull_request '' ''); fi
      extras_json+=$(jq -c --arg r "$name" '{repo: $r} + .' <<< "$pr")$'\n'
    elif [ -z "$others" ]; then
      others=$entry
    else
      error "$root" "the task's \`repos\` names \`$others\` and \`$entry\`, and only one entry may be this repository: no pull request of the second was asked for" "$id"
    fi
  done < <(frontmatter_list "$doc" repos)
}

# read_task <home> <root> <id> <step> <state>
read_task() {
  local home=$1 root=$2 id=$3 step=$4 state=$5
  local doc=$home/queue/$id.md parsed= branch= worktree= log= file from at present=false
  if [ -f "$doc" ] && [ -r "$doc" ]; then
    parsed=$(jq -R -s -c "$JQ_DOC" < "$doc") || parsed=
    branch=$(frontmatter_value "$doc" branch 2> /dev/null) || branch=
    worktree=$(frontmatter_value "$doc" worktree_path 2> /dev/null) || worktree=
  fi
  if [ -z "$parsed" ]; then
    error "$root" "the task document $doc cannot be read" "$id"
    parsed='{"time": null, "reason": null, "times": 0, "from": null, "stopped": null, "see": null, "handoff": []}'
    doc=
  fi
  # The task's own step first: a loop cap can leave another step's exit before an agent's stop.
  from=$(jq -r '.from // empty' <<< "$parsed")
  at=${step:-$(jq -r '.stopped // empty' <<< "$parsed")}
  file=$home/commands/$id' · '$at.log
  if [[ $at =~ ^[a-z0-9][a-z0-9_-]*$ ]] && [ -f "$file" ]; then
    log=$file
  elif [ "$from" = "$at" ]; then
    file=$(jq -r '.see // empty' <<< "$parsed")
    if [ -n "$file" ] && [ -f "$file" ]; then log=$file; fi
  fi
  [ -z "$worktree" ] || [ ! -d "$worktree" ] || present=true
  extra_pull_requests "$root" "$doc" "$branch" "$id"
  records+=$(jq -c --arg project "$root" --arg id "$id" --arg step "$step" --arg state "$state" \
    --arg doc "$doc" --arg log "$log" --arg wt "$worktree" --argjson present "$present" \
    --slurpfile pr <(pull_request "$root" "$branch") --slurpfile extra <(printf '%s' "$extras_json") '
    def opt: if . == "" then null else . end;
    {kind: "task", value: {project: $project, id: $id, step: $step, state: $state, time, reason, times, handoff,
      document: ($doc | opt), log: ($log | opt),
      worktree: (if $wt == "" then null else {path: $wt, present: $present} end), pull_request: $pr[0], extra_pull_requests: $extra}}' <<< "$parsed")$'\n'
}

# read_project <home> <root>
read_project() {
  local home=$1 root=$2 list rc=0 pid running=false line id step state
  list=$(call spoolway -C "$root" queue list --json 2> /dev/null) || rc=$?
  if [ "$rc" != 0 ] || ! jq -e '(.tasks | type) == "array"' > /dev/null 2>&1 <<< "$list"; then
    error "$root" "\`spoolway queue list --json\` did not answer (exit $rc$([ "$rc" != 124 ] || echo ', timed out'))"
    return 0
  fi
  pid=$(jq -r '.dispatcher_pid // empty' <<< "$list")
  if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then running=true; fi
  records+=$(jq -cn --arg p "$root" --arg pid "$pid" --argjson running "$running" \
    '{kind: "project", value: {project: $p, dispatcher: {running: $running, pid: (if $running then ($pid | tonumber) else null end)}}}')$'\n'
  while IFS= read -r line; do
    [ -z "$line" ] || error "$root" "spoolway cannot parse a task document: $line"
  done < <(jq -r '.unparseable // [] | .[] | tostring' <<< "$list")
  if [ -n "$task" ] && jq -e --arg t "$task" 'any(.tasks[]; .id == $t)' > /dev/null <<< "$list"; then
    found=1
  fi
  # Not a tab: it is IFS whitespace, so an empty step would shift the state into it.
  while IFS=$'\x1f' read -r id step state; do
    [ -n "$id" ] || continue
    # The id goes into a path: only spoolway's own alphabet is followed.
    if [[ ! $id =~ ^[a-z0-9][a-z0-9-]*$ ]]; then error "$root" "\`$id\` is not a task id"; continue; fi
    read_task "$home" "$root" "$id" "$step" "$state"
  done < <(jq -r --arg t "$task" '.tasks[] | select(.state == "blocked" or .state == "paused" or .state == "hook_failed")
    | select($t == "" or .id == $t) | [.id, .stage // "", .state] | join("\u001f")' <<< "$list")
}

# root_of <home>: the checkout its project.toml names.
root_of() {
  sed -n 's/^root[[:space:]]*=[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$1/project.toml" 2> /dev/null | tail -n 1
}

# home_of <checkout>: the project home spoolway binds to the checkout.
home_of() {
  local pending
  pending=$(call spoolway -C "$1" task contract 2> /dev/null | jq -r '.output.dir // empty' 2> /dev/null) || return 1
  [ -n "$pending" ] || return 1
  dirname "$pending"
}

if [ -n "$all" ]; then
  base=$HOME/.spoolway
  if [ -d "$base" ] && { [ ! -r "$base" ] || [ ! -x "$base" ]; }; then error "$base" "the directory cannot be read"; fi
  for home in "$base"/*/; do
    home=${home%/}
    [ -d "$home" ] || continue
    if [ ! -r "$home" ] || [ ! -x "$home" ]; then error "$home" "the project home cannot be read"; continue; fi
    [ -e "$home/project.toml" ] || continue
    root=$(root_of "$home") || root=
    if [ -z "$root" ]; then error "$home" "project.toml cannot be read or names no root"; continue; fi
    [ -d "$root" ] || continue
    if ! current=$(home_of "$root"); then error "$root" "\`spoolway task contract\` did not answer"; continue; fi
    # A checkout bound anew leaves its old home behind: `spoolway -C` reads the current one only.
    if [ ! "$current" -ef "$home" ]; then
      error "$home" "$root is bound to $current: the tasks of this home were not read"
      continue
    fi
    read_project "$home" "$root"
  done
else
  if home=$(home_of "$PWD"); then
    root=$(root_of "$home") || root=
    if [ -n "$root" ]; then
      read_project "$home" "$root"
    else
      error "$home" "project.toml cannot be read or names no root"
    fi
  else
    error "$PWD" "not a checkout of a spoolway project (\`spoolway task contract\` did not answer)"
  fi
fi

# With a project unread, an absent task is still reported: it was not found in what was read.
[ -z "$task" ] || [ -n "$found" ] || error '' "unknown task: no project that was read holds it" "$task"

result=$(printf '%s' "$records" | jq -s '{
  projects: [.[] | select(.kind == "project") | .value],
  tasks: [.[] | select(.kind == "task") | .value],
  errors: [.[] | select(.kind == "error") | .value]}')
printf '%s\n' "$result"
jq -e '.errors == []' > /dev/null <<< "$result"
