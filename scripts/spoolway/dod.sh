#!/usr/bin/env bash
# The helper of the `dod` lane: what the lane cannot do by judgment alone.
# The lane runs it; it is not a step's `run:`. It reads and edits one issue through the tracker
# module (`gh`, or the consumer's provider when `TRACKER_PROVIDER` is set), and nothing else.
#
#   dod.sh criteria <issue>             the issue's checkboxes: `N<TAB>[ ]|[x]<TAB>text`, N counting
#                                       every checkbox of the body from 1
#   dod.sh questions <plan.json>        the questions the person is asked, as a JSON array: ONE batch
#                                       question for every criterion the harness proved, then ONE
#                                       question for each criterion only the person can judge and
#                                       for each handoff note (`needs a person:`, `for a person:`)
#   dod.sh apply <issue> <results.json> <task> <run>
#                                       ticks the criteria answered `met`, reads the body back and
#                                       fails on any difference but those boxes, posts the evidence
#                                       in ONE new comment, and exits 1 unless every checkbox of
#                                       the issue is ticked afterwards
#
# plan.json:    [{"n":1,"kind":"harness"|"person","text":"…","command":"…","output":"…"},
#                {"kind":"note","text":"needs a person: …"}]
# results.json: [{"n":1,"verdict":"met"|"not-met","by":"harness"|"<person>","command":"…","output":"…","answer":"…"}]
#
# No existing comment is ever edited; the body edit is the checkboxes and nothing else. Whether it
# was, is the tracker's to say: with `gh`, or a provider that declares `body-fidelity` `exact`, the
# body read back equals the expected one byte for byte; with `normalised` the provider's
# `body-matches` says it equals the expected body, which this script builds whole, and no bytes
# are compared; with `unverified` no box is ticked, and the script fails naming the declaration.
set -euo pipefail

die() { echo "dod: $*" >&2; exit 1; }

# boxes <body-file>: `N<TAB>state<TAB>text` for each checkbox line.
boxes() {
  awk '/^[ \t]*[-*] \[[ xX]\] / {
    n++; l = $0; s = (l ~ /^[ \t]*[-*] \[ \]/) ? "[ ]" : "[x]"
    sub(/^[ \t]*[-*] \[[ xX]\] /, "", l); printf "%d\t%s\t%s\n", n, s, l }' "$1"
}

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for f in tracker.sh lib.sh; do
  [ -f "$here/$f" ] || { echo "ENVIRONMENT: scripts/spoolway/$f is missing beside dod.sh. Add \`scripts/spoolway/$f\` to .spoolway/types.subset when the repository has one, run \`/spoolway-companion:spoolway-types\` and commit what it writes" >&2; exit 1; }
done
# shellcheck source=lib.sh
. "$here/lib.sh"
# shellcheck source=tracker.sh
. "$here/tracker.sh"
tracker_require gh jq || { echo "ENVIRONMENT: $tracker_needed must be on PATH" >&2; exit 1; }

mode=${1:-}
[ $# -gt 0 ] && shift
case "$mode" in
  criteria)
    [ $# -eq 1 ] || die "usage: dod.sh criteria <issue>"
    tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
    tracker_read_body "$1" "" "$tmp" || die "could not read the body of the issue${tracker_error:+: $tracker_error}"
    boxes "$tmp"
    ;;

  questions)
    [ $# -eq 1 ] && [ -f "$1" ] || die "usage: dod.sh questions <plan.json>"
    jq '
      def proof: "\(.n). \(.text)\n   command: \(.command)\n   output:\n\(.output | split("\n") | map("     " + .) | join("\n"))";
      ([.[] | select(.kind == "harness")]) as $h
      | (if ($h | length) > 0 then [{
          kind: "batch",
          question: ("The harness proved these criteria. Accept them all?\n\n" + ($h | map(proof) | join("\n\n"))),
          options: ["Accept all", "Review them one by one"]
        }] else [] end)
        + [.[] | select(.kind == "person") | {kind: "individual", n: .n, question: "\(.n). \(.text)\nIs this criterion met?", options: ["Met", "Not met"]}]
        + [.[] | select(.kind == "note") | {kind: "note", question: .text, options: ["Done", "Not done"]}]
    ' "$1"
    ;;

  apply)
    [ $# -eq 4 ] && [ -f "$2" ] || die "usage: dod.sh apply <issue> <results.json> <task> <run>"
    issue=$1 results=$2 task=$3 run=$4
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    tracker_read_body "$issue" "" "$tmp/before" || die "the issue body could not be read; nothing was written${tracker_error:+: $tracker_error}"
    mapfile -t met < <(jq -r '.[] | select(.verdict == "met") | .n' "$results")
    # Expected body: the before body with exactly the met boxes ticked.
    awk -v list="${met[*]:-}" '
      BEGIN { n = split(list, a, " "); for (i = 1; i <= n; i++) want[a[i]] = 1 }
      /^[ \t]*[-*] \[[ xX]\] / { k++; if (want[k] && $0 ~ /^[ \t]*[-*] \[ \]/) sub(/\[ \]/, "[x]") }
      { print }
    ' "$tmp/before" > "$tmp/after"
    # awk ends every line with a newline; a body GitHub stores without one keeps it that way.
    [ -z "$(tail -c1 "$tmp/before")" ] || truncate -s -1 "$tmp/after"
    if ! cmp -s "$tmp/before" "$tmp/after"; then
      status=0
      tracker_write_body "$issue" "" "$tmp/before" "$tmp/after" "$tmp/readback" || status=$?
      case $status in
        0) ;;
        1) die "the issue body could not be read again; nothing was written${tracker_error:+: $tracker_error}" ;;
        2) die "the issue body changed while its boxes were being ticked; nothing was written" ;;
        3) die "the edit of the issue body was refused${tracker_error:+: $tracker_error}" ;;
        *)
          [ ! -f "$tmp/readback" ] || diff "$tmp/after" "$tmp/readback" >&2 || true
          die "the issue body read back differs from what was written beyond the ticked boxes; nothing else was changed by this script${tracker_error:+: $tracker_error}"
          ;;
      esac
    fi
    # The evidence: one new comment, verbatim.
    jq -r --arg title "## Definition of done — $task · $run" '
      $title + "\n\n" + (map(
        "### Criterion \(.n)\n\n" +
        (if .text then .text + "\n\n" else "" end) +
        "verified by: \(.by)\nverdict: \(.verdict)\n" +
        (if (.command // "") != "" then "\ncommand:\n\n```\n\(.command)\n```\n\noutput:\n\n```\n\(.output // "")\n```\n" else "" end) +
        (if (.answer // "") != "" then "\nanswer: \(.answer)\n" else "" end)
      ) | join("\n"))' "$results" > "$tmp/comment"
    tracker_comment "$issue" "$tmp/comment" || die "the evidence comment was refused${tracker_error:+: $tracker_error}"
    tracker_read_body "$issue" "" "$tmp/final" || die "the issue body could not be read after the evidence was posted${tracker_error:+: $tracker_error}"
    unticked=$(boxes "$tmp/final" | awk -F'\t' '$2 == "[ ]" { print "  " $1 ". " $3 }')
    if [ -n "$unticked" ]; then
      printf 'dod: criteria still unticked:\n%s\n' "$unticked" >&2
      exit 1
    fi
    echo "dod: every criterion is ticked"
    ;;

  *) die "usage: dod.sh criteria|questions|apply" ;;
esac
