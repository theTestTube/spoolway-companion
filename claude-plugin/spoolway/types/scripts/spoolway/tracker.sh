# The tracker module: the one place through which the step scripts read and change issues and pull
# requests. It returns what the tracker says and never decides what to do about it. Sourced,
# never run.
#
# The issue operations go to GitHub through `gh`, or, when `TRACKER_PROVIDER` is set (the
# environment first, then `.spoolway/companion.env`), to the consumer's provider command, called as
# the shell seam of docs/tracker-slot.md says: `<provider> <operation-id> <args...>`, from the root
# of the checkout, with no stdin. A caller never branches on which: it calls the function and reads
# its answer. The pull request functions (`tracker_pr_state`, `tracker_merge_outcome`) are GitHub's
# in every case.
#
# The module has two halves. The seam and the small operations a step may need with nothing else
# (the provider call, `tracker_parse_ref`, `tracker_resolve_container`, `tracker_read_state`,
# `tracker_item_exists`, `tracker_require`, `tracker_project_name`) are in lib.sh, since lib.sh's own
# `issue_url`, `issue_repo` and `run_report_repo` use them. This file is the rest. It needs
# `companion_env`, so sourced alone it sources the lib.sh beside it; lib.sh never sources it.
#
# What a function reports besides its status, it leaves in a global the function names, so a caller
# calls it plain, never inside `$( )`: `tracker_error` is what the last failure said (a provider's
# stderr, the 69 or ENVIRONMENT line the module wrote, or what `gh` said), `tracker_url` an address,
# `tracker_doc` an item's JSON.
#
# A consumer whose `.spoolway/types.subset` predates this file does not gain it on a bump, so a
# script that sources it checks that it is there first and stops, in its own way of failing,
# naming this file and how to get it.

if ! declare -F companion_env > /dev/null; then
  tracker_lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh
  if [ ! -f "$tracker_lib" ]; then
    echo "ENVIRONMENT: scripts/spoolway/lib.sh is missing beside tracker.sh. Add \`scripts/spoolway/lib.sh\` to .spoolway/types.subset, run \`/spoolway-companion:spoolway-types\` and commit what it writes" >&2
    return 1
  fi
  # shellcheck source=lib.sh
  . "$tracker_lib"
fi

tracker_url= tracker_created= tracker_doc= tracker_children=

# --- Issue operations ---------------------------------------------------------------------------

# tracker_code_host_ref <ticket>: prints `<owner>/<repo>#<number>` when the item is an issue of the
# code host the pull requests live on, the way a pull request's closing references and the closing
# workflow name it; fails, printing nothing, when the issues are another tracker's. For GitHub the
# URL's own parts.
tracker_code_host_ref() {
  [ -z "$(companion_env TRACKER_PROVIDER)" ] || return 1
  tracker_parse_ref "$1" || return 1
  printf '%s#%s\n' "$tracker_ref_container" "$tracker_ref_number"
}

# tracker_read_thread <ref> <fields>: the item as one JSON document, into `tracker_doc`: `gh issue
# view --json <fields>` (a comma-separated list of `gh`'s fields), or a provider's `read-thread`,
# which answers the same keys. Fails, with `tracker_error`, when it cannot be read.
tracker_read_thread() {
  local err state
  tracker_doc= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call read-thread "$1" || return 1
    if ! jq -e 'type == "object"' > /dev/null 2>&1 <<< "$tracker_out"; then
      tracker_error="TRACKER_PROVIDER answered \`read-thread\` with no JSON object"
      return 1
    fi
    state=$(jq -r '.state // "OPEN"' <<< "$tracker_out")
    case $state in OPEN | CLOSED) ;; *) tracker_error="TRACKER_PROVIDER answered \`read-thread\` with the state \`$state\`, neither OPEN nor CLOSED"; return 1 ;; esac
    tracker_doc=$tracker_out
    return 0
  fi
  err=$(mktemp)
  if ! tracker_doc=$(gh issue view "$1" --json "$2" < /dev/null 2> "$err"); then
    tracker_doc=
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
}

# tracker_count_children <ref>: how many items are children of an item, as the tracker said it, into
# `tracker_children`: not checked to be a number, which is the caller's to refuse. For GitHub the
# length of the first page of its sub-issues, so a caller tests only for zero. Fails, with
# `tracker_error`, when it cannot be read; a provider with no relation of the kind answers 69.
tracker_count_children() {
  local err out
  tracker_children= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call count-children "$1" || return 1
    tracker_children=$tracker_out
    return 0
  fi
  if ! tracker_parse_ref "$1"; then
    tracker_error="\`$1\` is not the URL of an issue"
    return 1
  fi
  err=$(mktemp)
  if ! out=$(gh api "repos/$tracker_ref_container/issues/$tracker_ref_number/sub_issues?per_page=1" --jq 'length' 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_children=$out
}

# tracker_comment <ref> <body-file>: posts the file as a comment on the item. Sets `tracker_url`
# to the comment's address, empty when the tracker gave none. Fails, with `tracker_error`, when it
# was refused; a caller that gets no answer does not take the comment for not posted.
tracker_comment() {
  local out err
  tracker_url= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call comment "$1" "$(_tracker_abs "$2")" || return 1
    tracker_url=$(jq -r '.url // empty' <<< "$tracker_out" 2> /dev/null || true)
    return 0
  fi
  err=$(mktemp)
  if ! out=$(gh issue comment "$1" --body-file "$2" < /dev/null 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_url=$(printf '%s\n' "$out" | grep -Eo 'https://github\.com/[^[:space:]]+' | tail -1 || true)
}

# tracker_comment_once <ref> <doc> <text> <marker> <record>: posts <text> on the item unless it is
# already there, where <doc> is the item as `tracker_read_thread` answered it with its comments.
# Returns 0 when it posted; 1 when it was there already, nothing posted; 2, with `tracker_error`,
# when it was refused. For GitHub the comment is <text> and is there when a comment of the item
# equals it. A provider does not promise a comment reads back equal, so the comment carries
# <marker> on a line after <text> and is there when a comment holds the marker; when the provider
# has not verified that markers survive (`marker-survival`), a comment that is not found is not
# proof of none, and the file <record>, which this call writes after a post, is the step's own
# record of what it posted.
tracker_comment_once() {
  local ref=$1 doc=$2 text=$3 marker=$4 record=${5:-} file err
  tracker_error=
  if [ -z "$(companion_env TRACKER_PROVIDER)" ]; then
    if jq -e --arg c "$text" 'any(.comments[]?; .body == $c)' > /dev/null 2>&1 <<< "$doc"; then return 1; fi
    err=$(mktemp)
    if ! gh issue comment "$ref" --body "$text" < /dev/null > /dev/null 2> "$err"; then
      tracker_error=$(cat "$err")
      rm -f "$err"
      return 2
    fi
    rm -f "$err"
    return 0
  fi
  if jq -e --arg m "$marker" 'any(.comments[]?; (.body // "") | contains($m))' > /dev/null 2>&1 <<< "$doc"; then return 1; fi
  _tracker_declare marker-survival
  if [ "$tracker_declared" != verified ]; then
    _tracker_note marker-survival "marker-survival of TRACKER_PROVIDER is $tracker_declared: a comment without its marker is no proof that none was posted, so this step relies on its own record of what it posted"
    if [ -n "$record" ] && [ -e "$record" ]; then return 1; fi
  fi
  file=$(mktemp)
  printf '%s\n%s\n' "$text" "$marker" > "$file"
  if ! tracker_comment "$ref" "$file"; then
    rm -f "$file"
    return 2
  fi
  rm -f "$file"
  if [ -n "$record" ]; then
    mkdir -p "$(dirname "$record")" && printf '%s\n' "${tracker_url:-$ref}" > "$record" || true
  fi
  return 0
}

# tracker_find_marker <container> <ref> <marker>: the address of the first comment of the item that
# holds the marker, into `tracker_url`, empty when none does. <container> is the one the item is
# in, for GitHub's comment route. Fails, with `tracker_error`, when the comments cannot be read:
# the answer is whole or it is a failure. A provider that has not verified `marker-survival` is
# named on stderr: an empty answer is then not proof that nothing was posted.
tracker_find_marker() {
  local out err number=${2##*/}
  tracker_url= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call list-comments "$2" || return 1
    if ! jq -e 'type == "array"' > /dev/null 2>&1 <<< "$tracker_out"; then
      tracker_error="TRACKER_PROVIDER answered \`list-comments\` with no list"
      return 1
    fi
    tracker_url=$(jq -r --arg m "$3" '[.[] | select((.body // "") | contains($m)) | .url][0] // empty' <<< "$tracker_out")
    _tracker_declare marker-survival
    [ "$tracker_declared" = verified ] \
      || _tracker_note marker-survival "marker-survival of TRACKER_PROVIDER is $tracker_declared: no comment holding the marker is no proof that none was posted, so this step relies on its own record of what it posted"
    return 0
  fi
  err=$(mktemp)
  if ! out=$(gh api "repos/$1/issues/$number/comments" --paginate \
    --jq ".[] | select(.body | contains(\"$3\")) | .html_url" 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_url=$(printf '%s\n' "$out" | grep -E '^https://github\.com/' | head -1 || true)
}

# tracker_find_open_by_title <container> <prefix>: the address of the newest open item of the
# container whose title starts with the prefix, in any letter case, into `tracker_url`, empty when
# there is none. Fails, with `tracker_error`, when the container cannot be searched.
tracker_find_open_by_title() {
  local prefix=${2,,} out err
  tracker_url= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call search-items "$1" "$prefix" --in title --state open --limit 30 || return 1
    if ! jq -e 'type == "array"' > /dev/null 2>&1 <<< "$tracker_out"; then
      tracker_error="TRACKER_PROVIDER answered \`search-items\` with no list"
      return 1
    fi
    tracker_url=$(jq -r --arg p "$prefix" '[.[] | select((.title // "") | ascii_downcase | startswith($p))][0].url // empty' <<< "$tracker_out")
    return 0
  fi
  err=$(mktemp)
  if ! out=$(gh issue list --repo "$1" --state open --search "$prefix in:title sort:created-desc" --json url,title \
    --jq "[.[] | select(.title | ascii_downcase | startswith(\"$prefix\"))][0].url // empty" 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_url=$out
}

# tracker_find_by_body <container> <label> <text>: the address of an item of the container, in any
# state, that carries the label and holds the text in its body, into `tracker_url`, empty when none
# does. A provider that matches by word may answer more than that; each of its answers is checked
# against the text. Fails, with `tracker_error`, when the container cannot be searched.
tracker_find_by_body() {
  local out err
  tracker_url= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call search-items "$1" "$3" --in body --state all --label "$2" --limit 30 --with-body || return 1
    if ! jq -e 'type == "array"' > /dev/null 2>&1 <<< "$tracker_out"; then
      tracker_error="TRACKER_PROVIDER answered \`search-items\` with no list"
      return 1
    fi
    tracker_url=$(jq -r --arg t "$3" '[.[] | select((.body // "") | ascii_downcase | contains($t | ascii_downcase)) | .url][0] // empty' <<< "$tracker_out")
    return 0
  fi
  err=$(mktemp)
  if ! out=$(gh issue list --repo "$1" --label "$2" --state all --search "\"$3\" in:body" --json url --jq '.[0].url // empty' 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_url=$out
}

# tracker_create_item <container> <title> <body-file> <marker> [<label>...]: opens an item with the
# labels, into `tracker_url` (its address) and `tracker_created` (`true`, or `false` when the
# marker found an earlier item and nothing was written). <marker> is a string the body holds, or
# empty. A provider whose `create-idempotence` is not `keyed` does not promise it, which is
# named on stderr: the caller keeps the search it makes before it creates. Fails, with
# `tracker_error`, when it was refused; a caller that gets no answer does not take the item for not
# created.
tracker_create_item() {
  local container=$1 title=$2 file=$3 marker=$4 out err label
  local -a args=()
  shift 4
  tracker_url= tracker_created= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    [ -z "$marker" ] || args+=(--marker "$marker")
    for label in "$@"; do args+=(--label "$label"); done
    _tracker_declare create-idempotence
    [ "$tracker_declared" = keyed ] \
      || _tracker_note create-idempotence "create-idempotence of TRACKER_PROVIDER is $tracker_declared: a create run again after an unread outcome may open a second item, so the search made before it stays"
    _tracker_call create-item "$container" "$title" "$(_tracker_abs "$file")" ${args[@]+"${args[@]}"} || return 1
    tracker_url=$(jq -r '.url // empty' <<< "$tracker_out" 2> /dev/null || true)
    if [ -z "$tracker_url" ]; then
      tracker_error="TRACKER_PROVIDER answered \`create-item\` with no url"
      return 1
    fi
    tracker_created=$(jq -r '.created // true' <<< "$tracker_out" 2> /dev/null || echo true)
    return 0
  fi
  for label in "$@"; do args+=(--label "$label"); done
  err=$(mktemp)
  if ! out=$(gh issue create --repo "$container" --title "$title" ${args[@]+"${args[@]}"} --body-file "$file" 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_url=$out
  tracker_created=true
}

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

# tracker_read_body <issue> <repo> <file>: the issue's body byte for byte as the tracker stores it,
# into <file>. With an empty <repo>, the repository is `gh`'s to find; a provider names a bare
# number by its <repo>. `gh issue view --jq .body` would add a newline, so the JSON is decoded with
# `jq -j`, which prints the string and nothing else. Fails, leaving <file> as it was, when the issue
# cannot be read. With a provider, `read-body` writes the file, and `tracker_error` says why it
# could not.
tracker_read_body() {
  local out tmp
  tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_ref "$1" "$2" || return 1
    tmp=$(mktemp) || return 1
    if ! _tracker_call read-body "$_tracker_ref_text" "$tmp"; then rm -f "$tmp"; return 1; fi
    cat "$tmp" > "$3" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
  fi
  # Held before it is decoded: without pipefail, a `gh` that failed would pass for an empty body.
  out=$(gh issue view "$1" ${2:+-R "$2"} --json body < /dev/null) || return 1
  printf '%s' "$out" | jq -j .body > "$3"
}

# _tracker_matches <ref> <file>: whether the stored body equals the file, by the provider's
# `body-matches`. Returns 0 when it does, 2 when it does not, 1, with `tracker_error`, when the
# provider could not tell.
_tracker_matches() {
  _tracker_call body-matches "$1" "$(_tracker_abs "$2")" || return 1
  case $(jq -r 'if (.matches | type) == "boolean" then .matches else "" end' <<< "$tracker_out" 2> /dev/null) in
    true) return 0 ;;
    false) return 2 ;;
  esac
  tracker_error="TRACKER_PROVIDER answered \`body-matches\` with no boolean \`matches\`"
  return 1
}

# _tracker_write_gated <issue> <repo> <before> <after> [<read back>]: tracker_write_body through a
# provider. With `body-fidelity` `exact` the gate is the one `gh` gets: two reads compared byte
# for byte. With `normalised` bytes are never compared: `body-matches` is the gate, and the read
# back after the write. With `unverified`, or a declaration that is missing, nothing is read or
# written: no gated edit runs on a body nobody can verify.
_tracker_write_gated() {
  local ref now back rc=0 matched
  _tracker_ref "$1" "$2" || return 1
  ref=$_tracker_ref_text
  _tracker_declare body-fidelity
  case $tracker_declared in
    exact)
      now=$(mktemp)
      back=${5:-$now}
      if ! tracker_read_body "$ref" "" "$now"; then
        rc=1
      elif ! cmp -s "$now" "$3"; then
        rc=2
      elif ! _tracker_call write-body "$ref" "$(_tracker_abs "$4")"; then
        rc=3
      elif ! tracker_read_body "$ref" "" "$back" || ! cmp -s "$back" "$4"; then
        rc=4
      fi
      rm -f "$now" ;;
    normalised)
      _tracker_note body-fidelity "body-fidelity is normalised: the body is compared by TRACKER_PROVIDER's body-matches, never byte for byte"
      matched=0
      _tracker_matches "$ref" "$3" || matched=$?
      if [ "$matched" = 1 ]; then
        rc=1
      elif [ "$matched" = 2 ]; then
        rc=2
      elif ! _tracker_call write-body "$ref" "$(_tracker_abs "$4")"; then
        rc=3
      else
        matched=0
        _tracker_matches "$ref" "$4" || matched=$?
        [ "$matched" = 0 ] || rc=4
        # For a caller that shows the difference: it decides nothing.
        [ -z "${5:-}" ] || tracker_read_body "$ref" "" "$5" || true
      fi ;;
    *)
      tracker_error="TRACKER_PROVIDER does not support the operation \`write-body\` here: body-fidelity is unverified, and no gated edit runs on a body nobody can verify"
      rc=3 ;;
  esac
  return "$rc"
}

# tracker_write_body <issue> <repo> <before> <after> [<read back>]: replaces the body with the file
# <after> only when the body read in this call still equals the file <before>, then reads it back,
# into <read back> when named. Returns 0 when it reads back equal to <after>; 1 when it could not
# be read and 2 when it differs from <before>, nothing written in either case; 3 when the edit was
# refused; 4 when it could not be read back or differs from <after>. "Equal" is byte for byte
# for `gh` and for a provider that declares `body-fidelity` `exact`; for one that declares
# `normalised` it is that provider's `body-matches`, and the read back is then not the file written;
# for one that declares `unverified` the edit is refused, nothing read or written. `tracker_error`
# says what a provider said.
tracker_write_body() {
  local now back rc=0
  tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_write_gated "$@" || rc=$?
    return "$rc"
  fi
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
# (the state read back, empty when it could not be read). With a provider it is the sequence of the
# contract: `close-item`, `edit-labels --remove` one label at a time, `read-state`. A reason that
# is neither `completed` nor `not planned`, or one a provider that has not verified its state
# mapping cannot be trusted to record other than `completed`, is a refused close.
tracker_close_issue() {
  local url=$1 reason=$2 comment=$3 has=$4 label err file= word
  tracker_close_error= tracker_state_after=
  tracker_kept_labels=() tracker_kept_errors=()
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    word=${reason// /-}
    case $word in
      completed | not-planned) ;;
      *) tracker_close_error="the reason \`$reason\` is neither completed nor not planned; nothing was closed"; return 1 ;;
    esac
    _tracker_declare state-mapping
    if [ "$tracker_declared" != verified ]; then
      _tracker_note state-mapping "state-mapping is unverified: a close under the reason \`$word\` is as TRACKER_PROVIDER records it, and only \`completed\` is taken on that footing"
      if [ "$word" != completed ]; then
        tracker_close_error="the reason \`$reason\` cannot be recorded faithfully: state-mapping of TRACKER_PROVIDER is unverified; nothing was closed"
        return 1
      fi
    fi
    if [ -n "$comment" ]; then
      file=$(mktemp)
      printf '%s' "$comment" > "$file"
      _tracker_call close-item "$url" "$word" "$file" || { tracker_close_error=$tracker_error; rm -f "$file"; return 1; }
      rm -f "$file"
    else
      _tracker_call close-item "$url" "$word" || { tracker_close_error=$tracker_error; return 1; }
    fi
    for label in "${TRACKER_QUEUE_LABELS[@]}"; do
      grep -qxF -- "$label" <<< "$has" || continue
      if ! _tracker_call edit-labels "$url" --remove "$label"; then
        tracker_kept_labels+=("$label")
        tracker_kept_errors+=("$tracker_error")
      fi
    done
    if tracker_read_state "$url"; then tracker_state_after=$tracker_item_state; fi
    [ "${#tracker_kept_labels[@]}" -eq 0 ] && [ "$tracker_state_after" = CLOSED ] || return 2
    return 0
  fi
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
# documents (a provider's `read-thread` answers the same keys) on stdin and prints every issue URL
# an `Origin` list cites, one per line. An `Origin` list is the bullet lines right after a line that
# starts with `Origin` and ends in a colon, in the body or in a comment; it ends at the first line
# that is not a bullet. Only a bullet holding one bare issue URL counts, so a `#issuecomment-` URL
# (a digest finding) is ignored: a GitHub URL of an issue when the tracker is GitHub; with a
# provider, a bare URL that its `parse-ref` answers as the URL of an item. With a condition, only
# the text whose author association meets it is read: `<association>` is the issue author's.
tracker_origin_urls() {
  local url
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    jq -r --arg a "${2:-}" "
      (select(\$a | ${1:-true}) | .body // \"\"), \"\",
      (.comments[]? | select(.authorAssociation | ${1:-true}) | .body // \"\", \"\")" | tr -d '\r' | awk '
      /^Origin.*:[ \t]*$/ { on = 1; next }
      on && /^- https?:\/\/[^ \t]+[ \t]*$/ { sub(/[ \t]+$/, ""); print substr($0, 3); next }
      on && /^- / { next }
      { on = 0 }' | while IFS= read -r url; do
      if tracker_parse_ref "$url" && [ "$tracker_ref_url" = "$url" ]; then printf '%s\n' "$url"; fi
    done
    return 0
  fi
  jq -r --arg a "${2:-}" "
    (select(\$a | ${1:-true}) | .body // \"\"), \"\",
    (.comments[]? | select(.authorAssociation | ${1:-true}) | .body // \"\", \"\")" | tr -d '\r' | awk '
    /^Origin.*:[ \t]*$/ { on = 1; next }
    on && /^- https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/issues\/[0-9]+[ \t]*$/ { sub(/[ \t]+$/, ""); print substr($0, 3); next }
    on && /^- / { next }
    { on = 0 }'
}

# _tracker_citers_provider <url> <owner> <team>: tracker_citers through a provider. Candidates are
# the answer of `list-citations`, which may hold more than it must: each is read with
# `read-thread` and its lists checked, as for GitHub's timeline. A provider that has not verified
# its `citation-discovery` is no evidence of an absent citer, so nothing is printed and the status
# is 2, naming the declaration: a caller that closes on an empty answer closes what is still cited.
_tracker_citers_provider() {
  local url=$1 owner=${2:-} team=${3:-} cited cands c doc assoc found=0 cands_owner
  _tracker_declare citation-discovery
  if [ "$tracker_declared" != verified ]; then
    tracker_error="citation-discovery of TRACKER_PROVIDER is $tracker_declared: no citer is taken for absent on what \`list-citations\` answers, so nothing was read"
    echo "tracker: $tracker_error" >&2
    return 2
  fi
  if ! _tracker_call list-citations "$url" || ! jq -e 'type == "array"' > /dev/null 2>&1 <<< "$tracker_out"; then
    [ -n "$tracker_error" ] || tracker_error="TRACKER_PROVIDER answered \`list-citations\` with no list"
    echo "tracker: $tracker_error" >&2
    return 2
  fi
  cands=$(jq -r '.[] | .url // empty' <<< "$tracker_out")
  tracker_parse_ref "$url" > /dev/null || true
  cited=$tracker_ref_container
  if [ -n "$team" ]; then
    _tracker_declare author-association
    [ "$tracker_declared" = verified ] \
      || _tracker_note author-association "author-association of TRACKER_PROVIDER is $tracker_declared: a text whose author it cannot place is not read as the team's"
  fi
  while IFS= read -r c; do
    [ -n "$c" ] && [ "$c" != "$url" ] || continue
    tracker_parse_ref "$c" || continue
    cands_owner=$tracker_ref_owner
    if [ -n "$owner" ]; then
      [ "${tracker_ref_container,,}" != "${cited,,}" ] || continue
      [ "${cands_owner,,}" = "${owner,,}" ] || continue
    fi
    if ! tracker_read_thread "$c" state,stateReason,labels,body,comments; then
      printf 'UNREADABLE\t%s\t\t\n' "$c"
      found=1
      continue
    fi
    doc=$tracker_doc
    assoc=
    [ -z "$owner" ] || assoc=$(jq -r '.authorAssociation // ""' <<< "$doc")
    printf '%s' "$doc" | tracker_origin_urls "$team" "$assoc" | grep -xF -- "$url" > /dev/null || continue
    printf '%s' "$doc" | jq -r --arg u "$c" '[.state // "", $u, .stateReason // "", ([.labels[]?.name] | join(", "))] | join("\t")'
  done < <(printf '%s\n' "$cands" | sort -u)
  return "$found"
}

# tracker_citers <url> [<owner> <jq condition>]: the issues that cite the URL in an `Origin` list,
# one line each: state, URL, state reason and labels, tab separated. The sources of the URL's
# `cross-referenced` timeline events, pull requests left out, are only candidates: each is read,
# in whatever repository it lives, and its lists checked. With an owner, a candidate must also be in
# a repository of that owner other than the cited one, and only the text whose author association
# meets the condition is read. A candidate that cannot be read has a line of its own, its state
# `UNREADABLE`, since nothing says it does not cite. Returns 0 when every candidate was read; 1 when
# one was not; 2, printing nothing, when the timeline was not. What `gh` said goes to stderr. With a
# provider the candidates are those of its `list-citations`, and a provider whose
# `citation-discovery` is not `verified` answers 2, naming the declaration on stderr.
tracker_citers() {
  local url=$1 owner=${2:-} team=${3:-} cited cands c doc assoc found=0
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_citers_provider "$@"
    return
  fi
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
