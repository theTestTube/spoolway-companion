#!/usr/bin/env bash
# Drives claude-plugin/skills/worktree-prune/worktree-prune.sh with a stub `herdr` and `gh` and
# real throwaway git repositories. The stubs record their calls; the script's tab-separated
# output is asserted against the git state the repositories were put in.
# Usage: tests/worktree-prune.test.sh (needs bash, git and jq)

set -u

# Nothing from the caller's environment: the checks step runs this suite inside a task, and a CI
# runner has no git identity for the commits made here.
unset "${!SPOOLWAY_@}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/claude-plugin/skills/worktree-prune/worktree-prune.sh"
skill="$repo/claude-plugin/skills/worktree-prune/SKILL.md"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "$2"; fi; }

if ! command -v jq > /dev/null; then echo "worktree-prune: jq is not on PATH, skipped"; exit 0; fi

mkdir -p "$work/bin" "$work/fix"

# Stub herdr: answers `workspace list` with the fixture, records every call, refuses anything else.
cat > "$work/bin/herdr" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HERDR_CALLS"
case "$*" in
  "workspace list") cat "$HERDR_FIXTURE" ;;
  "agent list") cat "$HERDR_AGENTS" ;;
  "worktree remove --workspace "*)
    ws=${4:-}
    path=$(jq -r --arg w "$ws" '.result.workspaces[] | select(.workspace_id == $w) | .worktree.checkout_path' "$HERDR_FIXTURE")
    root=$(jq -r --arg w "$ws" '.result.workspaces[] | select(.workspace_id == $w) | .worktree.repo_root' "$HERDR_FIXTURE")
    case $HERDR_REMOVE in
      remove) git -C "$root" worktree remove "$path" ;;
      noop) : ;;
      leave-git) rm -rf "$path" ;;
    esac
    ;;
  *) echo "herdr: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$work/bin/herdr"

# Stub gh: answers `pr list --head <branch>` from $GH_FIXTURE_DIR/<branch>.json, records every call.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
head=""
while [ $# -gt 0 ]; do
  case $1 in
    --head) head=$2; shift 2 ;;
    *) shift ;;
  esac
done
if [ -n "$head" ] && [ -f "$GH_FIXTURE_DIR/$head.json" ]; then
  cat "$GH_FIXTURE_DIR/$head.json"
else
  echo '[]'
fi
STUB
chmod +x "$work/bin/gh"

# --- Throwaway repositories ------------------------------------------------------------------

make_remote() { # <bare dir> <default branch>
  git init -q --bare "$1"
  git -C "$1" symbolic-ref HEAD "refs/heads/$2"
}

seed_remote() { # <seed dir> <bare dir> <branch>
  git init -q -b "$3" "$1"
  git -C "$1" config user.email t@example.com
  git -C "$1" config user.name t
  echo base > "$1/base.txt"
  printf '.scratch/\n' > "$1/.gitignore"
  git -C "$1" add -A
  git -C "$1" commit -q -m base
  git -C "$1" remote add origin "$2"
  git -C "$1" push -q origin "$3"
}

a="$work/a"
mkdir -p "$a"
make_remote "$a/remote.git" main
seed_remote "$a/seed" "$a/remote.git" main
git clone -q "$a/remote.git" "$a/main"
git -C "$a/main" config user.email t@example.com
git -C "$a/main" config user.name t

# w1 dirty: one file outside .scratch/ is changed.
git -C "$a/main" worktree add -q "$a/wt-dirty" -b dirty
: > "$a/wt-dirty/dirty.txt"

# w2 local: one commit reaches no remote.
git -C "$a/main" worktree add -q "$a/wt-local" -b local
echo local > "$a/wt-local/local.txt"
git -C "$a/wt-local" add -A
git -C "$a/wt-local" commit -q -m local

# w3 open: a pushed branch with an open pull request.
git -C "$a/main" worktree add -q "$a/wt-open" -b open
echo open > "$a/wt-open/open.txt"
git -C "$a/wt-open" add -A
git -C "$a/wt-open" commit -q -m open
git -C "$a/wt-open" push -q origin open

# w4 merged: a pushed branch with a merged pull request, and a git-ignored `.scratch/` note.
git -C "$a/main" worktree add -q "$a/wt-merged" -b merged
echo merged > "$a/wt-merged/merged.txt"
git -C "$a/wt-merged" add -A
git -C "$a/wt-merged" commit -q -m merged
git -C "$a/wt-merged" push -q origin merged
mkdir -p "$a/wt-merged/.scratch"
echo handoff > "$a/wt-merged/.scratch/handoff.md"

# w5 ask: a clean checkout sitting at its base with no request.
git -C "$a/main" worktree add -q "$a/wt-ask" -b ask

# w6 scratch: only .scratch/ is changed, so it is clean outside it.
git -C "$a/main" worktree add -q "$a/wt-scratch" -b scratch
mkdir -p "$a/wt-scratch/.scratch"
echo note > "$a/wt-scratch/.scratch/note.md"

# w7 master: a base branch named master, with a HEAD merged behind it.
b="$work/b"
mkdir -p "$b"
make_remote "$b/remote.git" master
seed_remote "$b/seed" "$b/remote.git" master
git clone -q "$b/remote.git" "$b/main"
git -C "$b/main" config user.email t@example.com
git -C "$b/main" config user.name t
git -C "$b/main" worktree add -q "$b/wt-m" -b work
echo work > "$b/wt-m/work.txt"
git -C "$b/wt-m" add -A
git -C "$b/wt-m" commit -q -m work
git -C "$b/main" merge -q --no-ff -m merge work
git -C "$b/main" push -q origin master

# w9 spoolway: a linked worktree under a `*/worktrees/task-*` root, left out.
mkdir -p "$work/spoolway/proj/worktrees"
git -C "$a/main" worktree add -q "$work/spoolway/proj/worktrees/task-xyz" -b task-xyz

# w10 merged: a second pushed branch with a merged pull request, for the remove cases.
git -C "$a/main" worktree add -q "$a/wt-extra" -b extra
echo extra > "$a/wt-extra/extra.txt"
git -C "$a/wt-extra" add -A
git -C "$a/wt-extra" commit -q -m extra
git -C "$a/wt-extra" push -q origin extra

# The hosted repository the checkouts point at, so the repository field can be read.
git -C "$a/main" remote set-url origin git@github.com:acme/demo.git
git -C "$b/main" remote set-url origin git@github.com:acme/master-demo.git

# --- Fake herdr fixture ----------------------------------------------------------------------

fixture='{"result":{"workspaces":['
sep=""
add_ws() { # <id> <path> <repo name> <repo root> <linked: true|false>
  fixture="$fixture$sep{\"workspace_id\":\"$1\",\"worktree\":{\"checkout_path\":\"$2\",\"is_linked_worktree\":$5,\"repo_key\":\"$4/.git\",\"repo_name\":\"$3\",\"repo_root\":\"$4\"}}"
  sep=","
}
add_ws w1 "$a/wt-dirty" demo "$a/main" true
add_ws w2 "$a/wt-local" demo "$a/main" true
add_ws w3 "$a/wt-open" demo "$a/main" true
add_ws w4 "$a/wt-merged" demo "$a/main" true
add_ws w5 "$a/wt-ask" demo "$a/main" true
add_ws w6 "$a/wt-scratch" demo "$a/main" true
add_ws w7 "$b/wt-m" master-demo "$b/main" true
add_ws w8 "$a/main" demo "$a/main" false       # a checkout that is not a linked worktree
add_ws w9 "$work/spoolway/proj/worktrees/task-xyz" demo "$a/main" true
add_ws w10 "$a/wt-extra" demo "$a/main" true
fixture="$fixture]}}"
printf '%s\n' "$fixture" > "$work/herdr.json"
jq -e . "$work/herdr.json" > /dev/null || { echo "worktree-prune: fixture is not JSON" >&2; exit 1; }

# Two live agents in one workspace (w4), none in any other.
agents='{"result":{"agents":['
agents="$agents{\"workspace_id\":\"w4\",\"pane_id\":\"w4:p1\",\"agent\":\"claude\",\"name\":\"reviewer\",\"agent_session\":{\"source\":\"herdr:claude\",\"agent\":\"claude\",\"kind\":\"id\",\"value\":\"sess-claude-1\"},\"agent_status\":\"idle\",\"title\":\"Fix the parser\"},"
agents="$agents{\"workspace_id\":\"w4\",\"pane_id\":\"w4:p2\",\"agent\":\"codex\",\"name\":\"builder\",\"agent_session\":{\"source\":\"herdr:codex\",\"agent\":\"codex\",\"kind\":\"id\",\"value\":\"sess-codex-2\"},\"agent_status\":\"idle\",\"title\":\"Write the tests\"}"
agents="$agents]}}"
printf '%s\n' "$agents" > "$work/agents.json"
jq -e . "$work/agents.json" > /dev/null || { echo "worktree-prune: agents fixture is not JSON" >&2; exit 1; }

echo '[{"number":11,"state":"OPEN"}]' > "$work/fix/open.json"
echo '[{"number":12,"state":"MERGED"}]' > "$work/fix/merged.json"
echo '[{"number":13,"state":"MERGED"}]' > "$work/fix/extra.json"

# A per-path plugin registry with one record for a live directory and one for a missing one.
# `audit` must report the missing one only, and leave the file byte-identical.
export CLAUDE_CONFIG_DIR="$work/claude"
mkdir -p "$CLAUDE_CONFIG_DIR/plugins" "$work/live-project"
cat > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" <<EOF
{"version":2,"plugins":{
  "plugin@market":[
    {"scope":"user","installPath":"/cache/u","gitCommitSha":"aaaa11112222333344445555"},
    {"scope":"project","projectPath":"$work/live-project","gitCommitSha":"bbbb11112222333344445555"},
    {"scope":"project","projectPath":"$work/gone-project","gitCommitSha":"cccc11112222333344445555"}
  ]
}}
EOF
cp "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" "$work/plugins.before"

export PATH="$work/bin:$PATH"
export HERDR_CALLS="$work/herdr.calls" HERDR_FIXTURE="$work/herdr.json" HERDR_AGENTS="$work/agents.json"
export GH_CALLS="$work/gh.calls" GH_FIXTURE_DIR="$work/fix"
export HERDR_REMOVE=remove

# The state the audit must leave untouched.
status_before=$(for d in "$a/wt-dirty" "$a/wt-local" "$a/wt-open" "$a/wt-merged" "$a/wt-ask" "$a/wt-scratch" "$b/wt-m"; do git -C "$d" status --porcelain; done)

out=$(bash "$script" audit 2> "$work/stderr"); st=$?
printf '%s\n' "$out" > "$work/out"
field() { awk -F '\t' -v w="$1" -v n="$2" '$1 == w { print $n }' "$work/out"; }
count() { awk -F '\t' -v w="$1" '$1 == w { c++ } END { print c+0 }' "$work/out"; }

status_after=$(for d in "$a/wt-dirty" "$a/wt-local" "$a/wt-open" "$a/wt-merged" "$a/wt-ask" "$a/wt-scratch" "$b/wt-m"; do git -C "$d" status --porcelain; done)

check "audit exits 0" "[ $st -eq 0 ]"
check "audit writes nothing" "[ \"\$status_before\" = \"\$status_after\" ]"

check "dirty is pending" "[ \"\$(field w1 10)\" = pending ]"
check "local-only commit is pending" "[ \"\$(field w2 10)\" = pending ]"
check "open request is pending" "[ \"\$(field w3 10)\" = pending ]"
check "merged request is done" "[ \"\$(field w4 10)\" = done ]"
check "clean at base is ask" "[ \"\$(field w5 10)\" = ask ]"
check "changes only under .scratch/ do not count" "[ \"\$(field w6 5)\" = 0 ] && [ \"\$(field w6 10)\" = ask ]"

check "a master base is in-base" "[ \"\$(field w7 7)\" = yes ]"
check "a HEAD merged behind a master base is done" "[ \"\$(field w7 10)\" = done ]"

check "task worktrees under a root are left out" "[ \"\$(count w9)\" = 0 ]"
check "a checkout that is not a linked worktree is left out" "[ \"\$(count w8)\" = 0 ]"

check "the repository is read from origin" "[ \"\$(field w1 2)\" = acme/demo ] && [ \"\$(field w7 2)\" = acme/master-demo ]"
check "the branch is the branch" "[ \"\$(field w4 4)\" = merged ]"
check "the changed count is the changed files" "[ \"\$(field w1 5)\" = 1 ] && [ \"\$(field w3 5)\" = 0 ]"
check "the local-only count is the commits on no remote" "[ \"\$(field w2 6)\" = 1 ] && [ \"\$(field w3 6)\" = 0 ]"
check "pull request number and state are named" "[ \"\$(field w4 8)\" = '#12 merged' ] && [ \"\$(field w5 8)\" = '' ]"

check "two agents are listed with kind, session id and title" "[ \"\$(field w4 9)\" = 'claude · sess-claude-1 · Fix the parser, codex · sess-codex-2 · Write the tests' ]"
check "a workspace with no agent has an empty agent field and keeps its class" "[ \"\$(field w1 9)\" = '' ] && [ \"\$(field w1 10)\" = pending ]"

check "herdr sees only read calls" "[ -s \"\$HERDR_CALLS\" ] && ! grep -qvE '^(workspace list|agent list)\$' \"\$HERDR_CALLS\""
check "herdr was asked to list workspaces" "grep -qx 'workspace list' \"\$HERDR_CALLS\""
check "herdr was asked to list agents" "grep -qx 'agent list' \"\$HERDR_CALLS\""
check "gh was asked about the open branch" "grep -q -- '--head open' \"\$GH_CALLS\""

stale_line=$(printf 'plugin@market\t%s\tcccc11112222' "$work/gone-project")
check "audit ends with a stale plugin records section naming the missing record" \
  "grep -qxF '# stale plugin records' \"$work/out\" && grep -qxF \"\$stale_line\" \"$work/out\""
check "audit does not list the plugin record whose directory still exists" \
  "! grep -qF '$work/live-project' \"$work/out\""
check "audit leaves the plugin registry byte-identical" \
  "cmp -s \"$work/plugins.before\" \"\$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json\""

# No plugin file: audit still exits 0 and prints no section.
rm -f "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
out=$(bash "$script" audit 2> "$work/stderr"); st=$?
printf '%s\n' "$out" > "$work/out-noplugin"
check "audit with no plugin file exits 0 and prints no stale section" \
  "[ $st -eq 0 ] && ! grep -qF '# stale plugin records' \"$work/out-noplugin\""

[ -f "$skill" ] && grep -q '^name: worktree-prune$' "$skill" \
  && pass "skill has its name" || fail "skill has its name"

check "the skill reads every live agent in a done workspace" "grep -qF 'agent read' \"\$skill\" && grep -qF 'every live agent in a' \"\$skill\""
check "the skill moves a workspace to ask when an agent is mid-task or asks" "grep -qF 'mid-task' \"\$skill\" && grep -qF 'ends in a question' \"\$skill\""
check "the skill writes the notes table under .scratch before removal" "grep -qF 'notes table' \"\$skill\" && grep -qF '.scratch/' \"\$skill\" && grep -qF 'remove' \"\$skill\""

check "the skill and the script name no product or repository" \
  '! grep -qE "acme|theTestTube|fuxis|iching-kt|demo" "$skill" "$script"'

check "the skill asks the owner about each ask workspace through the question UI" "grep -qF 'question UI' \"\$skill\" && grep -qF 'the owner named' \"\$skill\""
check "the skill keeps every refused workspace" "grep -qF 'refused' \"\$skill\" && grep -qF 'non-zero' \"\$skill\""

# --- remove -----------------------------------------------------------------------------------

removes() { grep -c '^worktree remove' "$HERDR_CALLS" 2> /dev/null || true; }
git_has() { git -C "$1" worktree list --porcelain 2> /dev/null | grep -qF "worktree $2"; }

# A pending workspace is refused, and herdr is never asked to remove it.
: > "$HERDR_CALLS"
bash "$script" remove w1 2> "$work/stderr"; st=$?
check "remove refuses a pending workspace" "[ \$st -ne 0 ]"
check "remove names the refused pending workspace" "grep -qF w1 \"$work/stderr\""
check "remove calls no herdr worktree remove for a pending workspace" "[ \"\$(removes)\" = 0 ]"

# An ask workspace is refused too.
: > "$HERDR_CALLS"
bash "$script" remove w5 2> "$work/stderr"; st=$?
check "remove refuses an ask workspace" "[ \$st -ne 0 ]"
check "remove calls no herdr worktree remove for an ask workspace" "[ \"\$(removes)\" = 0 ]"

# A workspace that became dirty after the audit is re-read and refused.
: > "$a/wt-extra/dirty-after.txt"
: > "$HERDR_CALLS"
bash "$script" remove w10 2> "$work/stderr"; st=$?
check "remove re-checks and refuses one that became dirty after the audit" "[ \$st -ne 0 ]"
check "remove calls no herdr worktree remove for a newly dirty workspace" "[ \"\$(removes)\" = 0 ]"

# A done workspace is removed without --force, its .scratch/ archived first.
: > "$HERDR_CALLS"
bash "$script" remove w4 2> "$work/stderr"; st=$?
check "remove removes a done workspace" "[ \$st -eq 0 ]"
check "remove calls herdr worktree remove with the workspace id" "grep -qx 'worktree remove --workspace w4' \"\$HERDR_CALLS\""
check "remove never passes --force" "! grep -q -- '--force' \"\$HERDR_CALLS\""
check "remove leaves no directory behind" "[ ! -e \"$a/wt-merged\" ]"
check "remove leaves no git worktree entry behind" "! git_has \"$a/main\" \"$a/wt-merged\""
check "remove archives the .scratch/ file in the main checkout" "[ -f \"$a/main/.scratch/worktree-prune/w4/handoff.md\" ]"

# A removal that leaves the directory behind is a failure.
: > "$HERDR_CALLS"
HERDR_REMOVE=noop bash "$script" remove w7 2> "$work/stderr"; st=$?
check "remove reports a directory that survived as a failure" "[ \$st -ne 0 ] && grep -qF survived \"$work/stderr\""

# A removal that leaves the git worktree entry behind is a failure.
: > "$HERDR_CALLS"
HERDR_REMOVE=leave-git bash "$script" remove w7 2> "$work/stderr"; st=$?
check "remove reports a git worktree entry that survived as a failure" "[ \$st -ne 0 ] && grep -qF 'git' \"$work/stderr\""

[ "$failures" -eq 0 ]
