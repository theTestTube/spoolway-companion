#!/usr/bin/env bash
# Drives claude-plugin/spoolway/types/scripts/spoolway/pin-verdict.sh offline: one fake
# installed_plugins.json and one fake lock per case, and the four verdicts it may print. It also
# proves the one record-picking rule: the newest user-scope record by lastUpdated, project
# records ignored.
# Usage: tests/pin-verdict.test.sh

set -u
# The machine's own settings must not change what the module answers here.
unset "${!SPOOLWAY_@}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
module="$repo/claude-plugin/spoolway/types/scripts/spoolway/pin-verdict.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

LOCK_SHA=6d82bbc6b8dc4e68e243add65576aae977229766
ID=spoolway-companion@spoolway-companion
installed="$work/installed_plugins.json"
lock="$work/.spoolway/plugin.lock"
mkdir -p "$work/.spoolway"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# lock <version>: a companion lock with that version. No version argument writes no version line.
lock_with() {
  {
    printf '# Written by /spoolway-companion:spoolway-types\nplugin spoolway-companion\nrevision %s\n' "$LOCK_SHA"
    [ -n "${1:-}" ] && printf 'version %s\n' "$1"
    printf '100644 abc\t.spoolway/pipelines/dev.yml\n'
  } > "$lock"
}

# record <version> [<jq filter that edits the records>]: a user-scope record, as Claude Code
# writes it, under the id the module reads.
record() {
  jq -n --arg v "$1" '
    {version: 2, plugins: {"spoolway-companion@spoolway-companion": [
      {scope: "user", installPath: "/cache/x", version: $v,
       lastUpdated: "2026-09-11T00:00:00Z", gitCommitSha: "abc"}]}}' \
    | jq "${2:-.}" > "$installed"
}

verdict() { bash "$module" "$installed" "$lock"; }

# 1. match: the installed version is the lock's.
lock_with 0.1.0
record 0.1.0
check "match: the installed version equals the lock's" '[ "$(verdict)" = match ]'

# 2. install newer: the installed version is above the lock's. Dotted numbers order numerically,
# so 0.10.0 is newer than 0.2.0.
lock_with 0.2.0
record 0.10.0
check "install newer: a higher version prints install newer" '[ "$(verdict)" = "install newer" ]'
lock_with 0.2.0
record 0.2.1
check "install newer: a patch bump is newer" '[ "$(verdict)" = "install newer" ]'

# 3. install older: the installed version is below the lock's.
lock_with 0.2.0
record 0.1.9
check "install older: a lower version prints install older" '[ "$(verdict)" = "install older" ]'
lock_with 0.10.0
record 0.9.9
check "install older: a numerically lower version is older, whatever the string order" '[ "$(verdict)" = "install older" ]'

# 4. undecidable: nothing orders the two.
lock_with ""
record 0.1.0
check "undecidable: a lock with no version line cannot be ordered" '[ "$(verdict)" = undecidable ]'
lock_with 0.1.0
jq -n '{version: 2, plugins: {}}' > "$installed"
check "undecidable: no user-scope record" '[ "$(verdict)" = undecidable ]'
lock_with 0.1.0
record "6d82bbc6b8dc-afc78acc"
check "undecidable: a sha-shaped install version is no orderable version" '[ "$(verdict)" = undecidable ]'
lock_with 0.1.0
record "0.1.0"
record "0.1.0" '.plugins["spoolway-companion@spoolway-companion"] = [{scope: "project", projectPath: "/p", version: "0.1.0"}]'
check "undecidable: project records are ignored, so only a project record is undecidable" '[ "$(verdict)" = undecidable ]'

# 5. one record-picking rule: the newest user-scope record by lastUpdated wins.
lock_with 0.1.0
record 0.1.0 '.plugins["spoolway-companion@spoolway-companion"] += [
  {scope: "user", installPath: "/cache/old", version: "0.0.9", lastUpdated: "2026-09-10T00:00:00Z"}]'
check "records: the newest user-scope record by lastUpdated decides, not the first" '[ "$(verdict)" = match ]'
record 9.9.9 '.plugins["spoolway-companion@spoolway-companion"] = [
  {scope: "user", installPath: "/cache/new", version: "9.9.9", lastUpdated: "2026-09-12T00:00:00Z"},
  {scope: "project", projectPath: "/p", version: "0.1.0", lastUpdated: "2027-01-01T00:00:00Z"}]'
check "records: a newer project record is ignored and the user record decides" '[ "$(verdict)" = "install newer" ]'

# 6. no lock, or a lock of another plugin: undecidable.
rm -f "$lock"
record 0.1.0
check "undecidable: no lock" '[ "$(verdict)" = undecidable ]'
printf 'plugin other-harness\nrevision %s\nversion 9.9.9\n' "$LOCK_SHA" > "$lock"
record 0.1.0
check "undecidable: a lock of another plugin" '[ "$(verdict)" = undecidable ]'

# 7. The library form and the record field reader behave the same.
( . "$module"
  lock_with 0.1.0
  record 0.1.0
  pin_verdict "$installed" "$lock"
  [ "$PIN_VERDICT" = match ] && [ "$PIN_VERDICT_INSTALLED" = 0.1.0 ] && [ "$PIN_VERDICT_LOCKED" = 0.1.0 ] ) \
  && pass "library: pin_verdict sets the verdict and both versions" || fail "library: pin_verdict sets the verdict and both versions"
( . "$module"
  record 0.1.0
  [ "$(pin_verdict_pick "$installed" "$ID" version)" = 0.1.0 ] ) \
  && pass "library: pin_verdict_pick reads the chosen record's field" || fail "library: pin_verdict_pick reads the chosen record's field"

# 8. A malformed installed_plugins.json is undecidable, never a match.
lock_with 0.1.0
printf '{not json' > "$installed"
check "broken records: exit 0 and undecidable" '[ "$(verdict)" = undecidable ]'

# 9. Missing arguments are a usage error (64), not a verdict.
bash "$module" > /dev/null 2>&1; st=$?
check "no arguments: usage error" '[ "$st" = 64 ]'
bash "$module" "$installed" > /dev/null 2>&1; st=$?
check "one argument: usage error" '[ "$st" = 64 ]'

printf '\n%d failure(s)\n' "$failures"
[ "$failures" = 0 ]
