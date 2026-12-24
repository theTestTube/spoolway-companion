#!/usr/bin/env bash
# Every report prompt names both transcript stores: the Claude one a Claude lane writes and the
# pi one a pi lane writes, so a report lane reads the store its own agent uses and never records
# a loss that never happened. Usage: tests/spoolway-report-prompts.test.sh

set -u

repo="$(cd "$(dirname "$0")/.." && pwd)"
types="$repo/claude-plugin/spoolway/types/setup"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

for p in architecting-report developing-report feeding-back-report materializing-report; do
  f="$types/prompts/$p/PROMPT.md"
  check "$p names the Claude transcript store" \
    'grep -qF "~/.claude/projects/" "$f"' "$(grep -n 'transcript' "$f" || true)"
  check "$p names the pi transcript store" \
    'grep -qF "~/.pi/agent/sessions/" "$f"' "$(grep -n 'transcript' "$f" || true)"
done

for p in architecting-report materializing-report; do
  f="$types/prompts/$p/PROMPT.md"
  check "$p tells the lane to copy dropped findings, with the reason, to the handoff on exit 4" \
    'grep -qF "exits 4" "$f" && grep -qF "the reason it was dropped" "$f"' "$(grep -n 'exits' "$f" || true)"
done
check "findings.sh documents exit 4 in its header" \
  'grep -q "^# refused; 3 no digest issue is open; 4 " "$repo/claude-plugin/spoolway/types/scripts/spoolway/findings.sh"'

[ "$failures" -eq 0 ] && { echo "all report prompt checks passed"; exit 0; }
echo "$failures report prompt check(s) failed"; exit 1
