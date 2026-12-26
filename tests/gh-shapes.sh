#!/usr/bin/env bash
# Compares the keys of what GitHub answers today with the keys of the answers tests/fake-gh.sh
# replays (tests/fixtures/gh/), so that a changed shape does not stay hidden behind the fixtures.
# Run by the `GitHub answer shapes` job of CI, never by the tests or the checks: it needs the network.
# It only reads, from objects of this public repository that are closed. Write answers are not
# checked, and no merge-async answer is, the 404 one included (CI's read-only token cannot read that
# route): tests/capture-gh-fixtures.sh captures them again.
#
# A key of a fixture that the live answer lacks, renamed ones included, fails it, naming the route
# and the key; a key GitHub added does not. Keys under a `null` or an empty list cannot be compared
# and are a warning. So is a missing `repository.permissions`: GitHub adds it for some readers
# only, so CI's token may not get what the capturing one did. When GitHub gives no answer (network, timeout, 5xx, rate limit) the read is
# retried, and then the script ends with a warning; any other error of `gh` fails it.
#
# Usage: tests/gh-shapes.sh (needs bash, gh, jq and timeout, with `gh` signed in)
#   GH_SHAPES_REPO     the repository read, default theTestTube/spoolway-companion
#   GH_SHAPES_DELAYS   the seconds waited before each retry, default "5 15 30"

set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
fixtures=$root/tests/fixtures/gh

# The closed objects read, chosen for what they hold. Another repository needs its own.
repo=${GH_SHAPES_REPO:-theTestTube/spoolway-companion}
pull=63                        # merged, closes an issue
pull_head=feat/companion-62-prompt
issue=72                       # labels and comments
parent=95                      # a sub-issue, and every timeline event of the fixture
list_label=enhancement         # closed issues carry it
read -r -a delays <<< "${GH_SHAPES_DELAYS-5 15 30}"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=0

# annotate <error|warning> <message>: a line CI shows on the run.
annotate() { printf '::%s::%s\n' "$1" "${2//$'\n'/ }"; }

# no_answer <exit status>: whether the last `gh` call got no answer from GitHub.
no_answer() {
  [ "$1" -eq 124 ] || grep -qiE \
    'HTTP (5[0-9][0-9]|408|429)|rate limit|error connecting to|dial tcp|no such host|connection (refused|reset)|network is unreachable|i/o timeout|TLS handshake|deadline exceeded|timeout awaiting|unexpected EOF|: EOF|invalid character .<.|Something went wrong while executing' \
    "$tmp/err"
}

# ask <route> <gh arguments>...: the answer, in $tmp/out. Retries while GitHub gives none, and ends
# the script when it never does: the reads left would get none either.
ask() {
  local route=$1 rc try=0
  shift
  while :; do
    rc=0
    timeout 60 gh "$@" < /dev/null > "$tmp/out" 2> "$tmp/err" || rc=$?
    if [ "$rc" -eq 0 ] && jq -e . "$tmp/out" > /dev/null 2>&1; then return 0; fi
    # A successful call without JSON is a broken answer, the same as none.
    [ "$rc" -eq 0 ] || no_answer "$rc" || {
      annotate error "$route: gh failed (exit $rc): $(cat "$tmp/err")"
      failed=1
      return 1
    }
    if [ "$try" -ge "${#delays[@]}" ]; then
      annotate warning "GitHub did not answer $route after $((try + 1)) tries, so its keys and those of the routes after it were not compared: $(cat "$tmp/err")"
      exit "$failed"
    fi
    sleep "${delays[$try]}"
    try=$((try + 1))
  done
}

# compare <fixture> <route>: the keys of the fixture against $tmp/out.
compare() {
  local fixture=$1 route=$2 report kind path
  report=$(jq -r --slurpfile live "$tmp/out" '
    def union($a; $b):
      if ($a | type) == "object" and ($b | type) == "object"
      then reduce ($b | keys_unsorted[]) as $k ($a; .[$k] = union(.[$k]; $b[$k]))
      elif ($a | type) == "array" and ($b | type) == "array" then $a + $b
      elif $a == null then $b
      else $a end;
    def merged: reduce .[] as $e (null; union(.; $e));
    def cmp($f; $l; $p):
      if ($f | type) == "object" then
        if $l == null then "unchecked\t\($p)"
        else ($f | keys_unsorted[]) as $k
          | if ($l | type) == "object" and ($l | has($k)) then cmp($f[$k]; $l[$k]; "\($p).\($k)")
            else "missing\t\($p).\($k)" end
        end
      elif ($f | type) == "array" and any($f[]; type == "object") then
        if $l == null or $l == [] then "unchecked\t\($p)[]"
        elif ($l | type) != "array" then "missing\t\($p)[]"
        # A timeline: each kind of event has keys of its own.
        elif all($f[]; has("event")) then
          if any($l[]; has("event")) | not then "missing\t\($p)[].event"
          else ($f | group_by(.event)[]) as $g
            | $g[0].event as $e
            | [$l[] | select(.event == $e)] as $m
            | if $m == [] then "unchecked\t\($p)[\($e)]" else cmp($g | merged; $m | merged; "\($p)[\($e)]") end
          end
        else cmp($f | merged; $l | merged; "\($p)[]") end
      else empty end;
    cmp(.stdout | fromjson; $live[0]; "")' "$fixtures/$fixture.json") || {
    annotate error "$route: the fixture $fixture.json and the answer could not be compared"
    failed=1
    return
  }
  while IFS=$'\t' read -r kind path; do
    path=${path#.}
    case "$kind" in
      missing)
        # Depends on who reads, not on the shape.
        if [[ $path == *repository.permissions ]]; then
          annotate warning "$route: GitHub did not give this token \`$path\`"
          continue
        fi
        annotate error "$route: the key \`$path\` of $fixture.json is missing from GitHub's answer"
        failed=1 ;;
      unchecked) annotate warning "$route: \`${path:-the answer}\` is empty here, so the keys under it were not compared" ;;
    esac
  done <<< "$report"
}

# check <fixture> <route> <gh arguments>...
check() {
  local fixture=$1 route=$2
  shift 2
  if ask "$route" "$@"; then compare "$fixture" "$route"; fi
}

# The `--json` fields the fixture was captured with: the ones the scripts may ask for.
fields() { jq -r '.command as $c | $c[($c | index("--json")) + 1]' "$fixtures/$1.json"; }

pr_url=https://github.com/$repo/pull/$pull
issue_url=https://github.com/$repo/issues/$issue

check repo-view "repo view" repo view "$repo" --json "$(fields repo-view)"
check label-list "label list" label list --repo "$repo" --search "$list_label" --limit 100 --json "$(fields label-list)"
check pr-view "pr view" pr view "$pr_url" --json "$(fields pr-view)"
check pr-view-closing "pr view" pr view "$pr_url" --json "$(fields pr-view-closing)"
check pr-list "pr list" pr list --repo "$repo" --head "$pull_head" --state merged --json "$(fields pr-list)"
check pr-checks "pr checks" pr checks "$pr_url" --json "$(fields pr-checks)"
check issue-view "issue view" issue view "$issue_url" --json "$(fields issue-view)"
check issue-list "issue list" issue list --repo "$repo" --state closed --label "$list_label" --limit 20 \
  --json "$(fields issue-list)"
check api-issue-comments "api GET issues/$issue/comments" api "repos/$repo/issues/$issue/comments?per_page=100"
check api-timeline "api GET issues/$parent/timeline" api "repos/$repo/issues/$parent/timeline?per_page=100"
check api-sub-issues "api GET issues/$parent/sub_issues" api "repos/$repo/issues/$parent/sub_issues?per_page=1"

[ "$failed" -eq 0 ] && echo "gh-shapes: no key of the fixtures is missing from GitHub's answers"
exit "$failed"
