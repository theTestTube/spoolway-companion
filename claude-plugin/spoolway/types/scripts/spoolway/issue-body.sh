#!/usr/bin/env bash
# The command line over the tracker module's byte-exact read and gated write of an issue body, for
# a lane that edits a body itself. `-R` lets it run outside a git checkout.
#
#   issue-body.sh read  <issue> <repo> <file>              the body byte for byte into <file>
#   issue-body.sh write <issue> <repo> <before> <after>    the body replaced with <after>, only if
#                                                          it still reads as <before>
#
# `write` edits only when the body read in the same call equals <before>, so a file an earlier
# attempt left behind never overwrites a body that has moved on, and it fails unless the body reads
# back equal to <after>. Exit 0 means that held; anything else is 1, the reason on stderr.
set -euo pipefail

die() { echo "issue-body: $*" >&2; exit 1; }
command -v gh > /dev/null && command -v jq > /dev/null || { echo "ENVIRONMENT: gh and jq must be on PATH" >&2; exit 1; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
[ -f "$here/tracker.sh" ] || { echo "ENVIRONMENT: scripts/spoolway/tracker.sh is missing beside issue-body.sh. Add \`scripts/spoolway/tracker.sh\` to .spoolway/types.subset when the repository has one, run \`/spoolway-companion:spoolway-types\` and commit what it writes" >&2; exit 1; }
# shellcheck source=tracker.sh
. "$here/tracker.sh"

mode=${1:-}
[ $# -gt 0 ] && shift
case "$mode" in
  read)
    [ $# -eq 3 ] || die "usage: issue-body.sh read <issue> <repo> <file>"
    tracker_read_body "$1" "$2" "$3" || die "could not read the body of issue $1"
    ;;

  write)
    [ $# -eq 4 ] || die "usage: issue-body.sh write <issue> <repo> <before> <after>"
    [ -f "$3" ] || die "no such file: $3"
    [ -f "$4" ] || die "no such file: $4"
    status=0
    tracker_write_body "$1" "$2" "$3" "$4" || status=$?
    case $status in
      0) ;;
      1) die "could not read the body of issue $1; the write did not run" ;;
      2) die "the body does not read as <before>; the write did not run" ;;
      3) die "the edit of the body was refused" ;;
      *) die "the body does not read back as <after>" ;;
    esac
    ;;

  *) die "usage: issue-body.sh read|write" ;;
esac
