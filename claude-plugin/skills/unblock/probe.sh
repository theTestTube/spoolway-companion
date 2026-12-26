#!/usr/bin/env bash
# What the unblock skill cannot get from another script: the pin-drift variables of the processes a
# lane inherits from, and whether the dispatcher predates a change to what it runs. Read-only.
#
#   probe.sh <project root> [<dispatcher pid>]
#
# Prints one JSON object:
#
#   environment  own, dispatcher and session_managers[] (`herdr server`, `tmux: server`): {pid,
#                state, variables}. state is `read`, `not running` or `unreadable`; variables holds
#                the two names below, null when unset, and is null unless state is `read`.
#   dispatcher   running, started, loaded (its start, or a later write of dispatch-pipelines.json),
#                last_change ({file, time}: the newest pipeline, config.toml or override),
#                removed (pipeline files the running dispatcher loaded that no layer holds now),
#                started_before_change, loaded_before_change (null: could not be told; a removed
#                file makes both true)
#
# A removal has no time, so it is told from the `sources` of dispatch-pipelines.json. A removed
# override file or config.toml is not detected.
#
# Only those two names leave an environment: every other variable can hold a secret.
# A process's /proc environment is the one it started with.
# Exit 0: read. Exit 1: `spoolway config path` did not answer. Exit 2: usage, or no `jq`.
set -euo pipefail

names=(SPOOLWAY_COMPANION_WIKI_PIN_DRIFT_BLOCK PIN_DRIFT_PROTECTED)

[ $# -ge 1 ] && [ $# -le 2 ] && [ -d "$1" ] || { echo 'usage: probe.sh <project root> [<dispatcher pid>]' >&2; exit 2; }
command -v jq > /dev/null || { echo 'probe: jq is not on PATH' >&2; exit 2; }
root=$1 pid=${2:-}
[[ $pid =~ ^[0-9]*$ ]] || { echo "probe: not a pid: $pid" >&2; exit 2; }

# environment <pid>: {pid, state, variables}. Entries are read one NUL at a time: a value may hold
# a newline followed by what looks like another variable.
environment() {
  local p=$1 entry name state=read vars='{}'
  local -A found=()
  if [ -z "$p" ] || [ ! -d "/proc/$p" ]; then
    state='not running'
  elif ! { exec 3< "/proc/$p/environ"; } 2> /dev/null; then
    state=unreadable
  else
    while IFS= read -r -d '' entry <&3; do
      for name in "${names[@]}"; do
        [[ $entry != "$name="* ]] || found[$name]=${entry#*=}
      done
    done
    exec 3<&-
  fi
  for name in "${names[@]}"; do
    if [ -n "${found[$name]+set}" ]; then
      vars=$(jq -c --arg k "$name" --arg v "${found[$name]}" '.[$k] = $v' <<< "$vars")
    else
      vars=$(jq -c --arg k "$name" '.[$k] = null' <<< "$vars")
    fi
  done
  [ "$state" = read ] || vars=null
  jq -cn --arg p "$p" --arg s "$state" --argjson v "$vars" \
    '{pid: (if $p == "" then null else ($p | tonumber) end), state: $s, variables: $v}'
}

# session_managers: one environment object per terminal session manager server of this user.
session_managers() {
  local p
  for p in $(pgrep -u "$(id -u)" -x herdr 2> /dev/null || true); do
    { tr '\0' '\n' < "/proc/$p/cmdline"; } 2> /dev/null | grep -x server > /dev/null || continue
    environment "$p" | jq -c '{name: "herdr"} + .'
  done
  for p in $(pgrep -u "$(id -u)" -x 'tmux: server' 2> /dev/null || true); do
    environment "$p" | jq -c '{name: "tmux"} + .'
  done
}

stamp() { date -d "@$1" '+%F %T'; }
mtime() { stat -c %Y "$1" 2> /dev/null; }

running=false started= loaded= change_time= change_file= removed='[]' rc=0
if [ -n "$pid" ] && [ -d "/proc/$pid" ] && age=$(ps -o etimes= -p "$pid" 2> /dev/null); then
  running=true
  started=$(($(date +%s) - ${age// /}))
fi

paths=$(timeout -k 5 30 spoolway -C "$root" --json config path < /dev/null 2> /dev/null) || paths=
setup=$(jq -r '.setup // empty' <<< "$paths" 2> /dev/null) || setup=
if [ -z "$setup" ]; then
  rc=1
else
  local_dir=$(jq -r '.local // empty' <<< "$paths")
  overrides=$(jq -r '.overrides // empty' <<< "$paths")
  # Only files the dispatcher loads: a directory's time also moves when an editor adds or drops a
  # swap, backup or lock file. A reload loads no prompt override.
  pipeline_files() {
    [ ! -d "$1/pipelines" ] || find "$1/pipelines" -maxdepth 1 -name '*.yml' ! -name '.*' -print0
  }
  candidates=()
  present=()
  for dir in "$setup" "$local_dir" "$overrides"; do
    [ -n "$dir" ] || continue
    candidates+=("$dir/config.toml")
    while IFS= read -r -d '' f; do
      candidates+=("$f")
      # An override only patches a pipeline: it does not keep a removed one in place.
      # Named as the snapshot names it: a machine-local file carries its layer.
      case $dir in
        "$overrides") ;;
        "$local_dir") present+=("local/pipelines/${f##*/}") ;;
        *) present+=("${f##*/}") ;;
      esac
    done < <(pipeline_files "$dir")
  done
  for f in "${candidates[@]}"; do
    t=$(mtime "$f") || continue
    if [ -z "$change_time" ] || [ "$t" -gt "$change_time" ]; then
      change_time=$t change_file=$f
    fi
  done
  if [ "$running" = true ]; then
    loaded=$started
    if [ -n "$overrides" ] && t=$(mtime "$(dirname "$overrides")/dispatch-pipelines.json") && [ "$t" -gt "$loaded" ]; then
      loaded=$t
    fi
    # The snapshot speaks for the dispatcher whose pid opens its `lock`.
    if [ -n "$overrides" ]; then
      removed=$(jq -c --arg pid "$pid" '
        if (.lock // "" | split("\n")[0]) == $pid
        then (.sources // {} | keys) - $ARGS.positional else [] end' \
        "$(dirname "$overrides")/dispatch-pipelines.json" --args "${present[@]}" 2> /dev/null) || removed='[]'
      [ -n "$removed" ] || removed='[]'
    fi
  fi
fi

before() { if [ "$removed" != '[]' ]; then echo true; elif [ -z "$1" ] || [ -z "$change_time" ]; then echo null; elif [ "$1" -lt "$change_time" ]; then echo true; else echo false; fi; }

own=$(environment $$)
disp=$(environment "$pid")
managers=$(session_managers | jq -s -c .)

jq -n \
  --argjson own "$own" \
  --argjson disp "$disp" \
  --argjson managers "$managers" \
  --argjson running "$running" \
  --arg started "${started:+$(stamp "$started")}" \
  --arg loaded "${loaded:+$(stamp "$loaded")}" \
  --arg file "$change_file" \
  --argjson removed "$removed" \
  --arg changed "${change_time:+$(stamp "$change_time")}" \
  --argjson sbc "$(before "$started")" \
  --argjson lbc "$(before "$loaded")" '
  def opt: if . == "" then null else . end;
  {environment: {own: $own, dispatcher: $disp, session_managers: $managers},
   dispatcher: {running: $running, started: ($started | opt), loaded: ($loaded | opt),
     last_change: (if $file == "" then null else {file: $file, time: $changed} end),
     removed: $removed, started_before_change: $sbc, loaded_before_change: $lbc}}'
exit "$rc"
