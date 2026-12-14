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

# tracker_read_body <issue> <repo> <file>: the issue's body byte for byte as GitHub stores it, into
# <file>. With an empty <repo>, the repository is `gh`'s to find. `gh issue view --jq .body` would
# add a newline, so the JSON is decoded with `jq -j`, which prints the string and nothing else.
# Fails, leaving <file> as it was, when the issue cannot be read.
tracker_read_body() {
  local out
  # Held before it is decoded: without pipefail, a `gh` that failed would pass for an empty body.
  out=$(gh issue view "$1" ${2:+-R "$2"} --json body < /dev/null) || return 1
  printf '%s' "$out" | jq -j .body > "$3"
}

# tracker_write_body <issue> <repo> <before> <after> [<read back>]: replaces the body with the file
# <after> only when the body read in this call still equals the file <before>, then reads it back,
# into <read back> when named. Returns 0 when it reads back equal to <after>; 1 when it could not
# be read and 2 when it differs from <before>, nothing written in either case; 3 when the edit was
# refused; 4 when it could not be read back or differs from <after>.
tracker_write_body() {
  local now back rc=0
  now=$(mktemp)
  back=${5:-$now}
  if ! tracker_read_body "$1" "$2" "$now"; then
    rc=1
  elif ! cmp -s "$now" "$3"; then
    rc=2
  elif ! gh issue edit "$1" ${2:+-R "$2"} --body-file "$4" < /dev/null > /dev/null; then
    rc=3
  elif ! tracker_read_body "$1" "$2" "$back" || ! cmp -s "$back" "$4"; then
    rc=4
  fi
  rm -f "$now"
  return "$rc"
}

# The queue-state labels an issue loses when the scripts close it. `run-report` stays. Keep this
# list equal to the closing workflow's (claude-plugin/templates/github/workflows/spoolway-issues.yml);
# tests/spoolway-merge.test.sh fails when the two differ.
TRACKER_QUEUE_LABELS=(spoolway:in-progress spoolway:review needs-triage needs-info ready-for-agent ready-for-human)

# tracker_close_issue <url> <completed | "not planned"> <comment> <labels, one per line>: comments on
# the issue and closes it, removes the queue-state labels among the ones it carries, and reads its
# state back. Returns 0 when all of it held; 1 when the close was refused, with nothing after it
# tried; 2 when the close was taken but a label stayed or the issue does not read back `CLOSED`.
# Sets `tracker_close_error` (what `gh` said of a refused close), `tracker_kept_labels` and
# `tracker_kept_errors` (the labels that stayed and what `gh` said of each) and `tracker_state_after`
# (the state read back, empty when it could not be read).
tracker_close_issue() {
  local url=$1 reason=$2 comment=$3 has=$4 label err
  tracker_close_error= tracker_state_after=
  tracker_kept_labels=() tracker_kept_errors=()
  err=$(mktemp)
  if ! gh issue close "$url" --reason "$reason" --comment "$comment" < /dev/null > /dev/null 2> "$err"; then
    tracker_close_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  for label in "${TRACKER_QUEUE_LABELS[@]}"; do
    grep -qxF -- "$label" <<< "$has" || continue
    if ! gh issue edit "$url" --remove-label "$label" < /dev/null > /dev/null 2> "$err"; then
      tracker_kept_labels+=("$label")
      tracker_kept_errors+=("$(cat "$err")")
    fi
  done
  rm -f "$err"
  tracker_state_after=$(gh issue view "$url" --json state --jq '.state // empty' < /dev/null 2> /dev/null || true)
  [ "${#tracker_kept_labels[@]}" -eq 0 ] && [ "$tracker_state_after" = CLOSED ] || return 2
}

# tracker_origin_urls [<jq condition> <association>]: reads `gh issue view --json body,comments`
# documents on stdin and prints every issue URL an `Origin` list cites, one per line. An `Origin`
# list is the bullet lines right after a line that starts with `Origin` and ends in a colon, in the
# body or in a comment; it ends at the first line that is not a bullet. Only a bullet holding one
# bare issue URL counts, so a `#issuecomment-` URL (a digest finding) is ignored. With a condition,
# only the text whose author association meets it is read: `<association>` is the issue author's.
tracker_origin_urls() {
  jq -r --arg a "${2:-}" "
    (select(\$a | ${1:-true}) | .body // \"\"), \"\",
    (.comments[]? | select(.authorAssociation | ${1:-true}) | .body // \"\", \"\")" | tr -d '\r' | awk '
    /^Origin.*:[ \t]*$/ { on = 1; next }
    on && /^- https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/issues\/[0-9]+[ \t]*$/ { sub(/[ \t]+$/, ""); print substr($0, 3); next }
    on && /^- / { next }
    { on = 0 }'
}

# tracker_citers <url> [<owner> <jq condition>]: the issues that cite the URL in an `Origin` list,
# one line each: state, URL, state reason and labels, tab separated. The sources of the URL's
# `cross-referenced` timeline events, pull requests left out, are only candidates: each is read,
# in whatever repository it lives, and its lists checked. With an owner, a candidate must also be in
# a repository of that owner other than the cited one, and only the text whose author association
# meets the condition is read. A candidate that cannot be read has a line of its own, its state
# `UNREADABLE`, since nothing says it does not cite. Returns 0 when every candidate was read; 1 when
# one was not; 2, printing nothing, when the timeline was not. What `gh` said goes to stderr.
tracker_citers() {
  local url=$1 owner=${2:-} team=${3:-} cited cands c doc assoc found=0
  cited=${url#https://github.com/}
  cited=${cited%/issues/*}
  cands=$(gh api "repos/${url#https://github.com/}/timeline" --paginate \
    --jq '.[] | select(.event == "cross-referenced") | .source.issue | select(. != null and .pull_request == null) | .html_url // empty' < /dev/null) || return 2
  while IFS= read -r c; do
    [ "$c" != "$url" ] || continue
    [[ $c =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+$ ]] || continue
    if [ -n "$owner" ]; then
      case "${c#https://github.com/}" in
        "$cited"/issues/*) continue ;;
        "$owner"/*) ;;
        *) continue ;;
      esac
    fi
    assoc=
    if { [ -n "$owner" ] && ! assoc=$(gh api "repos/${c#https://github.com/}" --jq .author_association < /dev/null); } \
      || ! doc=$(gh issue view "$c" --json state,stateReason,labels,body,comments < /dev/null); then
      printf 'UNREADABLE\t%s\t\t\n' "$c"
      found=1
      continue
    fi
    printf '%s' "$doc" | tracker_origin_urls "$team" "$assoc" | grep -xF -- "$url" > /dev/null || continue
    printf '%s' "$doc" | jq -r --arg u "$c" '[.state // "", $u, .stateReason // "", ([.labels[]?.name] | join(", "))] | join("\t")'
  done < <(printf '%s\n' "$cands" | sort -u)
  return "$found"
}
