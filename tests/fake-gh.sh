#!/usr/bin/env bash
# The one fake `gh` of the suites: it replays, by route, the answers captured from GitHub in
# tests/fixtures/gh/ (tests/capture-gh-fixtures.sh). A suite copies it onto its PATH as `gh`.
#
# A suite chooses the values, never the shape. What it puts under $FAKE_GH_STATE is laid over the
# captured answer, and a key or a type GitHub did not answer with is refused. A route, a flag or a
# `--json` field with no fixture is refused too, naming it. A refusal exits 97 and is also written
# to $FAKE_GH_MISSES, since the scripts under test drop stderr: a suite fails when that file is not
# empty.
#
#   FAKE_GH_STATE     the directory of what the suite says (below)
#   FAKE_GH_FIXTURES  tests/fixtures/gh, absolute
#   FAKE_GH_MISSES    where refusals are written
#   FAKE_GH_BODIES    optional: posted bodies, as `<n>.md` and `close-<issue>.txt`
#   CALLS             optional: every call is appended here
#   MERGES            optional: one `<url> <sha>` line per merge-async submit
#   TAMPER            optional: an issue body edit also appends a line
#
# Under $FAKE_GH_STATE, `<key>` is a URL with `/` and `:` turned into `_`:
#   <key>.issue, <key>.body, <key>.comments, <key>.timeline, <key>.subs, <key>.listing (the REST
#   comment list), <key>.pr, <key>.checks, <key>.closing, <key>.fail (merge `failed`, its message),
#   <key>.status (the merge poll's status), <key>.lands (it merges all the same),
#   <key>.unreadable, <key>.closefail, <key>.timeline.fail; `api-fail` (sub-issues),
#   `issue-list.run-report`, `issue-list.digests`, `issue-list.open`, `issue-list.fail`;
#   `label-list` (the repository's labels; unsaid, it holds `run-report`), `label-list.fail`;
#   `pr-<directory key>-<state>-<branch>` (the URL `gh pr list` finds from that directory).

state=${FAKE_GH_STATE:?} fixtures=${FAKE_GH_FIXTURES:?}
[ -z "${CALLS:-}" ] || printf 'gh %s (in %s)\n' "$*" "$PWD" >> "$CALLS"

route="$1 $2"
miss() {
  echo "fake gh: no fixture for route \`$route\`${1:+: $1}" >&2
  [ -z "${FAKE_GH_MISSES:-}" ] || printf '%s%s\n' "$route" "${1:+: $1}" >> "$FAKE_GH_MISSES"
  exit 97
}
key() { printf '%s' "$1" | tr '/:' '__'; }

fields= filter= method=GET repo= want=open head= label= search= body= bodyfile= comment= sha= reason=
pos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --json) fields=$2; shift 2 ;;
    --jq) filter=$2; shift 2 ;;
    --method) method=$2; shift 2 ;;
    --repo | -R) repo=$2; shift 2 ;;
    --state) want=$2; shift 2 ;;
    --head) head=$2; shift 2 ;;
    --label) label=$2; shift 2 ;;
    --search) search=$2; shift 2 ;;
    --body) body=$2; shift 2 ;;
    --body-file) bodyfile=$2; shift 2 ;;
    --comment) comment=$2; shift 2 ;;
    --reason) reason=$2; shift 2 ;;
    -f) case "$2" in sha=*) sha=${2#sha=} ;; esac; shift 2 ;;
    --limit | --title | --add-label | --remove-label) shift 2 ;;
    --paginate) shift ;;
    -*) miss "flag $1" ;;
    *) pos+=("$1"); shift ;;
  esac
done

# fixture <name>: sets `file` to the captured answer, or refuses the route.
fixture() { file=$fixtures/$1.json; [ -f "$file" ] || miss "$1.json"; }
captured() { fixture "$1"; jq -j .stdout "$file"; }

# replay <name>: answers exactly what was captured, stderr and exit status included.
replay() {
  fixture "$1"
  jq -j .stdout "$file"
  jq -j .stderr "$file" >&2
  exit "$(jq -r .exit "$file")"
}

emit() {
  if [ -n "$filter" ]; then printf '%s' "$1" | jq -rc "$filter"; else printf '%s\n' "$1" | jq -c .; fi
}

# guard <captured json> <given json>: refuses what the captured answer does not hold.
guard() {
  local wrong
  wrong=$(jq -rn --argjson t "$1" --argjson o "$2" '
    def shape($t; $o; $p):
      if $o == null or $t == null then empty
      elif ($o | type) != ($t | type) then "\($p) is \($t | type) in the fixture, not \($o | type)"
      elif ($o | type) == "object" then
        ($o | keys_unsorted[]) as $k
        | if ($t | has($k)) then shape($t[$k]; $o[$k]; "\($p).\($k)") else "\($p).\($k) is not in the fixture" end
      elif ($o | type) == "array" and ($o | length) > 0 then
        if ($t | length) == 0 then "\($p): the fixture holds no element"
        else (if ($t[0] | type) == "object" then reduce $t[] as $e ({}; . * $e) else $t[0] end) as $u
          | $o[] as $e | shape($u; $e; "\($p)[]")
        end
      else empty end;
    [shape($t; $o; "")] | first // empty') || miss "the values are not JSON: $2"
  [ -z "$wrong" ] || miss "$wrong"
}

# project <captured object> <object>: the `--json` fields of the object.
project() {
  local absent
  [ -n "$fields" ] || miss "a call without --json"
  absent=$(jq -rn --argjson t "$1" --arg f "$fields" '($f | split(",")) - ($t | keys) | join(",")')
  [ -z "$absent" ] || miss "--json $absent"
  jq -cn --argjson o "$2" --arg f "$fields" 'reduce ($f | split(",") | sort[]) as $k ({}; .[$k] = $o[$k])'
}

read_or() { if [ -f "$1" ]; then cat "$1"; else printf '%s' "$2"; fi; }

# keep_comment <text>: a posted comment is on the issue the next time it is viewed, byte for byte.
keep_comment() {
  [ -f "$k.issue" ] || return 0
  jq --arg b "$1" '.comments += [{body: $b}]' "$k.issue" > "$k.issue.tmp" && mv "$k.issue.tmp" "$k.issue"
}

# The issue a call names: a URL, or a number with `--repo`.
issue=${pos[2]:-}
case "$issue" in '' | *[!0-9]*) ;; *) issue=https://github.com/$repo/issues/$issue ;; esac
k=$state/$(key "$issue")

case "${pos[0]:-} ${pos[1]:-}" in
  "pr list")
    route="pr list"
    template=$(captured pr-list) || exit 97
    url=$(read_or "$state/pr-$(key "$PWD")-$want-$(printf '%s' "$head" | tr '/' '-')" "")
    values=$(jq -cn --arg u "$url" 'if $u == "" then [] else [{url: $u}] end')
    guard "$template" "$values"
    [ "$fields" = url ] || miss "--json $fields"
    emit "$values" ;;
  "pr view")
    route="pr view"
    template=$(jq -cn --argjson a "$(captured pr-view)" --argjson b "$(captured pr-view-closing)" '$a + $b') || exit 97
    [ -f "$k.pr" ] || [ -f "$k.closing" ] || [ "$fields" = closingIssuesReferences ] || replay pr-view-failed
    values=$(jq -cn --argjson p "$(read_or "$k.pr" '{}')" --argjson c "$(read_or "$k.closing" '[]')" \
      '$p + (if $c == [] then {} else {closingIssuesReferences: $c} end)') || miss "the values are not JSON"
    guard "$template" "$values"
    answer=$(jq -cn --argjson t "$template" --argjson v "$values" '
      {headRefOid: "", isDraft: false, mergeable: "MERGEABLE", mergeStateStatus: "CLEAN", state: "OPEN",
       closingIssuesReferences: []} as $blank
      | (if $v.state == "MERGED" then {} else {mergedAt: null, mergeCommit: null} end) as $unmerged
      | $t + $blank + $unmerged + $v')
    out=$(project "$template" "$answer") || exit 97
    emit "$out" ;;
  "pr checks")
    route="pr checks"
    [ -f "$k.checks" ] || replay pr-checks-none
    guard "$(captured pr-checks)" "$(cat "$k.checks")"
    emit "$(cat "$k.checks")" ;;
  "issue view")
    route="issue view"
    [ ! -f "$k.unreadable" ] || replay issue-view-failed
    template=$(captured issue-view) || exit 97
    values=$(read_or "$k.issue" '{}')
    [ ! -f "$k.body" ] || values=$(jq -c --rawfile b "$k.body" '.body = $b' <<< "$values")
    guard "$template" "$values"
    answer=$(jq -cn --argjson v "$values" --arg u "$issue" \
      '{state: "OPEN", stateReason: "", labels: [], body: "", comments: [], url: $u} + $v')
    out=$(project "$template" "$answer") || exit 97
    emit "$out" ;;
  "issue list")
    route="issue list"
    [ ! -f "$state/issue-list.fail" ] || replay issue-list-failed
    case "$search" in
      *"weekly digest"*) list=$state/issue-list.digests ;;
      *) if [ "$label" = run-report ]; then list=$state/issue-list.run-report; else list=$state/issue-list.open; fi ;;
    esac
    template=$(captured issue-list) || exit 97
    values=$(read_or "$list" '[]')
    guard "$template" "$values"
    [ -n "$fields" ] || miss "a call without --json"
    absent=$(jq -rn --argjson t "$template" --arg f "$fields" '($f | split(",")) - ($t | add | keys) | join(",")')
    [ -z "$absent" ] || miss "--json $absent"
    emit "$(jq -cn --argjson v "$values" --arg f "$fields" \
      '[$v[] | ({labels: [], stateReason: "", title: "", createdAt: "", url: ""} + .) as $o
        | reduce ($f | split(",") | sort[]) as $k ({}; .[$k] = $o[$k])]')" ;;
  "label list")
    route="label list"
    [ ! -f "$state/label-list.fail" ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
    values=$(read_or "$state/label-list" '[{"name": "run-report"}]')
    guard "$(captured label-list)" "$values"
    [ "$fields" = name ] || miss "--json $fields"
    emit "$values" ;;
  "issue comment")
    route="issue comment"
    fixture issue-comment
    if [ -n "$bodyfile" ]; then
      { cat "$bodyfile"; echo '<<end>>'; } >> "$k.comments"
      # The sentinel keeps the file's trailing newlines, which `$(...)` alone would drop.
      text=$(cat "$bodyfile"; echo .)
      keep_comment "${text%.}"
      [ -z "${FAKE_GH_BODIES:-}" ] || cp "$bodyfile" "$FAKE_GH_BODIES/$(ls "$FAKE_GH_BODIES" | wc -l).md"
    else
      printf '%s\n' "$body" >> "$k.comments"
      keep_comment "$body"
    fi
    printf '%s#%s\n' "$issue" "$(captured issue-comment | sed 's/.*#//')" ;;
  "issue create")
    route="issue create"
    fixture issue-create
    n=0
    if [ -n "${FAKE_GH_BODIES:-}" ]; then
      n=$(ls "$FAKE_GH_BODIES" | wc -l)
      [ -z "$bodyfile" ] || cp "$bodyfile" "$FAKE_GH_BODIES/$n.md"
    fi
    echo "https://github.com/$repo/issues/$((900 + n))" ;;
  "issue close")
    route="issue close"
    [ ! -f "$k.closefail" ] || replay issue-close-failed
    fixture issue-close
    [ -z "$comment" ] || [ -z "${FAKE_GH_BODIES:-}" ] || printf '%s' "$comment" > "$FAKE_GH_BODIES/close-${issue##*/}.txt"
    if [ -f "$k.issue" ]; then
      jq --arg r "$(printf '%s' "${reason:-completed}" | tr 'a-z ' 'A-Z_')" '.state = "CLOSED" | .stateReason = $r' \
        "$k.issue" > "$k.issue.tmp" && mv "$k.issue.tmp" "$k.issue"
    fi
    [ -z "$comment" ] || { printf '%s\n' "$comment" >> "$k.comments"; keep_comment "$comment"; }
    replay issue-close ;;
  "issue edit")
    route="issue edit"
    fixture issue-edit
    if [ -n "$bodyfile" ]; then
      cp "$bodyfile" "$k.body"
      [ -z "${TAMPER:-}" ] || echo "tampered" >> "$k.body"
    fi
    echo "$issue" ;;
  "repo view")
    route="repo view"
    template=$(captured repo-view) || exit 97
    name=$(read_or "$PWD/.repo" o/app)
    out=$(project "$template" "$(jq -cn --arg n "$name" '{nameWithOwner: $n}')") || exit 97
    emit "$out" ;;
  "api "*)
    path=${pos[1]}
    route="api $method $path"
    rest=${path#repos/}
    repo=$(printf '%s' "$rest" | cut -d/ -f1,2)
    n=$(printf '%s' "$rest" | cut -d/ -f4)
    case "$method $path" in
      "PUT repos/"*"/pulls/"*"/merge-async")
        template=$(captured api-merge-async-submit) || exit 97
        [ -z "${MERGES:-}" ] || printf '%s %s\n' "https://github.com/$repo/pull/$n" "$sha" >> "$MERGES"
        emit "$(jq -c --arg u "u-$n" --arg s "$sha" '.details.uuid = $u | .details.expected_head_sha = $s' <<< "$template")" ;;
      "GET repos/"*"/pulls/"*"/merge-async/"*)
        k=$state/$(key "https://github.com/$repo/pull/$n")
        land() { if [ -f "$k.pr" ]; then jq '.state = "MERGED"' "$k.pr" > "$k.tmp" && mv "$k.tmp" "$k.pr"; fi; }
        if [ -f "$k.fail" ]; then
          template=$(captured api-merge-async-failed) || exit 97
          emit "$(jq -c --arg m "$(cat "$k.fail")" '.details.message = $m' <<< "$template")"
        elif [ -f "$k.status" ]; then
          [ ! -f "$k.lands" ] || land
          status=$(cat "$k.status")
          case "$status" in
            404) replay api-merge-async-404 ;;
            pending | enqueued)
              # GitHub's `enqueued` needs a merge queue: it is the captured `pending` answer under
              # that status.
              template=$(captured api-merge-async-pending) || exit 97
              emit "$(jq -c --arg s "$status" --arg u "u-$n" '.status = $s | .details.uuid = $u' <<< "$template")" ;;
            failed) replay api-merge-async-failed ;;
            *) miss "merge status $status" ;;
          esac
        else
          fixture api-merge-async-merged
          land
          replay api-merge-async-merged
        fi ;;
      "GET repos/"*"/issues/"*"/timeline")
        k=$state/$(key "https://github.com/$repo/issues/$n")
        [ ! -f "$k.timeline.fail" ] || replay api-failed
        template=$(captured api-timeline) || exit 97
        values=$(read_or "$k.timeline" '[]')
        guard "$template" "$values"
        emit "$values" ;;
      "GET repos/"*"/issues/"*"/sub_issues"*)
        k=$state/$(key "https://github.com/$repo/issues/$n")
        [ ! -f "$state/api-fail" ] || replay api-failed
        template=$(captured api-sub-issues) || exit 97
        values=$(read_or "$k.subs" '[]')
        guard "$template" "$values"
        emit "$values" ;;
      "GET repos/"*"/issues/"*"/comments")
        k=$state/$(key "https://github.com/$repo/issues/$n")
        template=$(captured api-issue-comments) || exit 97
        values=$(read_or "$k.listing" '[]')
        guard "$template" "$values"
        emit "$values" ;;
      *) miss ;;
    esac ;;
  *) miss ;;
esac
