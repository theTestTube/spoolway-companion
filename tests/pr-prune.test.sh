#!/usr/bin/env bash
# Runs the offline tests of claude-plugin/skills/pr-prune/pr-prune.mjs and checks that the script
# answers when it is called, through a symbolic link too.
# Usage: tests/pr-prune.test.sh
set -u
repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/claude-plugin/skills/pr-prune/pr-prune.mjs"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }

if ! command -v node > /dev/null; then echo "pr-prune: node is not on PATH, skipped"; exit 0; fi

if out=$(node --test "$repo/tests/pr-prune.selftest.mjs" 2>&1 < /dev/null); then
  pass "the offline tests pass"
else
  fail "the offline tests pass" "$out"
fi

ln -s "$repo/claude-plugin" "$work/plugin"
for path in "$script" "$work/plugin/skills/pr-prune/pr-prune.mjs"; do
  out=$(node "$path" 2>&1 < /dev/null); st=$?
  if [ "$st" -eq 1 ] && grep -q '^pr-prune: usage: ' <<< "$out"; then
    pass "no command prints the usage and exits 1: ${path##*/plugin/}"
  else
    fail "no command prints the usage and exits 1: ${path##*/plugin/}" "exit $st: $out"
  fi
done

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
