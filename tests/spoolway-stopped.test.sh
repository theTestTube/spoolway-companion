#!/usr/bin/env bash
# Runs claude-plugin/spoolway/types/scripts/spoolway/stopped.sh offline: a fixture HOME with
# spoolway project homes, a stub `spoolway` that answers `task contract` and `queue list --json`
# from files, and the suites' fake `gh`. No dispatcher is started.
# Usage: tests/spoolway-stopped.test.sh   (needs bash, jq, git)

set -u

unset "${!SPOOLWAY_@}" EXTRA_REPOS COMPANION_ENV_FILE

repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/claude-plugin/spoolway/types/scripts/spoolway/stopped.sh"
work="$(mktemp -d)"
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }
expect() { # expect <name> <jq filter> — true on $out
  jq -e "$2" <<<"$out" >/dev/null 2>&1 && pass "$1" || fail "$1" "filter: $2; out: $out"
}

# --- Fixture: project homes under $HOME/.spoolway ----------------------------------------------
home="$work/home"
mkdir -p "$home/.spoolway" "$work/bin" "$work/gh-state"

# project <label>: a checkout and the home spoolway holds for it.
project() {
  local h="$home/.spoolway/$1" root="$work/roots/$1"
  mkdir -p "$h/queue" "$h/commands" "$root"
  git init -q "$root"
  printf 'id = "x"\nroot = "%s"\n' "$root" >"$h/project.toml"
  echo "$h" >"$root/.home"
  printf '{"dispatcher_pid": null, "tasks": [], "unparseable": []}' >"$h/queue-list.json"
}
# queue <label> <dispatcher pid or null> [<id> <step> <state>]...
queue() {
  local h="$home/.spoolway/$1" pid=$2 tasks=''
  shift 2
  while [ $# -ge 3 ]; do
    tasks+=$(jq -cn --arg i "$1" --arg s "$2" --arg t "$3" '{id: $i, stage: $s, state: $t}'),
    shift 3
  done
  printf '{"dispatcher_pid": %s, "tasks": [%s], "unparseable": []}' "$pid" "${tasks%,}" >"$h/queue-list.json"
}
# document <label> <id> <status log> [<handoff> [<frontmatter line>]]
document() {
  cat >"$home/.spoolway/$1/queue/$2.md" <<EOF
---
id: $2
title: 'feat: a task'
stage: blocked
branch: task/$2
worktree_path: $work/wt-$2
${5:-}
---

## Context

- text

## Status Log
$3

## Handoff
${4:-}

## Blocker
- 2026-01-01 00:00 → \`blocked\`: not part of the status log
EOF
}

cat >"$work/bin/spoolway" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
[ "${1:-}" = -C ] || exit 64
root=$2; shift 2
h=$(cat "$root/.home" 2>/dev/null) || exit 1
case "$1 $2" in
  "task contract") printf '{"output": {"dir": "%s/pending"}}' "$h" ;;
  "queue list")
    [ ! -f "$h/hang" ] || exec sleep 20
    [ ! -f "$h/broken" ] || { echo "cannot read the queue" >&2; exit 1; }
    cat "$h/queue-list.json" ;;
  *) echo "stub: unexpected call: $*" >&2; exit 64 ;;
esac
EOF
cp "$repo/tests/fake-gh.sh" "$work/bin/gh"
chmod +x "$work/bin/spoolway" "$work/bin/gh"
export CALLS="$work/calls" FAKE_GH_STATE="$work/gh-state" FAKE_GH_FIXTURES="$repo/tests/fixtures/gh" FAKE_GH_MISSES="$work/misses"
: >"$CALLS"

key() { printf '%s' "$1" | tr '/:' '__'; }
# pull <label> <id> <number> <state>: the branch of the task has that pull request.
pull() {
  local url="https://github.com/o/r/pull/$3"
  printf '%s' "$url" >"$FAKE_GH_STATE/pr-$(key "$work/roots/$1")-all-task-$2"
  printf '{"state": "%s"}' "$4" >"$FAKE_GH_STATE/$(key "$url").pr"
}

run() { # run <label> [args...]; sets out, status
  local cwd="$work/roots/$1"; shift
  out="$(cd "$cwd" && HOME="$home" PATH="$work/bin:$PATH" bash "$script" "$@" 2>"$work/err")"
  status=$?
}
snapshot() { find "$home" "$work/roots" -path '*/.git' -prune -o -type f -printf '%p %s %T@\n' | LC_ALL=C sort; }

# --- One project -------------------------------------------------------------------------------
project alpha
queue alpha $$ at-dod dod blocked twice dod paused red ci blocked hooked handover hook_failed capped merge blocked capped-bare review blocked nostep '' blocked agent implement blocked \
  kept handover blocked gated ci blocked capped-agent implement blocked capped-nostage '' blocked led-nostage '' blocked busy implement running
mkdir -p "$work/wt-at-dod"
document alpha at-dod '- 2026-12-01 10:00 → `implement`
- 2026-12-01 11:00 → `blocked`: waiting on a person, then resume it on the board' \
  '- `implement` — a note for nobody
- `dod` — needs a person: send the request
  and its second line
- `review` — review: fine'
document alpha twice '- 2026-12-01 01:00 → `paused`: `dod` reminded 3 times and never reported — its pane is `w1:p1`
- 2026-12-01 02:00 → `dod`: put back from the board
- 2026-12-01 03:00 → `paused`: paused from the board
- 2026-12-01 04:00 → `dod`: put back from the board
- 2026-12-01 05:00 → `paused`: `dod` reminded 3 times and never reported — its pane is `w2:p1`
- 2026-12-01 06:00 → `dod`: put back from the board
- 2026-12-01 07:00 → `paused`: `dod` reminded 3 times and never reported — its pane is `w3:p9`'
document alpha red '- 2026-12-01 01:00 → `ci`
- 2026-12-01 02:00 `ci` exited 1 — see '"$work"'/logs/first.log
- 2026-12-01 02:00 → `blocked`
- 2026-12-01 03:00 → `ci`: put back
- 2026-12-01 04:00 `ci` exited 1 — see '"$work"'/logs/second.log
- 2026-12-01 04:00 → `blocked`'
document alpha hooked '- 2026-12-01 01:00 → `hook_failed`: a "quoted" $(touch '"$work"'/evaluated) `back` \ reason'
document alpha busy '- 2026-12-01 01:00 → `implement`'
# A stop by a loop cap: one more line between the exit and the stop, at times a routing line too.
document alpha capped '- 2026-12-01 01:00 `merge` exited 126 — see /x/1.log
- 2026-12-01 01:00 → `repin`
- 2026-12-01 01:00 `repin` may not send this to `merge` a 4th time — `merge` has `loop: 3`; carrying on to `blocked`
- 2026-12-01 01:00 → `blocked`
- 2026-12-01 02:00 → `merge`: put back
- 2026-12-01 03:00 `merge` exited 126 — see /x/2.log
- 2026-12-01 03:00 `merge` may not send this to `repin` a 4th time — `repin` has `loop: 3`; carrying on to `blocked`
- 2026-12-01 03:00 → `blocked`'
# A loop cap no command exit led to takes no older one, from the start or the end of the log.
document alpha capped-bare '- 2026-12-01 01:00 `review` may not send this to `implement` a 4th time — carrying on to `blocked`
- 2026-12-01 01:00 → `blocked`
- 2026-12-01 02:00 `checks` exited 1 — see /x/3.log
- 2026-12-01 02:00 → `implement`
- 2026-12-01 03:00 → `checks`
- 2026-12-01 04:00 → `review`
- 2026-12-01 05:00 `review` may not send this to `implement` a 4th time — carrying on to `blocked`
- 2026-12-01 05:00 → `blocked`
- 2026-12-01 06:00 `ci` exited 9 — see /x/4.log'
document alpha nostep '- 2026-12-01 01:00 → `blocked`: no step in the queue'
# An agent step's stop, after a command step that left both of its logs behind.
mkdir -p "$work/logs"
printf 'see' >"$work/logs/checks.log"
document alpha agent '- 2026-12-01 01:00 `checks` exited 1 — see '"$work"'/logs/checks.log
- 2026-12-01 01:00 → `implement`
- 2026-12-01 02:00 → `blocked`: cannot go on'
printf 'old' >"$home/.spoolway/alpha/commands/agent · checks.log"
# A command step's exit whose command log is gone: the path the Status Log names.
printf 'see' >"$work/logs/kept.log"
document alpha kept '- 2026-12-01 01:00 `handover` exited 1 — see '"$work"'/logs/kept.log
- 2026-12-01 01:00 → `blocked`'
# A command step that blocks with a reason: its own log, not a newer one of another step.
document alpha gated '- 2026-12-01 01:00 → `blocked`: the pull request is not open'
printf 'ci' >"$home/.spoolway/alpha/commands/gated · ci.log"
touch -d '2026-12-01 01:00' "$home/.spoolway/alpha/commands/gated · ci.log"
printf 'other' >"$home/.spoolway/alpha/commands/gated · handover.log"
# A loop cap on an agent step, after a command step's exit: the exit is not the agent step's log.
document alpha capped-agent '- 2026-12-01 01:00 `checks` exited 1 — see '"$work"'/logs/checks.log
- 2026-12-01 01:00 → `implement`
- 2026-12-01 02:00 `implement` may not send this to `checks` a 4th time — `checks` has `loop: 3`; carrying on to `blocked`
- 2026-12-01 02:00 → `blocked`'
printf 'old' >"$home/.spoolway/alpha/commands/capped-agent · checks.log"
# The same loop cap with an empty stage: the step is the one the cap line names, not the exit's.
mkdir -p "$work/logs"
printf 'see' >"$work/logs/checks.log"
document alpha capped-nostage '- 2026-12-01 01:00 `checks` exited 1 — see '"$work"'/logs/checks.log
- 2026-12-01 01:00 → `implement`
- 2026-12-01 02:00 `implement` may not send this to `checks` a 4th time — `checks` has `loop: 3`; carrying on to `blocked`
- 2026-12-01 02:00 → `blocked`'
printf 'old' >"$home/.spoolway/alpha/commands/capped-nostage · checks.log"
# An empty stage with a command step's exit straight before the stop: that step's log is the stop's.
document alpha led-nostage '- 2026-12-01 01:00 `checks` exited 1
- 2026-12-01 01:00 → `blocked`'
printf 'own' >"$home/.spoolway/alpha/commands/led-nostage · checks.log"
printf 'old' >"$home/.spoolway/alpha/commands/red · checks.log"
printf 'new' >"$home/.spoolway/alpha/commands/red · ci.log"
printf 'env' >"$home/.spoolway/alpha/commands/red · handover.env"
touch -d '2026-12-01 01:00' "$home/.spoolway/alpha/commands/red · checks.log"
pull alpha at-dod 7 MERGED
pull alpha twice 8 OPEN

before="$(snapshot)"
run alpha
[ "$status" = 0 ] && pass "one project: exits 0" || fail "one project: exits 0" "exit=$status $(cat "$work/err") $out"
[ "$before" = "$(snapshot)" ] && pass "writes nothing" || fail "writes nothing"
check "text of a document is never evaluated" '[ ! -e "$work/evaluated" ]'
expect "one object, with the dispatcher of the project" \
  '(.projects | length) == 1 and .projects[0].dispatcher.running == true and (.projects[0].dispatcher.pid | type) == "number" and .errors == []'
expect "only blocked, paused and hook_failed tasks" '[.tasks[].id] == ["at-dod", "twice", "red", "hooked", "capped", "capped-bare", "nostep", "agent", "kept", "gated", "capped-agent", "capped-nostage", "led-nostage"]'
expect "project, step from the queue, state, time and reason of the last stop" \
  ".tasks[0] | .project == \"$work/roots/alpha\" and .step == \"dod\" and .state == \"blocked\" and .time == \"2026-12-01 11:00\" and .reason == \"waiting on a person, then resume it on the board\" and .times == 1"
expect "a task stopped at dod whose pull request is merged" \
  '.tasks[0].pull_request == {state: "MERGED", url: "https://github.com/o/r/pull/7"}'
expect "handoff notes for a person, with their continuation lines" \
  '.tasks[0].handoff == [{step: "dod", text: "needs a person: send the request\n  and its second line"}]'
expect "document and worktree" \
  "(.tasks[0].document == \"$home/.spoolway/alpha/queue/at-dod.md\") and .tasks[0].worktree == {path: \"$work/wt-at-dod\", present: true} and .tasks[1].worktree.present == false"
expect "the reason leaves out the pane id; times counts the run of equal reasons" \
  '.tasks[1] | .reason == "`dod` reminded 3 times and never reported" and .times == 2 and .time == "2026-12-01 07:00"'
expect "an open pull request" '.tasks[1].pull_request.state == "OPEN"'
expect "the reason falls back to the exited line, without its log path" \
  '.tasks[2] | .reason == "`ci` exited 1" and .times == 2'
expect "a task with an empty stage keeps its state, and its step is empty" \
  '.tasks[6] | .id == "nostep" and .step == "" and .state == "blocked"'
expect "a stop in an agent step takes no earlier command step's log" '.tasks[7] | .step == "implement" and .log == null'
expect "with no command log, the one the exit of the stop names" ".tasks[8].log == \"$work/logs/kept.log\""
expect "a command step that blocks with a reason has its own log" \
  ".tasks[9].log == \"$home/.spoolway/alpha/commands/gated · ci.log\""
expect "a loop cap on an agent step takes no log of the exit before it" '.tasks[10] | .id == "capped-agent" and .log == null'
expect "a loop cap with an empty stage takes no log of the exit before it" \
  '.tasks[11] | .id == "capped-nostage" and .step == "" and .log == null and .reason == "`checks` exited 1"'
expect "an empty stage keeps the log of the command step whose exit led to the stop" \
  ".tasks[12].log == \"$home/.spoolway/alpha/commands/led-nostage · checks.log\""
expect "the log is that of the command step whose exit led to the stop" \
  ".tasks[2].log == \"$home/.spoolway/alpha/commands/red · ci.log\""
expect "no pull request is none; no command log is null" '.tasks[2].pull_request == {state: "none", url: null} and .tasks[0].log == null'
expect "hook_failed, its reason verbatim" \
  '.tasks[3] | .state == "hook_failed" and (.reason | startswith("a \"quoted\" $(touch ")) and (.reason | endswith("`back` \\ reason"))'

expect "the exited line is found before a loop-cap line, with or without a routing line" \
  '.tasks[4] | .reason == "`merge` exited 126" and .times == 2'
expect "a loop cap with no exit before it takes no older one" '.tasks[5] | .reason == null and .times == 1'

run alpha at-dod
expect "a task id narrows to that task" '[.tasks[].id] == ["at-dod"] and .errors == []'
run alpha busy
check "a known task that is not stopped exits 0" '[ "$status" = 0 ]' "exit=$status"
expect "a known task that is not stopped lists nothing" '.tasks == [] and .errors == []'
run alpha nobody
check "an unknown task exits non-zero" '[ "$status" = 1 ]' "exit=$status"
expect "an unknown task is in the JSON" '.tasks == [] and (.errors | length) == 1 and .errors[0].task == "nobody"'

queue alpha 999999999 at-dod dod blocked
run alpha
expect "a stale dispatcher pid is not running" '.projects[0].dispatcher == {running: false, pid: null}'

# --- Pull request state that cannot be read ----------------------------------------------------
mv "$work/bin/gh" "$work/bin/gh.fake"
printf '#!/usr/bin/env bash\necho "no network" >&2\nexit 1\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"
run alpha
check "an unreadable pull request state does not fail the read" '[ "$status" = 0 ]' "exit=$status"
expect "an unreadable pull request state is unknown" '.tasks[0].pull_request == {state: "unknown", url: null}'
mv "$work/bin/gh.fake" "$work/bin/gh"
printf '#!/usr/bin/env bash\ncase "$2" in list) echo https://github.com/o/r/pull/7 ;; *) exit 1 ;; esac\n' >"$work/bin/gh.view"
chmod +x "$work/bin/gh.view"
mv "$work/bin/gh" "$work/bin/gh.fake"; mv "$work/bin/gh.view" "$work/bin/gh"
run alpha
expect "a pull request whose state cannot be read keeps its url" \
  '.tasks[0].pull_request == {state: "unknown", url: "https://github.com/o/r/pull/7"}'
mv "$work/bin/gh.fake" "$work/bin/gh"

# --- Every project -----------------------------------------------------------------------------
project beta
queue beta null other review paused
document beta other '- 2026-12-02 01:00 → `paused`: paused from the board'
project gone
printf 'id = "x"\nroot = "%s"\n' "$work/nowhere" >"$home/.spoolway/gone/project.toml"
mkdir -p "$home/.spoolway/logs"

run alpha
expect "without --all only the project of the directory is read" '[.tasks[].project] | unique | length == 1'
run alpha --all
check "--all: exits 0 when every project is read" '[ "$status" = 0 ]' "exit=$status $out"
expect "--all reads every project whose root exists" \
  '[.tasks[].id] == ["at-dod", "other"] and (.projects | length) == 2 and .errors == []'
run alpha other --all
expect "--all with a task finds it in any project, in either order" '[.tasks[].id] == ["other"] and .errors == []'
run alpha --all nobody
expect "--all with an unknown task reports it once" '(.errors | length) == 1 and .errors[0].task == "nobody"'

project stale
printf 'id = "x"\nroot = "%s"\n' "$work/roots/alpha" >"$home/.spoolway/stale/project.toml"
project broken
touch "$home/.spoolway/broken/broken"
project slow
touch "$home/.spoolway/slow/hang"
project rootless
printf 'id = "x"\n' >"$home/.spoolway/rootless/project.toml"
project odd
printf '{"dispatcher_pid": null, "tasks": [], "unparseable": ["half.md"]}' >"$home/.spoolway/odd/queue-list.json"
export STOPPED_TIMEOUT=2
run alpha --all
unset STOPPED_TIMEOUT
check "--all: an unreadable project exits non-zero" '[ "$status" = 1 ]' "exit=$status"
expect "what was read is still printed" '[.tasks[].id] == ["at-dod", "other"]'
expect "a failing, a hanging, a rootless, a rebound and an unparseable one are each an error" \
  '[.errors[] | .project | split("/") | last] | sort == ["broken", "odd", "rootless", "slow", "stale"]'

mkdir "$work/plain"
out="$(cd "$work/plain" && HOME="$home" PATH="$work/bin:$PATH" bash "$script" 2>"$work/err")"; status=$?
check "outside a project exits non-zero" '[ "$status" = 1 ]' "exit=$status"
expect "outside a project the error is in the JSON" '.tasks == [] and (.errors | length) == 1'

# --- Pull requests in extra repositories ---------------------------------------------------------
# repository <name>: a checkout beside the project's.
repository() { git init -q "$work/roots/$1"; }
# extra_pull <name> <id> <number> <state>: the branch of the task has that pull request there.
extra_pull() {
  local url="https://github.com/o/$1/pull/$3"
  printf '%s' "$url" >"$FAKE_GH_STATE/pr-$(key "$work/roots/$1")-all-task-$2"
  printf '{"state": "%s"}' "$4" >"$FAKE_GH_STATE/$(key "$url").pr"
}
project multi
mkdir -p "$work/roots/multi/.spoolway" "$work/roots/bare"
printf 'EXTRA_REPOS="o/lib-a lib-b, absent bare"\n' >"$work/roots/multi/.spoolway/companion.env"
repository lib-a
repository lib-b
queue multi null wide merge blocked narrow merge blocked
document multi wide '- 2026-12-01 01:00 → `blocked`' '' 'repos: [multi, o/lib-a, lib-b, absent, bare]'
document multi narrow '- 2026-12-01 01:00 → `blocked`' '' 'repos: [multi]'
extra_pull lib-a wide 3 OPEN

run multi
check "extra repositories: exits 0" '[ "$status" = 0 ]' "exit=$status $out"
expect "each extra repository of the task has its pull request; one that cannot be asked is unknown" \
  '.tasks[0].extra_pull_requests == [
     {repo: "lib-a", state: "OPEN", url: "https://github.com/o/lib-a/pull/3"},
     {repo: "lib-b", state: "none", url: null},
     {repo: "absent", state: "unknown", url: null},
     {repo: "bare", state: "unknown", url: null}]'
expect "the pull request of the project repository is unchanged" '.tasks[0].pull_request == {state: "none", url: null}'
expect "a task that names no extra repository has no extra entry" '.tasks[1].extra_pull_requests == []'

export EXTRA_REPOS=other
run multi --all
unset EXTRA_REPOS
expect "--all reads each project's own EXTRA_REPOS, not the caller's environment" \
  '[.tasks[] | select(.id == "wide") | .extra_pull_requests[].repo] == ["lib-a", "lib-b", "absent", "bare"]'
run alpha
expect "a mono-repo project has no extra entry" '[.tasks[].extra_pull_requests] | all(. == [])'

mv "$work/bin/gh" "$work/bin/gh.fake"
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"
run multi
expect "a gh that does not answer is unknown in every extra repository, never none" \
  '[.tasks[0].extra_pull_requests[].state] == ["unknown", "unknown", "unknown", "unknown"]'
mv "$work/bin/gh.fake" "$work/bin/gh"

document multi narrow '- 2026-12-01 01:00 → `blocked`' '' 'repos: [multi, typo]'
run multi narrow
check "a second entry that is no extra repository is an error" '[ "$status" = 1 ]' "exit=$status"
expect "and it names the task and the entry" '.errors | length == 1 and (.[0].task == "narrow") and (.[0].error | contains("typo"))'
: >"$work/roots/multi/.spoolway/companion.env"
run multi narrow
check "with no EXTRA_REPOS a second entry is still an error, never silence" '[ "$status" = 1 ]' "exit=$status"
expect "and it names the task and the entry it did not ask" '.errors | length == 1 and (.[0].task == "narrow") and (.[0].error | contains("typo"))'

run alpha --nope
check "an unknown flag is a usage error" '[ "$status" = 2 ] && [ -z "$out" ]'

check "the fake gh refused nothing" '[ ! -s "$FAKE_GH_MISSES" ]' "$(cat "$FAKE_GH_MISSES" 2>/dev/null)"

[ "$failures" = 0 ] || { echo "$failures failures"; exit 1; }
echo "all passed"
