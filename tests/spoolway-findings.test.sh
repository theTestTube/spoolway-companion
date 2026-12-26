#!/usr/bin/env bash
# Offline test for the shipped run-report.sh and findings.sh: a crossed
# threshold files one run report per run, none crossed files nothing, a run whose later laps
# repaired the earlier findings crosses nothing, a finding without evidence is
# dropped, a sixth is cut, a finding whose pipeline variant is missing, wrong or unresolvable is
# dropped or refused, and no open digest exits 3. `gh` and `spoolway` are fakes on PATH that
# record their calls; nothing reaches GitHub or the network.
# Usage: tests/spoolway-findings.test.sh (needs bash, jq and awk)

set -u

unset "${!SPOOLWAY_@}" RUN_REPORT_REPO FINDINGS_REPO COMPANION_ENV_FILE

repo="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

mkdir -p "$work/bin" "$work/home/queue" "$work/app/scripts/spoolway" "$work/app/.spoolway/pipelines"
shipped="$repo/claude-plugin/spoolway/types/scripts/spoolway"
cp "$shipped"/*.sh "$work/app/scripts/spoolway/"
# The task's pipeline file, in the checkout the script sits in: `developing@1.9` is the value
# every block below names unless a test moves it.
printf 'version: "1.9"\nsteps: []\n' > "$work/app/.spoolway/pipelines/developing.yml"
export CALLS="$work/calls" DIGEST_URL=

# spoolway: `eval` answers one ledger row for run r1; `doctor` prints $DOCTOR_JSON when set, else
# the problems in $DOCTOR_PROBLEMS. $DOCTOR_JSON is the real shape: `rows` of `kind` fail (a
# problem, with `label` and `why`) or note (a standing remark).
cat > "$work/bin/spoolway" <<'FAKE'
#!/bin/sh
echo "spoolway $*" >> "$CALLS"
case "$*" in
  *" eval "*) if [ -n "${LEDGER:-}" ]; then cat "$LEDGER"; else echo '{"rows":[{"run":"r1","blocks":0,"cost_usd":1,"pipeline_version":"1"}]}'; fi ;;
  *" doctor "*) if [ -n "${DOCTOR_JSON:-}" ]; then printf '%s\n' "$DOCTOR_JSON"; else echo "{\"problems\":${DOCTOR_PROBLEMS:-0}}"; fi ;;
esac
exit 0
FAKE
# gh: `issue list` answers $DIGEST_URL (the digest) or nothing; `issue create` and `issue comment`
# print a URL; `api` lists no comment. Every call is logged, the bodies are kept.
cat > "$work/bin/gh" <<'FAKE'
#!/bin/sh
echo "gh $*" >> "$CALLS"
case "$1 $2" in
  "repo view") [ -n "${GH_FAIL:-}" ] && exit 1; echo example/project ;;
  "label list") [ -n "${LABEL_FAIL:-}" ] && exit 1; printf '%s\n' "${REPO_LABELS-run-report}" ;;
  "issue list") case "$*" in *weekly*) [ -n "$DIGEST_URL" ] && echo "$DIGEST_URL" ;; esac ;;
  "issue create"|"issue comment")
    while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$BODY_OUT"; shift; done
    echo "https://github.com/example/project/issues/99" ;;
esac
exit 0
FAKE
chmod +x "$work/bin/spoolway" "$work/bin/gh"

task=$work/home/queue/t1.md
scratch=$work/home/scratch/t1
export BODY_OUT="$work/body.out"
make_task() {
  { printf -- '---\nid: t1\nstage: %s\npipeline: developing\nrun: r1\nticket: https://github.com/example/project/issues/5\nbranch: task/t1\n' "$1"
    [ $# -gt 1 ] && shift && printf '%s\n' "$@"
    printf -- '---\n\n## Status Log\n- a line\n'; } > "$task"
  rm -rf "$scratch" "$BODY_OUT" "$work/home/commands"; : > "$CALLS"
}
run() {
  local script=$1; shift
  (cd "$work/app" && PATH="$work/bin:$PATH" SPOOLWAY_TASK_FILE="$task" SPOOLWAY_TASK=t1 bash "scripts/spoolway/$script" "$@") > "$work/out" 2> "$work/err"
  rc=$?
}
thresholds=(--blocks 1 --implement-arrivals 3 --environment-failures 1 --spend-usd 20 --spend-median-x 2 --spend-min-runs 5 --doctor-problems 1)

# --- run-report.sh: signals ---------------------------------------------------------------------

check "the INTERIM header is gone" '! grep -q INTERIM "$shipped/run-report.sh"'

make_task signals
run run-report.sh signals "${thresholds[@]}"
check "signals: none crossed leaves no verdict" '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null'
run run-report.sh file
check "file: none crossed files nothing" '[ $rc -eq 0 ] && ! grep -q "issue create" "$CALLS"' "rc=$rc $(cat "$work/err")"

make_task signals "arrivals:" "  blocked: 1"
run run-report.sh signals "${thresholds[@]}"
check "signals: a crossed threshold leaves a verdict" '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ]' "rc=$rc $(cat "$work/err")"

# A run that arrived at `implement` more than once repaired every return: `signals` ran only after
# the final `review` passed. Such a run's arrivals are no signal, and the block signal still is.
make_task signals "arrivals:" "  implement: 3"
run run-report.sh signals "${thresholds[@]}"
check "signals: a run whose later laps repaired the earlier findings files nothing" \
  '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null' "rc=$rc $(cat "$work/err")"
make_task signals "arrivals:" "  implement: 2"
run run-report.sh signals "${thresholds[@]}"
check "signals: one repaired return lap files nothing" \
  '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null' "rc=$rc $(cat "$work/err")"
make_task signals "arrivals:" "  implement: 3" "  blocked: 1"
run run-report.sh signals "${thresholds[@]}"
check "signals: a block still files when the later laps repaired the earlier findings" \
  '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ] && grep -q "task touched" "$scratch/run-report.r1.md"' "rc=$rc $(cat "$work/err")"

# Some frontmatter records only the moves out of `blocked` and never a move into it or an
# `arrivals.blocked`, and the ledger row says the run never blocked. A move out of `blocked` is a
# resumed block, so two of them are two blocks and the signal files.
make_task signals "steps:" "  blocked->ci: 1" "  blocked->merge: 1"
run run-report.sh signals "${thresholds[@]}"
check "signals: two moves out of blocked count without any move into it" \
  '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ] && grep -qF "| task touched \`blocked\` | 2 |" "$scratch/run-report.r1.md"' "rc=$rc $(cat "$work/err")"

# An `ENVIRONMENT:` line is an environment failure wherever a command step wrote it, not only in
# `checks.log`, and only for this task.
make_task signals
mkdir -p "$work/home/commands"
printf 'ENVIRONMENT: merge: gh is not on PATH\n' > "$work/home/commands/t1 · merge.log"
run run-report.sh signals "${thresholds[@]}"
check "signals: an ENVIRONMENT line in a non-checks command log counts" \
  '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ] && grep -q "ENVIRONMENT:" "$scratch/run-report.r1.md"' "rc=$rc $(cat "$work/err")"
make_task signals
mkdir -p "$work/home/commands"
printf 'ENVIRONMENT: another task\n' > "$work/home/commands/other · checks.log"
run run-report.sh signals "${thresholds[@]}"
check "signals: another task's command log does not count" \
  '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null' "rc=$rc $(cat "$work/err")"

# The doctor signal names every problem it counted, one line each, and leaves the notes out: a
# note is a standing remark, not something to fix. The fake carries the real `kind` shapes.
make_task signals
DOCTOR_JSON='{"checks":2,"problems":1,"rows":[{"kind":"fail","label":"feeding-back-weekly","why":"holds four tasks\nwith no dependency"},{"kind":"note","text":"a dispatcher is running","verbose_only":false}]}' \
  run run-report.sh signals "${thresholds[@]}"
check "signals: a doctor problem is named, one line, and its note is left out" \
  '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ] && grep -qF "feeding-back-weekly: holds four tasks with no dependency" "$scratch/run-report.r1.md" && ! grep -qF "a dispatcher is running" "$scratch/run-report.r1.md" && grep -qF "signals: spoolway doctor problem: feeding-back-weekly: holds four tasks with no dependency" "$work/out"' \
  "rc=$rc $(cat "$work/err") $(cat "$scratch/run-report.r1.md" 2>/dev/null)"

# A doctor that cannot be read is still unread: jq refuses the output, and the row says so.
make_task signals
DOCTOR_JSON='not json' run run-report.sh signals "${thresholds[@]}"
check "signals: a doctor that cannot be read stays unread" \
  '[ $rc -eq 0 ] && grep -qF "doctor could not be read" "$work/out" && grep -q "no signal crossed" "$work/out"' \
  "rc=$rc $(cat "$work/err")"

# Spend above the median is quiet too for a repaired-lap run: the extra laps inflate it. Five
# earlier runs of version 1 cost 1 each; this run cost 10.
ledger="$work/ledger.json"
{ printf '{"rows":['
  for i in 1 2 3 4 5; do printf '{"run":"p%s","blocks":0,"cost_usd":1,"pipeline_version":"1"},' "$i"; done
  printf '{"run":"r1","blocks":0,"cost_usd":10,"pipeline_version":"1"}]}'; } > "$ledger"
make_task signals "arrivals:" "  implement: 1"
LEDGER="$ledger" run run-report.sh signals "${thresholds[@]}"
check "signals: spend above the median files for a run with no repair lap" \
  '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ] && grep -q "spend against the median" "$scratch/run-report.r1.md"' "rc=$rc $(cat "$work/err")"
make_task signals "arrivals:" "  implement: 2"
LEDGER="$ledger" run run-report.sh signals "${thresholds[@]}"
check "signals: spend above the median files nothing for a repaired-lap run" \
  '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null' "rc=$rc $(cat "$work/err")"
make_task report "arrivals:" "  implement: 3"
mkdir -p "$scratch"
printf 'Run `r1`: crossed.\n' > "$scratch/run-report.r1.md"
run run-report.sh file
check "file: a verdict files once, in this repository, labelled run-report" \
  '[ $rc -eq 0 ] && [ "$(grep -c "issue create" "$CALLS")" = 1 ] && grep "issue create" "$CALLS" | grep -q -- "--repo example/project" && grep "issue create" "$CALLS" | grep -q -- "--label run-report" && ! grep "issue create" "$CALLS" | grep -q P1-high' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"
run run-report.sh file
check "file: no repository named, the run's own is used" 'grep -q "repo view" "$CALLS"'
check "file: a second call for the same run files nothing more" '[ $rc -eq 0 ] && [ "$(grep -c "issue create" "$CALLS")" = 1 ] && grep -q "already filed" "$work/out"'

make_task report
run run-report.sh file --urgent "the gate is broken"
check "file --urgent files with P1-high and the line" \
  '[ $rc -eq 0 ] && grep "issue create" "$CALLS" | grep -q -- "--label P1-high" && grep -q "the gate is broken" "$BODY_OUT"' "rc=$rc $(cat "$work/err")"

# An unresolvable repository must not lose an urgent finding, and must not be asked for when
# there is nothing to file or the run is already filed.
make_task report
GH_FAIL=1 run run-report.sh file --urgent "the gate is broken"
check "file: an urgent finding is printed when the repository cannot be resolved" \
  '[ $rc -eq 2 ] && grep -qxF "run-report: urgent finding not filed: the gate is broken" "$work/err" && ! grep -q "issue create" "$CALLS"' "rc=$rc $(cat "$work/err")"
make_task report
GH_FAIL=1 run run-report.sh file
check "file: with nothing to file, no repository is resolved and gh is not called" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && grep -q "nothing to file" "$work/out"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"
make_task report
mkdir -p "$scratch"; echo https://github.com/example/project/issues/7 > "$scratch/run-report.r1.url"
GH_FAIL=1 run run-report.sh file --urgent "again"
check "file: an already filed run resolves no repository and calls no gh" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && grep -q "already filed" "$work/out"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"
run run-report.sh nope
check "run-report refuses an unknown subcommand" '[ $rc -eq 64 ]'
make_task checks
run run-report.sh signals "${thresholds[@]}"
check "signals refuses to run on another step's stage" '[ $rc -eq 64 ]'

# The optional dropped-items threshold: read from the `recall.dropped.md` the `backing` step
# writes, and only for the pipeline that passes it. `--backing-drops` absent, as every other
# type runs, the dropped items are not measured and that type's verdict is unchanged.
make_materializing_task() {
  { printf -- '---\nid: t1\nstage: signals\npipeline: materializing\nrun: r1\nticket: https://github.com/example/project/issues/5\nbranch: task/t1\n'
    printf -- '---\n\n## Status Log\n- a line\n'; } > "$task"
  rm -rf "$scratch" "$BODY_OUT"; : > "$CALLS"
}
drops_fixture() { # drops_fixture <n>: n dropped candidates, as `materializing-backing.sh` writes them
  mkdir -p "$scratch"
  local i
  for i in $(seq 1 "$1"); do
    printf -- '- a claim | wiki: none | ref: missing.txt\n  dropped: no issue the tracker answers for\n' >> "$scratch/recall.dropped.md"
  done
}
with_drops=("${thresholds[@]}" --backing-drops 5)
make_materializing_task
drops_fixture 6
run run-report.sh signals "${with_drops[@]}"
check "signals: a Materializing run whose backing dropped more than the threshold files" \
  '[ $rc -eq 0 ] && [ -s "$scratch/run-report.r1.md" ] && grep -q "backing gate dropped candidates" "$scratch/run-report.r1.md" && grep -q "| 6 | > 5 | yes |" "$scratch/run-report.r1.md"' "rc=$rc $(cat "$work/err")"
run run-report.sh file
check "signals: ...and the report is filed for that run" \
  '[ $rc -eq 0 ] && [ "$(grep -c "issue create" "$CALLS")" = 1 ] && grep "issue create" "$CALLS" | grep -q -- "--label run-report"' "rc=$rc $(cat "$work/err")"
make_materializing_task
drops_fixture 4
run run-report.sh signals "${with_drops[@]}"
check "signals: a Materializing run whose backing dropped below the threshold files none" \
  '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null' "rc=$rc $(cat "$work/err")"
run run-report.sh file
check "signals: ...and file opens no report" \
  '[ $rc -eq 0 ] && ! grep -q "issue create" "$CALLS" && grep -q "nothing to file" "$work/out"' "rc=$rc $(cat "$work/err")"
make_task signals
drops_fixture 6
run run-report.sh signals "${thresholds[@]}"
check "signals: without --backing-drops the dropped items are not measured" \
  '[ $rc -eq 0 ] && grep -q "no signal crossed" "$work/out" && ! ls "$scratch"/run-report.r1.md 2>/dev/null' "rc=$rc $(cat "$work/err")"
run run-report.sh signals --nope 1
check "signals: an unknown threshold names --backing-drops in its usage" \
  '[ $rc -eq 64 ] && grep -q -- "--backing-drops" "$work/err"' "rc=$rc $(cat "$work/err")"

# --- findings.sh --------------------------------------------------------------------------------

block() { # <title> <evidence> [pipeline]
  printf '## %s\n- class: bug\n- evidence: %s\n- where: task t1\n- type: Developing\n- priority: P1-high\n- pipeline: %s\n\n' "$1" "$2" "${3-developing@1.9}"
}
make_task report
mkdir -p "$scratch"
{ block "has evidence" "scripts/x.sh:3"; block "no evidence" ""; } > "$scratch/findings.md"
export DIGEST_URL=https://github.com/example/project/issues/50
run findings.sh write
check "findings: one with evidence is written as a comment on the digest, and the one without is dropped" \
  '[ $rc -eq 4 ] && [ "$(grep -c "issue comment" "$CALLS")" = 1 ] && grep -q "^### has evidence" "$BODY_OUT" && ! grep -q "no evidence" "$BODY_OUT" && grep -q "dropped (no evidence)" "$work/err"' "rc=$rc $(cat "$work/err")"
check "findings: the digest is searched in this repository" 'grep "issue list" "$CALLS" | grep -q -- "--repo example/project"'
check "findings: the comment goes to the digest, not the work issue" 'grep "issue comment" "$CALLS" | grep -q "issues/50"'

make_task report
mkdir -p "$scratch" "$work/app/.spoolway"
block "has evidence" "scripts/x.sh:3" > "$scratch/findings.md"
printf 'FINDINGS_REPO=example/digests\nRUN_REPORT_REPO=example/reports\n' > "$work/app/.spoolway/companion.env"
run findings.sh write
check "findings: FINDINGS_REPO in companion.env names the digest's repository" 'grep "issue list" "$CALLS" | grep -q -- "--repo example/digests" && ! grep -q "repo view" "$CALLS"' "$(cat "$CALLS")"
make_task report
run run-report.sh file --urgent "named elsewhere"
check "file: RUN_REPORT_REPO in companion.env names the report's repository" 'grep "issue create" "$CALLS" | grep -q -- "--repo example/reports"' "$(cat "$CALLS")"
make_task report
RUN_REPORT_REPO=example/env run run-report.sh file --urgent "the environment wins"
check "file: the environment variable wins over companion.env" 'grep "issue create" "$CALLS" | grep -q -- "--repo example/env"' "$(cat "$CALLS")"
check "file: ...and says so, naming the variable and the file and neither value" \
  'grep -q "RUN_REPORT_REPO wins over another value in .*/.spoolway/companion.env" "$work/err" && ! grep "wins over" "$work/err" | grep -qE "example/(env|reports)"' "$(cat "$work/err")"

# A repository without the `run-report` label is refused before anything is searched or created.
refused() { [ $rc -eq 2 ] && ! grep -qE "issue (list|create)" "$CALLS" && [ ! -e "$scratch" ]; }
for labels in "bug" "run-report-old" ""; do
  make_task report
  REPO_LABELS=$labels run run-report.sh file --urgent "the gate is broken"
  check "file: a repository whose labels are '$labels' is refused, naming it and the setting, with nothing created" \
    'refused && grep -q "REFUSED: example/reports has no .run-report. label; .*RUN_REPORT_REPO" "$work/err" && grep -qxF "run-report: urgent finding not filed: the gate is broken" "$work/err"' "rc=$rc $(cat "$work/err") $(cat "$CALLS")"
done
make_task report
LABEL_FAIL=1 run run-report.sh file --urgent "the gate is broken"
check "file: labels that cannot be read are refused, naming the repository and the setting" \
  'refused && grep -q "REFUSED: could not read the labels of example/reports; .*RUN_REPORT_REPO" "$work/err"' "rc=$rc $(cat "$work/err")"
make_task report
REPO_LABELS=Run-Report run run-report.sh file --urgent "another case"
check "file: the label is matched in any letter case" '[ $rc -eq 0 ] && grep -q "issue create" "$CALLS"' "rc=$rc $(cat "$work/err")"

# --- run-report.sh repo: the Feeding-back intake asks it, bound to no task --------------------
# run_bare runs a script the way an intake lane does: no SPOOLWAY_TASK_FILE, no SPOOLWAY_TASK.
run_bare() {
  local script=$1; shift
  : > "$CALLS"
  (cd "$work/app" && PATH="$work/bin:$PATH" bash "scripts/spoolway/$script" "$@") > "$work/out" 2> "$work/err"
  rc=$?
}
RUN_REPORT_REPO=example/env run_bare run-report.sh repo
check "repo: prints RUN_REPORT_REPO from the environment with no task file, asking gh nothing" \
  '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = example/env ] && ! grep -q "^gh " "$CALLS"' "rc=$rc out=$(cat "$work/out") err=$(cat "$work/err")"
run_bare run-report.sh repo
check "repo: prints RUN_REPORT_REPO from companion.env with no task file, asking gh nothing" \
  '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = example/reports ] && ! grep -q "^gh " "$CALLS"' "rc=$rc out=$(cat "$work/out") err=$(cat "$work/err")"
rm -f "$work/app/.spoolway/companion.env"
run_bare run-report.sh repo
check "repo: with neither set, prints the run repository gh reads from the checkout" \
  '[ $rc -eq 0 ] && [ "$(cat "$work/out")" = example/project ] && grep -q "^gh repo view" "$CALLS"' "rc=$rc out=$(cat "$work/out") err=$(cat "$work/err")"
GH_FAIL=1 run_bare run-report.sh repo
check "repo: exits 2 and prints nothing on stdout when gh cannot tell the repository" \
  '[ $rc -eq 2 ] && [ ! -s "$work/out" ] && grep -qF "cannot tell which repository" "$work/err"' "rc=$rc out=$(cat "$work/out") err=$(cat "$work/err")"
run_bare run-report.sh signals "${thresholds[@]}"
check "signals still refuses to run with no task file" '[ $rc -eq 64 ] && grep -qF "names no task file" "$work/err"' "rc=$rc"
run_bare run-report.sh file
check "file still refuses to run with no task file" '[ $rc -eq 64 ] && grep -qF "names no task file" "$work/err"' "rc=$rc"

make_task report
mkdir -p "$scratch"
for i in 1 2 3 4 5 6; do block "finding $i" "file:$i"; done > "$scratch/findings.md"
run findings.sh write
check "findings: a sixth is cut" \
  '[ $rc -eq 0 ] && [ "$(grep -c "^### " "$BODY_OUT")" = 5 ] && ! grep -q "finding 6" "$BODY_OUT" && grep -q "past the limit of 5: finding 6" "$work/err"' "rc=$rc $(cat "$work/err")"

make_task report
mkdir -p "$scratch"
block "a finding" "file:1" > "$scratch/findings.md"
DIGEST_URL= run findings.sh write
check "findings: no digest open exits 3 and writes nothing" '[ $rc -eq 3 ] && ! grep -q "issue comment" "$CALLS"' "rc=$rc $(cat "$work/err")"

make_task report
mkdir -p "$scratch"
block "no evidence" "" > "$scratch/findings.md"
run findings.sh write
check "findings: none admitted writes no comment, and a drop exits 4" '[ $rc -eq 4 ] && ! grep -q "issue comment" "$CALLS"'

make_task report
run findings.sh write
check "findings: no findings.md writes no comment" '[ $rc -eq 0 ] && ! grep -q "issue comment" "$CALLS"'

# The variant: the task's pipeline and the version of its pipeline file. A file in the checkout
# the script sits in is read first; the project home's local/pipelines is the fallback.
make_task report
mkdir -p "$scratch"
block "from the checkout" "file:1" > "$scratch/findings.md"
run findings.sh write
check "findings: a variant file in the script's checkout is rendered" \
  '[ $rc -eq 0 ] && grep -q -- "- Variant: \`developing@1.9\`" "$BODY_OUT"' "rc=$rc $(cat "$work/err")"

make_task report
mkdir -p "$scratch"
rm -f "$work/app/.spoolway/pipelines/developing.yml"
mkdir -p "$work/home/local/pipelines"
printf 'version: "2.0"\nsteps: []\n' > "$work/home/local/pipelines/developing.yml"
block "from the project home" "file:1" "developing@2.0" > "$scratch/findings.md"
run findings.sh write
check "findings: a variant file under the project home's local/pipelines is rendered" \
  '[ $rc -eq 0 ] && grep -q -- "- Variant: \`developing@2.0\`" "$BODY_OUT"' "rc=$rc $(cat "$work/err")"
rm -f "$work/home/local/pipelines/developing.yml"
printf 'version: "1.9"\nsteps: []\n' > "$work/app/.spoolway/pipelines/developing.yml"

make_task report
mkdir -p "$scratch"
printf '## no variant\n- class: bug\n- evidence: file:1\n- where: task t1\n- type: Developing\n- priority: P1-high\n\n' > "$scratch/findings.md"
run findings.sh write
check "findings: a block with no pipeline field is dropped, naming the expected value" \
  '[ $rc -eq 4 ] && ! grep -q "issue comment" "$CALLS" && grep -q "pipeline is not the expected developing@1.9" "$work/err"' "rc=$rc $(cat "$work/err")"

make_task report
mkdir -p "$scratch"
block "wrong variant" "file:1" "developing@9.9" > "$scratch/findings.md"
run findings.sh write
check "findings: a block naming a different variant is dropped, naming the expected value" \
  '[ $rc -eq 4 ] && ! grep -q "issue comment" "$CALLS" && grep -q "pipeline is not the expected developing@1.9" "$work/err"' "rc=$rc $(cat "$work/err")"

make_task report
mkdir -p "$scratch"
rm -f "$work/app/.spoolway/pipelines/developing.yml"
block "unresolved" "file:1" > "$scratch/findings.md"
run findings.sh write
check "findings: no version resolves exits 2 REFUSED and writes nothing" \
  '[ $rc -eq 2 ] && grep -q "^REFUSED:" "$work/err" && ! grep -q "issue comment" "$CALLS"' "rc=$rc $(cat "$work/err")"
printf 'version: "1.9"\nsteps: []\n' > "$work/app/.spoolway/pipelines/developing.yml"

# A harmless spelling of the variant is admitted; a different pipeline or version is not.
make_task report
mkdir -p "$scratch"
{ block "backticked" "file:1" '`developing@1.9`'; block "quoted" "file:2" '"developing@1.9"'; block "commented" "file:3" 'developing@1.9  # trial'; } > "$scratch/findings.md"
run findings.sh write
check "findings: a pipeline in backticks, in quotes or with a comment is admitted (exit 0)" \
  '[ $rc -eq 0 ] && grep -q "^### backticked" "$BODY_OUT" && grep -q "^### quoted" "$BODY_OUT" && grep -q "^### commented" "$BODY_OUT"' "rc=$rc $(cat "$work/err")"

make_task report
mkdir -p "$scratch"
printf 'version: "1.9"  # trial\nsteps: []\n' > "$work/app/.spoolway/pipelines/developing.yml"
block "version comment" "file:1" > "$scratch/findings.md"
run findings.sh write
check "findings: a comment after version: in the pipeline file is ignored" \
  '[ $rc -eq 0 ] && grep -q "^### version comment" "$BODY_OUT"' "rc=$rc $(cat "$work/err")"
printf "version: '1.9' # trial\nsteps: []\n" > "$work/app/.spoolway/pipelines/developing.yml"
make_task report
mkdir -p "$scratch"
block "single quoted version" "file:1" > "$scratch/findings.md"
run findings.sh write
check "findings: a single-quoted version with a comment is read" '[ $rc -eq 0 ] && grep -q "^### single quoted version" "$BODY_OUT"' "rc=$rc $(cat "$work/err")"
printf 'version: "1.9"\nsteps: []\n' > "$work/app/.spoolway/pipelines/developing.yml"

make_task report
mkdir -p "$scratch"
block "another version" "file:1" '`developing@1.99`' > "$scratch/findings.md"
block "another pipeline" "file:2" 'materializing@1.9' >> "$scratch/findings.md"
run findings.sh write
check "findings: another version or pipeline is still dropped, with exit 4 and nothing written" \
  '[ $rc -eq 4 ] && ! grep -q "issue comment" "$CALLS" && grep -q "^DROPPED:" "$work/err" && grep -q "dropped (pipeline is not the expected developing@1.9): another version" "$work/err"' "rc=$rc $(cat "$work/err")"

# A run that drops some: the admitted ones are written first, the exit is 4, a second call writes nothing.
make_task report
mkdir -p "$scratch"
{ block "good one" "file:1"; block "bad variant" "file:2" 'developing@0.1'; block "no evidence" ""; } > "$scratch/findings.md"
: > "$CALLS"
run findings.sh write
check "findings: a partial run writes the admitted finding, then exits 4 naming the drops" \
  '[ $rc -eq 4 ] && [ "$(grep -c "issue comment" "$CALLS")" = 1 ] && grep -q "^### good one" "$BODY_OUT" && ! grep -q "bad variant" "$BODY_OUT" && grep -q "dropped (pipeline is not" "$work/err" && grep -q "dropped (no evidence)" "$work/err" && grep -q "^DROPPED: 2 " "$work/err"' "rc=$rc $(cat "$work/err")"
run findings.sh write
check "findings: a second call for that run exits 0 and writes nothing again" \
  '[ $rc -eq 0 ] && [ "$(grep -c "issue comment" "$CALLS")" = 1 ]' "rc=$rc $(cat "$work/err")"

echo
if [ "$failures" -eq 0 ]; then
  echo "all passed"
else
  echo "$failures failure(s)"
  exit 1
fi
