#!/usr/bin/env bash
# The fake provider of the suites: the command TRACKER_PROVIDER names, as docs/tracker-slot.md
# defines the shell seam. It answers `<operation-id> <args...>` from the items a suite puts in
# $FAKE_TRACKER_STATE, in the shape of the answers in tests/fixtures/tracker/. It is the second fake
# beside tests/fake-gh.sh, for a tracker that is not GitHub: its items live at
# https://tracker.test/<org>/<project>/_workitems/edit/<n> and its container is `<org>/<project>`.
# A suite copies it somewhere on its PATH, or names a copy as TRACKER_PROVIDER.
#
# A suite chooses the values, never the shape. A fixture is {command, exit, stdout, stderr}: the
# shape of one answer, and for a failure the exit status and stderr that are replayed. An answer
# with a key its fixture lacks, an operation with no fixture and an option the fake does not know are
# refused, naming them. A refusal exits 97 and is also written to $FAKE_TRACKER_MISSES, since the
# scripts under test drop stderr: a suite fails when that file is not empty.
#
#   FAKE_TRACKER_STATE     the directory of what the suite says (below)
#   FAKE_TRACKER_FIXTURES  tests/fixtures/tracker, absolute
#   FAKE_TRACKER_MISSES    where refusals are written
#   CALLS                  optional: every call is appended here, with the directory it ran in
#
# Under $FAKE_TRACKER_STATE:
#   items.json            the items, one object each: url, number, title, state, stateReason, labels (names),
#                         body, createdAt, updatedAt, author, authorAssociation, comments (as the
#                         contract has them), children (a number), parent (a url)
#   declarations.json     the declarations `capabilities` answers over the fixture's
#   capabilities-raw      present: `capabilities` answers this text as it is
#   storage               what the tracker does to a body it stores: `identity` (default),
#                         `strip-final-newline` or `crlf-to-lf`
#   marker-drop           present: a comment is stored without its `<!-- spoolway-... -->` lines
#   container             what `resolve-container` answers (default org/project)
#   login                 what `whoami` answers (default the fixture's)
#   fail.<operation>      present: the operation replays the fixture this file names (fail-generic,
#                         fail-environment, fail-unsupported, fail-not-found); fail.<operation>.<n>
#                         does so for the item <n> only
#   garbage-children      present: `count-children` answers a text that is no number
#   unsupported-reasons   the close reasons `close-item` answers 69 to, one per line
#   bodies/<n>.md         every body a `write-body` stored, as the caller gave it
#   comments/<n>.md       every comment body a `comment` or `close-item` stored, as given

state=${FAKE_TRACKER_STATE:?} fixtures=${FAKE_TRACKER_FIXTURES:?}
store=$state/items.json
[ -f "$store" ] || echo '[]' > "$store"
[ -z "${CALLS:-}" ] || printf 'tracker %s (in %s)\n' "$*" "$PWD" >> "$CALLS"

op=${1:-}
[ $# -eq 0 ] || shift
route=$op
miss() {
  echo "fake tracker: no fixture for \`$route\`${1:+: $1}" >&2
  [ -z "${FAKE_TRACKER_MISSES:-}" ] || printf '%s%s\n' "$route" "${1:+: $1}" >> "$FAKE_TRACKER_MISSES"
  exit 97
}

fixture() { file=$fixtures/$1.json; [ -f "$file" ] || miss "$1.json"; }
captured() { fixture "$1"; jq -j .stdout "$file"; }
replay() {
  fixture "$1"
  jq -j .stdout "$file"
  jq -j .stderr "$file" >&2
  exit "$(jq -r .exit "$file")"
}

# guard <captured json> <given json>: refuses a key the captured answer lacks.
guard() {
  local wrong
  wrong=$(jq -rn --argjson t "$1" --argjson o "$2" '
    def shape($t; $o; $p):
      if $o == null or $t == null then empty
      elif ($o | type) == "object" and ($t | type) == "object" then
        ($o | keys_unsorted[]) as $k
        | if ($t | has($k)) then shape($t[$k]; $o[$k]; "\($p).\($k)") else "\($p).\($k) is not in the fixture" end
      elif ($o | type) == "array" and ($o | length) > 0 and ($t | type) == "array" and ($t | length) > 0 then
        $o[] as $e | shape($t[0]; $e; "\($p)[]")
      else empty end;
    [shape($t; $o; "")] | first // empty') || miss "the values are not JSON: $2"
  [ -z "$wrong" ] || miss "$wrong"
}

# answer <json>: the answer, after the guard against the operation's fixture.
answer() { guard "$(captured "$op")" "$1"; printf '%s\n' "$1"; }

url_re='^https://tracker\.test/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/_workitems/edit/([0-9]+)$'
short_re='^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)$'
# ref_url <ref>: the canonical URL, or fails.
ref_url() {
  if [[ $1 =~ $url_re ]]; then printf '%s' "$1"
  elif [[ $1 =~ $short_re ]]; then printf 'https://tracker.test/%s/%s/_workitems/edit/%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
  else return 1; fi
}

# The failure a suite asked for.
failure_for() {
  local n=
  [ $# -lt 1 ] || n=${1##*[/#]}
  if [ -n "$n" ] && [ -f "$state/fail.$op.$n" ]; then replay "$(cat "$state/fail.$op.$n")"; fi
  if [ -f "$state/fail.$op" ]; then replay "$(cat "$state/fail.$op")"; fi
}

declaration() { jq -r --arg n "$1" --arg d "$2" '.[$n] // $d' "$state/declarations.json" 2> /dev/null || echo "$2"; }
[ -f "$state/declarations.json" ] || echo '{}' > "$state/declarations.json"

# item <ref>: sets `url` and `cur`, the item as stored, or replays the not-found failure.
item() {
  url=$(ref_url "$1") || replay fail-not-found
  cur=$(jq -c --arg u "$url" '[.[] | select(.url == $u)][0] // empty' "$store")
  [ -n "$cur" ] || replay fail-not-found
}
# update <jq filter> [<jq args>...]: changes the stored item <url>.
update() {
  local filter=$1
  shift
  jq --arg u "$url" "$@" "map(if .url == \$u then ($filter) else . end)" "$store" > "$store.tmp" && mv "$store.tmp" "$store"
}
# normal: the body as the tracker's own comparison reads it (line endings and the final newline).
normal='gsub("\r\n"; "\n") | rtrimstr("\n")'
# stored <file>: the body as the tracker stores a file of bytes.
store_text() {
  case "$(cat "$state/storage" 2> /dev/null || echo identity)" in
    strip-final-newline) jq -Rsj 'rtrimstr("\n")' "$1" ;;
    crlf-to-lf) jq -Rsj 'gsub("\r\n"; "\n")' "$1" ;;
    *) jq -Rsj . "$1" ;;
  esac
}
# file_arg <path>: the path, which must be absolute.
file_arg() { case $1 in /*) printf '%s' "$1" ;; *) miss "a relative file argument: $1" ;; esac; }

route=$op
# Every operation is known before it is replayed, so an unknown one is a refusal, not a failure.
case "$op" in
  parse-ref | resolve-container | whoami | item-exists | read-state | read-labels | read-thread | list-comments \
    | read-body | write-body | body-matches | comment | edit-labels | close-item | count-children | create-item \
    | link-items | search-items | list-items | list-citations | link-item-to-code | capabilities) ;;
  *) miss "an operation the fake does not know" ;;
esac
failure_for "$@"
[ ! -f "$state/fail.all" ] || replay "$(cat "$state/fail.all")"

case "$op" in
  capabilities)
    if [ -f "$state/capabilities-raw" ]; then cat "$state/capabilities-raw"; exit 0; fi
    captured capabilities | jq -c --slurpfile d "$state/declarations.json" '.declarations += $d[0]' ;;

  parse-ref)
    if ! url=$(ref_url "${1:-}"); then answer '{"valid":false}'; exit 0; fi
    [[ $url =~ $url_re ]]
    answer "$(jq -cn --arg u "$url" --arg o "${BASH_REMATCH[1]}" --arg c "${BASH_REMATCH[1]}/${BASH_REMATCH[2]}" --argjson n "${BASH_REMATCH[3]}" \
      '{valid: true, url: $u, container: $c, owner: $o, number: $n}')" ;;

  resolve-container)
    c=$(cat "$state/container" 2> /dev/null || echo org/project)
    answer "$(jq -cn --arg c "$c" '{container: $c, owner: ($c | split("/")[0])}')" ;;

  whoami)
    if [ -f "$state/login" ]; then answer "$(jq -cn --arg l "$(cat "$state/login")" '{login: $l}')"; else captured whoami; fi ;;

  item-exists)
    url=$(ref_url "${1:-}") || replay fail-not-found
    answer "$(jq -c --arg u "$url" '{exists: any(.[]; .url == $u)}' "$store")" ;;

  read-state)
    item "${1:-}"
    answer "$(jq -c '{state, stateReason: (.stateReason // null)}' <<< "$cur")" ;;

  read-labels)
    item "${1:-}"
    answer "$(jq -c '{labels: [(.labels // [])[] | {name: .}]}' <<< "$cur")" ;;

  read-thread)
    item "${1:-}"
    answer "$(jq -c '{url, number, title, state, stateReason: (.stateReason // null), labels: [(.labels // [])[] | {name: .}],
      body: (.body // ""), createdAt: (.createdAt // "2026-12-01T00:00:00Z"), updatedAt: (.updatedAt // "2026-12-01T00:00:00Z"),
      author: (.author // {login: "build-bot"}), authorAssociation: (.authorAssociation // null),
      comments: (.comments // [])}' <<< "$cur")" ;;

  list-comments)
    item "${1:-}"
    answer "$(jq -c '.comments // []' <<< "$cur")" ;;

  read-body)
    item "${1:-}"
    out=$(file_arg "${2:-}")
    jq -j '.body // ""' <<< "$cur" > "$out" ;;

  write-body | body-matches)
    item "${1:-}"
    f=$(file_arg "${2:-}")
    if [ "$(declaration body-fidelity exact)" = unverified ]; then
      echo "body-fidelity is unverified: \`$op\` is not supported" >&2
      exit 69
    fi
    if [ "$op" = write-body ]; then
      n=${url##*/}
      mkdir -p "$state/bodies"
      cp "$f" "$state/bodies/$n.md"
      text=$(store_text "$f"; echo .)
      update '.body = $b' --arg b "${text%.}"
    else
      text=$(cat "$f"; echo .)
      if [ "$(declaration body-fidelity exact)" = exact ]; then
        answer "$(jq -c --arg b "${text%.}" '{matches: ((.body // "") == $b)}' <<< "$cur")"
      else
        answer "$(jq -c --arg b "${text%.}" "{matches: (((.body // \"\") | $normal) == (\$b | $normal))}" <<< "$cur")"
      fi
    fi ;;

  comment)
    item "${1:-}"
    f=$(file_arg "${2:-}")
    text=$(cat "$f"; echo .)
    text=${text%.}
    n=${url##*/}
    mkdir -p "$state/comments"
    cp "$f" "$state/comments/$(ls "$state/comments" | wc -l).md"
    if [ -f "$state/marker-drop" ]; then text=$(printf '%s' "$text" | grep -v '^<!-- spoolway-' || true); fi
    id=$(jq -r '(.comments // []) | length + 1' <<< "$cur")
    c=$(jq -cn --arg u "$url#comment-$id" --arg b "$text" '{url: $u, author: {login: "build-bot"}, authorAssociation: "MEMBER", body: $b, createdAt: "2026-12-10T10:00:00Z"}')
    update '.comments = ((.comments // []) + [$c])' --argjson c "$c"
    answer "$(jq -cn --arg u "$url#comment-$id" '{url: $u}')" ;;

  edit-labels)
    item "${1:-}"
    shift
    add=() rm=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --add) add+=("$2"); shift 2 ;;
        --remove) rm+=("$2"); shift 2 ;;
        *) miss "option $1" ;;
      esac
    done
    [ $((${#add[@]} + ${#rm[@]})) -gt 0 ] || miss "no label"
    update '.labels = (((.labels // []) + $a) - $r | unique)' \
      --argjson a "$(printf '%s\n' ${add[@]+"${add[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')" \
      --argjson r "$(printf '%s\n' ${rm[@]+"${rm[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')" ;;

  close-item)
    item "${1:-}"
    reason=${2:-}
    case "$reason" in completed | not-planned) ;; *) miss "the reason $reason" ;; esac
    if grep -qxF -- "$reason" "$state/unsupported-reasons" 2> /dev/null; then
      echo "the reason $reason cannot be recorded" >&2
      exit 69
    fi
    if [ -n "${3:-}" ]; then
      f=$(file_arg "$3")
      mkdir -p "$state/comments"
      cp "$f" "$state/comments/$(ls "$state/comments" | wc -l).md"
      text=$(cat "$f"; echo .)
      update '.comments = ((.comments // []) + [{url: ($u + "#comment-0"), author: {login: "build-bot"}, authorAssociation: "MEMBER", body: $b, createdAt: "2026-12-10T10:00:00Z"}])' --arg b "${text%.}"
    fi
    update '.state = "CLOSED" | .stateReason = $r' --arg r "$(printf '%s' "$reason" | tr 'a-z-' 'A-Z_')" ;;

  count-children)
    item "${1:-}"
    if [ -f "$state/garbage-children" ]; then echo "many"; exit 0; fi
    jq -r '(.children // 0)' <<< "$cur" ;;

  create-item)
    container=${1:-} title=${2:-}
    f=$(file_arg "${3:-}")
    shift 3
    marker= labels=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --marker) marker=$2; shift 2 ;;
        --label) labels+=("$2"); shift 2 ;;
        *) miss "option $1" ;;
      esac
    done
    text=$(cat "$f"; echo .)
    text=${text%.}
    if [ -n "$marker" ] && [ "$(declaration create-idempotence search-first)" != none ]; then
      found=$(jq -c --arg c "https://tracker.test/$container/" --arg m "$marker" \
        '[.[] | select((.url | startswith($c)) and ((.body // "") | contains($m)))][0] // empty' "$store")
      if [ -n "$found" ]; then
        answer "$(jq -c '{url, number, created: false}' <<< "$found")"
        exit 0
      fi
    fi
    n=$(jq -r '([.[].number] | max // 100) + 1' "$store")
    url=https://tracker.test/$container/_workitems/edit/$n
    jq --arg u "$url" --argjson n "$n" --arg t "$title" --arg b "$text" \
      --argjson l "$(printf '%s\n' ${labels[@]+"${labels[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')" \
      '. + [{url: $u, number: $n, title: $t, state: "OPEN", stateReason: null, labels: $l, body: $b, createdAt: "2026-12-11T09:00:00Z", updatedAt: "2026-12-11T09:00:00Z", comments: []}]' \
      "$store" > "$store.tmp" && mv "$store.tmp" "$store"
    answer "$(jq -cn --arg u "$url" --argjson n "$n" '{url: $u, number: $n, created: true}')" ;;

  link-items)
    case "${1:-}" in child-of | blocked-by) ;; *) miss "kind ${1:-}" ;; esac
    item "${2:-}" ;;

  search-items | list-items)
    in=any st=open labels=() since= limit=30 with_body= text= container= child=
    if [ "$op" = search-items ]; then container=${1:-} text=${2:-}; shift 2
    elif [ "${1:-}" = --child-of ]; then child=$(ref_url "${2:-}") || replay fail-not-found; shift 2
    else container=${1:-}; shift; fi
    while [ $# -gt 0 ]; do
      case "$1" in
        --in) in=$2; shift 2 ;;
        --state) st=$2; shift 2 ;;
        --label) labels+=("$2"); shift 2 ;;
        --created-since) since=$2; shift 2 ;;
        --limit) limit=$2; shift 2 ;;
        --with-body) with_body=1; shift ;;
        *) miss "option $1" ;;
      esac
    done
    answer "$(jq -c --arg c "https://tracker.test/$container/" --arg child "$child" --arg t "$text" --arg in "$in" --arg st "$st" \
      --arg since "$since" --argjson lim "$limit" --argjson wb "${with_body:-0}" \
      --argjson l "$(printf '%s\n' ${labels[@]+"${labels[@]}"} | jq -R . | jq -sc 'map(select(. != ""))')" '
      [.[]
       | select(if $child != "" then .parent == $child else (.url | startswith($c)) end)
       | select($st == "all" or ($st == "open" and .state == "OPEN") or ($st == "closed" and .state == "CLOSED"))
       | select(. as $i | all($l[]; . as $x | ($i.labels // []) | index($x)))
       | select($since == "" or ((.createdAt // "") >= $since))
       | select($t == "" or (
           (($in == "title" or $in == "any") and ((.title // "") | ascii_downcase | contains($t | ascii_downcase)))
           or (($in == "body" or $in == "any") and ((.body // "") | ascii_downcase | contains($t | ascii_downcase)))))]
      | sort_by(.createdAt) | reverse | .[:$lim]
      | map({number, url, title, state, stateReason: (.stateReason // null), labels: [(.labels // [])[] | {name: .}],
             createdAt: (.createdAt // "2026-12-01T00:00:00Z"), updatedAt: (.updatedAt // "2026-12-01T00:00:00Z")}
            + (if $wb == 1 then {body: (.body // "")} else {} end))' "$store")" ;;

  list-citations)
    item "${1:-}"
    answer "$(jq -c --arg u "$url" '[.[] | select(.url != $u and (((.body // "") | contains($u)) or any((.comments // [])[]; (.body // "") | contains($u))))
      | {url, number}]' "$store")" ;;

  link-item-to-code) replay link-item-to-code ;;
esac
