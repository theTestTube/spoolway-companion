#!/usr/bin/env bash
# Offline test for the shipped stale-pages gate: a page whose cited path changed or was deleted
# after its pin is RED, and the gate reads the pages directory from `PAGES_DIR`. Each case builds a
# throwaway repository with one page and runs the gate against it through `GATES_ROOT`; nothing
# reaches the network. Usage: tests/spoolway-stale-pages.test.sh (needs bash, git, awk and grep)

set -u
unset "${!SPOOLWAY_@}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

repo="$(cd "$(dirname "$0")/.." && pwd)"
gate="$repo/claude-plugin/spoolway/types/scripts/spoolway/stale-pages.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     /'; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

g() { git -C "$root" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }

# field <gate output> <slug> <n>: the n-th TAB field of the page's record, or nothing.
field() { printf '%s\n' "$1" | awk -F'\t' -v s="$2" -v n="$3" '$1 == s { print $n; exit }'; }

# setup <case>: a repository at $root with two sources, a first commit ($pin) and a pages dir.
setup() {
  root="$work/$1"
  mkdir -p "$root/src" "$root/pages"
  git init -q -b main "$root"
  printf 'one\n' > "$root/src/code.ts"
  printf 'one\n' > "$root/src/other.ts"
  g add -A && g commit -q -m sources
  pin=$(g rev-parse HEAD)
}

# page <dir> <name> [<extra frontmatter>]: a page under <dir> citing src/code.ts by full path.
page() {
  mkdir -p "$root/$1"
  printf -- '---\ntitle: P\n%s\n---\n\nCites `src/code.ts`.\n' "${3:-source_commit: $pin}" > "$root/$1/$2.md"
  g add -A && g commit -q -m "page $2"
}

run() { PAGES_DIR=$1 GATES_ROOT="$root" STALE_PAGES_RECORDS=1 bash "$gate" 2>&1; }

# 1. A cited path changed after the pin: RED, the changed field names it, the exit code blocks.
setup changed
page pages p
printf 'two\n' > "$root/src/code.ts" && g commit -qam change
out=$(run pages); rc=$?
check "a cited path changed since the pin is RED, naming the changed path" \
  '[ $rc -eq 1 ] && [ "$(field "$out" p 5)" = src/code.ts ] && [ "$(field "$out" p 6)" = branch ] && grep -q "^=== RED" <<<"$out"' "$out"

# 2. PAGES_DIR is honoured: the same page under another directory is read there and nowhere else.
setup dir
page docs/pages q
out=$(run docs/pages); rc=$?
check "the gate reads the pages directory PAGES_DIR names" \
  '[ $rc -eq 0 ] && [ "$(field "$out" q 1)" = q ] && [ "$(field "$out" q 6)" = none ] && grep -q "^=== GREEN" <<<"$out"' "$out"
out=$(run pages); rc=$?
check "another PAGES_DIR sees no page and is GREEN" \
  '[ $rc -eq 0 ] && [ -z "$(field "$out" q 1)" ] && grep -q "^=== GREEN" <<<"$out"' "$out"

# 3. A cited file deleted after the pin: RED, in the deleted field.
setup deleted
page pages d
g rm -q src/code.ts && g commit -q -m delete
out=$(run pages); rc=$?
check "a cited file deleted since the pin is RED, in the deleted field" \
  '[ $rc -eq 1 ] && [ "$(field "$out" d 4)" = src/code.ts ] && [ "$(field "$out" d 5)" = "" ] && [ "$(field "$out" d 6)" = branch ]' "$out"

# 4. Nothing moved: GREEN, owed by none.
setup clean
page pages c
out=$(run pages); rc=$?
check "a page whose cited paths are unchanged is GREEN, owed by none" \
  '[ $rc -eq 0 ] && [ "$(field "$out" c 6)" = none ] && grep -q "^=== GREEN" <<<"$out"' "$out"

# 5. Branch scope: a red the base carries is reported and never blocks; one the branch caused is.
setup scope
page pages s
printf 'two\n' > "$root/src/code.ts" && g commit -qam "trunk change"
base=$(g rev-parse HEAD)
g checkout -q -b feature
out=$(PAGES_DIR=pages GATES_ROOT="$root" STALE_PAGES_RECORDS=1 STALE_PAGES_SCOPE=branch STALE_PAGES_BASE="$base" bash "$gate" 2>&1); rc=$?
check "branch scope reports a red only the base carries as owed by the base, and does not fail" \
  '[ $rc -eq 0 ] && [ "$(field "$out" s 6)" = base ] && [ "$(field "$out" s 5)" = src/code.ts ] && grep -q "^=== GREEN" <<<"$out"' "$out"
printf 'three\n' > "$root/src/code.ts" && g commit -qam "branch change"
out=$(PAGES_DIR=pages GATES_ROOT="$root" STALE_PAGES_RECORDS=1 STALE_PAGES_SCOPE=branch STALE_PAGES_BASE="$base" bash "$gate" 2>&1); rc=$?
check "branch scope reports a red the branch caused as owed by the branch, and fails" \
  '[ $rc -eq 1 ] && [ "$(field "$out" s 6)" = branch ] && [ "$(field "$out" s 5)" = src/code.ts ] && grep -q "^=== RED" <<<"$out"' "$out"

# 6. No PAGES_DIR: the gate passes at once, as the stub does.
out=$(GATES_ROOT="$root" STALE_PAGES_RECORDS=1 bash "$gate" 2>&1); rc=$?
check "no PAGES_DIR is GREEN with no record" \
  '[ $rc -eq 0 ] && grep -q "^=== GREEN" <<<"$out" && [ "$(printf '%s\n' "$out" | grep -c "	")" -eq 0 ]' "$out"

printf '\n%s failure(s)\n' "$failures"
[ "$failures" -eq 0 ]
