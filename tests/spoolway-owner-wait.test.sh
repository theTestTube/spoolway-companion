#!/usr/bin/env bash
# The prompts of the steps that interview the owner ask in the turn text and never through
# AskUserQuestion, which the consumer's question guard denies; architecting-resolve reads `stage:`
# before each round of tracker writes. Each also sets the language of its questions from
# OWNER_LANGUAGE. Usage: tests/spoolway-owner-wait.test.sh

set -u

repo="$(cd "$(dirname "$0")/.." && pwd)"
prompts="$repo/claude-plugin/spoolway/types/setup/prompts"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

for p in developing-dod architecting-chart architecting-resolve materializing-grill feeding-back-architecture; do
  f="$prompts/$p/PROMPT.md"
  check "$p asks in its turn text and ends the turn" \
    'grep -qF "turn text" "$f" && grep -qF "end the turn" "$f"'
  check "$p never tells the lane to open AskUserQuestion" \
    '! grep -E "AskUserQuestion" "$f" | grep -qiE "asks through it|with .AskUserQuestion|outside the owner|wait on the tool"'
done
for p in developing-dod architecting-chart architecting-resolve materializing-grill; do
  check "$p says never to open AskUserQuestion" \
    'grep -E "[Nn]ever (open|use) \`?AskUserQuestion" "$prompts/$p/PROMPT.md" >/dev/null'
done
check "feeding-back-architecture says never to use AskUserQuestion, in the interview or outside it" \
  'grep -qF "Never use AskUserQuestion, in the interview or outside it" "$prompts/feeding-back-architecture/PROMPT.md"'

# The sentence that sets the language of a question, the same in each prompt.
language='Write what you ask the owner in the language and variety that `. scripts/spoolway/lib.sh && companion_env OWNER_LANGUAGE "Spanish from Spain, with no Rioplatense forms"` prints, whatever a `CLAUDE.md` says about the product'"'"'s text.'
for p in developing-dod architecting-chart architecting-resolve materializing-grill feeding-back-architecture; do
  check "$p sets the language of its questions" 'grep -qF -- "$language" "$prompts/$p/PROMPT.md"'
done
# What the sentence's command prints, with no key and with a consumer's own.
call=${language#*'that `'}
call=${call%%'` prints'*}
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts/spoolway"
cp "$repo/claude-plugin/spoolway/types/scripts/spoolway/lib.sh" "$work/scripts/spoolway/lib.sh"
asked() { (cd "$work" && env -u OWNER_LANGUAGE COMPANION_ENV_FILE="$work/env" bash -c "$call" </dev/null); }
: > "$work/env"
check "with no key the language is Spanish from Spain" '[ "$(asked)" = "Spanish from Spain, with no Rioplatense forms" ]'
echo 'OWNER_LANGUAGE=French' > "$work/env"
check "a consumer's OWNER_LANGUAGE wins" '[ "$(asked)" = "French" ]'

r="$prompts/architecting-resolve/PROMPT.md"
check "resolve reads stage: in the task file before each round of tracker writes" \
  'grep -qF "Before each round of tracker writes" "$r" && grep -qF "read \`stage:\` in" "$r" && grep -qF "\$SPOOLWAY_TASK_FILE" "$r"'
check "resolve writes nothing on the tracker while paused, and keeps the answer in the scratch directory" \
  'grep -qF "While it reads \`paused\`" "$r" && grep -qF "write nothing on the tracker" "$r" && grep -qF "\$SPOOLWAY_SCRATCH/owner-answer.md" "$r"'

[ "$failures" -eq 0 ] && { echo "all owner-wait prompt checks passed"; exit 0; }
echo "$failures owner-wait prompt check(s) failed"; exit 1
