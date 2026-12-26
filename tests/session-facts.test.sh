#!/usr/bin/env bash
# Offline test for the plugin's session-facts SessionStart hook, run whole against throwaway
# checkouts with a fake `spoolway` on PATH.
# Usage: tests/session-facts.test.sh (needs bash, git, jq and timeout)

set -u
# Nothing from the caller's environment: the checks step runs this suite inside a task.
unset "${!SPOOLWAY_@}" CLAUDE_PROJECT_DIR CLAUDE_CONFIG_DIR CLAUDE_ENV_FILE CLAUDE_PLUGIN_ROOT COMPANION_ENV_FILE
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

repo="$(cd "$(dirname "$0")/.." && pwd)"
hook="$repo/claude-plugin/hooks/session-facts"
work="$(cd -P "$(mktemp -d)" && pwd)"
alive=""
trap '[ -z "$alive" ] || kill "$alive" 2>/dev/null; rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# --- A HOME, a registered checkout and a lane worktree of it -----------------------------------

export HOME="$work/fakehome"
state="$HOME/.spoolway/x-abc"
main="$work/main"
wt="$state/worktrees/task-t1"
mkdir -p "$state/queue" "$state/worktrees" "$HOME/.claude/plugins"
printf 'id = "abc"\nroot = "%s"\n' "$main" > "$state/project.toml"
printf -- '---\nid: t1\nstage: implement\n---\n' > "$state/queue/t1.md"

git init -q -b main "$main"
mkdir -p "$main/.spoolway" "$main/sub"
printf 'plugin spoolway-companion\nversion 0.1.0\n' > "$main/.spoolway/plugin.lock"
git -C "$main" add -A
git -C "$main" commit -q -m init
printf '%s\n' "$main" > "$main/.git/spoolway-root"
git -C "$main" worktree add -q -b task/t1 "$wt"

installed="$HOME/.claude/plugins/installed_plugins.json"
install_version() {
  printf '{"plugins":{"spoolway-companion@spoolway-companion":[{"scope":"user","version":"%s"}]}}\n' "$1" > "$installed"
}
install_version 0.1.0

# --- A fake spoolway --------------------------------------------------------------------------

bin="$work/bin"
mkdir -p "$bin"
cat > "$bin/spoolway" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$FAKE_ARGS"
case ${FAKE_MODE:-stopped} in
  stopped) echo '{"dispatcher_pid": null, "tasks": []}' ;;
  running) printf '{"dispatcher_pid": %s, "tasks": []}\n' "$FAKE_PID" ;;
  garbage) echo 'no spoolway project found' ;;
  failing) exit 1 ;;
  hang) trap '' TERM; sleep 60; : ;;
esac
FAKE
chmod +x "$bin/spoolway"
export FAKE_ARGS="$work/args"
sleep 120 & alive=$!
export FAKE_PID=$alive
export PATH="$bin:$PATH"

# session <dir> [VAR=value]...: the hook as a session in <dir> starts it.
session() {
  local dir=$1 start; shift
  start=$SECONDS
  printf '{"session_id":"t","cwd":"%s","hook_event_name":"SessionStart"}' "$dir" \
    | (cd "$dir" && env "$@" bash "$hook") > "$work/out" 2> "$work/err"
  rc=$?
  took=$((SECONDS - start))
}
fact() { sed -n "s/^$1: //p" "$work/out"; }
# shape <name>: every block exits 0, says nothing on stderr and holds at most eight lines.
shape() {
  check "$1: exit 0, at most eight lines, nothing on standard error" \
    '[ $rc -eq 0 ] && [ "$(wc -l < "$work/out")" -le 8 ] && [ ! -s "$work/err" ]' "rc=$rc $(cat "$work/out" "$work/err")"
}

# --- a main checkout --------------------------------------------------------------------------

session "$main"
shape "main checkout"
check "main checkout: path, branch and registered checkout" \
  '[ "$(fact path)" = "$main" ] && [ "$(fact branch)" = main ] && [ "$(fact "registered checkout")" = "$main" ]' "$(cat "$work/out")"
check "main checkout: no lane line" '! grep -q "^lane:" "$work/out"' "$(cat "$work/out")"
check "main checkout: dispatcher stopped and pin match" \
  '[ "$(fact dispatcher)" = stopped ] && [ "$(fact pin)" = match ]' "$(cat "$work/out")"
check "spoolway is asked about the registered checkout" \
  '[ "$(cat "$FAKE_ARGS")" = "-C $main --json queue list" ]' "$(cat "$FAKE_ARGS")"
session "$main/sub"
check "a subdirectory: its own path, the same checkout" \
  '[ "$(fact path)" = "$main/sub" ] && [ "$(fact "registered checkout")" = "$main" ]' "$(cat "$work/out")"

# --- a lane -----------------------------------------------------------------------------------

session "$wt" FAKE_MODE=running
shape "lane"
check "lane: branch, registered checkout, task and step" \
  '[ "$(fact branch)" = task/t1 ] && [ "$(fact "registered checkout")" = "$main" ] && [ "$(fact lane)" = "task t1, step implement" ]' "$(cat "$work/out")"
check "lane: a running dispatcher says since when" \
  'fact dispatcher | grep -qE "^running since [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$"' "$(cat "$work/out")"

session "$main" FAKE_MODE=running FAKE_PID=999999999
check "a pid that is gone is a stopped dispatcher" '[ "$(fact dispatcher)" = stopped ]' "$(cat "$work/out")"

# --- a detached HEAD --------------------------------------------------------------------------

sha="$(git -C "$main" rev-parse --short HEAD)"
git -C "$main" checkout -q --detach
session "$main"
shape "detached HEAD"
check "detached HEAD names the commit" '[ "$(fact branch)" = "detached HEAD at $sha" ]' "$(cat "$work/out")"
git -C "$main" checkout -q main

# --- the pin verdict --------------------------------------------------------------------------

install_version 0.2.0
session "$main"
check "a newer install is the module's verdict alone" '[ "$(fact pin)" = "install newer" ] && ! grep -qE "0\.[12]\.0|setup bump" "$work/out"' "$(cat "$work/out")"
install_version 0.0.9
session "$main"
check "an older install" '[ "$(fact pin)" = "install older" ]' "$(cat "$work/out")"
rm "$installed"
session "$main"
check "no install record is the module's undecidable" '[ "$(fact pin)" = undecidable ]' "$(cat "$work/out")"
install_version 0.1.0
printf 'plugin spoolway-companion\n' > "$main/.spoolway/plugin.lock"
session "$main"
check "a lock without a version is undecidable" '[ "$(fact pin)" = undecidable ]' "$(cat "$work/out")"
printf 'plugin spoolway-companion\nversion 0.1.0\n' > "$main/.spoolway/plugin.lock"
mv "$main/.spoolway/plugin.lock" "$work/lock"
session "$main"
check "a missing lock is unknown" '[ "$(fact pin)" = unknown ]' "$(cat "$work/out")"
mv "$work/lock" "$main/.spoolway/plugin.lock"

# --- a checkout spoolway does not know ---------------------------------------------------------

mv "$main/.git/spoolway-root" "$work/stamp"
rm -f "$FAKE_ARGS"
session "$main"
check "no registered checkout: it and the dispatcher are unknown, and spoolway is not run" \
  '[ "$(fact "registered checkout")" = unknown ] && [ "$(fact dispatcher)" = unknown ] && [ ! -e "$FAKE_ARGS" ]' "$(cat "$work/out")"
mv "$work/stamp" "$main/.git/spoolway-root"

# --- a spoolway that fails or hangs -----------------------------------------------------------

for mode in failing garbage; do
  session "$main" FAKE_MODE=$mode
  check "a $mode spoolway: the dispatcher is unknown" '[ $rc -eq 0 ] && [ "$(fact dispatcher)" = unknown ]' "$(cat "$work/out")"
done

session "$wt" FAKE_MODE=hang
shape "a spoolway that hangs"
check "a spoolway that hangs: unknown within the hook's time limit" \
  '[ "$(fact dispatcher)" = unknown ] && [ "$took" -lt "$(jq ".hooks.SessionStart[].hooks[] | select(.command | test(\"session-facts\")) | .timeout" "$repo/claude-plugin/hooks/hooks.json")" ] && [ "$took" -lt 15 ]' "took=$took $(cat "$work/out")"
check "a spoolway that hangs: the other facts still print" \
  '[ "$(fact branch)" = task/t1 ] && [ "$(fact pin)" = match ]' "$(cat "$work/out")"

# --- a jq that hangs, and a ps that fails ------------------------------------------------------

limit="$(jq '.hooks.SessionStart[].hooks[] | select(.command | test("session-facts")) | .timeout' "$repo/claude-plugin/hooks/hooks.json")"
mkdir -p "$work/hangjq" "$work/failps"
printf '#!/usr/bin/env bash\ntrap "" TERM; sleep 60; :\n' > "$work/hangjq/jq"
printf '#!/usr/bin/env bash\nexit 1\n' > "$work/failps/ps"
chmod +x "$work/hangjq/jq" "$work/failps/ps"

session "$main" PATH="$work/hangjq:$PATH"
shape "a jq that hangs"
check "a jq that hangs: dispatcher and pin are unknown, the rest prints within the hook's time limit" \
  '[ "$took" -lt "$limit" ] && [ "$(fact path)" = "$main" ] && [ "$(fact branch)" = main ] && [ "$(fact "registered checkout")" = "$main" ] && [ "$(fact dispatcher)" = unknown ] && [ "$(fact pin)" = unknown ]' "took=$took $(cat "$work/out")"

session "$main" FAKE_MODE=running PATH="$work/failps:$PATH"
shape "a ps that fails"
check "a ps that fails: a live dispatcher is running since unknown" \
  '[ "$(fact dispatcher)" = "running since unknown" ]' "$(cat "$work/out")"

# --- a missing tool ---------------------------------------------------------------------------

# without <tool>...: a PATH holding the hook's tools but those named.
without() {
  local dir="$work/without" tool
  rm -rf "$dir"; mkdir -p "$dir"
  for tool in bash env cat git jq timeout sed head tail awk sort ps date sleep spoolway; do
    case " $* " in *" $tool "*) continue ;; esac
    ln -s "$(command -v "$tool")" "$dir/$tool"
  done
  printf '%s' "$dir"
}
session "$main" PATH="$(without spoolway)"
check "no spoolway: the dispatcher is unknown" '[ $rc -eq 0 ] && [ "$(fact dispatcher)" = unknown ] && [ "$(fact branch)" = main ]' "$(cat "$work/out" "$work/err")"
session "$main" PATH="$(without jq)"
check "no jq: dispatcher and pin are unknown, the rest prints" \
  '[ $rc -eq 0 ] && [ "$(fact path)" = "$main" ] && [ "$(fact dispatcher)" = unknown ] && [ "$(fact pin)" = unknown ]' "$(cat "$work/out" "$work/err")"
session "$main" PATH="$(without git)"
check "no git: branch and registered checkout are unknown, the rest prints" \
  '[ $rc -eq 0 ] && [ "$(fact branch)" = unknown ] && [ "$(fact "registered checkout")" = unknown ] && [ "$(fact pin)" = match ]' "$(cat "$work/out" "$work/err")"
install_version 0.2.0
for tool in sed head sort tail; do
  session "$main" PATH="$(without $tool)"
  shape "no $tool"
  check "no $tool: the pin is unknown" '[ "$(fact pin)" = unknown ]' "$(cat "$work/out" "$work/err")"
done
install_version 0.1.0
session "$main" PATH="$(without timeout)"
check "no timeout: nothing runs unbounded" '[ $rc -eq 0 ] && [ "$(fact dispatcher)" = unknown ] && [ "$(fact branch)" = unknown ] && [ "$(fact pin)" = unknown ]' "$(cat "$work/out" "$work/err")"

# --- outside spoolway -------------------------------------------------------------------------

mkdir -p "$work/plain"
session "$work/plain"
check "a directory outside any checkout prints nothing" '[ $rc -eq 0 ] && [ ! -s "$work/out" ]' "$(cat "$work/out" "$work/err")"
git init -q "$work/plain"
session "$work/plain"
check "a checkout without .spoolway/ prints nothing" '[ $rc -eq 0 ] && [ ! -s "$work/out" ]' "$(cat "$work/out" "$work/err")"
git init -q "$HOME"
session "$HOME"
check "a home under git is no checkout for spoolway's own state" '[ $rc -eq 0 ] && [ ! -s "$work/out" ]' "$(cat "$work/out" "$work/err")"
rm -rf "$HOME/.git"

# --- it writes nothing ------------------------------------------------------------------------

snapshot() { find "$main" "$HOME" -exec stat -c '%n %s %Y' {} + | sort; }
rm -f "$FAKE_ARGS"
before="$(snapshot)"
session "$wt" CLAUDE_ENV_FILE="$work/envfile"
session "$main" CLAUDE_ENV_FILE="$work/envfile"
check "the hook writes nothing" '[ "$(snapshot)" = "$before" ] && [ ! -e "$work/envfile" ]'

[ "$failures" -eq 0 ] && printf 'all ok\n'
exit "$([ "$failures" -eq 0 ] && echo 0 || echo 1)"
