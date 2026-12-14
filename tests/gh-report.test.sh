#!/usr/bin/env bash
# Drives claude-plugin/skills/gh-report/gh-report.js with a stub `gh` and fixture issues.
# Usage: tests/gh-report.test.sh
set -u
repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/claude-plugin/skills/gh-report/gh-report.js"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "$2"; fi; }

if ! command -v node > /dev/null; then echo "gh-report: node is not on PATH, skipped"; exit 0; fi

# Stub gh: prints $FIX/<owner>__<repo>.json for `issue list -R <owner>/<repo>`; FAIL=<repo> fails it.
cat > "$work/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "api user" ]; then [ -n "${NOLOGIN:-}" ] && exit 1; echo "o"; exit 0; fi
if [ "$1 $2" = "repo view" ]; then
  r="$3"; [ "${FAILVIEW:-}" = "$r" ] && { echo "boom" >&2; exit 1; }
  cat "$FIX/${r/\//__}.view"; exit 0
fi
while [ $# -gt 0 ]; do [ "$1" = "-R" ] && r="$2"; shift; done
[ "${FAIL:-}" = "$r" ] && { echo "boom" >&2; exit 1; }
cat "$FIX/${r/\//__}.json"
STUB
chmod +x "$work/gh"
mkdir -p "$work/fix"
# today 2026-11-17: a open since long before the window; b closed inside it; c reopened shape (closed).
cat > "$work/fix/o__a.json" <<'J'
[{"number":1,"state":"OPEN","createdAt":"2026-01-05T10:00:00Z","closedAt":null,"labels":[{"name":"bug"}]},
 {"number":2,"state":"CLOSED","createdAt":"2026-01-06T10:00:00Z","closedAt":"2026-11-10T09:00:00Z","labels":[{"name":"Bug"},{"name":"enhancement"}]},
 {"number":3,"state":"OPEN","createdAt":"2026-11-16T23:00:00Z","closedAt":null,"labels":[{"name":"needs-triage"}]}]
J
echo '[]' > "$work/fix/o__empty.json"
for n in a empty; do echo '{"createdAt":"2020-01-01T00:00:00Z"}' > "$work/fix/o__$n.view"; done
cat > "$work/fix/o__b.json" <<'J'
[{"number":1,"state":"OPEN","createdAt":"2026-11-12T10:00:00Z","closedAt":null,"labels":[{"name":"bug"}]}]
J
echo '{"createdAt":"2020-01-01T00:00:00Z"}' > "$work/fix/o__b.view"
echo '[]' > "$work/fix/o__new.json"
echo '{"createdAt":"2026-11-10T08:00:00Z"}' > "$work/fix/o__new.view"
export GH_REPORT_GH="$work/gh" FIX="$work/fix"
run() { node "$script" --today 2026-11-17 --out "$work/r.html" "$@"; }

out=$(run o/a o/empty 2>&1); st=$?
run --out "$work/n.html" o/a o/new > /dev/null 2>&1
check "writes the page" "[ $st -eq 0 ] && [ -s $work/r.html ]"
check "four charts, four tables and the label card" "[ \$(grep -c '<section class=\"card\"' $work/r.html) -eq 5 ] && [ \$(grep -c '<table>' $work/r.html) -eq 5 ] && grep -q 'id=\"labels\"' $work/r.html"
check "open today matches the open issues" "grep -qx 'open today o/a: 2' <<<\"\$out\""
check "empty repository still has a series" "grep -q 'open today o/empty: 0' <<<\"\$out\" && grep -q 'class=\"line s2\"' $work/r.html"
check "issue created before the window counts as open" "grep -q 'o/a · 17/11: 2 open' $work/r.html"
check "closed issue stops counting after its close day" "grep -q 'o/a · 09/11: 2 open' $work/r.html && grep -q 'o/a · 10/11: 1 open' $work/r.html"
check "days before creation have no dot and a blank cell" "! grep -q 'o/new · 09/11' $work/n.html && grep -q 'o/new · 10/11: 0 open' $work/n.html && grep -q '<tr><td>09/11</td><td>2</td><td></td>' $work/n.html"
check "days from creation on are drawn at zero" "grep -q 'o/new · 17/11: 0 created' $work/n.html"
check "no Other series" "! grep -qi 'other' $work/r.html"

check "default labels: open today summed across repos" "grep -qx 'open today bug (all repos): 1' <<<\"\$out\" && grep -qx 'open today enhancement (all repos): 0' <<<\"\$out\""
check "label charts: one figure per default label" "[ \$(grep -c '<figure class=\"mini\"' $work/r.html) -eq 10 ]"
check "label matches ignoring case and stops on its close day" "grep -q 'enhancement · 09/11: 1 open' $work/r.html && grep -q 'enhancement · 10/11: 0 open' $work/r.html"
check "label with no matching issue is drawn at zero" "grep -q 'run-report · 17/11: 0 open' $work/r.html"
out=$(run --out "$work/b.html" o/a o/b 2>&1); st=$?
check "label counts add up across repositories" "[ $st -eq 0 ] && grep -qx 'open today bug (all repos): 2' <<<\"\$out\" && grep -q 'bug · 17/11: 2 open' $work/b.html"
out=$(run --out "$work/l.html" --traverse-labels 'bug, Bug ,spoolway:unknown' o/a 2>&1); st=$?
check "custom labels replace the default list, duplicates ignored" "[ $st -eq 0 ] && [ \$(grep -c '<figure class=\"mini\"' $work/l.html) -eq 2 ] && grep -qx 'open today bug (all repos): 1' <<<\"\$out\" && grep -qx 'open today spoolway:unknown (all repos): 0' <<<\"\$out\""
out=$(run --out "$work/nolabel.html" --traverse-labels '' o/a 2>&1); st=$?
check "empty label list leaves the label section out" "[ $st -eq 0 ] && [ \$(grep -c '<section class=\"card\"' $work/nolabel.html) -eq 4 ] && ! grep -q 'id=\"labels\"' $work/nolabel.html && ! grep -q '(all repos)' <<<\"\$out\""
run --traverse-labels > /dev/null 2>&1; check "--traverse-labels needs a value" "[ $? -eq 2 ]"

out=$(run --owner o a empty 2>&1); st=$?
check "bare names take --owner" "[ $st -eq 0 ] && grep -qx 'open today o/a: 2' <<<\"\$out\" && grep -qx 'open today o/empty: 0' <<<\"\$out\""
out=$(run a o/empty 2>&1); st=$?
check "bare name falls back to the gh login" "[ $st -eq 0 ] && grep -qx 'open today o/a: 2' <<<\"\$out\""
out=$(GH_REPORT_OWNER=o run a 2>&1); check "bare name takes GH_REPORT_OWNER" "grep -qx 'open today o/a: 2' <<<\"\$out\""
NOLOGIN=1 run a > /dev/null 2>&1; check "bare name with no owner and no login exits 2" "[ $? -eq 2 ]"
( cd "$work" && node "$script" --today 2026-11-17 o/a > /dev/null 2>&1 ); check "default output is ./.scratch/gh-report.html" "[ -s $work/.scratch/gh-report.html ]"
run o/a O/A > /dev/null 2>&1; check "duplicate differing only in case refused" "[ $? -ne 0 ]"
FAILVIEW=o/empty FAIL=o/a run o/a o/empty 2>&1 | grep -q 'repo view failed'; check "a missing repository fails before any issue is read" "[ ${PIPESTATUS[0]} -ne 0 ]"

FAILVIEW=o/a run o/a > /dev/null 2>&1; check "repo view failure exits non-zero" "[ $? -ne 0 ]"
FAIL=o/a run o/a > /dev/null 2>&1; check "gh failure exits non-zero" "[ $? -ne 0 ]"
run --limit 3 o/a > /dev/null 2>&1; check "limit reached exits non-zero" "[ $? -ne 0 ]"
run > /dev/null 2>&1; check "no repository exits non-zero" "[ $? -ne 0 ]"
run o/a o/a > /dev/null 2>&1; check "duplicate repository refused" "[ $? -ne 0 ]"
run a/1 a/2 a/3 a/4 a/5 a/6 a/7 a/8 a/9 > /dev/null 2>&1; check "nine repositories refused" "[ $? -ne 0 ]"

[ -f "$repo/claude-plugin/skills/gh-report/SKILL.md" ] && grep -q '^name: gh-report$' "$repo/claude-plugin/skills/gh-report/SKILL.md" \
  && pass "skill has its name" || fail "skill has its name"

[ "$failures" -eq 0 ]
