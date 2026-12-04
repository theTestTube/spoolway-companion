#!/usr/bin/env bash
# Offline test for the run-report lifecycle of the Feeding-back types: the weekly `counts` step's
# closing safety net, the close of a dropped report by `apply`, the daily `select` of urgent
# reports and the `notify` comment, and the shape of the `feeding-back-urgent` pipeline. The shipped
# scripts run against a stateful stub `gh` on PATH: nothing reaches GitHub.
# Usage: tests/spoolway-feeding-back-closing.test.sh (needs bash, jq, awk and sed)

set -u

unset "${!SPOOLWAY_@}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
real="$repo/claude-plugin/spoolway"
types="$real/types/setup"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# --- The definitions --------------------------------------------------------------------------

up="$types/pipelines/feeding-back-urgent.yml"
wp="$types/pipelines/feeding-back.yml"
check "feeding-back-urgent.yml exists" '[ -f "$up" ]'
step_value() { # <file> <step id> <key>
  awk -v id="$2" -v key="$3" '
    /^  - id: / { cur = $3; next }
    cur == id && $1 == key ":" { sub(/^[^:]*:[ \t]*/, ""); print; exit }' "$1"
}
check "the urgent steps are select, intake, route, notify, collect, in order" \
  '[ "$(grep -E "^  - id: " "$up" | awk "{print \$3}" | tr "\n" " ")" = "select intake route notify collect " ]'
check "select is a command step that routes a passing selection to intake and an empty one to collect" \
  '[ "$(step_value "$up" select run)" = "scripts/spoolway/feeding-back.sh select" ] && [ -z "$(step_value "$up" select agent)" ] && [ "$(step_value "$up" select on_pass)" = intake ] && [ "$(step_value "$up" select on_fail)" = collect ]'
check "only intake and route are agent steps, and no step is a signals, report, counts or rotate step" \
  '[ "$(grep -cE "^    agent: " "$up")" = 2 ] && [ "$(step_value "$up" intake agent)" = claude ] && [ "$(step_value "$up" route agent)" = claude ] && ! grep -qE "^  - id: (signals|report|counts|rotate|architecture|handover|pin)$" "$up"'
check "intake and route run their prompts, which exist" \
  '[ "$(step_value "$up" intake prompt)" = feeding-back-urgent-intake ] && [ "$(step_value "$up" route prompt)" = feeding-back-route ] && [ -s "$types/prompts/feeding-back-urgent-intake/PROMPT.md" ] && [ -s "$types/prompts/feeding-back-route/PROMPT.md" ]'
check "notify is a command step between route and collect" \
  '[ "$(step_value "$up" notify run)" = "scripts/spoolway/feeding-back.sh notify" ] && [ "$(step_value "$up" route on_pass)" = notify ] && [ "$(step_value "$up" notify on_pass)" = collect ] && [ "$(step_value "$up" collect on_pass)" = done ]'
check "the urgent pipeline declares a version, and the weekly one is past 1.5" \
  'grep -qE "^version: \"[0-9]+\.[0-9]+\"$" "$up" && v=$(sed -n -E "s/^version: \"([0-9]+\.[0-9]+)\"$/\1/p" "$wp") && [ "$(printf "%s\n1.5\n" "$v" | sort -V | tail -1)" = "$v" ] && [ "$v" != 1.5 ]'
route="$types/prompts/feeding-back-route/PROMPT.md"
uintake="$types/prompts/feeding-back-urgent-intake/PROMPT.md"
intake="$types/prompts/feeding-back-intake/PROMPT.md"
check "the route prompt carries the urgency-to-priority rule" \
  'grep -qF "at least as high as" "$route" && grep -qF "P1-high" "$route" && grep -qF "most urgent" "$route"'
check "the intake and route prompts still forbid the agent to close or label an existing issue" \
  'grep -qF "Never open, label, close or comment on an issue" "$intake" && grep -qF "or close or label an existing" "$route"'
check "the urgent intake reads only the selected reports and writes no pull request list, participant list or merged list" \
  'grep -qF "urgent.reports" "$uintake" && grep -qF "Write no \`pulls.md\`" "$uintake" && grep -qF "Never open, label, close or comment on an issue" "$uintake"'
for f in pipelines/feeding-back-urgent.yml prompts/feeding-back-urgent-intake/PROMPT.md templates/tasks/feeding-back-urgent.md; do
  check "types.manifest lists .spoolway/$f" 'cut -f2 "$real/types.manifest" | grep -qxF ".spoolway/$f"'
done
check "types.manifest is the manifest of types/" 'diff <(bash "$real/types.sh" manifest) "$real/types.manifest" > /dev/null'

# --- A stateful stub `gh` ---------------------------------------------------------------------

mkdir -p "$work/bin" "$work/home/queue" "$work/app/scripts/spoolway" "$work/g/issues" "$work/g/search" "$work/bodies"
cp "$real"/types/scripts/spoolway/*.sh "$work/app/scripts/spoolway/"
export CALLS="$work/calls" G="$work/g" BODY_DIR="$work/bodies"
cat > "$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS"
filter=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = --jq ] && filter=${args[i + 1]}; done
n_of() { printf '%s\n' "$1" | grep -Eo '/issues/[0-9]+' | head -1 | cut -d/ -f3; }
case "$1 $2" in
  "issue list")
    case "$*" in
      *"--label run-report"*) src=$G/reports.json ;;
      *"weekly digest"*) src=$G/digests.json ;;
      *) exit 0 ;;
    esac
    [ -f "$G/list.fail" ] && { echo "list refused" >&2; exit 1; }
    jq -r "$filter" "$src" ;;
  "api repos/"*"/timeline")
    n=$(n_of "$2")
    [ -f "$G/search.fail.$n" ] && { echo "timeline refused" >&2; exit 1; }
    [ -f "$G/search/$n" ] && jq -r "$filter" "$G/search/$n" ;;
  "issue view")
    f=$G/issues/$(n_of "$3").json
    [ -f "$f" ] || { echo "no such issue" >&2; exit 1; }
    if [ -n "$filter" ]; then jq -r "$filter" "$f"; else jq -c . "$f"; fi ;;
  "issue close")
    n=$(n_of "$3")
    [ -n "${FAIL_CLOSE:-}" ] && [ "$FAIL_CLOSE" = "$n" ] && { echo "close refused" >&2; exit 1; }
    while [ $# -gt 0 ]; do [ "$1" = --comment ] && printf '%s' "$2" > "$BODY_DIR/close-$n.txt"; shift; done
    tmp=$G/issues/$n.json.tmp; jq '.state = "CLOSED"' "$G/issues/$n.json" > "$tmp" && mv "$tmp" "$G/issues/$n.json" ;;
  "issue edit") ;;
  "issue create"|"issue comment")
    n=$(ls "$BODY_DIR" | wc -l)
    while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$BODY_DIR/$n.md"; shift; done
    echo "https://github.com/example/project/issues/$((900 + n))" ;;
  "api repos/"*) [ -n "${COMMENTS_JSON:-}" ] && printf '%s\n' "$COMMENTS_JSON" | jq -r "$filter" ;;
esac
exit 0
FAKE
chmod +x "$work/bin/gh"

R=https://github.com/example/project/issues
digest=$R/50
open_digest=$R/51
task=$work/home/queue/t1.md
scratch=$work/home/scratch/t1

# mk_issue <n> <state> <labels, comma separated> <body> [<comment body>...]
mk_issue() {
  local n=$1 state=$2 labels=$3 body=$4; shift 4
  local comments
  comments=$(printf '%s\0' "$@" | jq -Rs 'split("\u0000")[:-1] | map({body: .})')
  jq -n --arg s "$state" --arg l "$labels" --arg b "$body" --argjson c "$comments" \
    '{state: $s, body: $b, comments: $c, labels: ($l | split(",") | map(select(. != "") | {name: .}))}' > "$G/issues/$n.json"
}
# set_reports <n>...: the open run-report issues, each as its fixture says
set_reports() {
  local n out='[]'
  for n in "$@"; do
    out=$(jq --arg u "$R/$n" --slurpfile i "$G/issues/$n.json" '. + [{url: $u, labels: $i[0].labels}]' <<< "$out")
  done
  printf '%s\n' "$out" > "$G/reports.json"
}
# cited_by <report n> <citer n>...: the cross-referenced events on a report's timeline
cited_by() { local n=$1; shift; printf '%s\n' "$@" | jq -R --arg r "$R" '{event: "cross-referenced", source: {issue: {html_url: ($r + "/" + .)}}}' | jq -s . > "$G/search/$n"; }
origin() { printf 'Origin, from the weekly digest %s:\n- %s/%s\n' "$digest" "$R" "$1"; }

make_task() { # <stage> <pipeline>
  printf -- '---\nid: t1\nstage: %s\npipeline: %s\nrun: r1\nticket: %s\nbranch: task/t1\n---\n\n## Status Log\n- a line\n' "$1" "${2:-feeding-back}" "$digest" > "$task"
  rm -rf "$scratch" "$BODY_DIR" "$G/issues" "$G/search" "$G"/*.fail* "$G"/*.json
  mkdir -p "$scratch" "$BODY_DIR" "$G/issues" "$G/search"; : > "$CALLS"
  unset COMMENTS_JSON FAIL_CLOSE
  printf '[{"url":"%s","title":"Weekly digest 2026-W49"},{"url":"%s","title":"Weekly digest 2026-W48"}]\n' "$open_digest" "$R/49" > "$G/digests.json"
}
run() {
  local script=$1; shift
  (cd "$work/app" && PATH="$work/bin:$PATH" RUN_REPORT_REPO=example/project FEEDING_BACK_SEARCH_PAUSE=0 \
    SPOOLWAY_TASK_FILE="$task" SPOOLWAY_TASK=t1 bash "scripts/spoolway/$script" "$@" < /dev/null) > "$work/out" 2> "$work/err"
  rc=$?
}
closes() { grep -c "^gh issue close" "$CALLS"; }
last_body() { ls -t "$BODY_DIR"/[0-9]*.md | head -1; }

# --- counts: the closing safety net -----------------------------------------------------------

make_task counts
mk_issue 10 OPEN "run-report,P1-high,needs-triage,ready-for-agent" "a report"
mk_issue 11 OPEN "run-report" "a report with two targets"
mk_issue 12 OPEN "run-report" "a report cited only by a digest finding"
mk_issue 13 OPEN "run-report" "a report nobody cites"
mk_issue 14 OPEN "bug" "an issue without run-report that a closed target also cites"
mk_issue 15 OPEN "run-report" "a report whose target is closed but whose close is refused"
mk_issue 16 OPEN "run-report,spoolway:in-progress" "another report with a closed target"
mk_issue 20 CLOSED "needs-triage" "$(origin 10)"
mk_issue 21 CLOSED "" "$(origin 11)"
mk_issue 22 OPEN "needs-triage" "text" "$(origin 11)"
mk_issue 23 CLOSED "" "Origin, from the weekly digest $digest:
- $R/12#issuecomment-9
- $R/14"
mk_issue 24 CLOSED "" "$(origin 15)"
mk_issue 25 CLOSED "" "no list here" "$(origin 16)"
mk_issue 26 CLOSED "" "Origin:
- $R/10 trailing text"
set_reports 10 11 12 13 15 16
cited_by 10 20 26
cited_by 11 21 22
cited_by 12 23
cited_by 13
cited_by 15 24
cited_by 16 25
printf 'received: 0\n' > "$scratch/intake.md"
FAIL_CLOSE=15 run feeding-back.sh counts
check "counts: a report whose every target is closed is closed as completed with a comment naming the target and the digest" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue close $R/10 --reason completed --comment " "$CALLS" && grep -qF "$R/20" "$BODY_DIR/close-10.txt" && grep -qF "$digest" "$BODY_DIR/close-10.txt" && grep -qF "r1" "$BODY_DIR/close-10.txt"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"
check "counts: the queue-state labels the report carries are removed, run-report and the others stay" \
  'grep -qE "^gh issue edit $R/10 --remove-label needs-triage" "$CALLS" && grep -qE "^gh issue edit $R/10 --remove-label ready-for-agent" "$CALLS" && ! grep -qE "^gh issue edit $R/10 --remove-label (run-report|P1-high|needs-info)" "$CALLS" && grep -qE "^gh issue edit $R/16 --remove-label spoolway:in-progress" "$CALLS"'
check "counts: a report with one open target stays open" '! grep -qE "^gh issue close $R/11 " "$CALLS"'
check "counts: a comment URL of the digest does not cite a report, and a report nobody cites stays open" \
  '! grep -qE "^gh issue close $R/(12|13) " "$CALLS"'
check "counts: a line with text after the URL is no citation" '[ "$(grep -c "^gh issue close $R/10 " "$CALLS")" = 1 ] && grep -qF "$R/20" "$BODY_DIR/close-10.txt" && ! grep -qF "$R/26" "$BODY_DIR/close-10.txt"'
check "counts: an issue without run-report that a closed target cites is not closed" '! grep -qE "^gh issue close $R/14 " "$CALLS"'
check "counts: a refused close is a note and the batch goes on to close the next report and post the comment" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue close $R/15 " "$CALLS" && grep -qE "^gh issue close $R/16 --reason completed" "$CALLS" && grep -qE "^gh issue comment $digest " "$CALLS"' "rc=$rc $(cat "$work/err")"
b=$(last_body)
check "counts: the digest's comment lists the reports closed and the one it could not close" \
  'grep -qF -- "- Closed as completed, all its targets done: $R/10" "$b" && grep -qF -- "- Closed as completed, all its targets done: $R/16" "$b" && ! grep -qF -- "done: $R/15" "$b" && grep -qF -- "- Note: $R/15 was not closed: close refused" "$b"' "$(cat "$b")"
check "counts: no comment or body writes a closing keyword before an issue" \
  '! grep -rEiq "\b(close[sd]?|fix(e[sd])?|resolve[sd]?)[: ]+(https://github\.com/[^ ]+/issues/[0-9]+|#[0-9]+)" "$BODY_DIR"'
: > "$CALLS"
run feeding-back.sh counts
check "counts: a second call posts and closes nothing" '[ $rc -eq 0 ] && [ "$(closes)" = 0 ] && ! grep -q "issue comment" "$CALLS" && grep -q "already posted" "$work/out"' "rc=$rc $(cat "$work/err")"

# A URL that is the prefix of another closed one is still its own report.
make_task counts
mk_issue 12 OPEN "run-report" "a report"
mk_issue 1 OPEN "run-report" "a report with a shorter number"
mk_issue 20 CLOSED "" "$(origin 12)"
mk_issue 21 CLOSED "" "$(origin 1)"
set_reports 12 1
cited_by 12 20
cited_by 1 21
run feeding-back.sh counts
check "counts: a report whose number is the prefix of one already closed is closed too" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue close $R/12 " "$CALLS" && grep -qE "^gh issue close $R/1 " "$CALLS"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"

# A search that fails is a note: the report is not closed, and not taken for an uncited one.
make_task counts
mk_issue 10 OPEN "run-report" "a report"
mk_issue 20 CLOSED "" "$(origin 10)"
set_reports 10
cited_by 10 20
: > "$G/search.fail.10"
printf 'received: 0\n' > "$scratch/intake.md"
run feeding-back.sh counts
check "counts: a search that fails closes nothing, is noted on the comment, and does not stop the batch" \
  '[ $rc -eq 0 ] && [ "$(closes)" = 0 ] && grep -qF -- "- Note: $R/10 was not checked" "$(last_body)"' "rc=$rc $(cat "$work/err")"
make_task counts
: > "$G/list.fail"
printf 'received: 0\n' > "$scratch/intake.md"
run feeding-back.sh counts
check "counts: a run-report list the tracker refuses is a note, and the counts are still posted" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue comment $digest " "$CALLS" && grep -qF -- "- Note: the closing safety net did not run" "$(last_body)"' "rc=$rc $(cat "$work/err")"

# --- apply: a dropped report is closed as not planned ------------------------------------------

make_task route
mk_issue 30 OPEN "run-report,needs-info" "already counted"
mk_issue 31 OPEN "bug" "not a run report"
mk_issue 32 CLOSED "run-report" "already closed"
mk_issue 33 OPEN "run-report" "dropped, close refused"
cat > "$scratch/route.md" <<LEDGER
## The report restates what an issue counts
- decision: drop
- inputs: 4
- sources: $R/30, $R/31, $R/32, $digest#issuecomment-4
- summary: Already counted elsewhere.
- reason: already counted in example/app#346

## Another that cannot be closed
- decision: drop
- inputs: 1
- sources: $R/33
- summary: Overtaken.
- reason: overtaken by a later change
LEDGER
FAIL_CLOSE=33 run feeding-back.sh apply
check "apply: a dropped run report is closed as not planned with its reason, the digest and its labels removed" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue close $R/30 --reason not planned --comment " "$CALLS" && grep -qF "already counted in example/app#346" "$BODY_DIR/close-30.txt" && grep -qF "$digest" "$BODY_DIR/close-30.txt" && grep -qE "^gh issue edit $R/30 --remove-label needs-info" "$CALLS"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"
check "apply: a dropped source without run-report, one already closed and a digest comment are left alone" \
  '! grep -qE "^gh issue close $R/(31|32) " "$CALLS" && ! grep -q "issuecomment" "$CALLS"'
check "apply: a refused close of a dropped report is a note and the batch goes on" \
  '[ "$(grep -c "^gh issue close" "$CALLS")" = 2 ] && [ "$(wc -l < "$scratch/route.applied.tsv")" = 2 ] && grep -qF "$R/33 was not closed as dropped" "$scratch/closing.notes"'
check "apply: the applied line carries the block's sources" \
  'cut -f5 "$scratch/route.applied.tsv" | head -1 | grep -qF "$R/30,$R/31,$R/32,$digest#issuecomment-4"'
printf 'received: 5\n' > "$scratch/intake.md"
sed -i 's/^stage: route$/stage: counts/' "$task"
printf '[]\n' > "$G/reports.json"
run feeding-back.sh counts
check "counts: the reports apply closed as dropped are listed on the comment, with the note for the one it could not" \
  '[ $rc -eq 0 ] && b=$(last_body) && grep -qF -- "- Closed as not planned, dropped by the batch: $R/30" "$b" && grep -qF -- "- Note: $R/33 was not closed as dropped" "$b"' "rc=$rc $(cat "$work/err") $(cat "$(last_body)")"
kw=Fix
make_task route
mk_issue 30 OPEN "run-report" "x"
printf '## A drop\n- decision: drop\n- inputs: 1\n- sources: %s/30\n- summary: s\n- reason: %s\n' "$R" "${kw}es #12" > "$scratch/route.md"
run feeding-back.sh apply
check "apply refuses a drop reason that carries a closing reference, and closes nothing" '[ $rc -eq 64 ] && grep -q "closing reference" "$work/err" && [ "$(closes)" = 0 ]'

# --- select: the daily selection of urgent run reports -----------------------------------------

make_task select feeding-back-urgent
mk_issue 40 OPEN "run-report,P1-high" "urgent, uncited"
mk_issue 41 OPEN "run-report,bug" "a bug, uncited"
mk_issue 42 OPEN "run-report,P1-high" "urgent, cited by an open issue"
mk_issue 43 OPEN "run-report" "no urgency label, uncited"
mk_issue 44 OPEN "run-report,bug" "a bug cited by a closed issue"
mk_issue 52 OPEN "needs-triage" "$(origin 42)"
mk_issue 53 CLOSED "needs-triage" "$(origin 44)"
set_reports 40 41 42 43 44
cited_by 40
cited_by 41 53
cited_by 42 52
cited_by 43
cited_by 44 53
: > "$G/search/41"; echo '[]' > "$G/search/41"
run feeding-back.sh select
check "select: a P1-high and a bug report with no Origin citation are selected" \
  '[ $rc -eq 0 ] && grep -qxF "$R/40" "$scratch/urgent.reports" && grep -qxF "$R/41" "$scratch/urgent.reports"' "rc=$rc $(cat "$work/err") $(cat "$work/out")"
check "select: a cited report, a closed-cited one and an unlabelled one are not" \
  '! grep -qE "/(42|43|44)$" "$scratch/urgent.reports" && [ "$(wc -l < "$scratch/urgent.reports")" = 2 ]' "$(cat "$scratch/urgent.reports")"
check "select: it records the newest open weekly digest, not the ticket" '[ "$(cat "$scratch/urgent.digest")" = "$open_digest" ]'
check "select: it opens, labels, closes and comments on nothing" '! grep -qE "^gh issue (create|close|edit|comment)" "$CALLS"'

make_task select feeding-back-urgent
mk_issue 43 OPEN "run-report" "no urgency label, uncited"
mk_issue 42 OPEN "run-report,P1-high" "cited by an open issue"
mk_issue 52 OPEN "needs-triage" "$(origin 42)"
set_reports 42 43
cited_by 42 52
cited_by 43
run feeding-back.sh select
check "select: with nothing urgent and uncited it exits 1, writes no selection and runs nothing" \
  '[ $rc -eq 1 ] && [ ! -e "$scratch/urgent.reports" ] && [ ! -e "$scratch/urgent.digest" ] && grep -q "nothing to run" "$work/out"' "rc=$rc $(cat "$work/err") $(cat "$work/out")"
make_task select feeding-back-urgent
mk_issue 40 OPEN "run-report,P1-high" "urgent"
set_reports 40
: > "$G/search.fail.40"
run feeding-back.sh select
check "select: a report whose citations cannot be read is left out, not taken for uncited" \
  '[ $rc -eq 1 ] && [ ! -e "$scratch/urgent.reports" ] && grep -q "tomorrow retries" "$work/err"' "rc=$rc $(cat "$work/err")"
make_task select feeding-back-urgent
mk_issue 40 OPEN "run-report,P1-high" "urgent"
set_reports 40
cited_by 40
echo '[]' > "$G/digests.json"
run feeding-back.sh select
check "select: with no open weekly digest it is refused, naming why, and selects nothing" \
  '[ $rc -eq 2 ] && grep -q "REFUSED: no weekly digest is open" "$work/err" && [ ! -e "$scratch/urgent.reports" ]' "rc=$rc $(cat "$work/err")"
make_task route feeding-back-urgent
run feeding-back.sh select
check "select refuses to run on another step's stage" '[ $rc -eq 64 ]'

# --- apply and notify in an urgent run ------------------------------------------------------------

make_task route feeding-back-urgent
mk_issue 40 OPEN "run-report,P1-high" "urgent"
mk_issue 41 OPEN "run-report,bug" "a bug"
mk_issue 45 OPEN "run-report,bug" "a bug route never reached"
mk_issue 46 OPEN "run-report,P1-high" "urgent, dropped"
printf '%s/40\n%s/41\n%s/45\n%s/46\n' "$R" "$R" "$R" "$R" > "$scratch/urgent.reports"
printf '%s\n' "$open_digest" > "$scratch/urgent.digest"
printf 'received: 3\n' > "$scratch/intake.md"
cat > "$scratch/route.md" <<LEDGER
## The report step loses its handoff
- decision: route
- inputs: 2
- sources: $R/40, $R/41
- summary: Two urgent reports say the report step loses its handoff.
- repo: example/project
- class: bug
- priority: P1-high
- mvp: no
- type: Developing

## A report that is overtaken
- decision: drop
- inputs: 1
- sources: $R/46
- summary: Overtaken.
- reason: overtaken by a later change
LEDGER
run feeding-back.sh apply
check "urgent apply: the routed issue cites the open weekly digest, not the ticket, and the reports in its Origin list" \
  '[ $rc -eq 0 ] && grep -qF "weekly digest $open_digest" "$BODY_DIR/0.md" && ! grep -qF "weekly digest $digest:" "$BODY_DIR/0.md" && grep -qxF -- "- $R/40" "$BODY_DIR/0.md" && grep -qxF -- "- $R/41" "$BODY_DIR/0.md"' "rc=$rc $(cat "$work/err") $(cat "$BODY_DIR/0.md" 2>&1)"
check "urgent apply: the dropped report is closed as not planned" 'grep -qE "^gh issue close $R/46 --reason not planned" "$CALLS"'
sed -i 's/^stage: route$/stage: notify/' "$task"
run feeding-back.sh notify
b=$(last_body)
check "notify: one comment on the open weekly digest, not on the ticket, with what the batch did" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue comment $open_digest " "$CALLS" && ! grep -qE "^gh issue comment $digest " "$CALLS" && grep -qx -- "- Selected: 4" "$b" && grep -qx -- "- Routed: 2" "$b" && grep -qx -- "- Dropped: 1" "$b" && grep -qF -- "- Closed as not planned, dropped by the batch: $R/46" "$b"' "rc=$rc $(cat "$work/err") $(cat "$b" 2>&1)"
unrouted_text=$(cat "$b")
check "notify: a selected report that was never routed is left as a note for a person, the routed ones are not" \
  'grep -qF "Needs a person" "$b" && grep -qxF -- "- Not routed: $R/45" "$b" && ! grep -qxF -- "- $R/45" "$b" && ! grep -qxF -- "- $R/40" "$b" && ! grep -qxF -- "- $R/46" "$b"' "$(cat "$b")"
: > "$CALLS"
run feeding-back.sh notify
check "notify: a second call posts nothing more" '[ $rc -eq 0 ] && ! grep -q "issue comment" "$CALLS" && grep -q "already posted" "$work/out"'
make_task notify feeding-back-urgent
run feeding-back.sh notify
check "notify: with no selection it posts nothing" '[ $rc -eq 0 ] && ! grep -q "issue comment" "$CALLS"'
# The needs-a-person list is not an Origin list: the next day's select takes the report again.
digest_comment=$unrouted_text
make_task select feeding-back-urgent
mk_issue 45 OPEN "run-report,bug" "a bug route never reached"
mk_issue 51 OPEN "" "$digest_comment"
set_reports 45
cited_by 45 51
run feeding-back.sh select
check "select: a report listed as needing a person on the digest is selected again" \
  '[ $rc -eq 0 ] && grep -qxF "$R/45" "$scratch/urgent.reports"' "rc=$rc $(cat "$work/err") $(cat "$work/out")"
make_task route feeding-back-urgent
run feeding-back.sh notify
check "notify refuses to run on another step's stage" '[ $rc -eq 64 ]'

# --- the whole tree ---------------------------------------------------------------------------

check "no prompt, template or script of the urgent run carries a closing keyword before an issue" \
  '! grep -rEiq "\b(close[sd]?|fix(e[sd])?|resolve[sd]?)[: ]+([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?(#[0-9]+|https?://[^ ]+/issues/[0-9]+)" "$types/pipelines/feeding-back-urgent.yml" "$uintake" "$types/templates/tasks/feeding-back-urgent.md" "$real/types/scripts/spoolway/feeding-back.sh"'
check "feeding-back.sh names no repository of its own" \
  '! grep -vE "^[[:space:]]*#" "$real/types/scripts/spoolway/feeding-back.sh" | grep -qE "theTestTube|example/"'

if command -v spoolway > /dev/null; then
  home="$work/spoolhome"
  mkdir -p "$home" "$work/consumer"
  cp -R "$repo/.spoolway" "$work/consumer/.spoolway"
  rm -f "$work/consumer/.spoolway/types.subset"
  cp -R "$types/pipelines/." "$work/consumer/.spoolway/pipelines/"
  cp -R "$types/prompts/." "$work/consumer/.spoolway/prompts/"
  cp -R "$types/templates/." "$work/consumer/.spoolway/templates/"
  mkdir -p "$work/consumer/scripts"
  cp -R "$work/app/scripts/spoolway" "$work/consumer/scripts/spoolway"
  git -C "$work/consumer" init -q -b main
  git -C "$work/consumer" add -A && git -C "$work/consumer" -c user.email=t@t -c user.name=t commit -qm init
  out=$(cd "$work/consumer" && HOME="$home" timeout 120 spoolway pipeline check < /dev/null 2>&1); status=$?
  check "spoolway pipeline check passes with the urgent pipeline in the consumer" '[ $status -eq 0 ]' "$(printf '%s' "$out" | tail -8)"
  check "...and lists feeding-back-urgent among its pipelines" 'grep -qw feeding-back-urgent <<<"$out"' "$(printf '%s' "$out" | tail -8)"
else
  fail "spoolway is on PATH"
fi

[ "$failures" -eq 0 ]
