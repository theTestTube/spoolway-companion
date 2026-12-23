#!/usr/bin/env bash
# Moves the Claude models the pipelines name from one version to another. It prints
# tab-separated lines, and never commits, queues, overrides or reloads anything.
#
#   model-sync.sh apply    --model <m> --target <v> [--source <v>] [--base <ref>]
#       in a checkout of the companion: rewrite types/setup/pipelines/, raise the minor `version:`
#       of each file whose models move, regenerate types.manifest, list what still names the old id
#   model-sync.sh instance --model <m> --target <v> [--source <v>] <name|path>
#       read-only: what one consumer needs to take the change
#   model-sync.sh running  --model <m> --target <v> [--source <v>] <name|path>
#       read-only: the override commands that move the pipelines of its unfinished tasks now
#
# <m> is a family (`opus`), <v> a version (`5.6` or `5-6`), higher or lower than the source. With
# no --source every version of the family moves. Only a bare `claude-<m>-<v>` id matches: an id
# behind a provider prefix (`openrouter/...`, `anthropic.claude-...`) is another contract.

set -euo pipefail

usage() { sed -n '5,13s/^#   //p' "$0" >&2; exit 64; }
die() { echo "model-sync: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

[ $# -ge 1 ] || usage
cmd=$1; shift
model='' target='' source='' base='' where=''
while [ $# -gt 0 ]; do
  case $1 in
    --model | --target | --source | --base)
      [ $# -ge 2 ] || usage
      printf -v "${1#--}" '%s' "$2"; shift 2 ;;
    -*) usage ;;
    *) [ -z "$where" ] || usage; where=$1; shift ;;
  esac
done
model=${model#claude-}; target=${target//./-}; source=${source//./-}
[[ $model =~ ^[a-z]+$ ]] || die "--model takes a family such as opus, not '$model'"
[[ $target =~ ^[0-9]+(-[0-9]+)*$ ]] || die "--target takes a version such as 5.6, not '$target'"
[[ -z $source || $source =~ ^[0-9]+(-[0-9]+)*$ ]] || die "--source takes a version such as 5.5, not '$source'"

to=claude-$model-$target
# The bounds on both sides keep claude-opus-5 out of claude-opus-5-5 and leave prefixed ids alone.
left='(^|[^A-Za-z0-9./_-])'
right='($|[^A-Za-z0-9_-])'
from="$left(claude-$model-${source:-[0-9]+(-[0-9]+)*})$right"
last=3; [ -n "$source" ] || last=4   # the group of $right: the open version adds one of its own

# old_ids <file>...: `<file>:<line>\t<id>` for each line naming a source id that is not the target.
old_ids() {
  { LC_ALL=C grep -HnE -- "$from" "$@" 2> /dev/null || true; } | while IFS= read -r l; do
    id=$(grep -oE -- "claude-$model-[0-9]+(-[0-9]+)*" <<< "${l#*:*:}" | grep -vxF -- "$to" | head -n 1) || true
    if [ -n "$id" ]; then printf '%s\t%s\n' "$(cut -d: -f1,2 <<< "$l")" "$id"; fi
  done
}
# named_in <pathspec>...: old_ids over the tracked files. A tracked link to a directory makes grep
# exit 2, which is no failure here.
named_in() {
  { git ls-files -z -- . "$@" | xargs -0 -r grep -lIE -- "$from" 2> /dev/null || true; } \
    | while IFS= read -r f; do old_ids "$f"; done
}
version_of() { sed -nE 's/^version: "([0-9]+\.[0-9]+)"$/\1/p' | head -n 1; }

apply() {
  local root types f rel have was new n=0
  [ -z "$where" ] || usage
  root=$(git rev-parse --show-toplevel)
  cd "$root"
  types=claude-plugin/spoolway/types/setup/pipelines
  [ -d "$types" ] || die "$root is not a checkout of the companion: it has no $types"
  base=${base:-origin/HEAD}
  git rev-parse -q --verify "$base^{commit}" > /dev/null || die "no base $base here; name it with --base"
  for f in "$types"/*.yml; do
    [ -n "$(old_ids "$f")" ] || continue
    rel=${f##*/}
    # Twice: neighbours that share one bounding character match on alternate passes.
    sed -i -E -e "s#$from#\\1$to\\$last#g" -e "s#$from#\\1$to\\$last#g" "$f"
    n=$((n + 1))
    have=$(version_of < "$f")
    was=$(git show "$base:$f" 2> /dev/null | version_of || true)
    new=$have
    # One pull request raises a version once, however many families it moves.
    if [ -n "$have" ] && [ "$have" = "$was" ]; then
      new=${have%.*}.$((${have#*.} + 1))
      sed -i -E "s/^version: \"$have\"\$/version: \"$new\"/" "$f"
    fi
    say "changed	$rel	$to	version ${was:-none} -> ${new:-none}"
  done
  if [ $n = 0 ]; then say "nothing	no pipeline names another ${source:+$source }$model version"; return 0; fi
  bash claude-plugin/spoolway/types.sh manifest > claude-plugin/spoolway/types.manifest.new
  mv claude-plugin/spoolway/types.manifest.new claude-plugin/spoolway/types.manifest
  say "manifest	regenerated"
  named_in ':!:.spoolway' ':!:tests/fixtures' ':!:.wiki' | sed 's/^/left	/'
}

project_homes() { local p; for p in "$HOME"/.spoolway/*/project.toml; do [ -f "$p" ] && dirname "$p"; done; return 0; }
proj_root() { sed -nE 's/^root[[:space:]]*=[[:space:]]*"(.*)"[[:space:]]*$/\1/p' "$1/project.toml" | head -n 1; }
common() { git -C "$1" rev-parse --path-format=absolute --git-common-dir 2> /dev/null; }

# resolve: sets $root (the registered checkout) and $home (its spoolway home) from a name or path.
resolve() {
  local h r hits=0
  [ -n "$where" ] || usage
  while IFS= read -r h; do
    r=$(proj_root "$h")
    [ -d "$r/.spoolway" ] || continue
    if [ "${r##*/}" = "$where" ] || { [ -d "$where" ] && [ -n "$(common "$where")" ] && [ "$(common "$r")" = "$(common "$where")" ]; }; then
      root=$r; home=$h; hits=$((hits + 1))
    fi
  done < <(project_homes)
  [ $hits = 1 ] || die "$hits spoolway projects on this machine match '$where'; name one by its path"
}

# steps <pipeline file>: `<step>\t<model>` for each step on a source id.
steps() {
  awk '/^  - id: / { id = $3 } /^    model: / { print id "\t" $2 }' "$1" | while IFS=$'\t' read -r s m; do
    if [ "$m" != "$to" ] && grep -qE -- "$from" <<< "$m"; then printf '%s\t%s\n' "$s" "$m"; fi
  done
}

instance() {
  local f dev
  resolve
  cd "$root"
  say "root	$root"
  say "home	$home"
  say "base	$(git symbolic-ref -q --short refs/remotes/origin/HEAD | sed 's#^origin/##' || true)"
  say "lock	$(sed -n 's/^revision //p' .spoolway/plugin.lock 2> /dev/null | grep . || echo none)"
  dev=$(sed -n 's/^DEVELOPING_PIPELINE=//p' .spoolway/companion.env 2> /dev/null | tail -n 1)
  dev=${dev:-developing}
  [ -f ".spoolway/pipelines/$dev.yml" ] || dev="none: no .spoolway/pipelines/$dev.yml"
  say "pipeline	$dev"
  for f in .spoolway/pipelines/*.yml "$home"/local/pipelines/*.yml; do
    [ -f "$f" ] && [ -n "$(old_ids "$f")" ] || continue
    if grep -qF "	$f" .spoolway/plugin.lock 2> /dev/null; then say "taken	$f"; else say "own	$f"; fi
  done
  # The consumer's own files: the types never write these, so its task edits them.
  named_in ':!:.spoolway/pipelines' ':!:.spoolway/prompts' ':!:.spoolway/plugin.lock' \
    ':!:claude-plugin' ':!:tests' | sed 's/^/own	/'
  if [ -d "$home/overrides" ]; then
    find "$home/overrides" -type f | while IFS= read -r f; do old_ids "$f"; done | sed 's/^/override	/'
  fi
}

running() {
  local json p f s m n=0
  resolve
  json=$(timeout 60 spoolway -C "$root" queue list --json < /dev/null) || die "queue list --json failed in $root"
  while IFS= read -r p; do
    f=$root/.spoolway/pipelines/$p.yml
    [ -f "$f" ] || { say "skipped	$p	not a tracked pipeline"; continue; }
    while IFS=$'\t' read -r s m; do
      n=$((n + 1))
      say "override	timeout 60 spoolway -C $root pipeline override $p --set $s.model=$to < /dev/null"
    done < <(steps "$f")
  done < <(jq -r '[.tasks[].pipeline // empty] | unique[]' <<< "$json")
  if [ $n -gt 0 ] && [ -n "$(sed -n '/^blocked_model/p' "$root/.spoolway/config.toml" 2> /dev/null | grep -E -- "$from" | grep -vF -- "\"$to\"")" ]; then
    say "override	timeout 60 spoolway -C $root config override --set unattended.blocked_model=$to < /dev/null"
  fi
  [ $n -gt 0 ] || { say "nothing	no unfinished task runs a pipeline on another ${source:+$source }$model version"; return 0; }
  jq -r '.tasks[] | select(.state != "queued") | "open	\(.id)	\(.pipeline)	\(.stage)	\(.state)"' <<< "$json"
}

case $cmd in
  apply) apply ;;
  instance) instance ;;
  running) running ;;
  *) usage ;;
esac
