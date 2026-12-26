#!/usr/bin/env bash
# Tests tests/gh-shapes.sh, the CI job that compares GitHub's live answers with the fixtures, against
# a stub `gh` that answers with the fixtures themselves, tampered with per case, and the job that runs
# it in .github/workflows/ci.yml. Nothing reaches GitHub or the network.
# Usage: tests/gh-shapes.test.sh (needs bash, awk, jq and timeout)

set -u

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() { # <name> <condition> [<detail>]
  if eval "$2"; then
    echo "ok   $1"
  else
    echo "FAIL $1${3:+: $3}"
    failures=$((failures + 1))
  fi
}

# The stub serves $ANSWERS/<fixture>.json, a copy of the fixture a case may change, by the call.
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "repo view "*) name=repo-view ;;
  "pr view "*"--json closingIssuesReferences") name=pr-view-closing ;;
  "pr view "*) name=pr-view ;;
  "pr list "*) name=pr-list ;;
  "pr checks "*) name=pr-checks ;;
  "issue view "*) name=issue-view ;;
  "issue list "*) name=issue-list ;;
  "label list "*) name=label-list ;;
  "api "*/comments*) name=api-issue-comments ;;
  "api "*/timeline*) name=api-timeline ;;
  "api "*/sub_issues*) name=api-sub-issues ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 97 ;;
esac
echo "$name" >> "$CALLS"
jq -j .stdout "$ANSWERS/$name.json"
jq -j .stderr "$ANSWERS/$name.json" >&2
exit "$(jq -r .exit "$ANSWERS/$name.json")"
STUB
chmod +x "$work/bin/gh"

reset() {
  rm -rf "$work/answers"
  cp -r "$repo/tests/fixtures/gh" "$work/answers"
  : > "$work/calls"
}

# body <fixture> <jq filter>: changes the body of one answer.
body() {
  jq '.stdout |= (fromjson | '"$2"' | tojson)' "$work/answers/$1.json" > "$work/tmp" \
    && mv "$work/tmp" "$work/answers/$1.json"
}

# fails <fixture> <stderr>: that read fails with nothing on stdout.
fails() {
  jq -n --arg e "$2" '{exit: 1, stdout: "", stderr: $e}' > "$work/answers/$1.json"
}

run() {
  out=$(PATH=$work/bin:$PATH ANSWERS=$work/answers CALLS=$work/calls GH_SHAPES_DELAYS="0 0" \
    "$repo/tests/gh-shapes.sh" 2>&1 < /dev/null)
  rc=$?
}

calls_of() { grep -cxF -- "$1" "$work/calls"; }

reset; run
check "the fixtures' own answers pass" '[ "$rc" -eq 0 ]' "$out"
check "with no warning or error" '! grep -q "^::" <<< "$out"' "$out"
unread=
for f in "$repo"/tests/fixtures/gh/{repo-view,label-list,pr-view,pr-view-closing,pr-list,pr-checks,issue-view,issue-list,api-issue-comments,api-timeline,api-sub-issues}.json; do
  name=$(basename "$f" .json)
  grep -qxF "$name" "$work/calls" || unread="$unread $name"
done
check "every read route is compared" '[ -z "$unread" ]' "$unread"

reset; body pr-view 'del(.mergedAt)'; run
check "a missing key fails" '[ "$rc" -eq 1 ]' "$out"
check "naming the route and the key" 'grep -qF "::error::pr view: the key \`mergedAt\`" <<< "$out"' "$out"

reset; body pr-view '.mergeCommit |= {sha: .oid}'; run
check "a renamed nested key fails" '[ "$rc" -eq 1 ] && grep -qF "\`mergeCommit.oid\`" <<< "$out"' "$out"

reset; body api-timeline 'map(if .event == "cross-referenced" then del(.source.issue.html_url) else . end)'; run
check "a key one kind of event lost fails" \
  '[ "$rc" -eq 1 ] && grep -qF "timeline: the key \`[cross-referenced].source.issue.html_url\`" <<< "$out"' "$out"

reset; body api-timeline 'map(del(.event))'; run
check "a renamed event key fails" '[ "$rc" -eq 1 ] && grep -qF "\`[].event\`" <<< "$out"' "$out"

reset; body pr-view '.added = 1'; body api-sub-issues 'map(.added = {})'; run
check "a key GitHub added passes" '[ "$rc" -eq 0 ]' "$out"

reset; body api-sub-issues 'map(del(.repository.permissions))'; run
check "a key only some readers get is a warning" \
  '[ "$rc" -eq 0 ] && grep -qF "::warning::api GET issues/95/sub_issues: GitHub did not give this token" <<< "$out"' "$out"

reset; body issue-view '.labels = []'; run
check "an empty list is a warning, not a failure" \
  '[ "$rc" -eq 0 ] && grep -qF "::warning::issue view: \`labels[]\`" <<< "$out"' "$out"

reset; fails issue-view 'Unknown JSON field: "stateReason"'; run
check "a --json field gh no longer knows fails" \
  '[ "$rc" -eq 1 ] && grep -qF "::error::issue view:" <<< "$out" && grep -qF stateReason <<< "$out"' "$out"
check "and is not retried" '[ "$(calls_of issue-view)" -eq 1 ]'

reset; fails api-timeline 'gh: Not Found (HTTP 404)'; run
check "a known object GitHub does not find fails" '[ "$rc" -eq 1 ]' "$out"

for answer in 'HTTP 502: 502 Bad Gateway (https://api.github.com/graphql)' \
  'error connecting to api.github.com' 'gh: API rate limit exceeded (HTTP 403)'; do
  reset; fails pr-view "$answer"; run
  check "no answer ($answer) ends green" '[ "$rc" -eq 0 ]' "$out"
  check "with a warning naming the route" 'grep -qF "::warning::GitHub did not answer pr view after 3 tries" <<< "$out"' "$out"
  check "after the retries" '[ "$(calls_of pr-view)" -eq 3 ]' "$(calls_of pr-view) calls"
  check "and no later read" '[ "$(calls_of issue-view)" -eq 0 ]'
done

reset; body repo-view 'del(.nameWithOwner)'; fails pr-view 'HTTP 503'; run
check "a key missing before the outage still fails" '[ "$rc" -eq 1 ]' "$out"

# --- The job ----------------------------------------------------------------------------------

ci=$repo/.github/workflows/ci.yml
job=$(awk '/^  github-shapes:$/ { on = 1; next } on && /^  [^ #]/ { exit } on' "$ci")
check "ci.yml has the job" '[ -n "$job" ]'
check "it runs the script" 'grep -qF "run: tests/gh-shapes.sh" <<< "$job"'
check "its token only reads" \
  'grep -qE "^    permissions:$" <<< "$job" && ! grep -qE "^      [a-z-]+: write" <<< "$job"'
check "it cannot hide a failure" '! grep -q "continue-on-error" <<< "$job"'
check "the checks step does not run it" '! grep -q "gh-shapes" "$repo/scripts/spoolway/checks.sh"'
check "the Gates job does not run it" \
  '! awk "/^  gates:\$/ { on = 1; next } on && /^  [^ #]/ { exit } on" "$ci" | grep -q "gh-shapes"'

echo
if [ "$failures" -eq 0 ]; then echo "gh-shapes: all passed"; else echo "gh-shapes: $failures failed"; fi
[ "$failures" -eq 0 ]
