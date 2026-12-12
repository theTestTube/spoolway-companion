#!/usr/bin/env bash
# The mechanical half of the worktree-prune skill.
#
# `audit` lists every herdr workspace that is a linked worktree, except task worktrees, as one
# tab-separated line: workspace id, repository, checkout path, branch, changed-file count,
# local-only commit count, in-base, pull requests, agents, class.
#
# Read-only: it calls no mutating herdr command and writes nothing. It calls `herdr workspace
# list` and `herdr agent list` only.
#
# Usage: worktree-prune.sh audit
#
# A branch detached from its name is printed as its short commit. The repository is
# `OWNER/REPO`, read from the checkout's `origin` URL, and empty when it is not a hosted
# repository. Pull requests are `#<number> <state>`, comma-separated, empty when none.
#
# The base is the checkout's `origin/HEAD`. `in-base` is `yes` when HEAD is an ancestor of the
# base. The class:
#   `pending`  a change outside `.scratch/`, a commit on no remote, or an open pull request;
#   `done`     a merged or closed pull request, or a HEAD that is in the base and behind its tip;
#   `ask`      everything else, a clean checkout sitting at its base included.
#
# A checkout under a `*/worktrees/task-*` root is left out: the pipeline owns those.
#
# Agents are each live agent in the workspace as `kind · session id · title`, comma-separated,
# empty when the workspace holds none. The class never depends on them: reading their screens and
# downgrading a `done` workspace to `ask` is the agent's judgement, in SKILL.md.

set -u

usage() {
  echo "usage: worktree-prune.sh audit" >&2
  exit 64
}

require() {
  command -v "$1" > /dev/null || { echo "worktree-prune: $1 is not on PATH" >&2; exit 1; }
}

# repo_of <url>: `OWNER/REPO` from an origin URL, nothing when it is not a hosted repository.
repo_of() {
  local url=$1 rest host path
  case $url in
    *://*) rest=${url#*://}; host=${rest%%/*}; path=${rest#*/} ;;
    *@*:*) rest=${url#*:}; host=${url%%:*}; host=${host##*@}; path=$rest ;;
    *) return 0 ;;
  esac
  case $host in *.*) ;; *) return 0 ;; esac
  path=${path%.git}
  path=${path%/}
  case $path in */*) printf '%s\n' "$path" ;; *) return 0 ;; esac
}

# changed_outside_scratch <checkout>: changed files whose path is not under `.scratch/`.
changed_outside_scratch() {
  local line count=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    line=${line:3}
    case $line in .scratch/*) continue ;; esac
    count=$((count + 1))
  done <<< "$(git -C "$1" status --porcelain --untracked-files=all 2> /dev/null)"
  printf '%s\n' "$count"
}

require herdr
require jq
require git

[ $# -ge 1 ] || usage
case $1 in audit) ;; *) usage ;; esac

workspaces=$(herdr workspace list 2> /dev/null) || true
[ -n "$workspaces" ] || exit 0

# One `workspace_id<TAB>kind · session id · title` row per live agent. Empty when herdr reports
# no agent, or none at all. The agent list is read once, before the workspace loop.
agents=$(herdr agent list 2> /dev/null) || true
agent_rows=$(printf '%s\n' "$agents" | jq -r '
  .result.agents[]?
  | [ .workspace_id,
      ((.agent // .display_agent // "") + " · " + (.agent_session.value // "") + " · " + (.title // .terminal_title // ""))
    ]
  | @tsv' 2> /dev/null) || true

rows=$(printf '%s\n' "$workspaces" | jq -r '
  .result.workspaces[]?
  | select(.worktree.is_linked_worktree == true)
  | [.workspace_id, (.worktree.checkout_path // "")]
  | @tsv' 2> /dev/null) || true
[ -n "$rows" ] || exit 0

while IFS=$'\t' read -r workspace path; do
  [ -n "$path" ] || continue
  case $path in */worktrees/task-*) continue ;; esac
  [ -d "$path" ] || continue

  branch=$(git -C "$path" rev-parse --abbrev-ref HEAD 2> /dev/null) || branch=""
  if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
    branch=$(git -C "$path" rev-parse --short HEAD 2> /dev/null) || branch=""
  fi

  changed=$(changed_outside_scratch "$path")

  localonly=$(git -C "$path" rev-list --count HEAD --not --remotes 2> /dev/null) || localonly=0
  case $localonly in ''|*[!0-9]*) localonly=0 ;; esac

  base_ref=$(git -C "$path" symbolic-ref -q refs/remotes/origin/HEAD 2> /dev/null) || base_ref=""
  in_base=no
  at_base=no
  if [ -n "$base_ref" ]; then
    if git -C "$path" merge-base --is-ancestor HEAD "$base_ref" 2> /dev/null; then
      in_base=yes
    fi
    head_sha=$(git -C "$path" rev-parse HEAD 2> /dev/null) || head_sha=""
    base_sha=$(git -C "$path" rev-parse "$base_ref" 2> /dev/null) || base_sha=""
    [ -n "$head_sha" ] && [ "$head_sha" = "$base_sha" ] && at_base=yes
  fi

  url=$(git -C "$path" remote get-url origin 2> /dev/null) || url=""
  repo=$(repo_of "$url")

  prs=""
  prjson=""
  case $branch in
    '') ;;
    *) if [ -n "$repo" ]; then
         prjson=$(cd "$path" && gh pr list --state all --json number,state --head "$branch" --repo "$repo" 2> /dev/null) || prjson=""
       else
         prjson=$(cd "$path" && gh pr list --state all --json number,state --head "$branch" 2> /dev/null) || prjson=""
       fi ;;
  esac
  prs=$(printf '%s' "$prjson" | jq -r '[.[]? | "#\(.number) \(.state | ascii_downcase)"] | join(",")' 2> /dev/null) || prs=""

  class=ask
  if [ "$changed" -gt 0 ] || [ "$localonly" -gt 0 ] || printf '%s' "$prs" | grep -q 'open'; then
    class=pending
  elif printf '%s' "$prs" | grep -qE 'merged|closed'; then
    class=done
  elif [ "$in_base" = yes ] && [ "$at_base" = no ]; then
    class=done
  fi

  agents_for=$(printf '%s\n' "$agent_rows" | awk -F '\t' -v w="$workspace" '$1 == w { if (n++) printf ", "; printf "%s", $2 } END { if (n) printf "\n" }')

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$workspace" "$repo" "$path" "$branch" "$changed" "$localonly" "$in_base" "$prs" "$agents_for" "$class"
done <<< "$rows"

exit 0
