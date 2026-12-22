#!/usr/bin/env bash
# Offline test for feeding-back.sh behind the tracker module: every mode (apply, reply, counts,
# rotate, select, notify) runs with TRACKER_PROVIDER naming the fake provider
# (tests/fake-tracker.sh, tests/fixtures/tracker/) for items that are not GitHub's, with a `gh` on
# PATH that fails the suite when it is asked an issue route or `api user`. It proves each mode's
# happy path, that no `gh` call is made for issue work, a 69 and the other failures, the text
# protections of the public participants, and what the script does and does not do under each
# declaration a provider has not verified. Nothing reaches a tracker or the network.
#
# Usage: tests/spoolway-tracker-feeding-back.test.sh (needs bash, git, jq, awk, sha256sum and cmp)

set -u
unset "${!SPOOLWAY_@}" TRACKER_PROVIDER TRACKER_SLOT TRACKER_MCP_PREFIX RUN_REPORT_REPO FINDINGS_REPO MATERIALIZING_REPO COMPANION_ENV_FILE
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

repo="$(cd "$(dirname "$0")/.." && pwd)"
shipped="$repo/claude-plugin/spoolway/types/scripts/spoolway"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# --- The fakes ---------------------------------------------------------------------------------

mkdir -p "$work/bin" "$work/state"
cp "$repo/tests/fake-tracker.sh" "$work/bin/fake-tracker"
cp "$repo/tests/fake-gh.sh" "$work/bin/gh-real"
# A `gh` that fails the suite when it is asked for an issue: an issue route, `api user`, an API route under
# /issues, or a repository resolution (merge asks the last for its code repository, and says so).
cat > "$work/bin/gh" <<'FAKE'
#!/bin/sh
echo "gh $*" >> "$GH_CALLS"
illegal() { echo "gh $*" >> "$GH_ILLEGAL"; echo "the suite's gh was asked an issue route: gh $*" >&2; exit 99; }
case "$1 $2" in
  "issue "*) illegal "$@" ;;
  "repo view") [ -n "${GH_ALLOW_REPO_VIEW:-}" ] || illegal "$@" ;;
  "api "*) case "$2" in user | repos/*/issues | repos/*/issues/*) illegal "$@" ;; esac ;;
esac
exec "$GH_REAL" "$@"
FAKE
chmod +x "$work/bin/fake-tracker" "$work/bin/gh" "$work/bin/gh-real"
export GH_REAL="$work/bin/gh-real" GH_CALLS="$work/gh-calls" GH_ILLEGAL="$work/gh-illegal"
export FAKE_GH_STATE="$work/gh-state" FAKE_GH_FIXTURES="$repo/tests/fixtures/gh" FAKE_GH_MISSES="$work/gh-misses"
export FAKE_TRACKER_STATE="$work/state" FAKE_TRACKER_FIXTURES="$repo/tests/fixtures/tracker" FAKE_TRACKER_MISSES="$work/tracker-misses"
export CALLS="$work/tracker-calls"
mkdir -p "$FAKE_GH_STATE"
: > "$GH_CALLS"; : > "$GH_ILLEGAL"; : > "$FAKE_GH_MISSES"; : > "$FAKE_TRACKER_MISSES"; : > "$CALLS"
export PATH="$work/bin:$PATH"
# The machine's own keys must not leak in: the file of the seam's keys is this one.
export COMPANION_ENV_FILE="$work/companion.env"
: > "$COMPANION_ENV_FILE"

provider="$work/bin/fake-tracker"
use_provider() { export TRACKER_PROVIDER="$provider"; }
no_provider() { unset TRACKER_PROVIDER; }

U=https://tracker.test/org/project/_workitems/edit
state=$work/state
UF=https://tracker.test/org/feedback/_workitems/edit
CLOSING_MARK='<!-- spoolway-feeding-back-closing -->'

reset_state() {
  rm -rf "$state"
  mkdir -p "$state"
  echo '[]' > "$state/items.json"
  : > "$CALLS"
  : > "$GH_CALLS"
}
# add_item <n> <state> <labels, comma separated> <body> [<comment body>...]: an item of org/project.
add_item() {
  local n=$1 st=$2 labels=$3 body=$4
  shift 4
  jq --arg u "$U/$n" --argjson n "$n" --arg s "$st" --arg l "$labels" --arg b "$body" '$ARGS.positional as $c |
    . + [{url: $u, number: $n, title: "item \($n)", state: $s, stateReason: (if $s == "CLOSED" then "COMPLETED" else null end),
          labels: ($l | split(",") | map(select(. != ""))), body: $b, createdAt: "2026-12-0\($n % 9 + 1)T08:00:00Z",
          comments: ($c | to_entries | map({url: "\($u)#comment-\(.key + 1)", author: {login: "maria"}, authorAssociation: "COLLABORATOR", body: .value, createdAt: "2026-12-10T10:00:00Z"}))}]' \
    "$state/items.json" --args "$@" > "$state/items.tmp" && mv "$state/items.tmp" "$state/items.json"
}
# add_f <n> ...: as add_item, in the container org/feedback.
add_f() {
  add_item "$@"
  jq --arg o "$U/$1" --arg n "$UF/$1" '(.[] | select(.url == $o)) |= (.url = $n)' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"
}
set_declarations() { printf '%s\n' "$1" > "$state/declarations.json"; }
fail_op() { printf '%s' "$2" > "$state/fail.$1"; }
patch_item() { jq --arg u "$1" "(.[] | select(.url == \$u)) |= ($2)" "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"; }
item_field() { jq -r --arg u "$U/$1" ".[] | select(.url == \$u) | $2" "$state/items.json"; }
f_field() { jq -r --arg u "$UF/$1" ".[] | select(.url == \$u) | $2" "$state/items.json"; }
item_body() { jq -j --arg u "$U/$1" '.[] | select(.url == $u) | .body' "$state/items.json"; }
no_gh_issue() { [ ! -s "$GH_ILLEGAL" ]; }
said() { printf 'rc=%s out=%s err=%s' "$rc" "$(cat "$work/out" 2> /dev/null)" "$(cat "$work/err" 2> /dev/null)"; }
retitle() { patch_item "$U/$1" ".title = \"$2\""; }
nitems() { jq length "$state/items.json"; }

bapp=$work/bapp
mkdir -p "$bapp/scripts/spoolway" "$work/bhome/queue"
cp "$shipped"/*.sh "$bapp/scripts/spoolway/"
git -C "$bapp" init -q
btask=$work/bhome/queue/t1.md
bscratch=$work/bhome/scratch/t1
make_btask() {
  local stage=$1
  [ "$stage" != reply ] || stage=route
  printf -- '---\nid: t1\nstage: %s\npipeline: feeding-back\nrun: r1\nticket: %s\nbranch: task/t1\n---\n\n## Status Log\n- a line\n' "$stage" "${2:-$U/50}" > "$btask"
  rm -rf "$bscratch"
  mkdir -p "$bscratch"
}
brun() {
  (cd "$bapp" && FEEDING_BACK_SEARCH_PAUSE=0 FEEDING_BACK_TODAY=2026-12-10 SPOOLWAY_TASK_FILE="$btask" SPOOLWAY_TASK=t1 \
    bash scripts/spoolway/feeding-back.sh "$@") > "$work/out" 2> "$work/err" < /dev/null
  rc=$?
}
# digest_text: every comment on the digest.
digest_text() { item_field 50 '[.comments[].body] | join("\n")'; }
# world: the digest 50 and nothing else.
world() {
  reset_state
  add_item 50 OPEN "" "the digest"
  retitle 50 "Weekly digest 2026-W50"
  use_provider
}
group() { # <title> <decision> <sources> <extra lines...>
  local t=$1 d=$2 src=$3
  shift 3
  printf '## %s\n- decision: %s\n- inputs: 2\n- sources: %s\n- summary: Restates a thing the lanes keep recording twice.\n' "$t" "$d" "$src"
  printf '%s\n' "$@"
  echo
}
route_extra() { printf '%s\n' '- repo: org/project' '- class: bug' '- priority: P1-high' '- mvp: yes' '- type: Developing'; }
pblock() { printf '## org/feedback#%s\n- url: %s/%s\n- kind: %s\n- action: %s\n- labels: %s\n\n' "$1" "$UF" "$1" "$2" "$3" "${4:-}"; }

# --- rotate -------------------------------------------------------------------------------------

world
make_btask rotate
brun rotate
check "rotate: opens next week's digest in the container of the digest and closes the processed one as completed" \
  '[ $rc -eq 0 ] && [ "$(item_field 51 .title)" = "Weekly digest 2026-W51" ] && [ "$(item_field 50 .state)" = CLOSED ] && [ "$(item_field 50 .stateReason)" = COMPLETED ]' "$(said)"
check "rotate: the next digest carries the marker of the run, and gh was asked nothing" \
  'item_body 51 | grep -qxF "<!-- spoolway-feeding-back-rotate: r1 -->" && no_gh_issue' "$(said)"
brun rotate
check "rotate: a rerun opens nothing and closes nothing more" \
  '[ $rc -eq 0 ] && [ "$(nitems)" = 2 ] && grep -q "none opened" "$work/out" && grep -q "already CLOSED" "$work/out"' "$(said)"
# The report of the same run, in the same container, is not taken for the digest the run opened.
fapp=$work/fapp
mkdir -p "$fapp/scripts/spoolway" "$work/fhome/queue"
cp "$shipped"/*.sh "$fapp/scripts/spoolway/"
git -C "$fapp" init -q
printf -- '---\nid: t1\nstage: report\npipeline: feeding-back\nrun: r1\nticket: %s\nbranch: task/t1\n---\n\n## Status Log\n- a line\n' "$U/50" > "$work/fhome/queue/t1.md"
mkdir -p "$work/fhome/scratch/t1"
printf 'Run `r1`: crossed.\n' > "$work/fhome/scratch/t1/run-report.r1.md"
(cd "$fapp" && SPOOLWAY_TASK_FILE="$work/fhome/queue/t1.md" SPOOLWAY_TASK=t1 bash scripts/spoolway/run-report.sh file) > "$work/out" 2> "$work/err" < /dev/null; rc=$?
check "run-report after rotate of the same run: the report is created, the digest that names the run is not taken for it" \
  '[ $rc -eq 0 ] && [ "$(nitems)" = 3 ] && [ "$(item_field 52 ".labels | join(\",\")")" = run-report ]' "$(said)"

world
make_btask rotate
fail_op search-items fail-unsupported
brun rotate
check "rotate: a 69 on search-items is REFUSED naming the operation and TRACKER_PROVIDER, and nothing is opened or closed" \
  '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -q "search-items" "$work/err" && grep -q TRACKER_PROVIDER "$work/err" && [ "$(nitems)" = 1 ] && [ "$(item_field 50 .state)" = OPEN ]' "$(said)"
rm -f "$state"/fail.*
fail_op create-item fail-generic
brun rotate
check "rotate: a refused create stops before the processed digest is closed" \
  '[ $rc -eq 2 ] && grep -q "did not take the next digest" "$work/err" && [ "$(item_field 50 .state)" = OPEN ]' "$(said)"
rm -f "$state"/fail.*
fail_op close-item fail-environment
brun rotate
check "rotate: a refused close of the processed digest is REFUSED with the provider's ENVIRONMENT line" \
  '[ $rc -eq 2 ] && grep -q "was not closed: ENVIRONMENT: no credential" "$work/err"' "$(said)"
rm -f "$state"/fail.*
world
make_btask rotate
set_declarations '{"state-mapping":"unverified"}'
brun rotate
check "rotate, state-mapping unverified: completed is a close it may make, and the declaration is named" \
  '[ $rc -eq 0 ] && [ "$(item_field 50 .state)" = CLOSED ] && grep -q "state-mapping" "$work/err"' "$(said)"

# --- select -------------------------------------------------------------------------------------

world
add_item 60 OPEN "run-report,P1-high" "an urgent report"
add_item 62 OPEN "run-report" "a minor report"
make_btask select
brun select
check "select: the urgent run report nobody cites and the open digest are selected, through list-items and search-items" \
  '[ $rc -eq 0 ] && [ "$(cat "$bscratch/urgent.reports")" = "$U/60" ] && [ "$(cat "$bscratch/urgent.digest")" = "$U/50" ] && no_gh_issue' "$(said)"
check "select: the digest is searched by its title with the limit the script wants" \
  'grep -q "search-items org/project weekly digest --in title --state open --limit 100" "$CALLS" && grep -q "list-items org/project --state open --label run-report --limit 1000" "$CALLS"' "$(grep ^tracker "$CALLS")"
add_item 61 OPEN "" "$(printf 'Origin, from the weekly digest:\n- %s/60' "$U")"
brun select
check "select: a report an Origin list cites is not selected, and nothing to run is exit 1" \
  '[ $rc -eq 1 ] && [ ! -s "$bscratch/urgent.reports" ]' "$(said)"
set_declarations '{"citation-discovery":"unverified"}'
brun select
check "select, citation-discovery unverified: nothing is selected on citations nobody can read, and the declaration is named" \
  '[ $rc -eq 1 ] && grep -q "citation-discovery" "$work/err" && [ ! -s "$bscratch/urgent.reports" ]' "$(said)"
rm -f "$state/declarations.json"
patch_item "$U/61" '.body = "unrelated"'
fail_op search-items fail-unsupported
brun select
check "select: a 69 on search-items is REFUSED naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -q "search-items" "$work/err" && grep -q TRACKER_PROVIDER "$work/err"' "$(said)"
rm -f "$state"/fail.*
fail_op list-items fail-generic
brun select
check "select: a refused list is REFUSED with the provider's reason" '[ $rc -eq 2 ] && grep -q "could not list the run reports" "$work/err" && grep -q "the tracker refused the call" "$work/err"' "$(said)"
rm -f "$state"/fail.*
world
add_item 60 OPEN "run-report,P1-high" "an urgent report"
brun select
check "select: no open digest is REFUSED, and no digest is invented" '[ $rc -eq 0 ]' "$(said)"
world
add_item 60 OPEN "run-report,P1-high" "an urgent report"
patch_item "$U/50" '.state = "CLOSED"'
brun select
check "select: a closed digest is no digest to comment on" '[ $rc -eq 2 ] && grep -q "no weekly digest is open" "$work/err"' "$(said)"

# --- apply --------------------------------------------------------------------------------------

world
add_item 60 OPEN "run-report,P1-high" "an urgent report"
add_item 70 OPEN "" "an open issue"
make_btask route
{ group "Name the lane in run reports" route "$U/50#comment-1, $U/60" "$(route_extra)"; } > "$bscratch/route.md"
brun apply
check "apply route: opens one item in the container the block names, with the labels, and cites its sources" \
  '[ $rc -eq 0 ] && [ "$(nitems)" = 4 ] && [ "$(item_field 71 ".labels | sort | join(\",\")")" = "P1-high,bug,mvp,needs-triage" ] && item_body 71 | grep -qF -- "- $U/50#comment-1" && item_body 71 | grep -qF "Origin, from the weekly digest $U/50"' "$(said) $(cat "$state/items.json")"
check "apply route: the body carries the marker of the group of this run, and gh was asked nothing" \
  'item_body 71 | grep -q "^<!-- spoolway-feeding-back-route: r1 [0-9a-f]\{16\} -->$" && no_gh_issue' "$(item_body 71)"
n0=$(nitems)
brun apply
check "apply: a second call applies nothing more" '[ $rc -eq 0 ] && [ "$(nitems)" = "$n0" ] && grep -q "already applied" "$work/out"' "$(said)"
rm -f "$bscratch/route.applied.tsv"
brun apply
check "apply route: with the record lost, the marker finds the item of the earlier try and a second one is not opened" \
  '[ $rc -eq 0 ] && [ "$(nitems)" = "$n0" ] && grep -q "was opened by an earlier try: $U/71" "$work/out" && grep -q "$U/71" "$bscratch/route.applied.tsv"' "$(said)"
rm -f "$bscratch/route.applied.tsv"
set_declarations '{"create-idempotence":"none"}'
brun apply
check "apply route, create-idempotence none: the declaration is named" 'grep -q "create-idempotence" "$work/err"' "$(said)"
rm -f "$state/declarations.json"
n0=$(nitems)

make_btask route
{ group "Merge it" merge "$U/50#comment-2" "- existing: org/project#70"; } > "$bscratch/route.md"
brun apply
check "apply merge: comments on the open issue the block names, in its own container, and records the comment's URL" \
  '[ $rc -eq 0 ] && item_field 70 ".comments[0].body" | grep -q "^A finding restates this issue" && grep -q "$U/70#comment" "$bscratch/route.applied.tsv"' "$(said)"
patch_item "$U/70" '.state = "CLOSED"'
rm -f "$bscratch/route.applied.tsv"
brun apply
check "apply merge: a closed issue is not merged into: exit 64 naming its state" '[ $rc -eq 64 ] && grep -q "is CLOSED, not open" "$work/err"' "$(said)"
patch_item "$U/70" '.state = "OPEN"'
for bad in "org/project#50" "$U/70" "nonsense"; do
  { group "Merge it" merge "$U/50#comment-2" "- existing: $bad"; } > "$bscratch/route.md"
  brun apply
  check "apply merge: existing \`$bad\` is refused (the digest itself, a URL, no reference) before anything is written" \
    '[ $rc -eq 64 ] && [ "$(item_field 70 ".comments | length")" = 1 ]' "$(said)"
done
fail_op read-state fail-unsupported
{ group "Merge it" merge "$U/50#comment-2" "- existing: org/project#70"; } > "$bscratch/route.md"
brun apply
check "apply merge: a 69 on read-state is REFUSED naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -q "read-state" "$work/err" && grep -q TRACKER_PROVIDER "$work/err"' "$(said)"
rm -f "$state"/fail.*

for src in "https://github.com/o/r/issues/4" "$U/50#" "org/project#50" "$U/50?x=1"; do
  { group "Route it" route "$src" "$(route_extra)"; } > "$bscratch/route.md"
  rm -f "$bscratch/route.applied.tsv"
  brun apply
  check "apply: the source \`$src\` is no issue or comment URL of the tracker: exit 64, nothing opened" '[ $rc -eq 64 ] && grep -q "a source is not an issue or comment URL" "$work/err" && [ "$(nitems)" = "$n0" ]' "$(said)"
done
{ group "Route it" route "$U/50#comment-1" "- repo: nonsense" "- class: bug" "- priority: P1-high" "- mvp: no" "- type: Developing"; } > "$bscratch/route.md"
brun apply
check "apply route: a repo that is no container of the tracker is exit 64" '[ $rc -eq 64 ] && grep -q "repo is not owner/repo" "$work/err"' "$(said)"
{ group "Route it" route "$U/50#comment-1" "$(route_extra)" | sed 's|^- summary: .*|- summary: This closes https://tracker.test/org/project/_workitems/edit/70 for good.|'; } > "$bscratch/route.md"
brun apply
check "apply: a closing keyword before an item of the tracker is refused, as one before a GitHub issue is" '[ $rc -eq 64 ] && grep -q "closing reference" "$work/err"' "$(said)"
for kind in fail-unsupported fail-generic fail-environment; do
  { group "Route it again" route "$U/50#comment-1" "$(route_extra)"; } > "$bscratch/route.md"
  rm -f "$bscratch/route.applied.tsv" "$state"/fail.*
  fail_op create-item "$kind"
  brun apply
  case $kind in fail-unsupported) want=create-item ;; fail-generic) want="the tracker refused the call" ;; *) want="ENVIRONMENT: no credential for the tracker is set" ;; esac
  check "apply route: $kind on create-item is REFUSED, naming what the provider said" \
    '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -qF "$want" "$work/err" && [ "$(nitems)" = "$n0" ]' "$(said)"
done
rm -f "$state"/fail.*

# drop: a run report the group drops is closed as not planned, and only where the tracker records that faithfully
{ group "Drop it" drop "$U/60, $U/50#comment-1" "- reason: stale"; } > "$bscratch/route.md"
rm -f "$bscratch/route.applied.tsv"
set_declarations '{"state-mapping":"unverified"}'
brun apply
check "apply drop, state-mapping unverified: not planned is refused with nothing closed, as a note naming the declaration" \
  '[ $rc -eq 0 ] && [ "$(item_field 60 .state)" = OPEN ] && grep -q "state-mapping" "$work/err" && grep -q "was not closed as dropped" "$work/err"' "$(said)"
rm -f "$state/declarations.json" "$bscratch/route.applied.tsv" "$bscratch/closed.tsv"
brun apply
check "apply drop: the open run report is closed as not planned with the reason and the batch's digest, its comment URL (not an item) skipped" \
  '[ $rc -eq 0 ] && [ "$(item_field 60 .state)" = CLOSED ] && [ "$(item_field 60 .stateReason)" = NOT_PLANNED ] && item_field 60 ".comments[-1].body" | grep -q "Reason: stale" && item_field 60 ".comments[-1].body" | grep -qF "Batch digest: $U/50" && [ "$(item_field 50 ".state")" = OPEN ]' "$(said)"
check "apply drop: the close left the run-report label on" 'item_field 60 ".labels | index(\"run-report\") != null" | grep -q true && ! item_field 60 ".labels | index(\"P1-high\") == null" | grep -q x' "$(item_field 60 .labels)"

# the participants' text never leaves through apply
world
add_item 60 OPEN "run-report" "report"
add_f 101 OPEN "" "invented words of tester number 101"
make_btask route
pblock 101 public acknowledge > "$bscratch/participants.md"
{ group "Route it" route "$U/50#comment-1" "$(route_extra)" | sed 's|^- summary: .*|- summary: The tester wrote invented words of tester number 101 and so on.|'; } > "$bscratch/route.md"
brun apply
check "apply: a line of a participant issue's body, read through the provider, in what would be written is exit 64 and nothing is opened" \
  '[ $rc -eq 64 ] && grep -q "text of the participant issue $UF/101" "$work/err" && [ "$(nitems)" = 3 ] && grep -q "^tracker read-body org/feedback#101 " "$CALLS"' "$(said)"
fail_op read-body fail-generic
brun apply
check "apply: a participant body the tracker will not give is a refusal, nothing opened" \
  '[ $rc -eq 2 ] && grep -q "could not read $UF/101 to check that none of its text is carried over" "$work/err" && [ "$(nitems)" = 3 ]' "$(said)"
rm -f "$state"/fail.*
fail_op read-body fail-unsupported
brun apply
check "apply: a 69 on read-body is a refusal too, and not a skipped check" '[ $rc -eq 2 ] && grep -q "read-body" "$work/err" && [ "$(nitems)" = 3 ]' "$(said)"
rm -f "$state"/fail.*

# --- reply --------------------------------------------------------------------------------------

world
add_f 101 OPEN "" "invented words of tester number 101"
add_f 102 OPEN "" "other invented words of tester 102" "A person from the team answered."
add_f 103 OPEN "relayed" "relayed invented words of tester 103"
add_item 61 OPEN "" "a mirror with no list"
make_btask reply
{ pblock 101 public acknowledge; pblock 102 public acknowledge; pblock 103 relayed escalate needs-info; } > "$bscratch/participants.md"
brun reply
check "reply: an unattended public issue gets the one fixed acknowledgement, with the disclaimer and the run's marker" \
  '[ $rc -eq 0 ] && [ "$(f_field 101 ".comments | length")" = 1 ] && f_field 101 ".comments[0].body" | grep -qF "This was generated by AI during triage." && f_field 101 ".comments[0].body" | grep -qF "<!-- spoolway-feeding-back-reply: r1 -->"' "$(said)"
check "reply: a thread the team commented on is attended, and nothing is posted on it" \
  '[ "$(f_field 102 ".comments | length")" = 1 ] && grep -q "^[0-9a-f]*	attended	$UF/102$" "$bscratch/participants.applied.tsv"' "$(cat "$bscratch/participants.applied.tsv")"
check "reply: a relayed issue gets its labels and no comment" \
  '[ "$(f_field 103 ".comments | length")" = 0 ] && [ "$(f_field 103 ".labels | sort | join(\",\")")" = "needs-info,ready-for-human,relayed" ]' "$(f_field 103 .labels)"
check "reply: gh was asked nothing, and the identity was the provider's" 'no_gh_issue && grep -q "^tracker whoami" "$CALLS"' "$(cat "$GH_ILLEGAL")"
brun reply
check "reply: a second call answers nothing again" '[ $rc -eq 0 ] && [ "$(f_field 101 ".comments | length")" = 1 ] && grep -q "already answered" "$work/out"' "$(said)"

# the posting identity of a provider is not a GitHub login: an address is one, and its own comment makes a thread attended
world
add_f 101 OPEN "" "invented words of tester number 101" "ack"
patch_item "$UF/101" '.comments[0].author.login = "ci.bot@example.com" | .comments[0].authorAssociation = null'
printf 'ci.bot@example.com' > "$state/login"
make_btask reply
pblock 101 public acknowledge > "$bscratch/participants.md"
brun reply
check "reply: the provider's identity (an address) is taken, and a comment of its own makes the thread attended" \
  '[ $rc -eq 0 ] && [ "$(f_field 101 ".comments | length")" = 1 ] && grep -q "attended" "$bscratch/participants.applied.tsv"' "$(said)"
rm -f "$state/login"
fail_op whoami fail-generic
rm -f "$bscratch/participants.applied.tsv"
brun reply
check "reply: an identity the provider cannot tell is REFUSED, and nothing is posted" '[ $rc -eq 2 ] && grep -q "could not tell which account posts the acknowledgements" "$work/err" && [ "$(f_field 101 ".comments | length")" = 1 ]' "$(said)"
rm -f "$state"/fail.*

world
add_f 101 OPEN "" "invented words of tester number 101"
make_btask reply
pblock 101 public acknowledge > "$bscratch/participants.md"
set_declarations '{"author-association":"unverified"}'
brun reply
check "reply, author-association unverified: the thread is read as the team's only where the provider says so, and the declaration is named" \
  '[ $rc -eq 0 ] && grep -q "author-association" "$work/err"' "$(said)"
rm -f "$state/declarations.json"
for op in read-labels comment edit-labels list-comments; do
  world
  add_f 101 OPEN "" "invented words of tester number 101"
  make_btask reply
  pblock 101 public acknowledge > "$bscratch/participants.md"
  [ "$op" != edit-labels ] || pblock 101 public escalate > "$bscratch/participants.md"
  rm -f "$bscratch/participants.applied.tsv"
  fail_op "$op" fail-unsupported
  brun reply
  check "reply: a 69 on $op is REFUSED naming the operation and TRACKER_PROVIDER" \
    '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -q "$op" "$work/err" && grep -q TRACKER_PROVIDER "$work/err"' "$(said)"
done
world
add_f 101 OPEN "" "x"
make_btask reply
pblock 101 public acknowledge | sed "s|^- url: .*|- url: https://github.com/o/r/issues/3|" > "$bscratch/participants.md"
brun reply
check "reply: a participant URL of another tracker is exit 64, not an issue the provider serves" '[ $rc -eq 64 ] && grep -q "has no issue URL" "$work/err"' "$(said)"
world
add_f 101 OPEN "relayed" "x"
make_btask reply
pblock 101 public acknowledge > "$bscratch/participants.md"
brun reply
check "reply: a public block on an issue that carries relayed is refused" '[ $rc -eq 64 ] && grep -q "carries the relayed label" "$work/err"' "$(said)"

# Origin lists on mirrors
world
add_f 101 OPEN "" "invented words of tester number 101"
add_item 61 OPEN "" "a mirror with no list"
patch_item "$U/61" '.authorAssociation = "MEMBER"'
make_btask reply
pblock 101 public carry > "$bscratch/participants.md"
printf -- '- %s/101 org/project#61\n' "$UF" > "$bscratch/origins.md"
brun reply
check "reply: the public issue is written in an Origin list on the mirror, as a comment the digest names" \
  '[ $rc -eq 0 ] && item_field 61 ".comments[0].body" | grep -qF "Origin, from the weekly digest $U/50:" && item_field 61 ".comments[0].body" | grep -qF -- "- $UF/101" && grep -q "tied org/project#61" "$work/out"' "$(said)"
brun reply
check "reply: when the team already cites it the Origin list is not written again" '[ $rc -eq 0 ] && [ "$(item_field 61 ".comments | length")" = 1 ]' "$(said)"
patch_item "$U/61" '.comments = []'
set_declarations '{"author-association":"unverified"}'
brun reply
check "reply, author-association unverified: no mirror is tied, and the counts comment will say why" \
  '[ $rc -eq 0 ] && [ "$(item_field 61 ".comments | length")" = 0 ] && grep -q "author-association" "$bscratch/closing.notes"' "$(said)"
rm -f "$state/declarations.json"
for line in "- $UF/101 other/project#5" "- $UF/101 org/feedback#9" "- $UF/101 $U/61" "- $UF/101 org/project#50" "- $UF/999 org/project#61"; do
  printf -- '%s\n' "$line" > "$bscratch/origins.md"
  brun reply
  check "reply: the origins line \`$line\` is refused (another owner, the container of the public issue, a URL, the digest, an unlisted issue)" \
    '[ $rc -eq 64 ] && [ "$(item_field 61 ".comments | length")" = 0 ]' "$(said)"
done
printf -- '- %s/101 org/project#61\n' "$UF" > "$bscratch/origins.md"
fail_op read-thread fail-unsupported
brun reply
check "reply: a 69 on read-thread of the mirror is REFUSED naming the operation" '[ $rc -eq 2 ] && grep -q "could not read org/project#61" "$work/err" && grep -q "read-thread" "$work/err"' "$(said)"
rm -f "$state"/fail.*

# --- counts -------------------------------------------------------------------------------------

# counts_world: the digest, an open run report cited by a closed mirror, and an open public issue with a team mirror that is closed.
counts_world() {
  world
  add_item 60 OPEN "run-report,spoolway:review" "a report"
  add_item 61 CLOSED "" "$(printf 'Origin, from the weekly digest:\n- %s/60' "$U")"
  add_f 101 OPEN "needs-triage" "invented words of tester number 101"
  add_item 62 CLOSED "" "$(printf 'Origin, from the weekly digest:\n- %s/101' "$UF")"
  patch_item "$U/62" '.authorAssociation = "MEMBER"'
  make_btask counts
  pblock 101 public carry > "$bscratch/participants.md"
}
counts_world
brun counts
check "counts: the run report whose citers are all closed is closed as completed, and loses its queue-state label" \
  '[ $rc -eq 0 ] && [ "$(item_field 60 .state)" = CLOSED ] && [ "$(item_field 60 .stateReason)" = COMPLETED ] && [ "$(item_field 60 ".labels | join(\",\")")" = run-report ]' "$(said)"
check "counts: the participant issue whose every mirror is done gets the one closing reply and is closed as completed" \
  '[ "$(f_field 101 .state)" = CLOSED ] && [ "$(f_field 101 .stateReason)" = COMPLETED ] && f_field 101 ".comments[0].body" | grep -qF "$CLOSING_MARK" && f_field 101 ".comments[0].body" | grep -qF "This was generated by AI during triage."' "$(said) $(f_field 101 .comments)"
check "counts: the digest gets one comment with the counts and its marker, and gh was asked nothing" \
  '[ "$(item_field 50 ".comments | length")" = 1 ] && digest_text | grep -qF "<!-- spoolway-feeding-back: r1 -->" && digest_text | grep -qF "Closed as completed, all its targets done: $U/60" && no_gh_issue' "$(digest_text)"
brun counts
check "counts: a second call for the same run posts nothing more" '[ "$(item_field 50 ".comments | length")" = 1 ] && grep -q "already posted" "$work/out"' "$(said)"

counts_world
set_declarations '{"state-mapping":"unverified"}'
brun counts
check "counts, state-mapping unverified: no participant issue is closed, a person is asked, and the declaration is named" \
  '[ "$(f_field 101 .state)" = OPEN ] && grep -q "state-mapping" "$work/err" && digest_text | grep -q "Needs a person: org/feedback#101.*state-mapping"' "$(said) $(digest_text)"
counts_world
set_declarations '{"citation-discovery":"unverified"}'
brun counts
check "counts, citation-discovery unverified: neither the run report nor the participant issue is closed, and each note names it" \
  '[ "$(item_field 60 .state)" = OPEN ] && [ "$(f_field 101 .state)" = OPEN ] && [ "$(digest_text | grep -c "citation-discovery")" -ge 2 ]' "$(said) $(digest_text)"
counts_world
set_declarations '{"author-association":"unverified"}'
brun counts
check "counts, author-association unverified: the team's lists are not read, so no participant issue is closed, and the comment names the declaration" \
  '[ "$(f_field 101 .state)" = OPEN ] && digest_text | grep -q "Note: author-association"' "$(said) $(digest_text)"
counts_world
patch_item "$UF/101" '.state = "OPEN" | .stateReason = "REOPENED"'
brun counts
check "counts: a reopened participant issue is a person's, not closed again" '[ "$(f_field 101 .state)" = OPEN ] && digest_text | grep -q "was reopened"' "$(digest_text)"
counts_world
patch_item "$UF/101" '.labels += ["relayed"]'
brun counts
check "counts: a relayed issue gets nothing posted and is not closed" '[ "$(f_field 101 .state)" = OPEN ] && [ "$(f_field 101 ".comments | length")" = 0 ]' "$(said)"
counts_world
patch_item "$U/62" '.state = "CLOSED" | .stateReason = "NOT_PLANNED"'
brun counts
check "counts: a mirror closed as not planned puts the public issue on ready-for-human and leaves it open" \
  '[ "$(f_field 101 .state)" = OPEN ] && f_field 101 ".labels | index(\"ready-for-human\") != null" | grep -q true' "$(said)"

# marker-survival unverified: the record of a try, not the marker, says whether the reply was posted
counts_world
patch_item "$U/60" '.state = "OPEN"'
set_declarations '{"marker-survival":"unverified"}'
fail_op close-item fail-generic
brun counts
check "counts, marker-survival unverified, a refused close: the issue stays open, a note says so, the declaration is named" \
  '[ "$(f_field 101 .state)" = OPEN ] && grep -q "marker-survival" "$work/err" && digest_text | grep -q "was not closed"' "$(said)"
rm -f "$state"/fail.* "$bscratch"/feeding-back.r1.url
brun counts
check "counts, marker-survival unverified: the retry closes without a second reply, since its own record says one may have been posted" \
  '[ "$(f_field 101 .state)" = CLOSED ] && [ "$(f_field 101 ".comments | length")" = 0 ]' "$(said)"
rm -f "$state/declarations.json"
counts_world
fail_op close-item fail-unsupported
brun counts
check "counts: a 69 on close-item is a note naming the operation, and the issue stays open and listed" \
  '[ $rc -eq 0 ] && [ "$(f_field 101 .state)" = OPEN ] && digest_text | grep -q "close-item" && digest_text | grep -qF "org/feedback#101: age"' "$(said) $(digest_text)"
rm -f "$state"/fail.*
counts_world
fail_op list-items fail-generic
brun counts
check "counts: a participant repository the tracker will not list is a note, not a stop" \
  '[ $rc -eq 0 ] && digest_text | grep -q "could not be listed"' "$(said)"
rm -f "$state"/fail.*
counts_world
fail_op list-comments.101 fail-generic
brun counts
check "counts: unreadable comments on the participant issue are a note, and nothing is closed on it" \
  '[ $rc -eq 0 ] && [ "$(f_field 101 .state)" = OPEN ] && digest_text | grep -q "its comments could not be read"' "$(said)"
rm -f "$state"/fail.*
counts_world
fail_op comment fail-unsupported
brun counts
check "counts: a 69 on comment is REFUSED naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -q "comment" "$work/err" && grep -q TRACKER_PROVIDER "$work/err" && [ ! -s "$bscratch/feeding-back.r1.url" ]' "$(said)"
rm -f "$state"/fail.*
counts_world
set_declarations '{"marker-survival":"unverified"}'
brun counts
check "counts, marker-survival unverified: the counts comment is posted once, the record of it keeps a rerun from posting another" \
  '[ "$(item_field 50 ".comments | length")" = 1 ]' "$(said)"
brun counts
check "counts, marker-survival unverified: a rerun reads that record" '[ "$(item_field 50 ".comments | length")" = 1 ] && grep -q "already posted" "$work/out"' "$(said)"
rm -f "$state/declarations.json"

# --- notify -------------------------------------------------------------------------------------

world
add_item 60 OPEN "run-report,P1-high" "an urgent report"
make_btask notify
printf '%s\n' "$U/60" > "$bscratch/urgent.reports"
printf '%s\n' "$U/50" > "$bscratch/urgent.digest"
brun notify
check "notify: one comment on the open digest names what the batch did, with the marker of the run, and the report that was not routed" \
  '[ $rc -eq 0 ] && [ "$(item_field 50 ".comments | length")" = 1 ] && digest_text | grep -qF "<!-- spoolway-feeding-back-urgent: r1 -->" && digest_text | grep -qF "Not routed: $U/60" && no_gh_issue' "$(said) $(digest_text)"
brun notify
check "notify: a second call posts nothing more" '[ "$(item_field 50 ".comments | length")" = 1 ]' "$(said)"
rm -f "$bscratch/feeding-back-urgent.r1.url"
brun notify
check "notify: with the record lost, the marker finds the comment and none is posted again" '[ "$(item_field 50 ".comments | length")" = 1 ] && grep -q "already posted" "$work/out"' "$(said)"
rm -f "$bscratch/feeding-back-urgent.r1.url"
set_declarations '{"marker-survival":"unverified"}'
brun notify
check "notify, marker-survival unverified: the declaration is named" 'grep -q "marker-survival" "$work/err"' "$(said)"
rm -f "$state/declarations.json" "$bscratch/feeding-back-urgent.r1.url"
fail_op list-comments fail-unsupported
brun notify
check "notify: a 69 on list-comments is REFUSED naming the operation, and nothing is posted" \
  '[ $rc -eq 2 ] && grep -q "list-comments" "$work/err" && [ "$(item_field 50 ".comments | length")" = 1 ]' "$(said)"
rm -f "$state"/fail.*

# --- The unconfigured default: no key, no provider, no call --------------------------------------

no_provider
make_btask rotate "$U/50"
: > "$CALLS"
brun rotate
check "without the key a URL of another tracker is no digest: exit 64, no provider call" '[ $rc -eq 64 ] && grep -q "is not the URL of the digest issue" "$work/err" && ! grep -q "^tracker" "$CALLS"' "$(said)"
use_provider

# --- Labels come back in the case the tracker kept ----------------------------------------------

# select: an urgent label is urgent in any case.
world
add_item 60 OPEN "run-report,p1-high" "an urgent report"
make_btask select
brun select
check "select: a run report labelled p1-high is as urgent as one labelled P1-high" \
  '[ $rc -eq 0 ] && [ "$(cat "$bscratch/urgent.reports")" = "$U/60" ]' "$(said)"

# drop: a run report is one whatever the case of its label, and the queue-state label goes in the spelling it has.
world
add_item 60 OPEN "Run-Report,Spoolway:Review,P1-high" "a report"
make_btask route
{ group "Drop it" drop "$U/60, $U/50#comment-1" "- reason: stale"; } > "$bscratch/route.md"
brun apply
check "apply drop: a report labelled Run-Report is closed as not planned, and keeps that label" \
  '[ $rc -eq 0 ] && [ "$(item_field 60 .state)" = CLOSED ] && [ "$(item_field 60 .stateReason)" = NOT_PLANNED ] && [ "$(item_field 60 ".labels | sort | join(\",\")")" = "P1-high,Run-Report" ]' "$(said) $(item_field 60 .labels)"

# reply: relayed and run-report are labels in any case.
world
add_f 101 OPEN "Relayed" "x"
make_btask reply
pblock 101 public acknowledge > "$bscratch/participants.md"
brun reply
check "reply: a public block on an issue labelled Relayed is refused" '[ $rc -eq 64 ] && grep -q "carries the relayed label" "$work/err"' "$(said)"
world
add_f 101 OPEN "Run-Report" "x"
make_btask reply
pblock 101 public acknowledge > "$bscratch/participants.md"
brun reply
check "reply: an issue labelled Run-Report is a run report, not a participant issue, and gets no comment" \
  '[ $rc -eq 0 ] && grep -q "is a run report, not a participant issue" "$work/out" && [ "$(f_field 101 ".comments | length")" = 0 ]' "$(said)"

# counts
counts_world
patch_item "$UF/101" '.labels += ["Relayed"]'
brun counts
check "counts: an issue labelled Relayed gets nothing posted and is not closed" '[ "$(f_field 101 .state)" = OPEN ] && [ "$(f_field 101 ".comments | length")" = 0 ]' "$(said)"
counts_world
patch_item "$U/62" '.state = "CLOSED" | .stateReason = "NOT_PLANNED"'
patch_item "$UF/101" '.labels += ["Ready-For-Human"]'
: > "$CALLS"
brun counts
check "counts: an issue that carries Ready-For-Human is not given ready-for-human again" \
  '[ "$(f_field 101 .state)" = OPEN ] && ! grep -q "^tracker edit-labels $UF/101 --add" "$CALLS"' "$(said) $(grep edit-labels "$CALLS")"
counts_world
add_f 105 OPEN "Run-Report" "a report of the feedback container"
brun counts
check "counts: an open issue labelled Run-Report is no participant issue" '! digest_text | grep -q "feedback#105"' "$(digest_text)"

# --- The end ------------------------------------------------------------------------------------

check "gh was never asked an issue route nor api user" 'no_gh_issue' "$(cat "$GH_ILLEGAL")"
check "no call reached a route or an operation without a fixture" '[ ! -s "$FAKE_GH_MISSES" ] && [ ! -s "$FAKE_TRACKER_MISSES" ]' "$(cat "$FAKE_GH_MISSES" "$FAKE_TRACKER_MISSES")"

[ "$failures" -eq 0 ] && { echo "all feeding-back provider checks passed"; exit 0; }
echo "$failures feeding-back provider check(s) failed"; exit 1
