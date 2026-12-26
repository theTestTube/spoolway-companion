#!/usr/bin/env bash
# Drives claude-plugin/hooks/pin-drift offline against fixture consumers: a .spoolway/plugin.lock
# with a version and fixture installed_plugins.json records. The hook asks the pin-verdict module
# and turns its answer into a message, a warning or a deny. No settings.json is read.
# Usage: tests/pin-drift.test.sh

set -u
# The machine's own switch must not change what the hook answers here.
unset "${!SPOOLWAY_@}" PIN_DRIFT_PROTECTED

repo="$(cd "$(dirname "$0")/.." && pwd)"
hook="$repo/claude-plugin/hooks/pin-drift"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

LOCK_SHA=6d82bbc6b8dc4e68e243add65576aae977229766
ID=spoolway-companion@spoolway-companion

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }

# Fresh consumer + config dir: a companion lock at LOCK_SHA and a settings.json whose inline entry
# names another sha, which the hook must never read.
setup() {
  project="$work/$1/project"
  config="$work/$1/config"
  mkdir -p "$project/.claude" "$project/.spoolway" "$config/plugins"
  printf 'PIN_DRIFT_PROTECTED=.wiki/\n' > "$project/.spoolway/companion.env"
  printf '# Written by /spoolway-companion:spoolway-types\nplugin spoolway-companion\nrevision %s\nversion 0.1.0\n100644 abc\t.spoolway/pipelines/dev.yml\n' "$LOCK_SHA" > "$project/.spoolway/plugin.lock"
  cat > "$project/.claude/settings.json" <<JSON
{
  "enabledPlugins": {"$ID": true},
  "extraKnownMarketplaces": {
    "example-market": {"source": {"source": "settings", "name": "example-market", "plugins": [
      {"name": "spoolway-companion", "source": {"source": "git-subdir", "url": "https://example.com/x.git", "path": "claude-plugin", "sha": "1111111111111111111111111111111111111111"}}
    ]}}
  }
}
JSON
}

# installed <version> [extra jq filter]: a user-scope record, as Claude Code writes it.
installed() {
  jq -n --arg v "$1" '
    {version: 2, plugins: {"spoolway-companion@spoolway-companion": [
      {scope: "user", installPath: "/cache/x", version: $v,
       lastUpdated: "2026-09-11T00:00:00Z", gitCommitSha: "abc"}]}}' \
    | jq "${2:-.}" > "$config/plugins/installed_plugins.json"
}

lock_version() { printf 'plugin spoolway-companion\nrevision %s\nversion %s\n100644 abc\t.spoolway/pipelines/dev.yml\n' "$LOCK_SHA" "$1" > "$project/.spoolway/plugin.lock"; }
lock_noversion() { printf 'plugin spoolway-companion\nrevision %s\n100644 abc\t.spoolway/pipelines/dev.yml\n' "$LOCK_SHA" > "$project/.spoolway/plugin.lock"; }

run() { # run <mode> [stdin json]
  local stdin="${2:-}"
  [ -n "$stdin" ] || stdin="{\"session_id\":\"t\",\"cwd\":\"$project\",\"hook_event_name\":\"SessionStart\",\"source\":\"startup\"}"
  out="$(printf '%s' "$stdin" | CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" "$1")"
  status=$?
}

write_input() { # write_input <tool> <file_path>
  printf '{"session_id":"t","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"file_path":"%s","content":"x"}}' "$project" "$1" "$2"
}

expect_silent() { [ "$status" = 0 ] && [ -z "$out" ] && pass "$1" || fail "$1" "exit=$status out=$out"; }
expect_jq() { [ "$status" = 0 ] && jq -e "$2" <<<"$out" >/dev/null 2>&1 && pass "$1" || fail "$1" "exit=$status out=$out"; }
denied() { expect_jq "$1" '.hookSpecificOutput.permissionDecision == "deny"'; }
warned() { expect_jq "$1" '(.hookSpecificOutput.permissionDecision == null) and (.systemMessage | length > 0)'; }

# 1. The install matches the lock's version: nothing to say, nothing denied.
setup match
installed 0.1.0
run session-start; expect_silent "match: session start is silent, whatever an inline entry says"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "match: Write under .wiki/ passes"

# 2. Install newer: warn and name setup bump; never deny.
setup newer
installed 0.2.0
run session-start
expect_jq "newer: systemMessage names setup bump and no update command" \
  '.systemMessage | contains("setup bump") and (contains("claude plugin update") | not) and (contains("claude plugin marketplace update") | not)'
expect_jq "newer: systemMessage names both versions and says the install is ahead" \
  '.systemMessage | contains("install (0.2.0) is newer") and contains("0.1.0")'
expect_jq "newer: additionalContext says writes are not denied" \
  '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | contains("not denied")) and (.hookSpecificOutput.additionalContext | contains("setup bump"))'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; warned "newer: Write under .wiki/ is warned, not denied"
expect_jq "newer: the warning names setup bump and no update command" \
  '.systemMessage | contains("setup bump") and (contains("claude plugin update") | not)'
run pre-tool-use "$(write_input Write "$project/src/app.ts")"; expect_silent "newer: Write outside .wiki/ passes"
run pre-tool-use "$(write_input Write "$project/wiki/a.md")"; expect_silent "newer: Write under wiki/ (no dot) passes"

# 3. Install older: deny writes and name the update commands.
setup older
installed 0.0.9
run session-start
expect_jq "older: systemMessage names the update commands and the restart" \
  '.systemMessage | contains("claude plugin marketplace update spoolway-companion") and contains("claude plugin update spoolway-companion@spoolway-companion --scope user") and contains("restart Claude Code")'
expect_jq "older: it never proposes the project scope" '.systemMessage | contains("--scope project") | not'
expect_jq "older: additionalContext tells the agent to keep out of .wiki/" \
  '.hookSpecificOutput.additionalContext | contains("Do not write into .wiki/")'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "older: Write under .wiki/ is denied"
run pre-tool-use "$(write_input Edit ".wiki/index.md")"; denied "older: Edit of a relative .wiki/ path is denied"
expect_jq "older: deny reason carries the update command" '.hookSpecificOutput.permissionDecisionReason | contains("claude plugin update spoolway-companion@spoolway-companion --scope user")'
run pre-tool-use "$(write_input Write "$project/src/app.ts")"; expect_silent "older: Write outside .wiki/ passes"

# 3a. A lane whose step does not apply (applies.sh answers 1) gets no context to block on; one whose
# step applies still does, and the PreToolUse deny is the same for both.
printf -- '---\nid: demo\nbase: main\nskip_steps:\n  - spec\n---\n\n## Context\n' > "$work/lane-task.md"
export SPOOLWAY_TASK_FILE="$work/lane-task.md" SPOOLWAY_STEP=spec
run session-start
expect_jq "older, step skipped: the user is still told, the agent gets no context to block on" \
  '(.systemMessage | contains("install (0.0.9) is older")) and .hookSpecificOutput == null'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "older, step skipped: Write under .wiki/ is still denied"
export SPOOLWAY_STEP=implement
run session-start
expect_jq "older, step applies: the agent is still told to keep out of .wiki/" \
  '.hookSpecificOutput.additionalContext | contains("Do not write into .wiki/")'
unset SPOOLWAY_TASK_FILE SPOOLWAY_STEP

# 4. Undecidable: no user-scope record, or a lock without a version.
setup norecord
jq -n '{version: 2, plugins: {}}' > "$config/plugins/installed_plugins.json"
run session-start
expect_jq "undecidable (no record): the hook says it cannot decide and shows both remedies" \
  '.systemMessage | contains("cannot decide") and contains("setup bump") and contains("claude plugin update spoolway-companion@spoolway-companion --scope user")'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "undecidable (no record): Write under .wiki/ is denied"

setup noversion
lock_noversion
installed 0.1.0
run session-start
expect_jq "undecidable (no version): the message names setup bump to write one" \
  '.systemMessage | contains("cannot decide") and contains("setup bump")'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "undecidable (no version): Write under .wiki/ is denied"

# 5. The record-picking rule: only the newest user-scope record by lastUpdated; project records ignored.
setup records
installed 0.1.0 '.plugins["spoolway-companion@spoolway-companion"] += [
  {scope: "project", projectPath: "/elsewhere", lastUpdated: "2027-09-12T00:00:00Z", version: "9.9.9"}]'
run session-start; expect_silent "records: a newer project record is ignored"
installed 0.1.0 '.plugins["spoolway-companion@spoolway-companion"] += [
  {scope: "user", installPath: "/cache/old", lastUpdated: "2026-09-10T00:00:00Z", version: "0.0.9"}]'
run session-start; expect_silent "records: the newest user-scope record by lastUpdated decides, not the first"

# 6. No lock, or a lock of another plugin: nothing to compare.
setup nolock
installed 0.0.1
rm "$project/.spoolway/plugin.lock"
run session-start; expect_silent "no lock: silent, however far the install is"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "no lock: Write under .wiki/ passes"
printf 'plugin other-harness\nrevision %s\nversion 9.9.9\n' "$LOCK_SHA" > "$project/.spoolway/plugin.lock"
run session-start; expect_silent "another plugin's lock: silent"

# 7. No protected path: an older install is reported, nothing is denied.
setup unprotected
rm "$project/.spoolway/companion.env"
installed 0.0.9
run session-start
expect_jq "unprotected: systemMessage still carries the update command" '.systemMessage | contains("claude plugin update spoolway-companion@spoolway-companion --scope user")'
expect_jq "unprotected: additionalContext names no protected path" '.hookSpecificOutput.additionalContext | contains("Do not write into") | not'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "unprotected: Write under .wiki/ passes"

# 8. The environment wins over companion.env.
setup envwins
installed 0.0.9
out="$(write_input Write "$project/pages/a.md" | PIN_DRIFT_PROTECTED=pages CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" pre-tool-use)"; status=$?
denied "env wins: Write under the environment's path is denied"
out="$(write_input Write "$project/.wiki/a.md" | PIN_DRIFT_PROTECTED=pages CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" pre-tool-use)"; status=$?
expect_silent "env wins: Write under the file's path passes"

# 9. SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false in .spoolway/companion.env: an older or
# undecidable install warns under the protected path, never denies. A newer install is a warning
# with or without the switch. The environment variable opens nothing.
hatch() { printf 'PIN_DRIFT_PROTECTED=.wiki/\nSPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=%s\n' "$1" > "$project/.spoolway/companion.env"; }
setup warn
installed 0.0.9
hatch false
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
expect_jq "warn: an older install is warned, not denied, and says writes are allowed" \
  '(.hookSpecificOutput.permissionDecision == null) and (.hookSpecificOutput.additionalContext | contains("are allowed")) and (.systemMessage | contains("claude plugin update"))'
lock_noversion
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
expect_jq "warn: an undecidable install is warned, not denied" \
  '(.hookSpecificOutput.permissionDecision == null) and (.systemMessage | contains("are allowed"))'
run pre-tool-use "$(write_input Write "$project/src/app.ts")"; expect_silent "warn: Write outside the protected path stays silent"
lock_version 0.1.0
installed 0.2.0
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; warned "warn: a newer install warns whatever the switch"
installed 0.0.9
export SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=true
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; warned "hatch: the file opens it whatever the environment says"
hatch '"false"'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; warned "hatch: a quoted value in the file opens it"
export SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false
for value in "" true; do
  hatch "$value"
  run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
  expect_jq "hatch: the environment alone does not open it (file '$value'), and the deny says it is ignored" \
    '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("is ignored") and contains(".spoolway/companion.env"))'
done
run session-start
expect_jq "hatch: session start says the variable is ignored and names the file" \
  '.systemMessage | contains("is ignored") and contains(".spoolway/companion.env")'
printf 'SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false\n' > "$work/other.env"
out="$(write_input Write "$project/.wiki/a.md" | COMPANION_ENV_FILE="$work/other.env" CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" pre-tool-use)"; status=$?
denied "hatch: COMPANION_ENV_FILE does not redirect it"
unset SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK
hatch ""
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
expect_jq "block default: without the switch an older install is denied, with no note" \
  '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("ignored") | not)'

# 10. A write inside a bump's own checkout is judged by the lock that checkout carries.
installed 0.0.9
bump="$project/.git/spoolway-bump/aaaaaaaaaaaa"
mkdir -p "$bump/.spoolway"
printf 'plugin spoolway-companion\nrevision x\nversion 0.0.9\n' > "$bump/.spoolway/plugin.lock"
run pre-tool-use "$(write_input Write "$bump/.wiki/concepts/a.md")"; expect_silent "bump checkout: its lock matches the install, so the page pass is not denied"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "bump checkout: the session's own checkout stays denied"
lock_version 0.1.0
installed 0.3.0
printf 'plugin spoolway-companion\nrevision x\nversion 0.2.0\n' > "$bump/.spoolway/plugin.lock"
run pre-tool-use "$(write_input Write "$bump/.wiki/concepts/a.md")"; warned "bump checkout: its lock is older than the install, so the page pass is warned, not denied"
installed 0.0.9
printf 'plugin spoolway-companion\nrevision x\nversion 0.2.0\n' > "$bump/.spoolway/plugin.lock"
run pre-tool-use "$(write_input Write "$bump/.wiki/concepts/a.md")"; denied "bump checkout: a lock newer than the install is denied"
rm -rf "$project/.git"

# 11. settings.json is never read: an inline sha that disagrees changes nothing, and no file works too.
setup inline
installed 0.1.0
run session-start; expect_silent "inline sha: a settings.json that disagrees with the lock is not read"
rm "$project/.claude/settings.json"
run session-start; expect_silent "no settings.json: the lock and the record are enough"

# 12. Never blocks: broken inputs still exit 0.
setup broken
printf '{not json' > "$config/plugins/installed_plugins.json"
run session-start; expect_jq "broken install records: exit 0, the hook says it cannot decide" '(.systemMessage | contains("cannot decide"))'
run pre-tool-use 'garbage'; expect_silent "garbage stdin: exit 0, silent"
run nonsense; expect_silent "unknown mode: exit 0, silent"

printf '\n%d failure(s)\n' "$failures"
[ "$failures" = 0 ]
