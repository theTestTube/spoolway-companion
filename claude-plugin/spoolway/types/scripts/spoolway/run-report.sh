#!/usr/bin/env bash
# Run reports: a run files one issue only when an objective signal crosses its threshold. The
# issue goes to RUN_REPORT_REPO, from the environment or `.spoolway/companion.env`, else to the
# run's own repository (`run_report_repo` in lib.sh). The setting is for run reports only, and
# `file` refuses a repository without the `run-report` label before it creates anything.
#
#   run-report.sh signals <thresholds>   the `signals` command step. Measures the run against the
#                                        thresholds the pipeline file passes, and leaves a verdict
#                                        in the task's scratch space: `run-report.<run>.md`, the issue
#                                        body, when at least one signal crossed; nothing otherwise.
#                                        `--backing-drops <n>` is optional: only a pipeline with a
#                                        backing gate passes it, and the drops are counted from the
#                                        `recall.dropped.md` `materializing-backing.sh` writes.
#   run-report.sh file [--urgent <line>] run by the `report` lane. Opens the issue the verdict
#                                        calls for, once per run, and prints its URL.
#   run-report.sh repo                   prints the report repository, `[HOST/]OWNER/REPO`, for the
#                                        Feeding-back intake. Needs no task: an intake lane is bound
#                                        to none.
#
# The thresholds live in the pipeline file and nowhere else: `signals` refuses to run without
# every required one, `--backing-drops` alone optional, and `file` decides nothing: it opens what
# `signals` left, or an urgent finding the lane names, the one signal that is a lane's judgment.
#
# A repaired-lap run is not a spent loop. `signals` runs only after the final `review` passed, so
# every return to `implement` was repaired by the lap that followed it, and a loop that did not
# repair blocks before reaching here. Such a run raises neither the `arrivals at implement`
# signal nor the spend-above-median signal, which its extra laps inflate; `blocks` measures the
# loop that did not repair. The other signals are unchanged.
#
# Only `signals` and `file` need a task: they exit 64 when SPOOLWAY_TASK_FILE names none.
#
# Exit codes of `file`: 0 filed, already filed, or nothing to file; 2 the tracker refused.
# Exit codes of `repo`: 0 printed; 2 the report repository cannot be told (nothing on stdout).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"
[ -f "$here/tracker.sh" ] || { echo "ENVIRONMENT: scripts/spoolway/tracker.sh is missing beside run-report.sh. Add \`scripts/spoolway/tracker.sh\` to .spoolway/types.subset when the repository has one, run \`/spoolway-companion:spoolway-types\` and commit what it writes" >&2; exit 1; }
# shellcheck source=tracker.sh
. "$here/tracker.sh"

REPORT_REPO=
REPORT_LABEL=run-report
URGENT_LABEL=P1-high

# need_task: what `signals` and `file` read, and `repo` does not. Sets task_file, task, home,
# scratch, run, verdict and filed, or exits 64 when SPOOLWAY_TASK_FILE names no task file.
need_task() {
  task_file=${SPOOLWAY_TASK_FILE:-}
  if [ -z "$task_file" ] || [ ! -f "$task_file" ]; then
    echo "run-report: SPOOLWAY_TASK_FILE names no task file" >&2
    exit 64
  fi
  task=${SPOOLWAY_TASK:-$(frontmatter_value "$task_file" id)}
  # The project's home holds queue/, scratch/ and the command logs; the task file sits one level in.
  home=$(cd "$(dirname "$task_file")/.." && pwd)
  # A command step is handed no SPOOLWAY_SCRATCH and a lane is, so both subcommands derive the same
  # directory from the task file and neither reads that variable. Every file carries the run id: a
  # later run of the same task id never reads an earlier run's verdict or marker.
  scratch=$home/scratch/$task
  run=$(frontmatter_value "$task_file" run)
  verdict=$scratch/run-report.$run.md
  filed=$scratch/run-report.$run.url
}

# frontmatter_map_value <file> <map> <key>: one value of a one-level frontmatter map, as
# `arrivals:` / `  implement: 2`; nothing when the map or the key is missing.
frontmatter_map_value() {
  awk -v map="$2" -v key="$3" '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { exit }
    /^[^ \t]/ { inmap = (index($0, map ":") == 1); next }
    inmap {
      line = $0; sub(/^[ \t]+/, "", line)
      if (index(line, key ":") == 1) {
        value = substr(line, length(key) + 2)
        gsub(/^[ \t"\047]+|[ \t\r"\047]+$/, "", value)
        print value
        exit
      }
    }
  ' "$1"
}

# moves_into <file> <step>: how many times the task moved into <step>, the larger of the sums over
# the `steps:` and the `rounds:` maps' `<from>-><step>` keys; 0 when there are none.
moves_into() {
  awk -v to="->$2:" '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { exit }
    /^[^ \t]/ { map = (index($0, "steps:") == 1) ? "steps" : (index($0, "rounds:") == 1) ? "rounds" : ""; next }
    map != "" {
      line = $0; gsub(/[ \t"\047]/, "", line)
      at = index(line, to)
      if (at > 0) total[map] += substr(line, at + length(to))
    }
    END { print (total["steps"] > total["rounds"] ? total["steps"] : total["rounds"]) + 0 }
  ' "$1"
}

# moves_out_of <file> <step>: how many times the task moved out of <step>, the larger of the sums
# over the `steps:` and the `rounds:` maps' `<step>->*` keys; 0 when there are none. A move out of
# `blocked` is a resumed block: some frontmatter records the moves out alone and never the move
# into `blocked`, so a count that reads only `->blocked` misses every one of them.
moves_out_of() {
  awk -v from="$2->" '
    NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { exit }
    /^[^ \t]/ { map = (index($0, "steps:") == 1) ? "steps" : (index($0, "rounds:") == 1) ? "rounds" : ""; next }
    map != "" {
      line = $0; gsub(/[ \t"\047]/, "", line)
      if (index(line, from) == 1) {
        value = substr(line, length(from) + 1)
        sub(/^[^:]*:/, "", value)
        total[map] += value
      }
    }
    END { print (total["steps"] > total["rounds"] ? total["steps"] : total["rounds"]) + 0 }
  ' "$1"
}

# at_least <value> <threshold>, above <value> <threshold>: numeric comparisons, decimals allowed.
at_least() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }
above() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 > b + 0) }'; }

# signals_usage: the thresholds `signals` reads, the optional flag last. Printed when a threshold
# is unknown or a required one is missing.
signals_usage() {
  echo "usage: run-report.sh signals --blocks <n> --implement-arrivals <n> --environment-failures <n> --spend-usd <n> --spend-median-x <n> --spend-min-runs <n> --doctor-problems <n> [--backing-drops <n>]" >&2
}

signals() {
  need_task
  local blocks='' arrivals='' environment='' doctor='' spend_x='' spend_min='' spend_usd='' backing_drops=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --blocks) blocks=$2 ;;
      --implement-arrivals) arrivals=$2 ;;
      --environment-failures) environment=$2 ;;
      --doctor-problems) doctor=$2 ;;
      --spend-median-x) spend_x=$2 ;;
      --spend-min-runs) spend_min=$2 ;;
      --spend-usd) spend_usd=$2 ;;
      --backing-drops) backing_drops=$2 ;;
      *) echo "run-report: unknown threshold $1" >&2; signals_usage; exit 64 ;;
    esac
    shift 2
  done
  # `--backing-drops` is not in this list: only a pipeline with a backing gate passes it, and a
  # pipeline without one must not have to name a threshold it cannot measure.
  for name in blocks arrivals environment doctor spend_x spend_min spend_usd; do
    if [ -z "${!name}" ]; then
      echo "run-report: the pipeline file passes no threshold for $name; every signal needs one" >&2
      signals_usage
      exit 64
    fi
  done

  own_step signals signals
  if ! reason=$("$here/applies.sh" signals "$task_file"); then
    echo "signals: $reason, passing at once"
    exit 0
  fi

  mkdir -p "$scratch"
  rm -f "$verdict"

  local repo=${SPOOLWAY_REPO:-.}
  local pipeline
  pipeline=$(frontmatter_value "$task_file" pipeline)

  local rows="$scratch/run-report.rows"
  : > "$rows"
  local crossed=0
  # row <signal> <value> <threshold> <crossed: yes|no|unread>
  row() {
    printf '| %s | %s | %s | %s |\n' "$1" "$2" "$3" "$4" >> "$rows"
    echo "signals: $1 = $2 (threshold $3): $4"
    if [ "$4" = yes ]; then crossed=$((crossed + 1)); fi
  }

  # The ledger, one row per run of a task. This run's own row carries what its lanes have banked
  # so far: the `report` lane has not run yet, so its spend is never part of the comparison.
  local ledger="$scratch/run-report.ledger.json" have_ledger=no mine=''
  # `--json` may print a line naming the checkout before the document: keep the one with rows.
  if spoolway -C "$repo" eval --by task --pipeline "$pipeline" --json 2>/dev/null \
    | jq -es 'map(select(type == "object" and has("rows")))[0] // empty' > "$ledger" 2>/dev/null \
    && [ -s "$ledger" ]; then
    have_ledger=yes
    mine=$(jq -c --arg run "$run" '[.rows[] | select(.run == $run)][0] // empty' "$ledger")
  fi

  # 1. The task touched `blocked`: the largest of four counts of the same thing. A lane of this
  #    run ended blocked (the ledger's BLOCKS), the task file counts an arrival at `blocked`, or
  #    it counts the moves into `blocked` (`implement->blocked: 1`, a fresh block) or out of it
  #    (`blocked->ci: 1`, a resumed one) in its `steps:` or `rounds:` map. Counting both directions
  #    matters because some frontmatter records the moves out alone and none into it.
  local touched=0 count
  [ -n "$mine" ] && touched=$(jq -r '.blocks // 0' <<< "$mine")
  for count in "$(frontmatter_map_value "$task_file" arrivals blocked)" \
    "$(moves_into "$task_file" blocked)" "$(moves_out_of "$task_file" blocked)"; do
    if above "${count:-0}" "$touched"; then touched=$count; fi
  done
  if at_least "$touched" "$blocks"; then row "task touched \`blocked\`" "$touched" "≥ $blocks" yes
  else row "task touched \`blocked\`" "$touched" "≥ $blocks" no; fi

  # 2. The loop on `implement`, the first pass included. A run that arrived more than once passed
  #    the review after every return, so each later lap repaired the findings it was sent back
  #    for: it was not a spent loop, and neither its arrivals nor the spend its extra laps inflate
  #    is a signal. A loop that did not repair blocks, which `blocks` counts.
  local arrived repaired=no
  arrived=$(frontmatter_map_value "$task_file" arrivals implement)
  arrived=${arrived:-0}
  if at_least "$arrived" 2; then repaired=yes; fi
  if [ "$repaired" = yes ]; then row "arrivals at \`implement\`" "$arrived, every later lap repaired" "≥ $arrivals" no
  elif at_least "$arrived" "$arrivals"; then row "arrivals at \`implement\`" "$arrived" "≥ $arrivals" yes
  else row "arrivals at \`implement\`" "$arrived" "≥ $arrivals" no; fi

  # 3. A check failed for an environment reason: `ENVIRONMENT:` lines in any command step's log of
  #    this task, not only the checks step's. The dispatcher writes one `<task> · <step>.log` per
  #    command step into `commands/`.
  local env_lines=0 log
  while IFS= read -r log; do
    env_lines=$((env_lines + $(grep -c '^ENVIRONMENT:' "$log" || true)))
  done < <(find "$home/commands" -maxdepth 1 -type f -name "$task · *.log" 2>/dev/null)
  if at_least "$env_lines" "$environment"; then row "\`ENVIRONMENT:\` check failures" "$env_lines" "≥ $environment" yes
  else row "\`ENVIRONMENT:\` check failures" "$env_lines" "≥ $environment" no; fi

  # 4. Spend: above the fixed ceiling from the first run on, or above <x> times the median of the
  #    earlier runs of this pipeline and version once there are enough of them.
  if [ -z "$mine" ]; then
    if [ "$have_ledger" = yes ]; then row "spend (USD)" "no ledger row for run $run" "> $spend_usd" unread
    else row "spend (USD)" "the ledger could not be read" "> $spend_usd" unread; fi
  else
    local cost version stats prior median
    cost=$(jq -r '.cost_usd // 0' <<< "$mine")
    version=$(jq -r '.pipeline_version // ""' <<< "$mine")
    if above "$cost" "$spend_usd"; then row "spend (USD)" "$cost" "> $spend_usd" yes
    else row "spend (USD)" "$cost" "> $spend_usd" no; fi
    stats=$(jq -r --arg run "$run" --arg version "$version" '
      [.rows[] | select(.run != $run and .pipeline_version == $version) | .cost_usd] | sort
      | length as $n
      | (if $n == 0 then 0 elif $n % 2 == 1 then .[($n - 1) / 2] else (.[$n / 2 - 1] + .[$n / 2]) / 2 end) as $median
      | "\($n) \($median)"' "$ledger")
    prior=${stats% *}
    median=${stats#* }
    local what="spend against the median of $pipeline $version" bar="> $spend_x × median, from $spend_min earlier runs"
    if [ "$repaired" = yes ]; then row "$what" "$cost, a repaired-lap run" "$bar" no
    elif ! at_least "$prior" "$spend_min"; then row "$what" "$cost, $prior earlier runs" "$bar" no
    elif above "$cost" "$(awk -v m="$median" -v x="$spend_x" 'BEGIN { print m * x }')"; then row "$what" "$cost, median $median over $prior" "$bar" yes
    else row "$what" "$cost, median $median over $prior" "$bar" no; fi
  fi

  # 5. `spoolway doctor` reports a problem. Its notes are standing remarks, not problems: the
  #    signal counts the failures and names each one, so the report says what to fix. The doctor
  #    exits non-zero exactly when it has one to report, so its exit code is not read.
  local problems doctor_json
  local -a doctor_problems=()
  if doctor_json=$( { spoolway -C "$repo" doctor --json 2>/dev/null || true; } \
    | jq -ercs 'map(select(type == "object" and has("problems")))[0] // empty'); then
    problems=$(jq -r '.problems' <<< "$doctor_json")
    if at_least "$problems" "$doctor"; then row "\`spoolway doctor\` problems" "$problems" "≥ $doctor" yes
    else row "\`spoolway doctor\` problems" "$problems" "≥ $doctor" no; fi
    #    `kind: fail` is a problem; `kind: note` is a standing remark, named by neither the count
    #    nor the list. One line per problem: `<label>: <why>`, as the text report prints it, with
    #    the `why`'s own newlines folded to spaces so a problem stays one line.
    mapfile -t doctor_problems < <(jq -r '.rows[]? | select(.kind == "fail") | "\(.label): \(.why | gsub("\\s+"; " "))"' <<< "$doctor_json")
    for problem in ${doctor_problems[@]+"${doctor_problems[@]}"}; do
      echo "signals: spoolway doctor problem: $problem"
    done
  else
    row "\`spoolway doctor\` problems" "doctor could not be read" "≥ $doctor" unread
  fi

  # 6. The backing gate dropped more than the optional threshold. `materializing-backing.sh`
  #    writes one bulleted item per dropped candidate to `recall.dropped.md`; a pipeline that
  #    passes no `--backing-drops` (every type but Materializing) measures nothing and writes no
  #    row, so its verdict is unchanged.
  if [ -n "$backing_drops" ]; then
    local dropped_file="$scratch/recall.dropped.md" drops=0
    if [ -f "$dropped_file" ]; then
      drops=$(awk '/^- / { n++ } END { print n + 0 }' "$dropped_file")
    fi
    if above "$drops" "$backing_drops"; then row "backing gate dropped candidates" "$drops" "> $backing_drops" yes
    else row "backing gate dropped candidates" "$drops" "> $backing_drops" no; fi
  fi

  if [ "$crossed" -eq 0 ]; then
    rm -f "$rows" "$ledger"
    echo "signals: no signal crossed its threshold; this run files no report"
    exit 0
  fi

  {
    echo "Run \`$run\` of task \`$task\` crossed $crossed objective signal(s). Filed by the pipeline's rule, not by a lane's judgment."
    echo
    echo "- Pipeline: \`$pipeline\`${mine:+ $(jq -r '.pipeline_version // ""' <<< "$mine")}"
    echo "- Ticket: $(frontmatter_value "$task_file" ticket)"
    echo "- Branch: \`$(frontmatter_value "$task_file" branch)\`"
    echo
    echo "## Signals"
    echo
    echo "| Signal | Value | Threshold | Crossed |"
    echo "|---|---|---|---|"
    cat "$rows"
    echo
    if [ "${#doctor_problems[@]}" -gt 0 ]; then
      echo "## Doctor problems"
      echo
      for problem in "${doctor_problems[@]}"; do
        echo "- $problem"
      done
      echo
    fi
    awk '/^## Status Log/ { on = 1 } on && /^## / && !/^## Status Log/ { exit } on' "$task_file"
  } > "$verdict"
  rm -f "$rows" "$ledger"
  echo "signals: $crossed signal(s) crossed; the report lane files $verdict"
}

file_report() {
  need_task
  local urgent=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --urgent) urgent=$2; shift 2 ;;
      *) echo "run-report: unknown option $1" >&2; exit 64 ;;
    esac
  done

  if [ ! -f "$verdict" ] && [ -z "$urgent" ]; then
    echo "run-report: no signal crossed its threshold and no urgent finding was named; nothing to file"
    exit 0
  fi

  local pipeline
  pipeline=$(frontmatter_value "$task_file" pipeline)

  # Exactly one issue per run: the marker this script leaves, then the tracker itself.
  if [ -s "$filed" ]; then
    echo "run-report: already filed for run $run: $(cat "$filed")"
    exit 0
  fi

  # The tracker is needed from here on. A refused resolution must not lose an urgent finding.
  if ! REPORT_REPO=$(run_report_repo); then
    [ -n "$urgent" ] && echo "run-report: urgent finding not filed: $urgent" >&2
    exit 2
  fi

  # A repository whose catalogue lacks the report label takes no report: nothing is created there.
  # Where the tracker cannot be asked, `tracker_has_label` says yes and the create decides.
  local setting="it is the repository of RUN_REPORT_REPO (the environment or .spoolway/companion.env), else the run's own"
  local has=0 why
  tracker_has_label "$REPORT_REPO" "$REPORT_LABEL" || has=$?
  if [ "$has" != 0 ]; then
    why="$REPORT_REPO has no \`$REPORT_LABEL\` label"
    if [ "$has" != 1 ]; then
      why="could not read the labels of $REPORT_REPO"
      printf '%s\n' "$tracker_error" >&2
    fi
    echo "REFUSED: $why; $setting" >&2
    [ -n "$urgent" ] && echo "run-report: urgent finding not filed: $urgent" >&2
    exit 2
  fi

  local existing
  if ! tracker_find_by_body "$REPORT_REPO" "$REPORT_LABEL" "$run"; then
    echo "REFUSED: could not read $REPORT_REPO to check for an earlier report: $tracker_error" >&2
    exit 2
  fi
  existing=$tracker_url
  if [ -n "$existing" ]; then
    mkdir -p "$scratch"
    echo "$existing" > "$filed"
    echo "run-report: already filed for run $run: $existing"
    exit 0
  fi

  mkdir -p "$scratch"
  local body="$scratch/run-report.body.md"
  local labels=("$REPORT_LABEL")
  if [ -f "$verdict" ]; then
    cp "$verdict" "$body"
  else
    {
      echo "Run \`$run\` of task \`$task\` crossed no measured signal. Filed for the urgent finding below."
      echo
      echo "- Pipeline: \`$pipeline\`"
      echo "- Ticket: $(frontmatter_value "$task_file" ticket)"
      echo "- Branch: \`$(frontmatter_value "$task_file" branch)\`"
    } > "$body"
  fi
  if [ -n "$urgent" ]; then
    labels+=("$URGENT_LABEL")
    printf '\n## Urgent finding\n\nA lane'\''s judgment, not a measured signal.\n\n%s\n' "$urgent" >> "$body"
  fi

  local url
  # A provider that can key a create by this marker does not open two reports for a run. The marker is not the bare run id:
  # other items of the run (the next digest) name it too, and would be taken for the report.
  if ! tracker_create_item "$REPORT_REPO" "run report: $pipeline · $task · $run" "$body" "spoolway-run-report: $run" "${labels[@]}"; then
    echo "REFUSED: $REPORT_REPO did not take the report: $tracker_error; $setting" >&2
    exit 2
  fi
  url=$tracker_url
  echo "$url" > "$filed"
  echo "run-report: filed $url"
}

case "${1:-}" in
  signals) shift; signals "$@" ;;
  file) shift; file_report "$@" ;;
  repo) run_report_repo || exit 2 ;;
  *) echo "usage: run-report.sh signals <thresholds> | file [--urgent <line>] | repo" >&2; exit 64 ;;
esac
