#!/usr/bin/env bash
# Offline test for the participant issues of the Feeding-back types: `reply`'s attendance test and
# the `Origin` lists it writes on mirrors, and `counts`' carrying, closing and escalating of open
# public issues. The shipped script runs against a stateful stub `gh` on PATH: nothing reaches GitHub,
# and every body here is invented.
# Usage: tests/spoolway-feeding-back-participants.test.sh (needs bash, jq, awk, sed and date)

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

intake="$types/prompts/feeding-back-intake/PROMPT.md"
route="$types/prompts/feeding-back-route/PROMPT.md"
check "intake reads the open public issues with no creation window, and those created since the digest" \
  'grep -qF -- "\`list-items\` of \`<public>\` with \`--state open --limit 1000\`" "$intake" && grep -qF -- "--state all --created-since <the digest" "$intake"'
check "intake leaves out run-report issues, reads metadata only and asks for no comment body" \
  'grep -qF "none of whose \`labels\` has the name \`run-report\`" "$intake" && grep -qF "as metadata only (no \`--with-body\`)" "$intake" && ! grep -qF authorAssociation "$intake" && grep -qF "read no comment'"'"'s body" "$intake"'
check "intake keeps the metadata fields of a participant issue and never reads its title" \
  'grep -qF "Keep only its \`number\`, \`url\`, \`labels\`, \`state\`, \`createdAt\` and" "$intake" && grep -qF "the title is never read" "$intake"'
check "route writes the public URL in the mirror's Origin list, through the command" \
  'grep -qF "origins.md" "$route" && grep -qF "writes that URL in an \`Origin\` list on the mirror" "$route"'
check "the pipeline version is past 1.6" 'grep -qxF "version: \"1.9\"" "$types/pipelines/feeding-back.yml"'

# --- A stateful stub `gh` ---------------------------------------------------------------------

mkdir -p "$work/bin" "$work/home/queue" "$work/app/scripts/spoolway"
cp "$real"/types/scripts/spoolway/*.sh "$work/app/scripts/spoolway/"
export CALLS="$work/calls" G="$work/g" BODY_DIR="$work/bodies"
cat > "$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS"
filter= repo= comment= bodyf=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    --jq) filter=${args[i + 1]} ;;
    --repo) repo=${args[i + 1]} ;;
    --comment) comment=${args[i + 1]} ;;
    --body-file) bodyf=${args[i + 1]} ;;
  esac
done
# file_of <URL, or number with --repo>: the fixture of an issue.
file_of() {
  case "$1" in
    https://*) local p=${1#https://github.com/}; echo "$G/issues/${p%/issues/*}/${1##*/}.json" ;;
    *) echo "$G/issues/$repo/$1.json" ;;
  esac
}
answer() { if [ -n "$filter" ]; then jq -r "$filter" "$@"; else jq -c . "$@"; fi; }
case "$1 $2" in
  "api user") echo batch-bot ;;
  "api repos/"*"/timeline") f=$(file_of "https://github.com/$(sed 's|^repos/||; s|/timeline$||' <<< "$2")"); jq '.timeline' "$f" | jq -r "$filter" ;;
  "api repos/"*"/comments") f=$(file_of "https://github.com/$(sed 's|^repos/||; s|/comments$||' <<< "$2")"); [ -f "$f" ] && jq '.rest' "$f" | jq -r "$filter"; true ;;
  "api repos/"*) f=$(file_of "https://github.com/${2#repos/}"); jq -r "$filter" "$f" ;;
  "issue list")
    [ -f "$G/list.fail" ] && { echo "list refused" >&2; exit 1; }
    case "$*" in *"--label run-report"*) echo '[]' | jq -r "$filter"; exit 0 ;; esac
    cat "$G/issues/$repo"/*.json | jq -s 'map(select(.state == "OPEN"))' | jq -r "$filter" ;;
  "issue view") f=$(file_of "$3"); [ -f "$f" ] || { echo "no such issue" >&2; exit 1; }; answer "$f" ;;
  "issue close")
    f=$(file_of "$3")
    [ -z "$comment" ] || printf '%s\n' "$comment" > "$BODY_DIR/close-$(basename "$f" .json).txt"
    [ -f "$G/close.fail" ] && { echo "close refused" >&2; exit 1; }
    jq '.state = "CLOSED"' "$f" > "$f.tmp" && mv "$f.tmp" "$f" ;;
  "issue edit") ;;
  "issue comment")
    n=$(ls "$BODY_DIR" | wc -l)
    [ -z "$bodyf" ] || cp "$bodyf" "$BODY_DIR/$n.md"
    echo "https://github.com/acme/project/issues/50#issuecomment-$n" ;;
esac
exit 0
FAKE
chmod +x "$work/bin/gh"

P=https://github.com/acme/project/issues
F=https://github.com/acme/feedback/issues
digest=$P/50
task=$work/home/queue/t1.md
scratch=$work/home/scratch/t1

# mk <owner/repo> <n> <state> <state reason> <labels> <created> <body>
mk() {
  mkdir -p "$G/issues/$1"
  jq -n --arg u "https://github.com/$1/issues/$2" --arg s "$3" --arg r "$4" --arg l "$5" --arg c "$6" --arg b "$7" \
    '{url: $u, state: $s, stateReason: $r, createdAt: ($c + "T10:00:00Z"), body: $b, author_association: "OWNER",
      labels: ($l | split(",") | map(select(. != "") | {name: .})), comments: [], rest: [], timeline: []}' > "$G/issues/$1/$2.json"
}
patch() { local f=$G/issues/$1/$2.json; jq "$3" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; }
# pub <n> [<labels>] [<created>] [<state reason>]: an open public issue with an invented body.
pub() { mk acme/feedback "$1" OPEN "${4:-}" "${2:-}" "${3:-2026-11-30}" "invented words of tester number $1"; }
# mirror <n> <state> <state reason> <public n> [<repo>]: an issue citing the public one in an Origin list.
mirror() {
  local r=${5:-acme/project}
  mk "$r" "$1" "$2" "$3" "needs-triage" 2026-10-03 "$(printf 'Origin, from the weekly digest %s:\n- %s/%s' "$digest" "$F" "$4")"
  patch acme/feedback "$4" ".timeline += [{event: \"cross-referenced\", source: {issue: {html_url: \"https://github.com/$r/issues/$1\"}}}]"
}
# listed <action> <n>...: participants.md blocks for public issues.
listed() {
  local a=$1 n; shift
  for n in "$@"; do printf '## acme/feedback#%s\n- url: %s/%s\n- kind: public\n- action: %s\n' "$n" "$F" "$n" "$a"; done >> "$scratch/participants.md"
}
make_task() { # <stage>
  printf -- '---\nid: t1\nstage: %s\npipeline: feeding-back\nrun: r1\nticket: %s\nbranch: task/t1\n---\n\n## Status Log\n- a line\n' "$1" "$digest" > "$task"
  rm -rf "$scratch" "$BODY_DIR" "$G"
  mkdir -p "$scratch" "$BODY_DIR" "$G/issues"; : > "$CALLS"
}
run() {
  (cd "$work/app" && PATH="$work/bin:$PATH" RUN_REPORT_REPO=acme/project FEEDING_BACK_SEARCH_PAUSE=0 FEEDING_BACK_TODAY=2026-12-07 \
    SPOOLWAY_TASK_FILE="$task" SPOOLWAY_TASK=t1 bash "scripts/spoolway/feeding-back.sh" "$@" < /dev/null) > "$work/out" 2> "$work/err"
  rc=$?
}
last_body() { ls -t "$BODY_DIR"/[0-9]*.md | head -1; }
why() { echo "rc=$rc $(cat "$work/err") $(cat "$CALLS") $(cat "$BODY_DIR"/*.md 2> /dev/null)"; }

# --- counts: carrying, closing and escalating ---------------------------------------------------

make_task counts
pub 101 "" 2026-10-01                 # both mirrors completed
pub 102 "" 2026-11-30                 # one mirror open
pub 103 "ready-for-agent" 2026-11-30  # a mirror not planned
pub 104 "run-report" 2026-10-01       # a run report in the participant repository
pub 105 "" 2026-10-01                 # no mirror
pub 106 "" 2026-11-09                 # 4 batches old
pub 107 "" 2026-11-10                 # 3 batches old
pub 108 "" 2026-11-30 REOPENED        # reopened by its author
pub 109 "" 2026-11-30                 # cited only by outsiders
mirror 201 CLOSED COMPLETED 101
mirror 202 CLOSED COMPLETED 101
mirror 203 CLOSED COMPLETED 102
mirror 204 OPEN "" 102
mirror 205 CLOSED NOT_PLANNED 103
mirror 206 CLOSED COMPLETED 103
mirror 207 CLOSED COMPLETED 104
mirror 208 OPEN "" 106
mirror 209 CLOSED COMPLETED 108
mirror 1 CLOSED COMPLETED 109 stranger/repo   # another owner's repository
mirror 210 CLOSED COMPLETED 109                # the line written by an outsider
patch acme/project 210 '.author_association = "NONE"'
listed carry 101 102
printf 'received: 0\n' > "$scratch/intake.md"
run counts
b=$(last_body)
check "counts: every mirror completed gets the closing reply and the close as completed" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue close $F/101 --reason completed --comment " "$CALLS" && grep -qF "This was generated by AI" "$BODY_DIR/close-101.txt" && grep -qF "coming version" "$BODY_DIR/close-101.txt"' "$(why)"
check "the closing reply names no issue, link or repository" '! grep -qE "https://|#[0-9]|acme" "$BODY_DIR/close-101.txt"'
check "counts: one open mirror leaves the public issue open" '! grep -qE "^gh issue close $F/102 " "$CALLS"'
check "counts: a mirror closed as not planned puts the issue on ready-for-human, says it needs a person and closes nothing" \
  'grep -qE "^gh issue edit $F/103 --add-label ready-for-human" "$CALLS" && ! grep -qE "^gh issue close $F/103 " "$CALLS" && grep -qE "^- Needs a person: acme/feedback#103 " "$b"' "$(why)"
check "counts: a run-report issue of the participant repository is ignored" \
  '! grep -qE "feedback(/issues/|#)104" "$CALLS" "$b"' "$(why)"
check "counts: a reopened issue is not answered or closed again, and needs a person" \
  '! grep -qE "^gh issue close $F/108 " "$CALLS" && grep -qE "^- Needs a person: acme/feedback#108 was reopened" "$b"' "$(why)"
check "counts: an outsider's Origin list, here or in another owner's repository, closes nothing" \
  '! grep -qE "^gh issue close $F/109 " "$CALLS" && grep -qx -- "- acme/feedback#109: age 1, no mirror" "$b"' "$(why)"
check "counts: each open unfixed issue is listed with its mirrors, their state, labels and its age in batches" \
  'grep -qx -- "- acme/feedback#102: age 1, mirrors acme/project#203 closed completed (labels: needs-triage); acme/project#204 open (labels: needs-triage)" "$b" && grep -qx -- "- acme/feedback#103: age 1, mirrors acme/project#205 closed not_planned (labels: needs-triage); acme/project#206 closed completed (labels: needs-triage)" "$b" && grep -qx -- "- acme/feedback#105: age 9, no mirror" "$b"' "$(cat "$b")"
check "counts: it needs a person from 4 batches and not before" \
  'grep -qE "^- Needs a person: acme/feedback#106 is unfixed after 4 batches" "$b" && grep -qE "^- Needs a person: acme/feedback#105 .*no mirror cites it" "$b" && ! grep -qE "^- Needs a person: acme/feedback#(102|107) " "$b"' "$(cat "$b")"
check "counts: the closed issue leaves the list and is named as closed" \
  '! grep -qE "^- acme/feedback#101:" "$b" && grep -qxF -- "- Answered and closed as completed, every mirror done: $F/101" "$b"' "$(cat "$b")"
check "counts: no line of the comment is an Origin citation" '! grep -qxE -- "- https://github\.com/[^ ]+" "$b"' "$(cat "$b")"
check "counts: no participant text reaches the comment" '! grep -rqF "invented words" "$BODY_DIR" "$scratch"'

# A refused close is a note; the retry closes without a second reply.
make_task counts
pub 101
mirror 201 CLOSED COMPLETED 101
listed carry 101
: > "$G/close.fail"
run counts
check "counts: a refused close is a note and the issue stays listed" \
  '[ $rc -eq 0 ] && grep -qF -- "- Note: $F/101 was not closed" "$(last_body)" && grep -qE "^- acme/feedback#101:" "$(last_body)"' "$(why)"
rm -f "$G/close.fail" "$scratch"/feeding-back.r1.url; : > "$CALLS"
patch acme/feedback 101 '.rest = [{user: {login: "batch-bot"}, author_association: "OWNER", body: "x\n<!-- spoolway-feeding-back-closing -->", html_url: "u"}]'
run counts
check "counts: a reply already posted is not posted again" \
  '[ $rc -eq 0 ] && grep -qE "^gh issue close $F/101 --reason completed$" "$CALLS"' "$(why)"

# The guard: a participant body that holds a line of the reply stops it.
make_task counts
pub 101
mirror 201 CLOSED COMPLETED 101
patch acme/feedback 101 '.body = "Thanks for the report. The work on it is done, and it reaches you in a coming version. If you still see the problem after updating, please open a new issue."'
listed carry 101
run counts
check "counts refuses a closing reply that would carry a body line, and posts and closes nothing" \
  '[ $rc -eq 64 ] && grep -qF "participant text never enters" "$work/err" && ! grep -qE "^gh issue (close|comment)" "$CALLS"' "$(why)"

make_task counts
pub 101
listed carry 101
: > "$G/list.fail"
run counts
check "counts: a participant list the tracker refuses is a note, not a stop" \
  '[ $rc -eq 0 ] && grep -qF -- "- Note: the open participant issues of acme/feedback could not be listed" "$(last_body)"' "$(why)"

# --- reply: the attendance test and the Origin lists --------------------------------------------

make_task route
pub 101
patch acme/feedback 101 '.rest = [{user: {login: "someone"}, author_association: "OWNER", body: "> *This was generated by AI during triage.*\nRecorded.", html_url: "https://github.com/acme/feedback/issues/101#issuecomment-1"}]'
listed acknowledge 101
run reply
check "reply posts no second acknowledgement on a thread acknowledged before the marker existed" \
  '[ $rc -eq 0 ] && ! grep -q "issue comment" "$CALLS" && grep -q "attended" "$scratch/participants.applied.tsv"' "$(why)"
make_task route
pub 101
patch acme/feedback 101 '.rest = [{user: {login: "batch-bot"}, author_association: "NONE", body: "Recorded.", html_url: "https://github.com/acme/feedback/issues/101#issuecomment-1"}]'
listed acknowledge 101
run reply
check "...nor on one the posting account commented on" '[ $rc -eq 0 ] && ! grep -q "issue comment" "$CALLS"' "$(why)"

make_task route
pub 101
pub 104 run-report
listed carry 101
listed acknowledge 104
run reply
check "reply writes nothing on a carried issue or a run report" '[ $rc -eq 0 ] && ! grep -qE "^gh issue (comment|edit)" "$CALLS"' "$(why)"

make_task route
pub 101
mk acme/project 201 OPEN "" "" 2026-10-03 "Made from $F/101"
mk acme/project 202 CLOSED COMPLETED "" 2026-10-03 "$(printf 'Origin:\n- %s/101' "$F")"
listed carry 101
printf -- '- %s/101 acme/project#201\n- %s/101 acme/project#202\n' "$F" "$F" > "$scratch/origins.md"
run reply
check "reply writes the public URL in an Origin list on a mirror that lacks it, and only there" \
  '[ $rc -eq 0 ] && [ "$(grep -c "^gh issue comment" "$CALLS")" = 1 ] && grep -qE "^gh issue comment 201 --repo acme/project " "$CALLS" && grep -qxF -- "- $F/101" "$(last_body)" && grep -qF "weekly digest $digest" "$(last_body)"' "$(why)"
for bad in "- $F/101 stranger/repo#1" "- $F/101 acme/feedback#101" "- $F/101 acme/project#50" "- $F/999 acme/project#201" "- $F/101 acme/project#201 and more"; do
  : > "$CALLS"
  printf '%s\n' "$bad" > "$scratch/origins.md"
  run reply
  check "reply refuses the origins.md line: $bad" '[ $rc -eq 64 ] && ! grep -q "issue comment" "$CALLS"' "$(why)"
done

[ "$failures" -eq 0 ]
