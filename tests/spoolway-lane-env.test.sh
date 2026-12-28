#!/usr/bin/env bash
# Offline test for the lane environment: lib.sh's lane_env/require_scratch/task_scratch, the
# shipped lane-env.sh and the plugin's lane-env SessionStart hook. A lane resumed after a
# dispatcher restart, a reboot or a usage-limit stop has no SPOOLWAY_TASK and no
# SPOOLWAY_SCRATCH; the resolver infers them from the worktree path, and an empty scratch space
# fails loudly instead of resolving to `/`.
# Usage: tests/spoolway-lane-env.test.sh (needs bash, git and jq)

set -u
# Nothing from the caller's environment: the checks step runs this suite inside a task.
unset "${!SPOOLWAY_@}" COMPANION_ENV_FILE RUN_REPORT_REPO FINDINGS_REPO PAGES_DIR PAGES_LOG HOME_ROOT TILDE_ROOT HOMEDIR_ROOT
while IFS= read -r name; do
  case $name in *PIN_DRIFT*) unset "$name" ;; esac
done < <(compgen -e)
# The repositories below commit: give them an identity, so the test passes on a machine with none
# (a CI runner, a fresh container) as well as on a developer's.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

repo="$(cd "$(dirname "$0")/.." && pwd)"
lib="$repo/claude-plugin/spoolway/types/scripts/spoolway/lib.sh"
lane_env_sh="$repo/claude-plugin/spoolway/types/scripts/spoolway/lane-env.sh"
hook="$repo/claude-plugin/hooks/lane-env"
plugin="$repo/claude-plugin"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# --- A project home with a lane worktree, as spoolway cuts one --------------------------------

home="$work/home"
id=t1
mkdir -p "$home/queue" "$home/scratch/$id" "$home/worktrees/task-$id" "$work/main"
printf 'id = "x"\nroot = "%s"\n' "$work/main" > "$home/project.toml"
printf -- '---\nid: %s\nstage: implement\n---\n' "$id" > "$home/queue/$id.md"
git -C "$home/worktrees/task-$id" init -q -b "task/$id"
git -C "$home/worktrees/task-$id" commit -q --allow-empty -m init
wt="$home/worktrees/task-$id"

# run_lib <dir> <snippet>: source the shipped lib.sh with no SPOOLWAY_* set and run the snippet,
# which reads the directory as $dir.
run_lib() {
  local dir=$1 snippet=$2
  ( unset "${!SPOOLWAY_@}"; . "$lib"; eval "$snippet" ) > "$work/out" 2> "$work/err"
  rc=$?
}

# --- lib.sh: the resolver ---------------------------------------------------------------------

run_lib "$wt" 'lane_env "$dir"'
check "lane_env infers the task id" 'grep -qxF "export SPOOLWAY_TASK=t1" "$work/out"' "rc=$rc $(cat "$work/out" "$work/err")"
check "lane_env infers the task file" 'grep -qxF "export SPOOLWAY_TASK_FILE=$home/queue/t1.md" "$work/out"'
check "lane_env infers the scratch space" 'grep -qxF "export SPOOLWAY_SCRATCH=$home/scratch/t1" "$work/out"'
check "lane_env infers the worktree" 'grep -qxF "export SPOOLWAY_WORKTREE=$wt" "$work/out"'
check "lane_env infers the project root from project.toml" 'grep -qxF "export SPOOLWAY_REPO=$work/main" "$work/out"'

run_lib "$work/main" 'lane_env "$dir"'
check "lane_env fails outside a lane worktree" '[ $rc -ne 0 ] && [ ! -s "$work/out" ]' "rc=$rc $(cat "$work/out" "$work/err")"

run_lib "$wt" 'SPOOLWAY_TASK=kept; lane_env "$dir"'
check "lane_env keeps a value already set" 'grep -qxF "export SPOOLWAY_TASK=kept" "$work/out"'

run_lib "$wt" 'lane_scratch "$dir"'
check "lane_scratch prints the scratch space" '[ "$(cat "$work/out")" = "$home/scratch/t1" ]' "rc=$rc $(cat "$work/out" "$work/err")"

run_lib "$wt" 'lane_id "$dir"'
check "lane_id prints the task id" '[ "$(cat "$work/out")" = "t1" ]'

run_lib "$wt" 'lane_task_file "$dir"'
check "lane_task_file prints the task file" '[ "$(cat "$work/out")" = "$home/queue/t1.md" ]'

# --- lib.sh: the guard ------------------------------------------------------------------------

run_lib "$wt" 'require_scratch'
check "require_scratch fails loudly on an empty value" '[ $rc -ne 0 ] && grep -q "SPOOLWAY_SCRATCH is empty" "$work/err"' "rc=$rc $(cat "$work/err")"

run_lib "$wt" 'SPOOLWAY_SCRATCH=/tmp/s require_scratch'
check "require_scratch prints the value when set" '[ "$(cat "$work/out")" = "/tmp/s" ]'

run_lib "$wt" 'task_scratch ""'
check "task_scratch fails loudly when neither names a scratch space" '[ $rc -ne 0 ] && grep -q "no task file" "$work/err"' "rc=$rc $(cat "$work/err")"

run_lib "$wt" 'task_scratch "$home/queue/t1.md"'
check "task_scratch derives from the task file" '[ "$(cat "$work/out")" = "$home/scratch/t1" ]'

# --- lane-env.sh: sourced and executed --------------------------------------------------------

( cd "$wt" && unset "${!SPOOLWAY_@}"; . "$lane_env_sh" && printf '%s\n%s\n' "$SPOOLWAY_TASK" "$SPOOLWAY_SCRATCH" ) > "$work/out" 2> "$work/err"
check "sourced lane-env.sh sets the variables" '[ "$(sed -n 1p "$work/out")" = "t1" ] && [ "$(sed -n 2p "$work/out")" = "$home/scratch/t1" ]' "rc=$? $(cat "$work/out" "$work/err")"

( cd "$work/main" && unset "${!SPOOLWAY_@}"; . "$lane_env_sh" ) > "$work/out" 2> "$work/err"
rc=$?
check "sourced lane-env.sh fails loudly outside a lane worktree" '[ "$rc" -ne 0 ]' "rc=$rc $(cat "$work/err")"

( cd "$wt" && unset "${!SPOOLWAY_@}"; bash "$lane_env_sh" scratch ) > "$work/out" 2> "$work/err"
check "executed lane-env.sh scratch prints the scratch space" '[ "$(cat "$work/out")" = "$home/scratch/t1" ]' "rc=$? $(cat "$work/out" "$work/err")"

( cd "$wt" && unset "${!SPOOLWAY_@}"; bash "$lane_env_sh" ) > "$work/out" 2> "$work/err"
check "executed lane-env.sh prints the exports" 'grep -qxF "export SPOOLWAY_TASK=t1" "$work/out"' "rc=$? $(cat "$work/out" "$work/err")"

# --- the SessionStart hook --------------------------------------------------------------------

envfile="$work/env"
rm -f "$envfile"
printf '{"session_id":"t","cwd":"%s","hook_event_name":"SessionStart","source":"resume"}' "$wt" \
  | CLAUDE_PLUGIN_ROOT="$plugin" CLAUDE_ENV_FILE="$envfile" bash "$hook" > "$work/out" 2> "$work/err"
rc=$?
check "the hook exits 0 in a lane worktree" '[ "$rc" -eq 0 ]' "rc=$rc $(cat "$work/err")"
check "the hook writes the task id to CLAUDE_ENV_FILE" 'grep -qxF "export SPOOLWAY_TASK=t1" "$envfile"' "$(cat "$envfile" 2>/dev/null)"
check "the hook writes the scratch space to CLAUDE_ENV_FILE" 'grep -qxF "export SPOOLWAY_SCRATCH=$home/scratch/t1" "$envfile"'
check "the hook prints nothing on stdout" '[ ! -s "$work/out" ]' "$(cat "$work/out")"

rm -f "$envfile"
printf '{"session_id":"t","cwd":"%s","hook_event_name":"SessionStart"}' "$work/main" \
  | CLAUDE_PLUGIN_ROOT="$plugin" CLAUDE_ENV_FILE="$envfile" bash "$hook" > "$work/out" 2> "$work/err"
rc=$?
check "the hook does nothing outside a lane worktree" '[ "$rc" -eq 0 ] && [ ! -e "$envfile" ]' "rc=$rc $(cat "$work/err")"

# --- lib.sh: a variable that beats the settings file says so -----------------------------------

mkdir -p "$wt/.spoolway"
printf 'RUN_REPORT_REPO="acme/tracked"\r\nFINDINGS_REPO=acme/same\nPAGES_DIR=pages\nOWNER_LANGUAGE=\n' > "$wt/.spoolway/companion.env"

run_lib "$wt" 'cd "$dir"; RUN_REPORT_REPO=acme/inherited companion_env RUN_REPORT_REPO'
check "companion_env: standard output holds only the value" '[ "$(cat "$work/out")" = acme/inherited ]' "rc=$rc $(cat "$work/out" "$work/err")"
check "companion_env: names the variable and the file on standard error" \
  'grep -qF "RUN_REPORT_REPO" "$work/err" && grep -qF "$wt/.spoolway/companion.env" "$work/err"' "$(cat "$work/err")"
check "companion_env: never prints a value" '! grep -qE "acme/(inherited|tracked)" "$work/err"' "$(cat "$work/err")"
run_lib "$wt" 'cd "$dir"; FINDINGS_REPO=acme/same companion_env FINDINGS_REPO'
check "companion_env: silent when the variable and the file agree" '[ "$(cat "$work/out")" = acme/same ] && [ ! -s "$work/err" ]' "$(cat "$work/err")"
run_lib "$wt" 'cd "$dir"; companion_env RUN_REPORT_REPO; MATERIALIZING_REPO=acme/env companion_env MATERIALIZING_REPO'
check "companion_env: silent for the file alone and for the environment alone" \
  '[ "$(cat "$work/out")" = "$(printf "acme/tracked\nacme/env")" ] && [ ! -s "$work/err" ]' "$(cat "$work/out" "$work/err")"

# --- the SessionStart hook: inherited variables that differ ------------------------------------

# session <dir> [VAR=value]...: the hook as a session in <dir> starts it.
session() {
  local dir=$1; shift
  rm -f "$envfile"
  printf '{"session_id":"t","cwd":"%s","hook_event_name":"SessionStart"}' "$dir" \
    | env "$@" CLAUDE_PLUGIN_ROOT="$plugin" CLAUDE_ENV_FILE="$envfile" bash "$hook" > "$work/out" 2> "$work/err"
  rc=$?
}
listed() { jq -r .systemMessage "$work/out" | sed -n 's/^- //p' | tr '\n' ' '; }

session "$wt" RUN_REPORT_REPO=acme/inherited FINDINGS_REPO=acme/same PAGES_DIR=elsewhere \
  MATERIALIZING_REPO=acme/private SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false WIKI_PIN_DRIFT_BLOCK=false
check "the hook lists each inherited companion or drift variable that differs, and no other" \
  '[ $rc -eq 0 ] && [ "$(listed)" = "PAGES_DIR RUN_REPORT_REPO SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK WIKI_PIN_DRIFT_BLOCK " ]' "rc=$rc $(cat "$work/out" "$work/err")"
check "the hook tells the agent too, and prints no value" \
  'jq -e ".hookSpecificOutput.additionalContext == .systemMessage" "$work/out" > /dev/null && ! grep -qE "acme/|elsewhere|false" "$work/out"' "$(cat "$work/out")"
check "the hook still writes the lane environment" 'grep -qxF "export SPOOLWAY_TASK=t1" "$envfile"'
session "$wt" FINDINGS_REPO=acme/same
check "the hook prints nothing when no variable differs" '[ $rc -eq 0 ] && [ ! -s "$work/out" ]' "$(cat "$work/out" "$work/err")"
session "$wt" COMPANION_ENV_FILE="$work/other.env"
check "the hook lists COMPANION_ENV_FILE when it replaces the tracked file" '[ "$(listed)" = "COMPANION_ENV_FILE " ]' "$(cat "$work/out" "$work/err")"
session "$wt" COMPANION_ENV_FILE="$wt/.spoolway/companion.env"
check "the hook says nothing when COMPANION_ENV_FILE names the tracked file" '[ ! -s "$work/out" ]' "$(cat "$work/out")"
session "$work/main" RUN_REPORT_REPO=acme/inherited WIKI_PIN_DRIFT_BLOCK=false
check "the hook lists nothing outside a lane" '[ $rc -eq 0 ] && [ ! -s "$work/out" ]' "$(cat "$work/out")"

# A value the file writes with `$HOME` or `~` is the same setting once that prefix is expanded.
cat > "$wt/.spoolway/companion.env" <<'ENV'
HOME_ROOT=$HOME/trees
TILDE_ROOT="~/trees"
HOMEDIR_ROOT=$HOMEDIR/trees
WIKI_PIN_DRIFT_BLOCK=~
ENV
run_lib "$wt" 'cd "$dir"; HOME_ROOT=$HOME/trees companion_env HOME_ROOT; TILDE_ROOT=$HOME/trees companion_env TILDE_ROOT'
check "companion_env: silent when the variable is the file's value with \$HOME or ~ expanded" \
  '[ "$(cat "$work/out")" = "$(printf "%s\n%s" "$HOME/trees" "$HOME/trees")" ] && [ ! -s "$work/err" ]' "$(cat "$work/out" "$work/err")"
run_lib "$wt" 'cd "$dir"; HOME_ROOT=$HOME/other companion_env HOME_ROOT'
check "companion_env: a different path is still reported, and standard output holds only the value" \
  '[ "$(cat "$work/out")" = "$HOME/other" ] && grep -qF HOME_ROOT "$work/err"' "$(cat "$work/out" "$work/err")"
run_lib "$wt" 'cd "$dir"; HOMEDIR_ROOT=${HOME}DIR/trees companion_env HOMEDIR_ROOT'
check "companion_env: no other variable is expanded" 'grep -qF HOMEDIR_ROOT "$work/err"' "$(cat "$work/err")"
run_lib "$wt" 'cd "$dir"; companion_env HOME_ROOT; companion_env TILDE_ROOT'
check "companion_env: the file's value is printed as written" \
  '[ "$(cat "$work/out")" = "$(printf "%s\n%s" "\$HOME/trees" "~/trees")" ] && [ ! -s "$work/err" ]' "$(cat "$work/out" "$work/err")"
run_lib "$wt" 'export HOME_ROOT=$HOME/trees TILDE_ROOT=$HOME/trees HOMEDIR_ROOT=$HOME/trees WIKI_PIN_DRIFT_BLOCK=$HOME; inherited_settings "$dir"'
check "inherited_settings: leaves out a key that differs only by an unexpanded \$HOME or ~" \
  '[ "$(cat "$work/out")" = HOMEDIR_ROOT ]' "$(cat "$work/out" "$work/err")"
rm -rf "$wt/.spoolway"

# --- the prompts carry the preamble -----------------------------------------------------------

for p in "$repo"/claude-plugin/spoolway/types/setup/prompts/*/PROMPT.md; do
  [ -L "$(dirname "$p")" ] && continue
  if grep -qF '. scripts/spoolway/lane-env.sh || exit 1' "$p"; then
    pass "the prompt $(basename "$(dirname "$p")") names the lane-environment guard"
  else
    fail "the prompt $(basename "$(dirname "$p")") names the lane-environment guard"
  fi
done

[ "$failures" -eq 0 ] && printf 'all ok\n'
exit "$([ "$failures" -eq 0 ] && echo 0 || echo 1)"
