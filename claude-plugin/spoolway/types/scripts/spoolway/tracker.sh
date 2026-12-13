# The tracker module: the one place through which the step scripts read and change issues and pull
# requests. It returns what the tracker says and never decides what to do about it. Sourced,
# never run.
#
# A consumer whose `.spoolway/types.subset` predates this file does not gain it on a bump, so a
# script that sources it checks that it is there first and stops, in its own way of failing,
# naming this file and how to get it.

# tracker_merge_outcome <dir> <owner/repo> <number> <uuid>: one read of an asynchronous merge
# request. Sets `tracker_merge_status` to the answer's `status` (`merged`, `failed`, `pending`,
# `enqueued`, or the HTTP status of an error answer, `404` for a uuid GitHub does not hold) and
# `tracker_merge_message` to its message. Fails when there is no such answer to read: the status is
# then empty and the message is what `gh` said.
tracker_merge_outcome() {
  local out err
  tracker_merge_status= tracker_merge_message=
  err=$(mktemp)
  # An error answer comes with its JSON body on stdout and a non-zero exit, so the body is read
  # whatever the exit status is.
  out=$(cd "$1" && gh api "repos/$2/pulls/$3/merge-async/$4" 2> "$err") || true
  tracker_merge_status=$(printf '%s' "$out" | jq -r '.status // empty' 2> /dev/null || true)
  if [ -z "$tracker_merge_status" ]; then
    tracker_merge_message=$(cat "$err"; printf '%s' "$out")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_merge_message=$(printf '%s' "$out" | jq -r '.details.message // .message // empty' 2> /dev/null || true)
}

# tracker_pr_state <dir> <url>: a pull request's state. Sets `tracker_state` (`OPEN`, `CLOSED` or
# `MERGED`), `tracker_merged_at` and `tracker_merge_commit` (its sha), the last two empty while it
# is not merged. Fails, with all three empty, when the pull request cannot be read.
tracker_pr_state() {
  local out
  tracker_state= tracker_merged_at= tracker_merge_commit=
  out=$(cd "$1" && gh pr view "$2" --json state,mergedAt,mergeCommit 2> /dev/null) || return 1
  tracker_state=$(printf '%s' "$out" | jq -r '.state // empty' 2> /dev/null || true)
  [ -n "$tracker_state" ] || return 1
  tracker_merged_at=$(printf '%s' "$out" | jq -r '.mergedAt // empty' 2> /dev/null || true)
  tracker_merge_commit=$(printf '%s' "$out" | jq -r '.mergeCommit.oid // empty' 2> /dev/null || true)
}
