#!/usr/bin/env bash
# Drives claude-plugin/skills/spoolway-model-sync/model-sync.sh against a throwaway companion
# checkout, a throwaway consumer registered in a throwaway HOME, and a stub `spoolway`.
# Usage: tests/spoolway-model-sync.test.sh (needs bash, git and jq)

set -u

unset "${!SPOOLWAY_@}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/claude-plugin/skills/spoolway-model-sync/model-sync.sh"
work="$(cd -P "$(mktemp -d)" && pwd)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-$2}"; fi; }
run() { out=$(cd "$at" && bash "$script" "$@" < /dev/null 2>&1); rc=$?; }

# --- apply, in a companion checkout --------------------------------------------------------------

c="$work/companion"
p="$c/claude-plugin/spoolway/types/setup/pipelines"
mkdir -p "$p" "$c/tests/fixtures"
cp "$repo/claude-plugin/spoolway/types.sh" "$c/claude-plugin/spoolway/"
cat > "$p/both.yml" <<'YML'
# `review` runs claude-opus-5-5, claude-opus-5-5 again and claude-opus-5.
version: "1.9"
steps:
  - id: build
    model: claude-sonnet-5-5
  - id: review
    model: claude-opus-5-5
  - id: old
    model: claude-opus-5
  - id: routed
    model: openrouter/anthropic/claude-opus-5-5
YML
printf 'version: "2.0"\nsteps:\n  - id: a\n    model: claude-haiku-5-5\n' > "$p/other.yml"
echo 'model = claude-opus-5-5' > "$c/tests/one.test.sh"
echo 'model = claude-opus-5-5' > "$c/tests/fixtures/record.txt"
git -C "$c" init -q -b main && git -C "$c" add -A && git -C "$c" commit -qm base
at=$c

run apply --model opus --target 5.6 --source 5 --base main
check "--source 5 moves claude-opus-5 and not claude-opus-5-5" \
  '[ $rc = 0 ] && grep -qx "    model: claude-opus-5-6" "$p/both.yml" && grep -qx "    model: claude-opus-5-5" "$p/both.yml"' "$out"
git -C "$c" checkout -q -- .

run apply --model opus --target 5.6 --base main
check "without --source every version of the family moves" '[ "$(grep -c "^    model: claude-opus-5-6$" "$p/both.yml")" = 2 ]' "$out"
check "an id repeated in a comment moves each time" 'grep -q "runs claude-opus-5-6, claude-opus-5-6 again and claude-opus-5-6\.$" "$p/both.yml"' "$(head -1 "$p/both.yml")"
check "an id behind a provider prefix stays" 'grep -q "openrouter/anthropic/claude-opus-5-5$" "$p/both.yml"'
check "another family stays" 'grep -q "claude-sonnet-5-5" "$p/both.yml"'
check "the minor version is raised past 9" 'grep -qx "version: \"1.10\"" "$p/both.yml"' "$(grep version "$p/both.yml")"
check "a pipeline that names no such model is untouched" 'git -C "$c" diff --quiet -- "$p/other.yml"'
check "the manifest is regenerated" '[ "$(bash "$c/claude-plugin/spoolway/types.sh" manifest)" = "$(cat "$c/claude-plugin/spoolway/types.manifest")" ]'
check "a test still naming the old id is listed, a recorded fixture is not" \
  'grep -q "^left	tests/one.test.sh:1	claude-opus-5-5$" <<<"$out" && ! grep -q fixtures <<<"$out"' "$out"

run apply --model sonnet --target 5.6 --base main
check "a second family in the same change raises the version once" 'grep -q "claude-sonnet-5-6" "$p/both.yml" && grep -qx "version: \"1.10\"" "$p/both.yml"' "$out"

before=$(git -C "$c" diff | sha256sum)
run apply --model sonnet --target 5.6 --base main
check "a repeat changes nothing" '[ $rc = 0 ] && grep -q "^nothing	" <<<"$out" && [ "$before" = "$(git -C "$c" diff | sha256sum)" ]' "$out"

git -C "$c" add -A && git -C "$c" commit -qm moved
run apply --model claude-opus --target 5-5 --base main
check "a downgrade moves back and still raises the version" 'grep -q "^    model: claude-opus-5-5$" "$p/both.yml" && grep -qx "version: \"1.11\"" "$p/both.yml"' "$out"

run apply --model opus
check "a missing --target is refused" '[ $rc -ne 0 ]' "$out"
run apply --model 'o.*' --target 5.6
check "a family that is no word is refused" '[ $rc = 1 ]' "$out"

# --- instance and running, against a registered consumer ------------------------------------------

export HOME="$work/home"
k="$work/shop"; h="$HOME/.spoolway/shop-abc123"
mkdir -p "$k/.spoolway/pipelines" "$h/overrides/pipelines" "$work/bin"
cp "$c/claude-plugin/spoolway/types/setup/pipelines/both.yml" "$k/.spoolway/pipelines/flow.yml"
cp "$k/.spoolway/pipelines/flow.yml" "$k/.spoolway/pipelines/idle.yml"
printf 'revision abc\n100644 x\t.spoolway/pipelines/flow.yml\n' > "$k/.spoolway/plugin.lock"
printf 'DEVELOPING_PIPELINE=flow\n' > "$k/.spoolway/companion.env"
printf '[unattended]\nblocked_model = "claude-opus-5-5"\n' > "$k/.spoolway/config.toml"
printf 'steps:\n  review:\n    model: claude-opus-5-5\n' > "$h/overrides/pipelines/flow.yml"
printf 'id = "abc123"\nroot = "%s"\n' "$k" > "$h/project.toml"
git -C "$k" init -q -b main && git -C "$k" add -A && git -C "$k" commit -qm base
cat > "$work/bin/spoolway" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS"
case "$*" in
  *"queue list --json") echo '{"tasks":[{"id":"t1","pipeline":"flow","stage":"review","state":"running"},{"id":"t2","pipeline":"flow","stage":"queued","state":"queued"}]}' ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$work/bin/spoolway"
export PATH="$work/bin:$PATH" CALLS="$work/calls"
at=$work

run instance --model opus --target 5.6 shop
check "instance finds a project by name" '[ $rc = 0 ] && grep -qx "root	$k" <<<"$out" && grep -qx "home	$h" <<<"$out"' "$out"
check "instance names the consumer's Developing pipeline" 'grep -qx "pipeline	flow" <<<"$out"' "$out"
check "a locked pipeline is taken, any other is the consumer's own" \
  'grep -qx "taken	.spoolway/pipelines/flow.yml" <<<"$out" && grep -qx "own	.spoolway/pipelines/idle.yml" <<<"$out"' "$out"
check "the consumer's config and its override layer are listed" \
  'grep -q "^own	.spoolway/config.toml:2	claude-opus-5-5$" <<<"$out" && grep -q "^override	$h/overrides/pipelines/flow.yml:3	" <<<"$out"' "$out"
run instance --model opus --target 5.6 "$k"
check "instance finds a project by path" '[ $rc = 0 ] && grep -qx "home	$h" <<<"$out"' "$out"
run instance --model opus --target 5.6 nowhere
check "an unknown project is refused" '[ $rc = 1 ]' "$out"

run running --model opus --target 5.6 shop
check "running prints one override per step, for pipelines in use only" \
  'grep -q "pipeline override flow --set review.model=claude-opus-5-6 " <<<"$out" && ! grep -q "override idle" <<<"$out" && ! grep -q "set routed" <<<"$out"' "$out"
check "running prints the blocked model's override" 'grep -q "config override --set unattended.blocked_model=claude-opus-5-6 " <<<"$out"' "$out"
check "running lists the tasks past the queue" 'grep -qx "open	t1	flow	review	running" <<<"$out" && ! grep -q "^open	t2" <<<"$out"' "$out"
check "running only reads" '! grep -qv "queue list --json$" "$CALLS"' "$(cat "$CALLS")"

[ "$failures" = 0 ] || { echo "$failures failure(s)"; exit 1; }
