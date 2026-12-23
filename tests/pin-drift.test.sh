#!/usr/bin/env bash
# Drives claude-plugin/hooks/pin-drift offline against fixture consumers: a .spoolway/plugin.lock,
# fixture installed_plugins.json records and a stub `claude` CLI. No settings.json is read.
# Usage: tests/pin-drift.test.sh

set -u
# The machine's own switch must not change what the hook answers here.
unset SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK PIN_DRIFT_PROTECTED "${!SPOOLWAY_@}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
hook="$repo/claude-plugin/hooks/pin-drift"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

LOCK_SHA=6d82bbc6b8dc4e68e243add65576aae977229766
OTHER_SHA=1111111111111111111111111111111111111111
ID=spoolway-companion@spoolway-companion

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }

# Fresh consumer + config dir: a lock at LOCK_SHA, and a settings.json whose inline entry names
# another sha, which the hook must never read.
setup() {
  project="$work/$1/project"
  config="$work/$1/config"
  bin="$work/$1/bin"
  mkdir -p "$project/.claude" "$project/.spoolway" "$config/plugins" "$bin"
  printf 'PIN_DRIFT_PROTECTED=.wiki/\n' >"$project/.spoolway/companion.env"
  printf '# Written by /spoolway-companion:spoolway-types\nplugin spoolway-companion\nrevision %s\n100644 abc\t.spoolway/pipelines/dev.yml\n' "$LOCK_SHA" >"$project/.spoolway/plugin.lock"
  cat >"$project/.claude/settings.json" <<JSON
{
  "enabledPlugins": {"$ID": true},
  "extraKnownMarketplaces": {
    "example-market": {"source": {"source": "settings", "name": "example-market", "plugins": [
      {"name": "spoolway-companion", "source": {"source": "git-subdir", "url": "https://example.com/x.git", "path": "claude-plugin", "sha": "$OTHER_SHA"}}
    ]}}
  }
}
JSON
  # Stub CLI: fails unless a plugin list fixture exists.
  cat >"$bin/claude" <<STUB
#!/usr/bin/env bash
[ -f "$work/$1/list.json" ] && cat "$work/$1/list.json" && exit 0
exit 1
STUB
  chmod +x "$bin/claude"
}

installed() { # installed <json sha|null> [extra jq filter]: a user-scope record, as Claude Code writes it
  jq -n --argjson s "$1" '
    {version: 2, plugins: {"spoolway-companion@spoolway-companion": [
      {scope: "user", installPath: "/cache/x", version: "6d82bbc6b8dc-afc78acc", lastUpdated: "2026-09-11T00:00:00Z", gitCommitSha: $s}]}}' \
    | jq "${2:-.}" >"$config/plugins/installed_plugins.json"
}

run() { # run <mode> [stdin json]
  local stdin="${2:-}"
  [ -n "$stdin" ] || stdin="{\"session_id\":\"t\",\"cwd\":\"$project\",\"hook_event_name\":\"SessionStart\",\"source\":\"startup\"}"
  out="$(printf '%s' "$stdin" | PATH="$bin:$PATH" CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" "$1")"
  status=$?
}

write_input() { # write_input <tool> <file_path>
  printf '{"session_id":"t","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"file_path":"%s","content":"x"}}' "$project" "$1" "$2"
}

expect_silent() { [ "$status" = 0 ] && [ -z "$out" ] && pass "$1" || fail "$1" "exit=$status out=$out"; }
expect_jq() { [ "$status" = 0 ] && jq -e "$2" <<<"$out" >/dev/null 2>&1 && pass "$1" || fail "$1" "exit=$status out=$out"; }
denied() { expect_jq "$1" '.hookSpecificOutput.permissionDecision == "deny"'; }

# 1. The install is the lock's revision: nothing to say, nothing denied.
setup match
installed "\"$LOCK_SHA\""
run session-start; expect_silent "match: session start is silent, whatever an inline entry says"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "match: Write under .wiki/ passes"

# 2. Drift: the lock moved (or the install did), the other did not.
setup drift
installed "\"$OTHER_SHA\""
run session-start
expect_jq "drift: systemMessage carries the user-scope update commands and the restart" \
  '.systemMessage | contains("claude plugin marketplace update spoolway-companion") and contains("claude plugin update spoolway-companion@spoolway-companion --scope user") and contains("restart Claude Code")'
expect_jq "drift: systemMessage names the installed and the locked revision, with both remedies when the direction is unknown" \
  '.systemMessage | contains("installed 111111111111") and contains("plugin.lock holds 6d82bbc6b8dc") and contains("setup bump")'
expect_jq "drift: it never proposes the project scope" '.systemMessage | contains("--scope project") | not'
expect_jq "drift: additionalContext tells the agent to keep out of .wiki/" \
  '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | contains("Do not write into .wiki/"))'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "drift: Write under .wiki/ is denied"
run pre-tool-use "$(write_input Edit ".wiki/index.md")"; denied "drift: Edit of a relative .wiki/ path is denied"
expect_jq "drift: deny reason carries the update command" '.hookSpecificOutput.permissionDecisionReason | contains("claude plugin update spoolway-companion@spoolway-companion --scope user")'
run pre-tool-use "$(write_input Write "$project/src/app.ts")"; expect_silent "drift: Write outside .wiki/ passes"
run pre-tool-use "$(write_input Write "$project/wiki/a.md")"; expect_silent "drift: Write under wiki/ (no dot) passes"

# 2a. A lane whose step does not apply (applies.sh answers 1) gets no block context; one whose step
# applies still does, and the PreToolUse deny is the same for both.
printf -- '---\nid: demo\nbase: main\nskip_steps:\n  - spec\n---\n\n## Context\n' >"$work/lane-task.md"
out="$(printf '{"cwd":"%s"}' "$project" | SPOOLWAY_STEP=spec SPOOLWAY_TASK_FILE="$work/lane-task.md" PATH="$bin:$PATH" CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" session-start)"; status=$?
expect_jq "drift, step skipped: the user is still told, the agent gets no context to block on"   '(.systemMessage | contains("installed 111111111111")) and .hookSpecificOutput == null'
out="$(printf '{"cwd":"%s"}' "$project" | SPOOLWAY_STEP=implement SPOOLWAY_TASK_FILE="$work/lane-task.md" PATH="$bin:$PATH" CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" session-start)"; status=$?
expect_jq "drift, step applies: the agent is still told to keep out of .wiki/"   '.hookSpecificOutput.additionalContext | contains("Do not write into .wiki/")'
out="$(printf '%s' "$(write_input Write "$project/.wiki/concepts/a.md")" | SPOOLWAY_STEP=spec SPOOLWAY_TASK_FILE="$work/lane-task.md" PATH="$bin:$PATH" CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" pre-tool-use)"; status=$?
denied "drift, step skipped: Write under .wiki/ is still denied"

# 3. Update lifts the gate: the record now carries the locked revision.
installed "\"$LOCK_SHA\""
run session-start; expect_silent "after update: session start is silent"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "after update: Write under .wiki/ passes"

# 3a. Direction of the drift. A checkout that holds both revisions decides it: ahead (the lock is
# the older side) names setup bump and never the update commands; behind keeps the update commands;
# with no checkout holding both, both remedies are shown.
two_commits() { # two_commits <repo>: init it and make two empty commits; sets OLDER then NEWER
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
  OLDER="$(git -C "$1" rev-parse HEAD)"
  git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
  NEWER="$(git -C "$1" rev-parse HEAD)"
}

setup ahead
two_commits "$config/plugins/marketplaces/spoolway-companion"
printf 'plugin spoolway-companion\nrevision %s\n' "$OLDER" >"$project/.spoolway/plugin.lock"
installed "\"$NEWER\""
run session-start
expect_jq "ahead: systemMessage names setup bump first" \
  '.systemMessage | contains("setup bump") and (index("setup bump") < index("update"))'
expect_jq "ahead: no update command is offered and no downgrade is proposed" \
  '.systemMessage | (contains("claude plugin update") | not) and (contains("claude plugin marketplace update") | not)'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
expect_jq "ahead: Write under .wiki/ is denied with setup bump in the reason" \
  '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("setup bump"))'
expect_jq "ahead: the deny reason offers no update command" \
  '.hookSpecificOutput.permissionDecisionReason | (contains("claude plugin update") | not) and (contains("claude plugin marketplace update") | not)'

setup behind
two_commits "$config/plugins/marketplaces/spoolway-companion"
printf 'plugin spoolway-companion\nrevision %s\n' "$NEWER" >"$project/.spoolway/plugin.lock"
installed "\"$OLDER\""
run session-start
expect_jq "behind: the update commands and the restart, and no bump" \
  '.systemMessage | contains("claude plugin marketplace update spoolway-companion") and contains("claude plugin update spoolway-companion@spoolway-companion --scope user") and contains("restart Claude Code") and (contains("setup bump") | not)'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
expect_jq "behind: the deny reason keeps the update command and no bump" \
  '(.hookSpecificOutput.permissionDecision == "deny") and (.hookSpecificOutput.permissionDecisionReason | contains("claude plugin update spoolway-companion@spoolway-companion --scope user")) and (.hookSpecificOutput.permissionDecisionReason | contains("setup bump") | not)'

setup unknown-direction
two_commits "$config/plugins/marketplaces/spoolway-companion"
printf 'plugin spoolway-companion\nrevision %s\n' "$OTHER_SHA" >"$project/.spoolway/plugin.lock"
installed "\"$LOCK_SHA\""
run session-start
expect_jq "unknown direction: both remedies are shown" \
  '.systemMessage | contains("cannot be decided") and contains("claude plugin marketplace update spoolway-companion") and contains("claude plugin update spoolway-companion@spoolway-companion --scope user") and contains("setup bump")'

# 3b. settings.json is never read: an inline sha that disagrees changes nothing, and no file works too.
setup inline
installed "\"$LOCK_SHA\""
run session-start; expect_silent "inline sha: a settings.json that disagrees with the lock is not read"
rm "$project/.claude/settings.json"
run session-start; expect_silent "no settings.json: the lock and the record are enough"

# 4. No lock, or a lock of another plugin: nothing to compare.
setup nolock
installed "\"$OTHER_SHA\""
rm "$project/.spoolway/plugin.lock"
run session-start; expect_silent "no lock: silent, however far the install is"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "no lock: Write under .wiki/ passes"
printf 'plugin other-harness\nrevision %s\n' "$LOCK_SHA" >"$project/.spoolway/plugin.lock"
run session-start; expect_silent "another plugin's lock: silent"

# 5. Fallback: installed_plugins.json absent, plugin list --json decides by its sha-shaped version.
setup fallback
jq -n '[{id: "spoolway-companion@spoolway-companion", version: "6d82bbc6b8dc-afc78acc", scope: "user", enabled: true}]' >"$work/fallback/list.json"
run session-start; expect_silent "fallback (file absent): a sha-shaped version that matches the lock is silent"
jq '.[0].version = "111111111111-afc78acc"' "$work/fallback/list.json" >"$work/fallback/l" && mv "$work/fallback/l" "$work/fallback/list.json"
run session-start
expect_jq "fallback (file absent): a sha-shaped version that differs is drift, with its method" \
  '.systemMessage | contains("claude plugin update spoolway-companion@spoolway-companion --scope user") and contains("by version")'

# 5b. Fallback: gitCommitSha null in the record, and a version that is no commit.
setup nullsha
installed null
jq -n '[{id: "spoolway-companion@spoolway-companion", version: "0.24.3", scope: "user", enabled: true}]' >"$work/nullsha/list.json"
run session-start
expect_jq "fallback (null gitCommitSha): a version that is no commit cannot decide" \
  '(.systemMessage | contains("cannot decide")) and .hookSpecificOutput == null'

# 6. Neither source decides.
setup undecided
installed null
run session-start
expect_jq "undecided: the hook says it cannot decide" '(.systemMessage | contains("cannot decide")) and .hookSpecificOutput == null'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "undecided: writes under .wiki/ are not denied"

# 7. Several records: the user-scope one wins, then this project's own, then the newest.
setup records
installed "\"$LOCK_SHA\"" \
  '.plugins["spoolway-companion@spoolway-companion"] += [{scope: "project", projectPath: "/elsewhere", lastUpdated: "2026-09-12T00:00:00Z", gitCommitSha: "'"$OTHER_SHA"'"}]'
run session-start; expect_silent "records: the user-scope record wins over a newer project one"
installed "\"$LOCK_SHA\"" \
  '.plugins["spoolway-companion@spoolway-companion"] = [{scope: "project", projectPath: "'"$project"'", lastUpdated: "2026-09-10T00:00:00Z", gitCommitSha: "'"$LOCK_SHA"'"}, {scope: "project", projectPath: "/b", lastUpdated: "2026-09-12T00:00:00Z", gitCommitSha: "'"$OTHER_SHA"'"}]'
run session-start; expect_silent "records: without a user-scope record, this project's own wins"
installed "\"$LOCK_SHA\"" \
  '.plugins["spoolway-companion@spoolway-companion"] = [{scope: "project", projectPath: "/a", lastUpdated: "2026-09-10T00:00:00Z", gitCommitSha: "'"$LOCK_SHA"'"}, {scope: "project", projectPath: "/b", lastUpdated: "2026-09-12T00:00:00Z", gitCommitSha: "'"$OTHER_SHA"'"}]'
run session-start; expect_jq "records: without either, the newest one decides" '.systemMessage | contains("spoolway-companion@spoolway-companion")'

# 8. No protected path: drift is reported, nothing is denied.
setup unprotected
rm "$project/.spoolway/companion.env"
installed "\"$OTHER_SHA\""
run session-start
expect_jq "unprotected: systemMessage still carries the update command" '.systemMessage | contains("claude plugin update spoolway-companion@spoolway-companion --scope user")'
expect_jq "unprotected: additionalContext names no protected path" '.hookSpecificOutput.additionalContext | contains("Do not write into") | not'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "unprotected: Write under .wiki/ passes"

# 9. The environment wins over companion.env.
setup envwins
installed "\"$OTHER_SHA\""
out="$(write_input Write "$project/pages/a.md" | PATH="$bin:$PATH" PIN_DRIFT_PROTECTED=pages CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" pre-tool-use)"; status=$?
denied "env wins: Write under the environment's path is denied"
out="$(write_input Write "$project/.wiki/a.md" | PATH="$bin:$PATH" PIN_DRIFT_PROTECTED=pages CLAUDE_PROJECT_DIR="$project" CLAUDE_CONFIG_DIR="$config" bash "$hook" pre-tool-use)"; status=$?
expect_silent "env wins: Write under the file's path passes"

# 10. SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false: drift warns under the protected path, never denies.
setup warn
installed "\"$OTHER_SHA\""
export SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=false
run session-start
expect_jq "warn: systemMessage keeps the update command and says writes are allowed" \
  '.systemMessage | contains("claude plugin update spoolway-companion@spoolway-companion --scope user") and contains("are allowed despite the drift")'
expect_jq "warn: additionalContext does not say writes are denied" \
  '.hookSpecificOutput.additionalContext | (contains("are denied") | not) and contains("are allowed")'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"
expect_jq "warn: Write under the protected path is warned, not denied" \
  '(.hookSpecificOutput.permissionDecision == null) and (.systemMessage | contains("claude plugin update spoolway-companion@spoolway-companion --scope user"))'
run pre-tool-use "$(write_input Write "$project/src/app.ts")"; expect_silent "warn: Write outside the protected path stays silent"
installed "\"$LOCK_SHA\""
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "warn: no drift, no warning"
export SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK=true
installed "\"$OTHER_SHA\""
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "block=true: Write under the protected path is denied"
unset SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK

# A write inside a bump's own checkout is judged by the lock that checkout carries.
installed "\"$OTHER_SHA\""
bump="$project/.git/spoolway-bump/aaaaaaaaaaaa"
mkdir -p "$bump/.spoolway"
printf 'plugin spoolway-companion\nrevision %s\n' "$OTHER_SHA" >"$bump/.spoolway/plugin.lock"
run pre-tool-use "$(write_input Write "$bump/.wiki/concepts/a.md")"; expect_silent "bump checkout: its lock matches the install, so the page pass is not denied"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "bump checkout: the session's own checkout stays denied"
printf 'plugin spoolway-companion\nrevision %s\n' "$LOCK_SHA" >"$bump/.spoolway/plugin.lock"
run pre-tool-use "$(write_input Write "$bump/.wiki/concepts/a.md")"; denied "bump checkout: a lock that disagrees with the install is still denied"
rm -rf "$project/.git"

# 10b. Drift by content: an install whose types.manifest ships what the lock holds matches, whatever
# its commit. installPath points at a copy carrying spoolway/types.manifest.
H1=1111111111111111111111111111111111111111111111111111111111111111
H2=2222222222222222222222222222222222222222222222222222222222222222
H3=3333333333333333333333333333333333333333333333333333333333333333
content_setup() { # content_setup <name>: a lock of two hash lines, an install at OTHER_SHA shipping three
  setup "$1"
  printf '# Written by /spoolway-companion:spoolway-types\nplugin spoolway-companion\nrevision %s\n100644 %s\t.spoolway/pipelines/dev.yml\n100755 %s\tscripts/spoolway/lib.sh\n' \
    "$LOCK_SHA" "$H1" "$H2" >"$project/.spoolway/plugin.lock"
  install_dir="$work/$1/install"
  mkdir -p "$install_dir/spoolway"
  printf '100644 %s\t.spoolway/pipelines/dev.yml\n100644 %s\t.spoolway/pipelines/other.yml\n100755 %s\tscripts/spoolway/lib.sh\n' \
    "$H1" "$H3" "$H2" >"$install_dir/spoolway/types.manifest"
  installed "\"$OTHER_SHA\"" ".plugins[\"$ID\"][0].installPath = \"$install_dir\""
}
subset() { printf '# taken here\n\n  .spoolway/pipelines/dev.yml \nscripts/spoolway/lib.sh\n' >"$project/.spoolway/types.subset"; }

content_setup content-equal
subset
run session-start; expect_silent "content: another sha whose types.manifest equals the lock (through types.subset) is a match"
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; expect_silent "content: equal types, Write under .wiki/ passes"
rm "$project/.spoolway/types.subset"
run session-start
expect_jq "content: without types.subset every shipped path counts, so a path the lock lacks is drift and is named" \
  '.systemMessage | contains("installed 111111111111") and contains(".spoolway/pipelines/other.yml") and (contains("scripts/spoolway/lib.sh") | not)'

content_setup content-changed
subset
sed -i "s/$H2/$H3/" "$install_dir/spoolway/types.manifest"
run session-start
expect_jq "content: one changed hash is drift, and the message names that path alone" \
  '.systemMessage | contains("scripts/spoolway/lib.sh") and (contains(".spoolway/pipelines/dev.yml") | not) and contains("plugin.lock holds 6d82bbc6b8dc")'
run pre-tool-use "$(write_input Write "$project/.wiki/concepts/a.md")"; denied "content: changed types, Write under .wiki/ is denied"
sed -i "s/^100755 $H3/100644 $H2/" "$install_dir/spoolway/types.manifest"
run session-start; expect_jq "content: a changed mode is drift too" '.systemMessage | contains("scripts/spoolway/lib.sh")'

printf '.spoolway/pipelines/gone.yml\n' >"$project/.spoolway/types.subset"
run session-start
expect_jq "content: a subset the install no longer ships is drift that names the locked paths" \
  '.systemMessage | contains("by types.manifest") and contains(".spoolway/pipelines/dev.yml") and contains("scripts/spoolway/lib.sh")'

content_setup content-nomanifest
subset
rm "$install_dir/spoolway/types.manifest"
run session-start
expect_jq "content: no readable types.manifest falls back to the sha, never a silent match" \
  '.systemMessage | contains("installed 111111111111") and contains("by gitCommitSha")'
installed null ".plugins[\"$ID\"][0].installPath = \"$install_dir\""
run session-start; expect_jq "content: no manifest and no sha cannot decide" '(.systemMessage | contains("cannot decide")) and .hookSpecificOutput == null'

content_setup content-emptylock
printf 'plugin spoolway-companion\nrevision %s\n' "$LOCK_SHA" >"$project/.spoolway/plugin.lock"
: >"$install_dir/spoolway/types.manifest"
run session-start
expect_jq "content: a lock with no hash lines and an empty manifest are no match by content; the sha decides" \
  '.systemMessage | contains("by gitCommitSha")'

# 11. Never blocks: broken inputs still exit 0.
setup broken
printf '{not json' >"$config/plugins/installed_plugins.json"
run session-start; expect_jq "broken install records: exit 0, the hook says it cannot decide" '(.systemMessage | contains("cannot decide")) and .hookSpecificOutput == null'
run pre-tool-use 'garbage'; expect_silent "garbage stdin: exit 0, silent"
run nonsense; expect_silent "unknown mode: exit 0, silent"

printf '\n%d failure(s)\n' "$failures"
[ "$failures" = 0 ]
