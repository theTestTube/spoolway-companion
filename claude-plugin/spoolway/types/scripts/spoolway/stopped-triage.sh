#!/usr/bin/env bash
# The two command steps of the `stopped-triage` pipeline, the daily read-only triage of stopped
# tasks. It resumes, edits and posts nothing.
#
#   stopped-triage.sh select    reads the project's stopped tasks with `stopped.sh`, leaves this
#                               run's own task out and writes `selection.json` in the task's
#                               scratch space: {read, errors, tasks}. `read` is `ok`, `partial`
#                               (a project read, and `errors`) or `failed` (no project read).
#                               Exit 0: there are tasks to diagnose. Exit 1: none, or the read
#                               failed; the pipeline goes to `publish`, so no agent runs.
#   stopped-triage.sh publish   joins `selection.json` with the rows the `diagnose` lane wrote to
#                               `diagnosis.jsonl` there, one JSON object per line ({id, cause,
#                               evidence, next_actor, action, verify}), and replaces
#                               `latest.json` and `latest.md` in the main checkout's
#                               `.scratch/spoolway/stopped/`, each in one move. Every selected task
#                               gets a row: one with no whole row from the lane is marked "needs a
#                               person" and `diagnosed: false`. A missing selection is a failed
#                               read and still replaces the report. A path that is not git-ignored
#                               exits 1 and writes nothing: the report quotes lane logs.
#
# The time and state of a row are those of the selection, never the lane's.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

usage() { echo "usage: stopped-triage.sh select|publish" >&2; exit 64; }
[ $# -eq 1 ] || usage
case $1 in select | publish) ;; *) usage ;; esac
own_step "$1" "$1"
command -v jq > /dev/null || { echo "stopped-triage: jq is not on PATH" >&2; exit 2; }

task_file=$SPOOLWAY_TASK_FILE
own=${SPOOLWAY_TASK:-$(frontmatter_value "$task_file" id)}
scratch=$(task_scratch "$task_file")
selection=$scratch/selection.json
diagnosis=$scratch/diagnosis.jsonl
mkdir -p "$scratch"

select_tasks() {
  local out rc=0 result
  # What an earlier arrival left is never read as this run's.
  rm -f -- "$selection" "$diagnosis"
  out=$(cd "$root" && bash "$here/stopped.sh" < /dev/null) || rc=$?
  if ! jq -e '(.projects | type) == "array" and (.tasks | type) == "array" and (.errors | type) == "array"' > /dev/null 2>&1 <<< "$out"; then
    out=$(jq -cn --arg e "stopped.sh gave no answer (exit $rc)" '{projects: [], tasks: [], errors: [{project: null, error: $e}]}')
  fi
  result=$(jq -c --arg own "$own" '
    [.tasks[] | select(.id != $own)] as $tasks
    | {read: (if .projects == [] then "failed" elif .errors == [] then "ok" else "partial" end),
       errors, tasks: $tasks}' <<< "$out")
  printf '%s\n' "$result" > "$selection"
  jq -r '"select: read \(.read), \(.tasks | length) stopped task(s)",
         (.tasks[] | "  \(.id) \(.step) \(.state)"),
         (.errors[] | "  not read: \(.project // "-"): \(.error)")' <<< "$result"
  jq -e '.tasks != []' > /dev/null <<< "$result"
}

# The report of one run, from the selection and the lane's rows (read as raw lines, so that one bad
# line loses no other).
read -r -d '' JQ_REPORT <<'JQ' || true
def text: type == "string" and test("\\S");
def whole: type == "object" and ([.id, .cause, .evidence, .action, .verify] | all(text))
  and (.next_actor == "claude" or .next_actor == "human");
(reduce (split("\n")[] | fromjson? | select(whole)) as $r ({}; .[$r.id] = $r)) as $rows
| $selection[0] as $s
| {generated_at: $at, run: $run, read: $s.read, errors: $s.errors,
   tasks: [$s.tasks[] | . as $t | $rows[$t.id] as $r
     | {project, id, step, state, time, reason, times, pull_request: .pull_request.state,
        extra_pull_requests: (.extra_pull_requests // []), diagnosed: ($r != null)}
       + if $r != null then ($r | {cause, evidence, next_actor, action, verify})
         else {cause: "needs a person: this run gave no diagnosis of this task",
               evidence: ($t.reason // "no reason in the Status Log"),
               next_actor: "human",
               action: "needs a person: run /spoolway-companion:unblock \($t.id)",
               verify: "the task leaves \($t.state) and its Status Log gains a line"}
         end]}
JQ

# The same report as Markdown. A field is one line; the evidence is an indented block, which no
# line of a quoted log can end.
read -r -d '' JQ_MARKDOWN <<'JQ' || true
def one: tostring | gsub("\\s+"; " ");
def quoted: split("\n") | map("    " + .) | join("\n");
"# Stopped tasks",
"",
"Written \(.generated_at) by run `\(.run)`. Each task's stop time is the one of its Status Log.",
"",
(if .read == "failed" then "**The read failed: which tasks are stopped is not known.**"
 elif .tasks == [] and .read == "partial" then "**No stopped task was read; the read was incomplete, see Not read.**"
 elif .tasks == [] then "**Nothing is stopped.**"
 elif .read == "partial" then "**\(.tasks | length) stopped task(s); the read was incomplete, see Not read.**"
 else "**\(.tasks | length) stopped task(s).**" end),
(if .tasks == [] then empty else "" end),
(.tasks[] | "- `\(.id)`: \(.cause | one) (next: \(.next_actor))"),
(.tasks[] |
  "",
  "## `\(.id)`: \(.step), \(.state), stopped \(.time // "at an unknown time")",
  "",
  "- cause: \(.cause | one)",
  "- next actor: \(.next_actor)",
  "- action: \(.action | one)",
  "- verify: \(.verify | one)",
  (.extra_pull_requests[] | "- pull request in \(.repo | one): \(.state)\(if .url then " \(.url)" else "" end)"),
  "",
  "Evidence:",
  "",
  (.evidence | quoted)),
(if .errors == [] then empty else
  "", "## Not read", "",
  (.errors[] | "- \(.project // "-" | one)\(if .task then ", task `\(.task)`" else "" end): \(.error | one)")
 end)
JQ

publish() {
  local main dest name report rows tmp
  main=$(dirname "$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)")
  dest=$main/.scratch/spoolway/stopped
  for name in latest.json latest.md; do
    if ! git -C "$main" check-ignore -q -- ".scratch/spoolway/stopped/$name"; then
      echo "publish: $dest/$name is not git-ignored in $main: add \`.scratch/\` to .gitignore or .git/info/exclude; nothing was written" >&2
      exit 1
    fi
  done
  if ! jq -e '(.read | type) == "string" and (.tasks | type) == "array" and (.errors | type) == "array"' "$selection" > /dev/null 2>&1; then
    jq -cn '{read: "failed", tasks: [], errors: [{project: null, error: "the select step left no selection; see its log"}]}' > "$selection"
  fi
  rows=$diagnosis
  [ -f "$rows" ] || rows=/dev/null
  report=$(jq -R -s -c --slurpfile selection "$selection" --arg run "$own" \
    --arg at "$(date +%Y-%m-%dT%H:%M:%S%z)" "$JQ_REPORT" < "$rows")

  mkdir -p "$dest"
  for name in latest.json latest.md; do
    tmp=$(mktemp "$dest/.$name.XXXXXX")
    case $name in
      *.json) jq . <<< "$report" > "$tmp" ;;
      *.md) jq -r "$JQ_MARKDOWN" <<< "$report" > "$tmp" ;;
    esac
    chmod 0644 "$tmp"
    mv -fT -- "$tmp" "$dest/$name"
  done
  jq -r '"publish: read \(.read), \(.tasks | length) row(s), \([.tasks[] | select(.diagnosed | not)] | length) without a diagnosis"' <<< "$report"
  echo "publish: $dest/latest.md"
}

case $1 in
  select) select_tasks ;;
  publish) publish ;;
esac
