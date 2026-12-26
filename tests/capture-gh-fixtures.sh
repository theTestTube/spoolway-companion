#!/usr/bin/env bash
# Captures the answers tests/fake-gh.sh replays, into tests/fixtures/gh/, from this public
# repository. Run by hand, never by CI: it needs the network and a `gh` that may push here.
#
# It works on things it makes itself and nothing else: a throwaway base branch cut from the default
# branch, two throwaway head branches and their pull requests against that base, and two throwaway
# issues. One read is not of its own making: the `closingIssuesReferences` of an existing pull
# request (CLOSING_PR, default 63), which GitHub fills only for a pull request against the default
# branch; only that field is read, and it holds numbers, ids and URLs, no text. No repository
# setting is changed and no label is created. On the way out, whatever happened, the pull requests
# and issues are closed and the branches deleted.
#
# A fixture is `{"command": [...], "exit": n, "stdout": ..., "stderr": ...}`, as `gh` answered.
# The `failed` answer of the asynchronous merge is asked for by merging a pull request with a
# conflict. When GitHub answers anything else, that answer is kept as
# `api-merge-async-conflict.json` and `api-merge-async-failed.json` is written by hand, marked
# `"unverified": true`.
#
# Usage: tests/capture-gh-fixtures.sh (needs bash, git, gh and jq)

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=$root/tests/fixtures/gh
cd "$root"

repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
default=$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name)
closing_pr=${CLOSING_PR:-63}
tag=gh-fixtures-$(date -u +%Y%m%d%H%M%S)
base=$tag-base clean=$tag-clean conflict=$tag-conflict
tmp=$(mktemp -d)
pulls=()
issues=()
branches=()
mkdir -p "$out"

cleanup() {
  local n b
  for n in "${pulls[@]}"; do
    gh pr close "$n" --repo "$repo" > /dev/null 2>&1 || true # a merged one is closed already
  done
  for n in "${issues[@]}"; do
    gh issue close "$n" --repo "$repo" --reason "not planned" > /dev/null 2>&1 || true
  done
  for b in "${branches[@]}"; do
    git push -q origin --delete "$b" || echo "capture: the branch $b was not deleted: delete it" >&2
  done
  rm -rf "$tmp"
}
trap cleanup EXIT

# capture <name> <command>...: runs the command and writes what it answered to <name>.json. Leaves
# `answer` (stdout) and `answer_exit`.
capture() {
  local name=$1 rc=0
  shift
  "$@" < /dev/null > "$tmp/stdout" 2> "$tmp/stderr" || rc=$?
  # The command is kept as its arguments, so that no line spells a verb right before an issue URL.
  jq -n --argjson exit "$rc" --rawfile stdout "$tmp/stdout" --rawfile stderr "$tmp/stderr" \
    '{command: $ARGS.positional, exit: $exit, stdout: $stdout, stderr: $stderr}' --args -- "$@" > "$out/$name.json"
  answer=$(cat "$tmp/stdout")
  answer_exit=$rc
  echo "capture: $name (exit $rc)"
}

# until_answer <jq test> <command>...: repeats the command until its output passes the test.
until_answer() {
  local filter=$1 i
  shift
  for ((i = 0; i < 60; i++)); do
    if "$@" < /dev/null 2> /dev/null | jq -e "$filter" > /dev/null 2>&1; then return 0; fi
    sleep 2
  done
  echo "capture: gave up waiting for \`$filter\` of: $*" >&2
  exit 1
}

# commit <parent> <line>: a commit on top of <parent> whose only change is the throwaway file.
commit() {
  local blob tree
  blob=$(printf '%s\n' "$2" | git hash-object -w --stdin)
  rm -f "$tmp/index"
  GIT_INDEX_FILE=$tmp/index git read-tree "$1"
  GIT_INDEX_FILE=$tmp/index git update-index --add --cacheinfo "100644,$blob,gh-fixtures.txt"
  tree=$(GIT_INDEX_FILE=$tmp/index git write-tree)
  git commit-tree "$tree" -p "$1" -m "chore: throwaway gh fixture capture"
}

push() { git push -q origin "$1:refs/heads/$2"; branches+=("$2"); }
number_of() { printf '%s\n' "$1" | grep -Eo '[0-9]+$' | tail -1; }

capture repo-view gh repo view --json nameWithOwner
capture label-list gh label list --repo "$repo" --search enhancement --limit 100 --json name

# --- Issues -----------------------------------------------------------------------------------

capture issue-create gh issue create --repo "$repo" --title "$tag: a throwaway issue" \
  --body $'A throwaway issue for capturing gh answers.\n\n## Acceptance criteria\n\n- [x] Nothing to do.'
report=$(number_of "$answer") report_url=$answer
issues+=("$report")
citer_url=$(gh issue create --repo "$repo" --title "$tag: a throwaway citer" --body $'A throwaway issue.\n\nOrigin:\n- '"$report_url")
citer=$(number_of "$citer_url")
issues+=("$citer")
gh issue edit "$report" --repo "$repo" --add-label enhancement > /dev/null
capture issue-comment gh issue comment "$report_url" --body "A throwaway comment."
citer_id=$(gh api "repos/$repo/issues/$citer" --jq .id)
gh api --method POST "repos/$repo/issues/$report/sub_issues" -F sub_issue_id="$citer_id" > /dev/null

fields=state,stateReason,labels,body,comments,title,url,createdAt
capture issue-view gh issue view "$report_url" --json "$fields"
capture api-issue-comments gh api "repos/$repo/issues/$report/comments" --paginate
until_answer 'any(.[]; .event == "cross-referenced")' gh api "repos/$repo/issues/$report/timeline" --paginate
capture api-timeline gh api "repos/$repo/issues/$report/timeline" --paginate
until_answer 'length > 0' gh api "repos/$repo/issues/$report/sub_issues?per_page=1"
capture api-sub-issues gh api "repos/$repo/issues/$report/sub_issues?per_page=1"
list=(gh issue list --repo "$repo" --state open --limit 100 --search "$tag in:title sort:created-desc" --json "url,title,number,labels,createdAt,stateReason")
until_answer 'length == 2' "${list[@]}"
capture issue-list "${list[@]}"
capture issue-edit gh issue edit "$report_url" --remove-label enhancement
capture issue-close gh issue close "$report_url" --reason completed --comment "A throwaway close."

# The failures: an issue, a repository and a pull request that do not exist.
missing=999999999
capture issue-view-failed gh issue view "https://github.com/$repo/issues/$missing" --json "$fields"
capture issue-close-failed gh issue close "https://github.com/$repo/issues/$missing" --reason completed
capture issue-list-failed gh issue list --repo "$repo-$tag" --state open --json url
capture api-failed gh api "repos/$repo/issues/$missing/timeline" --paginate
capture pr-view-failed gh pr view "https://github.com/$repo/pull/$missing" --json state

# --- Pull requests ------------------------------------------------------------------------------

git fetch -q origin "$default"
root_commit=$(commit FETCH_HEAD base)
push "$root_commit" "$base"
clean_commit=$(commit "$root_commit" clean)
push "$clean_commit" "$clean"
conflict_commit=$(commit "$root_commit" conflict)
push "$conflict_commit" "$conflict"

body="A throwaway pull request for capturing gh answers. It is not for review."
clean_url=$(gh pr create --repo "$repo" --base "$base" --head "$clean" --title "test: $tag clean" --body "$body")
clean_n=$(number_of "$clean_url")
pulls+=("$clean_n")
conflict_url=$(gh pr create --repo "$repo" --base "$base" --head "$conflict" --title "test: $tag conflict" --body "$body")
conflict_n=$(number_of "$conflict_url")
pulls+=("$conflict_n")

capture pr-checks-none gh pr checks "$conflict_url" --json name,bucket,link
gh api --method POST "repos/$repo/statuses/$clean_commit" -f state=success -f context=fixture-check \
  -f target_url="https://github.com/$repo" > /dev/null
until_answer 'length > 0' gh pr checks "$clean_url" --json name,bucket,link
capture pr-checks gh pr checks "$clean_url" --json name,bucket,link
capture pr-list gh pr list --repo "$repo" --head "$clean" --state open --json url

view=headRefOid,mergeable,mergeStateStatus,state,isDraft,mergedAt,mergeCommit,closingIssuesReferences
until_answer '.mergeable != "UNKNOWN"' gh pr view "$clean_url" --json "$view"

capture api-merge-async-submit gh api --method PUT "repos/$repo/pulls/$clean_n/merge-async" \
  -f merge_method=merge -f sha="$clean_commit"
uuid=$(printf '%s' "$answer" | jq -r '.details.uuid // .uuid // empty')
[ -n "$uuid" ] || { echo "capture: the merge submit answered without a uuid: $answer" >&2; exit 1; }
rm -f "$out/api-merge-async-pending.json"
for ((i = 0; i < 60; i++)); do
  capture api-merge-async-merged gh api "repos/$repo/pulls/$clean_n/merge-async/$uuid"
  status=$(printf '%s' "$answer" | jq -r '.status // empty')
  [ "$status" != pending ] || cp "$out/api-merge-async-merged.json" "$out/api-merge-async-pending.json"
  [ "$status" = merged ] && break
  [ "$status" = failed ] && break
  sleep 1
done
[ "$status" = merged ] || { echo "capture: the clean merge answered \`$status\`" >&2; exit 1; }
# A merge that was done at the first read leaves no `pending` poll: the submit's answer is one.
[ -f "$out/api-merge-async-pending.json" ] || cp "$out/api-merge-async-submit.json" "$out/api-merge-async-pending.json"
until_answer '.state == "MERGED"' gh pr view "$clean_url" --json "$view"
capture pr-view gh pr view "$clean_url" --json "$view"
capture pr-view-closing gh pr view "$closing_pr" --repo "$repo" --json closingIssuesReferences
printf '%s' "$answer" | jq -e '.closingIssuesReferences | length > 0' > /dev/null \
  || { echo "capture: pull request $closing_pr closes no issue: set CLOSING_PR" >&2; exit 1; }

capture api-merge-async-404 gh api "repos/$repo/pulls/$clean_n/merge-async/00000000-0000-0000-0000-000000000000"

# The `failed` answer: a merge of the pull request the clean one now conflicts with.
until_answer '.mergeable == "CONFLICTING"' gh pr view "$conflict_url" --json mergeable
rm -f "$out/api-merge-async-conflict.json"
capture api-merge-async-conflict gh api --method PUT "repos/$repo/pulls/$conflict_n/merge-async" \
  -f merge_method=merge -f sha="$conflict_commit"
uuid=$(printf '%s' "$answer" | jq -r '.details.uuid // .uuid // empty' 2> /dev/null || true)
status=
if [ -n "$uuid" ]; then
  for ((i = 0; i < 60; i++)); do
    capture api-merge-async-conflict gh api "repos/$repo/pulls/$conflict_n/merge-async/$uuid"
    status=$(printf '%s' "$answer" | jq -r '.status // empty')
    [ "$status" != pending ] && break
    sleep 1
  done
fi
if [ "$status" = failed ]; then
  mv "$out/api-merge-async-conflict.json" "$out/api-merge-async-failed.json"
else
  echo "capture: the conflict merge did not answer \`failed\`: writing that fixture by hand, UNVERIFIED" >&2
  jq -n '{command: [], note: "written by hand, never answered by GitHub", unverified: true, exit: 0,
    stdout: ({status: "failed", details: {message: "Pull Request is not mergeable"}} | tojson), stderr: ""}' \
    > "$out/api-merge-async-failed.json"
fi
echo "capture: done"
