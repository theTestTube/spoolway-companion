# Shared by the command steps of the companion's pipelines, and by the consumer's own scripts.
# Sourced, never run.

# companion_env <key> [<default>]: a consumer setting. The environment variable of that name wins;
# else the last `<key>=<value>` line of `.spoolway/companion.env` at the root of the checkout the
# caller runs in (COMPANION_ENV_FILE names another file). Prints the default, or nothing, when
# neither sets the key; a step that needs the key is then a no-op. A variable that beats another
# value of the file (`same_setting`) is named on standard error with the file, never either value:
# standard output is the value alone.
companion_env() {
  local key=$1 default=${2:-} file value
  case $key in '' | *[!A-Za-z0-9_]* | [0-9]*) echo "companion_env: \`$key\` is no key name" >&2; return 64 ;; esac
  file=${COMPANION_ENV_FILE:-$(git rev-parse --show-toplevel 2> /dev/null || pwd)/.spoolway/companion.env}
  value=$(companion_file_value "$file" "$key")
  if [ -n "${!key:-}" ]; then
    if [ -n "$value" ] && ! same_setting "$value" "${!key}"; then
      echo "companion_env: the environment variable $key wins over another value in $file" >&2
    fi
    printf '%s\n' "${!key}"
    return 0
  fi
  printf '%s\n' "${value:-$default}"
}

# companion_file_value <file> <key>: what the settings file itself sets, or nothing. The file is
# read with grep, never sourced, so it runs nothing: a value is the text after the first `=` of the
# last `<key>=` line, with a trailing carriage return or blank and one pair of surrounding quotes
# taken off.
companion_file_value() {
  local value
  [ -f "$1" ] || return 0
  value=$(grep -E "^$2=" "$1" 2> /dev/null | tail -n 1 | cut -d= -f2-) || true
  value=${value%$'\r'}
  value="${value%"${value##*[![:space:]]}"}"
  case $value in \"*\" | \'*\') value=${value:1:${#value}-2} ;; esac
  printf '%s' "$value"
}

# same_setting <file value> <environment value>: true when they are equal, as written or once a
# leading `$HOME` or `~` of the file's value is expanded: the file is read with no expansion, so a
# path may be written that way. No other variable is expanded.
same_setting() {
  local value=$1
  [ "$value" != "$2" ] || return 0
  [ -n "${HOME:-}" ] || return 1
  case $value in
    '~' | '~/'*) value=$HOME${value#'~'} ;;
    '$HOME' | '$HOME/'*) value=$HOME${value#'$HOME'} ;;
    *) return 1 ;;
  esac
  [ "$value" = "$2" ]
}

# inherited_settings <dir>: the names, one per line, of the environment variables that differ from
# `.spoolway/companion.env` of the checkout <dir> is in: each key the file sets (COMPANION_ENV_FILE
# names another file) whose variable is set, not empty and another value, and each variable whose
# name holds PIN_DRIFT that the tracked file sets otherwise or not at all (the pin-drift hook reads
# the tracked file whatever COMPANION_ENV_FILE says). A key that is no drift variable and lives in
# the environment alone differs from nothing: private values are kept there. COMPANION_ENV_FILE
# itself is listed when it names another file than the tracked one, since it replaces every setting.
inherited_settings() {
  local root file tracked key
  root=$(git -C "$1" rev-parse --show-toplevel 2> /dev/null) || root=$1
  tracked=$root/.spoolway/companion.env
  file=${COMPANION_ENV_FILE:-$tracked}
  {
    if [ "$file" != "$tracked" ] && ! [ "$file" -ef "$tracked" ]; then echo COMPANION_ENV_FILE; fi
    if [ -f "$file" ]; then
      while IFS= read -r key; do
        case $key in *PIN_DRIFT*) continue ;; esac
        if [ -n "${!key:-}" ] && ! same_setting "$(companion_file_value "$file" "$key")" "${!key}"; then echo "$key"; fi
      done < <(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$file")
    fi
    while IFS= read -r key; do
      case $key in
        *PIN_DRIFT*) if [ -n "${!key:-}" ] && ! same_setting "$(companion_file_value "$tracked" "$key")" "${!key}"; then echo "$key"; fi ;;
      esac
    done < <(compgen -e)
  } | sort -u
}

# frontmatter_list <file> <key>: each item of the frontmatter list `key`, one per line, unquoted.
# Both YAML spellings are read:
#   skip_steps: [report, handover]
#   skip_steps:
#     - report
# No file, no key or an empty list prints nothing.
frontmatter_list() {
  local file=$1 key=$2
  [ -n "$file" ] && [ -f "$file" ] || return 0
  awk -v key="$key" '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { exit }
    index($0, key ":") == 1 {
      inlist = 1
      v = substr($0, length(key) + 2); sub(/[ \t]+#.*$/, "", v)
      gsub(/[\[\]"\047\r]/, "", v)
      n = split(v, parts, /[ \t]*,[ \t]*/)
      for (i = 1; i <= n; i++) { gsub(/^[ \t]+|[ \t]+$/, "", parts[i]); if (parts[i] != "") print parts[i] }
      next
    }
    inlist && /^[ \t]*-[ \t]/ {
      v = $0; sub(/^[ \t]*-[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v)
      gsub(/["\047\r]/, "", v); gsub(/^[ \t]+|[ \t]+$/, "", v)
      if (v != "") print v
      next
    }
    { inlist = 0 }
  ' "$file"
}

# frontmatter_list_has <task-file> <key> <item>: succeeds when the task document's frontmatter
# list `key` holds the item. `grep` reads the whole list, so `pipefail` sees no broken pipe.
frontmatter_list_has() { [ -n "$3" ] && frontmatter_list "$1" "$2" | grep -xF -- "$3" > /dev/null; }

# step_skipped <task-file> <step>: succeeds when the step does not apply to the task, by applies.sh,
# the one place that decides it. Kept for the consumer's own scripts, which source this file.
step_skipped() { ! "$(dirname "${BASH_SOURCE[0]}")/applies.sh" "$2" "$1" > /dev/null; }

# on_branch <dir> <branch>: succeeds when the directory is a git checkout on that branch.
on_branch() { [ "$(git -C "$1" rev-parse --abbrev-ref HEAD 2> /dev/null)" = "$2" ]; }

# open_pull_request <checkout> <branch>: the URL of the open pull request on the branch, or
# nothing. `gh` reads the repository from the directory it runs in, so a consumer's extra-*
# scripts can ask it of a worktree in another repository.
open_pull_request() {
  (cd "$1" && gh pr list --head "$2" --state open --json url --jq '.[0].url // empty')
}

# --- The tracker seam ---------------------------------------------------------------------------
# What every step needs to reach the issue tracker, kept here because lib.sh's own `issue_url`,
# `issue_repo` and `run_report_repo` need it, and because a script that reads only the container, a
# state or an item's existence (`materializing-backing.sh`, `materializing-bind.sh`,
# `materializing-drafts.sh`) sources nothing but lib.sh. It is the first half of the tracker module;
# tracker.sh, which sources this file when it is not loaded, is the rest. With `TRACKER_PROVIDER`
# unset (the environment first, then `.spoolway/companion.env`) the tracker is GitHub through
# `gh`; with it set, each function calls the consumer's provider command as the shell seam of
# docs/tracker-slot.md says: `<provider> <operation-id> <args...>`, from the root of the checkout,
# with no stdin. A caller never branches on which. What a function reports besides its status it
# leaves in a global it names (`tracker_error`, `tracker_out`, ...), so a caller calls it plain,
# never inside `$( )`.

tracker_error= tracker_out=
tracker_item_state= tracker_item_reason= tracker_declared= tracker_needed=
tracker_ref_url= tracker_ref_container= tracker_ref_owner= tracker_ref_number=
_tracker_caps=${_tracker_caps-}
_tracker_caps_for=${_tracker_caps_for-}
_tracker_noted=${_tracker_noted-}

# _tracker_call <operation id> <args...>: runs the provider and leaves its stdout in `tracker_out`.
# Returns 0 when the provider did, with `tracker_error` empty and whatever the provider said on
# stderr (a notice) passed on to this process's own stderr: `tracker_error` is what a failure said
# and nothing else, so a caller that reads it after a negative answer never takes a notice for a
# failure. Returns 69 when it does not support the operation, with `tracker_error` naming the
# operation and TRACKER_PROVIDER; 1 when the command cannot run (126, 127) or `jq` is missing, with
# an `ENVIRONMENT:` line; the provider's own status otherwise, with `tracker_error` holding its
# stderr. The provider has no stdin, so it cannot eat the input of a caller's loop.
_tracker_call() {
  local provider root err rc=0 first
  provider=$(companion_env TRACKER_PROVIDER)
  tracker_out= tracker_error=
  if ! command -v jq > /dev/null; then
    tracker_error="ENVIRONMENT: jq is not on PATH; the answers of TRACKER_PROVIDER cannot be read"
    return 1
  fi
  root=$(git rev-parse --show-toplevel 2> /dev/null || pwd)
  err=$(mktemp) || { tracker_error="ENVIRONMENT: a temporary file could not be created"; return 1; }
  tracker_out=$(cd "$root" && bash -c "$provider \"\$@\"" tracker-provider "$@" < /dev/null 2> "$err") || rc=$?
  tracker_error=$(cat "$err")
  rm -f "$err"
  first=${tracker_error%%$'\n'*}
  case $rc in
    0) [ -z "$tracker_error" ] || printf '%s\n' "$tracker_error" >&2
       tracker_error=
       return 0 ;;
    69) tracker_error="TRACKER_PROVIDER does not support the operation \`$1\`${first:+: $first}"; return 69 ;;
    126 | 127) tracker_error="ENVIRONMENT: TRACKER_PROVIDER names a command that cannot run${first:+: $first}"; return 1 ;;
  esac
  [ -n "$tracker_error" ] || tracker_error="TRACKER_PROVIDER failed the operation \`$1\` (exit $rc)"
  return "$rc"
}

# _tracker_note <key> <text>: one line on stderr, once per process for each key.
_tracker_note() {
  case "$_tracker_noted" in *"|$1|"*) return 0 ;; esac
  _tracker_noted="$_tracker_noted|$1|"
  echo "tracker: $2" >&2
}

# _tracker_declare <name>: sets `tracker_declared` to the provider's value of one declaration of
# `capabilities`, read once per process. A declaration it does not make, or an unknown value, is
# the least verified one (`unverified`; `none` for `create-idempotence`). It leaves `tracker_out`
# and `tracker_error` as they were.
_tracker_declare() {
  local name=$1 provider least=unverified saved_out saved_error
  [ "$name" != create-idempotence ] || least=none
  provider=$(companion_env TRACKER_PROVIDER)
  if [ "$_tracker_caps_for" != "$provider" ]; then
    saved_out=$tracker_out saved_error=$tracker_error
    if _tracker_call capabilities && jq -e 'type == "object"' > /dev/null 2>&1 <<< "$tracker_out"; then
      _tracker_caps=$tracker_out
    else
      _tracker_caps='{}'
    fi
    _tracker_caps_for=$provider
    tracker_out=$saved_out tracker_error=$saved_error
  fi
  tracker_declared=$(jq -r --arg n "$name" --arg d "$least" '(.declarations[$n] // $d) | tostring' <<< "$_tracker_caps")
  case "$name:$tracker_declared" in
    body-fidelity:exact | body-fidelity:normalised | marker-survival:verified | citation-discovery:verified \
      | author-association:verified | state-mapping:verified | create-idempotence:keyed | create-idempotence:search-first) ;;
    *) tracker_declared=$least ;;
  esac
}

# _tracker_abs <path>: the path as an absolute one, since the provider does not run in the caller's
# directory.
_tracker_abs() { case $1 in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac; }

# _tracker_ref <issue> <repo>: sets `_tracker_ref_text` to the reference of an issue the way a
# caller names it: a URL as it is, a bare number with its repository as `<repo>#<number>`. Fails,
# with `tracker_error`, for a bare number with no repository: it names no item.
_tracker_ref() {
  case $1 in
    '' | *[!0-9]*) _tracker_ref_text=$1 ;;
    *)
      if [ -z "$2" ]; then
        tracker_error="the issue \`$1\` names no item without its repository"
        return 1
      fi
      _tracker_ref_text=$2#$1 ;;
  esac
}

# tracker_require <tool>...: succeeds when the tools the tracker needs for a step are on PATH.
# `gh` is asked of a tracker that is GitHub only: with a provider it is the provider's business,
# and `jq`, which reads the provider's answers, is asked instead. On failure sets `tracker_needed`
# to the tools it asked for, joined by " and ".
tracker_require() {
  local tool provider need=' '
  provider=$(companion_env TRACKER_PROVIDER)
  for tool in "$@"; do
    [ -z "$provider" ] || [ "$tool" != gh ] || continue
    case "$need" in *" $tool "*) ;; *) need="$need$tool " ;; esac
  done
  if [ -n "$provider" ]; then
    case "$need" in *" jq "*) ;; *) need="${need}jq " ;; esac
  fi
  need=${need# }
  need=${need% }
  tracker_needed=${need// / and }
  for tool in $need; do
    command -v "$tool" > /dev/null || return 1
  done
}

# tracker_parse_ref <text>: reads a reference to an item. Returns 0 when it is one, setting
# `tracker_ref_url` (its canonical URL), `tracker_ref_container`, `tracker_ref_owner` and
# `tracker_ref_number`; 1 when it is not, all four empty; 2 when a provider could not answer, with
# `tracker_error`. Syntactic: it needs no network. For GitHub a reference is the URL of an issue or
# `<owner>/<repo>#<number>`; a provider's `parse-ref` says what it is for another tracker. It sets
# globals, so a caller calls it plain, not inside `$( )`.
tracker_parse_ref() {
  tracker_ref_url= tracker_ref_container= tracker_ref_owner= tracker_ref_number= tracker_error=
  local valid
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call parse-ref "$1" || return 2
    valid=$(jq -r '.valid' <<< "$tracker_out" 2> /dev/null) || valid=
    [ "$valid" = true ] || [ "$valid" = false ] || { tracker_error="TRACKER_PROVIDER answered \`parse-ref\` with no \`valid\`"; return 2; }
    [ "$valid" = true ] || return 1
    tracker_ref_url=$(jq -r '.url // empty' <<< "$tracker_out")
    tracker_ref_container=$(jq -r '.container // empty' <<< "$tracker_out")
    tracker_ref_owner=$(jq -r '.owner // empty' <<< "$tracker_out")
    tracker_ref_number=$(jq -r '.number // empty' <<< "$tracker_out")
    if [ -z "$tracker_ref_url" ] || [ -z "$tracker_ref_number" ]; then
      tracker_ref_url= tracker_ref_container= tracker_ref_owner= tracker_ref_number=
      tracker_error="TRACKER_PROVIDER answered \`parse-ref\` as valid without a url and a number"
      return 2
    fi
    return 0
  fi
  if [[ $1 =~ ^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/issues/([0-9]+)$ ]]; then
    tracker_ref_url=$1
  elif [[ $1 =~ ^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)$ ]]; then
    tracker_ref_url=https://github.com/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/issues/${BASH_REMATCH[3]}
  else
    return 1
  fi
  tracker_ref_owner=${BASH_REMATCH[1]}
  tracker_ref_container=${BASH_REMATCH[1]}/${BASH_REMATCH[2]}
  tracker_ref_number=${BASH_REMATCH[3]}
}

# tracker_resolve_container <dir>: prints the container of the run, the repository the checkout
# <dir> names for GitHub (`gh` reads it from <dir>) and whatever the provider's `resolve-container`
# answers for another tracker. Fails with nothing on stdout when it cannot be told; what `gh` or the
# provider said is on stderr, so a caller that shows it redirects stderr itself, and a caller in
# `$( )` still sees it.
tracker_resolve_container() {
  local out dir
  tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    dir=$(cd "$1" 2> /dev/null && pwd) || { echo "no such directory: $1" >&2; return 1; }
    _tracker_call resolve-container "$dir" || { printf '%s\n' "$tracker_error" >&2; return 1; }
    out=$(jq -r '.container // empty' <<< "$tracker_out" 2> /dev/null) || out=
    if [ -z "$out" ]; then
      tracker_error="TRACKER_PROVIDER answered \`resolve-container\` with no container"
      printf '%s\n' "$tracker_error" >&2
      return 1
    fi
    printf '%s\n' "$out"
    return 0
  fi
  out=$(cd "$1" && gh repo view --json nameWithOwner --jq .nameWithOwner) && [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# tracker_project_name <container> <dir>: how the project's repository is named in a `repos` list.
# For GitHub the repository's own name, the last part of its container. A provider's container
# names no repository (an Azure DevOps project is not one), so the name is the checkout's: that of
# its `origin` remote, else its directory's.
tracker_project_name() {
  local url name
  if [ -z "$(companion_env TRACKER_PROVIDER)" ]; then
    printf '%s\n' "${1##*/}"
    return 0
  fi
  url=$(git -C "$2" remote get-url origin 2> /dev/null || true)
  name=${url%/}
  name=${name##*/}
  name=${name##*:}
  name=${name%.git}
  [ -n "$name" ] || name=$(basename "$(git -C "$2" rev-parse --show-toplevel 2> /dev/null || (cd "$2" && pwd))")
  printf '%s\n' "$name"
}

# tracker_read_state <ref> [<jq filter> [<repo>]]: the state of an item. Returns 0, setting
# `tracker_item_state` (`OPEN` or `CLOSED`; empty when `gh` answered none) and `tracker_item_reason`
# (`COMPLETED`, `NOT_PLANNED`, `REOPENED` or empty); 1, with `tracker_error`, when it cannot be read
# or a provider's state is neither of the two values. The filter is `gh`'s and the default is
# `.state // empty`; a provider's answer is not filtered. A bare number is named by its <repo>.
tracker_read_state() {
  local filter="${2:-.state // empty}" out err
  tracker_item_state= tracker_item_reason= tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_ref "$1" "${3:-}" || return 1
    _tracker_call read-state "$_tracker_ref_text" || return 1
    out=$(jq -r '.state // ""' <<< "$tracker_out" 2> /dev/null) || out=
    case $out in
      OPEN | CLOSED) ;;
      *) tracker_error="TRACKER_PROVIDER answered \`read-state\` with the state \`$out\`, neither OPEN nor CLOSED"; return 1 ;;
    esac
    tracker_item_state=$out
    tracker_item_reason=$(jq -r '.stateReason // ""' <<< "$tracker_out" 2> /dev/null || true)
    _tracker_declare state-mapping
    [ "$tracker_declared" = verified ] \
      || _tracker_note state-mapping "state-mapping of TRACKER_PROVIDER is $tracker_declared: a missing reason reads as closed without one, never as completed"
    return 0
  fi
  err=$(mktemp)
  if ! out=$(gh issue view "$1" ${3:+--repo "$3"} --json state --jq "$filter" < /dev/null 2> "$err"); then
    tracker_error=$(cat "$err")
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tracker_item_state=$out
}

# tracker_item_exists <container> <number>: 0 when the tracker answers for the item, 1 when it does
# not. With a provider, 2 when the provider failed (`tracker_error` says why): a failure is not an
# answer that the item is absent. Without one, `gh` cannot tell the two apart and every failure is 1.
tracker_item_exists() {
  tracker_error=
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    _tracker_call item-exists "$1#$2" || return 2
    case $(jq -r '.exists' <<< "$tracker_out" 2> /dev/null) in
      true) return 0 ;;
      false) return 1 ;;
    esac
    tracker_error="TRACKER_PROVIDER answered item-exists with no true or false"
    return 2
  fi
  gh issue view "$2" -R "$1" --json number --jq .number > /dev/null 2>&1
}

# run_report_repo: the container a run report is filed in and read from, `owner/repo` for GitHub.
# `RUN_REPORT_REPO` when set, in the environment or in `.spoolway/companion.env`, else the run's
# own, resolved at run time through the tracker module (`tracker_resolve_container`): `gh` reads it
# from the directory it runs in, `SPOOLWAY_REPO` when the run names one, and a provider says its
# own. No repository is named here. When it resolves to nothing it says so on stderr and fails, so a
# caller never files or reads under an empty name.
run_report_repo() {
  local repo
  repo=$(companion_env RUN_REPORT_REPO)
  if [ -n "$repo" ]; then echo "$repo"; return; fi
  repo=$(tracker_resolve_container "${SPOOLWAY_REPO:-.}") && [ -n "$repo" ] || {
    echo "run_report_repo: cannot tell which repository the run reports to: set RUN_REPORT_REPO or run inside a checkout the tracker can read" >&2
    return 1
  }
  echo "$repo"
}

# task_base <task-file>: the branch the task's pull requests open against, `develop` when unsaid.
task_base() {
  local base=
  [ -n "$1" ] && [ -f "$1" ] && base=$(frontmatter_value "$1" base)
  echo "${base:-develop}"
}

# task_starts_from <task-file>: the branch the task was cut from, the key spoolway writes into the
# task document when it cuts the worktree. 0.12.0 writes `starts_from`; the older `cut_from`
# spelling is still read, since 0.12.0 still accepts the alias but writes the new name.
task_starts_from() {
  local file=$1 from=
  [ -n "$file" ] && [ -f "$file" ] || return 0
  from=$(frontmatter_value "$file" starts_from) || return $?
  if [ -z "$from" ]; then from=$(frontmatter_value "$file" cut_from) || return $?; fi
  [ -n "$from" ] && echo "$from"
  return 0
}

# task_origin_base <task-file>: the branch whose `origin/` ref a task's pull request is merged
# with when it conflicts: the branch the task was cut from (`starts_from`), else its `base`. The
# `merge` step classifies a conflict against this ref and the `pin` step merges it, so the two
# read it here and nowhere else.
task_origin_base() {
  local from
  from=$(task_starts_from "$1") || return $?
  echo "${from:-$(task_base "$1")}"
}

# task_unchanged <root> <task-file>: succeeds when the task's worktree holds nothing to open a
# pull request for: nothing uncommitted and no difference from the branch the task was cut from.
# `spoolway stack` fails on exactly that, which is how a task that changed only its extra
# repositories reaches `handover`.
task_unchanged() {
  local root=$1 from= ref
  [ -n "$2" ] && [ -f "$2" ] && from=$(task_starts_from "$2")
  from=${from:-$(task_base "$2")}
  [ -z "$(git -C "$root" status --porcelain)" ] || return 1
  for ref in "refs/heads/$from" "refs/remotes/origin/$from"; do
    if git -C "$root" rev-parse -q --verify "$ref" > /dev/null; then
      git -C "$root" diff --quiet "$ref...HEAD"
      return
    fi
  done
  return 1
}

# frontmatter_value <file> <key>: one frontmatter value as a YAML reader gives it; nothing for a
# missing key. A plain value is read as written. A single-quoted one loses its quotes and each
# doubled apostrophe is one: spoolway writes a title with an apostrophe so. A double-quoted
# one has `\"`, `\\`, `\/` and `\t` undone; any other escape, an unclosed quote or text after the
# closing quote is refused on stderr, with nothing printed and a failing status.
frontmatter_value() {
  awk -v key="$2" -v file="$1" '
    function refuse(why) { printf "frontmatter_value: %s: `%s:` %s\n", file, key, why > "/dev/stderr"; exit 1 }
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { exit }
    index($0, key ":") == 1 {
      v = substr($0, length(key) + 2)
      sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v)
      q = substr(v, 1, 1)
      if (q != "\047" && q != "\"") { print v; exit }
      out = ""; n = length(v); closed = 0
      for (i = 2; i <= n; i++) {
        c = substr(v, i, 1)
        if (c == q) {
          if (q == "\047" && substr(v, i + 1, 1) == "\047") { out = out c; i++; continue }
          closed = 1; break
        }
        if (q == "\"" && c == "\\") {
          i++; e = substr(v, i, 1)
          if (e == "\"" || e == "\\" || e == "/") out = out e
          else if (e == "t") out = out "\t"
          else refuse("holds the escape \\" e ", which this reader does not undo: write the value single-quoted")
          continue
        }
        out = out c
      }
      if (!closed) refuse("opens a quote it never closes")
      if (substr(v, i + 1) !~ /^([ \t]+#.*)?$/) refuse("has text after its closing quote")
      print out
      exit
    }
  ' "$1"
}

# conventional_title <title>: succeeds for a Conventional Commits 1.0.0 line (a listed type, an optional scope, an optional `!`, a lowercase sentence, 128 characters at
# most) with no AI attribution wording; a title may still name `CLAUDE.md` or `.claude/`. On failure prints the reason and fails.
conventional_title() {
  local title=$1
  if [ "${#title}" -gt 128 ]; then echo "longer than 128 characters"; return 1; fi
  if ! printf '%s\n' "$title" | grep -Eq '^(feat|fix|docs|refactor|perf|test|build|ci|chore)(\([^()[:space:]]+\))?!?: [^[:space:][:upper:]]'; then
    echo "not \`type(scope): lowercase sentence\` with a type of feat, fix, docs, refactor, perf, test, build, ci or chore"
    return 1
  fi
  if printf '%s\n' "$title" | grep -Eiq 'co-authored|generated (with|by)|(written|made|authored|built) by (claude|an? ai)|🤖'; then
    echo "carries AI attribution"
    return 1
  fi
}

# strip_ai_trailer: stdin to stdout without trailing blank lines and without a last line that is
# a `Co-Authored-By:` trailer naming Claude, which is what `spoolway stack` appends.
strip_ai_trailer() {
  awk '
    { line[NR] = $0 }
    END {
      n = NR
      while (n > 0 && line[n] ~ /^[ \t\r]*$/) n--
      if (n > 0 && tolower(line[n]) ~ /^co-authored-by:.*claude/) n--
      while (n > 0 && line[n] ~ /^[ \t\r]*$/) n--
      for (i = 1; i <= n; i++) print line[i]
    }
  '
}

# closing_keywords <file>: prints each line of the task document's body that GitHub would read as
# a closing reference, and succeeds when there is one. GitHub's keywords are close, closes,
# closed, fix, fixes, fixed, resolve, resolves and resolved, with an optional colon, then an issue
# as `#N`, `owner/repo#N` or a URL. A negated sentence ("does not close #N") closes all the same,
# and the pull request body is the task body, so lane notes are scanned too.
closing_keywords() {
  awk '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) body = 1; next }
    !body && /^---[ \t\r]*$/ { body = 1; next }
    body { print }
  ' "$1" | grep -Ei '(^|[^[:alnum:]_])(close[sd]?|fix(e[sd])?|resolve[sd]?):?[[:space:]]+(([[:alnum:]_.-]+/[[:alnum:]_.-]+)?#[0-9]+|https://github\.com/[^[:space:]]+/(issues|pull)/[0-9]+)'
}

# frontmatter_has_key <file> <key>: succeeds when the frontmatter sets the key, whatever its value.
frontmatter_has_key() {
  awk -v key="$2" '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit 1; next }
    /^---[ \t\r]*$/ { exit !hit }
    index($0, key ":") == 1 { hit = 1 }
    END { exit !hit }
  ' "$1"
}

# lane_root [<dir>]: the worktree root of the lane that runs in <dir>, when it sits in a worktree
# named `<home>/worktrees/task-<id>`. Nothing when it does not: a command step runs in the main
# checkout, and a person's session in the project's own tree, and neither is a lane.
lane_root() {
  local dir=${1:-$PWD} root
  root=$(git -C "$dir" rev-parse --show-toplevel 2> /dev/null) || root=$dir
  case $root in */worktrees/task-*) printf '%s\n' "$root" ;; *) return 1 ;; esac
}

# lane_id [<dir>]: the task id the lane worktree in <dir> names, `task-<id>` without the prefix.
lane_id() {
  local root
  root=$(lane_root "${1:-$PWD}") || return 1
  printf '%s\n' "${root##*/task-}"
}

# lane_task_file [<dir>]: the task file of the lane worktree in <dir>, `queue/<id>.md` in its
# home, or `archive/<id>.md` once the task is archived. Nothing when neither exists.
lane_task_file() {
  local root home id file
  root=$(lane_root "${1:-$PWD}") || return 1
  home=$(dirname "$(dirname "$root")")
  id=${root##*/}; id=${id#task-}
  file=$home/queue/$id.md
  [ -f "$file" ] || file=$home/archive/$id.md
  [ -f "$file" ] || return 1
  printf '%s\n' "$file"
}

# lane_env [<dir>]: the lane's own environment, inferred from the worktree path when spoolway did
# not hand it over — a lane resumed after a dispatcher restart, a reboot or a usage-limit stop.
# <dir> defaults to the current directory. Prints `export` lines for SPOOLWAY_TASK,
# SPOOLWAY_TASK_FILE, SPOOLWAY_SCRATCH, SPOOLWAY_WORKTREE and SPOOLWAY_REPO, so a caller sets them
# with `eval "$(lane_env)"`. Prints nothing and fails when <dir> is not a lane worktree or the
# task file is missing. A value already set wins.
lane_env() {
  local root home id task_file repo
  root=$(lane_root "${1:-$PWD}") || return 1
  home=$(dirname "$(dirname "$root")")
  id=${root##*/}; id=${id#task-}
  task_file=$home/queue/$id.md
  [ -f "$task_file" ] || task_file=$home/archive/$id.md
  [ -f "$task_file" ] || return 1
  repo=$(sed -n 's/^root[[:space:]]*=[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$home/project.toml" 2> /dev/null | tail -n 1)
  repo=${repo:-${SPOOLWAY_REPO:-}}
  printf 'export SPOOLWAY_TASK=%q\n' "${SPOOLWAY_TASK:-$id}"
  printf 'export SPOOLWAY_TASK_FILE=%q\n' "${SPOOLWAY_TASK_FILE:-$task_file}"
  printf 'export SPOOLWAY_SCRATCH=%q\n' "${SPOOLWAY_SCRATCH:-$home/scratch/$id}"
  printf 'export SPOOLWAY_WORKTREE=%q\n' "${SPOOLWAY_WORKTREE:-$root}"
  [ -n "$repo" ] && printf 'export SPOOLWAY_REPO=%q\n' "$repo"
  return 0
}

# lane_scratch [<dir>]: the task's scratch space, inferred from the worktree path in <dir>.
lane_scratch() {
  local root home id
  root=$(lane_root "${1:-$PWD}") || return 1
  home=$(dirname "$(dirname "$root")")
  id=${root##*/}; id=${id#task-}
  printf '%s\n' "$home/scratch/$id"
}

# require_scratch: the task's scratch space, or a loud failure. A caller that writes under
# `$SPOOLWAY_SCRATCH` runs this first: an empty value used to resolve to `/`.
require_scratch() {
  if [ -z "${SPOOLWAY_SCRATCH:-}" ]; then
    echo "require_scratch: SPOOLWAY_SCRATCH is empty; restore the lane environment with \`eval \"\$(scripts/spoolway/lane-env.sh)\"\` before writing to the scratch space" >&2
    return 1
  fi
  printf '%s\n' "$SPOOLWAY_SCRATCH"
}

# task_scratch <task-file>: the task's scratch space, `scratch/<id>` in the project's home, where
# the task file sits one level in (`queue/<id>.md`). A lane is handed the same directory as
# SPOOLWAY_SCRATCH and a command step is handed nothing, so a script a lane runs takes the lane's
# and a command step derives it from the task file. Fails loudly when neither names one, so a
# caller never writes under an empty path.
task_scratch() {
  local home id
  if [ -n "${SPOOLWAY_SCRATCH:-}" ]; then echo "$SPOOLWAY_SCRATCH"; return; fi
  if [ -z "${1:-}" ] || [ ! -f "$1" ]; then
    echo "task_scratch: no task file and SPOOLWAY_SCRATCH is empty" >&2
    return 1
  fi
  home=$(cd "$(dirname "$1")/.." && pwd)
  id=${SPOOLWAY_TASK:-$(frontmatter_value "$1" id)}
  if [ -z "$id" ]; then
    echo "task_scratch: the task file names no id and SPOOLWAY_TASK is empty" >&2
    return 1
  fi
  echo "$home/scratch/$id"
}

# issue_url <text>: succeeds when the text is the URL of one issue and nothing else: a GitHub issue
# for GitHub, an item of the tracker a provider serves (`TRACKER_PROVIDER`) when one is set, which
# says so by its canonical URL being the text.
issue_url() {
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    tracker_parse_ref "$1" || { [ "$?" != 2 ] || printf '%s\n' "$tracker_error" >&2; return 1; }
    [ "$tracker_ref_url" = "$1" ]
    return
  fi
  printf '%s\n' "$1" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+$'
}

# issue_repo <issue-url>: its container, `owner/repo` for GitHub. Nothing and a failure when a
# provider does not take the text for an item.
issue_repo() {
  if [ -n "$(companion_env TRACKER_PROVIDER)" ]; then
    tracker_parse_ref "$1" || { [ "$?" != 2 ] || printf '%s\n' "$tracker_error" >&2; return 1; }
    printf '%s\n' "$tracker_ref_container"
    return
  fi
  printf '%s\n' "$1" | sed -E 's#^https://github\.com/([^/]+/[^/]+)/issues/[0-9]+$#\1#'
}

# branch_base <root> <task-file>: the commit the task's branch left its base at. Candidates
# are the `base_commit` spoolway writes into the task document when it cuts the worktree, while it
# is behind HEAD, and the merge base with the branch the task was cut from (`starts_from`, else
# `cut_from`, else `base`, else `develop`), by the same two refs as `task_unchanged`. The nearest to
# HEAD wins: a base merged into the branch since the cut moves it forward. Nothing and a failure
# when none resolves.
branch_base() {
  local root=$1 from= ref commit= candidate best= count fewest=
  local -a candidates=()
  [ -n "$2" ] && [ -f "$2" ] && commit=$(frontmatter_value "$2" base_commit)
  if [ -n "$commit" ] && git -C "$root" merge-base --is-ancestor "$commit" HEAD 2> /dev/null; then
    candidates+=("$(git -C "$root" rev-parse "$commit^{commit}")")
  fi
  [ -n "$2" ] && [ -f "$2" ] && from=$(task_starts_from "$2")
  from=${from:-$(task_base "$2")}
  for ref in "refs/heads/$from" "refs/remotes/origin/$from"; do
    if git -C "$root" rev-parse -q --verify "$ref" > /dev/null; then
      candidate=$(git -C "$root" merge-base "$ref" HEAD) && candidates+=("$candidate")
    fi
  done
  # The nearest one: a base merged into the branch since it was cut moves the base forward.
  for candidate in "${candidates[@]}"; do
    count=$(git -C "$root" rev-list --count "$candidate..HEAD")
    if [ -z "$fewest" ] || [ "$count" -lt "$fewest" ]; then fewest=$count best=$candidate; fi
  done
  [ -n "$best" ] && echo "$best"
}

# merge_conflicts <root> <ref>: tries to merge <ref> into the checkout's HEAD without touching the
# worktree. If it conflicts, sets `conflict_tree` to the tree git would write and `conflict_files`
# to the conflicted paths, and returns 0. Returns 1 when the merge is clean. Returns 2, with an
# ENVIRONMENT line, when git cannot run the merge at all.
merge_conflicts() {
  local root=$1 ref=$2 out rc
  conflict_tree= conflict_files=()
  out=$(git -C "$root" merge-tree --write-tree --name-only HEAD "$ref" 2> /dev/null) && rc=0 || rc=$?
  case $rc in
    0) return 1 ;;
    1) ;;
    *) echo "ENVIRONMENT: git merge-tree could not merge $ref into HEAD (exit $rc)" >&2; return 2 ;;
  esac
  conflict_tree=$(printf '%s\n' "$out" | head -n 1)
  mapfile -t conflict_files < <(printf '%s\n' "$out" | tail -n +2 | awk 'NF == 0 { exit } { print }')
  return 0
}

# conflict_hunks_are_pins: stdin is a file with git conflict markers; succeeds when each conflict
# hunk's two sides are equal once the `verified_commit:` and `verified:` lines are taken out, so the
# only lines the two sides disagree on are pin lines.
conflict_hunks_are_pins() {
  awk '
    function pin(line) { return line ~ /^verified_commit:/ || line ~ /^verified:/ }
    /^<<<<<<</ { ours = ""; theirs = ""; in_ours = 1; in_theirs = 0; next }
    in_ours && /^=======$/ { in_ours = 0; in_theirs = 1; next }
    in_theirs && /^>>>>>>>/ { if (ours != theirs) bad = 1; in_theirs = 0; next }
    in_ours { if (!pin($0)) ours = ours $0 "\n"; next }
    in_theirs { if (!pin($0)) theirs = theirs $0 "\n"; next }
    END { exit bad }
  '
}

# conflicts_only_pins <root> <tree> <ref> <path>...: succeeds when every conflicted path is a page
# (one `.md` directly under PAGES_DIR) that exists on both sides and every one of its conflict
# hunks differs only in the `verified_commit:` and `verified:` frontmatter lines. It is how a
# conflict is told apart from one a person has to resolve.
conflicts_only_pins() {
  local root=$1 tree=$2 ref=$3; shift 3
  local pages_dir rest path
  pages_dir=$(companion_env PAGES_DIR)
  pages_dir=${pages_dir#./}
  pages_dir=${pages_dir%/}
  [ -n "$pages_dir" ] || return 1
  [ $# -gt 0 ] || return 1
  for path in "$@"; do
    rest=${path#"$pages_dir"/}
    [ "$rest" != "$path" ] || return 1
    case $rest in */* | "") return 1 ;; *.md) ;; *) return 1 ;; esac
    git -C "$root" cat-file -e "HEAD:$path" 2> /dev/null || return 1
    git -C "$root" cat-file -e "$ref:$path" 2> /dev/null || return 1
    git -C "$root" show "$tree:$path" 2> /dev/null | conflict_hunks_are_pins || return 1
  done
  return 0
}

# no_arguments <step> [<argument>...]: for a command step's script that defines no argument
# Exits 64 on any: `--help` handed to one of these used to run the step.
no_arguments() {
  local step=$1
  shift
  [ $# -eq 0 ] && return 0
  echo "$step: this script takes no argument, and \`$1\` was given. Nothing was done" >&2
  exit 64
}

# own_step <step>[|<step>...] [<mode>]: a command step's script runs inside its own step and
# nowhere else. More than one step may share a script, written `pin|repin`: the first is the name
# the refusal speaks, and the task may be on any of them. Exits 64 unless the task document's
# `stage:` is one of them. The stage is read from the file, never from SPOOLWAY_STEP: a lane is
# handed that variable too, with its own step in it. Called after the arguments are read and
# before anything is written. `mode` names a mode of the script that only one step may run, for
# the message.
own_step() {
  local steps=$1 what=${2:+ $2} task_file=${SPOOLWAY_TASK_FILE:-} stage name
  if [ -z "$task_file" ] || [ ! -f "$task_file" ]; then
    echo "${steps%%|*}: SPOOLWAY_TASK_FILE names no task file" >&2
    exit 64
  fi
  stage=$(frontmatter_value "$task_file" stage)
  case "|$steps|" in
    *"|${stage}|"*) [ -n "$stage" ] && return 0 ;;
  esac
  name=${steps%%|*}
  echo "$name: \`$(basename "$0")$what\` is the \`${steps//|/ or }\` step and the task is on \`${stage:-no stage}\`. Only the dispatcher runs a step's script, when the task reaches the step: nothing was done. A lane never runs it; a person brings a stopped task back with \`spoolway resume <task> --stage $name\`" >&2
  exit 64
}

# check_target <label> <dir> <url>: sets `state` to green, red, pending, none, conflicting, stale,
# closed or draft, and `detail` to the lines naming the checks behind it (stale: the two commits;
# closed and draft: the pull request's own state). Sets `target_head` to the head read. The verdict
# reads `mergeable`/`mergeStateStatus` and `state`/`isDraft` beside the checks: CONFLICTING is its own
# state, an UNKNOWN mergeability is pending even when every check is green, and a pull request that
# is merged or closed, or still a draft, is never read as green. closed and draft are read before
# the checks, right after stale, so a draft whose checks are still running reads draft, not pending. stale means the pull request's head
# is not the commit <dir> is on, so its checks are not those of this work and are not read. The
# `ci` step waits only on pending, none and stale, and fails at once on the rest (red, conflicting,
# closed, draft); the `merge` step waits only on pending and stale, and blocks on the rest. A fourth argument, a branch, reads the local head from that
# branch's ref in <dir> instead of from <dir>'s HEAD, for a pull request whose worktree is gone or
# was never here: a branch with no local ref has nothing to compare, so it is never stale.
check_target() {
  local dir=$2 url=$3 branch=${4:-} info json head local_head mergeable merge_state pr_state is_draft
  if [ -n "$branch" ]; then
    local_head=$(git -C "$dir" rev-parse -q --verify "refs/heads/$branch" 2> /dev/null || true)
  else
    local_head=$(git -C "$dir" rev-parse HEAD 2> /dev/null || true)
  fi
  info=$(cd "$dir" && gh pr view "$url" --json headRefOid,mergeable,mergeStateStatus,state,isDraft 2> /dev/null || true)
  head=$(printf '%s' "$info" | jq -r '.headRefOid // empty' 2> /dev/null || true)
  mergeable=$(printf '%s' "$info" | jq -r '.mergeable // empty' 2> /dev/null || true)
  merge_state=$(printf '%s' "$info" | jq -r '.mergeStateStatus // empty' 2> /dev/null || true)
  pr_state=$(printf '%s' "$info" | jq -r '.state // empty' 2> /dev/null || true)
  is_draft=$(printf '%s' "$info" | jq -r '.isDraft // empty' 2> /dev/null || true)
  target_head=$head
  if [ -n "$branch" ] && [ -z "$local_head" ]; then local_head=$head; fi
  if [ "$head" != "$local_head" ]; then
    state=stale detail="  pull request head ${head:-unknown}, worktree ${local_head:-unknown}"
    return
  fi
  if [ -n "$pr_state" ] && [ "$pr_state" != OPEN ]; then
    state=closed detail="  the pull request is ${pr_state}"
    return
  fi
  if [ "$is_draft" = true ]; then
    state=draft detail="  the pull request is a draft"
    return
  fi
  if [ "$mergeable" = CONFLICTING ] || [ "$merge_state" = DIRTY ]; then
    state=conflicting detail=
    return
  fi
  json=$(cd "$dir" && gh pr checks "$url" --json name,bucket,link 2> /dev/null || true)
  if ! printf '%s' "$json" | jq -e 'type == "array" and length > 0' > /dev/null 2>&1; then
    state=none detail=
    return
  fi
  detail=$(printf '%s' "$json" | jq -r '.[] | select(.bucket == "fail" or .bucket == "cancel") | "  \(.name) (\(.bucket)): \(.link)"')
  if [ -n "$detail" ]; then state=red; return; fi
  detail=$(printf '%s' "$json" | jq -r '.[] | select(.bucket != "pass" and .bucket != "skipping") | "  \(.name) (\(.bucket)): \(.link)"')
  if [ -n "$detail" ]; then state=pending; return; fi
  if [ -z "$mergeable" ] || [ "$mergeable" = UNKNOWN ]; then
    state=pending detail="  mergeability is UNKNOWN; GitHub has not finished computing it"
    return
  fi
  state=green detail=
}

# pr_url <text>: succeeds when the text is the URL of one GitHub pull request and nothing else.
pr_url() {
  printf '%s\n' "$1" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[0-9]+$'
}

# pr_repo <pull-request-url>: its `owner/repo`.
pr_repo() { printf '%s\n' "$1" | sed -E 's#^https://github\.com/([^/]+/[^/]+)/pull/[0-9]+$#\1#'; }

# pr_number <pull-request-url>: its number.
pr_number() { printf '%s\n' "$1" | sed -E 's#^https://github\.com/[^/]+/[^/]+/pull/([0-9]+)$#\1#'; }
