#!/usr/bin/env bash
# Findings: what a run noticed about the product and its documents that does not
# belong to its own issue goes out as one comment on the project's weekly digest issue, where a
# Feeding-back batch reads it. Run by the `report` lane of the Materializing pipeline. The
# digest's repository is FINDINGS_REPO, from the environment or `.spoolway/companion.env`, else
# the run's own repository.
#
#   findings.sh write    reads `findings.md` in the task's scratch space, keeps what is admitted,
#                        and writes it as one comment per run on the digest issue.
#
# The lane writes each finding as a block:
#
#   ## <the finding, one line>
#   - class: bug | enhancement
#   - evidence: <a file and line, a command with its output, or an internal issue link>
#   - where: <the task, issue or pull request it was seen in>
#   - type: Architecting | Materializing | Developing
#   - priority: <a suggested priority, such as P1-high, or none>
#   - pipeline: <the task's pipeline:>@<the version: of .spoolway/pipelines/<name>.yml, else
#     <the project home>/local/pipelines/<name>.yml>
#
# A finding without evidence is dropped, as at the backing gate, and so is one with a field
# missing or out of its values, including a `pipeline` that is not the task's variant. The
# variant is the task's `pipeline:` and the top-level `version:` of `<name>.yml` in the checkout
# the script sits in, else in the project home's `local/pipelines/`. No version resolves: exit 2
# with a line starting `REFUSED:`, writing nothing, so the lane keeps the findings in its
# handoff. At most five are written, in the order given: the lane puts the most severe first. A
# run with none writes no comment.
#
# The digest issue is the open issue of that repository whose title starts with
# "weekly digest". Feeding-back opens it, or a person does. This script opens no
# issue: with no digest open it says so and exits 3, and the lane leaves the findings in its
# handoff.
#
# A `pipeline` value may be wrapped in backticks or quotes, and a trailing `# comment` is ignored
# there and after `version:`: only quotes, backticks, blanks and that comment are stripped, so
# another pipeline or version is still dropped.
#
# Exit codes: 0 written, already written for this run, or nothing to write; 2 the tracker
# refused; 3 no digest issue is open; 4 at least one finding was dropped (its reason is on
# stderr as a line starting `findings: dropped`, and a line starting `DROPPED:` ends the run):
# the admitted ones are written first, and a second call for the run writes nothing again, so the
# lane copies each dropped finding, with its reason, to its handoff.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"
[ -f "$here/tracker.sh" ] || { echo "ENVIRONMENT: scripts/spoolway/tracker.sh is missing beside findings.sh. Add \`scripts/spoolway/tracker.sh\` to .spoolway/types.subset when the repository has one, run \`/spoolway-companion:spoolway-types\` and commit what it writes" >&2; exit 1; }
# shellcheck source=tracker.sh
. "$here/tracker.sh"

DIGEST_REPO=
MAX_FINDINGS=5

[ "${1:-}" = write ] || { echo "usage: findings.sh write" >&2; exit 64; }

task_file=${SPOOLWAY_TASK_FILE:-}
if [ -z "$task_file" ] || [ ! -f "$task_file" ]; then
  echo "findings: SPOOLWAY_TASK_FILE names no task file" >&2
  exit 64
fi
task=${SPOOLWAY_TASK:-$(frontmatter_value "$task_file" id)}
scratch=$(task_scratch "$task_file")
run=$(frontmatter_value "$task_file" run)
run=${run:-$task}
source_file=$scratch/findings.md
written=$scratch/findings.$run.url
marker="<!-- spoolway-findings: $run -->"

if [ -s "$written" ]; then
  echo "findings: already written for run $run: $(cat "$written")"
  exit 0
fi
if [ ! -s "$source_file" ]; then
  echo "findings: no findings.md; nothing to write"
  exit 0
fi

# The variant every admitted finding must name: the task's `pipeline:` and the top-level
# `version:` of its pipeline file, read from the checkout this script sits in (`<checkout>/
# .spoolway/pipelines/<name>.yml`), else from the project home two levels above the task file
# (`<home>/local/pipelines/<name>.yml`). No version resolves: refuse, writing nothing, so the
# lane's existing fallback keeps the findings in its handoff.
pipeline=$(frontmatter_value "$task_file" pipeline)
root=$(cd "$here/../.." && pwd)
home=$(cd "$(dirname "$task_file")/.." && pwd)
version=
for dir in "$root/.spoolway/pipelines" "$home/local/pipelines"; do
  file=$dir/$pipeline.yml
  [ -f "$file" ] || continue
  version=$(awk '/^version:[ \t]*/ { v = $0; sub(/^version:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v); gsub(/[\047"`]/, "", v); sub(/[ \t\r]+$/, "", v); print v; exit }' "$file")
  [ -n "$version" ] && break
done
if [ -z "$pipeline" ] || [ -z "$version" ]; then
  name=${pipeline:-<none>}
  echo "REFUSED: no pipeline version resolves for finding variant \`$name\`: looked in $root/.spoolway/pipelines/$name.yml and $home/local/pipelines/$name.yml" >&2
  exit 2
fi
expected="$pipeline@$version"

mkdir -p "$scratch"
body=$scratch/findings.body.md
# One pass: a block is admitted when its six fields are there and within their values. Admitted
# blocks past the fifth are counted, never written.
summary=$(awk -v max="$MAX_FINDINGS" -v out="$body.blocks" -v expected="$expected" '
  function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
  function flush(   why) {
    if (title == "") return
    why = ""
    if (class != "bug" && class != "enhancement") why = "class is neither bug nor enhancement"
    else if (evidence == "") why = "no evidence"
    else if (where == "") why = "no place it was seen"
    else if (type != "Architecting" && type != "Materializing" && type != "Developing") why = "type is none of Architecting, Materializing, Developing"
    else if (priority == "") why = "no suggested priority"
    else if (pipeline != expected) why = "pipeline is not the expected " expected
    if (why != "") { dropped++; printf "findings: dropped (%s): %s\n", why, title > "/dev/stderr" }
    else if (kept >= max) { over++; printf "findings: not written, past the limit of %d: %s\n", max, title > "/dev/stderr" }
    else {
      kept++
      printf "### %s\n\n- Class: `%s`\n- Evidence: %s\n- Seen in: %s\n- Suggested type: %s\n- Suggested priority: %s\n- Variant: `%s`\n\n", title, class, evidence, where, type, priority, expected > out
    }
    title = ""
  }
  BEGIN { printf "" > out }
  /^## / { flush(); title = trim(substr($0, 4)); class = evidence = where = type = priority = pipeline = ""; next }
  title != "" && /^[ \t]*-[ \t]*[a-z]+:/ {
    line = $0; sub(/^[ \t]*-[ \t]*/, "", line)
    key = line; sub(/:.*$/, "", key)
    value = trim(substr(line, length(key) + 2))
    if (key == "class") class = tolower(value)
    else if (key == "evidence") evidence = value
    else if (key == "where") where = value
    else if (key == "type") type = value
    else if (key == "priority") priority = value
    else if (key == "pipeline") { sub(/[ \t]+#.*$/, "", value); gsub(/[\047"`]/, "", value); pipeline = trim(value) }
  }
  END { flush(); printf "%d %d %d\n", kept, dropped, over }
' "$source_file")
read -r kept dropped _ <<< "$summary"
# A run that dropped a finding ends with exit 4 once what was admitted is written (or at once with
# none admitted), so the lane copies each dropped finding, with its reason, to its handoff.
final=0
[ "$dropped" -gt 0 ] && final=4
if [ "$kept" -eq 0 ]; then
  rm -f "$body.blocks"
  echo "findings: none admitted; nothing to write"
  [ "$final" -eq 0 ] || echo "DROPPED: $dropped finding(s) did not pass; the reasons are on stderr above" >&2
  exit "$final"
fi

# The digest: the newest open issue whose title starts with "weekly digest", in any letter case.
# Only what the tracker printed is an answer: its warnings go to a file, never into the URL.
err=$scratch/findings.err
DIGEST_REPO=$(companion_env FINDINGS_REPO)
if [ -z "$DIGEST_REPO" ] && ! DIGEST_REPO=$(tracker_resolve_container "${SPOOLWAY_REPO:-.}" 2> "$err"); then
  echo "REFUSED: cannot tell which repository holds the weekly digest: set FINDINGS_REPO or run inside a checkout the tracker can read: $(cat "$err")" >&2
  exit 2
fi
if ! tracker_find_open_by_title "$DIGEST_REPO" "weekly digest"; then
  echo "REFUSED: could not read $DIGEST_REPO to find the weekly digest issue: $tracker_error" >&2
  exit 2
fi
digest=$tracker_url
if [ -z "$digest" ]; then
  echo "NO DIGEST: $DIGEST_REPO has no open issue whose title starts with \"weekly digest\"; nothing was written" >&2
  exit 3
fi

# Exactly one comment per run: the marker file above, then the digest's own comments.
# A tracker that has not verified that a marker survives is named on stderr: no comment with the
# marker is then no proof that none was posted, and the file above is the record.
if ! tracker_find_marker "$DIGEST_REPO" "$digest" "$marker"; then
  echo "REFUSED: could not read the comments of $digest: $tracker_error" >&2
  exit 2
fi
existing=$tracker_url
if [ -n "$existing" ]; then
  echo "$existing" > "$written"
  rm -f "$body.blocks"
  echo "findings: already written for run $run: $existing"
  [ "$final" -eq 0 ] || echo "DROPPED: $dropped finding(s) did not pass; the reasons are on stderr above" >&2
  exit "$final"
fi

{
  echo "## Findings of run \`$run\`"
  echo
  echo "- Pipeline: \`$(frontmatter_value "$task_file" pipeline)\`"
  echo "- Task: \`$task\`"
  # In a code span: a bare URL would write a cross-reference on the work issue's timeline.
  echo "- Bound to: \`$(frontmatter_value "$task_file" ticket)\`"
  echo
  cat "$body.blocks"
  echo "$marker"
} > "$body"
rm -f "$body.blocks"

if ! tracker_comment "$digest" "$body"; then
  echo "REFUSED: $digest did not take the findings: $tracker_error" >&2
  exit 2
fi
url=$tracker_url
echo "${url:-$digest}" > "$written"
echo "findings: wrote $kept finding(s) on ${url:-$digest}"
[ "$final" -eq 0 ] || echo "DROPPED: $dropped finding(s) did not pass; the reasons are on stderr above" >&2
exit "$final"
