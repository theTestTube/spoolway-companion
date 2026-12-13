#!/usr/bin/env bash
# Offline test for the shipped `merge` step, claude-plugin/spoolway/types/scripts/spoolway/
# merge.sh, with a fake `gh` that answers from files and a fake `spoolway` that records the block
# it was handed, in repositories made here. Nothing reaches GitHub or the network.
#
# It also proves the route the design rests on: a command step that calls `spoolway report
# --block` and exits non-zero while it carries an `on_fail` blocks the task; it does not route on
# `on_fail`. That proof runs the real `spoolway` binary and a real dispatcher, in a throwaway
# project, and kills the dispatcher as soon as the task is blocked.
#
# Usage: tests/spoolway-merge.test.sh (needs bash, git, jq and spoolway)

set -u

unset "${!SPOOLWAY_@}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

exit_repo="$(cd "$(dirname "$0")/.." && pwd)"
shipped="$exit_repo/claude-plugin/spoolway/types/scripts/spoolway"
close_word=close # built at runtime: this file must not write a closing keyword before an issue itself
work="$(mktemp -d)"
trap 'rm -rf "$work"; [ -n "${dispatch_pid:-}" ] && kill "$dispatch_pid" 2> /dev/null' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# --- The fake tools ---------------------------------------------------------------------------

mkdir -p "$work/bin"
cat > "$work/bin/spoolway" <<'FAKE'
#!/bin/sh
echo "spoolway $*" >> "$CALLS"
case "$1 $2" in
  "report --block" | "report "*"--block"*)
    while [ $# -gt 0 ]; do
      [ "$1" = -m ] && { printf '%s\n' "$2" >> "$REPORTS"; shift; }
      shift
    done ;;
esac
exit 0
FAKE

cat > "$work/bin/gh" <<'FAKE'
#!/bin/sh
# A `gh` that reads and writes files under $STATE. A pull request's URL is its key.
echo "gh $* (in $PWD)" >> "$CALLS"
key() { printf '%s' "$1" | tr '/:' '__'; }
apply() { if [ -n "$jqexpr" ]; then printf '%s' "$1" | jq -r "$jqexpr"; else printf '%s\n' "$1"; fi; }

# `gh api` for the asynchronous merge endpoint: a PUT answers a uuid, the GET poll answers the
# outcome, `{"status":...,"details":{"message":...}}`. By default the poll merges the pull request
# and answers `merged`. `<key>.fail` makes it answer `failed` (that shape is not verified against
# GitHub); `<key>.status` makes it answer that status, `404` as GitHub answers an unknown uuid (the
# body on stdout, the error on stderr, exit 1), leaving the pull request as it is unless
# `<key>.lands` says it merged all the same. The sha the PUT carried is recorded in $MERGES, one "<url> <sha>" line per attempt.
if [ "$1" = api ]; then
  shift
  path= sha= jqexpr=
  while [ $# -gt 0 ]; do
    case "$1" in
      --method | -X) shift 2 ;;
      -f) case "$2" in sha=*) sha=${2#sha=} ;; esac; shift 2 ;;
      --jq) jqexpr=$2; shift 2 ;;
      -*) shift ;;
      *) [ -z "$path" ] && path=$1; shift ;;
    esac
  done
  case "$path" in
    repos/*/pulls/*/merge-async)
      rest=${path#repos/}; repo=${rest%%/pulls/*}; n=${rest#*/pulls/}; n=${n%%/*}
      url=https://github.com/$repo/pull/$n
      printf '%s %s\n' "$url" "$sha" >> "$MERGES"
      apply "{\"status\":\"pending\",\"details\":{\"uuid\":\"u-$n\"}}" ;;
    repos/*/pulls/*/merge-async/*)
      rest=${path#repos/}; repo=${rest%%/pulls/*}; n=${rest#*/pulls/}; n=${n%%/*}
      url=https://github.com/$repo/pull/$n
      m=$STATE/$(key "$url")
      land() { if [ -f "$m.pr" ]; then jq '.state = "MERGED"' "$m.pr" > "$m.tmp" && mv "$m.tmp" "$m.pr"; fi; }
      if [ -f "$m.fail" ]; then
        apply "{\"status\":\"failed\",\"details\":{\"message\":\"$(cat "$m.fail")\"}}"
      elif [ -f "$m.status" ]; then
        [ -f "$m.lands" ] && land
        status=$(cat "$m.status")
        if [ "$status" = 404 ]; then
          printf '%s' '{"message":"Not Found","documentation_url":"https://docs.github.com/rest/pulls/pulls#get-the-result-of-an-asynchronous-merge","status":"404"}'
          echo 'gh: Not Found (HTTP 404)' >&2
          exit 1
        fi
        apply "{\"status\":\"$status\",\"details\":{\"uuid\":\"u-$n\"}}"
      else
        land
        apply '{"status":"merged","details":{"message":"Pull request was merged.","sha":"0123456789abcdef0123456789abcdef01234567"}}'
      fi ;;
    repos/*/issues/*/timeline)
      rest=${path#repos/}; repo=${rest%%/issues/*}; n=${rest#*/issues/}; n=${n%%/*}
      k=$STATE/$(key "https://github.com/$repo/issues/$n").timeline
      if [ -f "$k" ]; then apply "$(cat "$k")"; else apply '[]'; fi ;;
    repos/*/issues/*/sub_issues*)
      rest=${path#repos/}; repo=${rest%%/issues/*}; n=${rest#*/issues/}; n=${n%%/*}
      k=$STATE/$(key "https://github.com/$repo/issues/$n").subs
      if [ -f "$STATE/api-fail" ]; then echo "gh: HTTP 502" >&2; exit 1; fi
      if [ -f "$k" ]; then apply "$(cat "$k")"; else apply '[]'; fi ;;
    *) apply '{}' ;;
  esac
  exit 0
fi

sub="$1 $2"
shift 2
case "$sub" in
  "pr list")
    head= want=open
    while [ $# -gt 0 ]; do
      case "$1" in
        --head) head=$2; shift 2 ;;
        --state) want=$2; shift 2 ;;
        --json | --jq) shift 2 ;;
        *) shift ;;
      esac
    done
    dir=$(printf '%s' "$PWD" | tr '/:' '__')
    branch=$(printf '%s' "$head" | tr '/' '-')
    [ -f "$STATE/pr-$dir-$want-$branch" ] && cat "$STATE/pr-$dir-$want-$branch"
    exit 0 ;;
  "pr view")
    url=$1; shift
    fields= jqexpr=
    while [ $# -gt 0 ]; do
      case "$1" in
        --json) fields=$2; shift 2 ;;
        --jq) jqexpr=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    k=$STATE/$(key "$url")
    case "$fields" in
      *closingIssuesReferences*)
        if [ -f "$k.closing" ]; then apply "$(cat "$k.closing")"; else apply '{"closingIssuesReferences":[]}'; fi ;;
      *headRefOid*)
        if [ -f "$k.pr" ]; then apply "$(cat "$k.pr")"; else apply '{}'; fi ;;
      *state*)
        if [ -f "$k.pr" ]; then apply "$(cat "$k.pr")"; fi ;;
      *) apply '{}' ;;
    esac
    exit 0 ;;
  "pr checks")
    url=$1; shift
    while [ $# -gt 0 ]; do case "$1" in --json | --jq) shift 2 ;; *) shift ;; esac; done
    k=$STATE/$(key "$url")
    if [ -f "$k.checks" ]; then cat "$k.checks"; else echo '[]'; fi
    exit 0 ;;
  "issue view")
    url=$1; shift
    fields= jqexpr=
    while [ $# -gt 0 ]; do
      case "$1" in
        --json) fields=$2; shift 2 ;;
        --jq) jqexpr=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    k=$STATE/$(key "$url").issue
    [ -f "$STATE/$(key "$url").unreadable" ] && exit 1
    if [ -f "$k" ]; then apply "$(cat "$k")"; else apply '{"state":"OPEN","labels":[],"body":""}'; fi
    exit 0 ;;
  "issue comment")
    url=$1; k=$STATE/$(key "$url").comments
    while [ $# -gt 0 ]; do [ "$1" = --body ] && { printf '%s\n' "$2" >> "$k"; shift; }; shift; done
    exit 0 ;;
  "issue close")
    url=$1; k=$STATE/$(key "$url").issue
    [ -f "$STATE/$(key "$url").closefail" ] && exit 1
    if [ -f "$k" ]; then jq '.state = "CLOSED"' "$k" > "$k.tmp" && mv "$k.tmp" "$k"; fi
    exit 0 ;;
  "issue edit")
    exit 0 ;;
  "repo view")
    jqexpr=
    while [ $# -gt 0 ]; do case "$1" in --json) shift 2 ;; --jq) jqexpr=$2; shift 2 ;; *) shift ;; esac; done
    if [ -f "$PWD/.repo" ]; then apply "$(printf '{"nameWithOwner":"%s"}' "$(cat "$PWD/.repo")")"; else apply '{"nameWithOwner":"o/app"}'; fi
    exit 0 ;;
  *)
    exit 0 ;;
  esac
esac
FAKE
chmod +x "$work/bin/spoolway" "$work/bin/gh"

# --- Fixtures ---------------------------------------------------------------------------------

STATE="$work/state" CALLS="$work/calls" REPORTS="$work/reports" MERGES="$work/merges"
export STATE CALLS REPORTS MERGES

reset_state() {
  rm -rf "$STATE" "$CALLS" "$REPORTS" "$MERGES"
  mkdir -p "$STATE"
  : > "$CALLS"; : > "$REPORTS"; : > "$MERGES"
}

urlkey() { printf '%s' "$1" | tr '/:' '__'; }

# pr_json <url> <head> [<mergeable>] [<state>] [<draft>]
pr_json() {
  local url=$1 head=$2 mergeable=${3:-MERGEABLE} state=${4:-OPEN} draft=${5:-false}
  jq -n --arg h "$head" --arg m "$mergeable" --arg s "$state" --argjson d "$draft" \
    '{headRefOid: $h, mergeable: $m,
      mergeStateStatus: (if $m == "CONFLICTING" then "DIRTY" else "CLEAN" end),
      state: $s, isDraft: $d}' > "$STATE/$(urlkey "$url").pr"
}

# pr_checks <url> <json>
pr_checks() { printf '%s\n' "$2" > "$STATE/$(urlkey "$1").checks"; }

# pr_closing <url> <owner/repo#n>...: what GitHub parsed as the body's closing references.
pr_closing() {
  local url=$1 ref json='{"closingIssuesReferences":[' first=1 repo n
  shift
  for ref in "$@"; do
    repo=${ref%#*}; n=${ref##*#}
    [ "$first" = 1 ] || json+=','
    json+=$(printf '{"number":%s,"repository":{"nameWithOwner":"%s"}}' "$n" "$repo")
    first=0
  done
  printf '%s]}\n' "$json" > "$STATE/$(urlkey "$url").closing"
}

# pr_open <dir> <branch> <url>: the open pull request `gh pr list --head` finds there. The marker
# lives under $STATE, keyed by the directory, so it never dirties the checkout `pins.sh` reads.
pr_open() {
  ( cd "$1" && printf '%s' "$3" > "$STATE/pr-$(printf '%s' "$PWD" | tr '/:' '__')-open-$(printf '%s' "$2" | tr '/' '-')" )
}

# pr_fail <url> <reason>: the merge request answers `failed` with that reason.
pr_fail() { printf '%s' "$2" > "$STATE/$(urlkey "$1").fail"; }

# pr_merged <dir> <branch> <url>: the merged pull request `gh pr list --head` finds there.
pr_merged() {
  ( cd "$1" && printf '%s' "$3" > "$STATE/pr-$(printf '%s' "$PWD" | tr '/:' '__')-merged-$(printf '%s' "$2" | tr '/' '-')" )
}

# pr_status <url> <status> [lands]: the merge request answers that status; with `lands` the pull
# request reads MERGED all the same.
pr_status() {
  printf '%s' "$2" > "$STATE/$(urlkey "$1").status"
  [ -z "${3:-}" ] || : > "$STATE/$(urlkey "$1").lands"
}

# issue_json <url> <state> <labels comma> <body> [<comment body>...]
issue_json() {
  local url=$1 state=$2 labels=$3 body=$4
  shift 4
  jq -n --arg s "$state" --arg labels "$labels" --arg body "$body" '$ARGS.positional as $c |
    {state: $s, labels: ($labels | split(",") | map(select(. != "")) | map({name: .})), body: $body,
     comments: ($c | map({body: .}))}' --args "$@" \
    > "$STATE/$(urlkey "$url").issue"
}

# timeline <report url> <source issue url>...: the issues GitHub lists as cross-referencing it.
timeline() {
  local url=$1 src out='[' first=1
  shift
  for src in "$@"; do
    [ "$first" = 1 ] || out+=','
    out+=$(jq -nc --arg u "$src" '{event: "cross-referenced", source: {type: "issue", issue: {html_url: $u}}}')
    first=0
  done
  printf '%s]\n' "$out" > "$STATE/$(urlkey "$url").timeline"
}

# issue_subs <url> <count>: the ticket has that many sub-issues, the way a spec has its tickets.
issue_subs() { jq -n --argjson n "$2" '[range($n) | {number: (. + 100)}]' > "$STATE/$(urlkey "$1").subs"; }

# new_repo <dir>: a checkout on `develop` with a bare origin beside it and one commit.
new_repo() {
  local dir=$1
  mkdir -p "$dir"
  git init -q -b develop "$dir"
  printf 'base\n' > "$dir/file.txt"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "chore: init"
  git init -q --bare "$dir.git"
  git -C "$dir" remote add origin "$dir.git"
  git -C "$dir" push -q origin develop
}

# setup <name>: a project rooted at $work/<name>, with $app the main checkout, $home the task
# home, and the shipped scripts. Sets app, home, task, scratch.
setup() {
  local name=$1 root="$work/$1"
  rm -rf "$root"
  app="$root/app" home="$root/home" task="$root/home/queue/t1.md" scratch="$root/home/scratch/t1"
  new_repo "$app"
  mkdir -p "$app/scripts/spoolway" "$home/queue" "$home/archive" "$scratch" "$app/.spoolway"
  cp "$shipped/merge.sh" "$shipped/lib.sh" "$shipped/tracker.sh" "$shipped/pins.sh" "$app/scripts/spoolway/"
  printf 'EXTRA_WORKTREE_ROOT=%s/wt\n' "$root" > "$app/.spoolway/companion.env"
  printf 'o/app' > "$app/.repo"
  git -C "$app" add -A
  git -C "$app" commit -q -m "chore: scripts"
  reset_state
}

# app_commit <message> [<file>]: commit on the current main-checkout branch.
app_commit() {
  local msg=$1 file=${2:-file.txt}
  printf '%s\n' "$msg" >> "$app/$file"
  git -C "$app" add -A
  git -C "$app" commit -q -m "$msg"
}

# make_task <stage> <id> [<frontmatter line>...]: a Developing task document in the queue.
make_task() {
  local stage=$1 id=$2 file line
  shift 2
  file="$home/queue/$id.md"
  {
    printf -- '---\nid: %s\nstage: %s\ntitle: %s\npipeline: developing\nbase: develop\ngroup: g\n' \
      "$id" "$stage" "'feat: a change'"
    for line in "$@"; do printf '%s\n' "$line"; done
    printf -- '---\n\nPart of #1.\n'
  } > "$file"
  [ "$id" = t1 ] && task=$file
}

# run_merge: merge.sh in the main checkout, as a command step runs it.
run_merge() {
  (cd "$app" && PATH="$work/bin:$PATH" SPOOLWAY_TASK_FILE="$task" SPOOLWAY_TASK=t1 \
    SPOOLWAY_SCRATCH="$scratch" CI_WAIT_SECONDS="${WAIT:-0}" CI_POLL_SECONDS=0 \
    ISSUE_WAIT_SECONDS=0 ISSUE_POLL_SECONDS=0 MERGE_WAIT_SECONDS=0 MERGE_POLL_SECONDS=0 \
    bash scripts/spoolway/merge.sh "$@") > "$work/out" 2> "$work/err"
  rc=$?
}

# run_pin: pins.sh pin in the main checkout, as the `repin` step runs it.
run_pin() {
  (cd "$app" && PATH="$work/bin:$PATH" SPOOLWAY_TASK_FILE="$task" SPOOLWAY_TASK=t1 \
    SPOOLWAY_SCRATCH="$scratch" bash scripts/spoolway/pins.sh pin) > "$work/out" 2> "$work/err"
  rc=$?
}

app_head() { git -C "$app" rev-parse HEAD; }

# --- 1. A clean single-repository merge and close ----------------------------------------------

setup clean
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
make_task merge t1 "ticket: https://github.com/o/app/issues/11"
issue_json https://github.com/o/app/issues/11 OPEN "spoolway:in-progress,needs-triage,keep-me" "Criterion met."
url=https://github.com/o/app/pull/5
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/1"}]'
run_merge
check "a clean merge passes" '[ $rc -eq 0 ]' "rc=$rc $(cat "$work/out" "$work/err")"
check "the merge is one merge-async on the head just read" \
  '[ "$(sed -n 1p "$MERGES")" = "$url $(app_head)" ] && [ "$(wc -l < "$MERGES")" -eq 1 ]' "$(cat "$MERGES")"
check "the ticket is closed completed with a comment naming the pull request" \
  'grep -q "gh issue $close_word https://github.com/o/app/issues/11 --reason completed" "$CALLS" && grep -qF "$url" "$STATE/$(urlkey https://github.com/o/app/issues/11).comments"' "$(cat "$CALLS")"
check "the queue-state labels are removed and no other label is" \
  'grep -q -- "--remove-label spoolway:in-progress" "$CALLS" && grep -q -- "--remove-label needs-triage" "$CALLS" && ! grep -q "remove-label keep-me" "$CALLS"' "$(cat "$CALLS")"
check "no pull request merges before the pre-flight" \
  '[ -z "$(cat "$REPORTS")" ]' "reports: $(cat "$REPORTS")"

# --- 2. A multi-repo chain merges bottom-up ----------------------------------------------------

setup chain
root="$work/chain"
new_repo "$root/lib"
printf 'o/lib' > "$root/lib/.repo"
for id in dep t1; do
  git -C "$root/lib" worktree add -q -b task/$id "$root/wt/lib/task-$id" develop
  printf '%s\n' "$id" >> "$root/wt/lib/task-$id/lib.txt"
  git -C "$root/wt/lib/task-$id" add -A
  git -C "$root/wt/lib/task-$id" commit -q -m "feat: $id"
done
printf 'EXTRA_REPOS="lib"\nEXTRA_WORKTREE_ROOT=%s/wt\n' "$root" > "$app/.spoolway/companion.env"
make_task merge dep "repos: [app, lib]"
make_task merge t1 "repos: [app, lib]" "depends_on: [dep]"
git -C "$app" checkout -q -b task/t1
app_commit "feat: top app"
depurl=https://github.com/o/lib/pull/2
printf 'o/lib' > "$root/wt/lib/task-dep/.repo"
pr_open "$root/wt/lib/task-dep" task/dep "$depurl"
pr_json "$depurl" "$(git -C "$root/wt/lib/task-dep" rev-parse HEAD)"
pr_checks "$depurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/2"}]'
topurl=https://github.com/o/lib/pull/3
pr_open "$root/wt/lib/task-t1" task/t1 "$topurl"
pr_json "$topurl" "$(git -C "$root/wt/lib/task-t1" rev-parse HEAD)"
pr_checks "$topurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/3"}]'
appurl=https://github.com/o/app/pull/7
pr_open "$app" task/t1 "$appurl"
pr_json "$appurl" "$(app_head)"
pr_checks "$appurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/7"}]'
run_merge
check "a multi-repo chain passes" '[ $rc -eq 0 ]' "rc=$rc $(cat "$work/out" "$work/err")"
check "the chain merges bottom-up: the lower task's extra, the top's extra, then the app" \
  '[ "$(cut -d" " -f1 "$MERGES" | tr "\n" " ")" = "$depurl $topurl $appurl " ]' "$(cat "$MERGES")"
check "the app merges with the head just read as sha" \
  '[ "$(sed -n 3p "$MERGES")" = "$appurl $(app_head)" ]' "$(cat "$MERGES")"

# --- 3. A partial merge blocks, naming what merged --------------------------------------------

setup partial
root="$work/partial"
for lib in lib1 lib2; do
  new_repo "$root/$lib"
  git -C "$root/$lib" worktree add -q -b task/t1 "$root/wt/$lib/task-t1" develop
  printf '%s\n' "$lib" >> "$root/wt/$lib/task-t1/lib.txt"
  git -C "$root/wt/$lib/task-t1" add -A
  git -C "$root/wt/$lib/task-t1" commit -q -m "feat: $lib"
  printf 'o/%s' "$lib" > "$root/wt/$lib/task-t1/.repo"
done
printf 'EXTRA_REPOS="lib1 lib2"\nEXTRA_WORKTREE_ROOT=%s/wt\n' "$root" > "$app/.spoolway/companion.env"
git -C "$app" checkout -q -b task/t1
app_commit "feat: the app"
make_task merge t1 "repos: [app, lib1, lib2]"
l1=https://github.com/o/lib1/pull/21
l2=https://github.com/o/lib2/pull/22
pr_open "$root/wt/lib1/task-t1" task/t1 "$l1"
pr_json "$l1" "$(git -C "$root/wt/lib1/task-t1" rev-parse HEAD)"
pr_checks "$l1" '[{"name":"Gates","bucket":"pass","link":"https://ci/21"}]'
pr_open "$root/wt/lib2/task-t1" task/t1 "$l2"
pr_json "$l2" "$(git -C "$root/wt/lib2/task-t1" rev-parse HEAD)"
pr_checks "$l2" '[{"name":"Gates","bucket":"pass","link":"https://ci/22"}]'
pr_fail "$l2" "merge conflict"
appurl=https://github.com/o/app/pull/23
pr_open "$app" task/t1 "$appurl"
pr_json "$appurl" "$(app_head)"
pr_checks "$appurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/23"}]'
run_merge
check "a partial merge blocks" '[ $rc -ne 0 ]' "rc=$rc $(cat "$work/out") $(cat "$work/err")"
check "the block names the pull request that merged and the one that failed" \
  'grep -q "$l1" "$REPORTS" && grep -q "$l2" "$REPORTS"' "$(cat "$REPORTS")"
check "nothing after the failed merge is merged" \
  '[ ! "$(cut -d" " -f1 "$MERGES")" = "" ] && ! grep -q "$appurl" "$MERGES"' "$(cat "$MERGES")"

# --- 4. The pre-flight merges nothing; a red check blocks --------------------------------------

setup preflight
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
make_task merge t1
url=https://github.com/o/app/pull/31
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"fail","link":"https://ci/run/31"}]'
run_merge
check "a red check blocks before anything merges" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "failing checks" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

# --- 5. The pin-lines-only conflict exits to repin; a failed repin stops ----------------------

setup repin
# Develop carries the page with one pin; the task branch moves the pin the other way and changes
# code, so merging develop back conflicts in the page's pin lines alone.
mkdir -p "$app/pages"
printf -- '---\nverified_commit: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nverified: 2026-01-01\n---\n\nCites `file.txt`.\n' > "$app/pages/page.md"
git -C "$app" add -A && git -C "$app" commit -q -m "docs(pages): add"
git -C "$app" push -q origin develop
git -C "$app" checkout -q -b task/t1
printf -- '---\nverified_commit: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\nverified: 2026-03-03\n---\n\nCites `file.txt`.\n' > "$app/pages/page.md"
printf 'change\n' >> "$app/file.txt"
printf 'PAGES_DIR=pages\nPAGES_GATE=bash gate.sh\n' > "$app/.spoolway/companion.env"
printf '#!/bin/sh\necho === GREEN\nexit 0\n' > "$app/gate.sh"
chmod +x "$app/gate.sh"
git -C "$app" add -A && git -C "$app" commit -q -m "feat: the change"
# Develop moves its pin the other way.
git -C "$app" checkout -q develop
printf -- '---\nverified_commit: cccccccccccccccccccccccccccccccccccccccc\nverified: 2026-02-02\n---\n\nCites `file.txt`.\n' > "$app/pages/page.md"
git -C "$app" commit -qam "docs(pages): move" && git -C "$app" push -q origin develop
git -C "$app" checkout -q task/t1
make_task merge t1
url=https://github.com/o/app/pull/41
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)" CONFLICTING
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/41"}]'
run_merge
check "a conflict on the pin lines alone exits non-zero without reporting" \
  '[ $rc -ne 0 ] && [ ! -s "$REPORTS" ] && grep -q "repin" "$work/err"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"
make_task repin t1
run_pin
check "repin accepts the repin stage and merges the base, keeping the pins" \
  '[ $rc -eq 0 ] && grep -q "merged origin/develop" "$work/out"' "rc=$rc $(cat "$work/out" "$work/err")"
printf '#!/bin/sh\nprintf "page\\tdeadbeef\\tfalse\\t\\t\\tbranch\\tn/a\\n"\necho === RED\nexit 1\n' > "$app/gate.sh"
chmod +x "$app/gate.sh"
git -C "$app" commit -qam "test: the red gate"
make_task repin t1
run_pin
check "a failed repin stops non-zero, with no report and no on_fail behind it" \
  '[ $rc -ne 0 ] && grep -q "^pin:" "$work/err" && [ ! -s "$REPORTS" ]' "rc=$rc $(cat "$work/err")"

# --- 6. An unticked criterion blocks before the close ------------------------------------------

setup unticked
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
make_task merge t1 "ticket: https://github.com/o/app/issues/51"
issue_json https://github.com/o/app/issues/51 OPEN "spoolway:task" $'## Acceptance criteria\n\n- [x] Met.\n- [ ] Not proven.'
url=https://github.com/o/app/pull/52
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/52"}]'
run_merge
check "an unticked box blocks and names the criterion" \
  '[ $rc -ne 0 ] && grep -q "unticked acceptance criteria" "$REPORTS" && ! grep -q "gh issue close" "$CALLS"' "rc=$rc reports=$(cat "$REPORTS")"

# --- 7. A ticket in another repository is closed by the script --------------------------------

setup other
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
make_task merge t1 "ticket: https://github.com/o/other/issues/61"
issue_json https://github.com/o/other/issues/61 OPEN "spoolway:in-progress" "Met."
url=https://github.com/o/app/pull/62
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/62"}]'
run_merge
check "a ticket in another repository is closed by the script" \
  '[ $rc -eq 0 ] && grep -q "gh issue $close_word https://github.com/o/other/issues/61 --reason completed" "$CALLS"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"

# --- 8. A `close_on_merge: false` ticket is left untouched ------------------------------------

setup keep
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
make_task merge t1 "ticket: https://github.com/o/app/issues/71" "close_on_merge: false"
issue_json https://github.com/o/app/issues/71 OPEN "spoolway:task" "Met."
url=https://github.com/o/app/pull/72
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/72"}]'
run_merge
check "a close_on_merge: false ticket is not touched" \
  '[ $rc -eq 0 ] && ! grep -q "issue comment https://github.com/o/app/issues/71" "$CALLS" && ! grep -q "issue $close_word https://github.com/o/app/issues/71" "$CALLS"' "rc=$rc $(cat "$CALLS")"

# --- 9. A must-stay-open ticket found closed blocks, with its closing pull request named ------

setup mapped
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
ticket=https://github.com/o/app/issues/81
make_task merge t1 "ticket: $ticket"
issue_json "$ticket" CLOSED "wayfinder:map,spoolway:task" "Met."
url=https://github.com/o/app/pull/82
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/82"}]'
pr_closing "$url" "o/app#81"
cp="$STATE/$(urlkey "$ticket").issue"
before=$(cat "$cp")
run_merge
check "a map ticket found closed blocks and names the pull request that closed it" \
  '[ $rc -ne 0 ] && grep -q "https://github.com/o/app/issues/81" "$REPORTS" && grep -q "$url" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS")"
check "the closed ticket is not reopened" \
  '[ "$(cat "$cp")" = "$before" ] && ! grep -q "issue reopen" "$CALLS"' "$(cat "$CALLS")"

# --- 10. `requires:` is resolved before anything merges ---------------------------------------

setup requires
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
make_task merge t1 "requires: [example/app#12]"
url=https://github.com/o/app/pull/91
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)"
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/91"}]'
run_merge
check "a requires value that is not a full URL blocks at once" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not a full pull request or issue URL" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS")"
make_task merge t1 "requires: [https://github.com/o/other/issues/92]"
issue_json https://github.com/o/other/issues/92 OPEN "" ""
pr_fail "$url" "not used"
run_merge
check "an open requires issue blocks before the merge" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "https://github.com/o/other/issues/92" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") merges=$(cat "$MERGES")"
issue_json https://github.com/o/other/issues/92 CLOSED "" ""
rm -f "$STATE/$(urlkey "$url").fail"
run_merge
check "a closed requires issue lets the merge through" \
  '[ $rc -eq 0 ] && grep -q "$url" "$MERGES"' "rc=$rc reports=$(cat "$REPORTS") merges=$(cat "$MERGES")"

# run_merge_with <path-dir> [<env>=<value>...] -- [<argument>...]
run_merge_env() {
  local pathdir=$1
  shift
  (cd "$app" && env PATH="$pathdir" SPOOLWAY_TASK_FILE="${TASK_FILE:-$task}" SPOOLWAY_TASK=t1 \
    SPOOLWAY_SCRATCH="$scratch" CI_WAIT_SECONDS=0 CI_POLL_SECONDS=0 ISSUE_WAIT_SECONDS=0 ISSUE_POLL_SECONDS=0 \
    MERGE_WAIT_SECONDS=0 MERGE_POLL_SECONDS=0 "$@" bash scripts/spoolway/merge.sh ${MERGE_ARGS:-}) > "$work/out" 2> "$work/err"
  rc=$?
}

# --- 10b. The tickets are read before anything merges -----------------------------------------

# one_pr_task <name> <ticket frontmatter>...: a task at merge with one green pull request.
one_pr_task() {
  local name=$1
  shift
  setup "$name"
  git -C "$app" checkout -q -b task/t1
  app_commit "feat: the change"
  make_task merge t1 "$@"
  prurl=https://github.com/o/app/pull/201
  pr_open "$app" task/t1 "$prurl"
  pr_json "$prurl" "$(app_head)"
  pr_checks "$prurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/201"}]'
}

one_pr_task unticked-early "ticket: https://github.com/o/app/issues/202"
issue_json https://github.com/o/app/issues/202 OPEN "spoolway:task" $'## Acceptance criteria\n\n- [ ] Not proven.'
run_merge
check "an unticked acceptance box blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "unticked acceptance criteria" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

one_pr_task other-heading "ticket: https://github.com/o/app/issues/203"
issue_json https://github.com/o/app/issues/203 OPEN "spoolway:task" $'## Acceptance criteria\n\n- [x] Met.\n\n## Left for a person\n\n- [ ] Retake the types.'
run_merge
check "an unticked box under another heading does not block" \
  '[ $rc -eq 0 ] && grep -q "$prurl" "$MERGES" && grep -q "issue $close_word https://github.com/o/app/issues/203" "$CALLS"' "rc=$rc $(cat "$work/err") reports=$(cat "$REPORTS")"

one_pr_task sub-heading "ticket: https://github.com/o/app/issues/207"
issue_json https://github.com/o/app/issues/207 OPEN "spoolway:task" $'## Acceptance criteria\n\n- [x] a\n\n### Part B\n\n- [ ] b'
run_merge
check "an unticked box under a subheading of the criteria blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "unticked acceptance criteria" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

one_pr_task not-url "ticket: not-a-url"
run_merge
check "a ticket that is not an issue URL blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not a full issue URL" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

one_pr_task unreadable "ticket: https://github.com/o/app/issues/204"
cat > "$work/bin-unreadable-gh" <<'FAKE'
#!/bin/sh
case "$1 $2" in "issue view") exit 1 ;; esac
exec "$WORK_BIN/gh" "$@"
FAKE
chmod +x "$work/bin-unreadable-gh"
mkdir -p "$work/bin-unreadable" && cp "$work/bin/spoolway" "$work/bin-unreadable/" && cp "$work/bin-unreadable-gh" "$work/bin-unreadable/gh"
run_merge_env "$work/bin-unreadable:$work/bin:$PATH" WORK_BIN="$work/bin"
check "an unreadable ticket blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "could not read the ticket" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

one_pr_task lower-ticket "depends_on: [dep]" "ticket: https://github.com/o/app/issues/205"
make_task merge dep "ticket: https://github.com/o/app/issues/206"
issue_json https://github.com/o/app/issues/205 OPEN "" "Met."
issue_json https://github.com/o/app/issues/206 OPEN "" $'## Acceptance criteria\n\n- [ ] Not proven.'
run_merge
check "a lower chain task's unticked ticket blocks before the top pull request merges" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "issues/206" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

# --- 10c. A spec is never closed -----------------------------------------------------------------

one_pr_task spec "ticket: https://github.com/o/app/issues/210"
issue_json https://github.com/o/app/issues/210 OPEN "spoolway:task" "Met."
issue_subs https://github.com/o/app/issues/210 3
run_merge
check "a ticket that has sub-issues stays open and untouched" \
  '[ $rc -eq 0 ] && grep -q "$prurl" "$MERGES" && ! grep -q "issue comment" "$CALLS" && ! grep -q "issue $close_word" "$CALLS" && grep -q "stays open" "$work/out"' "rc=$rc $(cat "$work/out") $(cat "$CALLS")"
check "the sub-issues are read the way materializing-tickets links them" \
  'grep -q "gh api repos/o/app/issues/210/sub_issues" "$CALLS"' "$(cat "$CALLS")"

one_pr_task spec-closed "ticket: https://github.com/o/app/issues/211"
issue_json https://github.com/o/app/issues/211 CLOSED "spoolway:task" "Met."
issue_subs https://github.com/o/app/issues/211 2
run_merge
check "a spec found closed blocks with nothing merged, and is not reopened" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "issues/211" "$REPORTS" && ! grep -q "issue reopen" "$CALLS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

one_pr_task spec-unreadable "ticket: https://github.com/o/app/issues/212"
issue_json https://github.com/o/app/issues/212 OPEN "spoolway:task" "Met."
: > "$STATE/api-fail"
run_merge
check "sub-issues that cannot be read block with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "could not read the sub-issues" "$REPORTS" && ! grep -q "issue $close_word" "$CALLS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

# --- 10d. Every non-zero exit blocks, but the pin-lines conflict -------------------------------

# A PATH holding the tools the script needs and fakes of spoolway (and gh), with jq or gh left out.
tools_bin() {
  local dir=$1 t
  shift
  rm -rf "$dir"; mkdir -p "$dir"
  for t in bash git sed awk grep tr cat dirname basename mktemp sort head tail cut wc env rm mkdir date sleep readlink uname id ls diff expr tee true false printf mv cp find xargs; do
    command -v "$t" > /dev/null && ln -sf "$(command -v "$t")" "$dir/$t"
  done
  cp "$work/bin/spoolway" "$dir/"
  for t in "$@"; do
    if [ "$t" = jq ]; then ln -sf "$(command -v jq)" "$dir/jq"; else cp "$work/bin/$t" "$dir/$t"; fi
  done
}

one_pr_task exit-nogh "ticket: https://github.com/o/app/issues/220"
tools_bin "$work/bin-nogh" jq
run_merge_env "$work/bin-nogh"
check "a missing gh blocks before it exits" \
  '[ $rc -ne 0 ] && grep -q "ENVIRONMENT: gh is not on PATH" "$work/err" && grep -q "exit status" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"

tools_bin "$work/bin-nojq" gh
: > "$REPORTS"
run_merge_env "$work/bin-nojq"
check "a missing jq blocks before it exits" \
  '[ $rc -ne 0 ] && grep -q "ENVIRONMENT: jq is not on PATH" "$work/err" && grep -q "exit status" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"

tools_bin "$work/bin-all" gh jq
: > "$REPORTS"
TASK_FILE="$work/nowhere.md" run_merge_env "$work/bin-all"
check "a missing task file blocks before it exits" \
  '[ $rc -ne 0 ] && grep -q "exit status" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"

: > "$REPORTS"
MERGE_ARGS=--help run_merge_env "$work/bin-all"
check "an argument handed to the step (exit 64) blocks before it exits" \
  '[ $rc -eq 64 ] && grep -q "exit status 64" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"

: > "$REPORTS"
run_merge_env "$work/bin-all" CI_WAIT_SECONDS=soon
check "a bad number of seconds (exit 64) blocks before it exits" \
  '[ $rc -eq 64 ] && grep -q "exit status 64" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"

# A set -e abort: a gh that answers the ticket read with something that is not JSON.
one_pr_task exit-garbage "ticket: https://github.com/o/app/issues/221"
mkdir -p "$work/bin-garbage" && cp "$work/bin/spoolway" "$work/bin-garbage/"
cat > "$work/bin-garbage/gh" <<'FAKE'
#!/bin/sh
case "$1 $2" in "issue view") echo "<html>bad gateway</html>"; exit 0 ;; esac
exec "$WORK_BIN/gh" "$@"
FAKE
chmod +x "$work/bin-garbage/gh"
run_merge_env "$work/bin-garbage:$work/bin:$PATH" WORK_BIN="$work/bin"
check "a set -e abort in the middle blocks before it exits, with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "exit status" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS") err=$(cat "$work/err")"

# A by-hand run on a task that is not at merge: refused, nothing reported.
one_pr_task by-hand "ticket: https://github.com/o/app/issues/222"
make_task implement t1 "ticket: https://github.com/o/app/issues/222"
run_merge
check "a task that is not on merge is refused and reports nothing" \
  '[ $rc -eq 64 ] && [ ! -s "$REPORTS" ] && ! grep -q "report" "$CALLS"' "rc=$rc reports=$(cat "$REPORTS") calls=$(cat "$CALLS")"

# --- 10g. The pull request state is the truth of a merge ---------------------------------------

for answer in 404 pending enqueued failed-status; do
  one_pr_task "landed-$answer"
  pr_status "$prurl" "${answer%-status}" lands
  run_merge
  check "a pull request that reads MERGED is merged, whatever the endpoint answers ($answer)" \
    '[ $rc -eq 0 ] && grep -q "merge: merged $prurl" "$work/out" && [ ! -s "$REPORTS" ]' "rc=$rc $(cat "$work/out" "$work/err")"
done

for answer in pending enqueued 404; do
  one_pr_task "open-$answer"
  pr_status "$prurl" "$answer"
  run_merge
  want=$answer
  [ "$answer" != 404 ] || want="HTTP 404"
  check "after the timeout with the pull request open, the block names it and the last answer ($answer)" \
    '[ $rc -ne 0 ] && grep -qF "$prurl reads OPEN" "$REPORTS" && grep -q "last answered.*$want" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS")"
done

one_pr_task open-failed
pr_fail "$prurl" "Head branch was modified."
run_merge
check "a failed answer on an open pull request blocks with its message" \
  '[ $rc -ne 0 ] && grep -qF "answered \`failed\`: Head branch was modified." "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS")"

# A rerun after the merge, the local base already holding it: the task's tree no longer differs
# from its base, and the merged pull request is still the task's.
setup rerun
git -C "$app" checkout -q -b task/t1
app_commit "feat: the change"
git -C "$app" checkout -q develop
git -C "$app" merge -q --no-ff -m "chore: merge task/t1" task/t1
git -C "$app" checkout -q task/t1
ticket=https://github.com/o/app/issues/231
report=https://github.com/o/app/issues/232
make_task merge t1 "ticket: $ticket"
issue_json "$ticket" CLOSED "" $'Met.\n\nOrigin:\n- '"$report"
issue_json "$report" OPEN "run-report" ""
url=https://github.com/o/app/pull/233
pr_merged "$app" task/t1 "$url"
pr_json "$url" "$(app_head)" MERGEABLE MERGED
run_merge
check "a rerun finds the task's own merged pull request though the local base holds the merge" \
  '[ $rc -eq 0 ] && grep -qF "every pull request of the chain is merged ($url)" "$work/out"' "rc=$rc $(cat "$work/out" "$work/err")"
check "the run report closed in chain names that pull request" \
  'grep -qF "merged in $url." "$STATE/$(urlkey "$report").comments"' "$(cat "$work/out" "$CALLS")"

setup unchanged
git -C "$app" checkout -q -b task/t1
make_task merge t1
run_merge
check "a task that changed nothing here passes with no pull request" \
  '[ $rc -eq 0 ] && grep -q "nothing changed in this repository" "$work/out" && [ ! -s "$MERGES" ]' "rc=$rc $(cat "$work/out" "$work/err")"

one_pr_task no-tracker
rm "$app/scripts/spoolway/tracker.sh"
run_merge
check "without tracker.sh the step blocks, naming it and how to get it" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "scripts/spoolway/tracker.sh is missing" "$REPORTS" && grep -q "types.subset" "$REPORTS" && grep -q "spoolway-types" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"

# --- 10e. The whole chain is checked, lower pull requests and extras without worktrees ---------

# chain_app <name> <lowerdraft>: dep (lower) and t1 (top) both own a pull request in the app. The
# lower branch exists as a ref only: no worktree of it is read.
chain_app() {
  setup "$1"
  git -C "$app" checkout -q -b task/dep
  app_commit "feat: the lower change"
  lower_head=$(app_head)
  git -C "$app" checkout -q -b task/t1
  app_commit "feat: the top change"
  make_task merge dep
  make_task merge t1 "depends_on: [dep]"
  lowerurl=https://github.com/o/app/pull/61
  topurl=https://github.com/o/app/pull/62
  pr_open "$app" task/dep "$lowerurl"
  pr_open "$app" task/t1 "$topurl"
  pr_json "$topurl" "$(app_head)"
  pr_checks "$topurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/62"}]'
  pr_checks "$lowerurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/61"}]'
}

chain_app lower-draft
pr_json "$lowerurl" "$lower_head" MERGEABLE OPEN true
run_merge
check "a lower chain pull request that is a draft blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "draft" "$REPORTS" && grep -q "$lowerurl" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-draft-pending
pr_json "$lowerurl" "$lower_head" MERGEABLE OPEN true
pr_checks "$lowerurl" '[{"name":"Gates","bucket":"pending","link":"https://ci/61"}]'
run_merge
check "a lower chain pull request that is a draft with pending checks blocks as a draft, nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "draft" "$REPORTS" && grep -q "$lowerurl" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-red
pr_json "$lowerurl" "$lower_head"
pr_checks "$lowerurl" '[{"name":"Gates","bucket":"fail","link":"https://ci/61"}]'
run_merge
check "a lower chain pull request with a red check blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "failing checks" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-closed
pr_json "$lowerurl" "$lower_head" MERGEABLE CLOSED
rm -f "$STATE"/pr-*-open-task-dep
pr_closed_marker="$STATE/pr-$(printf '%s' "$app" | tr '/:' '__')-closed-task-dep"
printf '%s' "$lowerurl" > "$pr_closed_marker"
run_merge
check "a lower chain pull request that is closed blocks with nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not open" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-conflicting
pr_json "$lowerurl" "$lower_head" CONFLICTING
run_merge
check "a lower chain pull request that conflicts blocks, and does not route to repin" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "CONFLICTING" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-pending
pr_json "$lowerurl" "$lower_head"
pr_checks "$lowerurl" '[{"name":"Gates","bucket":"pending","link":"https://ci/61"}]'
run_merge
check "a lower chain pull request still pending is waited on, nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not clear" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-stale
pr_json "$lowerurl" "0000000000000000000000000000000000000000"
run_merge
check "a lower chain pull request not on its branch's head is waited on, nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not clear" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS")"

chain_app lower-green
pr_json "$lowerurl" "$lower_head"
run_merge
check "a green lower pull request passes, and only the top pull request is merged" \
  '[ $rc -eq 0 ] && [ "$(wc -l < "$MERGES")" -eq 1 ] && grep -q "^$topurl " "$MERGES"' "rc=$rc merges=$(cat "$MERGES") $(cat "$work/err")"

# A lower task's extra pull request is found from the extra repository's main checkout, its
# worktree being gone.
setup chain-extra-gone
root="$work/chain-extra-gone"
new_repo "$root/lib"
printf 'o/lib' > "$root/lib/.repo"
for id in dep t1; do
  git -C "$root/lib" worktree add -q -b task/$id "$root/wt/lib/task-$id" develop
  printf '%s\n' "$id" >> "$root/wt/lib/task-$id/lib.txt"
  git -C "$root/wt/lib/task-$id" add -A
  git -C "$root/wt/lib/task-$id" commit -q -m "feat: $id"
done
printf 'EXTRA_REPOS="lib"\nEXTRA_WORKTREE_ROOT=%s/wt\n' "$root" > "$app/.spoolway/companion.env"
make_task merge dep "repos: [app, lib]"
make_task merge t1 "repos: [app, lib]" "depends_on: [dep]"
git -C "$app" checkout -q -b task/t1
app_commit "feat: top app"
depurl=https://github.com/o/lib/pull/72
topurl=https://github.com/o/lib/pull/73
appurl=https://github.com/o/app/pull/74
pr_open "$root/lib" task/dep "$depurl"
pr_json "$depurl" "$(git -C "$root/lib" rev-parse refs/heads/task/dep)"
pr_checks "$depurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/72"}]'
pr_open "$root/wt/lib/task-t1" task/t1 "$topurl"
pr_json "$topurl" "$(git -C "$root/wt/lib/task-t1" rev-parse HEAD)"
pr_checks "$topurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/73"}]'
pr_open "$app" task/t1 "$appurl"
pr_json "$appurl" "$(app_head)"
pr_checks "$appurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/74"}]'
git -C "$root/lib" worktree remove --force "$root/wt/lib/task-dep"
git -C "$root/lib" branch -q -D task/dep
run_merge
check "a lower task's extra pull request is found with its worktree removed" \
  '[ $rc -eq 0 ] && [ "$(cut -d" " -f1 "$MERGES" | tr "\n" " ")" = "$depurl $topurl $appurl " ]' "rc=$rc merges=$(cat "$MERGES") $(cat "$work/out" "$work/err")"
check "that lookup runs from the extra repository's main checkout" \
  'grep -qF "gh pr list --head task/dep --state open --json url --jq .[0].url // empty (in $root/lib)" "$CALLS"' "$(grep 'pr list' "$CALLS")"

# A lower task whose extra repository it left unchanged: no pull request, and extra-cleanup has
# deleted its local branch while extra-handover never pushed one. It changes nothing; the rest merges.
setup chain-extra-unchanged
root="$work/chain-extra-unchanged"
new_repo "$root/lib"
printf 'o/lib' > "$root/lib/.repo"
printf 'EXTRA_REPOS="lib"\nEXTRA_WORKTREE_ROOT=%s/wt\n' "$root" > "$app/.spoolway/companion.env"
make_task merge dep "repos: [app, lib]"
make_task merge t1 "repos: [app]" "depends_on: [dep]"
git -C "$app" checkout -q -b task/dep
app_commit "feat: lower app"
git -C "$app" checkout -q -b task/t1
app_commit "feat: top app"
appurl=https://github.com/o/app/pull/76
pr_open "$app" task/t1 "$appurl"
pr_json "$appurl" "$(app_head)"
pr_checks "$appurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/76"}]'
run_merge
check "a lower extra with no pull request and no branch anywhere changes nothing, and the rest merges" \
  '[ $rc -eq 0 ] && grep -q "changes nothing" "$work/out" && grep -q "^$appurl " "$MERGES"' "rc=$rc merges=$(cat "$MERGES") $(cat "$work/out" "$work/err")"

# A lower extra whose pull request was closed unmerged and whose branch was deleted is dropped
# work, not an unchanged repository: it blocks with nothing merged.
setup chain-extra-closed
root="$work/chain-extra-closed"
new_repo "$root/lib"
printf 'o/lib' > "$root/lib/.repo"
printf 'EXTRA_REPOS="lib"\nEXTRA_WORKTREE_ROOT=%s/wt\n' "$root" > "$app/.spoolway/companion.env"
make_task merge dep "repos: [app, lib]"
make_task merge t1 "repos: [app]" "depends_on: [dep]"
git -C "$app" checkout -q -b task/dep
app_commit "feat: lower app"
git -C "$app" checkout -q -b task/t1
app_commit "feat: top app"
depurl=https://github.com/o/lib/pull/77
appurl=https://github.com/o/app/pull/78
printf '%s' "$depurl" > "$STATE/pr-$(printf '%s' "$root/lib" | tr '/:' '__')-closed-task-dep"
pr_json "$depurl" "0000000000000000000000000000000000000000" MERGEABLE CLOSED
pr_open "$app" task/t1 "$appurl"
pr_json "$appurl" "$(app_head)"
pr_checks "$appurl" '[{"name":"Gates","bucket":"pass","link":"https://ci/78"}]'
run_merge
check "a lower extra pull request closed unmerged with its branch gone blocks, nothing merged" \
  '[ $rc -ne 0 ] && [ ! -s "$MERGES" ] && grep -q "not open" "$REPORTS"' "rc=$rc merges=$(cat "$MERGES") reports=$(cat "$REPORTS") $(cat "$work/out" "$work/err")"

# --- 10f. A conflict is classified against the ref repin merges ---------------------------------

setup starts-from
mkdir -p "$app/pages"
printf -- '---\nverified_commit: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nverified: 2026-01-01\n---\n\nCites `file.txt`.\n' > "$app/pages/page.md"
git -C "$app" add -A && git -C "$app" commit -q -m "docs(pages): add"
git -C "$app" push -q origin develop
# The parent branch moves the pin; develop does not.
git -C "$app" checkout -q -b task/parent
printf -- '---\nverified_commit: cccccccccccccccccccccccccccccccccccccccc\nverified: 2026-02-02\n---\n\nCites `file.txt`.\n' > "$app/pages/page.md"
git -C "$app" commit -qam "docs(pages): move"
git -C "$app" push -q origin task/parent
git -C "$app" checkout -q -b task/t1 develop
printf -- '---\nverified_commit: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\nverified: 2026-03-03\n---\n\nCites `file.txt`.\n' > "$app/pages/page.md"
printf 'change\n' >> "$app/file.txt"
printf 'PAGES_DIR=pages\nPAGES_GATE=bash gate.sh\n' > "$app/.spoolway/companion.env"
printf '#!/bin/sh\necho === GREEN\nexit 0\n' > "$app/gate.sh"
chmod +x "$app/gate.sh"
git -C "$app" add -A && git -C "$app" commit -q -m "feat: the change"
make_task merge t1 "starts_from: task/parent"
url=https://github.com/o/app/pull/81
pr_open "$app" task/t1 "$url"
pr_json "$url" "$(app_head)" CONFLICTING
pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/81"}]'
run_merge
check "with starts_from set, a pin-lines conflict against that branch routes to repin" \
  '[ $rc -ne 0 ] && [ ! -s "$REPORTS" ] && grep -q "origin/task/parent" "$work/err" && grep -q "repin" "$work/err"' "rc=$rc reports=$(cat "$REPORTS") err=$(cat "$work/err")"
make_task repin t1 "starts_from: task/parent"
run_pin
check "and repin merges that same ref, so the conflict is resolved" \
  '[ $rc -eq 0 ] && grep -q "merged origin/task/parent" "$work/out"' "rc=$rc $(cat "$work/out" "$work/err")"

# --- 10g. A closed ticket closes the run reports its Origin lists cite -------------------------

# merged_ticket <ticket-url> <body> [<comment>...]: a clean single-repository merge of task t1
# whose ticket is open with the given body and comments. Sets `url`, the pull request.
merged_ticket() {
  local t=$1 body=$2
  shift 2
  setup runreports
  git -C "$app" checkout -q -b task/t1
  app_commit "feat: the change"
  make_task merge t1 "ticket: $t"
  issue_json "$t" OPEN "spoolway:in-progress,needs-triage" "$body" "$@"
  url=https://github.com/o/app/pull/101
  pr_open "$app" task/t1 "$url"
  pr_json "$url" "$(app_head)"
  pr_checks "$url" '[{"name":"Gates","bucket":"pass","link":"https://ci/101"}]'
}
closed_issue() { grep -q "gh issue $close_word $1 --reason completed" "$CALLS"; }

tk=https://github.com/o/app/issues/111
r1=https://github.com/o/app/issues/112   # a report only the ticket cites
r2=https://github.com/o/app/issues/113   # a report a second, open issue also cites
r3=https://github.com/o/app/issues/114   # not a run-report
other=https://github.com/o/other/issues/115
merged_ticket "$tk" "Fix it." \
  $'Origin, from the weekly digest https://github.com/o/app/issues/1:\n- '"$r1"$'\n- '"$r2"$'\n- https://github.com/o/app/issues/1#issuecomment-99\n- '"$r3"
issue_json "$r1" OPEN "run-report,needs-triage,keep-me" "A run report."
issue_json "$r2" OPEN "run-report,spoolway:review" "Another run report."
issue_json "$r3" OPEN "bug" "Not a run report."
timeline "$r1" "$tk"
timeline "$r2" "$tk" "$other"
timeline "$r3" "$tk"
issue_json "$other" OPEN "needs-triage" $'Also a target.\n\nOrigin, from the weekly digest https://github.com/o/app/issues/1:\n- '"$r2"
run_merge
check "a report only the ticket cites is closed completed with the targets and pull requests named" \
  'closed_issue "$r1" && grep -qF "$tk" "$STATE/$(urlkey "$r1").comments" && grep -qF "$url" "$STATE/$(urlkey "$r1").comments"' "rc=$rc $(cat "$CALLS" "$work/err")"
check "the report close removes the ticket's labels and keeps run-report" \
  'grep -q -- "--remove-label needs-triage" "$CALLS" && ! grep -q "issue edit $r1 --remove-label run-report" "$CALLS" && ! grep -q "issue edit $r1 --remove-label keep-me" "$CALLS"' "$(cat "$CALLS")"
check "a report a second target still holds open is left open with the partial comment" \
  '! closed_issue "$r2" && grep -qF "partly corrected by $tk; still open on $other" "$STATE/$(urlkey "$r2").comments"' "$(cat "$STATE/$(urlkey "$r2").comments" 2>&1)"
check "an issue without run-report is ignored, and so is a digest comment URL" \
  '! closed_issue "$r3" && ! grep -q "issue comment $r3" "$CALLS" && ! grep -q "issuecomment-99" "$CALLS" && [ $rc -eq 0 ]' "rc=$rc $(cat "$CALLS")"
check "the second target is never touched" '! grep -q "issue comment $other" "$CALLS" && ! closed_issue "$other"' "$(cat "$CALLS")"

# The second target closes: the report is no longer held open. A comment of the ticket carries the list.
merged_ticket "$tk" "Fix it." $'Origin, from the weekly digest https://github.com/o/app/issues/1:\n- '"$r2"
issue_json "$r2" OPEN "run-report" "Another run report."
timeline "$r2" "$tk" "$other"
issue_json "$other" CLOSED "" $'Origin, from the weekly digest https://github.com/o/app/issues/1:\n- '"$r2"
run_merge
check "a report whose other citing issue is closed closes with the ticket" \
  '[ $rc -eq 0 ] && closed_issue "$r2" && grep -qF "$other" "$STATE/$(urlkey "$r2").comments"' "rc=$rc $(cat "$CALLS" "$work/err")"

# An issue that cross-references the report without an Origin line does not hold it open; one that
# cannot be read does.
merged_ticket "$tk" $'Origin:\n- '"$r2"
issue_json "$r2" OPEN "run-report" "Another run report."
timeline "$r2" "$tk" "$other"
issue_json "$other" OPEN "" "Mentions $r2 in prose only."
run_merge
check "a cross-reference that is not an Origin citation does not hold a report open" \
  '[ $rc -eq 0 ] && closed_issue "$r2"' "rc=$rc $(cat "$CALLS" "$work/err")"
merged_ticket "$tk" $'Origin:\n- '"$r2"
issue_json "$r2" OPEN "run-report" "Another run report."
timeline "$r2" "$tk" https://github.com/o/gone/issues/9
: > "$STATE/$(urlkey https://github.com/o/gone/issues/9).unreadable"
run_merge
check "a citing issue that cannot be read counts as open" \
  '[ $rc -eq 0 ] && ! closed_issue "$r2" && grep -qF "https://github.com/o/gone/issues/9" "$STATE/$(urlkey "$r2").comments"' "rc=$rc $(cat "$STATE/$(urlkey "$r2").comments" 2>&1)"

# A failed report close blocks through refuse, naming the report.
merged_ticket "$tk" $'Origin:\n- '"$r1"
issue_json "$r1" OPEN "run-report" "A run report."
timeline "$r1" "$tk"
: > "$STATE/$(urlkey "$r1").closefail"
run_merge
check "a failed report close blocks and names the report" \
  '[ $rc -ne 0 ] && grep -qF "$r1" "$REPORTS" && grep -q "could not close the run report" "$REPORTS"' "rc=$rc reports=$(cat "$REPORTS")"
unset tk r1 r2 r3 other

# --- 11. The merged labels equal the workflow's list ------------------------------------------

merge_labels=$(sed -n 's/^close_labels=(\(.*\))$/\1/p' "$shipped/merge.sh")
workflow="$exit_repo/claude-plugin/templates/github/workflows/spoolway-issues.yml"
workflow_labels=$(sed -n '/for (const label of \[/,/\]\+)/p' "$workflow" | grep -oE "'[^']+'" | tr -d "'" | tr '\n' ' ' | sed 's/ $//')
check "merge.sh and the workflow strip the same labels" \
  '[ -n "$merge_labels" ] && [ "$merge_labels" = "$workflow_labels" ]' "merge.sh: '$merge_labels' workflow: '$workflow_labels'"

# --- 12. The pipeline: merge after dod and before signals, repin behind it ---------------------

for pair in "developing 1.12" "developing-sonnet-review 1.5" "developing-pi 2.4"; do
  set -- $pair; pip=$1; want=$2
  f="$exit_repo/claude-plugin/spoolway/types/setup/pipelines/$pip.yml"
  check "$pip carries version $want" 'grep -qxF "version: \"$want\"" "$f"' "$(grep '^version:' "$f")"
  order=$(awk '/^  - id: / { print $3 }' "$f" | tr '\n' ' ')
  check "$pip runs merge straight after dod and before signals" \
    'case "$order" in *" dod merge repin signals "*) true ;; *) false ;; esac' "$order"
  block=$(awk '/^  - id: merge$/ { on = 1; next } /^  - id: / { on = 0 } on' "$f")
  check "$pip's merge is the command step the design fixes" \
    'grep -qxF "    run: scripts/spoolway/merge.sh" <<<"$block" && grep -qxF "    hide: true" <<<"$block" && grep -qxF "    serial: true" <<<"$block" && grep -qxF "    timeout: 45m" <<<"$block" && grep -qxF "    last: true" <<<"$block" && grep -qxF "    loop: 3" <<<"$block" && grep -qxF "    on_fail: repin" <<<"$block" && grep -qxF "    on_pass: signals" <<<"$block"' "$block"
  rblock=$(awk '/^  - id: repin$/ { on = 1; next } /^  - id: / { on = 0 } on' "$f")
  check "$pip's repin runs the pin script back to merge, with no on_fail" \
    'grep -qxF "    run: scripts/spoolway/pins.sh pin" <<<"$rblock" && grep -qxF "    hide: true" <<<"$rblock" && grep -qxF "    timeout: 5m" <<<"$rblock" && grep -qxF "    on_pass: merge" <<<"$rblock" && grep -qxF "    loop: 3" <<<"$rblock" && ! grep -q "on_fail" <<<"$rblock"' "$rblock"
  dodblock=$(awk '/^  - id: dod$/ { on = 1; next } /^  - id: / { on = 0 } on' "$f")
  check "$pip sends dod to merge" 'grep -qxF "    on_pass: merge" <<<"$dodblock"' "$dodblock"
  unset pip want f order block rblock dodblock
done
check "developing-pi takes the task template and the pi models the private file names" \
  'grep -qxF "task_template: developing" "$exit_repo/claude-plugin/spoolway/types/setup/pipelines/developing-pi.yml" && grep -q "openrouter/deepseek/deepseek-v4.1-flash" "$exit_repo/claude-plugin/spoolway/types/setup/pipelines/developing-pi.yml" && grep -q "openrouter/deepseek/deepseek-v4-pro" "$exit_repo/claude-plugin/spoolway/types/setup/pipelines/developing-pi.yml" && grep -q "agent: pi" "$exit_repo/claude-plugin/spoolway/types/setup/pipelines/developing-pi.yml"'
check "the manifest lists merge.sh and developing-pi" \
  'grep -q "scripts/spoolway/merge.sh" "$exit_repo/claude-plugin/spoolway/types.manifest" && grep -q ".spoolway/pipelines/developing-pi.yml" "$exit_repo/claude-plugin/spoolway/types.manifest"'
check "pins.sh pin accepts the repin stage" "grep -qF \"own_step 'pin|repin' pin\" \"$shipped/pins.sh\"" 

# --- 13. A blocked command step beats its on_fail: a real dispatcher --------------------------

if ! command -v spoolway > /dev/null; then
  fail "the route proof needs spoolway on PATH"
else
  probe="$work/probe"
  rm -rf "$probe"
  mkdir -p "$probe"
  git init -q -b develop "$probe"
  printf 'x\n' > "$probe/file.txt"
  git -C "$probe" add -A && git -C "$probe" commit -q -m init
  (cd "$probe" && spoolway init --yes < /dev/null > /dev/null 2>&1)
  # A command-only pipeline: one step reports a block and exits non-zero, carrying on_fail.
  cat > "$probe/.spoolway/pipelines/probe.yml" <<'YAML'
version: "1.0"
description: Route proof.
steps:
  - id: merge
    run: ./probe-merge.sh
    hide: true
    on_pass: repin
    on_fail: repin
  - id: repin
    run: ./probe-repin.sh
    hide: true
    on_pass: done
YAML
  cat > "$probe/probe-merge.sh" <<'SH'
#!/bin/sh
spoolway report --block -m "probe blocked"
exit 1
SH
  printf '#!/bin/sh\ntouch probe-repin.ran\n' > "$probe/probe-repin.sh"
  chmod +x "$probe/probe-merge.sh" "$probe/probe-repin.sh"
  sed -i 's/^hide_commands = false/hide_commands = true/; s/^auto_commit = true/auto_commit = false/' "$probe/.spoolway/config.toml"
  printf -- '---\nid: probe\ntitle: probe\ngroup: g\npipeline: probe\nbase: develop\n---\n\nBody.\n' > "$probe/task.md"
  git -C "$probe" add -A && git -C "$probe" commit -q -m probe
  (cd "$probe" && env -u SPOOLWAY_TASK -u SPOOLWAY_TASK_FILE -u SPOOLWAY_WORKTREE -u SPOOLWAY_REPO -u SPOOLWAY_SCRATCH -u SPOOLWAY_STEP \
    spoolway queue add --from task.md --base develop > /dev/null 2>&1)
  (cd "$probe" && env -u SPOOLWAY_TASK -u SPOOLWAY_TASK_FILE -u SPOOLWAY_WORKTREE -u SPOOLWAY_REPO -u SPOOLWAY_SCRATCH -u SPOOLWAY_STEP \
    spoolway dispatch --attended < /dev/null > "$work/dispatch.log" 2>&1) &
  dispatch_pid=$!
  stage=; i=0
  while [ $i -lt 150 ]; do
    stage=$(cd "$probe" && env -u SPOOLWAY_TASK -u SPOOLWAY_TASK_FILE -u SPOOLWAY_WORKTREE -u SPOOLWAY_REPO -u SPOOLWAY_SCRATCH -u SPOOLWAY_STEP \
      spoolway queue show probe 2> /dev/null | sed -n 's/^stage: //p')
    [ "$stage" = blocked ] && break
    kill -0 "$dispatch_pid" 2> /dev/null || break # the dispatcher is gone: no stage will come
    sleep 0.2
    i=$((i + 1))
  done
  kill "$dispatch_pid" 2> /dev/null; wait "$dispatch_pid" 2> /dev/null; dispatch_pid=
  body=$(cd "$probe" && env -u SPOOLWAY_TASK -u SPOOLWAY_TASK_FILE -u SPOOLWAY_WORKTREE -u SPOOLWAY_REPO -u SPOOLWAY_SCRATCH -u SPOOLWAY_STEP \
    spoolway queue show probe 2> /dev/null)
  # Every lane runs in a herdr pane, so a dispatcher refuses to start where no herdr server is
  # reachable (a CI runner). That refusal is the one outcome reported as a skip, never as a pass:
  # any other result that is not a block is still a failure. The proof runs where the Developing
  # pipeline's `checks` step runs, inside a lane, and wherever herdr is.
  if [ "$stage" != blocked ] && grep -q "no herdr server is reachable" "$work/dispatch.log"; then
    printf 'skip the route proof: no herdr server is reachable, so no dispatcher can run here\n'
  else
    check "a block reported by a command step wins over its non-zero exit and on_fail" \
      '[ "$stage" = blocked ] && grep -q "blocked_from: merge" <<<"$body" && grep -q "probe blocked" <<<"$body"' "stage=$stage $(tail -5 "$work/dispatch.log")"
    check "the on_fail step never ran" '! grep -q "repin" <<<"$body"' "$body"
  fi
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "all passed"
else
  echo "$failures failure(s)"
  exit 1
fi
