#!/usr/bin/env bash
# Runs claude-plugin/skills/unblock/probe.sh offline: real `sleep` processes stand in for the
# dispatcher and the terminal session manager, and `spoolway` and `pgrep` are stubs. Checks the
# skill file too. Usage: tests/spoolway-unblock.test.sh   (needs bash, jq, Linux /proc)

set -u

unset "${!SPOOLWAY_@}" PIN_DRIFT_PROTECTED

repo="$(cd "$(dirname "$0")/.." && pwd)"
skilldir="$repo/claude-plugin/skills/unblock"
script="$skilldir/probe.sh"
work="$(mktemp -d)"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null; rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }
expect() { # expect <name> <jq filter> — true on $out
  if jq -e "$2" <<<"$out" >/dev/null 2>&1; then pass "$1"; else fail "$1" "filter: $2; out: $out"; fi
}

# --- Fixture --------------------------------------------------------------------------------
root="$work/checkout" home="$work/home/.spoolway/x-1"
mkdir -p "$root/.spoolway/pipelines" "$home/overrides" "$work/bin"
echo 'a = 1' >"$root/.spoolway/config.toml"
echo 'steps: []' >"$root/.spoolway/pipelines/developing.yml"
find "$root/.spoolway" "$home/overrides" -exec touch -d '2 days ago' {} +

cat >"$work/bin/spoolway" <<EOF
#!/usr/bin/env bash
[ "\$*" = "-C $root --json config path" ] || { echo "stub: unexpected call: \$*" >&2; exit 64; }
[ ! -f "$work/no-paths" ] || exit 1
printf '{"setup": "$root/.spoolway", "local": "$home/local", "overrides": "$home/overrides"}'
EOF
cat >"$work/bin/pgrep" <<EOF
#!/usr/bin/env bash
case "\${*: -1}" in
  herdr) cat "$work/herdr.pids" 2>/dev/null ;;
  *) exit 1 ;;
esac
EOF
# Stands in for both `herdr server` and a herdr client: only its arguments differ.
printf '#!/usr/bin/env bash\nexec -a herdr sleep 300\n' >"$work/bin/client"
printf '#!/usr/bin/env bash\ntrap "kill \\$!" EXIT\nsleep 300 & wait $!\n' >"$work/bin/herdr"
chmod +x "$work/bin/spoolway" "$work/bin/pgrep" "$work/bin/client" "$work/bin/herdr"

# The decoy is one value whose second line looks like a drift variable: a line-based filter leaks it.
decoy=$'first line\nPIN_DRIFT_PROTECTED=DECOY-LEAK'
env -i SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false API_TOKEN=SECRET-LEAK "OTHER=$decoy" sleep 300 &
dispatcher=$!
env -i "PATH=$PATH" PIN_DRIFT_PROTECTED=.wiki DB_PASSWORD=SECRET-LEAK "$work/bin/herdr" server &
server=$!
env -i "PATH=$PATH" "$work/bin/client" &
client=$!
pids+=("$dispatcher" "$server" "$client")
printf '%s\n%s\n' "$server" "$client" >"$work/herdr.pids"
sleep 1

run() {
  out=$(PATH="$work/bin:$PATH" PIN_DRIFT_PROTECTED=own-dir API_TOKEN=SECRET-LEAK bash "$script" "$@" 2>"$work/err")
  status=$?
}

# --- The variable filter --------------------------------------------------------------------
run "$root" "$dispatcher"
check "exits 0" '[ "$status" = 0 ]' "exit=$status $(cat "$work/err")"
check "no unrelated variable, secret or decoy reaches the output" \
  '! grep -qE "LEAK|API_TOKEN|DB_PASSWORD|OTHER|HOME|first line" <<<"$out$(cat "$work/err")"' "$out"
expect "own environment: the set name with its value, the unset one null" \
  '.environment.own | .state == "read" and .variables == {SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK: null, PIN_DRIFT_PROTECTED: "own-dir"}'
expect "dispatcher environment: the decoy line is not read as a variable" \
  '.environment.dispatcher | .state == "read" and .variables == {SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK: "false", PIN_DRIFT_PROTECTED: null}'
expect "session manager: the server only" \
  "[.environment.session_managers[] | .pid] == [$server] and .environment.session_managers[0].variables.PIN_DRIFT_PROTECTED == \".wiki\""

# --- Dispatcher against the last change -----------------------------------------------------
expect "unchanged files: not started before a change" \
  '.dispatcher | .running and .started_before_change == false and .loaded_before_change == false'
sleep 2
touch "$root/.spoolway/pipelines/developing.yml"
run "$root" "$dispatcher"
expect "a pipeline changed after the start" \
  '.dispatcher | .started_before_change and .loaded_before_change and (.last_change.file | endswith("pipelines/developing.yml"))'
sleep 2
echo '{}' >"$home/dispatch-pipelines.json"
run "$root" "$dispatcher"
expect "reloaded since the change: started before it, but loaded after" \
  '.dispatcher | .started_before_change and .loaded_before_change == false'
sleep 2
mkdir "$home/overrides/prompts"
echo x >"$home/overrides/prompts/p.md"
echo x >"$home/overrides/.config.toml.swp"
run "$root" "$dispatcher"
expect "a prompt override or a swap file is not a change the dispatcher loads" '.dispatcher.loaded_before_change == false'
# Editor files among the pipelines, kept or gone again, move a directory's time but change nothing.
: >"$root/.spoolway/pipelines/.developing.yml.swp"
rm "$root/.spoolway/pipelines/.developing.yml.swp"
run "$root" "$dispatcher"
expect "a swap file gone from the pipelines is no change" '.dispatcher.loaded_before_change == false'
mkdir "$home/overrides/pipelines"
echo x >"$home/overrides/pipelines/developing.yml~"
echo x >"$home/overrides/pipelines/.#developing.yml"
run "$root" "$dispatcher"
expect "nor is a backup or a lock file among the override pipelines" '.dispatcher.loaded_before_change == false'

# A removed pipeline has no time: it shows against what the dispatcher says it loaded.
snapshot() { # snapshot <dispatcher pid it belongs to>
  jq -n --arg lock "$1"$'\n0\nattended\n' \
    '{lock: $lock, sources: {"developing.yml": "steps: []", "gone.yml": "steps: []"}}' >"$home/dispatch-pipelines.json"
}
snapshot "$dispatcher"
run "$root" "$dispatcher"
expect "a loaded pipeline with no file left is a change" \
  '.dispatcher | .removed == ["gone.yml"] and .loaded_before_change and .started_before_change'
# The snapshot keys a machine-local pipeline by its layer, so its bare name neither finds it nor
# stands in for a repository pipeline of the same name.
mkdir -p "$home/local/pipelines"
echo 'steps: []' >"$home/local/pipelines/mine.yml"
echo 'steps: []' >"$home/local/pipelines/gone.yml"
touch -d '2 days ago' "$home/local/pipelines/mine.yml" "$home/local/pipelines/gone.yml"
jq -n --arg lock "$dispatcher"$'\n0\nattended\n' \
  '{lock: $lock, sources: {"developing.yml": "steps: []", "local/pipelines/mine.yml": "steps: []"}}' >"$home/dispatch-pipelines.json"
run "$root" "$dispatcher"
expect "a machine-local pipeline that is there is not removed" \
  '.dispatcher | .removed == [] and .loaded_before_change == false'
jq -n --arg lock "$dispatcher"$'\n0\nattended\n' \
  '{lock: $lock, sources: {"gone.yml": "steps: []", "local/pipelines/lost.yml": "steps: []"}}' >"$home/dispatch-pipelines.json"
run "$root" "$dispatcher"
expect "a gone local pipeline is removed, and a local file does not mask a repository one" \
  '.dispatcher | .removed == ["gone.yml", "local/pipelines/lost.yml"] and .loaded_before_change'
rm -r "$home/local"
snapshot 1
run "$root" "$dispatcher"
expect "another dispatcher's snapshot judges no removal" '.dispatcher | .removed == [] and .loaded_before_change == false'
echo '{}' >"$home/dispatch-pipelines.json"
sleep 2

echo 'b = 2' >"$home/overrides/config.toml"
run "$root" "$dispatcher"
expect "an override changed after the reload" \
  '.dispatcher | .loaded_before_change and (.last_change.file | endswith("overrides/config.toml"))'

# --- What cannot be read ----------------------------------------------------------------------
run "$root"
expect "no dispatcher pid: not running, nothing judged" \
  '.environment.dispatcher.state == "not running" and (.dispatcher | .running == false and .started_before_change == null)'
run "$root" 999999999
expect "a dead pid: not running" '.environment.dispatcher.state == "not running" and .dispatcher.running == false'
touch "$work/no-paths"
run "$root" "$dispatcher"
check "no folders from spoolway: exit 1" '[ "$status" = 1 ]'
expect "and the change is unknown, not false" '.dispatcher | .started_before_change == null and .loaded_before_change == null'
rm "$work/no-paths"
run
check "no arguments: usage, exit 2" '[ "$status" = 2 ] && [ -z "$out" ]'

# --- The skill file ---------------------------------------------------------------------------
skill="$skilldir/SKILL.md"
front="$(awk 'NR == 1 && $0 == "---" {on = 1; next} on && $0 == "---" {exit} on' "$skill")"
check "skill: named unblock, with a description for the model" 'grep -qx "name: unblock" <<<"$front" && grep -q "^description: ." <<<"$front"'
check "skill: a person and the model can start it" '! grep -qE "^(disable-model-invocation|user-invocable):" <<<"$front"'
check "skill: takes an optional task id" 'grep -q "^argument-hint: .*\[<task>\]" <<<"$front"'
# Every script path the file holds, `<base>/` standing for the skill's own directory.
named=$(grep -oE '[A-Za-z0-9_./<>-]+\.sh\b' "$skill" | sed 's|^<base>/||' | LC_ALL=C sort -u)
for s in probe.sh stopped.sh pin-verdict.sh repair.sh; do
  if grep -qE "(^|/)${s//./\\.}\$" <<<"$named"; then pass "skill: names $s"; else fail "skill: names $s"; fi
done
while IFS= read -r path; do
  if [ -n "$path" ] && [ -f "$skilldir/$path" ]; then pass "skill: the script it names exists: $path"; else fail "skill: the script it names exists: $path"; fi
done <<<"$named"

[ "$failures" -eq 0 ] && { echo "all unblock checks passed"; exit 0; }
echo "$failures unblock check(s) failed"; exit 1
