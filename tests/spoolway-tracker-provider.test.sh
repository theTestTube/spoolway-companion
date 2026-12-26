#!/usr/bin/env bash
# Offline test for the shell seam of the tracker slot (docs/tracker-slot.md): the shipped scripts
# that read and change issues, run with TRACKER_PROVIDER naming the fake provider
# (tests/fake-tracker.sh, which answers in the shape of tests/fixtures/tracker/) for an item that is
# not GitHub's. Every script is run with a `gh` on PATH that fails the suite when it is asked an
# issue route, and with none of the keys of the seam set for the one that proves the default.
# Nothing reaches a tracker or the network.
#
# For each script it proves: the happy path with a non-GitHub ticket URL, that `gh` is never called
# for issue work, a 69 (a failure naming the operation and TRACKER_PROVIDER), a generic failure, an
# `ENVIRONMENT:` failure and a provider that cannot run, and the declarations that change what a
# script does (body fidelity, marker survival, citation discovery, child counts).
#
# Usage: tests/spoolway-tracker-provider.test.sh (needs bash, git, jq, awk and cmp)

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
set_declarations() { printf '%s\n' "$1" > "$state/declarations.json"; }
fail_op() { printf '%s' "$2" > "$state/fail.$1"; }
item_body() { jq -j --arg u "$U/$1" '.[] | select(.url == $u) | .body' "$state/items.json"; }
item_field() { jq -r --arg u "$U/$1" ".[] | select(.url == \$u) | $2" "$state/items.json"; }
no_gh_issue() { [ ! -s "$GH_ILLEGAL" ]; }
said() { printf 'rc=%s out=%s err=%s' "$rc" "$(cat "$work/out" 2> /dev/null)" "$(cat "$work/err" 2> /dev/null)"; }
# run <command...>: stdout to $work/out, stderr to $work/err, status in rc, from a directory that is no checkout.
run() { (cd "$work" && "$@") > "$work/out" 2> "$work/err" < /dev/null; rc=$?; }

# --- lib.sh: issue_url, issue_repo and run_report_repo, with nothing else sourced ---------------

mkdir -p "$work/libonly"
cp "$shipped/lib.sh" "$shipped/applies.sh" "$work/libonly/"
libcall() { (cd "$work" && bash -c ". '$work/libonly/lib.sh'; $*") > "$work/out" 2> "$work/err" < /dev/null; rc=$?; }

reset_state
no_provider
libcall 'issue_url https://github.com/o/r/issues/7'
check "unconfigured: issue_url takes a GitHub issue URL, as it always did" '[ $rc -eq 0 ]' "$(said)"
libcall "issue_url $U/7"
check "unconfigured: issue_url refuses a URL of another tracker" '[ $rc -ne 0 ]' "$(said)"
libcall 'issue_repo https://github.com/o/r/issues/7'
check "unconfigured: issue_repo prints owner/repo" '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = o/r ]' "$(said)"

use_provider
libcall "issue_url $U/7"
check "provider: issue_url takes the URL the provider's parse-ref names, with lib.sh alone sourced" '[ $rc -eq 0 ]' "$(said)"
libcall 'issue_url https://github.com/o/r/issues/7'
check "provider: a GitHub issue URL is not a ticket of the tracker the provider serves" '[ $rc -ne 0 ]' "$(said)"
libcall 'issue_url org/project#7'
check "provider: the short form is a reference, not a full URL" '[ $rc -ne 0 ]' "$(said)"
libcall "issue_url '$U/7 and more'"
check "provider: text that is no reference is refused" '[ $rc -ne 0 ]' "$(said)"
libcall "issue_repo $U/7"
check "provider: issue_repo prints the container the provider names" '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = org/project ]' "$(said)"
fail_op parse-ref fail-unsupported
libcall "issue_url $U/7"
check "provider: a 69 on parse-ref fails issue_url, naming the operation and TRACKER_PROVIDER" \
  '[ $rc -ne 0 ] && grep -q "parse-ref" "$work/err" && grep -q "TRACKER_PROVIDER" "$work/err"' "$(said)"
rm "$state/fail.parse-ref"
export TRACKER_PROVIDER="$work/bin/no-such-provider"
libcall "issue_url $U/7"
check "provider: a command that cannot run is an ENVIRONMENT failure of issue_url" \
  '[ $rc -ne 0 ] && grep -q "^ENVIRONMENT: TRACKER_PROVIDER names a command that cannot run" "$work/err"' "$(said)"
use_provider

libcall 'run_report_repo'
check "provider: run_report_repo asks the provider's resolve-container, and never gh" \
  '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = org/project ] && no_gh_issue' "$(said)"
RUN_REPORT_REPO=named/elsewhere libcall 'run_report_repo'
check "provider: RUN_REPORT_REPO still wins" '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = named/elsewhere ]' "$(said)"
fail_op resolve-container fail-generic
libcall 'run_report_repo'
check "provider: a refused resolution says which key would have named it, and fails" \
  '[ $rc -ne 0 ] && grep -q "cannot tell which repository the run reports to: set RUN_REPORT_REPO" "$work/err"' "$(said)"
rm "$state/fail.resolve-container"

# --- The seam itself ----------------------------------------------------------------------------

modcall() { (cd "$work" && bash -c ". '$shipped/lib.sh'; . '$shipped/tracker.sh'; $*") > "$work/out" 2> "$work/err" < /dev/null; rc=$?; }

reset_state
add_item 7 OPEN run-report 'body'
modcall "tracker_read_state $U/7 && echo \"\$tracker_item_state|\$tracker_item_reason\""
check "read-state: OPEN and no reason" '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = "OPEN|" ]' "$(said)"
add_item 8 CLOSED '' 'body'
modcall "tracker_read_state $U/8 && echo \"\$tracker_item_state|\$tracker_item_reason\""
check "read-state: CLOSED and COMPLETED" '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = "CLOSED|COMPLETED" ]' "$(said)"
jq '(.[] | select(.number == 7) | .state) = "Resolved"' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"
modcall "tracker_read_state $U/7"
check "read-state: a state that is neither OPEN nor CLOSED is a failure, never a guess" \
  '[ $rc -ne 0 ] && ! grep -q . "$work/out"' "$(said)"
modcall "tracker_read_state $U/7; echo \"\$tracker_error\""
check "read-state: the failure names the state it was given" 'grep -q "Resolved" "$work/out"' "$(said)"
jq '(.[] | select(.number == 7) | .state) = "OPEN"' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"

fail_op read-state fail-unsupported
modcall "tracker_read_state $U/7; echo \"rc=\$?\"; echo \"\$tracker_error\""
check "a 69 is a failure naming the operation and TRACKER_PROVIDER" \
  'grep -q "does not support the operation .read-state." "$work/out" && grep -q "TRACKER_PROVIDER" "$work/out"' "$(said)"
fail_op read-state fail-generic
modcall "tracker_read_state $U/7; echo \"\$tracker_error\""
check "a generic failure carries the provider's first line of stderr" 'grep -q "the tracker refused the call" "$work/out"' "$(said)"
fail_op read-state fail-environment
modcall "tracker_read_state $U/7; echo \"\$tracker_error\""
check "an ENVIRONMENT failure keeps its line" 'grep -q "^ENVIRONMENT: no credential for the tracker is set" "$work/out"' "$(said)"
rm "$state/fail.read-state"

# create-item: the answer's `created` is a boolean and is read as one. A second create under one marker
# is answered `created: false`, which a `// true` would read as true.
reset_state
printf 'a body that holds <!-- m1 -->\n' > "$work/b.md"
modcall "tracker_create_item org/project t '$work/b.md' m1 x && echo \"\$tracker_created\" && tracker_create_item org/project t '$work/b.md' m1 x && echo \"\$tracker_created \$tracker_url\""
check "create-item: the first create reports created true, a second one under the same marker reports false and the earlier URL" \
  '[ $rc -eq 0 ] && [ "$(sed -n 1p "$work/out")" = true ] && [ "$(sed -n 2p "$work/out")" = "false $U/101" ] && [ "$(jq length "$state/items.json")" = 1 ]' "$(said)"
printf 'a body with no marker\n' > "$work/b.md"
modcall "tracker_create_item org/project t '$work/b.md' m2 x"
check "create-item: a body that does not hold the marker is given a hidden line of it, for a provider that looks for it" \
  '[ $rc -eq 0 ] && item_body 102 | grep -qxF "<!-- m2 -->" && item_body 102 | grep -q "^a body with no marker"' "$(said)"
cat > "$work/bin/raw-provider" <<'FAKE'
#!/bin/sh
case "$1" in capabilities) echo '{}' ;; *) printf '%s\n' "$RAW_ANSWER" ;; esac
FAKE
chmod +x "$work/bin/raw-provider"
export TRACKER_PROVIDER="$work/bin/raw-provider"
for answer in '{"url":"https://x/1","number":1}' '{"url":"https://x/1","number":1,"created":"false"}' '{"url":"https://x/1","number":1,"created":null}'; do
  RAW_ANSWER=$answer modcall "tracker_create_item org/project t '$work/b.md' '' x; echo \"rc=\$? url=\$tracker_url\""
  check "create-item: an answer whose created is not a boolean ($answer) is a failure with no URL, never a guess" \
    'grep -q "^rc=1 url=$" "$work/out"' "$(said)"
done
RAW_ANSWER='{"url":"https://x/1","number":1,"title":"t","body":"b","labels":[]}' modcall "tracker_read_thread https://x/1 state; echo \"rc=\$?\""
check "read-thread: an answer with no state is a failure, not an open item" 'grep -q "^rc=1$" "$work/out"' "$(said)"
use_provider

# A provider that reads its stdin cannot eat the input of a caller's loop.
cat > "$work/bin/greedy-provider" <<'FAKE'
#!/bin/sh
cat > /dev/null
case "$1" in parse-ref) printf '{"valid":true,"url":"%s","container":"org/project","owner":"org","number":1}\n' "$2" ;; esac
FAKE
chmod +x "$work/bin/greedy-provider"
export TRACKER_PROVIDER="$work/bin/greedy-provider"
printf '%s\n' "$U/1" "$U/2" "$U/3" > "$work/urls"
modcall "while IFS= read -r u; do tracker_parse_ref \"\$u\" && echo \"\$tracker_ref_number\"; done < '$work/urls'"
check "the provider's stdin is /dev/null: a loop of provider calls reads every line" '[ "$(wc -l < "$work/out")" -eq 3 ]' "$(said)"
use_provider

# The operation arguments arrive as separate words, intact, from the root of the checkout.
cat > "$work/bin/echo-provider" <<'FAKE'
#!/bin/sh
{ pwd; printf '<%s>\n' "$@"; } > "$ARGS_OUT"
echo '{"valid":false}'
FAKE
chmod +x "$work/bin/echo-provider"
mkdir -p "$work/co/.spoolway" "$work/co/sub"
git -C "$work/co" init -q
export ARGS_OUT="$work/args"
export TRACKER_PROVIDER="$work/bin/echo-provider --profile 'two words'"
(cd "$work/co/sub" && bash -c ". '$shipped/lib.sh'; tracker_parse_ref 'a b  c'") > /dev/null 2>&1
check "the provider runs from the root of the checkout, with its fixed arguments and the operation's words intact" \
  '[ "$(sed -n 1p "$ARGS_OUT")" = "$(cd "$work/co" && pwd -P)" ] && [ "$(sed -n 2,4p "$ARGS_OUT" | paste -sd" ")" = "<--profile> <two words> <parse-ref>" ] && [ "$(sed -n 5p "$ARGS_OUT")" = "<a b  c>" ]' "$(cat "$ARGS_OUT")"
use_provider

# --- issue-body.sh ------------------------------------------------------------------------------

ib="$shipped/issue-body.sh"
reset_state
add_item 7 OPEN '' $'first\n\nsecond\n'
run "$ib" read "$U/7" "" "$work/copy"
check "issue-body read: the body comes byte for byte from the provider, by its URL" \
  '[ $rc -eq 0 ] && [ "$(od -c < "$work/copy")" = "$(printf "first\n\nsecond\n" | od -c)" ] && no_gh_issue' "$(said)"
run "$ib" read 7 org/project "$work/copy2"
check "issue-body read: a number with its repository is named as <repo>#<number>" \
  '[ $rc -eq 0 ] && cmp -s "$work/copy" "$work/copy2" && grep -q "read-body org/project#7 " "$CALLS"' "$(said) $(cat "$CALLS")"
run "$ib" read 7 "" "$work/copy3"
check "issue-body read: a bare number without its repository names no item" \
  '[ $rc -eq 1 ] && grep -q "names no item" "$work/err"' "$(said)"
(cd "$work" && "$ib" read "$U/7" "" copy4) > /dev/null 2>&1
check "issue-body read: a relative <file> is given to the provider as an absolute path" \
  '[ -f "$work/copy4" ] && grep -q "read-body $U/7 /" "$CALLS" && ! grep -q "read-body $U/7 copy4" "$CALLS"' "$(cat "$CALLS")"

printf 'first\n\nsecond\n' > "$work/before"; printf 'first\n\nsecond\n\nappended' > "$work/after"
run "$ib" write "$U/7" "" "$work/before" "$work/after"
check "issue-body write, body-fidelity exact: the gate and the read back hold, and the body is the file" \
  '[ $rc -eq 0 ] && cmp -s "$work/after" <(item_body 7) && no_gh_issue' "$(said)"
printf 'moved on\n' > "$work/before2"
run "$ib" write "$U/7" "" "$work/before2" "$work/after"
check "issue-body write: a body that does not read as <before> is refused, nothing written" \
  '[ $rc -eq 1 ] && grep -q "does not read as <before>" "$work/err"' "$(said)"
fail_op write-body fail-generic
run "$ib" write "$U/7" "" "$work/after" "$work/before"
check "issue-body write: a refused edit is reported with what the provider said" \
  '[ $rc -eq 1 ] && grep -q "edit of the body was refused: the tracker refused the call" "$work/err"' "$(said)"
fail_op write-body fail-unsupported
run "$ib" write "$U/7" "" "$work/after" "$work/before"
check "issue-body write: a 69 fails naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 1 ] && grep -q "write-body" "$work/err" && grep -q "TRACKER_PROVIDER" "$work/err"' "$(said)"
rm "$state/fail.write-body"
fail_op read-body fail-environment
run "$ib" read "$U/7" "" "$work/copy5"
check "issue-body read: an ENVIRONMENT failure of the provider reaches the lane" \
  '[ $rc -eq 1 ] && grep -q "ENVIRONMENT: no credential for the tracker is set" "$work/err"' "$(said)"
rm "$state/fail.read-body"

# body-fidelity normalised: bytes are never compared; the provider's own comparison is the gate.
reset_state
add_item 7 OPEN '' $'one\r\ntwo\n'
set_declarations '{"body-fidelity":"normalised"}'
printf '%s' "crlf-to-lf" > "$state/storage"
printf 'one\r\ntwo\n' > "$work/before"; printf 'one\r\ntwo\nthree\n' > "$work/after"
item_body 7 > "$work/stored"
run "$ib" write "$U/7" "" "$work/before" "$work/after"
check "issue-body write, normalised: the gate is body-matches, so a body the storage changed still reads as <before> and is replaced" \
  '[ $rc -eq 0 ] && grep -q "body-matches $U/7 " "$CALLS" && ! cmp -s "$work/after" <(item_body 7) && [ "$(item_body 7)" = "$(printf "one\ntwo\nthree\n")" ]' "$(said) stored=$(item_body 7)"
check "issue-body write, normalised: it says the body is compared by the provider, not byte for byte" 'grep -q "body-fidelity is normalised" "$work/err"' "$(said)"
printf 'one\r\nother\n' > "$work/before3"
run "$ib" write "$U/7" "" "$work/before3" "$work/after"
check "issue-body write, normalised: a different body is refused whatever the bytes" '[ $rc -eq 1 ] && grep -q "does not read as <before>" "$work/err"' "$(said)"

# body-fidelity unverified: no gated edit runs; reads still answer.
reset_state
add_item 7 OPEN '' $'first\n'
set_declarations '{"body-fidelity":"unverified"}'
printf 'first\n' > "$work/before"; printf 'second\n' > "$work/after"
run "$ib" write "$U/7" "" "$work/before" "$work/after"
check "issue-body write, unverified: refused, naming the declaration, with nothing read or written" \
  '[ $rc -eq 1 ] && grep -q "body-fidelity is unverified" "$work/err" && [ "$(item_body 7)" = "first" ] && ! grep -q "write-body\|body-matches" "$CALLS"' "$(said) $(cat "$CALLS")"
run "$ib" read "$U/7" "" "$work/copy"
check "issue-body read, unverified: the read still answers" '[ $rc -eq 0 ] && [ "$(cat "$work/copy")" = first ]' "$(said)"
set_declarations '{}'
echo '{"contract":1,"unsupported":[],"declarations":{},"notes":""}' > "$state/capabilities-raw"
run "$ib" write "$U/7" "" "$work/before" "$work/after"
check "issue-body write: a declaration the provider does not make is the least verified one" '[ $rc -eq 1 ] && grep -q "body-fidelity is unverified" "$work/err"' "$(said)"

# gh is required only where it is used.
mkdir -p "$work/nogh"
for t in bash jq cat cmp mktemp rm dirname git grep awk sed tr head tail cut sort basename cp mv ls wc cksum truncate diff env uname date sleep tee paste od; do
  p=$(command -v "$t") && [ -x "$p" ] && ln -sf "$p" "$work/nogh/$t"
done
nogh() { (cd "$work" && PATH="$work/nogh" "$@") > "$work/out" 2> "$work/err" < /dev/null; rc=$?; }
reset_state
add_item 7 OPEN '' $'first\n'
nogh "$ib" read "$U/7" "" "$work/copy"
check "issue-body: with a provider and no gh on PATH the read runs" '[ $rc -eq 0 ] && [ "$(cat "$work/copy")" = first ]' "$(said)"
no_provider
nogh "$ib" read "$U/7" "" "$work/copy"
check "issue-body: without a provider the absence of gh is still an ENVIRONMENT failure" \
  '[ $rc -eq 1 ] && grep -qx "ENVIRONMENT: gh and jq must be on PATH" "$work/err"' "$(said)"
use_provider

# --- dod.sh -------------------------------------------------------------------------------------

dod="$shipped/dod.sh"
reset_state
add_item 7 OPEN '' $'## Why\n\nSome text.\n\n## Acceptance criteria\n\n- [ ] tests pass\n- [ ] gates pass\n- [ ] it looks right on a device\n\n## Notes\n\n- [x] already done\n'
cat > "$work/res.json" <<'J'
[{"n":1,"text":"tests pass","verdict":"met","by":"person","command":"pnpm test","output":"Tests 12 passed","answer":"Accept all"},
 {"n":2,"text":"gates pass","verdict":"met","by":"person","command":"scripts/gates/run.sh","output":"all green","answer":"Accept all"},
 {"n":3,"text":"it looks right on a device","verdict":"not-met","by":"person","answer":"Not met"}]
J
jq '.[2].verdict = "met"' "$work/res.json" > "$work/res-all.json"
item_body 7 > "$work/original"

run "$dod" criteria "$U/7"
check "dod criteria: lists the boxes of a body held by the provider" \
  '[ $rc -eq 0 ] && [ "$(cut -f1,2 "$work/out" | tr "\t" " " | paste -sd";")" = "1 [ ];2 [ ];3 [ ];4 [x]" ] && no_gh_issue' "$(said)"

run "$dod" apply "$U/7" "$work/res.json" t1 r1
check "dod apply, exact: the two met boxes are ticked, nothing else changes, the unmet one fails the step" \
  '[ $rc -eq 1 ] && grep -q "3. it looks right on a device" "$work/err" && [ "$(diff "$work/original" <(item_body 7) | grep -c "^<")" -eq 2 ] && grep -qx -- "- \[x\] tests pass" <(item_body 7)' "$(said)"
check "dod apply: the evidence is one new comment through the provider, titled with the task and run" \
  '[ "$(item_field 7 ".comments | length")" = 1 ] && item_field 7 ".comments[0].body" | grep -q "Definition of done — t1 · r1" && no_gh_issue' "$(item_field 7 ".comments")"
check "dod apply: nothing but reads, one gated write and one comment reached the provider" \
  '! grep -vE "^tracker (capabilities|read-body|body-matches|write-body|comment) " "$CALLS" | grep -q .' "$(cat "$CALLS")"

reset_state
add_item 7 OPEN '' "$(cat "$work/original")"$'\n'
item_body 7 > "$work/original"
run "$dod" apply "$U/7" "$work/res-all.json" t1 r1
check "dod apply, exact: every box ticked and the step passes" \
  '[ $rc -eq 0 ] && grep -q "every criterion is ticked" "$work/out" && ! item_body 7 | grep -qE "^- \[ \]"' "$(said)"

# normalised: the storage drops the final newline and turns CRLF; dod never claims the bytes are equal.
reset_state
set_declarations '{"body-fidelity":"normalised"}'
printf '%s' "strip-final-newline" > "$state/storage"
add_item 7 OPEN '' $'## Acceptance criteria\n\n- [ ] tests pass\n- [ ] gates pass\n'
jq '.[0:2]' "$work/res.json" > "$work/res2.json"
run "$dod" apply "$U/7" "$work/res2.json" t1 r1
check "dod apply, normalised: the boxes are ticked and verified by the provider's body-matches" \
  '[ $rc -eq 0 ] && ! item_body 7 | grep -qE "^- \[ \]" && grep -q "^tracker body-matches " "$CALLS" && no_gh_issue' "$(said)"
check "dod apply, normalised: the stored body is not the written file byte for byte, and the step still passes (no byte comparison)" \
  '[ "$(item_body 7 | tail -c1)" != "" ] && [ "$(tail -c1 "$state/bodies/7.md" | od -An -c | tr -d " ")" = '\''\n'\'' ]' "$(od -c "$state/bodies/7.md" | tail -3)"
check "dod apply, normalised: it says the body is compared by the provider" 'grep -q "body-fidelity is normalised" "$work/err"' "$(said)"

# normalised: a body that moved on between the read and the write is refused.
reset_state
set_declarations '{"body-fidelity":"normalised"}'
add_item 7 OPEN '' $'- [ ] a\n'
cat > "$work/bin/racy-provider" <<'FAKE'
#!/bin/sh
# the first body-matches call after a read-body finds the body edited by someone else
if [ "$1" = body-matches ] && [ -f "$FAKE_TRACKER_STATE/raced" ]; then
  echo '{"matches":false}'; exit 0
fi
[ "$1" != read-body ] || : > "$FAKE_TRACKER_STATE/raced"
exec "$FAKE_TRACKER_REAL" "$@"
FAKE
chmod +x "$work/bin/racy-provider"
export FAKE_TRACKER_REAL="$provider" TRACKER_PROVIDER="$work/bin/racy-provider"
echo '[{"n":1,"verdict":"met","by":"p"}]' > "$work/r1.json"
run "$dod" apply "$U/7" "$work/r1.json" t r
check "dod apply, normalised: a body that no longer matches what was read is not edited" \
  '[ $rc -eq 1 ] && grep -q "changed while its boxes were being ticked" "$work/err" && [ "$(item_body 7)" = "- [ ] a" ]' "$(said) $(item_body 7)"
use_provider

# unverified: no box is ticked and nothing is posted.
reset_state
set_declarations '{"body-fidelity":"unverified"}'
add_item 7 OPEN '' $'- [ ] a\n'
run "$dod" apply "$U/7" "$work/r1.json" t r
check "dod apply, unverified: no box is ticked, no comment posted, and the declaration is named" \
  '[ $rc -eq 1 ] && grep -q "body-fidelity is unverified" "$work/err" && [ "$(item_body 7)" = "- [ ] a" ] && [ "$(item_field 7 ".comments | length")" = 0 ]' "$(said)"
run "$dod" criteria "$U/7"
check "dod criteria, unverified: the read still answers" '[ $rc -eq 0 ] && [ "$(cut -f2 "$work/out")" = "[ ]" ]' "$(said)"
echo '[{"n":1,"verdict":"not-met","by":"p"}]' > "$work/r0.json"
run "$dod" apply "$U/7" "$work/r0.json" t r
check "dod apply, unverified, nothing to tick: no write is needed, so the declaration does not stop the evidence" \
  '[ "$(item_field 7 ".comments | length")" = 1 ]' "$(said)"

# failures
reset_state
add_item 7 OPEN '' $'- [ ] a\n'
fail_op read-body fail-generic
run "$dod" criteria "$U/7"
check "dod criteria: a generic failure fails the script with the provider's reason" '[ $rc -eq 1 ] && grep -q "the tracker refused the call" "$work/err"' "$(said)"
fail_op read-body fail-environment
run "$dod" apply "$U/7" "$work/r1.json" t r
check "dod apply: an ENVIRONMENT failure reaches the output" '[ $rc -eq 1 ] && grep -q "ENVIRONMENT: no credential for the tracker is set" "$work/err"' "$(said)"
rm "$state/fail.read-body"
fail_op comment fail-unsupported
run "$dod" apply "$U/7" "$work/r1.json" t r
check "dod apply: a 69 on the evidence comment fails, naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 1 ] && grep -q "evidence comment was refused" "$work/err" && grep -q "TRACKER_PROVIDER" "$work/err" && grep -q "comment" "$work/err"' "$(said)"
rm "$state/fail.comment"
export TRACKER_PROVIDER="$work/bin/no-such-provider"
run "$dod" criteria "$U/7"
check "dod: a provider that cannot run is an ENVIRONMENT failure" \
  '[ $rc -eq 1 ] && grep -q "ENVIRONMENT: TRACKER_PROVIDER names a command that cannot run" "$work/err"' "$(said)"
use_provider
nogh "$dod" criteria "$U/7"
check "dod: with a provider and no gh on PATH it runs" '[ $rc -eq 0 ]' "$(said)"
no_provider
nogh "$dod" criteria "$U/7"
check "dod: without a provider the absence of gh is still an ENVIRONMENT failure" '[ $rc -eq 1 ] && grep -qx "ENVIRONMENT: gh and jq must be on PATH" "$work/err"' "$(said)"
use_provider

# --- merge.sh -----------------------------------------------------------------------------------

cat > "$work/bin/spoolway" <<'FAKE'
#!/bin/sh
case "$1 $2" in
  "report --block" | "report "*"--block"*)
    while [ $# -gt 0 ]; do
      [ "$1" = -m ] && { printf '%s\n' "$2" >> "$REPORTS"; shift; }
      shift
    done ;;
esac
exit 0
FAKE
chmod +x "$work/bin/spoolway"
export REPORTS="$work/reports" MERGES="$work/merges"

urlkey() { printf '%s' "$1" | tr '/:' '__'; }
pr_json() {
  jq -n --arg h "$2" '{headRefOid: $h, mergeable: "MERGEABLE", mergeStateStatus: "CLEAN", state: "OPEN", isDraft: false}' > "$FAKE_GH_STATE/$(urlkey "$1").pr"
  printf '%s\n' '[{"name":"Gates","bucket":"pass","link":"https://ci/1"}]' > "$FAKE_GH_STATE/$(urlkey "$1").checks"
}
pr_open() { ( cd "$1" && printf '%s' "$3" > "$FAKE_GH_STATE/pr-$(printf '%s' "$PWD" | tr '/:' '__')-open-$(printf '%s' "$2" | tr '/' '-')" ); }
# pr_landed: the step's rerun, after its pull request merged: `gh pr list --head` finds it merged.
pr_landed() {
  rm -f "$FAKE_GH_STATE"/pr-*-open-*
  ( cd "$app" && printf '%s' "$pr" > "$FAKE_GH_STATE/pr-$(printf '%s' "$PWD" | tr '/:' '__')-merged-task-t1" )
}

# merge_setup <name> <ticket> [<frontmatter line>...]: a project with its task on `merge`, bound to
# <ticket>, and one open pull request that is green. Sets app, home, task and scratch.
merge_setup() {
  local name=$1 ticket=$2 line
  shift 2
  root="$work/$name"
  rm -rf "$root" "$FAKE_GH_STATE"
  mkdir -p "$FAKE_GH_STATE"
  app="$root/app" home="$root/home" task="$root/home/queue/t1.md" scratch="$root/home/scratch/t1"
  mkdir -p "$app"
  git init -q -b develop "$app"
  printf 'base\n' > "$app/file.txt"
  git -C "$app" add -A && git -C "$app" commit -q -m "chore: init"
  git init -q --bare "$root/app.git"
  git -C "$app" remote add origin "$root/app.git"
  git -C "$app" push -q origin develop
  mkdir -p "$app/scripts/spoolway" "$home/queue" "$home/archive" "$scratch"
  cp "$shipped/merge.sh" "$shipped/lib.sh" "$shipped/applies.sh" "$shipped/tracker.sh" "$shipped/pins.sh" "$app/scripts/spoolway/"
  printf 'org/app' > "$app/.repo"
  git -C "$app" checkout -q -b task/t1
  printf 'change\n' >> "$app/file.txt" && git -C "$app" commit -qam "feat: the change"
  {
    printf -- '---\nid: t1\nstage: merge\ntitle: %s\npipeline: developing\nbase: develop\ngroup: g\n' "'feat: a change'"
    [ -z "$ticket" ] || printf 'ticket: %s\n' "$ticket"
    for line in "$@"; do printf '%s\n' "$line"; done
    printf -- '---\n\nPart of it.\n'
  } > "$task"
  pr=https://github.com/o/app/pull/5
  pr_open "$app" task/t1 "$pr"
  pr_json "$pr" "$(git -C "$app" rev-parse HEAD)"
  : > "$REPORTS"; : > "$MERGES"; : > "$CALLS"; : > "$GH_CALLS"
}
run_merge() {
  (cd "$app" && SPOOLWAY_TASK_FILE="$task" SPOOLWAY_TASK=t1 SPOOLWAY_SCRATCH="$scratch" CI_WAIT_SECONDS="${WAIT:-0}" CI_POLL_SECONDS=0 \
    ISSUE_WAIT_SECONDS="${ISSUE_WAIT:-0}" ISSUE_POLL_SECONDS=1 MERGE_WAIT_SECONDS=0 MERGE_POLL_SECONDS=0 GH_ALLOW_REPO_VIEW=1 \
    bash scripts/spoolway/merge.sh) > "$work/out" 2> "$work/err" < /dev/null
  rc=$?
}
mrep() { printf 'rc=%s reports=%s out=%s err=%s' "$rc" "$(cat "$REPORTS")" "$(cat "$work/out")" "$(cat "$work/err")"; }
closed() { [ "$(item_field "$1" .state)" = CLOSED ]; }
met=$'## Acceptance criteria\n\n- [x] Met.\n'

reset_state
merge_setup m1 "$U/11"
add_item 11 OPEN "spoolway:in-progress,needs-triage,keep-me" "$met"
run_merge
check "merge, a non-GitHub ticket: the pull request merges and the ticket is closed completed" \
  '[ $rc -eq 0 ] && closed 11 && [ "$(item_field 11 .stateReason)" = COMPLETED ] && [ "$(wc -l < "$MERGES")" -eq 1 ]' "$(mrep)"
check "merge: the close comment names the merged pull request" 'item_field 11 ".comments[].body" | grep -qF "$pr"' "$(item_field 11 .comments)"
check "merge: the queue-state labels the ticket carries are removed, one call each, and the others stay" \
  '[ "$(item_field 11 ".labels | sort | join(\",\")")" = keep-me ] && grep -q "edit-labels $U/11 --remove spoolway:in-progress" "$CALLS" && grep -q "edit-labels $U/11 --remove needs-triage" "$CALLS"' "$(item_field 11 .labels)"
check "merge: gh was asked pull request routes only" 'no_gh_issue && grep -q "^gh pr " "$GH_CALLS"' "$(cat "$GH_CALLS" "$GH_ILLEGAL")"

# The closing workflow is the code host's: a tracker container equal to the code repository's name is not it.
reset_state
merge_setup m2 "$U/11"
printf 'org/project' > "$app/.repo"
add_item 11 OPEN "" "$met"
start=$SECONDS
ISSUE_WAIT=30 run_merge
check "merge: the code repository is never compared with the tracker's container, so no workflow is waited for" \
  '[ $rc -eq 0 ] && [ $((SECONDS - start)) -lt 15 ] && closed 11' "$(mrep) took $((SECONDS - start))s"

# A spec is an item with children, and is never closed.
for n in 3 1; do
  reset_state
  merge_setup m3 "$U/11"
  add_item 11 OPEN "" "$met"
  jq --argjson n "$n" '(.[0].children) = $n' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"
  run_merge
  check "merge: a ticket with $n child item(s) is a spec: it stays open and the merge goes through" \
    '[ $rc -eq 0 ] && ! closed 11 && grep -q "stays open" "$work/out"' "$(mrep)"
done
reset_state
merge_setup m3 "$U/11"
add_item 11 OPEN "" "$met"
jq '(.[0].children) = 0' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"
run_merge
check "merge: a child count of 0 closes the ticket" '[ $rc -eq 0 ] && closed 11' "$(mrep)"
reset_state
merge_setup m3 "$U/11"
add_item 11 OPEN "" "$met"
: > "$state/garbage-children"
run_merge
check "merge: a child count that is no number blocks before any pull request merges" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "read as .many., not a count" "$REPORTS" && ! closed 11' "$(mrep)"
rm "$state/garbage-children"
fail_op count-children fail-generic
merge_setup m3 "$U/11"
run_merge
check "merge: an unreadable child count blocks, a spec must never be closed, with the provider's reason" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "could not read the sub-issues" "$REPORTS" && grep -q "the tracker refused the call" "$REPORTS"' "$(mrep)"
fail_op count-children fail-unsupported
run_merge
check "merge: a 69 on count-children blocks, naming the operation and TRACKER_PROVIDER" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "count-children" "$REPORTS" && grep -q "TRACKER_PROVIDER" "$REPORTS"' "$(mrep)"
fail_op count-children fail-environment
run_merge
check "merge: an ENVIRONMENT failure of the provider reaches the block" '[ $rc -ne 0 ] && grep -q "ENVIRONMENT: no credential for the tracker is set" "$REPORTS"' "$(mrep)"
rm -f "$state"/fail.*
fail_op read-thread fail-generic
run_merge
check "merge: a ticket that cannot be read blocks" '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "could not read the ticket" "$REPORTS"' "$(mrep)"
rm -f "$state"/fail.*
export TRACKER_PROVIDER="$work/bin/no-such-provider"
run_merge
check "merge: a provider that cannot run blocks with the ENVIRONMENT line" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "ENVIRONMENT: merge: TRACKER_PROVIDER names a command that cannot run" "$REPORTS"' "$(mrep)"
use_provider

# The ticket is validated by the provider's parse-ref.
reset_state
merge_setup m4 "https://github.com/o/app/issues/11"
run_merge
check "merge: a GitHub issue URL is no ticket of the provider's tracker; nothing merges" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not a full issue URL" "$REPORTS"' "$(mrep)"
merge_setup m4 "org/project#11"
run_merge
check "merge: the short form is no full issue URL either" '[ $rc -ne 0 ] && grep -q "not a full issue URL" "$REPORTS"' "$(mrep)"
merge_setup m4 ""
run_merge
check "merge: a task with no ticket returns early and asks the tracker nothing" \
  '[ $rc -eq 0 ] && ! grep -q "^tracker " "$CALLS" && no_gh_issue' "$(mrep) calls=$(cat "$CALLS")"

# `requires:` names an item of the tracker.
reset_state
merge_setup m5 "" "requires: [$U/12]"
add_item 12 CLOSED "" "done"
run_merge
check "merge: a requires: item that reads CLOSED is clear" '[ $rc -eq 0 ] && [ "$(wc -l < "$MERGES")" -eq 1 ]' "$(mrep)"
add_item 13 OPEN "" "not yet"
merge_setup m5 "" "requires: [$U/13]"
run_merge
check "merge: a requires: item that reads OPEN is pending, and nothing merges" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "is still open, not closed" "$REPORTS"' "$(mrep)"
merge_setup m5 "" "requires: [$U/14]"
run_merge
check "merge: a requires: item the tracker does not hold blocks, with the reason" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "could not be read" "$REPORTS" && grep -q "no such item" "$REPORTS"' "$(mrep)"
merge_setup m5 "" "requires: [https://github.com/o/other/issues/9]"
run_merge
check "merge: a requires: GitHub issue is no item of the provider's tracker: blocked, nothing read" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "is not a full pull request or issue URL" "$REPORTS"' "$(mrep)"

# The run reports of a closed ticket.
report_setup() {
  reset_state
  merge_setup "$1" "$U/11"
  add_item 3 OPEN "run-report,needs-triage" "A report."
  add_item 11 OPEN "" "$met"$'\nOrigin, from the weekly digest:\n- '"$U/3"$'\n'
}
report_setup r1
run_merge
check "merge: a run report whose only citer is the merged ticket is closed completed, with a comment naming both" \
  '[ $rc -eq 0 ] && closed 3 && [ "$(item_field 3 .stateReason)" = COMPLETED ] && item_field 3 ".comments[].body" | grep -qF "corrected by $U/11"' "$(mrep) $(item_field 3 .comments)"
check "merge: the report keeps run-report, and loses the queue-state labels" '[ "$(item_field 3 ".labels | sort | join(\",\")")" = run-report ]' "$(item_field 3 .labels)"

report_setup r2
add_item 13 OPEN "" $'Also a target.\n\nOrigin, from the weekly digest:\n- '"$U/3"$'\n'
run_merge
check "merge: a report another open item still cites stays open, with one partly-corrected comment carrying a marker" \
  '[ $rc -eq 0 ] && ! closed 3 && [ "$(item_field 3 "[.comments[].body | select(contains(\"partly corrected by $U/11\"))] | length")" = 1 ] && item_field 3 ".comments[0].body" | grep -qF "<!-- spoolway-partly-corrected: $U/11 -->"' "$(mrep) $(item_field 3 .comments)"
pr_landed
run_merge
check "merge: a rerun finds that comment by its marker and posts no second one" \
  '[ $rc -eq 0 ] && grep -q "already carries the partly-corrected comment" "$work/out" && [ "$(item_field 3 ".comments | length")" = 1 ]' "$(mrep)"

# marker-survival unverified: the tracker drops the marker; the step's own record stops the repeat, and the declaration is named.
report_setup r3
add_item 13 OPEN "" $'Also a target.\n\nOrigin, from the weekly digest:\n- '"$U/3"$'\n'
set_declarations '{"marker-survival":"unverified"}'
: > "$state/marker-drop"
run_merge
check "merge, marker-survival unverified: the comment is posted, and the output names the declaration" \
  '[ $rc -eq 0 ] && [ "$(item_field 3 ".comments | length")" = 1 ] && grep -q "marker-survival" "$work/err"' "$(mrep)"
pr_landed
run_merge
check "merge, marker-survival unverified: the step's own record keeps the rerun from posting again" \
  '[ $rc -eq 0 ] && [ "$(item_field 3 ".comments | length")" = 1 ] && grep -q "already carries" "$work/out"' "$(mrep) $(item_field 3 .comments)"

# citation-discovery unverified: nothing is closed on it, and the output names the declaration.
report_setup r4
set_declarations '{"citation-discovery":"unverified"}'
run_merge
check "merge, citation-discovery unverified: the run report is not closed, and the declaration is named" \
  '[ $rc -eq 0 ] && ! closed 3 && closed 11 && grep -q "citation-discovery" "$work/out"' "$(mrep)"
fail_op list-citations fail-unsupported
# A `companion_env` warning comes first on standard error: it is shown, and is not the reason.
report_setup r4w
set_declarations '{"citation-discovery":"unverified"}'
printf 'TRACKER_PROVIDER=false\n' > "$COMPANION_ENV_FILE"
run_merge
: > "$COMPANION_ENV_FILE"
check "merge, an inherited TRACKER_PROVIDER: the reason a run report stays open is the tracker's, not the warning" \
  '[ $rc -eq 0 ] && ! closed 3 && grep -q "so it is not closed: tracker: citation-discovery" "$work/out" && ! grep -q "so it is not closed: companion_env" "$work/out"' "$(mrep)"
check "merge, an inherited TRACKER_PROVIDER: the warning is still on standard error" \
  'grep -q "^companion_env: the environment variable TRACKER_PROVIDER wins" "$work/err"' "$(mrep)"
set_declarations '{}'
report_setup r5
fail_op list-citations fail-unsupported
run_merge
check "merge: a 69 on list-citations closes nothing, naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 0 ] && ! closed 3 && grep -q "list-citations" "$work/out" && grep -q "TRACKER_PROVIDER" "$work/out"' "$(mrep)"
rm -f "$state"/fail.*

# state-mapping unverified: a close under completed goes ahead, one under not planned is refused.
reset_state
add_item 11 OPEN "spoolway:in-progress" "$met"
set_declarations '{"state-mapping":"unverified"}'
modcall "tracker_close_issue $U/11 'not planned' '' 'spoolway:in-progress'; echo \"rc=\$? \$tracker_close_error\""
check "close, state-mapping unverified: a close under not planned is refused, naming the declaration, with nothing closed" \
  'grep -q "^rc=1 .*state-mapping of TRACKER_PROVIDER is unverified" "$work/out" && [ "$(item_field 11 .state)" = OPEN ]' "$(said)"
modcall "tracker_close_issue $U/11 completed '' 'spoolway:in-progress'; echo \"rc=\$?\""
check "close, state-mapping unverified: a close under completed goes ahead, and the declaration is named" \
  'grep -q "^rc=0" "$work/out" && [ "$(item_field 11 .state)" = CLOSED ] && grep -q "state-mapping is unverified" "$work/err"' "$(said)"
modcall "tracker_close_issue $U/11 'wont fix' '' ''; echo \"rc=\$? \$tracker_close_error\""
check "close: a reason that is neither completed nor not planned is refused" 'grep -q "^rc=1 the reason" "$work/out"' "$(said)"

check "merge: gh was never asked an issue route" 'no_gh_issue' "$(cat "$GH_ILLEGAL")"

# --- findings.sh and run-report.sh --------------------------------------------------------------

fapp=$work/fapp
mkdir -p "$fapp/scripts/spoolway" "$fapp/.spoolway/pipelines" "$work/fhome/queue"
cp "$shipped"/*.sh "$fapp/scripts/spoolway/"
printf 'version: "1.9"\nsteps: []\n' > "$fapp/.spoolway/pipelines/developing.yml"
git -C "$fapp" init -q
cat > "$work/bin/spoolway" <<'FAKE'
#!/bin/sh
case "$*" in
  *" eval "*) echo '{"rows":[{"run":"r1","blocks":0,"cost_usd":1,"pipeline_version":"1"}]}' ;;
  *" doctor "*) echo '{"problems":0}' ;;
esac
exit 0
FAKE
chmod +x "$work/bin/spoolway"
ftask=$work/fhome/queue/t1.md
fscratch=$work/fhome/scratch/t1
make_ftask() {
  { printf -- '---\nid: t1\nstage: %s\npipeline: developing\nrun: r1\nticket: %s\nbranch: task/t1\n' "$1" "$U/5"
    printf -- '---\n\n## Status Log\n- a line\n'; } > "$ftask"
  rm -rf "$fscratch" "$work/fhome/commands"
  mkdir -p "$fscratch"
}
frun() {
  local script=$1; shift
  (cd "$fapp" && SPOOLWAY_TASK_FILE="$ftask" SPOOLWAY_TASK=t1 bash "scripts/spoolway/$script" "$@") > "$work/out" 2> "$work/err" < /dev/null
  rc=$?
}
fblock() { printf '## %s\n- class: bug\n- evidence: %s\n- where: task t1\n- type: Developing\n- priority: P1-high\n- pipeline: developing@1.9\n\n' "$1" "$2"; }
retitle() { jq --argjson n "$1" --arg t "$2" '(.[] | select(.number == $n) | .title) = $t' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"; }

reset_state
add_item 50 OPEN "" "the digest"
retitle 50 "Weekly digest 2026-W50"
add_item 51 CLOSED "" "an old digest"
retitle 51 "Weekly digest 2026-W49"
make_ftask report
{ fblock "has evidence" "scripts/x.sh:3"; fblock "no evidence" ""; } > "$fscratch/findings.md"
frun findings.sh write
check "findings: the finding with evidence is one comment on the digest of the provider's tracker, with the run's marker" \
  '[ $rc -eq 4 ] && [ "$(item_field 50 ".comments | length")" = 1 ] && item_field 50 ".comments[0].body" | grep -q "^### has evidence" && ! item_field 50 ".comments[0].body" | grep -q "no evidence\$" && item_field 50 ".comments[0].body" | grep -qF "<!-- spoolway-findings: r1 -->"' "$(said) $(item_field 50 .comments)"
check "findings: the digest is searched by title, open items only, in the container the provider resolved" \
  'grep -q "search-items org/project weekly digest --in title --state open" "$CALLS" && grep -q "^tracker resolve-container" "$CALLS" && no_gh_issue' "$(grep ^tracker "$CALLS")"
check "findings: the closed digest is not written to" '[ "$(item_field 51 ".comments | length")" = 0 ]'
rm -f "$fscratch/findings.written"
frun findings.sh write
check "findings: a rerun finds the comment by the marker and posts no second one" \
  '[ $rc -eq 0 ] && [ "$(item_field 50 ".comments | length")" = 1 ] && grep -q "already written for run r1" "$work/out"' "$(said)"

# marker-survival unverified: no marker found is no proof that none was posted; the record file is.
reset_state
add_item 50 OPEN "" "the digest"
retitle 50 "Weekly digest 2026-W50"
set_declarations '{"marker-survival":"unverified"}'
make_ftask report
fblock "has evidence" "scripts/x.sh:3" > "$fscratch/findings.md"
frun findings.sh write
check "findings, marker-survival unverified: the comment is posted, and the declaration is named" \
  '[ $rc -eq 0 ] && [ "$(item_field 50 ".comments | length")" = 1 ] && grep -q "marker-survival" "$work/err"' "$(said)"
frun findings.sh write
check "findings, marker-survival unverified: the written record keeps a rerun from posting again" \
  '[ $rc -eq 0 ] && [ "$(item_field 50 ".comments | length")" = 1 ]' "$(said)"

reset_state
add_item 50 OPEN "" "the digest"
retitle 50 "Weekly digest 2026-W50"
make_ftask report
fblock "has evidence" "scripts/x.sh:3" > "$fscratch/findings.md"
add_item 60 OPEN "" "not a digest"
frun findings.sh write
check "findings: an item whose title is not a digest's is no digest: it gets no comment" \
  '[ $rc -eq 0 ] && [ "$(item_field 60 ".comments | length")" = 0 ] && [ "$(item_field 50 ".comments | length")" = 1 ]' "$(said)"
reset_state
add_item 60 OPEN "" "not a digest"
make_ftask report
fblock "has evidence" "scripts/x.sh:3" > "$fscratch/findings.md"
frun findings.sh write
check "findings: no open digest exits 3, naming the container, and comments nothing" \
  '[ $rc -eq 3 ] && grep -q "org/project has no open issue" "$work/err" && ! grep -q "^tracker comment " "$CALLS"' "$(said)"

reset_state
add_item 50 OPEN "" "the digest"
retitle 50 "Weekly digest 2026-W50"
for op in search-items list-comments comment resolve-container; do
  for kind in fail-unsupported fail-generic fail-environment; do
    reset_state
    add_item 50 OPEN "" "the digest"
    retitle 50 "Weekly digest 2026-W50"
    make_ftask report
    fblock "has evidence" "scripts/x.sh:3" > "$fscratch/findings.md"
    fail_op "$op" "$kind"
    frun findings.sh write
    case $kind in
      fail-unsupported) want="$op"; want2=TRACKER_PROVIDER ;;
      fail-generic) want="the tracker refused the call"; want2="the tracker refused the call" ;;
      fail-environment) want="ENVIRONMENT: no credential for the tracker is set"; want2="ENVIRONMENT: no credential for the tracker is set" ;;
    esac
    check "findings: $kind on $op stops with REFUSED, naming what the provider said, and posts nothing" \
      '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -qF "$want" "$work/err" && grep -qF "$want2" "$work/err" && [ "$(item_field 50 ".comments | length")" = 0 ]' "$(said)"
  done
done
reset_state
add_item 50 OPEN "" "the digest"
retitle 50 "Weekly digest 2026-W50"
make_ftask report
fblock "has evidence" "scripts/x.sh:3" > "$fscratch/findings.md"
TRACKER_PROVIDER="$work/bin/no-such-provider" frun findings.sh write
check "findings: a provider that cannot run is an ENVIRONMENT failure" '[ $rc -eq 2 ] && grep -q "ENVIRONMENT: TRACKER_PROVIDER names a command that cannot run" "$work/err"' "$(said)"
printf 'FINDINGS_REPO=named/elsewhere\n' > "$COMPANION_ENV_FILE"
make_ftask report
fblock "has evidence" "scripts/x.sh:3" > "$fscratch/findings.md"
frun findings.sh write
check "findings: FINDINGS_REPO still names the container, and the provider's resolve-container is not asked" \
  '! grep -q "^tracker resolve-container" "$CALLS" && grep -q "search-items named/elsewhere" "$CALLS"' "$(grep ^tracker "$CALLS")"
: > "$COMPANION_ENV_FILE"

# run-report.sh file
reset_state
make_ftask report
printf 'Run `r1`: crossed.\n' > "$fscratch/run-report.r1.md"
frun run-report.sh file
check "run-report file: one item is created in the provider's container, labelled run-report, and its URL is kept" \
  '[ $rc -eq 0 ] && [ "$(jq length "$state/items.json")" = 1 ] && [ "$(item_field 101 ".labels | join(\",\")")" = run-report ] && [ -s "$fscratch/run-report.r1.url" ] && no_gh_issue' "$(said) $(cat "$state/items.json")"
check "run-report file: the title names the pipeline, the task and the run" 'item_field 101 .title | grep -q "run report: developing · t1 · r1"' "$(item_field 101 .title)"
rm -f "$fscratch/run-report.r1.url"
frun run-report.sh file
check "run-report file: a second call finds the item by the run id in its body, and creates nothing more" \
  '[ $rc -eq 0 ] && [ "$(jq length "$state/items.json")" = 1 ] && grep -q "already filed" "$work/out"' "$(said)"

reset_state
make_ftask report
frun run-report.sh file --urgent "the gate is broken"
check "run-report file --urgent: labelled run-report and P1-high, with the line in the body" \
  '[ $rc -eq 0 ] && [ "$(item_field 101 ".labels | sort | join(\",\")")" = "P1-high,run-report" ] && item_field 101 .body | grep -q "the gate is broken"' "$(said) $(cat "$state/items.json")"
for kind in fail-unsupported fail-generic fail-environment; do
  reset_state
  make_ftask report
  fail_op create-item "$kind"
  frun run-report.sh file --urgent "the gate is broken"
  case $kind in
    fail-unsupported) want=create-item ;;
    fail-generic) want="the tracker refused the call" ;;
    fail-environment) want="ENVIRONMENT: no credential for the tracker is set" ;;
  esac
  check "run-report file: $kind on create-item is REFUSED with the reason, and no URL is kept" \
    '[ $rc -eq 2 ] && grep -q "^REFUSED" "$work/err" && grep -qF "$want" "$work/err" && [ ! -f "$fscratch/run-report.r1.url" ]' "$(said)"
done
reset_state
make_ftask report
fail_op resolve-container fail-generic
frun run-report.sh file --urgent "the gate is broken"
check "run-report file: a refused resolution prints the urgent finding, as it did, and exits 2" \
  '[ $rc -eq 2 ] && grep -qxF "run-report: urgent finding not filed: the gate is broken" "$work/err"' "$(said)"
rm -f "$state"/fail.*
set_declarations '{"create-idempotence":"none"}'
frun run-report.sh file --urgent "again"
check "run-report file, create-idempotence none: the item is created, and the declaration is named" \
  '[ $rc -eq 0 ] && [ "$(jq length "$state/items.json")" = 1 ] && grep -q "create-idempotence" "$work/err"' "$(said)"
reset_state
set_declarations '{"create-idempotence":"keyed"}'
make_ftask report
frun run-report.sh file --urgent "again"
check "run-report file, create-idempotence keyed: nothing is said about it" '[ $rc -eq 0 ] && ! grep -q "create-idempotence" "$work/err"' "$(said)"

reset_state
(cd "$fapp" && bash scripts/spoolway/run-report.sh repo) > "$work/out" 2> "$work/err" < /dev/null; rc=$?
check "run-report repo: prints the container the provider resolves, bound to no task" '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = org/project ] && no_gh_issue' "$(said)"
check "findings, run-report: gh was never asked an issue route" 'no_gh_issue' "$(cat "$GH_ILLEGAL")"

# --- materializing-bind.sh, -backing.sh and -drafts.sh: lib.sh beside them, nothing else ---------

mc=$work/mc
mhome=$work/mhome
mkdir -p "$mc/scripts/spoolway" "$mc/.spoolway" "$mhome/queue" "$mhome/scratch/m1"
cp "$shipped/lib.sh" "$shipped/applies.sh" "$mc/scripts/spoolway/"
cp -p "$shipped"/materializing-bind.sh "$shipped"/materializing-backing.sh "$shipped"/materializing-drafts.sh "$mc/scripts/spoolway/"
echo code > "$mc/src.txt"
git -C "$mc" init -q -b develop
git -C "$mc" add -A
git -C "$mc" commit -q -m init
git -C "$mc" checkout -q -b task/m1
printf '#!/bin/sh\nexit 0\n' > "$work/bin/spoolway"

mspec=$U/1
mtf=$mhome/queue/m1.md
ms=$mhome/scratch/m1
mtask() { # mtask <stage> [extra frontmatter lines]
  local stage=$1; shift
  { printf -- '---\nid: m1\npipeline: materializing\nstage: %s\nbase: develop\nticket: %s\n' "$stage" "$mspec"
    printf '%s\n' "$@"; printf -- '---\nbody\n'; } > "$mtf"
}
mrun() {
  (cd "$mc" && SPOOLWAY_TASK_FILE="$mtf" SPOOLWAY_SCRATCH="$ms" SPOOLWAY_REPO="$mc" bash "scripts/spoolway/$1") > "$work/out" 2> "$work/err" < /dev/null
  rc=$?
}

reset_state
add_item 1 OPEN "" "the spec"
mtask bind 'close_on_merge: false'
mrun materializing-bind.sh
check "bind: a spec of the provider's tracker that is OPEN passes, with gh asked nothing" '[ $rc -eq 0 ] && no_gh_issue' "$(said)"
check "bind: it read the spec's state through the provider" 'grep -q "^tracker read-state $mspec" "$CALLS"' "$(cat "$CALLS")"
add_item 2 CLOSED "" "closed spec"
mspec=$U/2; mtask bind 'close_on_merge: false'; mrun materializing-bind.sh
check "bind: a CLOSED spec is refused" '[ $rc -eq 1 ] && grep -q "is CLOSED, not OPEN" "$work/err"' "$(said)"
mspec=$U/9; mtask bind 'close_on_merge: false'; mrun materializing-bind.sh
check "bind: a spec the tracker does not hold is an ENVIRONMENT failure, with the reason" \
  '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: bind: could not read the spec" "$work/err" && grep -q "no such item" "$work/err"' "$(said)"
mspec=https://github.com/o/r/issues/1; mtask bind 'close_on_merge: false'; mrun materializing-bind.sh
check "bind: a GitHub URL is no ticket of the provider's tracker" '[ $rc -eq 1 ] && grep -q "not the full URL of the spec" "$work/err"' "$(said)"
mspec=$U/1
for kind in fail-unsupported fail-generic fail-environment; do
  for op in parse-ref read-state; do
    reset_state
    add_item 1 OPEN "" "the spec"
    mtask bind 'close_on_merge: false'
    fail_op "$op" "$kind"
    mrun materializing-bind.sh
    case $kind in
      fail-unsupported) want=$op; want2=TRACKER_PROVIDER ;;
      fail-generic) want="the tracker refused the call"; want2=$want ;;
      fail-environment) want="no credential for the tracker is set"; want2=$want ;;
    esac
    check "bind: $kind on $op fails with ENVIRONMENT, naming what the provider said" \
      '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: bind" "$work/err" && grep -qF "$want" "$work/err" && grep -qF "$want2" "$work/err"' "$(said)"
  done
done
reset_state
add_item 1 OPEN "" "the spec"
jq '(.[0].state) = "Active"' "$state/items.json" > "$state/t" && mv "$state/t" "$state/items.json"
mtask bind 'close_on_merge: false'
mrun materializing-bind.sh
check "bind: a state that is neither OPEN nor CLOSED fails, never reads as OPEN" '[ $rc -eq 1 ] && grep -q "Active" "$work/err"' "$(said)"
reset_state
add_item 1 OPEN "" "the spec"
TRACKER_PROVIDER="$work/bin/no-such-provider" mrun materializing-bind.sh
check "bind: a provider that cannot run is an ENVIRONMENT failure" '[ $rc -eq 1 ] && grep -q "ENVIRONMENT: .*TRACKER_PROVIDER names a command that cannot run" "$work/err"' "$(said)"
(cd "$mc" && PATH="$work/nogh" SPOOLWAY_TASK_FILE="$mtf" SPOOLWAY_SCRATCH="$ms" SPOOLWAY_REPO="$mc" bash "scripts/spoolway/materializing-bind.sh") > "$work/out" 2> "$work/err" < /dev/null; rc=$?
check "bind: with a provider, a PATH without gh runs" '[ $rc -eq 0 ]' "$(said)"
(cd "$mc" && unset TRACKER_PROVIDER; PATH="$work/nogh" SPOOLWAY_TASK_FILE="$mtf" SPOOLWAY_SCRATCH="$ms" SPOOLWAY_REPO="$mc" bash "scripts/spoolway/materializing-bind.sh") > "$work/out" 2> "$work/err" < /dev/null; rc=$?
check "bind: without a provider, a PATH without gh is the ENVIRONMENT failure it was" '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: gh and jq is not on PATH\|^ENVIRONMENT: gh and jq are not\|^ENVIRONMENT: gh" "$work/err"' "$(said)"

# backing: a reference is a path in the repository, an item of the tracker, or a bare #N in its container.
reset_state
add_item 7 OPEN "" "a backing issue"
rm -f "$ms"/recall*
cat > "$ms/recall.candidates.md" <<C
- a claim backed by a file | wiki: none | ref: src.txt
- a claim backed by an item URL | wiki: none | ref: $U/7
- a claim backed by a bare number | wiki: none | ref: #7
- a claim backed by the short form | wiki: none | ref: org/project#7
- a claim backed by nothing | wiki: none | ref: #404, missing.txt
- a claim backed by a missing item | wiki: none | ref: $U/404
C
mtask backing
mrun materializing-backing.sh
check "backing: a file, an item URL, a bare #N and the short form are admitted; the missing item and the missing file are dropped" \
  '[ $rc -eq 0 ] && grep -q "backing: 4 admitted, 2 dropped" "$work/out" && no_gh_issue' "$(said)"
check "backing: the bare number is asked of the container the provider resolved" 'grep -q "^tracker item-exists org/project#7 " "$CALLS"' "$(grep ^tracker "$CALLS")"
for kind in fail-unsupported fail-generic fail-environment; do
  rm -f "$ms"/recall.md "$ms"/recall.dropped.md
  fail_op resolve-container "$kind"
  mrun materializing-backing.sh
  check "backing: $kind on resolve-container is an ENVIRONMENT failure naming the provider's reason" \
    '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: backing" "$work/err"' "$(said)"
  rm -f "$state"/fail.*
  rm -f "$ms"/recall.md "$ms"/recall.dropped.md
  fail_op parse-ref "$kind"
  mrun materializing-backing.sh
  check "backing: $kind on parse-ref is an ENVIRONMENT failure naming the provider's reason" \
    '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: backing" "$work/err"' "$(said)"
  rm -f "$state"/fail.*
done
rm -f "$ms"/recall.md "$ms"/recall.dropped.md
fail_op item-exists fail-generic
mrun materializing-backing.sh
check "backing: a generic failure of item-exists is not the answer 'no such item': it fails the step" \
  '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: backing" "$work/err" && grep -q "the tracker refused the call" "$work/err"' "$(said)"
rm -f "$state"/fail.*
rm -f "$ms"/recall.md "$ms"/recall.dropped.md
fail_op item-exists fail-unsupported
mrun materializing-backing.sh
check "backing: a 69 on item-exists fails the step, naming the operation and TRACKER_PROVIDER" \
  '[ $rc -eq 1 ] && grep -q "item-exists" "$work/err" && grep -q "TRACKER_PROVIDER" "$work/err"' "$(said)"
rm -f "$state"/fail.*

# drafts: every ticket is an item of the provider's tracker, validated by parse-ref.
reset_state
rm -rf "$ms" "$mhome/pending"; mkdir -p "$ms/drafts"
mspec=$U/1
mdraft() { # mdraft <id> <n> <title> [extra]
  { printf -- '---\nid: %s\ntitle: %s\npipeline: developing\nbase: develop\nticket: %s/%s\n' "$1" "$3" "$U" "$2"
    [ -n "${4:-}" ] && printf '%s\n' "$4"; printf -- '---\nbody\n\n## Acceptance criteria\n- [ ] it works\n' ; } > "$ms/drafts/$1.md"
}
printf 'Approved by the owner.\n\n## 1. feat(shop): add a cart\n- project: shop\n- repos: shop\n- blocked by: none\n' > "$ms/breakdown.md"
printf -- '- %s/2 | draft: t-cart\n' "$U" > "$ms/tickets.md"
mdraft t-cart 2 'feat(shop): add a cart'
mtask drafts
mrun materializing-drafts.sh
check "drafts: a ticket URL of the provider's tracker passes parse-ref, and gh is asked nothing" '! grep -q "is not the full URL of an issue" "$ms/drafts.problems.md" 2> /dev/null && no_gh_issue' "$(said) $(cat "$ms/drafts.problems.md" 2> /dev/null)"
printf -- '- https://github.com/o/r/issues/2 | draft: none\n' > "$ms/tickets.md"
mrun materializing-drafts.sh
check "drafts: a GitHub URL is not the full URL of an issue of the provider's tracker" 'grep -q "is not the full URL of an issue" "$ms/drafts.problems.md"' "$(said) $(cat "$ms/drafts.problems.md" 2> /dev/null)"
printf -- '- %s/2 | draft: none\n' "$U" > "$ms/tickets.md"
mrun materializing-drafts.sh
check "drafts: draft: none is refused for a ticket in the container the provider resolved" 'grep -q "is a ticket of this project and has no draft task" "$ms/drafts.problems.md"' "$(said) $(cat "$ms/drafts.problems.md" 2> /dev/null)"
printf -- '- %s/2 | draft: t-cart\n' "$U" > "$ms/tickets.md"
for kind in fail-unsupported fail-generic fail-environment; do
  fail_op parse-ref "$kind"
  mrun materializing-drafts.sh
  check "drafts: $kind on parse-ref is an ENVIRONMENT failure, not a bad ticket" \
    '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: drafts" "$work/err" && [ ! -e "$mhome/pending/t-cart.md" ]' "$(said)"
  rm -f "$state"/fail.*
  fail_op resolve-container "$kind"
  mrun materializing-drafts.sh
  check "drafts: $kind on resolve-container with no MATERIALIZING_REPO is an ENVIRONMENT failure" \
    '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: drafts" "$work/err" && [ ! -e "$mhome/pending/t-cart.md" ]' "$(said)"
  rm -f "$state"/fail.*
done
printf 'MATERIALIZING_REPO=org/project\n' > "$COMPANION_ENV_FILE"
fail_op resolve-container fail-generic
: > "$CALLS"
mrun materializing-drafts.sh
check "drafts: MATERIALIZING_REPO names the container, so a refused resolve-container is never asked" \
  '! grep -q "^tracker resolve-container" "$CALLS" && ! grep -q "MATERIALIZING_REPO is unset" "$work/err"' "$(said)"
rm -f "$state"/fail.*
: > "$COMPANION_ENV_FILE"

# --- Review fixes: stderr of a success, label case, citers, doubled prefix -----------------------

# A provider's stderr on a success is its notice, not an error: tracker_error stays empty, so a
# caller that reads it after a negative answer does not mistake the notice for a failure.
cat > "$work/bin/noisy-provider" <<'FAKE'
#!/bin/sh
echo "notice: the token expires in 3 days" >&2
exec "$FAKE_TRACKER_REAL" "$@"
FAKE
chmod +x "$work/bin/noisy-provider"
export FAKE_TRACKER_REAL="$provider"
reset_state
add_item 1 OPEN "" "the spec"
TRACKER_PROVIDER="$work/bin/noisy-provider" modcall 'tracker_parse_ref https://github.com/o/r/issues/7; echo "rc=$? err=[$tracker_error]"'
check "a success leaves tracker_error empty, a provider's notice on stderr included" 'grep -qxF "rc=1 err=[]" "$work/out"' "$(said)"
check "a provider's notice on a success is shown on stderr, not dropped" 'grep -qF "notice: the token expires" "$work/err"' "$(said)"
mspec=https://github.com/o/r/issues/1
mtask bind 'close_on_merge: false'
TRACKER_PROVIDER="$work/bin/noisy-provider" mrun materializing-bind.sh
check "bind: a notice on parse-ref is not an ENVIRONMENT failure: a GitHub URL is still not the spec's URL" \
  '[ $rc -eq 1 ] && ! grep -q "^ENVIRONMENT" "$work/err" && grep -q "not the full URL of the spec" "$work/err"' "$(said)"
mspec=$U/1
printf -- '- https://github.com/o/r/issues/2 | draft: none\n' > "$ms/tickets.md"
mtask drafts
TRACKER_PROVIDER="$work/bin/noisy-provider" mrun materializing-drafts.sh
check "drafts: a notice on parse-ref is not an ENVIRONMENT failure: a GitHub URL is still a bad ticket" \
  '! grep -q "^ENVIRONMENT" "$work/err" && grep -q "is not the full URL of an issue" "$ms/drafts.problems.md"' "$(said)"
reset_state
merge_setup n1 https://github.com/o/r/issues/11
TRACKER_PROVIDER="$work/bin/noisy-provider" run_merge
check "merge: a notice on parse-ref is not a failed check: a GitHub URL is not a full issue URL" \
  '[ $rc -ne 0 ] && grep -q "is not a full issue URL" "$work/err" && ! grep -q "could not check the ticket" "$work/err"' "$(mrep)"

# Labels come back in the case the tracker kept: every decision on one compares without it.
for lbl in Wayfinder:Map Ready-For-Human; do
  reset_state
  merge_setup l1 "$U/11"
  add_item 11 OPEN "$lbl,keep-me" "$met"
  run_merge
  check "merge: a ticket labelled $lbl is never closed, whatever the case the tracker kept" \
    '[ $rc -eq 0 ] && ! closed 11 && [ "$(wc -l < "$MERGES")" -eq 1 ]' "$(mrep)"
done
reset_state
merge_setup l2 "$U/11"
add_item 11 OPEN "Spoolway:In-Progress,Needs-Triage,keep-me" "$met"
run_merge
check "merge: the queue-state labels are removed whatever their case, in the spelling the ticket carries" \
  '[ $rc -eq 0 ] && closed 11 && [ "$(item_field 11 ".labels | sort | join(\",\")")" = keep-me ] && grep -q "edit-labels $U/11 --remove Needs-Triage" "$CALLS"' "$(mrep) $(item_field 11 .labels)"
reset_state
merge_setup l3 "$U/11"
add_item 3 OPEN "Run-Report,Needs-Triage" "A report."
add_item 11 OPEN "" "$met"$'\nOrigin, from the weekly digest:\n- '"$U/3"$'\n'
run_merge
check "merge: a run report the tracker labelled Run-Report is one, and is closed" \
  '[ $rc -eq 0 ] && closed 3 && ! grep -q "is not labelled run-report" "$work/out"' "$(mrep)"
check "merge: the report keeps its run-report label, in the case it has" '[ "$(item_field 3 ".labels | sort | join(\",\")")" = Run-Report ]' "$(item_field 3 .labels)"

# The citers of an item: when the cited URL itself cannot be parsed, no filter can be built.
cat > "$work/bin/blind-provider" <<'FAKE'
#!/bin/sh
if [ "$1" = parse-ref ] && [ "$2" = "$FAKE_BLIND_URL" ]; then echo "the tracker lost its session" >&2; exit 1; fi
exec "$FAKE_TRACKER_REAL" "$@"
FAKE
chmod +x "$work/bin/blind-provider"
reset_state
add_item 3 OPEN "run-report" "A report."
add_item 11 OPEN "" $'Origin, from the weekly digest:\n- '"$U/3"$'\n'
FAKE_BLIND_URL="$U/3" TRACKER_PROVIDER="$work/bin/blind-provider" modcall "tracker_citers $U/3 org 'true'; echo \"rc=\$?\""
check "citers: a cited URL the provider cannot parse is 2 with nothing printed, not an empty other-container filter" \
  '[ "$(cat "$work/out")" = rc=2 ] && grep -q "the tracker lost its session" "$work/err"' "$(said)"
modcall "tracker_citers $U/3 org 'true'; echo \"rc=\$?\""
check "citers: with the cited URL parsed, the same candidate in the same container is left out as the cited item's own" \
  '[ "$(cat "$work/out")" = rc=0 ]' "$(said)"

# An ENVIRONMENT line of the provider is shown once, not behind the step's own prefix.
for op in parse-ref read-state; do
  reset_state
  add_item 1 OPEN "" "the spec"
  mspec=$U/1
  mtask bind 'close_on_merge: false'
  fail_op "$op" fail-environment
  mrun materializing-bind.sh
  check "bind: an ENVIRONMENT failure on $op carries the prefix once" \
    '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: bind" "$work/err" && ! grep -q "ENVIRONMENT:.*ENVIRONMENT:" "$work/err"' "$(said)"
  rm -f "$state"/fail.*
done
reset_state
add_item 7 OPEN "" "a backing issue"
printf -- '- a claim backed by an item URL | wiki: none | ref: %s/7\n' "$U" > "$ms/recall.candidates.md"
for op in parse-ref item-exists; do
  rm -f "$ms"/recall.md "$ms"/recall.dropped.md
  mtask backing
  fail_op "$op" fail-environment
  mrun materializing-backing.sh
  check "backing: an ENVIRONMENT failure on $op carries the prefix once" \
    '[ $rc -eq 1 ] && grep -q "^ENVIRONMENT: backing" "$work/err" && ! grep -q "ENVIRONMENT:.*ENVIRONMENT:" "$work/err"' "$(said)"
  rm -f "$state"/fail.*
done

# --- The end ------------------------------------------------------------------------------------

check "gh was never asked an issue route" 'no_gh_issue' "$(cat "$GH_ILLEGAL")"
check "no call reached a route or an operation without a fixture" '[ ! -s "$FAKE_GH_MISSES" ] && [ ! -s "$FAKE_TRACKER_MISSES" ]' "$(cat "$FAKE_GH_MISSES" "$FAKE_TRACKER_MISSES")"

[ "$failures" -eq 0 ] && { echo "all tracker provider checks passed"; exit 0; }
echo "$failures tracker provider check(s) failed"; exit 1
