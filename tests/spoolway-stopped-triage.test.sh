#!/usr/bin/env bash
# The `stopped-triage` pipeline, offline: its `select` and `publish` command steps run whole from
# a linked task worktree of a throwaway consumer, under a fixture HOME, a stub `spoolway` and the
# suites' fake `gh`; then the shape of the shipped pipeline, template, prompt and skill, and
# `spoolway pipeline check` in a consumer that holds them. No dispatcher is started.
# Usage: tests/spoolway-stopped-triage.test.sh   (needs bash, jq, git, spoolway)

set -u

unset "${!SPOOLWAY_@}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
types="$repo/claude-plugin/spoolway/types/setup"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# --- Fixture: a consumer checkout, the triage task's worktree and the project's home ------------
home="$work/home"
ph="$home/.spoolway/app"
app="$work/app"
wt="$ph/worktrees/task-triage-1"
mkdir -p "$ph/queue" "$ph/commands" "$work/bin" "$work/gh-state" "$app/scripts"
cp -R "$repo/claude-plugin/spoolway/types/scripts/spoolway" "$app/scripts/spoolway"
printf '.home\n' >"$app/.gitignore"
printf '.scratch/\n' >>"$app/.gitignore"
git -C "$app" init -q -b main
git -C "$app" add -A && git -C "$app" -c user.email=t@t -c user.name=t commit -qm init
git -C "$app" worktree add -q "$wt" -b task/triage-1
printf 'id = "x"\nroot = "%s"\n' "$app" >"$ph/project.toml"
echo "$ph" >"$app/.home"
echo "$ph" >"$wt/.home"

cat >"$work/bin/spoolway" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = -C ] || exit 64
h=$(cat "$2/.home" 2>/dev/null) || exit 1
shift 2
case "$1 $2" in
  "task contract") printf '{"output": {"dir": "%s/pending"}}' "$h" ;;
  "queue list")
    [ ! -f "$h/broken" ] || { echo "cannot read the queue" >&2; exit 1; }
    cat "$h/queue-list.json" ;;
  *) echo "stub: unexpected call: $*" >&2; exit 64 ;;
esac
EOF
cp "$repo/tests/fake-gh.sh" "$work/bin/gh"
chmod +x "$work/bin/spoolway" "$work/bin/gh"
export FAKE_GH_STATE="$work/gh-state" FAKE_GH_FIXTURES="$repo/tests/fixtures/gh" FAKE_GH_MISSES="$work/misses" CALLS="$work/calls"
: >"$CALLS"

# queue [<id> <step> <state>]...
queue() {
  local tasks=''
  while [ $# -ge 3 ]; do
    tasks+=$(jq -cn --arg i "$1" --arg s "$2" --arg t "$3" '{id: $i, stage: $s, state: $t}'),
    shift 3
  done
  printf '{"dispatcher_pid": null, "tasks": [%s], "unparseable": []}' "${tasks%,}" >"$ph/queue-list.json"
}
# document <id> <stage> <status log>
document() {
  printf -- '---\nid: %s\nstage: %s\nbranch: task/%s\n---\n\n## Status Log\n%s\n' "$1" "$2" "$1" "$3" >"$ph/queue/$1.md"
}
# step <select|publish> [<script dir>]; sets out, status
step() {
  document triage-1 "$1" '- 2026-12-02 08:00 → `'"$1"'`'
  out=$(cd "$wt" && HOME="$home" PATH="$work/bin:$PATH" SPOOLWAY_TASK_FILE="$ph/queue/triage-1.md" \
    bash "${2:-$wt/scripts/spoolway}/stopped-triage.sh" "$1" 2>&1)
  status=$?
}
scratch="$ph/scratch/triage-1"
dest="$app/.scratch/spoolway/stopped"
json() { jq -e "$1" "$dest/latest.json" >/dev/null 2>&1; }
row() { # row <id> [<cause>] [<next actor>]: one whole row, as the lane writes it
  jq -cn --arg i "$1" --arg c "${2:-the cause of $1}" --arg n "${3:-claude}" \
    '{id: $i, cause: $c, evidence: "the log said:\n```\nboom\n```\nend", next_actor: $n, action: "do it", verify: "see it"}'
}

document red blocked '- 2026-12-01 04:00 → `blocked`: ci went red'
document ask paused '- 2026-12-01 05:00 → `paused`: paused from the board'

# --- Nothing stopped ----------------------------------------------------------------------------
queue triage-1 select blocked busy implement running
step select
check "select: with only its own task stopped it exits 1, so no agent runs" '[ $status -eq 1 ]' "$out"
check "...and its own task is not in the selection" 'jq -e ".read == \"ok\" and .tasks == []" "$scratch/selection.json" >/dev/null' "$out"
step publish
check "publish: it writes a report that says nothing is stopped" \
  '[ $status -eq 0 ] && json ".read == \"ok\" and .tasks == [] and .run == \"triage-1\"" && grep -qF "**Nothing is stopped.**" "$dest/latest.md"' "$out"
check "the report is in the main checkout, not in the task's worktree, and carries its time" \
  '[ ! -e "$wt/.scratch/spoolway/stopped" ] && json ".generated_at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T\")"'

# --- Some stopped -------------------------------------------------------------------------------
queue triage-1 select blocked red ci blocked ask dod paused
mkdir -p "$scratch"
row stale >"$scratch/diagnosis.jsonl"
step select
check "select: with stopped tasks it exits 0" '[ $status -eq 0 ]' "$out"
check "...lists them without itself, and drops an earlier arrival's rows" \
  '[ "$(jq -r "[.tasks[].id] | join(\",\")" "$scratch/selection.json")" = red,ask ] && [ ! -e "$scratch/diagnosis.jsonl" ]' "$out"
{ row red; echo 'not json {'; jq -cn '{id: "ask", cause: "half a row"}'; row ask "bad actor" nobody; row intruder; } >"$scratch/diagnosis.jsonl"
step publish
check "publish: every selected task has a row, and no other" '[ $status -eq 0 ] && json "[.tasks[].id] == [\"red\", \"ask\"]"' "$out"
check "...a whole row is kept, with the selection's state and stop time" \
  'json ".tasks[0] | .diagnosed and .cause == \"the cause of red\" and .next_actor == \"claude\" and .time == \"2026-12-01 04:00\" and .state == \"blocked\" and .pull_request == \"none\""' "$(cat "$dest/latest.json")"
check "...a task the agent missed, or gave no whole row, needs a person" \
  'json ".tasks[1] | (.diagnosed | not) and .next_actor == \"human\" and (.cause | test(\"needs a person\")) and .time == \"2026-12-01 05:00\""' "$(cat "$dest/latest.json")"
check "...the Markdown names both, their stop times and who acts next" \
  'grep -qF "## \`red\`: ci, blocked, stopped 2026-12-01 04:00" "$dest/latest.md" && grep -qF -- "- \`ask\`: needs a person" "$dest/latest.md" && grep -qF -- "- next actor: claude" "$dest/latest.md"'
check "...a fence in the evidence stays inside its indented block" 'grep -qx "    \`\`\`" "$dest/latest.md" && ! grep -qx "\`\`\`" "$dest/latest.md"'
check "...and no temporary file is left beside the report" '[ "$(ls -A "$dest" | tr "\n" " ")" = "latest.json latest.md " ]' "$(ls -A "$dest")"

# The pull requests of extra repositories, which `stopped.sh` reports, reach the report.
mkdir -p "$work/extra"
cp "$wt/scripts/spoolway/"*.sh "$work/extra/"
cat >"$work/extra/stopped.sh" <<'EOF'
jq -cn '{projects: [{}], errors: [], tasks: [{id: "multi", step: "merge", state: "blocked", time: "2026-12-01 06:00",
  pull_request: {state: "none", url: null}, extra_pull_requests: [
    {repo: "lib-a", state: "OPEN", url: "https://github.com/o/lib-a/pull/3"},
    {repo: "gone", state: "unknown", url: null}]}]}'
EOF
step select "$work/extra"
step publish
check "publish: the report names each extra repository's pull request" \
  'json ".tasks[0].extra_pull_requests | map(.repo + \" \" + .state) == [\"lib-a OPEN\", \"gone unknown\"]" && grep -qxF -- "- pull request in lib-a: OPEN https://github.com/o/lib-a/pull/3" "$dest/latest.md" && grep -qxF -- "- pull request in gone: unknown" "$dest/latest.md"' "$out"

# A second run replaces the first.
queue triage-1 select blocked ask dod paused
step select
step publish
check "a later run replaces the report, and a run with no rows at all marks every task" \
  'json "[.tasks[] | [.id, .diagnosed]] == [[\"ask\", false]]" && ! grep -qF "\`red\`" "$dest/latest.md"' "$out"

# --- Failed and partial reads -------------------------------------------------------------------
touch "$ph/broken"
step select
check "select: a failed read exits 1, so no agent runs" '[ $status -eq 1 ] && jq -e ".read == \"failed\"" "$scratch/selection.json" >/dev/null' "$out"
step publish
check "publish: the report is replaced and says the read failed, never that nothing is stopped" \
  '[ $status -eq 0 ] && json ".read == \"failed\" and .tasks == [] and (.errors | length) == 1" && grep -qF "The read failed" "$dest/latest.md" && ! grep -qF "Nothing is stopped" "$dest/latest.md"' "$out"
rm "$ph/broken"

queue triage-1 select blocked gone ci blocked
step select
check "select: a partial read with a task still goes to the diagnosis" \
  '[ $status -eq 0 ] && jq -e ".read == \"partial\" and (.tasks | length) == 1" "$scratch/selection.json" >/dev/null' "$out"
step publish
check "publish: it says the read was incomplete and names what was not read" \
  'json ".read == \"partial\"" && grep -qF "the read was incomplete" "$dest/latest.md" && grep -qF "task \`gone\`" "$dest/latest.md"' "$out"

# One task document that cannot be parsed, and nothing stopped: the queue was still read.
printf '{"dispatcher_pid": null, "tasks": [], "unparseable": ["half.md"]}' >"$ph/queue-list.json"
step select
check "select: a partial read with no task is partial, not failed, and no agent runs" \
  '[ $status -eq 1 ] && jq -e ".read == \"partial\" and .tasks == []" "$scratch/selection.json" >/dev/null' "$out"
step publish
check "publish: it says the read was incomplete, never that nothing is stopped or that the read failed" \
  'json ".read == \"partial\"" && grep -qF "the read was incomplete" "$dest/latest.md" && grep -qF "half.md" "$dest/latest.md" && ! grep -qF "Nothing is stopped" "$dest/latest.md" && ! grep -qF "The read failed" "$dest/latest.md"' "$out"

# A reader that gives no answer read no project.
mkdir -p "$work/mute"
cp "$wt/scripts/spoolway/"*.sh "$work/mute/"
printf 'exit 2\n' >"$work/mute/stopped.sh"
step select "$work/mute"
check "select: a reader with no answer is a failed read" \
  '[ $status -eq 1 ] && jq -e ".read == \"failed\"" "$scratch/selection.json" >/dev/null' "$out"

rm "$scratch/selection.json"
step publish
check "publish: with no selection at all the report is replaced by a failed read" \
  '[ $status -eq 0 ] && json ".read == \"failed\" and .tasks == []"' "$out"

# --- Refusals -----------------------------------------------------------------------------------
before=$(cat "$dest/latest.json")
printf '.home\n' >"$app/.gitignore"
step publish
check "publish: a path that is not git-ignored is refused and nothing is written" \
  '[ $status -eq 1 ] && grep -q "not git-ignored" <<<"$out" && [ "$(cat "$dest/latest.json")" = "$before" ]' "$out"
document triage-1 diagnose '- 2026-12-02 08:00 → `diagnose`'
out=$(cd "$wt" && SPOOLWAY_TASK_FILE="$ph/queue/triage-1.md" bash "$wt/scripts/spoolway/stopped-triage.sh" publish 2>&1); status=$?
check "a command step's script run on another step does nothing" '[ $status -eq 64 ]' "$out"
check "no call reached a route without a fixture" '[ ! -s "$FAKE_GH_MISSES" ]' "$(cat "$FAKE_GH_MISSES" 2>/dev/null)"

# --- The shipped pipeline, template, prompt and skill -------------------------------------------
yml="$types/pipelines/stopped-triage.yml"
value() { awk -v s="$1" -v k="$2:" '/^  - id: / { cur = $3 } cur == s && $1 == k { $1 = ""; sub(/^ /, ""); print; exit }' "$yml"; }
check "the pipeline runs select, diagnose, publish and collect" \
  '[ "$(awk "/^  - id: / { print \$3 }" "$yml" | tr "\n" " ")" = "select diagnose publish collect " ]'
check "select goes to the agent only on a selection, else straight to publish" \
  '[ "$(value select on_pass) $(value select on_fail)" = "diagnose publish" ]'
check "diagnose and publish route a failure on, so it parks nowhere" \
  '[ "$(value diagnose on_pass) $(value diagnose on_fail) $(value publish on_pass) $(value publish on_fail)" = "publish publish collect collect" ]'
check "the agent step starts the unblock skill and no step is gated" \
  '[ "$(value diagnose skills)" = spoolway-companion:unblock ] && [ -f "$repo/claude-plugin/skills/unblock/SKILL.md" ] && ! grep -qE "^ +gate:" "$yml"'
prompt="$types/prompts/stopped-triage-diagnose/PROMPT.md"
check "the prompt names the files the command step reads and writes" \
  'grep -qF "\$SPOOLWAY_SCRATCH/selection.json" "$prompt" && grep -qF "\$SPOOLWAY_SCRATCH/diagnosis.jsonl" "$prompt"'
check "the prompt asks nothing and never blocks" 'grep -qF "Never ask a question" "$prompt" && grep -qF "Never report a block" "$prompt"'
skill="$repo/claude-plugin/skills/unblock/SKILL.md"
check "the unblock skill reuses a row only when its stop time is still the same" \
  'grep -F "stopped/latest.json" "$skill" | grep -qF "exactly the task" && grep -F "stopped/latest.json" "$skill" | grep -qF "diagnosed"'
template="$types/templates/tasks/stopped-triage.md"
check "the template sets tracking: off and no gate" \
  'sed -n "2,/^---$/p" "$template" | grep -qx "tracking: off" && ! grep -qE "^gate_at:" "$template"'

if command -v spoolway >/dev/null; then
  c="$work/consumer"
  mkdir -p "$work/spoolhome" "$c/pending" "$c/scripts"
  cp -R "$repo/.spoolway" "$c/.spoolway"
  rm -f "$c/.spoolway/types.subset"
  cp -R "$types/pipelines/." "$c/.spoolway/pipelines/"
  cp -R "$types/prompts/." "$c/.spoolway/prompts/"
  cp -R "$types/templates/." "$c/.spoolway/templates/"
  cp -R "$app/scripts/spoolway" "$c/scripts/spoolway"
  git -C "$c" init -q -b main
  git -C "$c" add -A && git -C "$c" -c user.email=t@t -c user.name=t commit -qm init
  out=$(cd "$c" && HOME="$work/spoolhome" timeout 120 spoolway pipeline check </dev/null 2>&1); status=$?
  check "spoolway pipeline check passes with the pipeline in a consumer" '[ $status -eq 0 ] && grep -qw stopped-triage <<<"$out"' "$(tail -8 <<<"$out")"
  awk '/^<!--$/ { skip = 1 } !skip { print } /^-->$/ { skip = 0 }' "$template" >"$c/pending/stopped-triage.md"
  out=$(cd "$c" && HOME="$work/spoolhome" timeout 120 spoolway task contract --from "$c/pending" --base main </dev/null 2>&1); status=$?
  check "the template without its comment, with the base a job gives, is a whole task spoolway accepts" '[ $status -eq 0 ]' "$(tail -8 <<<"$out")"
else
  fail "spoolway is on PATH"
fi

[ "$failures" -eq 0 ]
