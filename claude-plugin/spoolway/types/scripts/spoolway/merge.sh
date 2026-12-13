#!/usr/bin/env bash
# The `merge` step of the Developing pipeline, straight after `dod` and before `signals`: the
# person's acceptance in `dod` is the signal to merge. `last: true` runs it on the highest task of
# a chain only: it walks `depends_on` down through the task files in the queue or the archive,
# merges each task's extra pull requests first (in the order `repos` lists them, bottom-up), then
# merges the top task's own pull request through GitHub's asynchronous merge endpoint, which also
# merges the whole downstack. After that it closes each chain task's `ticket:` when the task does
# not say `close_on_merge: false` and the issue is neither a map nor `ready-for-human`.
#
# Nothing merges before the whole pre-flight has passed:
#
#   - every pull request of the chain (each task's extras, then its own) is re-read through
#     `check_target`'s verdict in lib.sh: `green`, open, not a draft, on the head the worktree is
#     on. A lower task's worktrees are gone (it skips `merge` and runs `extra-cleanup`), so its
#     extra pull requests are found with `gh pr list --head <branch>` from the extra repository's
#     main checkout and its pull requests are read against the branch's ref; its own pull request
#     here is checked and never merged by itself, the top one's merge takes it down;
#     an extra repository with no pull request and no branch, local or on origin, was left unchanged,
#     unless a closed pull request is found on the branch: that one blocks;
#   - every `requires:` of every chain task is resolved: a pull request URL is merged, an issue URL
#     is closed. Every value is a full URL; any other value blocks;
#   - every chain task's `ticket:` is read live: a value that is not a full issue URL, an unreadable
#     ticket, a ticket that must stay open and is closed, and an unticked box under the ticket's
#     `## Acceptance criteria` heading (a box under any other heading is not a criterion) block.
#
# Only `pending` waits inside the step, up to CI_WAIT_SECONDS (default 2100, 35 minutes); `stale`
# counts as pending. A red check, a conflict beyond the pages' pin lines, a closed pull request, a
# draft, a pull request reporting no check at all, an unmet `requires:` or a bad ticket blocks
# through the `refuse` pattern (`spoolway report --block -m`, then a non-zero exit).
#
# One conflict is not a block: a conflict on the task's own pull request that touches the pages'
# `verified_commit:`/`verified:` lines alone exits non-zero without reporting, so the step's
# `on_fail` sends the task to `repin` (the `pin` script, which merges the base keeping the pins).
# A conflict on an extra repository's pull request, or on a lower task's own, blocks: `repin` acts
# on this worktree only. The conflict is classified against the ref `repin` merges: `origin/` of
# the task's `starts_from`, else its `base` (`task_origin_base` in lib.sh, shared with `pins.sh`).
#
# A pull request counts as merged when it reads `MERGED`, whatever the asynchronous merge endpoint
# answers. The endpoint's `status` only ends the wait early (`merged`) or blocks (`failed`); any
# other answer keeps waiting, up to MERGE_WAIT_SECONDS (default 300). Both are read through
# tracker.sh, the tracker module.
#
# The script is idempotent: a resume skips the pull requests that merged, re-reads the rest and
# continues. A merge that fails after an earlier one went in blocks, naming every pull request that
# merged and the one that failed; nothing is reverted.
#
# The ticket closes when the workflow cannot reach it: another repository, an extra-only task, or
# a merge the workflow's marker missed. It closes like the workflow does — a comment naming every
# merged pull request, `completed`, and the same queue-state labels removed. Only when the issue
# lives in the project's own repository does it wait up to 2 minutes for the workflow first. A
# ticket that must stay open (a map, a spec, `ready-for-human`, `close_on_merge: false`) is never
# touched; found closed, it blocks and is not reopened. A spec is an issue that has sub-issues,
# read live from GitHub, the way `materializing-tickets` links a ticket under its spec.
#
# Once a ticket is closed, its run reports close in chain with it: every `run-report` issue the
# ticket's `Origin` lists cite is closed `completed` when every issue citing it in an `Origin` list
# is closed, and gets a "partly corrected" comment, staying open, when one is not (see
# `close_run_reports`).
#
# `on_fail: repin` is for the pin-lines conflict alone. Every other non-zero exit blocks: an exit
# that has not reported a block (an ENVIRONMENT exit, `exit 64`, a `set -e` abort on a `gh` outage)
# reports one from an EXIT trap before the process ends. A task that is not on `merge` reports
# nothing: `own_step` refuses it before anything is done.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

# --- Every exit but one blocks -------------------------------------------------------------------

task_id=${SPOOLWAY_TASK:-}
reported=       # set once a block has been reported
expected_exit=  # set before the one non-zero exit that is not a block: the pin-lines conflict

# report_block <message>: the refusal of handover.sh's pattern. A command step that blocks reports
# it, and its non-zero exit is not routed on `on_fail`: spoolway records the block first and the
# task is already on `blocked` when the process ends. tests/spoolway-merge.test.sh proves the
# order against a real dispatcher.
report_block() {
  reported=1
  if command -v spoolway > /dev/null; then
    spoolway report --block ${task_id:+"$task_id"} -m "$1" > /dev/null 2>&1 || true
  fi
}

# The step carries `on_fail: repin`, which only the pin-lines conflict may reach. Every other
# non-zero exit that has not reported a block yet (an ENVIRONMENT exit, `exit 64`, a `set -e` abort
# on a `gh` outage) reports one here, before the process ends. A task that is not on `merge` (a
# by-hand run that `own_step` refused) is left alone: nothing was done and nothing is reported.
block_on_exit() {
  local rc=$? stage
  trap - EXIT
  [ "$rc" -ne 0 ] || return 0
  [ -z "$reported" ] || return 0
  [ -z "$expected_exit" ] || return 0
  if [ -n "${SPOOLWAY_TASK_FILE:-}" ] && [ -f "$SPOOLWAY_TASK_FILE" ]; then
    stage=$(frontmatter_value "$SPOOLWAY_TASK_FILE" stage 2> /dev/null || true)
    [ "$stage" = merge ] || return 0
  fi
  report_block "merge: the step stopped with exit status $rc before it finished, and only the pages' pin-lines conflict may route to \`repin\`. Read the step's log for the line that says why"
}
trap block_on_exit EXIT

no_arguments merge "$@"
own_step merge

if step_skipped "${SPOOLWAY_TASK_FILE:-}" merge; then
  echo "merge: named in skip_steps, passing at once"
  exit 0
fi

for tool in gh jq; do
  if ! command -v "$tool" > /dev/null; then
    echo "ENVIRONMENT: $tool is not on PATH; the task's pull requests cannot be merged" >&2
    exit 1
  fi
done

task_file=${SPOOLWAY_TASK_FILE:-}
if [ -z "$task_file" ] || [ ! -f "$task_file" ]; then
  echo "ENVIRONMENT: merge: SPOOLWAY_TASK_FILE names no task file" >&2
  exit 1
fi
task_id=${task_id:-$(frontmatter_value "$task_file" id)}

wait_seconds=${CI_WAIT_SECONDS:-2100}
poll_seconds=${CI_POLL_SECONDS:-30}
issue_wait_seconds=${ISSUE_WAIT_SECONDS:-120}
issue_poll_seconds=${ISSUE_POLL_SECONDS:-15}
merge_wait_seconds=${MERGE_WAIT_SECONDS:-300}
merge_poll_seconds=${MERGE_POLL_SECONDS:-5}
case "$wait_seconds$poll_seconds$issue_wait_seconds$issue_poll_seconds$merge_wait_seconds$merge_poll_seconds" in
  *[!0-9]* | "") echo "merge: CI_WAIT_SECONDS, CI_POLL_SECONDS, ISSUE_WAIT_SECONDS, ISSUE_POLL_SECONDS, MERGE_WAIT_SECONDS and MERGE_POLL_SECONDS must be whole numbers of seconds" >&2; exit 64 ;;
esac

cd "$root"

# The queue-state labels the workflow strips on a close. Keep this list equal to the workflow's
# (claude-plugin/templates/github/workflows/spoolway-issues.yml); tests/spoolway-merge.test.sh fails
# when the two differ.
close_labels=(spoolway:in-progress spoolway:review needs-triage needs-info ready-for-agent ready-for-human)

# refuse <message>: block the task through that pattern and exit non-zero. The message is one line:
# newlines become spaces, since `spoolway report -m` records a line.
refuse() {
  local message
  message=$(printf '%s' "$1" | tr '\n\t' '  ' | sed -E 's/  +/ /g')
  echo "merge: $message" >&2
  report_block "$message"
  exit 1
}

# environment <message>: a failure no change of the code caused. The line starts `ENVIRONMENT:`.
environment() {
  echo "ENVIRONMENT: merge: $1" >&2
  report_block "ENVIRONMENT: merge: $1"
  exit 1
}

# The tracker module is sourced here, not beside lib.sh: a failed source there would exit before the
# trap is set, and the step's `on_fail` would send an unreported failure to `repin`.
[ -f "$here/tracker.sh" ] || environment "scripts/spoolway/tracker.sh is missing beside merge.sh. Add \`scripts/spoolway/tracker.sh\` to .spoolway/types.subset when the repository has one, run \`/spoolway-companion:spoolway-types\` and commit what it writes"
# shellcheck source=tracker.sh
. "$here/tracker.sh"

# --- The chain ---------------------------------------------------------------------------------

# task_home: the project home the task file sits in, `queue/<id>.md` or `archive/<id>.md`.
task_home=$(cd "$(dirname "$task_file")/.." && pwd)

# chain_files: every task of the chain, bottom-up: a task is added after the dependencies its own
# `depends_on` names, so the first entry is the lowest and the last is this task.
chain_files=()
seen_ids=()
seen_has() { local want=$1 id; for id in "${seen_ids[@]}"; do [ "$id" = "$want" ] && return 0; done; return 1; }
walk_chain() {
  local file=$1 id dep depfile
  id=$(frontmatter_value "$file" id)
  [ -n "$id" ] || refuse "$file names no \`id:\`; the chain cannot be walked"
  seen_has "$id" && return 0
  seen_ids+=("$id")
  while IFS= read -r dep; do
    [ -n "$dep" ] || continue
    depfile=$task_home/queue/$dep.md
    [ -f "$depfile" ] || depfile=$task_home/archive/$dep.md
    [ -f "$depfile" ] || refuse "the chain names \`$dep\`, and no task file for it is in $task_home/queue or $task_home/archive"
    walk_chain "$depfile"
  done < <(frontmatter_list "$file" depends_on)
  chain_files+=("$file")
}
walk_chain "$task_file"

# branch_for <file>: the branch its pull requests are on.
branch_for() {
  local file=$1 id branch
  branch=$(frontmatter_value "$file" branch)
  if [ -z "$branch" ]; then
    id=$(frontmatter_value "$file" id)
    branch=task/$id
  fi
  printf '%s\n' "$branch"
}

# --- The extra repositories. The same block heads the three extra-* scripts. ---
main_checkout=$(dirname "$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)")
extras=$(companion_env EXTRA_REPOS | tr ', \t' '\n\n\n' | sed '/^$/d' | sed 's#.*/##')

# extra_names_for <file>: sets `extra_names` to the extra repositories the task's `repos` names, in
# the order it lists them. Any other entry is this repository; a second one blocks.
extra_names_for() {
  local file=$1 entry name others=
  extra_names=()
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    name=${entry##*/}
    if [ -n "$extras" ] && grep -qxF -- "$name" <<< "$extras"; then
      extra_names+=("$name")
      continue
    fi
    if [ -n "$others" ]; then
      environment "the task's \`repos\` names \`$others\` and \`$entry\`, and only one entry may be this repository: the extra ones are EXTRA_REPOS in .spoolway/companion.env; fix \`repos\`, EXTRA_REPOS, or queue the task in its own project"
    fi
    others=$entry
  done < <(frontmatter_list "$file" repos)
}

# extra_checkout <name>: the checkout of an extra repository, resolved.
extra_checkout() {
  if [ ! -d "$(dirname "$main_checkout")/$1/.git" ] && [ ! -f "$(dirname "$main_checkout")/$1/.git" ]; then
    environment "no checkout of $1 at $(dirname "$main_checkout")/$1, beside $main_checkout"
  fi
  (cd -P "$(dirname "$main_checkout")/$1" && pwd)
}

# extra_worktree <name> <branch>: where the extra repository's worktree for the branch is cut.
extra_worktree() {
  local top
  top=$(companion_env EXTRA_WORKTREE_ROOT)
  if [ -z "$top" ]; then
    environment "EXTRA_WORKTREE_ROOT is not set in .spoolway/companion.env, and EXTRA_REPOS names extra repositories"
  fi
  case $top in "~"*) top=$HOME${top#"~"} ;; '$HOME'*) top=$HOME${top#'$HOME'} ;; esac
  case $top in /*) ;; *) top=$main_checkout/$top ;; esac
  echo "${top%/}/$1/${2//\//-}"
}

# extra_base <checkout> <base>: the branch of the extra repository a task starts from: the task's
# `base` when its origin has it, else the origin's default branch.
extra_base() {
  if git -C "$1" ls-remote --exit-code -q origin "refs/heads/$2" > /dev/null 2>&1; then echo "$2"; return; fi
  git -C "$1" ls-remote --symref origin HEAD 2> /dev/null | sed -n 's#^ref: refs/heads/\(.*\)\tHEAD$#\1#p'
}
# --- End of the block. ---

# --- Pull requests ------------------------------------------------------------------------------

targets=()   # "<role>|<label>|<dir>|<url>|<state>|<branch>", in merge order; state is `open` or `merged`;
             # branch is set when no worktree of the task is read: the head is read from its ref
all_prs=()   # every pull request found, for the closing-reference search and the comment
pr_seen=()
pr_remember() { local u=$1 p; for p in "${pr_seen[@]}"; do [ "$p" = "$u" ] && return 0; done; pr_seen+=("$u"); all_prs+=("$u"); }

# find_pr <dir> <branch>: sets `found_url` to the open pull request on the branch, else to the most
# recent merged one, and `found_state` to `open` or `merged`; both empty when there is none.
find_pr() {
  local dir=$1 branch=$2
  found_url= found_state=
  found_url=$(open_pull_request "$dir" "$branch" 2> /dev/null || true)
  if [ -n "$found_url" ]; then found_state=open; return; fi
  found_url=$(cd "$dir" && gh pr list --head "$branch" --state merged --json url --jq '.[0].url // empty' 2> /dev/null || true)
  if [ -n "$found_url" ]; then found_state=merged; fi
}

top_file=${chain_files[$((${#chain_files[@]} - 1))]}
for file in "${chain_files[@]}"; do
  id=$(frontmatter_value "$file" id)
  branch=$(branch_for "$file")
  base_branch=$(task_base "$file")
  lower=1
  [ "$file" = "$top_file" ] && lower=
  extra_names_for "$file"
  for name in "${extra_names[@]}"; do
    checkout=$(extra_checkout "$name")
    path=$(extra_worktree "$name" "$branch")
    ref_branch=
    if [ -n "$lower" ] && ! on_branch "$path" "$branch"; then
      # A lower task skips `merge` and runs `extra-cleanup`, so its worktree is gone: its pull
      # requests are looked up from the extra repository's main checkout and read against the
      # branch's ref there.
      path=$checkout ref_branch=$branch
    elif ! on_branch "$path" "$branch"; then
      environment "the task names $name and $path is not a worktree on $branch"
    fi
    find_pr "$path" "$branch"
    if [ -z "$found_url" ]; then
      # extra-handover opens no pull request for a repository the task changed nothing in.
      ebase=$(extra_base "$checkout" "$base_branch")
      git -C "$checkout" fetch -q origin "$ebase" 2> /dev/null || true
      if [ -n "$ref_branch" ]; then
        # A closed pull request is a lower task's work that was dropped, even with its branch
        # deleted: it is a target, and check_target blocks on its state.
        found_url=$(cd "$path" && gh pr list --head "$branch" --state closed --json url --jq '.[0].url // empty' 2> /dev/null || true)
        if [ -n "$found_url" ]; then
          targets+=("lower|the $name pull request of \`$id\`|$path|$found_url|open|$ref_branch")
          pr_remember "$found_url"
          continue
        fi
        # No worktree: extra-handover pushes nothing for a repository the task left unchanged and
        # extra-cleanup then deletes the local branch, so a branch on neither side is a task that
        # changed nothing here. Otherwise compare the branch's ref.
        if ! git -C "$checkout" rev-parse -q --verify "refs/heads/$branch" > /dev/null; then
          rc_ls=0
          git -C "$checkout" ls-remote --exit-code -q origin "refs/heads/$branch" > /dev/null 2>&1 || rc_ls=$?
          if [ "$rc_ls" -eq 2 ]; then
            echo "merge: $name changes nothing for \`$id\`; no pull request or branch there"
            continue
          fi
        fi
        if [ -n "$ebase" ] && git -C "$checkout" rev-parse -q --verify "refs/heads/$branch" > /dev/null \
          && git -C "$checkout" rev-parse -q --verify "origin/$ebase" > /dev/null \
          && git -C "$checkout" diff --quiet "origin/$ebase" "refs/heads/$branch"; then
          echo "merge: $name changes nothing for \`$id\`; no pull request there"
          continue
        fi
      elif [ -n "$ebase" ] && git -C "$path" rev-parse -q --verify "origin/$ebase" > /dev/null \
        && git -C "$path" diff --quiet "origin/$ebase" HEAD; then
        echo "merge: $name changes nothing for \`$id\`; no pull request there"
        continue
      fi
      refuse "no pull request is open or merged on \`$branch\` in $name, and the task \`$id\` changes it"
    fi
    targets+=("extra:$name|the $name pull request of \`$id\`|$path|$found_url|$found_state|$ref_branch")
    pr_remember "$found_url"
  done
  if [ -z "$lower" ]; then
    # Looked up before `task_unchanged`, which also holds once the local base contains the merge:
    # a rerun must still name the pull request it merged.
    find_pr "$root" "$branch"
    if [ -z "$found_url" ]; then
      if task_unchanged "$root" "$task_file"; then
        echo "merge: nothing changed in this repository, so this task has no pull request here"
        continue
      fi
      refuse "no pull request is open or merged on \`$branch\` in this repository"
    fi
    targets+=("app|this task's own pull request|$root|$found_url|$found_state|")
    pr_remember "$found_url"
  else
    # Merged by the top pull request's stack, so a target to check and never one to merge: read
    # against its branch's ref, since its worktree may be gone. A task that changed nothing here
    # has none.
    find_pr "$root" "$branch"
    if [ -z "$found_url" ]; then
      found_url=$(cd "$root" && gh pr list --head "$branch" --state closed --json url --jq '.[0].url // empty' 2> /dev/null || true)
      [ -z "$found_url" ] || found_state=open
    fi
    if [ -n "$found_url" ]; then
      targets+=("lower|the pull request of \`$id\`|$root|$found_url|$found_state|$branch")
      pr_remember "$found_url"
    fi
  fi
done

# --- The tickets: read before anything merges, closed after ------------------------------------

issue_number() { printf '%s\n' "$1" | sed -E 's#^https://github\.com/[^/]+/[^/]+/issues/([0-9]+)$#\1#'; }

# closing_pr <ticket>: the pull request among all of them whose closing references hold the ticket,
# as its URL, or nothing.
closing_pr() {
  local ticket=$1 url want refs
  want="$(issue_repo "$ticket")#$(issue_number "$ticket")"
  for url in "${all_prs[@]}"; do
    [ -n "$url" ] || continue
    refs=$(gh pr view "$url" --json closingIssuesReferences \
      --jq '.closingIssuesReferences[]? | if (.repository.nameWithOwner // "") == "" then "#\(.number)" else "\(.repository.nameWithOwner)#\(.number)" end' 2> /dev/null || true)
    if printf '%s\n' "$refs" | grep -qxF "$want" || printf '%s\n' "$refs" | grep -qxF "#$(issue_number "$ticket")"; then
      echo "$url"; return
    fi
  done
}

project_repo=$(cd "$root" && gh repo view --json nameWithOwner --jq '.nameWithOwner // empty' 2> /dev/null || true)

# acceptance_unticked <body>: the unticked boxes under the body's `## Acceptance criteria` heading,
# each as `  <line>: <text>`, joined by `; `. A box under any other heading is not a criterion.
acceptance_unticked() {
  printf '%s\n' "$1" | awk '
    /^[ \t]*#+[ \t]/ {
      line = $0; sub(/^[ \t]*/, "", line); match(line, /^#+/); lvl = RLENGTH
      h = tolower(line); gsub(/^#+[ \t]+|[ \t]+$/, "", h)
      if (h == "acceptance criteria") { in_ac = 1; ac_lvl = lvl } else if (in_ac && lvl <= ac_lvl) { in_ac = 0 }
      next
    }
    in_ac && /^[ \t]*[-*] \[ \]/ { print "  " NR ": " $0 }
  ' | tr '\n' ';'
}

# ticket_read <task-file>: reads the task's `ticket:` live. Succeeds with `ticket`, `ticket_task`,
# `issue_state`, `issue_labels`, `issue_body` and `must_stay` set (1 when the ticket is never
# closed here: `close_on_merge: false`, a map, `ready-for-human`, or a spec, an issue that has
# sub-issues, which `materializing-tickets` links under it); `ticket` is empty when the task names
# none. It is called plain, never as an `if` or `||` condition, so that `set -e` still aborts it. A value that is no issue URL, an unreadable ticket and an unreadable sub-issue
# list block.
ticket_read() {
  local file=$1 info subs repo
  ticket_task=$(frontmatter_value "$file" id)
  ticket=$(frontmatter_value "$file" ticket)
  [ -n "$ticket" ] || return 0
  if ! issue_url "$ticket"; then
    refuse "the task \`$ticket_task\` names its ticket as \`$ticket\`, which is not a full issue URL; nothing can be closed"
  fi
  if ! info=$(gh issue view "$ticket" --json state,labels,body 2> /dev/null); then
    refuse "could not read the ticket $ticket of the task \`$ticket_task\`"
  fi
  issue_state=$(printf '%s' "$info" | jq -r '.state // empty')
  issue_labels=$(printf '%s' "$info" | jq -r '.labels[]?.name // empty')
  issue_body=$(printf '%s' "$info" | jq -r '.body // ""')

  must_stay=0
  [ "$(frontmatter_value "$file" close_on_merge)" = false ] && must_stay=1
  if printf '%s\n' "$issue_labels" | grep -qxF wayfinder:map; then must_stay=1; fi
  if printf '%s\n' "$issue_labels" | grep -qxF ready-for-human; then must_stay=1; fi
  repo=$(issue_repo "$ticket")
  if ! subs=$(gh api "repos/$repo/issues/$(issue_number "$ticket")/sub_issues?per_page=1" --jq 'length' 2> /dev/null); then
    refuse "could not read the sub-issues of the ticket $ticket of the task \`$ticket_task\`; a spec must never be closed, and nothing can tell whether it is one"
  fi
  case $subs in
    "" | *[!0-9]*) refuse "the sub-issues of the ticket $ticket of the task \`$ticket_task\` read as \`$subs\`, not a count" ;;
    0) ;;
    *) must_stay=1 ;;
  esac
}

# ticket_gate: what must hold of the ticket `ticket_read` just read, before and after the merges.
# A ticket that must stay open and is closed blocks, and is not reopened. A ticket that closes
# blocks while an acceptance criterion is unticked.
ticket_gate() {
  local pr unticked
  if [ "$issue_state" = CLOSED ]; then
    if [ "$must_stay" = 1 ]; then
      pr=$(closing_pr "$ticket")
      refuse "$ticket of the task \`$ticket_task\` must stay open and is closed${pr:+, closing-referenced by $pr}. It was not reopened: that is a person's"
    fi
    return
  fi
  [ "$must_stay" = 0 ] || return 0
  unticked=$(acceptance_unticked "$issue_body")
  if [ -n "$unticked" ]; then
    refuse "$ticket still has unticked acceptance criteria; not closed: $unticked"
  fi
}

# --- Pre-flight ---------------------------------------------------------------------------------

if git -C "$root" remote get-url origin > /dev/null 2>&1; then
  git -C "$root" fetch -q origin "$(task_origin_base "$task_file")" 2> /dev/null \
    || echo "merge: could not fetch origin/$(task_origin_base "$task_file"); a conflict will be classified against the local ref" >&2
fi

# requires_state <value>: sets `requires_verdict` to clear, pending or blocked, and
# `requires_detail` to why. A value that is not a full pull-request or issue URL is always blocked.
requires_state() {
  local value=$1 state
  requires_verdict=blocked requires_detail=""
  if pr_url "$value"; then
    state=$(gh pr view "$value" --json state --jq '.state // empty' 2> /dev/null || true)
    case $state in
      MERGED) requires_verdict=clear ;;
      OPEN) requires_verdict=pending requires_detail="\`$value\` is still open, not merged" ;;
      "") requires_detail="\`$value\` could not be read, and \`requires:\` names a pull request that must be merged" ;;
      *) requires_detail="\`$value\` is $state, not merged, and \`requires:\` names a pull request that must be merged" ;;
    esac
    return
  fi
  if issue_url "$value"; then
    state=$(gh issue view "$value" --json state --jq '.state // empty' 2> /dev/null || true)
    case $state in
      CLOSED) requires_verdict=clear ;;
      OPEN) requires_verdict=pending requires_detail="\`$value\` is still open, not closed" ;;
      "") requires_detail="\`$value\` could not be read, and \`requires:\` names an issue that must be closed" ;;
      *) requires_detail="\`$value\` is $state, not closed, and \`requires:\` names an issue that must be closed" ;;
    esac
    return
  fi
  requires_detail="\`$value\` in \`requires:\` is not a full pull request or issue URL; nothing can be read from it (write \`https://github.com/<owner>/<repo>/pull/<n>\` or \`.../issues/<n>\`)"
}

# pin_conflict_only <dir> <base-ref>: succeeds when merging <base-ref> into <dir>'s HEAD conflicts
# only in the pages' `verified_commit:`/`verified:` lines.
pin_conflict_only() {
  local dir=$1 ref=$2 rc
  git -C "$dir" rev-parse -q --verify "$ref" > /dev/null || return 1
  rc=0
  merge_conflicts "$dir" "$ref" || rc=$?
  case $rc in
    0) [ "${#conflict_files[@]}" -gt 0 ] && conflicts_only_pins "$dir" "$conflict_tree" "$ref" "${conflict_files[@]}" ;;
    *) return 1 ;;
  esac
}

base_ref=origin/$(task_origin_base "$task_file")

# Every chain task's ticket is read now, before the first pull request merges.
for file in "${chain_files[@]}"; do
  ticket_read "$file"
  [ -z "$ticket" ] || ticket_gate
done

start=$SECONDS
while true; do
  blocked_msg= wait_more= pin_conflict= wait_detail=

  for file in "${chain_files[@]}"; do
    id=$(frontmatter_value "$file" id)
    while IFS= read -r req; do
      [ -n "$req" ] || continue
      requires_state "$req"
      case $requires_verdict in
        clear) ;;
        pending) wait_more=1 wait_detail="the task \`$id\` still waits on $requires_detail" ;;
        *) blocked_msg="the task \`$id\` waits on $requires_detail" ;;
      esac
      [ -z "$blocked_msg" ] || break
    done < <(frontmatter_list "$file" requires)
    [ -z "$blocked_msg" ] || break
  done

  if [ -z "$blocked_msg" ]; then
    for t in "${targets[@]}"; do
      IFS='|' read -r role label dir url built ref_branch <<< "$t"
      [ "$built" = merged ] && continue
      check_target "$label" "$dir" "$url" "$ref_branch"
      case $state in
        green) ;;
        pending | stale)
          wait_more=1
          wait_detail="$label is not clear yet, $url$detail" ;;
        conflicting)
          if [ "$role" = app ] && pin_conflict_only "$root" "$base_ref"; then
            pin_conflict=1
          elif [ "$role" = app ]; then
            blocked_msg="$label is CONFLICTING with its base, $url. It is not the pages' pin lines alone: a person resolves it"
          else
            blocked_msg="$label is CONFLICTING with its base, $url. \`repin\` acts on this worktree only: a person resolves it"
          fi ;;
        draft)
          blocked_msg="$label is a draft, $url" ;;
        closed)
          blocked_msg="$label is not open, $url" ;;
        none)
          blocked_msg="$label reports no check at all, $url. Nothing to wait for is not a pass" ;;
        red)
          blocked_msg="$label has failing checks, $url:$detail" ;;
        *)
          blocked_msg="$label is $state, $url:$detail" ;;
      esac
      [ -z "$blocked_msg" ] || break
    done
  fi

  if [ -n "$blocked_msg" ]; then
    refuse "$blocked_msg"
  fi
  if [ -n "$pin_conflict" ]; then
    echo "merge: this pull request conflicts with $base_ref only in the pages' \`verified_commit:\`/\`verified:\` lines. The \`repin\` step merges the base keeping this branch's pins and moves them; the task goes there" >&2
    expected_exit=1
    exit 1
  fi
  if [ -z "$wait_more" ]; then
    break
  fi
  if [ $((SECONDS - start)) -ge "$wait_seconds" ]; then
    refuse "the pre-flight is not clear after ${wait_seconds}s (${wait_detail:-unfinished checks or an unmet \`requires:\`}). Nothing was merged"
  fi
  sleep "$poll_seconds"
done

# --- The merges ---------------------------------------------------------------------------------

merged_urls=()
merged_has() { local u=$1 p; for p in "${merged_urls[@]}"; do [ "$p" = "$u" ] && return 0; done; return 1; }

# reads_merged <dir> <url>: succeeds when the pull request reads `MERGED`. Leaves `tracker_state`
# set to what it read.
reads_merged() { tracker_pr_state "$1" "$2" && [ "$tracker_state" = MERGED ]; }

# merge_async <dir> <url> <head>: one PUT to the asynchronous merge endpoint, then its uuid polled
# until the pull request reads `MERGED` or the endpoint says `merged`. Sets `merge_failure` and
# returns non-zero when the endpoint says `failed` or the wait runs out.
merge_async() {
  local dir=$1 url=$2 head=$3 repo n out uuid last started
  repo=$(pr_repo "$url")
  n=$(pr_number "$url")
  if ! out=$(cd "$dir" && gh api --method PUT "repos/$repo/pulls/$n/merge-async" \
    -f merge_method=merge -f sha="$head" 2>&1); then
    reads_merged "$dir" "$url" && return 0
    merge_failure=$out
    return 1
  fi
  if [ "$(printf '%s' "$out" | jq -r '.status // empty' 2> /dev/null || true)" = merged ]; then
    return 0
  fi
  uuid=$(printf '%s' "$out" | jq -r '.details.uuid // .uuid // empty' 2> /dev/null || true)
  if [ -z "$uuid" ]; then
    reads_merged "$dir" "$url" && return 0
    merge_failure="the merge endpoint answered without a uuid: $out"
    return 1
  fi
  started=$SECONDS
  while true; do
    tracker_merge_outcome "$dir" "$repo" "$n" "$uuid" || true
    case $tracker_merge_status in
      merged) return 0 ;;
      "") last="nothing readable: $tracker_merge_message" ;;
      404) last="HTTP 404 ($tracker_merge_message)" ;;
      *) last="status \`$tracker_merge_status\`" ;;
    esac
    reads_merged "$dir" "$url" && return 0
    if [ "$tracker_merge_status" = failed ]; then
      merge_failure="the merge request $uuid answered \`failed\`: ${tracker_merge_message:-no message}"
      return 1
    fi
    if [ $((SECONDS - started)) -ge "$merge_wait_seconds" ]; then
      merge_failure="$url reads ${tracker_state:-unreadable}, not MERGED, after ${merge_wait_seconds}s; the merge request $uuid last answered $last"
      return 1
    fi
    sleep "$merge_poll_seconds"
  done
}

for t in "${targets[@]}"; do
  IFS='|' read -r role label dir url built ref_branch <<< "$t"
  # A lower task's own pull request is merged by the top one's stack: it was checked, never merged here.
  [ "$role" = lower ] && continue
  pr_state=$(cd "$dir" && gh pr view "$url" --json state --jq '.state // empty' 2> /dev/null || true)
  if [ "$built" = merged ] || [ "$pr_state" = MERGED ]; then
    echo "merge: $url is already merged; skipping it"
    merged_has "$url" || merged_urls+=("$url")
    continue
  fi
  check_target "$label" "$dir" "$url" "$ref_branch"
  if [ "$state" != green ]; then
    refuse "merged so far: ${merged_urls[*]:-none}. $label is now $state, $url$detail. Nothing more was merged"
  fi
  head=$target_head
  if ! merge_async "$dir" "$url" "$head"; then
    refuse "merged so far: ${merged_urls[*]:-none}. $url failed to merge: $merge_failure. Nothing was reverted"
  fi
  echo "merge: merged $url at $head"
  merged_has "$url" || merged_urls+=("$url")
done

# The pull requests the top pull request's stack took down with it are merged without a target of
# their own. Read every pull request found again, so a successful resume names them all.
for url in "${all_prs[@]}"; do
  [ -n "$url" ] || continue
  merged_has "$url" && continue
  if [ "$(gh pr view "$url" --json state --jq '.state // empty' 2> /dev/null || true)" = MERGED ]; then
    merged_urls+=("$url")
  fi
done

if [ "${#merged_urls[@]}" -eq 0 ]; then
  echo "merge: no pull request merged; the task changes only extra repositories or nothing here"
fi
merged_text=$(printf '%s, ' "${merged_urls[@]}" 2> /dev/null || true)
merged_text=${merged_text%, }

# origin_urls: reads one or more `gh issue view --json body,comments` documents' worth of JSON on
# stdin and prints every issue URL an `Origin` list cites, one per line. An `Origin` list is the
# bullet lines that follow a line starting `Origin` and ending in a colon, in the body and in each
# comment; it ends at the first line that is not a bullet. Only a bare issue URL counts: a
# `#issuecomment-` URL (a digest finding) is ignored.
origin_urls() {
  jq -r '(.body // ""), "", (.comments[]? | (.body // ""), "")' | tr -d '\r' | awk '
    /^Origin.*:[ \t]*$/ { on = 1; next }
    on && /^- https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/issues\/[0-9]+[ \t]*$/ { sub(/[ \t]+$/, ""); print substr($0, 3); next }
    on && /^- / { next }
    { on = 0 }'
}

# close_run_reports <ticket>: the ticket is closed. Every `run-report` issue its `Origin` lists cite
# is closed `completed` when every issue citing it in an `Origin` list is closed, with the same
# labels removed as the ticket and `run-report` kept; with one still open it gets a "partly
# corrected" comment and stays open. The issues citing a report are the sources of its
# `cross-referenced` timeline events, read live in whatever repository they live; one that cannot be
# read counts as open. A report that cannot be read, or that is not labelled `run-report`, is left
# alone. A report that cannot be closed blocks, naming it.
close_run_reports() {
  local ticket=$1 info report rinfo repo n sources src sinfo state rlabel comment
  local reports citing open_targets closed_text open_text label
  if ! info=$(gh issue view "$ticket" --json body,comments 2> /dev/null); then
    refuse "$ticket was closed, but its Origin lists could not be read, so its run reports were not closed"
  fi
  reports=$(printf '%s' "$info" | origin_urls | sort -u)
  for report in $reports; do
    [ "$report" != "$ticket" ] || continue
    if ! rinfo=$(gh issue view "$report" --json state,labels,body,comments 2> /dev/null); then
      echo "merge: $report, cited by the Origin of $ticket, could not be read; left alone"
      continue
    fi
    if ! printf '%s' "$rinfo" | jq -e 'any(.labels[]?; .name == "run-report")' > /dev/null 2>&1; then
      echo "merge: $report is not labelled run-report; left alone"
      continue
    fi
    state=$(printf '%s' "$rinfo" | jq -r '.state // empty')
    if [ "$state" != OPEN ]; then
      echo "merge: run report $report is already ${state:-unreadable}"
      continue
    fi
    rlabel=$(printf '%s' "$rinfo" | jq -r '.labels[]?.name // empty')

    citing=("$ticket") open_targets=()
    repo=$(issue_repo "$report")
    n=$(issue_number "$report")
    if sources=$(gh api "repos/$repo/issues/$n/timeline" --paginate \
      --jq '.[] | select(.event == "cross-referenced") | .source.issue | select(. != null and .pull_request == null) | .html_url' 2> /dev/null); then
      while IFS= read -r src; do
        [ -n "$src" ] || continue
        [ "$src" != "$ticket" ] && [ "$src" != "$report" ] || continue
        issue_url "$src" || continue
        if ! sinfo=$(gh issue view "$src" --json state,body,comments 2> /dev/null); then
          open_targets+=("$src (could not be read)")
          continue
        fi
        printf '%s' "$sinfo" | origin_urls | grep -qxF "$report" || continue
        if [ "$(printf '%s' "$sinfo" | jq -r '.state // empty')" = CLOSED ]; then
          citing+=("$src")
        else
          open_targets+=("$src")
        fi
      done < <(printf '%s\n' "$sources" | sort -u)
    else
      open_targets+=("its cross-references (could not be read)")
    fi

    if [ "${#open_targets[@]}" -gt 0 ]; then
      open_text=$(printf '%s, ' "${open_targets[@]}")
      comment="**spoolway:** partly corrected by $ticket; still open on ${open_text%, }."
      if printf '%s' "$rinfo" | jq -e --arg c "$comment" 'any(.comments[]?; .body == $c)' > /dev/null 2>&1; then
        echo "merge: run report $report already carries the partly-corrected comment for $ticket"
        continue
      fi
      gh issue comment "$report" --body "$comment" > /dev/null \
        || refuse "$ticket was closed, but the run report $report could not take its partly-corrected comment"
      echo "merge: left run report $report open: $comment"
      continue
    fi

    closed_text=$(printf '%s, ' "${citing[@]}")
    comment="**spoolway:** corrected by ${closed_text%, }, merged in ${merged_text:-no pull request of this repository}."
    gh issue comment "$report" --body "$comment" > /dev/null \
      || refuse "could not comment on the run report $report; it was not closed"
    gh issue close "$report" --reason completed > /dev/null \
      || refuse "could not close the run report $report, cited by $ticket"
    for label in "${close_labels[@]}"; do
      printf '%s\n' "$rlabel" | grep -qxF "$label" || continue
      gh issue edit "$report" --remove-label "$label" > /dev/null \
        || refuse "the run report $report was closed, but the label \`$label\` could not be removed"
    done
    if [ "$(gh issue view "$report" --json state --jq '.state // empty' 2> /dev/null || true)" != CLOSED ]; then
      refuse "the run report $report did not read back as closed"
    fi
    echo "merge: closed run report $report: $comment"
  done
}

# --- The tickets, closed ------------------------------------------------------------------------

for file in "${chain_files[@]}"; do
  ticket_read "$file"
  [ -n "$ticket" ] || continue
  ticket_gate
  if [ "$issue_state" = CLOSED ]; then
    echo "merge: $ticket is already closed"
    close_run_reports "$ticket"
    continue
  fi
  if [ "$must_stay" = 1 ]; then
    echo "merge: $ticket stays open: the task does not close it"
    continue
  fi

  if [ -n "$project_repo" ] && [ "$project_repo" = "$(issue_repo "$ticket")" ]; then
    started=$SECONDS
    while [ "$issue_state" = OPEN ] && [ $((SECONDS - started)) -lt "$issue_wait_seconds" ]; do
      sleep "$issue_poll_seconds"
      issue_state=$(gh issue view "$ticket" --json state --jq '.state // empty' 2> /dev/null || echo OPEN)
    done
  fi
  if [ "$issue_state" = CLOSED ]; then
    echo "merge: $ticket was closed by the workflow"
    close_run_reports "$ticket"
    continue
  fi

  comment="**spoolway:** merged in ${merged_text:-no pull request of this repository}."
  gh issue comment "$ticket" --body "$comment" > /dev/null \
    || refuse "could not comment on $ticket; nothing was closed"
  gh issue close "$ticket" --reason completed > /dev/null \
    || refuse "could not close $ticket"
  for label in "${close_labels[@]}"; do
    printf '%s\n' "$issue_labels" | grep -qxF "$label" || continue
    gh issue edit "$ticket" --remove-label "$label" > /dev/null \
      || refuse "$ticket was closed, but the label \`$label\` could not be removed"
  done
  if [ "$(gh issue view "$ticket" --json state --jq '.state // empty' 2> /dev/null || true)" != CLOSED ]; then
    refuse "$ticket did not read back as closed"
  fi
  echo "merge: closed $ticket: $comment"
  close_run_reports "$ticket"
done

echo "merge: every pull request of the chain is merged${merged_text:+ ($merged_text)}; every ticket that closes did"
