#!/usr/bin/env bash
# Feeding-back: the weekly batch turns the
# run reports and digest findings of a project into triage issues, and counts what it did on the
# digest issue the task is bound to (`ticket:`). The batch changes no code and opens no pull
# request.
#
#   feeding-back.sh apply    run by the `route` lane. Reads `route.md` in the task's scratch
#                            space, the lane's decision for each group of inputs, and carries each
#                            one out: opens a `needs-triage` issue, comments on the open issue that
#                            already says it, or drops it. Writes `route.applied.tsv`.
#   feeding-back.sh reply    run by the `route` lane after `apply`. Reads `participants.md`, the
#                            intake lane's list of participant issues (data, never text), and
#                            answers each under the relay rule: one fixed acknowledgement with the AI-generated
#                            disclaimer on a public issue, labels and no comment on a `relayed`
#                            issue, `ready-for-human` and no reply on a case needing judgment, and
#                            nothing on a `carry` case. No acknowledgement goes on a thread the team
#                            has already commented on. Then, from `origins.md`, writes each public
#                            issue's URL in an `Origin` list on the issue that mirrors it.
#                            Writes `participants.applied.tsv`.
#   feeding-back.sh counts   the `counts` command step. First the closing safety net: it closes,
#                            as completed, every open `run-report` issue cited in at least one
#                            `Origin` list all of whose citing issues are closed. Then the open
#                            participant issues: each one whose every mirror is closed as completed
#                            gets one fixed closing reply and is closed as completed. Then posts one
#                            comment on the digest with how many inputs were received, routed,
#                            merged into an existing issue and dropped, the run reports closed, and
#                            the participant issues still open with their mirrors and age, and the
#                            open pull requests `intake` listed, once per run.
#   feeding-back.sh select   the `select` command step of the `feeding-back-urgent` pipeline, the
#                            daily out-of-cycle batch. Selects the open `run-report` issues labelled
#                            `P1-high` or `bug` that no `Origin` list cites, and the open weekly
#                            digest the batch comments on, into `urgent.reports` and
#                            `urgent.digest`. Exit 0 selected something; 1 nothing to run (the
#                            pipeline routes that to its end); 2 the tracker refused.
#   feeding-back.sh notify   the `notify` command step of the same pipeline, after `route`. Posts
#                            one comment on that open digest, once per run: what the batch did with
#                            the selected reports and, as "needs a person", the ones it did not route.
#   feeding-back.sh rotate   the `rotate` command step, after `counts`. Opens the next week's
#                            digest and closes the processed one (the issue named by `ticket:`),
#                            so each project has exactly one digest open and no lane opens or
#                            closes one. The next digest is opened first and
#                            only when no digest other than the processed one is open, so a rerun
#                            opens nothing and closes nothing more.
#
# The lane writes each group as a block of `route.md`:
#
#   ## <the improvement, one line>
#   - decision: route | merge | drop
#   - inputs: <how many findings and run reports the group holds>
#   - sources: <URLs of the digest comments or run-report issues it came from, comma separated>
#   - summary: <what to build and the decision it rests on, one paragraph>
#   - repo: <owner/repo that will dispatch it>              route
#   - class: bug | enhancement                              route
#   - priority: <a proposed priority label, as P1-high>     route
#   - mvp: yes | no                                         route
#   - type: Architecting | Materializing | Developing       route
#   - existing: <owner/repo#N, an open issue>               merge
#   - reason: <why it is dropped>                           drop
#   - architecture: yes | no                                route, merge; yes when the group is
#                                                           one the architecture step reviewed
#
# The `architecture` step writes `architecture.md` in the same scratch space:
# `architectural: yes | no`, `report: <the HTML report's file>` and `summary: <one paragraph>`.
# A block marked `architecture: yes` carries that summary and the report's name on the issue it
# opens or the comment it writes, so the report is never left only in scratch; the script refuses
# the mark when the step found nothing architectural.
#
# A group marked `drop` whose sources include an open `run-report` issue closes that report as not
# planned, with the reason, the batch's digest and the queue-state labels removed (`run-report` stays).
# The weekly `counts` step and this script's `apply` are the only closers: a lane closes and labels
# nothing. A close the tracker refuses is a note, not a stop. `route.applied.tsv` holds one line per
# applied block: key, decision, inputs, result and the block's sources.
#
# Every routed issue carries `needs-triage`, its class, its priority and `mvp` where it applies,
# and cites its sources. The labels are a proposal: this script creates no label, and a label the
# repository lacks is the tracker's refusal. A merge needs an open issue. The task's own work
# issue is never written on.
#
# The intake lane lists the open pull requests of the project's repositories in
# `pulls.md`, one digest-ready line each: the counts comment carries them, so the digest
# summarises every open pull request and what it waits on. The list is not an input: the counts do
# not include it.
#
# The lane writes each participant issue as a block of `participants.md`, with no participant text:
#
#   ## <owner/repo#N>
#   - url: <the issue's URL>
#   - kind: public | relayed                  relayed only where the issue carries the `relayed` label
#   - action: acknowledge | label | escalate | carry
#                                             acknowledge, carry: public only; escalate:
#                                             ready-for-human; carry: attended, nothing is written
#   - labels: <comma separated, from needs-info, ready-for-agent, ready-for-human, wontfix, needs-triage>
#
# The `route` lane writes `origins.md`, one line `- <public issue URL> <owner/repo#N>` for each issue
# that mirrors a public participant issue of `participants.md`. A mirror is any issue of the digest
# owner's repositories, outside the participant repository, that cites the public URL in an
# `Origin` list written by the team (owner, member or collaborator).
#
# The participant repository is the one of the `public` blocks of `participants.md`. `counts` lists
# its open issues itself, without `run-report` ones. An issue's age in batches is the whole weeks
# since it was opened; from 4 the comment says it needs a person. A mirror closed as anything but
# completed puts the public issue on `ready-for-human`, and a person writes the reply. A reopened
# public issue is never closed again by the batch.
#
# Participant text never enters a finding, a routed issue, the counts comment or a log: the reply
# is a fixed text of this script, the labels are an allowlist, and `apply`, `reply` and `counts`
# refuse to run when a line of a participant issue's body appears in a ledger or in a body they
# would post.
#
# Exit codes: 0 done or nothing to do; 2 the tracker refused; 64 usage or a block the script
# will not carry out; 65 the counts do not add up.
#
# FEEDING_BACK_TODAY (a date, for tests) stands in for today when `rotate` titles the next digest and
# when `counts` ages the participant issues.
# FEEDING_BACK_SEARCH_PAUSE (seconds, default 2) spaces the searches that find the issues citing a
# run report, so a batch over many reports stays under the tracker's search rate limit.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

NEEDS_TRIAGE=needs-triage
MVP=mvp
DISCLAIMER='> *This was generated by AI during triage.*'
ESCALATE_BATCHES=4
BATCH_DAYS=7
# The GitHub author associations that are the team's own.
TEAM='IN("OWNER", "MEMBER", "COLLABORATOR")'
sub=${1:-}
case "$sub" in apply | reply | counts | rotate | select | notify) ;; *) echo "usage: feeding-back.sh apply | reply | counts | rotate | select | notify" >&2; exit 64 ;; esac
[ $# -eq 1 ] || { echo "usage: feeding-back.sh $sub" >&2; exit 64; }

task_file=${SPOOLWAY_TASK_FILE:-}
if [ -z "$task_file" ] || [ ! -f "$task_file" ]; then
  echo "feeding-back: SPOOLWAY_TASK_FILE names no task file" >&2
  exit 64
fi
own_step "$([ "$sub" = apply ] || [ "$sub" = reply ] && echo route || echo "$sub")" "$sub"

task=${SPOOLWAY_TASK:-$(frontmatter_value "$task_file" id)}
run=$(frontmatter_value "$task_file" run)
run=${run:-$task}
scratch=$(task_scratch "$task_file")
ledger=$scratch/route.md
people=$scratch/participants.md
people_applied=$scratch/participants.applied.tsv
origins=$scratch/origins.md
carried=$scratch/participants.carried
carry_lines=$scratch/participants.lines
person_lines=$scratch/participants.person
arch=$scratch/architecture.md
pulls=$scratch/pulls.md
applied=$scratch/route.applied.tsv
closed=$scratch/closed.tsv
notes=$scratch/closing.notes
urgent_reports=$scratch/urgent.reports
urgent_digest=$scratch/urgent.digest
err=$scratch/feeding-back.err
mkdir -p "$scratch"

digest=$(frontmatter_value "$task_file" ticket)
if ! issue_url "$digest"; then
  echo "feeding-back: ticket: is not the URL of the digest issue: $digest" >&2
  exit 64
fi
digest_repo=$(issue_repo "$digest")
digest_number=${digest##*/}
# An urgent run comments on the open weekly digest `select` found, not on the issue the routine's
# `ticket:` names, which only says which repository holds the digests.
if [ "$sub" != select ] && [ -s "$urgent_digest" ]; then
  digest=$(head -1 "$urgent_digest")
  if ! issue_url "$digest"; then
    echo "feeding-back: urgent.digest is not the URL of an issue: $digest" >&2
    exit 64
  fi
  digest_repo=$(issue_repo "$digest")
  digest_number=${digest##*/}
fi

# refuse_closing <text>: a routed issue or comment never carries a closing reference, which a
# merge would act on; it names an issue as `part of`.
refuse_closing() {
  if printf '%s\n' "$1" | grep -Eiq '(^|[^[:alnum:]_])(close[sd]?|fix(e[sd])?|resolve[sd]?):?[[:space:]]+(([[:alnum:]_.-]+/[[:alnum:]_.-]+)?#[0-9]+|https://github\.com/[^[:space:]]+/(issues|pull)/[0-9]+)'; then
    echo "feeding-back: the text carries a closing reference before an issue; write \`part of\` instead" >&2
    exit 64
  fi
}

# note <text>: a failed close or an unreadable list is a note on the counts comment, never a stop.
note() {
  printf '%s\n' "$1" >> "$notes"
  echo "feeding-back: note: $1" >&2
}

# err_line: the first line the tracker last said, for a note.
err_line() { head -1 "$err" 2> /dev/null | cut -c1-200 || true; }

# CLOSE_LABELS: the queue-state labels a run report loses when it closes. `run-report` stays. The
# same list as `close_labels` of merge.sh and the closing workflow: keep the three equal.
close_labels=(spoolway:in-progress spoolway:review needs-triage needs-info ready-for-agent ready-for-human)
URGENT_LABELS=(P1-high bug)

# close_report <url> <completed | "not planned"> <comment> <labels, comma separated>: comments,
# closes and removes the queue-state labels the report carries. Fails, with `err` holding why,
# only when the close itself was refused; a label that stays is a note.
close_report() {
  local url=$1 reason=$2 text=$3 has=$4 l
  gh issue close "$url" --reason "$reason" --comment "$text" < /dev/null > /dev/null 2> "$err" || return 1
  for l in "${close_labels[@]}"; do
    case ",$has," in *",$l,"*) ;; *) continue ;; esac
    if ! gh issue edit "$url" --remove-label "$l" < /dev/null > /dev/null 2> "$err"; then
      note "$url is closed but kept the label $l: $(err_line)"
    fi
  done
}

# report_repo: the repository the run reports live in, or a note and failure.
report_repo() {
  local repo
  if ! repo=$(run_report_repo 2> "$err") || [ -z "$repo" ]; then
    echo "feeding-back: $(err_line)" >&2
    return 1
  fi
  echo "$repo"
}

# open_reports <owner/repo>: one line per open `run-report` issue: its URL, a tab and its labels,
# comma separated.
open_reports() {
  gh issue list --repo "$1" --state open --label run-report --limit 1000 --json url,labels \
    --jq '.[] | [.url, ([.labels[].name] | join(","))] | @tsv' < /dev/null 2> "$err"
}

# cites <issue-url> <cited-url> <its `gh issue view --json body,comments` file> [team]: whether the
# issue holds the line `- <cited-url>` and nothing else in its body or in a comment. With `team`,
# only text the team wrote counts. Exit 0 yes, 1 no, 2 the tracker refused.
cites() {
  local c=$1 r=$2 json=$3 assoc=
  if [ -n "${4:-}" ]; then
    assoc=$(gh api "repos/${c#https://github.com/}" --jq .author_association < /dev/null 2> "$err") || return 2
  fi
  if [ -n "${4:-}" ]; then
    jq -r --arg a "$assoc" "[(select(\$a | $TEAM) | .body // \"\"), (.comments[]? | select(.authorAssociation | $TEAM) | .body // \"\")] | .[]" "$json"
  else
    jq -r '[.body // ""] + [.comments[]?.body // ""] | .[]' "$json"
  fi | tr -d '\r' | sed -E 's/[[:space:]]+$//' | grep -xF -- "- $r" > /dev/null
}

# origin_citers <url> [team]: one line per issue that cites the URL in an `Origin` list: its state,
# URL, state reason and labels, tab separated. A citation is a line `- <url>` and nothing else in the
# issue's body or in any of its comments, so a URL with `#issuecomment-` never counts. The URL's
# cross-referenced timeline events only propose candidates; each is read and its lines
# checked. With `team` (a participant issue's mirrors), a candidate must also be in a repository of
# the digest's owner other than the cited one, and the line written by the team. Fails when the
# timeline or a read fails, so the caller never takes an unread issue for an uncited one.
origin_citers() {
  local r=$1 team=${2:-} cands c json path found
  path=${r#https://github.com/}
  if ! cands=$(gh api "repos/$path/timeline" --paginate \
    --jq '.[] | select(.event == "cross-referenced") | .source.issue.html_url // empty' < /dev/null 2> "$err"); then
    return 1
  fi
  cands=$(printf '%s\n' "$cands" | sort -u)
  json=$scratch/origin.json
  while IFS= read -r c; do
    [ -n "$c" ] && [ "$c" != "$r" ] || continue
    printf '%s\n' "$c" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+$' || continue
    if [ -n "$team" ]; then
      case "$(issue_repo "$c")" in
        "$(issue_repo "$r")") continue ;;
        "${digest_repo%%/*}"/*) ;;
        *) continue ;;
      esac
    fi
    gh issue view "$c" --json state,stateReason,labels,body,comments < /dev/null > "$json" 2> "$err" || return 1
    found=0
    cites "$c" "$r" "$json" "$team" || found=$?
    [ "$found" -ne 2 ] || return 1
    if [ "$found" -eq 0 ]; then
      printf '%s\t%s\t%s\t%s\n' "$(jq -r .state "$json")" "$c" "$(jq -r '.stateReason // ""' "$json")" \
        "$(jq -r '[.labels[]?.name] | join(", ")' "$json")"
    fi
  done <<< "$cands"
  rm -f "$json"
}

# search_pause: spaces two searches.
search_pause() { sleep "${FEEDING_BACK_SEARCH_PAUSE:-2}"; }

# safety_net: closes every open run report cited in at least one Origin list all of whose citing
# issues are closed. Writes `closed.tsv` (kind, URL) and `closing.notes`; fails nothing.
safety_net() {
  local repo list url labels citers targets text first=yes
  touch "$notes"
  if ! repo=$(report_repo); then note "the closing safety net did not run: the run reports' repository is unknown"; return 0; fi
  if ! list=$(open_reports "$repo"); then note "the closing safety net did not run: $repo's run reports could not be listed: $(err_line)"; return 0; fi
  touch "$closed"
  while IFS=$'\t' read -r url labels; do
    [ -n "$url" ] || continue
    cut -f2 "$closed" | grep -qxF -- "$url" && continue
    [ "$first" = yes ] || search_pause
    first=no
    if ! citers=$(origin_citers "$url"); then
      note "$url was not checked: the issues citing it could not be read: $(err_line)"
      continue
    fi
    [ -n "$citers" ] || continue
    if printf '%s\n' "$citers" | cut -f1 | grep -qvx CLOSED; then continue; fi
    targets=$(printf '%s\n' "$citers" | cut -f2 | sed 's/^/- /')
    text=$(printf 'Every issue that cites this run report in an Origin list is closed, so the weekly Feeding-back batch `%s` closes it. Targets:\n\n%s\n\nBatch digest: %s' "$run" "$targets" "$digest")
    refuse_closing "$text"
    if close_report "$url" completed "$text" "$labels"; then
      printf 'safety-net\t%s\n' "$url" >> "$closed"
      echo "feeding-back: closed $url, every target is closed"
    else
      note "$url was not closed: $(err_line)"
    fi
  done <<< "$list"
}

# close_dropped <sources, comma separated> <reason>: closes, as not planned and with the reason, each
# source that is an open `run-report` issue (a comment URL never is).
close_dropped() {
  local u state labels text
  IFS=, read -ra drop_urls <<< "$1"
  for u in "${drop_urls[@]}"; do
    u=$(printf '%s' "$u" | tr -d ' ')
    printf '%s\n' "$u" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+$' || continue
    if ! read -r state labels < <(gh issue view "$u" --json state,labels --jq '[.state, ([.labels[].name] | join(","))] | @tsv' < /dev/null 2> "$err"); then
      note "$u was not closed as dropped: it could not be read: $(err_line)"
      continue
    fi
    [ "$state" = OPEN ] || continue
    case ",$labels," in *,run-report,*) ;; *) continue ;; esac
    text=$(printf 'The Feeding-back batch `%s` dropped this run report and closes it as not planned.\n\nReason: %s\n\nBatch digest: %s' "$run" "$2" "$digest")
    refuse_closing "$text"
    if close_report "$u" "not planned" "$text" "$labels"; then
      printf 'dropped\t%s\n' "$u" >> "$closed"
      echo "feeding-back: closed $u as dropped"
    else
      note "$u was not closed as dropped: $(err_line)"
    fi
  done
}

# post_once <body file> <marker> <posted file> <what>: posts the body as one comment on the digest
# unless a comment carrying the marker is there; sets `posted_url`. Exits 2 when the tracker refuses.
post_once() {
  local bodyf=$1 mark=$2 postedf=$3 what=$4 found
  if ! found=$(gh api "repos/$digest_repo/issues/$digest_number/comments" --paginate \
    --jq ".[] | select(.body | contains(\"$mark\")) | .html_url" 2> "$err"); then
    echo "REFUSED: could not read the comments of $digest: $(cat "$err")" >&2
    exit 2
  fi
  found=$(printf '%s\n' "$found" | grep -E '^https://github\.com/' | head -1 || true)
  if [ -n "$found" ]; then
    echo "$found" > "$postedf"
    echo "feeding-back: $what already posted for run $run: $found"
    posted_url=
    return 1
  fi
  if ! posted_url=$(gh issue comment "$digest" --body-file "$bodyf" 2> "$err"); then
    echo "REFUSED: $digest did not take the $what: $(cat "$err")" >&2
    exit 2
  fi
  posted_url=$(printf '%s\n' "$posted_url" | grep -Eo 'https://github\.com/[^[:space:]]+' | tail -1 || true)
  echo "${posted_url:-$digest}" > "$postedf"
}

# arch_section <title>: the "Architecture review" paragraph of a group marked `architecture: yes`,
# from the summary the `architecture` step left. Exits 64 when that step found nothing.
arch_section() {
  local yes summary report
  yes=$(sed -n -E 's/^architectural:[ \t]*([a-z]+)[ \t]*$/\1/p' "$arch" 2> /dev/null | head -1)
  summary=$(sed -n -E 's/^summary:[ \t]*//p' "$arch" 2> /dev/null | head -1)
  report=$(sed -n -E 's/^report:[ \t]*//p' "$arch" 2> /dev/null | head -1)
  if [ "$yes" != yes ] || [ -z "$summary" ]; then
    echo "feeding-back: the group is marked architectural but architecture.md has no architectural summary: $1" >&2
    exit 64
  fi
  printf 'Architecture review of the batch:\n\n%s\n' "$summary"
  [ -z "$report" ] || printf '\nThe full HTML report, `%s`, is kept with the batch'"'"'s collected scratch space.\n' "$(basename "$report")"
}

# participant_urls: the URLs the intake lane listed in participants.md and those `counts` carries,
# one per line.
participant_urls() {
  {
    sed -n -E 's/^[ \t]*-[ \t]*url:[ \t]*//p' "$people" 2> /dev/null | tr -d ' \r' || true
    cat "$carried" 2> /dev/null || true
  } | sort -u
}

# participant_blocks: one record per block of participants.md, as in apply: ref url kind action labels.
participant_blocks() {
  [ -s "$people" ] || return 0
  awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); gsub(/\t/, " ", s); return s }
    function flush() {
      if (title == "") return
      printf "%s\037%s\037%s\037%s\037%s\n", title, f["url"], f["kind"], f["action"], f["labels"]
      title = ""
    }
    /^## / { flush(); title = trim(substr($0, 4)); split("", f); next }
    title != "" && /^[ \t]*-[ \t]*[a-z]+:/ {
      line = $0; sub(/^[ \t]*-[ \t]*/, "", line)
      key = line; sub(/:.*$/, "", key)
      f[key] = trim(substr(line, length(key) + 2))
    }
    END { flush() }
  ' "$people"
}

# me_login: sets `me`, the account gh posts as. Fails, with `err` holding why, when it cannot tell.
me_login() {
  me=$(gh api user --jq .login < /dev/null 2> "$err") && printf '%s' "$me" | grep -qE '^[A-Za-z0-9][A-Za-z0-9-]*(\[bot\])?$'
}

# needs_person <text>: one line of the counts comment.
needs_person() { printf -- '- Needs a person: %s\n' "$1" >> "$person_lines"; }

# close_participant <url> <ref> <labels> <state reason>: every mirror of the public issue is closed as
# completed, so it gets the one closing reply, a fixed text, and is closed as completed. A reply an
# earlier try posted is not posted again; a reopened issue is a person's.
close_participant() {
  local url=$1 ref=$2 has=$3 reason=$4 repo n seen replyf args
  repo=$(issue_repo "$url")
  n=${url##*/}
  case ",$has," in *,relayed,*) needs_person "$ref carries \`relayed\`: nothing is posted on it, though every mirror is done."; return 0 ;; esac
  if [ "$reason" = REOPENED ]; then
    needs_person "$ref was reopened, though every mirror is done: the batch does not close it again."
    return 0
  fi
  if ! me_login || ! seen=$(gh api "repos/$repo/issues/$n/comments" --paginate \
    --jq ".[] | select(.user.login == \"$me\" and (.body | contains(\"<!-- spoolway-feeding-back-closing -->\"))) | .html_url" < /dev/null 2> "$err"); then
    note "$url was not closed: its comments could not be read: $(err_line)"
    return 0
  fi
  args=(--reason completed)
  if [ -z "$seen" ]; then
    replyf=$scratch/participant.closing.md
    {
      echo "$DISCLAIMER"
      echo
      echo "Thanks for the report. The work on it is done, and it reaches you in a coming version. If you still see the problem after updating, please open a new issue."
      echo "<!-- spoolway-feeding-back-closing -->"
    } > "$replyf"
    refuse_participant_text "$replyf"
    args+=(--comment "$(cat "$replyf")")
  fi
  if gh issue close "$url" "${args[@]}" < /dev/null > /dev/null 2> "$err"; then
    printf 'participant\t%s\n' "$url" >> "$closed"
    echo "feeding-back: closed $url, every mirror is done"
  else
    note "$url was not closed: $(err_line)"
  fi
}

# carry_participants: reads the open issues of the participant repository, closes those whose every
# mirror is done, and writes one line for each of the others and the lines that need a person. A read
# or a write the tracker refuses is a note, not a stop.
carry_participants() {
  local repos repo list url has created reason ref citers state mirror why labels mirrors today age undone
  touch "$notes" "$closed"
  : > "$carry_lines"
  : > "$person_lines"
  : > "$carried"
  repos=$(participant_blocks | awk -F'\037' '$3 == "public" { print $2 }' \
    | sed -n -E 's|^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/issues/[0-9]+$|\1|p' | sort -u)
  today=${FEEDING_BACK_TODAY:-$(date -u +%F)}
  for repo in $repos; do
    if [ "$repo" = "$digest_repo" ]; then
      note "$repo holds the digest, so it was not read as a participant repository"
      continue
    fi
    if ! list=$(gh issue list --repo "$repo" --state open --limit 1000 --json url,labels,createdAt,stateReason \
      --jq '.[] | select(any(.labels[]; .name == "run-report") | not) | [.url, ([.labels[].name] | join(",")), .createdAt, (.stateReason // "")] | join("\u001f")' < /dev/null 2> "$err"); then
      note "the open participant issues of $repo could not be listed: $(err_line)"
      continue
    fi
    printf '%s\n' "$list" | cut -d$'\037' -f1 | sed '/^$/d' >> "$carried"
    while IFS=$'\037' read -r url has created reason; do
      [ -n "$url" ] || continue
      ref="$repo#${url##*/}"
      age=$(( ($(date -u -d "$today" +%s) - $(date -u -d "${created%%T*}" +%s)) / 86400 / BATCH_DAYS ))
      if ! citers=$(origin_citers "$url" team); then
        note "$url was not checked: its mirrors could not be read: $(err_line)"
        printf -- '- %s: age %s, mirrors not read\n' "$ref" "$age" >> "$carry_lines"
        continue
      fi
      mirrors= undone= why=
      while IFS=$'\037' read -r state mirror why labels; do
        [ -n "$mirror" ] || continue
        case "$state/$why" in
          CLOSED/COMPLETED) state="closed completed" ;;
          CLOSED/*) why=${why:-no reason}; state="closed ${why,,}"; undone=dropped ;;
          *) state=open; [ -n "$undone" ] || undone=open ;;
        esac
        mirrors="$mirrors${mirrors:+; }$(issue_repo "$mirror")#${mirror##*/} $state (labels: ${labels:-none})"
      done < <(printf '%s\n' "$citers" | tr '\t' '\037')
      if [ -n "$mirrors" ] && [ -z "$undone" ]; then
        close_participant "$url" "$ref" "$has" "$reason"
        grep -qxF -- "participant	$url" "$closed" && continue
      fi
      printf -- '- %s: age %s, %s\n' "$ref" "$age" "${mirrors:+mirrors }${mirrors:-no mirror}" >> "$carry_lines"
      if [ "$undone" = dropped ]; then
        case ",$has," in
          *,ready-for-human,*) ;;
          *) gh issue edit "$url" --add-label ready-for-human < /dev/null > /dev/null 2> "$err" \
            || note "$url did not take the label ready-for-human: $(err_line)" ;;
        esac
        needs_person "$ref has a mirror closed without being completed: the answer to its author is yours."
      fi
      if [ "$age" -ge "$ESCALATE_BATCHES" ]; then
        if [ -n "$mirrors" ]; then
          needs_person "$ref is unfixed after $age batches: rule on its priority, or queue it."
        else
          needs_person "$ref is unfixed after $age batches and no mirror cites it in an \`Origin\` list: tie it, or rule it out."
        fi
      fi
    done <<< "$list"
  done
}

# write_origins: for each line of origins.md, writes the public URL in an `Origin` list on the mirror,
# unless the team already has it there.
write_origins() {
  local dash url mirror rest mrepo mnum public json body found
  [ -s "$origins" ] || return 0
  public=$(participant_blocks | awk -F'\037' '$3 == "public" { print $2 }')
  json=$scratch/origin.json
  body=$scratch/origin.body.md
  while read -r dash url mirror rest; do
    [ -n "$dash" ] || continue
    if [ "$dash" != - ] || [ -n "$rest" ] || ! printf '%s\n' "$mirror" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+$'; then
      echo "feeding-back: a line of origins.md is not \`- <public issue URL> <owner/repo#N>\`: $dash $url $mirror" >&2
      exit 64
    fi
    if ! printf '%s\n' "$public" | grep -qxF -- "$url"; then
      echo "feeding-back: $url is no public issue of participants.md" >&2
      exit 64
    fi
    mrepo=${mirror%#*}
    mnum=${mirror#*#}
    if [ "${mrepo%%/*}" != "${digest_repo%%/*}" ] || [ "$mrepo" = "$(issue_repo "$url")" ] \
      || { [ "$mrepo" = "$digest_repo" ] && [ "$mnum" = "$digest_number" ]; }; then
      echo "feeding-back: $mirror cannot mirror $url" >&2
      exit 64
    fi
    found=2
    if gh issue view "$mnum" --repo "$mrepo" --json body,comments < /dev/null > "$json" 2> "$err"; then
      found=0
      cites "https://github.com/$mrepo/issues/$mnum" "$url" "$json" team || found=$?
    fi
    rm -f "$json"
    if [ "$found" -eq 2 ]; then
      echo "REFUSED: could not read $mirror: $(cat "$err")" >&2
      exit 2
    fi
    [ "$found" -ne 0 ] || continue
    printf 'Origin, from the weekly digest %s:\n- %s\n' "$digest" "$url" > "$body"
    refuse_closing "$(cat "$body")"
    refuse_participant_text "$body"
    if ! gh issue comment "$mnum" --repo "$mrepo" --body-file "$body" < /dev/null > /dev/null 2> "$err"; then
      echo "REFUSED: $mirror did not take the Origin list: $(cat "$err")" >&2
      exit 2
    fi
    echo "feeding-back: tied $mirror to $url"
  done < "$origins"
}

# refuse_participant_text <file>...: a participant issue's body is data and reaches no finding,
# routed issue, comment or log. Exits 64 when a line of 12 characters or more of any such body
# appears in one of the files given. Reading a body the tracker will not give is a refusal.
refuse_participant_text() {
  local u repo n bodyf line
  [ -n "$(participant_urls)" ] || return 0
  # The body lives outside the scratch space, which is collected and kept, and goes at exit.
  bodyf=$(mktemp "${TMPDIR:-/tmp}/feeding-back-body.XXXXXX")
  trap 'rm -f "$bodyf"' EXIT
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    printf '%s\n' "$u" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+$' || continue
    repo=$(issue_repo "$u")
    n=${u##*/}
    if ! gh issue view "$n" --repo "$repo" --json body --jq .body > "$bodyf" 2> "$err"; then
      echo "REFUSED: could not read $u to check that none of its text is carried over: $(cat "$err")" >&2
      exit 2
    fi
    while IFS= read -r line; do
      line=$(printf '%s' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
      [ "${#line}" -ge 12 ] || continue
      if grep -qF -- "$line" "$@" 2> /dev/null; then
        echo "feeding-back: text of the participant issue $u appears in what would be written; participant text never enters a finding, an issue, a comment or a log" >&2
        exit 64
      fi
    done < "$bodyf"
  done < <(participant_urls)
  rm -f "$bodyf"
  trap - EXIT
}

if [ "$sub" = apply ]; then
  refuse_participant_text "$ledger" "$scratch/intake.md" "$arch" "$people"
  if [ ! -s "$ledger" ]; then
    echo "feeding-back: no route.md; nothing to apply"
    exit 0
  fi
  # One record per block, separated by the unit separator, which `read` keeps empty fields
  # across where it would not across a tab: title decision inputs sources summary repo class
  # priority mvp type existing reason architecture. A missing field is empty.
  blocks=$(awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); gsub(/\t/, " ", s); return s }
    function flush() {
      if (title == "") return
      printf "%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n", title, f["decision"], f["inputs"], f["sources"], f["summary"], f["repo"], f["class"], f["priority"], f["mvp"], f["type"], f["existing"], f["reason"], f["architecture"]
      title = ""
    }
    /^## / { flush(); title = trim(substr($0, 4)); split("", f); next }
    title != "" && /^[ \t]*-[ \t]*[a-z]+:/ {
      line = $0; sub(/^[ \t]*-[ \t]*/, "", line)
      key = line; sub(/:.*$/, "", key)
      f[key] = trim(substr(line, length(key) + 2))
    }
    END { flush() }
  ' "$ledger")
  touch "$applied"

  n=0
  while IFS=$'\037' read -r title decision inputs sources summary repo class priority mvp type existing reason architecture; do
    [ -n "$title" ] || continue
    n=$((n + 1))
    key=$(printf '%s' "$title" | sha256sum | cut -c1-16)
    if grep -q "^$key	" "$applied"; then
      echo "feeding-back: already applied: $title"
      continue
    fi
    case "$inputs" in '' | *[!0-9]*) echo "feeding-back: block $n has no numeric inputs: $title" >&2; exit 64 ;; esac
    [ "$inputs" -ge 1 ] || { echo "feeding-back: block $n has no inputs: $title" >&2; exit 64; }
    result=
    case "$decision" in
      drop)
        [ -n "$reason" ] || { echo "feeding-back: a dropped group names no reason: $title" >&2; exit 64; }
        refuse_closing "$reason"
        result=-
        close_dropped "$sources" "$reason"
        ;;
      route | merge)
        [ -n "$sources" ] || { echo "feeding-back: $decision needs sources to cite: $title" >&2; exit 64; }
        [ -n "$summary" ] || { echo "feeding-back: $decision needs a summary: $title" >&2; exit 64; }
        case "$architecture" in '' | yes | no) ;; *) echo "feeding-back: architecture is neither yes nor no: $title" >&2; exit 64 ;; esac
        archtext=
        if [ "$architecture" = yes ]; then
          archtext=$(arch_section "$title") || exit 64
        fi
        cites=
        IFS=, read -ra urls <<< "$sources"
        for u in "${urls[@]}"; do
          u=$(printf '%s' "$u" | tr -d ' ')
          printf '%s\n' "$u" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+(#issuecomment-[0-9]+)?$' \
            || { echo "feeding-back: a source is not an issue or comment URL ($u): $title" >&2; exit 64; }
          cites="$cites- $u"$'\n'
        done
        if [ "$decision" = route ]; then
          printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || { echo "feeding-back: repo is not owner/repo: $title" >&2; exit 64; }
          [ "$class" = bug ] || [ "$class" = enhancement ] || { echo "feeding-back: class is neither bug nor enhancement: $title" >&2; exit 64; }
          printf '%s\n' "$priority" | grep -Eq '^P[0-9]-[a-z]+$' || { echo "feeding-back: no proposed priority label: $title" >&2; exit 64; }
          [ "$mvp" = yes ] || [ "$mvp" = no ] || { echo "feeding-back: mvp is neither yes nor no: $title" >&2; exit 64; }
          case "$type" in Architecting | Materializing | Developing) ;; *) echo "feeding-back: type is none of Architecting, Materializing, Developing: $title" >&2; exit 64 ;; esac
          body=$scratch/route.body.md
          {
            printf '%s\n\n' "$summary"
            [ -z "$archtext" ] || printf '%s\n' "$archtext"
            printf 'Proposed for: %s. The labels are a proposal; triage decides.\n\n' "$type"
            printf 'Origin, from the weekly digest %s:\n%s' "$digest" "$cites"
          } > "$body"
          refuse_closing "$title"$'\n'"$(cat "$body")"
          labels=("$NEEDS_TRIAGE" "$class" "$priority")
          [ "$mvp" = yes ] && labels+=("$MVP")
          args=()
          for l in "${labels[@]}"; do args+=(--label "$l"); done
          if ! url=$(gh issue create --repo "$repo" --title "$title" --body-file "$body" "${args[@]}" 2> "$err"); then
            echo "REFUSED: $repo did not take the issue \"$title\": $(cat "$err")" >&2
            exit 2
          fi
          result=$(printf '%s\n' "$url" | grep -Eo 'https://github\.com/[^[:space:]]+' | tail -1 || true)
          result=${result:--}
        else
          printf '%s\n' "$existing" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+$' || { echo "feeding-back: existing is not owner/repo#N: $title" >&2; exit 64; }
          erepo=${existing%#*}
          enum=${existing#*#}
          if [ "$erepo" = "$digest_repo" ] && [ "$enum" = "$digest_number" ]; then
            echo "feeding-back: a finding is never merged into the digest itself: $title" >&2
            exit 64
          fi
          if ! state=$(gh issue view "$enum" --repo "$erepo" --json state --jq .state 2> "$err"); then
            echo "REFUSED: could not read $existing: $(cat "$err")" >&2
            exit 2
          fi
          if [ "$state" != OPEN ]; then
            echo "feeding-back: $existing is $state, not open: route the group instead of merging it: $title" >&2
            exit 64
          fi
          body=$scratch/route.body.md
          {
            printf 'A finding restates this issue (%s input(s)): %s\n\n%s\n\n' "$inputs" "$title" "$summary"
            [ -z "$archtext" ] || printf '%s\n' "$archtext"
            printf 'Origin, from the weekly digest %s:\n%s' "$digest" "$cites"
          } > "$body"
          refuse_closing "$(cat "$body")"
          if ! url=$(gh issue comment "$enum" --repo "$erepo" --body-file "$body" 2> "$err"); then
            echo "REFUSED: $existing did not take the comment: $(cat "$err")" >&2
            exit 2
          fi
          result=$(printf '%s\n' "$url" | grep -Eo 'https://github\.com/[^[:space:]]+' | tail -1 || true)
          result=${result:-$existing}
        fi
        ;;
      *)
        echo "feeding-back: decision is none of route, merge, drop: $title" >&2
        exit 64
        ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\n' "$key" "$decision" "$inputs" "$result" "$(printf '%s' "$sources" | tr -d ' ')" >> "$applied"
    echo "feeding-back: $decision ($inputs): $title${result:+ $result}"
  done <<< "$blocks"
  exit 0
fi

if [ "$sub" = reply ]; then
  if [ ! -s "$people" ]; then
    echo "feeding-back: no participants.md; no participant issue to answer"
    exit 0
  fi
  refuse_participant_text "$ledger" "$scratch/intake.md" "$arch" "$people" "$origins"
  pblocks=$(participant_blocks)
  touch "$people_applied"
  n=0
  while IFS=$'\037' read -r ref url kind action labels; do
    [ -n "$ref" ] || continue
    n=$((n + 1))
    printf '%s\n' "$url" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+$' \
      || { echo "feeding-back: participant block $n has no issue URL: $ref" >&2; exit 64; }
    key=$(printf '%s' "$url" | sha256sum | cut -c1-16)
    if grep -q "^$key	" "$people_applied"; then
      echo "feeding-back: already answered: $url"
      continue
    fi
    prepo=$(issue_repo "$url")
    pnum=${url##*/}
    if [ "$prepo" = "$digest_repo" ] && [ "$pnum" = "$digest_number" ]; then
      echo "feeding-back: the digest is not a participant issue: $url" >&2
      exit 64
    fi
    case "$kind" in public | relayed) ;; *) echo "feeding-back: kind is neither public nor relayed: $url" >&2; exit 64 ;; esac
    case "$action" in acknowledge | label | escalate | carry) ;; *) echo "feeding-back: action is none of acknowledge, label, escalate, carry: $url" >&2; exit 64 ;; esac
    if [ "$kind" = relayed ] && { [ "$action" = acknowledge ] || [ "$action" = carry ]; }; then
      echo "feeding-back: nothing is posted on a relayed issue, labels only: $url" >&2
      exit 64
    fi
    want=
    if [ -n "$labels" ]; then
      IFS=, read -ra ls <<< "$labels"
      for l in "${ls[@]}"; do
        l=$(printf '%s' "$l" | tr -d ' ')
        case "$l" in
          needs-info | ready-for-agent | ready-for-human | wontfix | needs-triage) want="$want $l" ;;
          *) echo "feeding-back: label $l is not one a participant issue may take: $url" >&2; exit 64 ;;
        esac
      done
    fi
    [ "$action" != escalate ] || want="$want ready-for-human"
    [ "$action" != carry ] || want=
    if [ "$kind" = public ] && [ "$action" = label ]; then
      echo "feeding-back: a public issue gets the acknowledgement or ready-for-human, not labels alone: $url" >&2
      exit 64
    fi
    if [ "$action" = label ] && [ -z "${want# }" ]; then
      echo "feeding-back: a label action names no label: $url" >&2
      exit 64
    fi
    if ! has=$(gh issue view "$pnum" --repo "$prepo" --json labels --jq '[.labels[].name] | join(",")' 2> "$err"); then
      echo "REFUSED: could not read $url: $(cat "$err")" >&2
      exit 2
    fi
    case ",$has," in *,run-report,*) echo "feeding-back: $url is a run report, not a participant issue"; continue ;; esac
    case ",$has," in *,relayed,*) is_relayed=yes ;; *) is_relayed=no ;; esac
    if [ "$kind" = relayed ] && [ "$is_relayed" != yes ]; then
      echo "feeding-back: $url is listed as relayed but carries no relayed label: $url" >&2
      exit 64
    fi
    if [ "$kind" = public ] && [ "$is_relayed" = yes ]; then
      echo "feeding-back: $url is listed as public but carries the relayed label; a relayed issue gets labels only" >&2
      exit 64
    fi
    for l in $(printf '%s\n' $want | sort -u); do
      if ! gh issue edit "$pnum" --repo "$prepo" --add-label "$l" > /dev/null 2> "$err"; then
        echo "REFUSED: $url did not take the label $l: $(cat "$err")" >&2
        exit 2
      fi
    done
    done_as=$action
    if [ "$action" = acknowledge ]; then
      marker="<!-- spoolway-feeding-back-reply: $run -->"
      # The attendance test: a thread the posting account or the team has commented on is attended,
      # with or without the marker, which older acknowledgements lack and anyone can copy.
      if ! me_login; then
        echo "REFUSED: could not tell which account posts the acknowledgements: $(cat "$err")" >&2
        exit 2
      fi
      if ! seen=$(gh api "repos/$prepo/issues/$pnum/comments" --paginate --jq ".[] | select(.user.login == \"$me\" or (.author_association | $TEAM)) | .html_url" 2> "$err"); then
        echo "REFUSED: could not read the comments of $url: $(cat "$err")" >&2
        exit 2
      fi
      if [ -z "$(printf '%s\n' "$seen" | grep -E '^https://github\.com/' | head -1 || true)" ]; then
        pbody=$scratch/participant.reply.md
        {
          echo "$DISCLAIMER"
          echo
          echo "Thanks for the feedback. It is recorded and a person will read it. This is an automated acknowledgement, not an answer."
          echo "$marker"
        } > "$pbody"
        if ! gh issue comment "$pnum" --repo "$prepo" --body-file "$pbody" > /dev/null 2> "$err"; then
          echo "REFUSED: $url did not take the acknowledgement: $(cat "$err")" >&2
          exit 2
        fi
      else
        done_as=attended
      fi
    fi
    printf '%s\t%s\t%s\n' "$key" "$done_as" "$url" >> "$people_applied"
    echo "feeding-back: $done_as ($kind): $url"
  done <<< "$pblocks"
  write_origins
  exit 0
fi

if [ "$sub" = rotate ]; then
  # The next digest is titled by the ISO week after today's, and starts with "weekly digest" so
  # `findings.sh` finds it. Open first, close second: a failure between them leaves two digests
  # open (`findings.sh` takes the newest), never none.
  today=${FEEDING_BACK_TODAY:-$(date -u +%F)}
  title="Weekly digest $(date -u -d "$today +7 days" +%G-W%V)"
  if ! open=$(gh issue list --repo "$digest_repo" --state open --limit 100 --search "weekly digest in:title sort:created-desc" --json number,title \
    --jq '.[] | select(.title | ascii_downcase | startswith("weekly digest")) | .number' 2> "$err"); then
    echo "REFUSED: could not read $digest_repo to find the open digests: $(cat "$err")" >&2
    exit 2
  fi
  others=$(printf '%s\n' "$open" | grep -E '^[0-9]+$' | grep -vxF "$digest_number" | head -1 || true)
  if [ -n "$others" ]; then
    echo "feeding-back: $digest_repo#$others is already open as the next digest; none opened"
  else
    body=$scratch/rotate.body.md
    {
      echo "The weekly digest of the project. A run's findings are comments here; the weekly Feeding-back batch bound to this issue routes them into triage issues and counts what it did, then opens the next digest and closes this one."
      echo
      echo "Opened by the \`rotate\` step of the batch \`$run\`, which processed the digest \`$digest\`."
    } > "$body"
    refuse_closing "$title"$'\n'"$(cat "$body")"
    if ! url=$(gh issue create --repo "$digest_repo" --title "$title" --body-file "$body" 2> "$err"); then
      echo "REFUSED: $digest_repo did not take the next digest: $(cat "$err")" >&2
      exit 2
    fi
    url=$(printf '%s\n' "$url" | grep -Eo 'https://github\.com/[^[:space:]]+' | tail -1 || true)
    echo "feeding-back: opened the next digest \"$title\" ${url:-}"
  fi
  if ! state=$(gh issue view "$digest_number" --repo "$digest_repo" --json state --jq .state 2> "$err"); then
    echo "REFUSED: could not read the digest $digest: $(cat "$err")" >&2
    exit 2
  fi
  if [ "$state" = OPEN ]; then
    if ! gh issue close "$digest_number" --repo "$digest_repo" --reason completed > /dev/null 2> "$err"; then
      echo "REFUSED: $digest was not closed: $(cat "$err")" >&2
      exit 2
    fi
    echo "feeding-back: closed the processed digest $digest"
  else
    echo "feeding-back: the processed digest $digest is already $state"
  fi
  exit 0
fi

if [ "$sub" = select ]; then
  rm -f "$urgent_reports" "$urgent_digest"
  repo=$(report_repo) || { echo "REFUSED: the run reports' repository is unknown" >&2; exit 2; }
  if ! list=$(open_reports "$repo"); then
    echo "REFUSED: could not list the run reports of $repo: $(err_line)" >&2
    exit 2
  fi
  selected=
  first=yes
  while IFS=$'\t' read -r url labels; do
    [ -n "$url" ] || continue
    urgent=no
    for l in "${URGENT_LABELS[@]}"; do
      case ",$labels," in *",$l,"*) urgent=yes ;; esac
    done
    [ "$urgent" = yes ] || continue
    [ "$first" = yes ] || search_pause
    first=no
    if ! citers=$(origin_citers "$url"); then
      echo "feeding-back: $url was left out: the issues citing it could not be read: $(err_line); tomorrow retries" >&2
      continue
    fi
    [ -z "$citers" ] || continue
    selected="$selected$url"$'\n'
  done <<< "$list"
  if [ -z "$selected" ]; then
    echo "feeding-back: no open run report labelled ${URGENT_LABELS[*]} is cited by no Origin list; nothing to run"
    exit 1
  fi
  if ! open=$(gh issue list --repo "$digest_repo" --state open --limit 100 --search "weekly digest in:title sort:created-desc" --json url,title \
    --jq '.[] | select(.title | ascii_downcase | startswith("weekly digest")) | .url' < /dev/null 2> "$err"); then
    echo "REFUSED: could not read $digest_repo to find the open weekly digest: $(err_line)" >&2
    exit 2
  fi
  open=$(printf '%s\n' "$open" | grep -E '^https://github\.com/' | head -1 || true)
  if [ -z "$open" ]; then
    echo "REFUSED: no weekly digest is open in $digest_repo to comment on; a person opens one, and tomorrow retries" >&2
    exit 2
  fi
  printf '%s' "$selected" > "$urgent_reports"
  printf '%s\n' "$open" > "$urgent_digest"
  echo "feeding-back: selected $(grep -c . "$urgent_reports") urgent run report(s) for the digest $open"
  exit 0
fi

if [ "$sub" = notify ]; then
  posted=$scratch/feeding-back-urgent.$run.url
  marker="<!-- spoolway-feeding-back-urgent: $run -->"
  if [ -s "$posted" ]; then
    echo "feeding-back: the urgent comment is already posted for run $run: $(cat "$posted")"
    exit 0
  fi
  if [ ! -s "$urgent_reports" ] || [ ! -s "$urgent_digest" ]; then
    echo "feeding-back: no urgent.reports or urgent.digest; nothing to report"
    exit 0
  fi
  routed=0 merged=0 dropped=0
  : > "$scratch/urgent.routed"
  if [ -s "$applied" ]; then
    routed=$(awk -F'\t' '$2 == "route" { n += $3 } END { print n + 0 }' "$applied")
    merged=$(awk -F'\t' '$2 == "merge" { n += $3 } END { print n + 0 }' "$applied")
    dropped=$(awk -F'\t' '$2 == "drop" { n += $3 } END { print n + 0 }' "$applied")
    awk -F'\t' '{ n = split($5, a, ","); for (i = 1; i <= n; i++) print a[i] }' "$applied" | sort -u > "$scratch/urgent.routed"
  fi
  selected=$(grep -c . "$urgent_reports")
  unrouted=
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    grep -qxF -- "$u" "$scratch/urgent.routed" || unrouted="$unrouted- Not routed: $u"$'\n'
  done < "$urgent_reports"
  body=$scratch/feeding-back-urgent.body.md
  {
    echo "## Urgent run reports \`$run\`"
    echo
    echo "- Selected: $selected"
    echo "- Routed: $routed"
    echo "- Merged into an existing issue: $merged"
    echo "- Dropped: $dropped"
    echo
    if [ -s "$applied" ]; then
      awk -F'\t' '$2 == "route" && $4 != "-" { print "- Routed: " $4 }' "$applied"
    fi
    if [ -s "$closed" ]; then
      awk -F'\t' '$1 == "dropped" { print "- Closed as not planned, dropped by the batch: " $2 }' "$closed"
    fi
    if [ -n "$unrouted" ]; then
      echo
      echo "Needs a person: the batch did not route these run reports, whether its route step was refused or left them. The next daily batch selects them again while no Origin list cites them."
      echo
      printf '%s' "$unrouted"
    fi
    if [ -s "$notes" ]; then
      echo
      sed 's/^/- Note: /' "$notes"
    fi
    echo "$marker"
  } > "$body"
  refuse_participant_text "$body"
  post_once "$body" "$marker" "$posted" "urgent comment" || exit 0
  echo "feeding-back: reported $selected selected, $routed routed, $merged merged, $dropped dropped${unrouted:+, some not routed} on ${posted_url:-$digest}"
  exit 0
fi

# counts
posted=$scratch/feeding-back.$run.url
marker="<!-- spoolway-feeding-back: $run -->"
if [ -s "$posted" ]; then
  echo "feeding-back: counts already posted for run $run: $(cat "$posted")"
  exit 0
fi

safety_net
carry_participants

routed=0 merged=0 dropped=0
if [ -s "$applied" ]; then
  routed=$(awk -F'\t' '$2 == "route" { n += $3 } END { print n + 0 }' "$applied")
  merged=$(awk -F'\t' '$2 == "merge" { n += $3 } END { print n + 0 }' "$applied")
  dropped=$(awk -F'\t' '$2 == "drop" { n += $3 } END { print n + 0 }' "$applied")
fi
received=$((routed + merged + dropped))
# The intake's own total, when it wrote one, must be the sum of what route decided.
if [ -s "$scratch/intake.md" ]; then
  stated=$(sed -n -E 's/^received:[ \t]*([0-9]+)[ \t]*$/\1/p' "$scratch/intake.md" | head -1)
  if [ -n "$stated" ] && [ "$stated" -ne "$received" ]; then
    echo "feeding-back: intake received $stated inputs and route decided $received: every input is routed, merged or dropped" >&2
    exit 65
  fi
fi

answered=
if [ -s "$people_applied" ]; then
  answered="$(awk -F'\t' '$2 == "acknowledge" { a++ } $2 == "label" { l++ } $2 == "escalate" { e++ } END { if (a + l + e) printf "%d acknowledged, %d labelled, %d left for a person", a, l, e }' "$people_applied")"
fi
body=$scratch/feeding-back.body.md
{
  echo "## Weekly batch \`$run\`"
  echo
  echo "- Received: $received"
  echo "- Routed: $routed"
  echo "- Merged into an existing issue: $merged"
  echo "- Dropped: $dropped"
  [ -z "$answered" ] || echo "- Participant issues answered: $answered"
  echo
  if [ -s "$applied" ]; then
    awk -F'\t' '$2 == "route" && $4 != "-" { print "- Routed: " $4 }' "$applied"
  fi
  if [ -s "$closed" ]; then
    awk -F'\t' '$1 == "safety-net" { print "- Closed as completed, all its targets done: " $2 } $1 == "dropped" { print "- Closed as not planned, dropped by the batch: " $2 } $1 == "participant" { print "- Answered and closed as completed, every mirror done: " $2 }' "$closed"
  fi
  if [ -s "$notes" ]; then
    sed 's/^/- Note: /' "$notes"
  fi
  if [ -s "$carry_lines" ]; then
    echo
    echo "Open participant issues, with their mirrors and their age in weekly batches:"
    echo
    cat "$carry_lines"
    cat "$person_lines"
  fi
  if [ -s "$scratch/merged-since-last.md" ]; then
    echo
    echo "Routed by the last batch and merged since:"
    cat "$scratch/merged-since-last.md"
  fi
  if [ -s "$pulls" ]; then
    echo
    echo "Open pull requests of the project's repositories:"
    echo
    cat "$pulls"
  fi
  echo "$marker"
} > "$body"

refuse_participant_text "$body" "$scratch/merged-since-last.md" "$pulls"
post_once "$body" "$marker" "$posted" counts || exit 0
echo "feeding-back: counted $received received, $routed routed, $merged merged, $dropped dropped on ${posted_url:-$digest}"
