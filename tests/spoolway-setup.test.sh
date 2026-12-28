#!/usr/bin/env bash
# Drives claude-plugin/skills/setup/setup.sh against throwaway consumers: an empty mono-repo, a
# multi-repo, a half-set-up consumer, one with another plugin's types, one with an inline entry, and a
# bump. `claude` is a stub that writes user-scope install records into a throwaway
# CLAUDE_CONFIG_DIR, as the person's own install does; `gh` is a fake that answers
# with the exact bytes the real one prints, and what it is asked to do is compared with cmp.
# Usage: tests/spoolway-setup.test.sh (needs bash, git, jq, sha256sum)

set -u
# The machine's own settings must not win over the companion.env the setup writes.
unset "${!SPOOLWAY_@}" RUN_REPORT_REPO FINDINGS_REPO MATERIALIZING_REPO PAGES_DIR PAGES_LOG PAGES_COMPILE_PATTERN EXTRA_REPOS EXTRA_WORKTREE_ROOT

repo="$(cd "$(dirname "$0")/.." && pwd)"
setup="$repo/claude-plugin/skills/setup/setup.sh"
templates="$repo/claude-plugin/templates"
type_scripts="$repo/claude-plugin/spoolway/types/scripts/spoolway"
work="$(mktemp -d)"
[ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT

REV=6d82bbc6b8dc4e68e243add65576aae977229766
NEW=2222222222222222222222222222222222222222
NEWER=3333333333333333333333333333333333333333
WIKI=4444444444444444444444444444444444444444

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# The owner's real registry must never be touched: hash it before HOME moves, check it at the end.
real_installed="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
real_before=$(if [ -f "$real_installed" ]; then sha256sum "$real_installed"; else echo absent; fi)

export HOME="$work/home"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GH_PR_LOG="$work/gh-pr.log" GH_PR_STATE="$work/gh-pr.state"
mkdir -p "$HOME"
export CLAUDE_CONFIG_DIR="$work/config"
export STUB_SOURCES="$work/sources"
export STUB_DEFAULT="$repo/claude-plugin"
export GH_LOG="$work/gh.log"
export GH_LABELS="$work/labels"
mkdir -p "$work/bin" "$CLAUDE_CONFIG_DIR/plugins" "$STUB_SOURCES"
export PATH="$work/bin:$PATH"

# claude plugin install|update <plugin>@<marketplace> --scope user, and claude plugin marketplace
# add|update: copies the revision STUB_REV names (default REV) into the cache and records it at user
# scope, with no project path, as Claude Code does. Setup never calls it on `apply`: the install is
# the person's, so the suite runs it as the person (`user_install`). `bump` calls update.
cat > "$work/bin/claude" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[ "$1" = plugin ] || exit 2
echo "$*" >> "$CLAUDE_CONFIG_DIR/claude.log"
if [ "$2" = marketplace ]; then exit 0; fi
verb=$2 id=$3 name=${3%@*} market=${3#*@}
[ "$4" = --scope ] && [ "$5" = user ] || { echo "fake claude: only the user scope: $*" >&2; exit 2; }
rev=${STUB_REV:-6d82bbc6b8dc4e68e243add65576aae977229766}
dst=$CLAUDE_CONFIG_DIR/plugins/cache/$market/$name/$rev
if [ ! -d "$dst" ]; then
  mkdir -p "$dst"
  if [ "$name" = spoolway-companion ]; then
    src=$STUB_SOURCES/$rev; [ -d "$src" ] || src=$STUB_DEFAULT
    cp -a "$src/." "$dst/"
  fi
fi
f=$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json
[ -f "$f" ] || echo '{"version":2,"plugins":{}}' > "$f"
ver=$(jq -r '.version // empty' "$dst/.claude-plugin/plugin.json" 2>/dev/null || true)
[ -n "$ver" ] || ver=$rev
jq --arg id "$id" --arg i "$dst" --arg s "$rev" --arg ver "$ver" '
  .plugins[$id] = ([(.plugins[$id] // [])[] | select(.scope != "user")]
    + [{scope: "user", installPath: $i, version: $ver, gitCommitSha: $s}])' "$f" > "$f.new"
mv "$f.new" "$f"
STUB

# gh label list ... --jq '.[].name' prints one name per line and a final newline, as the real one;
# gh label create records its arguments, one call per line.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "label list") cat "$GH_LABELS" ;;
  "label create") shift 2; printf '%s\n' "$*" >> "$GH_LOG" ;;
  "pr create") shift 2; printf '%s\n' "$*" >> "$GH_PR_LOG"; echo https://example.test/pull/1 ;;
  "pr view") cat "$GH_PR_STATE" 2> /dev/null || echo OPEN ;;
  *) echo "fake gh: unexpected $*" >&2; exit 2 ;;
esac
STUB
chmod +x "$work/bin/claude" "$work/bin/gh"
# user_install <revision>: the person's own `claude plugin install ... --scope user`.
user_install() { STUB_REV=$1 claude plugin install spoolway-companion@spoolway-companion --scope user > /dev/null; }

# consumer <name>: a git repository with one commit and spoolway's own config.
consumer() {
  local c=$work/$1
  mkdir -p "$c/.spoolway"
  git -C "$c" init -q -b trunk
  printf '# %s\n' "$1" > "$c/README.md"
  printf '[dispatch]\nlane_quiet = "15m"\n' > "$c/.spoolway/config.toml"
  git -C "$c" add -A && git -C "$c" -c user.email=t@t -c user.name=t commit -q -m init
  printf '%s\n' "$c"
}
commit_all() { git -C "$1" add -A && git -C "$1" -c user.email=t@t -c user.name=t commit -q -m "$2"; }
# snapshot <dir>: a hash of every file and its mode outside .git, and the branch.
snapshot() {
  (cd "$1" && git rev-parse --abbrev-ref HEAD && find . -path ./.git -prune -o -type f -printf '%m %p\n' | LC_ALL=C sort \
    && find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}
commits() { git -C "$1" rev-list --count HEAD; }
envval() { (cd "$1" && . "$repo/scripts/spoolway/lib.sh" && companion_env "$2"); }

# --- 1. an empty mono-repo ----------------------------------------------------------------

c=$(consumer mono)
cat > "$work/mono.answers" <<EOF
topology=mono
pipelines=developing architecting
issue_tracking=yes
project_key=acme/widgets
RUN_REPORT_REPO=acme/widgets
checks=bash tests/run.sh
EOF
printf '%s\n' 'PAGES_COMPILE_PATTERN=## \[[0-9-]*\] compile | ' >> "$work/mono.answers"

before=$(snapshot "$c")
out=$(bash "$setup" plan "$work/mono.answers" "$c" 2>&1); status=$?
check "plan writes nothing and stays on the branch" '[ $status -eq 0 ] && [ "$before" = "$(snapshot "$c")" ] && [ ! -e "$CLAUDE_CONFIG_DIR/claude.log" ]' "$out"
check "plan names what apply would write, the pointer and the id included" 'grep -q "would: wrote docs/agents/projects.md" <<<"$out" && grep -q "would: added the spoolway-companion pointer (github theTestTube/spoolway-companion)" <<<"$out" && grep -q "would: enabled spoolway-companion@spoolway-companion" <<<"$out"' "$out"

out=$(bash "$setup" apply "$work/mono.answers" "$c" 2>&1); status=$?
check "apply passes" '[ $status -eq 0 ]' "$out"
check "apply works on a branch of its own and commits nothing" '[ "$(git -C "$c" rev-parse --abbrev-ref HEAD)" = spoolway-companion-setup ] && [ "$(commits "$c")" = 1 ]' "$(git -C "$c" rev-parse --abbrev-ref HEAD)"
check "projects.md is written for a mono-repo" 'grep -q "mono-repo" "$c/docs/agents/projects.md" && grep -q "acme/widgets" "$c/docs/agents/projects.md"'
check "the issue hook and its workflow are the templates, byte for byte" \
  'cmp -s "$c/.spoolway/hooks/github.sh" "$templates/setup/hooks/github.sh" && cmp -s "$c/.github/workflows/spoolway-issues.yml" "$templates/github/workflows/spoolway-issues.yml" && [ -x "$c/.spoolway/hooks/github.sh" ]'
check "config.toml gains issue_tracking, the rest kept" \
  'grep -qx "hook = \"github.sh\"" "$c/.spoolway/config.toml" && grep -qx "project_key = \"acme/widgets\"" "$c/.spoolway/config.toml" && grep -qx "lane_quiet = \"15m\"" "$c/.spoolway/config.toml"' "$(cat "$c/.spoolway/config.toml")"
check "companion.env reads back what was answered, a pattern with blanks included" \
  '[ "$(envval "$c" RUN_REPORT_REPO)" = acme/widgets ] && [ "$(envval "$c" PAGES_COMPILE_PATTERN)" = "## \[[0-9-]*\] compile | " ]' "$(cat "$c/.spoolway/companion.env")"
check "types.subset takes the chosen pipelines and not the others" \
  'grep -qx ".spoolway/pipelines/developing.yml" "$c/.spoolway/types.subset" && grep -qx ".spoolway/pipelines/architecting.yml" "$c/.spoolway/types.subset" && ! grep -q "^\.spoolway/.*\(feeding-back\|materializing\|stopped-triage\)" "$c/.spoolway/types.subset"'
check "the consumer scripts are written, executable, checks with the answered gate" \
  'for s in checks handover extra-worktree extra-handover extra-cleanup; do [ -x "$c/scripts/spoolway/$s.sh" ] || exit 1; done; sed -n "/# gates: begin/,/# gates: end/p" "$c/scripts/spoolway/checks.sh" | grep -qx "bash tests/run.sh"'
check "no materializing script is written for a consumer that does not take it" '[ -z "$(ls "$c/scripts/spoolway" | grep materializing)" ]'
check "settings carry the github pointer and the id, and nothing else" \
  '[ "$(jq -S . "$c/.claude/settings.json")" = "$(jq -S -n "{enabledPlugins: {\"spoolway-companion@spoolway-companion\": true}, extraKnownMarketplaces: {\"spoolway-companion\": {source: {source: \"github\", repo: \"theTestTube/spoolway-companion\"}}}}")" ] && ! grep -qE "\"(sha|ref|plugins)\"" "$c/.claude/settings.json"' "$(cat "$c/.claude/settings.json")"
check "apply prints the user-scope install commands and never runs claude itself" \
  'grep -q "to do: install spoolway-companion@spoolway-companion for the user" <<<"$out" && grep -qx "  claude plugin marketplace add theTestTube/spoolway-companion --scope user" <<<"$out" && grep -qx "  claude plugin install spoolway-companion@spoolway-companion --scope user" <<<"$out" && [ ! -e "$CLAUDE_CONFIG_DIR/claude.log" ]' "$out"
check "without an install no types are taken and no lock is written" '[ ! -e "$c/.spoolway/plugin.lock" ]'
settings_before=$(cat "$c/.claude/settings.json")
user_install "$REV"
out=$(bash "$setup" apply "$work/mono.answers" "$c" 2>&1); status=$?
check "with the user's install, apply takes the types and leaves settings.json as it was" \
  '[ $status -eq 0 ] && [ "$settings_before" = "$(cat "$c/.claude/settings.json")" ] && grep -q "kept the spoolway-companion@spoolway-companion install: user scope, at ${REV:0:12}" <<<"$out"' "$out"
check "the types are taken through types.sh write, only the subset's paths" \
  'grep -qx "plugin spoolway-companion" "$c/.spoolway/plugin.lock" && grep -qx "revision $REV" "$c/.spoolway/plugin.lock" && [ "$(grep -cE "^[0-9]{6} " "$c/.spoolway/plugin.lock")" = "$(grep -vc "^#" "$c/.spoolway/types.subset")" ] && [ -f "$c/.spoolway/pipelines/developing.yml" ] && [ ! -e "$c/.spoolway/pipelines/feeding-back.yml" ]' "$out"
check "the default tracker slot is in the subset, written and locked, as a path no pipeline owns" \
  'grep -qx ".spoolway/tracker-slots/github.md" "$c/.spoolway/types.subset" && cmp -s "$c/.spoolway/tracker-slots/github.md" "$repo/claude-plugin/spoolway/types/setup/tracker-slots/github.md" && grep -qP "\t\.spoolway/tracker-slots/github\.md\$" "$c/.spoolway/plugin.lock"' "$(cat "$c/.spoolway/types.subset")"
check "a missing tracker doc is reported with the skill to run" 'grep -q "issue-tracker.md is missing; run /setup-matt-pocock-skills" <<<"$out" && grep -q "triage-labels.md is missing" <<<"$out"' "$out"

before=$(snapshot "$c")
out=$(bash "$setup" apply "$work/mono.answers" "$c" 2>&1); status=$?
check "a second apply changes nothing" '[ $status -eq 0 ] && [ "$before" = "$(snapshot "$c")" ] && grep -qx "nothing to add" <<<"$out"' "$out"

out=$(bash "$setup" detect "$c" 2>&1)
check "detect reads back what apply wrote" \
  'grep -qx "companion pointer	github" <<<"$out" && grep -qx "companion enabled	yes" <<<"$out" && grep -qx "inline entries	none" <<<"$out" && grep -qx "companion install	$REV" <<<"$out" && grep -qx "old plugin	none" <<<"$out" && grep -qx "env FINDINGS_REPO	missing" <<<"$out" && grep -qx "file scripts/spoolway/checks.sh	present" <<<"$out"' "$out"

check "a tracker slot template is no fact of detect until a person copies it, and apply does not copy it" \
  '! grep -q "^file .*tracker-slots/azure-devops-remote-mcp.md" <<<"$out" && [ ! -e "$c/.spoolway/tracker-slots/azure-devops-remote-mcp.md" ] && [ ! -e "$c/tracker-slots" ]' "$out"
mkdir -p "$work/slotcopy/.spoolway/tracker-slots"
cp -r "$c/." "$work/slotcopy/" && cp "$templates/tracker-slots/azure-devops-remote-mcp.md" "$work/slotcopy/.spoolway/tracker-slots/azure-devops-remote-mcp.md"
out_slot=$(bash "$setup" detect "$work/slotcopy" 2>&1)
check "a copied tracker slot template is listed as present, at its consumer path, and no path at the consumer's root is" \
  'grep -qx "file .spoolway/tracker-slots/azure-devops-remote-mcp.md	present" <<<"$out_slot" && ! grep -q "^file tracker-slots/" <<<"$out_slot"' "$out_slot"
rm -rf "$work/slotcopy"

# --- labels ---------------------------------------------------------------------------------

printf 'bug\nspoolway:task\n' > "$GH_LABELS"
: > "$GH_LOG"
out=$(bash "$setup" labels acme/widgets 2>&1)
check "labels without --create only says what it would create" \
  '[ ! -s "$GH_LOG" ] && grep -qx "would create label spoolway:in-progress" <<<"$out" && grep -qx "kept label spoolway:task: present" <<<"$out"' "$out"
bash "$setup" labels acme/widgets --create > /dev/null 2>&1
printf '%s\n' "spoolway:in-progress -R acme/widgets --color 1D76DB --description spoolway: a task bound to this issue is queued or running" \
  "spoolway:review -R acme/widgets --color 5319E7 --description spoolway: the bound task handed over a pull request" > "$work/gh.expected"
check "labels --create creates only the missing ones, nothing else asked of gh" 'cmp -s "$GH_LOG" "$work/gh.expected"' "$(diff "$work/gh.expected" "$GH_LOG")"

# --- the pointer and the id, only when missing --------------------------------------------

c=$(consumer pointer)
mkdir -p "$c/.claude"
printf '{"extraKnownMarketplaces": {"spoolway-companion": {"source": {"source": "github", "repo": "theTestTube/spoolway-companion"}}}}\n' > "$c/.claude/settings.json"
printf 'topology=mono\n' > "$work/pointer.answers"
out=$(bash "$setup" apply "$work/pointer.answers" "$c" 2>&1); status=$?
check "a pointer that is there is kept, only the missing id is added" \
  '[ $status -eq 0 ] && grep -q "kept .claude/settings.json marketplace spoolway-companion: present" <<<"$out" && [ "$(jq -c "{e: .enabledPlugins, m: .extraKnownMarketplaces}" "$c/.claude/settings.json")" = "{\"e\":{\"spoolway-companion@spoolway-companion\":true},\"m\":{\"spoolway-companion\":{\"source\":{\"source\":\"github\",\"repo\":\"theTestTube/spoolway-companion\"}}}}" ]' "$out"
cp "$c/.claude/settings.json" "$work/pointer.settings"
out=$(bash "$setup" apply "$work/pointer.answers" "$c" 2>&1)
check "with both there, settings.json is byte-identical" 'cmp -s "$c/.claude/settings.json" "$work/pointer.settings"' "$out"

# --- an inline entry is reported and never touched --------------------------------------------

c=$(consumer inline)
mkdir -p "$c/.claude"
printf '{\n    "enabledPlugins" : {"spoolway-companion@spoolway-companion" : true},\n    "extraKnownMarketplaces" : {"spoolway-companion" : {"source" : {"source" : "settings", "name" : "spoolway-companion", "plugins" : [{"name" : "spoolway-companion", "source" : {"source" : "git-subdir", "url" : "https://github.com/theTestTube/spoolway-companion.git", "path" : "claude-plugin", "sha" : "%s"}}]}}}\n}\n' "$NEW" > "$c/.claude/settings.json"
commit_all "$c" inline
cp "$c/.claude/settings.json" "$work/inline.settings"
out=$(bash "$setup" detect "$c" 2>&1)
check "detect names the inline entry" 'grep -qx "companion pointer	settings" <<<"$out" && grep -qx "inline entries	spoolway-companion" <<<"$out"' "$out"
printf 'topology=mono\n' > "$work/inline.answers"
out=$(bash "$setup" apply "$work/inline.answers" "$c" 2>&1); status=$?
check "an inline entry is reported, with what to do by hand" \
  '[ $status -eq 0 ] && grep -q "to do: .claude/settings.json declares spoolway-companion as an inline marketplace" <<<"$out" && grep -q "to do: .claude/settings.json holds an inline marketplace spoolway-companion for the companion" <<<"$out"' "$out"
check "...and settings.json is byte-identical" 'cmp -s "$c/.claude/settings.json" "$work/inline.settings"'

# --- 2. a multi-repo ------------------------------------------------------------------------

c=$(consumer multi)
cat > "$work/multi.answers" <<EOF
topology=multi
extra_repos=acme/api acme/infra
worktree_root=../worktrees
repos_rule=Name every repository the change touches, this one first.
issue_tracking=no
MATERIALIZING_REPO=acme/specs
EOF
out=$(bash "$setup" apply "$work/multi.answers" "$c" 2>&1); status=$?
check "multi: apply passes" '[ $status -eq 0 ]' "$out"
check "multi: projects.md lists the extra repositories, the rule and the worktree root" \
  'grep -q "acme/api" "$c/docs/agents/projects.md" && grep -q "acme/infra" "$c/docs/agents/projects.md" && grep -q "this one first" "$c/docs/agents/projects.md" && grep -q "../worktrees" "$c/docs/agents/projects.md" && grep -q "acme/specs" "$c/docs/agents/projects.md"'
check "multi: the extra-* templates are written, byte for byte and executable, and not named to do" \
  'for s in extra-worktree extra-handover extra-cleanup; do cmp -s "$c/scripts/spoolway/$s.sh" "$templates/scripts/spoolway/$s.sh" && [ -x "$c/scripts/spoolway/$s.sh" ] || exit 1; done; ! grep -q "to do: write scripts/spoolway/extra-" <<<"$out"' "$out"
check "multi: the extra repositories and their worktree root land in companion.env" \
  '[ "$(envval "$c" EXTRA_REPOS)" = "acme/api acme/infra" ] && [ "$(envval "$c" EXTRA_WORKTREE_ROOT)" = ../worktrees ]' "$(cat "$c/.spoolway/companion.env")"
check "multi: every pipeline is taken" '[ ! -e "$c/.spoolway/types.subset" ] && [ -f "$c/.spoolway/pipelines/materializing.yml" ]' "$out"
materializing_shipped=1
for s in bind backing drafts gates handover; do
  f=scripts/spoolway/materializing-$s.sh
  { cmp -s "$c/$f" "$type_scripts/materializing-$s.sh" && [ -x "$c/$f" ] && grep -q "Shipped with the Materializing pipeline" "$c/$f" && ! grep -q "to do: write $f" <<<"$out"; } || materializing_shipped=
done
check "multi: the five materializing-* scripts are the types, byte for byte, executable, and not named to do" '[ -n "$materializing_shipped" ]' "$out"
printf 'topology=multi\n' > "$work/multi-bare.answers"
out=$(bash "$setup" apply "$work/multi-bare.answers" "$(consumer multi-bare)" 2>&1)
check "multi: without extra_repos or worktree_root, both keys are named to do" \
  'grep -q "to do: topology is multi and extra_repos is empty" <<<"$out" && grep -q "to do: topology is multi and worktree_root is empty" <<<"$out"' "$out"
check "multi: no issue hook without issue tracking" '[ ! -e "$c/.spoolway/hooks/github.sh" ] && ! grep -q issue_tracking "$c/.spoolway/config.toml"'
check "multi: MATERIALIZING_REPO lands in companion.env" '[ "$(envval "$c" MATERIALIZING_REPO)" = acme/specs ]'

# --- 3. a half-set-up consumer --------------------------------------------------------------

c=$(consumer half)
mkdir -p "$c/scripts/spoolway" "$c/.claude"
printf 'RUN_REPORT_REPO=acme/old\nPAGES_DIR=pages\n' > "$c/.spoolway/companion.env"
printf '#!/usr/bin/env bash\n# gates: begin\nmake test\n# gates: end\n' > "$c/scripts/spoolway/checks.sh"
printf '[issue_tracking]\nhook = "other.sh"\n' >> "$c/.spoolway/config.toml"
printf '.spoolway/pipelines/developing.yml\n' > "$c/.spoolway/types.subset"
printf '{"extraKnownMarketplaces": {"tools": {"source": {"source": "settings", "name": "tools", "plugins": [{"name": "lint", "source": {"source": "git-subdir", "url": "https://example.com/lint.git", "path": "claude-plugin", "sha": "%s"}}]}}}}\n' "$WIKI" > "$c/.claude/settings.json"
commit_all "$c" half
cp -a "$c" "$work/half.before"
cat > "$work/half.answers" <<EOF
topology=mono
pipelines=developing
issue_tracking=yes
project_key=acme/half
RUN_REPORT_REPO=acme/new
FINDINGS_REPO=acme/findings
EOF
out=$(bash "$setup" apply "$work/half.answers" "$c" 2>&1); status=$?
check "half: apply passes" '[ $status -eq 0 ]' "$out"
check "half: a present consumer script is kept byte for byte" 'cmp -s "$c/scripts/spoolway/checks.sh" "$work/half.before/scripts/spoolway/checks.sh" && grep -q "kept scripts/spoolway/checks.sh: present" <<<"$out"' "$out"
check "half: companion.env keeps its lines, appends the missing key, reports the differing one" \
  '[ "$(head -2 "$c/.spoolway/companion.env")" = "$(cat "$work/half.before/.spoolway/companion.env")" ] && [ "$(envval "$c" RUN_REPORT_REPO)" = acme/old ] && [ "$(envval "$c" FINDINGS_REPO)" = acme/findings ] && grep -q "RUN_REPORT_REPO: it is \"acme/old\", the answer was \"acme/new\"" <<<"$out"' "$(cat "$c/.spoolway/companion.env")"
check "half: config.toml keeps the hook it has and gains project_key under the same section" \
  'grep -qx "hook = \"other.sh\"" "$c/.spoolway/config.toml" && ! grep -q "github.sh" "$c/.spoolway/config.toml" && [ "$(sed -n "/^\[issue_tracking\]/,\$p" "$c/.spoolway/config.toml" | grep -c "project_key = \"acme/half\"")" = 1 ] && grep -q "it is \"other.sh\"" <<<"$out"' "$(cat "$c/.spoolway/config.toml")"
check "half: a subset written before a helper shipped gains it, its own lines kept" \
  'cmp -s <(head -n 1 "$work/half.before/.spoolway/types.subset") <(head -n 1 "$c/.spoolway/types.subset") && grep -qx ".spoolway/pipelines/developing.yml" "$c/.spoolway/types.subset" && grep -qx "scripts/spoolway/lane-env.sh" "$c/.spoolway/types.subset" && [ -x "$c/scripts/spoolway/lane-env.sh" ] && grep -qx "added scripts/spoolway/lane-env.sh to .spoolway/types.subset" <<<"$out"' "$out"
check "half: a subset written before the default tracker slot shipped gains it, and the file is written" \
  'grep -qx ".spoolway/tracker-slots/github.md" "$c/.spoolway/types.subset" && ! grep -qx ".spoolway/tracker-slots/github.md" "$work/half.before/.spoolway/types.subset" && cmp -s "$c/.spoolway/tracker-slots/github.md" "$repo/claude-plugin/spoolway/types/setup/tracker-slots/github.md" && grep -qx "added .spoolway/tracker-slots/github.md to .spoolway/types.subset" <<<"$out"' "$out"
check "half: the reconciled subset is what the lock took" 'lock=$(grep -E "^[0-9]{6} .*scripts/spoolway/lane-env.sh$" "$c/.spoolway/plugin.lock") && [ -n "$lock" ] && [ "$lock" = "$(grep -E "^[0-9]{6} .*scripts/spoolway/lane-env.sh$" "$repo/claude-plugin/spoolway/types.manifest")" ]' "$(cat "$c/.spoolway/plugin.lock")"
check "half: the other plugin's entry is unchanged and the companion's is added beside it" \
  '[ "$(jq -S ".extraKnownMarketplaces.tools" "$c/.claude/settings.json")" = "$(jq -S ".extraKnownMarketplaces.tools" "$work/half.before/.claude/settings.json")" ] && [ "$(jq -r ".extraKnownMarketplaces[\"spoolway-companion\"].source.repo" "$c/.claude/settings.json")" = theTestTube/spoolway-companion ]'

# --- 4. a consumer whose types another plugin owns -------------------------------------------

c=$(consumer legacy)
mkdir -p "$c/scripts/gates" "$c/.claude" "$c/.spoolway/pipelines"
printf '# Written by /legacy-harness:spoolway-types\nplugin legacy-harness\nrevision %s\n100644 %s\t.spoolway/pipelines/developing.yml\n' "$WIKI" "$WIKI" > "$c/.spoolway/plugin.lock"
printf 'steps: []\n' > "$c/.spoolway/pipelines/developing.yml"
printf '#!/usr/bin/env bash\nPLUGIN_LOCK_TAKE=/legacy-harness:spoolway-types\n' > "$c/scripts/gates/lock.sh"
printf '{\n  "extraKnownMarketplaces": {\n    "tools": {\n      "source": {"source": "settings", "name": "tools", "plugins": [{"name": "legacy-harness", "source": {"source": "git-subdir", "url": "https://example.com/legacy.git", "path": "claude-plugin", "sha": "%s"}}]}\n    }\n  },\n  "enabledPlugins": {"legacy-harness@tools": true}\n}\n' "$WIKI" > "$c/.claude/settings.json"
commit_all "$c" legacy
cp -a "$c" "$work/legacy.before"
cat > "$work/legacy.answers" <<EOF
topology=mono
pipelines=developing
EOF
out=$(bash "$setup" detect "$c" 2>&1)
check "legacy: detect names the other plugin" 'grep -qx "old plugin	legacy-harness" <<<"$out"' "$out"
out=$(bash "$setup" apply "$work/legacy.answers" "$c" 2>&1); status=$?
check "legacy: apply passes and reports the other plugin" '[ $status -eq 0 ] && grep -q "found the legacy-harness plugin" <<<"$out"' "$out"
check "legacy: its lock, its gate and its pipeline are untouched" \
  'cmp -s "$c/.spoolway/plugin.lock" "$work/legacy.before/.spoolway/plugin.lock" && cmp -s "$c/scripts/gates/lock.sh" "$work/legacy.before/scripts/gates/lock.sh" && cmp -s "$c/.spoolway/pipelines/developing.yml" "$work/legacy.before/.spoolway/pipelines/developing.yml" && [ ! -e "$c/.spoolway/types.subset" ]'
check "legacy: its settings entry is unchanged and the companion's pointer and id are added beside it" \
  '[ "$(jq -S "{t: .extraKnownMarketplaces.tools, e: .enabledPlugins[\"legacy-harness@tools\"]}" "$c/.claude/settings.json")" = "$(jq -S "{t: .extraKnownMarketplaces.tools, e: .enabledPlugins[\"legacy-harness@tools\"]}" "$work/legacy.before/.claude/settings.json")" ] && jq -e ".enabledPlugins[\"spoolway-companion@spoolway-companion\"] and .extraKnownMarketplaces[\"spoolway-companion\"].source.source == \"github\"" "$c/.claude/settings.json" > /dev/null'

# --- 5. a bump ------------------------------------------------------------------------------

c=$work/mono
commit_all "$c" "take the companion"
# What setup left on its branch is merged, and the consumer works from its default branch with an origin.
git -C "$c" switch -q trunk && git -C "$c" merge -q --ff-only spoolway-companion-setup && git -C "$c" branch -q -d spoolway-companion-setup
git init -q --bare -b trunk "$work/origin.git"
git -C "$c" remote add origin "$work/origin.git" && git -C "$c" push -q origin trunk && git -C "$c" remote set-head origin trunk
with_handover=$(git -C "$c" rev-parse HEAD)
rm "$c/scripts/spoolway/handover.sh"; commit_all "$c" "drop a script"
# The settings as a person formats them, not as jq would: four-space indent, keys out of order.
jq --indent 4 '{enabledPlugins, extraKnownMarketplaces}' "$c/.claude/settings.json" | sed 's/": /" :  /' > "$c/.claude/settings.json.new" && mv "$c/.claude/settings.json.new" "$c/.claude/settings.json"
# A consumer that takes Materializing names its scripts in the subset, so a retake writes them.
for p in .spoolway/pipelines/materializing.yml scripts/spoolway/materializing-bind.sh \
  scripts/spoolway/materializing-backing.sh scripts/spoolway/materializing-drafts.sh \
  scripts/spoolway/materializing-gates.sh scripts/spoolway/materializing-handover.sh; do
  grep -qxF "$p" "$c/.spoolway/types.subset" || printf '%s\n' "$p" >> "$c/.spoolway/types.subset"
done
# A consumer with pages. The stub gate speaks the record contract: a page names the path it cites
# (`cites:`) and carries its pin; it is red, owed by the branch, when that path changed since.
printf 'PAGES_DIR=docs/pages\nPAGES_COMMIT_PREFIX=docs(pages):\nPAGES_GATE=bash %s\n' "$work/stub-gate.sh" >> "$c/.spoolway/companion.env"
cat > "$work/stub-gate.sh" <<'GATE'
#!/usr/bin/env bash
[ -e "${STUB_GATE_BROKEN:-/nonexistent}" ] && { echo boom; exit 1; }
red=0
for f in docs/pages/*.md; do
  slug=$(basename "$f" .md)
  pin=$(sed -n 's/^verified_commit: //p' "$f"); cites=$(sed -n 's/^cites: //p' "$f")
  changed=; owed=none
  if ! git diff --quiet "$pin" -- "$cites"; then changed=$cites; owed=branch; red=1; fi
  printf '%s\t%s\ttrue\t\t%s\t%s\tn/a\n' "$slug" "$pin" "$changed" "$owed"
done
if [ $red = 1 ]; then echo "=== RED"; exit 1; fi
echo "=== GREEN"
GATE
mkdir -p "$c/docs/pages"
now=$(git -C "$c" rev-parse HEAD)
printf -- '---\ncites: .spoolway/plugin.lock\nverified_commit: %s\nverified: 2026-01-01\n---\nThe lock names a revision.\n' "$now" > "$c/docs/pages/lock-page.md"
printf -- '---\ncites: scripts/spoolway/materializing-drafts.sh\nverified_commit: %s\nverified: 2026-01-01\n---\nThe drafts script.\n' "$with_handover" > "$c/docs/pages/script-page.md"
printf -- '---\ncites: README.md\nverified_commit: %s\nverified: 2026-01-01\n---\nThe readme.\n' "$now" > "$c/docs/pages/readme-page.md"
mkdir -p "$c/.spoolway/tracker-slots"
cp "$templates/tracker-slots/azure-devops-remote-mcp.md" "$c/.spoolway/tracker-slots/azure-devops-remote-mcp.md"
commit_all "$c" "format"
git -C "$c" push -q origin trunk
cp -a "$repo/claude-plugin" "$STUB_SOURCES/$NEW"
jq '.version="0.2.0"' "$STUB_SOURCES/$NEW/.claude-plugin/plugin.json" > "$STUB_SOURCES/$NEW/.claude-plugin/plugin.json.new" && mv "$STUB_SOURCES/$NEW/.claude-plugin/plugin.json.new" "$STUB_SOURCES/$NEW/.claude-plugin/plugin.json"
printf '# a line the new revision adds to the slot\n' >> "$STUB_SOURCES/$NEW/templates/tracker-slots/azure-devops-remote-mcp.md"
printf '# a line the new revision adds\n' >> "$STUB_SOURCES/$NEW/templates/setup/hooks/github.sh"
printf '# a line the new revision adds to drafts\n' >> "$STUB_SOURCES/$NEW/spoolway/types/scripts/spoolway/materializing-drafts.sh"
bash "$STUB_SOURCES/$NEW/spoolway/types.sh" manifest > "$STUB_SOURCES/$NEW/spoolway/types.manifest"
cp "$c/.spoolway/hooks/github.sh" "$work/github.sh.before"

cp "$c/.claude/settings.json" "$work/settings.before"
out=$(bash "$setup" bump "$NEW" "$c" 2>&1); status=$?
check "bump takes no sha: a revision is the installed copy's, never an argument" '[ $status -eq 64 ]' "$out"
# The person runs it from a spoolway task worktree: a linked checkout on a task branch, which must not move.
tw=$work/taskwt
git -C "$c" worktree add -q "$tw" -b task/some-task trunk
echo "work in progress" > "$tw/untracked.txt"
tw_before=$(snapshot "$tw"); tw_head=$(git -C "$tw" rev-parse HEAD)
: > "$CLAUDE_CONFIG_DIR/claude.log"
out=$(STUB_REV=$NEW bash "$setup" bump "$tw" 2>&1); status=$?
bw=$(sed -n 's/^bump checkout\t//p' <<<"$out")
br=spoolway-companion-${NEW:0:12}
check "bump passes" '[ $status -eq 0 ] && [ -d "$bw" ]' "$out"
check "bump never switches the branch of the checkout it ran in: a task worktree keeps its branch and its files" \
  '[ "$(git -C "$tw" rev-parse --abbrev-ref HEAD)" = task/some-task ] && [ "$(git -C "$tw" rev-parse HEAD)" = "$tw_head" ] && [ "$tw_before" = "$(snapshot "$tw")" ] && [ "$(git -C "$tw" status --porcelain)" = "?? untracked.txt" ]' "$(git -C "$tw" status --porcelain)"
check "bump leaves settings.json byte-identical, as a person formatted it" 'cmp -s "$bw/.claude/settings.json" "$work/settings.before" && [ -z "$(git -C "$bw" diff HEAD~1 -- .claude/settings.json)" ]' "$(git -C "$bw" diff HEAD~1 -- .claude/settings.json)"
check "bump updates the marketplace and the plugin, at user scope" \
  'grep -qx "plugin marketplace update spoolway-companion" "$CLAUDE_CONFIG_DIR/claude.log" && grep -qx "plugin update spoolway-companion@spoolway-companion --scope user" "$CLAUDE_CONFIG_DIR/claude.log" && ! grep -q -- "--scope project" "$CLAUDE_CONFIG_DIR/claude.log"' "$(cat "$CLAUDE_CONFIG_DIR/claude.log")"
check "bump retakes the types and the lock" 'grep -qx "revision $NEW" "$bw/.spoolway/plugin.lock"' "$out"
check "bump writes back a missing consumer script" '[ -x "$bw/scripts/spoolway/handover.sh" ]' "$out"
check "bump prints the template's change and leaves the consumer's copy alone" \
  'grep -q "^+# a line the new revision adds" <<<"$out" && grep -q "template setup/hooks/github.sh changed upstream" <<<"$out" && cmp -s "$bw/.spoolway/hooks/github.sh" "$work/github.sh.before"' "$out"
check "bump prints the change of a copied tracker slot template, at its consumer path, and leaves the copy alone" \
  'grep -q "template tracker-slots/azure-devops-remote-mcp.md changed upstream; apply to .spoolway/tracker-slots/azure-devops-remote-mcp.md by hand" <<<"$out" && grep -q "^+# a line the new revision adds to the slot" <<<"$out" && cmp -s "$bw/.spoolway/tracker-slots/azure-devops-remote-mcp.md" "$templates/tracker-slots/azure-devops-remote-mcp.md"' "$out"
check "bump retakes the changed materializing type into the consumer" \
  'grep -qx "# a line the new revision adds to drafts" "$bw/scripts/spoolway/materializing-drafts.sh" && [ -x "$bw/scripts/spoolway/materializing-drafts.sh" ]' "$out"
check "bump commits on a branch it created, in a checkout of its own, one commit ahead of the default branch" \
  '[ "$(git -C "$bw" rev-parse --abbrev-ref HEAD)" = "$br" ] && [ -z "$(git -C "$bw" status --porcelain)" ] && [ "$(git -C "$bw" rev-list --count origin/trunk..HEAD)" = 1 ] && [ "$(git -C "$bw" log -1 --format=%s)" = "chore(setup): bump the companion to ${NEW:0:12}" ] && [ "$(git -C "$c" rev-parse --abbrev-ref HEAD)" = trunk ]' "$out"
check "the bump lists the pages its retake made stale, with the diff to read, and not the green one" \
  'grep -q "^stale page.lock-page" <<<"$out" && grep -q "^stale page.script-page" <<<"$out" && ! grep -q "readme-page" <<<"$out" && grep -q "read: git -C $bw diff $with_handover -- scripts/spoolway/materializing-drafts.sh" <<<"$out" && grep -q "pages.2 stale" <<<"$out"' "$out"

out=$(bash "$setup" bump-pr "$bw" 2>&1); status=$?
check "bump-pr refuses while a page is stale, and pushes nothing" \
  '[ $status -ne 0 ] && grep -q "pages are still stale" <<<"$out" && [ ! -s "$GH_PR_LOG" ] && [ -z "$(git -C "$c" ls-remote --heads origin "$br")" ]' "$out"
out=$(bash "$setup" pin-pages "$bw" readme-page 2>&1); status=$?
check "pin-pages refuses a page that is not stale" '[ $status -ne 0 ] && grep -q "not red" <<<"$out"' "$out"
out=$(bash "$setup" pin-pages "$bw" lock-page 2>&1); status=$?
check "pin-pages moves a page's pin to the checkout's HEAD in one commit and changes nothing else" \
  '[ $status -eq 0 ] && grep -qx "verified_commit: $(git -C "$bw" rev-parse HEAD~1)" "$bw/docs/pages/lock-page.md" && [ "$(git -C "$bw" show --name-only --format= HEAD)" = docs/pages/lock-page.md ] && [ "$(git -C "$bw" diff HEAD~1 -- docs/pages/lock-page.md | grep -c "^[+-][^+-]")" = 4 ] && grep -q "^stale page.script-page" <<<"$out" && ! grep -q "^stale page.lock-page" <<<"$out"' "$out"
# A page that no longer holds is recompiled through the consumer's write path, which moves its own pin.
printf -- '---\ncites: scripts/spoolway/materializing-drafts.sh\nverified_commit: %s\nverified: 2026-12-02\n---\nThe drafts script, recompiled.\n' "$(git -C "$bw" rev-parse HEAD)" > "$bw/docs/pages/script-page.md"
out=$(bash "$setup" bump-pr "$bw" 2>&1); status=$?
check "bump-pr refuses a dirty tree" '[ $status -ne 0 ] && grep -q "uncommitted" <<<"$out"' "$out"
commit_all "$bw" "docs(pages): recompile script-page"
out=$(bash "$setup" pages "$bw" 2>&1)
check "after the pins and the recompile no page is stale" 'grep -q "^pages.green" <<<"$out"' "$out"
# Several pages in one pin: the subject counts them, so it stays short, and the body names each one.
before_several=$(git -C "$bw" rev-parse HEAD)
for f in .spoolway/plugin.lock README.md scripts/spoolway/materializing-drafts.sh; do printf '# moved\n' >> "$bw/$f"; done
commit_all "$bw" "move every cited file"
out=$(bash "$setup" pin-pages "$bw" script-page lock-page readme-page 2>&1); status=$?
check "pin-pages of several pages names their number in the subject, keeping the prefix" \
  '[ $status -eq 0 ] && [ "$(git -C "$bw" log -1 --format=%s)" = "docs(pages): re-verify 3 page(s) after the companion bump" ]' "$out $(git -C "$bw" log -1 --format=%s)"
check "pin-pages of several pages names every slug in the commit body, one a line, in one commit of those pages" \
  '[ "$(git -C "$bw" log -1 --format=%b)" = "$(printf "script-page\nlock-page\nreadme-page")" ] && [ "$(git -C "$bw" rev-list --count "$before_several..HEAD")" = 2 ] && [ "$(git -C "$bw" show --name-only --format= HEAD | wc -l)" = 3 ]' "$(git -C "$bw" log -1 --format=%B)"
git -C "$bw" reset -q --hard "$before_several"
# A gate that crashes with exit 1 and no record judged nothing: neither pages nor bump-pr may call it green.
export STUB_GATE_BROKEN=$work/broken
: > "$STUB_GATE_BROKEN"
out=$(bash "$setup" pages "$bw" 2>&1); status=$?
out2=$(bash "$setup" bump-pr "$bw" 2>&1); status2=$?
check "a gate that exits 1 with no record is a failure for pages and for bump-pr, which pushes nothing" \
  '[ $status -ne 0 ] && [ $status2 -ne 0 ] && grep -q "did not run" <<<"$out" && grep -q "did not run" <<<"$out2" && ! grep -q "pages.green" <<<"$out" && [ -z "$(git -C "$c" ls-remote --heads origin "$br")" ]' "$out $out2"
rm -f "$STUB_GATE_BROKEN"; unset STUB_GATE_BROKEN
out=$(bash "$setup" bump-pr "$bw" 2>&1); status=$?
check "bump-pr pushes the branch and opens the pull request against the default branch" \
  '[ $status -eq 0 ] && grep -q "^pull request.https://example.test/pull/1" <<<"$out" && [ -n "$(git -C "$c" ls-remote --heads origin "$br")" ] && grep -q -- "--base trunk --head $br" "$GH_PR_LOG"' "$out $(cat "$GH_PR_LOG" 2>/dev/null)"

echo OPEN > "$GH_PR_STATE"
out=$(bash "$setup" bump-finish "$bw" 2>&1); status=$?
check "bump-finish refuses while the pull request is open and deletes nothing" \
  '[ $status -eq 75 ] && [ -d "$bw" ] && [ -n "$(git -C "$c" ls-remote --heads origin "$br")" ] && git -C "$c" show-ref --verify --quiet "refs/heads/$br"' "$out"
# The pull request merges: the default branch takes the bump.
git -C "$c" fetch -q origin && git -C "$c" merge -q --ff-only "origin/$br" && git -C "$c" push -q origin trunk
echo MERGED > "$GH_PR_STATE"
out=$(bash "$setup" bump-finish "$bw" 2>&1); status=$?
check "bump-finish, the pull request merged, deletes the remote and local branch and the checkout" \
  '[ $status -eq 0 ] && [ ! -e "$bw" ] && [ -z "$(git -C "$c" ls-remote --heads origin "$br")" ] && ! git -C "$c" show-ref --verify --quiet "refs/heads/$br" && ! git -C "$c" worktree list | grep -q spoolway-bump' "$out $(git -C "$c" worktree list)"
git -C "$c" worktree remove --force "$tw"; git -C "$c" branch -q -D task/some-task
rm -f "$GH_PR_STATE"

lock_before=$(cat "$c/.spoolway/plugin.lock")
heads_before=$(git -C "$c" branch --list | wc -l)
out=$(STUB_REV=$NEW bash "$setup" bump "$c" 2>&1); status=$?
check "a bump with nothing new keeps the lock, the types and settings.json, and creates no branch" \
  '[ $status -eq 0 ] && grep -q "kept the types: .spoolway/plugin.lock is at ${NEW:0:12}" <<<"$out" && grep -q "nothing changed: no branch" <<<"$out" && [ "$lock_before" = "$(cat "$c/.spoolway/plugin.lock")" ] && cmp -s "$c/.claude/settings.json" "$work/settings.before" && [ "$heads_before" = "$(git -C "$c" branch --list | wc -l)" ] && [ ! -d "$c/.git/spoolway-bump/${NEW:0:12}" ] && [ -z "$(git -C "$c" ls-remote --heads origin "spoolway-companion-*")" ]' "$out"
cp -a "$repo/claude-plugin" "$STUB_SOURCES/$NEWER"
jq '.version="0.3.0"' "$STUB_SOURCES/$NEWER/.claude-plugin/plugin.json" > "$STUB_SOURCES/$NEWER/.claude-plugin/plugin.json.new" && mv "$STUB_SOURCES/$NEWER/.claude-plugin/plugin.json.new" "$STUB_SOURCES/$NEWER/.claude-plugin/plugin.json"
out=$(STUB_REV=$NEWER bash "$setup" bump "$c" 2>&1); status=$?
bw2=$(sed -n 's/^bump checkout\t//p' <<<"$out")
check "a later revision moves the lock in its own checkout and still not settings.json" \
  '[ $status -eq 0 ] && grep -qx "revision $NEWER" "$bw2/.spoolway/plugin.lock" && cmp -s "$bw2/.claude/settings.json" "$work/settings.before" && [ "$(git -C "$c" rev-parse --abbrev-ref HEAD)" = trunk ] && grep -qx "revision $NEW" "$c/.spoolway/plugin.lock"' "$out"
out=$(STUB_REV=$NEWER bash "$setup" bump "$c" 2>&1); status=$?
check "a second run of an unfinished bump stops before writing anything" '[ $status -eq 0 ] && grep -q "is unfinished" <<<"$out"' "$out"
# The person closes the pull request unmerged (nothing was pushed): the checkout and the branch go.
echo CLOSED > "$GH_PR_STATE"
out=$(bash "$setup" bump-finish "$bw2" 2>&1); status=$?
check "bump-finish of a closed pull request removes the checkout and the local branch, a remote branch that never existed included" \
  '[ $status -eq 0 ] && [ ! -e "$bw2" ] && ! git -C "$c" show-ref --verify --quiet "refs/heads/spoolway-companion-${NEWER:0:12}"' "$out"
rm -f "$GH_PR_STATE"
# A later commit that ships the same types (a bump's own merge): the retake would move only the
# lock's revision, so there is nothing to bump.
SAME=5555555555555555555555555555555555555555
cp -a "$STUB_SOURCES/$NEW" "$STUB_SOURCES/$SAME"
jq '.version="0.2.1"' "$STUB_SOURCES/$SAME/.claude-plugin/plugin.json" > "$STUB_SOURCES/$SAME/.claude-plugin/plugin.json.new" && mv "$STUB_SOURCES/$SAME/.claude-plugin/plugin.json.new" "$STUB_SOURCES/$SAME/.claude-plugin/plugin.json"
lock_before=$(cat "$c/.spoolway/plugin.lock")
heads_before=$(git -C "$c" branch --list | wc -l)
out=$(STUB_REV=$SAME bash "$setup" bump "$c" 2>&1); status=$?
check "a bump whose retake changes only the lock's revision stops: nothing to bump, no branch, no checkout, no pull request" \
  '[ $status -eq 0 ] && grep -q "nothing to bump: the plugin'"'"'s types are unchanged" <<<"$out" && grep -q "kept the types: the plugin'"'"'s types are unchanged at ${SAME:0:12}" <<<"$out" && [ "$lock_before" = "$(cat "$c/.spoolway/plugin.lock")" ] && [ "$heads_before" = "$(git -C "$c" branch --list | wc -l)" ] && ! git -C "$c" show-ref --verify --quiet "refs/heads/spoolway-companion-${SAME:0:12}" && [ ! -e "$c/.git/spoolway-bump/${SAME:0:12}" ] && [ -z "$(git -C "$c" ls-remote --heads origin "spoolway-companion-*")" ] && ! grep -q "^bump checkout" <<<"$out"' "$out"

c2=$(consumer nolockbump)
out=$(bash "$setup" bump "$c2" 2>&1); status=$?
check "bump on a consumer with no lock says to run setup first" '[ $status -ne 0 ] && grep -q "run setup first" <<<"$out"' "$out"

# --- 6. prune: stale project-scope install records ------------------------------------------
# The registry is a fixture under the throwaway CLAUDE_CONFIG_DIR; the owner's real file is checked
# byte-for-byte at the end. prune is machine-scoped: it reads no consumer.

reg=$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json
mkdir -p "$work/live-project"
prune_fixture() { cat > "$reg"; }
prune_run() { out=$(bash "$setup" prune "$@" 2>&1); status=$?; }
backups() { find "$CLAUDE_CONFIG_DIR/plugins" -maxdepth 1 -name 'installed_plugins.json.bak-prune-*' | wc -l; }

prune_fixture <<EOF
{
  "version": 2,
  "plugins": {
    "user-live@p": [
      {"scope": "user", "installPath": "/cache/u", "gitCommitSha": "aaaa11112222333344445555"},
      {"scope": "project", "projectPath": "$work/live-project", "gitCommitSha": "bbbb11112222333344445555"}
    ],
    "user-missing@p": [
      {"scope": "user", "installPath": "/cache/u2", "gitCommitSha": "cccc11112222333344445555"},
      {"scope": "project", "projectPath": "$work/gone-project", "gitCommitSha": "dddd11112222333344445555"}
    ],
    "only-live@p": [
      {"scope": "project", "projectPath": "$work/live-project", "version": "0.1.0"}
    ],
    "only-user@p": [
      {"scope": "user", "installPath": "/cache/u3", "gitCommitSha": "eeee11112222333344445555"}
    ]
  }
}
EOF
cp "$reg" "$work/reg.before"

prune_run --dry-run
check "prune --dry-run lists each record it would drop, grouped by plugin, revision and live/missing" \
  '[ $status -eq 0 ] && grep -q "^would drop.user-live@p.project.bbbb11112222.live.$work/live-project" <<<"$out" && grep -q "^would drop.user-missing@p.project.dddd11112222.missing.$work/gone-project" <<<"$out" && ! grep -q "only-live@p" <<<"$out" && ! grep -q "only-user@p" <<<"$out" && grep -q "^prune.would drop 2 record(s)" <<<"$out"' "$out"
check "prune --dry-run leaves the file byte-identical and writes no backup" \
  'cmp -s "$work/reg.before" "$reg" && [ "$(backups)" = 0 ]' "$out"

prune_run
check "prune drops the project records of a plugin that has a user record, live or missing, and keeps one user-scope record" \
  '[ $status -eq 0 ] && [ "$(jq -r "(.plugins[\"user-live@p\"]|length)" "$reg")" = 1 ] && [ "$(jq -r ".plugins[\"user-live@p\"][0].scope" "$reg")" = user ] && [ "$(jq -r "(.plugins[\"user-missing@p\"]|length)" "$reg")" = 1 ] && [ "$(jq -r ".plugins[\"user-missing@p\"][0].scope" "$reg")" = user ]' "$out"
check "prune keeps a live project record of a plugin that has no user record, and its lone user record" \
  '[ "$(jq -r "(.plugins[\"only-live@p\"]|length)" "$reg")" = 1 ] && [ "$(jq -r ".plugins[\"only-live@p\"][0].scope" "$reg")" = project ] && [ "$(jq -r "(.plugins[\"only-user@p\"]|length)" "$reg")" = 1 ]' "$out"
check "prune writes a timestamped backup first, equal to the file before the change" \
  '[ "$(backups)" = 1 ] && cmp -s "$work/reg.before" "$(find "$CLAUDE_CONFIG_DIR/plugins" -maxdepth 1 -name "installed_plugins.json.bak-prune-*")"' "$out"
check "prune reports what it dropped and where the backup is, and leaves valid JSON" \
  'grep -q "^dropped.user-live@p.project.bbbb11112222.live" <<<"$out" && grep -q "^prune.dropped 2 record(s).backup " <<<"$out" && [ "$(jq -r .version "$reg")" = 2 ]' "$out"

# project-only, path missing: dropping the only record would leave the plugin with none: refused.
rm -f "$CLAUDE_CONFIG_DIR/plugins/"installed_plugins.json.bak-prune-*
prune_fixture <<EOF
{"version": 2, "plugins": {
  "only-missing@p": [{"scope": "project", "projectPath": "$work/gone-project", "gitCommitSha": "ffff11112222"}]
}}
EOF
cp "$reg" "$work/reg.refuse"
prune_run
check "prune refuses, writing nothing and no backup, when the result would leave a plugin with no record" \
  '[ $status -ne 0 ] && grep -q "^refuse.only-missing@p" <<<"$out" && grep -q "no record" <<<"$out" && cmp -s "$work/reg.refuse" "$reg" && [ "$(backups)" = 0 ]' "$out"

# Nothing to prune: only user records, and live project records of plugins without a user record.
prune_fixture <<EOF
{"version": 2, "plugins": {
  "only-user@p": [{"scope": "user", "installPath": "/cache/u"}],
  "only-live@p": [{"scope": "project", "projectPath": "$work/live-project"}]
}}
EOF
cp "$reg" "$work/reg.nothing"
prune_run
check "nothing to prune: the command passes, changes nothing and writes no backup" \
  '[ $status -eq 0 ] && grep -qx "nothing to prune" <<<"$out" && cmp -s "$work/reg.nothing" "$reg" && [ "$(backups)" = 0 ]' "$out"

rm -f "$reg"
prune_run
check "no installed_plugins.json: prune is a no-op that writes nothing" \
  '[ $status -eq 0 ] && grep -qx "nothing to prune" <<<"$out" && [ ! -e "$reg" ]' "$out"

# --- 7. memex: the machine's config and index timer -----------------------------------------
# `memex` and `systemctl` are stubs and HOME is a throwaway one: nothing here touches the real
# index, the real config or the real user manager.

export MEMEX_LOG="$work/memex.log"
cat > "$work/bin/memex" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  *--version*) echo "memex 0.0.0-stub" ;;
  "index stats"*) printf 'index: x\ndocuments: 80000\nvectors: %s (dims 768, model gemma)\n' "${MEMEX_VECTORS:-14775}" ;;
  "daemon enable"*)
    echo "$*" >> "$MEMEX_LOG"
    [ -f "$HOME/.config/systemd/user/memex-index.timer.d/boot-only.conf" ] && echo "boot-only drop-in was on disk" >> "$MEMEX_LOG"
    u=$HOME/.config/systemd/user; cfg=$HOME/.memex/config.toml
    mkdir -p "$u" "$HOME/.memex"
    printf '[Service]\nExecStart=/x/memex index\n' > "$u/memex-index.service"
    printf '[Timer]\nOnBootSec=5min\nOnUnitActiveSec=3600s\n' > "$u/memex-index.timer"
    grep -qs '^auto_index_on_search' "$cfg" || { printf '# Background indexing handles freshness.\nauto_index_on_search = false\n\n'; cat "$cfg" 2> /dev/null || true; } > "$cfg.tmp"
    [ -f "$cfg.tmp" ] && mv "$cfg.tmp" "$cfg"
    printf 'index_service_mode = "interval"\nindex_service_interval = 3600\n' >> "$cfg" ;;
  *) echo "fake memex: unexpected $*" >&2; exit 2 ;;
esac
STUB
cat > "$work/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$MEMEX_LOG"
if [ "$*" = "--user show-environment" ] && [ -n "${STUB_FASTEMBED:-}" ]; then echo "FASTEMBED_CACHE_DIR=$STUB_FASTEMBED"; fi
exit 0
STUB
chmod +x "$work/bin/memex" "$work/bin/systemctl"
hsnap() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum); }
mhome() { local h=$work/home-$1; rm -rf "$h"; mkdir -p "$h/.memex/index"; printf '%s\n' "$h"; }
msetup() { HOME=$1 bash "$setup" memex "$2" "$3" 2>&1; }
mcfgval() { grep -E "^$2 *=" "$1/.memex/config.toml" | tail -n 1 | cut -d= -f2- | tr -d ' "'; }

printf 'memex_schedule=boot\nmemex_auto_index_on_search=false\n' > "$work/memex-boot.answers"
export STUB_FASTEMBED=/cache
h=$(mhome boot)
before=$(hsnap "$h"); : > "$MEMEX_LOG"
out=$(msetup "$h" plan "$work/memex-boot.answers"); status=$?
check "memex plan writes nothing and starts nothing" '[ $status -eq 0 ] && [ "$before" = "$(hsnap "$h")" ] && ! grep -q "daemon enable" "$MEMEX_LOG"' "$out"
check "memex plan names the config keys, both drop-ins and the daemon call" \
  'grep -q "would: added embeddings = \"local\" to $h/.memex/config.toml" <<<"$out" && grep -q "would: added auto_index_on_search = false" <<<"$out" && grep -q "would: wrote $h/.config/systemd/user/memex-index.service.d/limits.conf" <<<"$out" && grep -q "would: wrote $h/.config/systemd/user/memex-index.timer.d/boot-only.conf" <<<"$out" && grep -q "would: ran memex daemon enable" <<<"$out"' "$out"

: > "$MEMEX_LOG"
out=$(msetup "$h" apply "$work/memex-boot.answers"); status=$?
check "memex apply: embeddings on, auto-index off, timer installed once" \
  '[ $status -eq 0 ] && [ "$(mcfgval "$h" embeddings)" = local ] && [ "$(mcfgval "$h" auto_index_on_search)" = false ] && [ "$(grep -c "^daemon enable --interval 3600" "$MEMEX_LOG")" = 1 ]' "$out"
check "memex apply: the 3-minute drop-in resets the hourly lines, the limits drop-in is written" \
  'grep -qx "OnStartupSec=3min" "$h/.config/systemd/user/memex-index.timer.d/boot-only.conf" && grep -qx "OnUnitActiveSec=" "$h/.config/systemd/user/memex-index.timer.d/boot-only.conf" && grep -qx "MemoryHigh=2500M" "$h/.config/systemd/user/memex-index.service.d/limits.conf"' "$out"
check "memex apply: the drop-in is on disk before the daemon call, which loads it with its one restart" \
  'grep -qx "boot-only drop-in was on disk" "$MEMEX_LOG"' "$(cat "$MEMEX_LOG")"
check "memex apply: nothing leaks into a consumer's companion.env or the checkout" '! grep -q "memex" <<<"$(cat "$work/mono/.spoolway/companion.env" 2>/dev/null)"'
out=$(HOME=$h bash "$setup" detect "$work/mono" 2>&1)
check "detect reads the memex facts back" \
  'grep -qx "memex schedule	boot" <<<"$out" && grep -qx "memex embeddings	local" <<<"$out" && grep -qx "memex auto_index_on_search	false" <<<"$out" && grep -qx "memex limits drop-in	present" <<<"$out" && grep -qx "memex vectors	14775" <<<"$out"' "$out"

before=$(hsnap "$h"); : > "$MEMEX_LOG"
out=$(msetup "$h" apply "$work/memex-boot.answers"); status=$?
check "a second memex apply changes nothing and does not call the daemon again" \
  '[ $status -eq 0 ] && [ "$before" = "$(hsnap "$h")" ] && ! grep -q "daemon enable" "$MEMEX_LOG" && grep -qx "nothing to add" <<<"$out"' "$out"

printf 'memex_schedule=hourly\nmemex_auto_index_on_search=true\n' > "$work/memex-hourly.answers"
h=$(mhome hourly); : > "$MEMEX_LOG"
out=$(msetup "$h" apply "$work/memex-hourly.answers"); status=$?
check "hourly: no 3-minute drop-in, the limits drop-in, and auto-index true survives the daemon call" \
  '[ $status -eq 0 ] && [ ! -e "$h/.config/systemd/user/memex-index.timer.d/boot-only.conf" ] && [ -f "$h/.config/systemd/user/memex-index.service.d/limits.conf" ] && [ "$(mcfgval "$h" auto_index_on_search)" = true ] && [ "$(HOME=$h bash "$setup" detect "$work/mono" | grep "^memex schedule")" = "memex schedule	hourly" ]' "$out"
out=$(msetup "$h" apply "$work/memex-boot.answers")
check "a different answer than the timer on disk is reported and the timer is kept" \
  'grep -q "kept the memex-index timer as it is (hourly), the answer was boot" <<<"$out" && [ "$(mcfgval "$h" auto_index_on_search)" = true ] && grep -q "kept $h/.memex/config.toml auto_index_on_search: it is \"true\", the answer was \"false\"" <<<"$out"' "$out"

h=$(mhome low); : > "$MEMEX_LOG"
out=$(MEMEX_VECTORS=128 msetup "$h" apply "$work/memex-boot.answers"); status=$?
check "an index with almost no vectors gets no timer: the backfill is to do by hand first" \
  '[ $status -eq 0 ] && grep -q "to do: the index holds 128 vectors" <<<"$out" && [ ! -e "$h/.config/systemd/user/memex-index.timer" ] && ! grep -q "daemon enable" "$MEMEX_LOG" && [ "$(mcfgval "$h" embeddings)" = local ]' "$out"

h=$(mhome off); mkdir -p "$h/.memex"; printf 'embeddings = false\n[ui]\ntheme = "dark"\n' > "$h/.memex/config.toml"
out=$(msetup "$h" apply "$work/memex-boot.answers")
check "embeddings = false is reported, kept, and the tables below it stay intact" \
  'grep -q "to do: $h/.memex/config.toml embeddings is \"false\"" <<<"$out" && [ "$(mcfgval "$h" embeddings)" = false ] && grep -qx "theme = \"dark\"" "$h/.memex/config.toml"' "$out"

printf 'memex_schedule=none\nmemex_auto_index_on_search=true\n' > "$work/memex-none.answers"
printf 'memex_schedule=none\n' > "$work/memex-none2.answers"
h=$(mhome none); out=$(msetup "$h" apply "$work/memex-none.answers")
check "no schedule: nothing installed, auto-index set as answered, the manual command named" \
  '[ ! -e "$h/.config/systemd/user" ] && [ "$(mcfgval "$h" auto_index_on_search)" = true ] && grep -q "no memex schedule: run .memex index embed. by hand" <<<"$out"' "$out"
msetup "$(mhome keep)" apply "$work/memex-boot.answers" > /dev/null; h=$work/home-keep
out=$(msetup "$h" apply "$work/memex-none2.answers")
check "no schedule on a machine that has one: reported and kept, never removed" 'grep -q "kept the memex-index timer (boot)" <<<"$out" && [ -f "$h/.config/systemd/user/memex-index.timer" ]' "$out"

out=$(PATH=/usr/bin:/bin HOME=$(mhome nomemex) bash "$setup" memex apply "$work/memex-boot.answers" 2>&1); status=$?
check "no memex on PATH: a to do line, no failure" '[ $status -eq 0 ] && grep -q "to do: memex is not on PATH" <<<"$out"' "$out"
printf 'memex_schedule=daily\n' > "$work/memex-bad.answers"
out=$(msetup "$(mhome bad)" apply "$work/memex-bad.answers"); status=$?
check "a schedule that is none, hourly or boot only" '[ $status -ne 0 ] && grep -q "none, hourly or boot" <<<"$out"' "$out"

unset STUB_FASTEMBED
out=$(msetup "$(mhome nocache)" apply "$work/memex-boot.answers")
check "a user manager without FASTEMBED_CACHE_DIR is named to do" 'grep -q "to do: FASTEMBED_CACHE_DIR is not in the systemd user environment" <<<"$out"' "$out"

c=$(consumer withmemex)
printf 'topology=mono\nmemex_schedule=boot\nmemex_auto_index_on_search=false\n' > "$work/withmemex.answers"
out=$(bash "$setup" apply "$work/withmemex.answers" "$c" 2>&1)
check "the consumer apply ignores the memex keys: none reaches companion.env, none is written for the machine" \
  '! grep -qi memex "$c/.spoolway/companion.env" 2>/dev/null && [ ! -e "$HOME/.memex/config.toml" ] && [ ! -e "$HOME/.config/systemd" ]' "$out"

# --- the content rule -----------------------------------------------------------------------

check "no project-specific name in the skill, its templates or this suite" \
  '! grep -rniE "$(printf "\x69[- ]?\x63\x68\x69\x6e\x67")" "$repo/claude-plugin/skills/setup" "$templates" "$repo/tests/spoolway-setup.test.sh"'
check "the owner's real installed_plugins.json is byte-identical (the tests ran on a temporary HOME)" \
  '[ "$real_before" = "$(if [ -f "$real_installed" ]; then sha256sum "$real_installed"; else echo absent; fi)" ]'

echo
[ $failures -eq 0 ] && echo "all passed" || echo "$failures failed"
[ $failures -eq 0 ]
