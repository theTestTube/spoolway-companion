#!/usr/bin/env bash
# Offline test for claude-plugin/spoolway/types/scripts/spoolway/issue-body.sh, the command line over
# the tracker module's byte-exact read and gated write of an issue body, driven against the shared
# fake `gh` (tests/fake-gh.sh, which replays captured GitHub answers) from a directory that is no git
# checkout. Nothing reaches GitHub or the network.
# Usage: bash tests/spoolway-issue-body.test.sh (needs bash and jq)

set -u
unset "${!SPOOLWAY_@}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/claude-plugin/spoolway/types/scripts/spoolway/issue-body.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

mkdir -p "$work/bin" "$work/s"
export FAKE_GH_STATE="$work/s" FAKE_GH_FIXTURES="$repo/tests/fixtures/gh" FAKE_GH_MISSES="$work/misses"
export CALLS="$work/calls"
: > "$FAKE_GH_MISSES"
cp "$repo/tests/fake-gh.sh" "$work/bin/gh"
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

# Issue 7 of o/r, as the fake keys it.
key="$work/s/https___github.com_o_r_issues_7"
body="$key.body" before="$work/before" after="$work/after"

# run <args...>: the script, from a directory that is no git checkout, with the call log clear.
run() { : > "$CALLS"; (cd "$work" && "$script" "$@") > "$work/out" 2> "$work/err"; rc=$?; }
edited() { grep -q '^gh issue edit ' "$CALLS"; }
said() { printf 'rc=%s err=%s' "$rc" "$(cat "$work/err")"; }
# stored <text>: the body GitHub holds, and a <before> equal to it.
stored() { printf '%b' "$1" > "$body"; cp "$body" "$before"; }

# --- read ---------------------------------------------------------------------------------------
printf 'first\n\nsecond\n' > "$body"
run read 7 o/r "$work/copy"
check "read: the body is byte for byte, with no added newline" '[ $rc -eq 0 ] && cmp -s "$body" "$work/copy"' "$(said)"
check "read: the repository is passed to gh" 'grep -q "^gh issue view 7 -R o/r --json body " "$CALLS"' "$(cat "$CALLS")"

printf 'no trailing newline' > "$body"
run read 7 o/r "$work/copy"
check "read: a body with no trailing newline is kept as it is" '[ $rc -eq 0 ] && cmp -s "$body" "$work/copy"' "$(said)"

touch "$key.unreadable"
printf 'earlier\n' > "$work/copy"
run read 7 o/r "$work/copy"
check "read: an issue that cannot be read fails and leaves the file as it was" '[ $rc -eq 1 ] && [ "$(cat "$work/copy")" = earlier ]' "$(said)"
rm "$key.unreadable"

run read 7 o/r
check "read: a missing argument is refused" '[ $rc -ne 0 ] && grep -q usage "$work/err"' "$(said)"

# --- write: the gate ----------------------------------------------------------------------------
printf 'old\n\nbody\n\nappended' > "$after"

stored 'old\n\nbody\n'
run write 7 o/r "$before" "$after"
check "write: a body still reading as <before> is replaced with <after>, byte for byte" '[ $rc -eq 0 ] && cmp -s "$body" "$after"' "$(said)"
check "write: the edit names the repository" 'grep -q "^gh issue edit 7 -R o/r --body-file $after " "$CALLS"' "$(cat "$CALLS")"

printf 'live body\n' > "$body"
printf 'stale local copy\n' > "$before"
run write 7 o/r "$before" "$after"
check "write: a stale <before> fails and runs no edit" '[ $rc -eq 1 ] && ! edited && [ "$(cat "$body")" = "live body" ]' "$(said)"

stored 'live body\n'
printf 'live body' > "$before"
run write 7 o/r "$before" "$after"
check "write: a <before> that differs by the final newline alone is stale" '[ $rc -eq 1 ] && ! edited' "$(said)"

stored 'old\n\nbody\n'
touch "$key.unreadable"
run write 7 o/r "$before" "$after"
check "write: a failed read fails and runs no edit" '[ $rc -eq 1 ] && ! edited && cmp -s "$body" "$before"' "$(said)"
: > "$before"
run write 7 o/r "$before" "$after"
check "write: a failed read does not pass for an empty body" '[ $rc -eq 1 ] && ! edited' "$(said)"
rm "$key.unreadable"

stored 'old\n\nbody\n'
TAMPER=1 run write 7 o/r "$before" "$after"
check "write: a body that does not read back as <after> fails" '[ $rc -eq 1 ] && edited && grep -q "does not read back" "$work/err"' "$(said)"

run write 7 o/r "$work/nowhere" "$after"
check "write: a missing <before> is refused" '[ $rc -eq 1 ] && ! edited' "$(said)"

# --- without the tracker module -----------------------------------------------------------------
cp "$script" "$work/bin/issue-body.sh"
"$work/bin/issue-body.sh" read 7 o/r "$work/copy" > /dev/null 2> "$work/err"; rc=$?
check "without tracker.sh the script stops, naming it and how to get it" \
  '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: scripts/spoolway/tracker.sh is missing" "$work/err" && grep -q "types.subset" "$work/err" && grep -q "spoolway-types" "$work/err"' "$(said)"

check "the fake gh refused nothing" '[ ! -s "$FAKE_GH_MISSES" ]' "$(cat "$FAKE_GH_MISSES")"

echo
if [ "$failures" -eq 0 ]; then echo "all passed"; else echo "$failures failure(s)"; exit 1; fi
