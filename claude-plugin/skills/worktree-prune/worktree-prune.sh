#!/usr/bin/env bash
# The mechanical half of the worktree-prune skill.
#
# `audit` lists every herdr workspace that is a linked worktree, except task worktrees, as one
# tab-separated line: workspace id, repository, checkout path, branch, changed-file count,
# local-only commit count, in-base, pull requests, agents, class. It ends with a section listing
# the per-path plugin records in Claude Code's installed-plugins file whose directory is gone: a
# `# stale plugin records` line, then one tab-separated `plugin id, project path, revision` line
# each. `audit` reads that file and never edits it. No stale record, or no file, means no section.
#
# `remove <workspace>...` re-reads each named workspace and refuses any that is not `done`, with
# a non-zero exit and the workspace named. Each `done` one has its non-empty `.scratch/` archived
# into the main checkout, is removed through `herdr worktree remove --workspace <id>` (never
# `--force`), and is confirmed gone from the filesystem and from git's worktree list.
#
# Read-only except `remove`: `audit` calls no mutating herdr command and writes nothing. Both call
# `herdr workspace list` and `herdr agent list`; `audit` runs no other command, and also reads
# Claude Code's installed-plugins file for its stale-record section.
#
# Usage: worktree-prune.sh audit
#        worktree-prune.sh remove <workspace>...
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
# downgrading a `done` workspace to `ask` is the agent's judgement, in SKILL.md. `remove` archives
# each removed checkout's `.scratch/` under the main checkout's `.scratch/worktree-prune/<id>/`.

set -u

usage() {
  echo "usage: worktree-prune.sh audit" >&2
  echo "       worktree-prune.sh remove <workspace>..." >&2
  exit 64
}

require() {
  command -v "$1" > /dev/null || { echo "worktree-prune: $1 is not on PATH" >&2; exit 1; }
}

# workspace_rows: one `<workspace id><TAB><checkout path><TAB><main checkout>` line per herdr
# workspace that is a linked worktree. Read-only; one `herdr workspace list` call.
workspace_rows() {
  local workspaces
  workspaces=$(herdr workspace list 2> /dev/null) || return 0
  printf '%s\n' "$workspaces" | jq -r '
    .result.workspaces[]?
    | select(.worktree.is_linked_worktree == true)
    | [.workspace_id, (.worktree.checkout_path // ""), (.worktree.repo_root // "")]
    | @tsv' 2> /dev/null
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

# main_checkout <path> <repo_root>: the main checkout of the repository a worktree belongs to.
# herdr's `repo_root` when it gave one, else the parent of the checkout's git common directory.
main_checkout() {
  local path=$1 root=$2
  if [ -n "$root" ]; then printf '%s\n' "$root"; return; fi
  dirname "$(git -C "$path" rev-parse --path-format=absolute --git-common-dir 2> /dev/null)"
}

# inspect <path>: read a checkout and print its audit fields as one line, read-only, separated by
# the ASCII unit separator so an empty field keeps its place: repository, branch, changed files,
# local-only commits, in-base, requests, class.
inspect() {
  local path=$1 branch changed localonly base_ref in_base at_base url repo prs prjson class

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

  printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\n' \
    "$repo" "$branch" "$changed" "$localonly" "$in_base" "$prs" "$class"
}

# installed_plugins: Claude Code's per-path plugin registry, under `CLAUDE_CONFIG_DIR`.
installed_plugins() {
  printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
}

# stale_plugin_records: one tab-separated line per project-scope record in the installed-plugins
# file whose `projectPath` no longer exists: plugin id, project path, short revision. Reads the
# file only; prints nothing when it is absent or holds no stale record.
stale_plugin_records() {
  local file id path rev
  file=$(installed_plugins)
  [ -f "$file" ] || return 0
  while IFS=$'\t' read -r id path rev; do
    [ -n "$path" ] || continue
    [ -e "$path" ] && continue
    printf '%s\t%s\t%s\n' "$id" "$path" "$rev"
  done < <(jq -r '
    .plugins // {} | to_entries[]? as $p
    | $p.value[]?
    | select(type == "object")
    | select(.scope == "project")
    | [ $p.key, (.projectPath // ""), ((.gitCommitSha // .version // "") | tostring | .[0:12]) ]
    | @tsv' "$file" 2> /dev/null)
}

# cmd_audit: print the table described at the top of this file. Writes nothing.
cmd_audit() {
  local agents agent_rows rows workspace path root line
  local repo branch changed localonly in_base prs class agents_for
  local stale

  agents=$(herdr agent list 2> /dev/null) || true
  agent_rows=$(printf '%s\n' "$agents" | jq -r '
    .result.agents[]?
    | [ .workspace_id,
        ((.agent // .display_agent // "") + " · " + (.agent_session.value // "") + " · " + (.title // .terminal_title // ""))
      ]
    | @tsv' 2> /dev/null) || true

  rows=$(workspace_rows)
  if [ -n "$rows" ]; then
    while IFS=$'\t' read -r workspace path root; do
      [ -n "$path" ] || continue
      case $path in */worktrees/task-*) continue ;; esac
      [ -d "$path" ] || continue

      line=$(inspect "$path")
      IFS=$'\x1f' read -r repo branch changed localonly in_base prs class <<< "$line"

      agents_for=$(printf '%s\n' "$agent_rows" | awk -F '\t' -v w="$workspace" '$1 == w { if (n++) printf ", "; printf "%s", $2 } END { if (n) printf "\n" }')

      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$workspace" "$repo" "$path" "$branch" "$changed" "$localonly" "$in_base" "$prs" "$agents_for" "$class"
    done <<< "$rows"
  fi

  # The stale per-path records are the owner's to clean (#44); this only lists them.
  stale=$(stale_plugin_records)
  if [ -n "$stale" ]; then
    printf '# stale plugin records\n'
    printf '%s\n' "$stale"
  fi

  exit 0
}

# cmd_remove <workspace>...: remove only `done` workspaces, keeping their `.scratch/`. Every
# named workspace is re-read first, so one that changed since the audit is refused. A workspace
# that is not `done` is named on stderr and skipped; the exit is non-zero when any was refused.
cmd_remove() {
  local ws path root class main rows status=0
  [ $# -ge 1 ] || usage
  rows=$(workspace_rows)

  for ws in "$@"; do
    path=$(printf '%s\n' "$rows" | awk -F '\t' -v w="$ws" '$1 == w { print $2; exit }')
    root=$(printf '%s\n' "$rows" | awk -F '\t' -v w="$ws" '$1 == w { print $3; exit }')

    if [ -z "$path" ]; then
      echo "worktree-prune: $ws is not a linked worktree; kept" >&2
      status=1
      continue
    fi
    case $path in
      */worktrees/task-*) echo "worktree-prune: $ws is a task worktree at $path; kept" >&2; status=1; continue ;;
    esac
    if [ ! -d "$path" ]; then
      echo "worktree-prune: $ws has no checkout at $path; kept" >&2
      status=1
      continue
    fi

    class=$(inspect "$path" | cut -d $'\x1f' -f7)
    if [ "$class" != done ]; then
      echo "worktree-prune: $ws at $path is $class, not done; kept" >&2
      status=1
      continue
    fi

    main=$(main_checkout "$path" "$root")

    if [ -n "$(find "$path/.scratch" -mindepth 1 -print -quit 2> /dev/null)" ]; then
      if [ -z "$main" ]; then
        echo "worktree-prune: $ws has a .scratch/ and no main checkout to archive it into; kept" >&2
        status=1
        continue
      fi
      mkdir -p "$main/.scratch/worktree-prune/$ws" \
        && cp -R "$path/.scratch/." "$main/.scratch/worktree-prune/$ws/" || {
          echo "worktree-prune: $ws .scratch/ did not archive into $main; kept" >&2
          status=1
          continue
        }
    fi

    if ! herdr worktree remove --workspace "$ws"; then
      echo "worktree-prune: herdr did not remove $ws at $path" >&2
      status=1
      continue
    fi

    if [ -e "$path" ]; then
      echo "worktree-prune: $ws directory $path survived its removal" >&2
      status=1
      continue
    fi
    if [ -n "$main" ] && git -C "$main" worktree list --porcelain 2> /dev/null | grep -qF "worktree $path"; then
      echo "worktree-prune: $ws is still in git's worktree list of $main" >&2
      status=1
      continue
    fi

    echo "worktree-prune: removed $ws at $path"
  done

  exit $status
}

require herdr
require jq
require git

[ $# -ge 1 ] || usage
case $1 in
  audit) cmd_audit ;;
  remove) shift; cmd_remove "$@" ;;
  *) usage ;;
esac
