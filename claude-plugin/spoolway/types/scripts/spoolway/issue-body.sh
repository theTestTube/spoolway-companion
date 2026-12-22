#!/usr/bin/env bash
# The command line over the tracker module's byte-exact read and gated write of an issue body, for
# a lane that edits a body itself. `-R` lets it run outside a git checkout. The tracker is GitHub
# through `gh`, or the consumer's provider when `TRACKER_PROVIDER` is set (docs/tracker-slot.md), and
# then `<issue>` is the item's URL, or a number with its `<repo>`, the provider's container.
#
#   issue-body.sh read  <issue> <repo> <file>              the body byte for byte into <file>
#   issue-body.sh write <issue> <repo> <before> <after>    the body replaced with <after>, only if
#                                                          it still reads as <before>
#
# `write` edits only when the body read in the same call equals <before>, so a file an earlier
# attempt left behind never overwrites a body that has moved on, and it fails unless the body reads
# back equal to <after>. Exit 0 means that held; anything else is 1, the reason on stderr. A provider
# that has not verified its `body-fidelity` allows no `write`: it fails, naming the declaration. With
# one that declares `normalised`, "equal" is the provider's own comparison, not bytes.
set -euo pipefail

die() { echo "issue-body: $*" >&2; exit 1; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for f in tracker.sh lib.sh; do
  [ -f "$here/$f" ] || { echo "ENVIRONMENT: scripts/spoolway/$f is missing beside issue-body.sh. Add \`scripts/spoolway/$f\` to .spoolway/types.subset when the repository has one, run \`/spoolway-companion:spoolway-types\` and commit what it writes" >&2; exit 1; }
done
# shellcheck source=lib.sh
. "$here/lib.sh"
# shellcheck source=tracker.sh
. "$here/tracker.sh"
tracker_require gh jq || { echo "ENVIRONMENT: $tracker_needed must be on PATH" >&2; exit 1; }

mode=${1:-}
[ $# -gt 0 ] && shift
case "$mode" in
  read)
    [ $# -eq 3 ] || die "usage: issue-body.sh read <issue> <repo> <file>"
    tracker_read_body "$1" "$2" "$3" || die "could not read the body of issue $1${tracker_error:+: $tracker_error}"
    ;;

  write)
    [ $# -eq 4 ] || die "usage: issue-body.sh write <issue> <repo> <before> <after>"
    [ -f "$3" ] || die "no such file: $3"
    [ -f "$4" ] || die "no such file: $4"
    status=0
    tracker_write_body "$1" "$2" "$3" "$4" || status=$?
    case $status in
      0) ;;
      1) die "could not read the body of issue $1; the write did not run${tracker_error:+: $tracker_error}" ;;
      2) die "the body does not read as <before>; the write did not run" ;;
      3) die "the edit of the body was refused${tracker_error:+: $tracker_error}" ;;
      *) die "the body does not read back as <after>${tracker_error:+: $tracker_error}" ;;
    esac
    ;;

  *) die "usage: issue-body.sh read|write" ;;
esac
