#!/usr/bin/env bash
# Offline test of the lane side of the tracker slot (docs/tracker-slot.md):
#   (a) every slot file the companion ships is linted against the contract by tests/tracker-slot-lint.sh,
#       and the default GitHub slot maps every operation to a command;
#   (b) no lane prompt instructs a direct `gh issue` or issue `gh api` call: an issue is reached
#       through an operation id and the slot;
#   (c) every prompt that names an operation carries the one shared "The tracker slot" section.
# Each rule is a function of a root laid out like the repository, run on the real tree and again on
# a mutated copy that must fail, as tests/spoolway-types-lint.test.sh does.
#
# Usage: tests/spoolway-tracker-slot.test.sh [<slot file>...]   (needs bash, awk, grep, sed, cp)
#   the slot files named are linted too; the shipped ones are found by themselves: the default slot
#   under claude-plugin/spoolway/types/setup/tracker-slots/ and any slot under
#   claude-plugin/templates/tracker-slots/.

set -u

unset "${!SPOOLWAY_@}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

# shellcheck source=tracker-slot-lint.sh
. "$repo/tests/tracker-slot-lint.sh"

page=$repo/docs/tracker-slot.md
types=$repo/claude-plugin/spoolway/types/setup
default_slot=$types/tracker-slots/github.md

# --- The rules ------------------------------------------------------------------------------

# direct_issue_calls <root>: a prompt that names a `gh issue` command or a `gh api` call on an
# issue, its comments, its timeline, its sub-issues or its dependencies. Pull requests are not
# issues: `gh pr` and `gh api` on pulls pass.
direct_issue_calls() {
  grep -rnE 'gh[[:space:]]+issue([[:space:]]|$)|gh[[:space:]]+api[^`]*(issues|/comments|timeline|sub_issues|dependencies)' \
    "$1/claude-plugin/spoolway/types/setup/prompts" 2> /dev/null | grep -vE 'gh[[:space:]]+api[^`]*/pulls/'
}

# section_of <prompt>: the "The tracker slot" section, heading to the next heading.
section_of() { awk '/^## The tracker slot$/ { on = 1; print; next } on && /^## / { on = 0 } on' "$1"; }
# text_without_section <prompt>: the prompt without that section.
text_without_section() { awk '/^## The tracker slot$/ { on = 1; next } on && /^## / { on = 0 } !on' "$1"; }

# hyphen_ops_regex: the operation ids of the contract that have a hyphen, as an alternation. A
# prompt "names an operation" when one of them is in backticks outside the section. `comment`,
# `whoami` and `capabilities` are common words and are not counted on their own.
hyphen_ops_regex() { contract_ops "$page" | grep -- - | grep -v '^link-item-to-code$' | paste -sd'|' -; }

# slot_section_problems <root>: a prompt that names an operation and lacks the section, carries it
# twice, or carries a section that differs from the one of architecting-chart; and a prompt of the
# list below that does not carry it at all.
slot_section_problems() {
  local p=$1/claude-plugin/spoolway/types/setup/prompts ref f name uses has re
  re=$(hyphen_ops_regex)
  ref=$(section_of "$p/architecting-chart/PROMPT.md")
  [ -n "$ref" ] || { echo "architecting-chart: carries no 'The tracker slot' section to compare with"; return 0; }
  for f in "$p"/*/PROMPT.md; do
    [ -L "$(dirname "$f")" ] && continue
    name=$(basename "$(dirname "$f")")
    uses=$(text_without_section "$f" | grep -oE "\`($re)\`" | sort -u | tr '\n' ' ')
    has=$(grep -c '^## The tracker slot$' "$f")
    if [ -n "$uses" ] && [ "$has" != 1 ]; then echo "$name: names ${uses% } but carries $has 'The tracker slot' sections"; fi
    if [ "$has" = 1 ] && [ "$(section_of "$f")" != "$ref" ]; then echo "$name: its 'The tracker slot' section differs from architecting-chart's"; fi
  done
  for name in $slot_prompts; do
    grep -q '^## The tracker slot$' "$p/$name/PROMPT.md" 2> /dev/null || echo "$name: is a prompt that reads or changes issues and carries no 'The tracker slot' section"
  done
}

# The prompts that read or change an issue: the contract's list of lane prompts that read an item
# live, and feeding-back-route, which searches and reads items.
slot_prompts="architecting-artifact architecting-chart architecting-recall architecting-resolve architecting-spec
developing-dod developing-implement developing-review developing-unblock
feeding-back-architecture feeding-back-intake feeding-back-route feeding-back-urgent-intake
materializing-document materializing-grill materializing-recall materializing-tickets materializing-triage"

# section <slot> <id>: one section of a slot file, heading included.
section() { awk -v id="$2" '/^## / { on = ($0 == "## " id) } on' "$1"; }
# slot_has_fields <slot> <id> <fields>: the gh issue view of the section reads every field named.
slot_has_fields() {
  local line fields k
  line=$(section "$1" "$2" | grep -m1 'gh issue view') || return 1
  fields=${line##*--json }
  for k in $3; do case ",$fields," in *",$k,"*) ;; *) return 1 ;; esac; done
}
# slots_all_have <slot> <ids> <pattern>: the section of every id holds the pattern, as a fixed string.
slots_all_have() {
  local id
  for id in $2; do section "$1" "$id" | grep -qF -- "$3" || return 1; done
}

# --- (a) The slot files ------------------------------------------------------------------------

ops=$(contract_ops "$page")
check "the contract page lists its operations, 22 or more" '[ "$(wc -l <<<"$ops")" -ge 22 ] && grep -qx capabilities <<<"$ops" && grep -qx link-item-to-code <<<"$ops"'
check "the contract page lists the six declarations and their values" \
  '[ "$(contract_declarations "$page" | wc -l)" -eq 6 ] && contract_declarations "$page" | grep -qx "create-idempotence keyed search-first none"'
check "the contract page lists the input names a slot may use" 'contract_inputs "$page" | grep -qx ref && contract_inputs "$page" | grep -qx other-number'

slots=("$default_slot")
for f in "$repo"/claude-plugin/templates/tracker-slots/*.md; do [ -f "$f" ] && slots+=("$f"); done
for f in "$@"; do slots+=("$f"); done
for f in "${slots[@]}"; do
  rel=${f#"$repo"/}
  check "the slot $rel is a slot file the contract accepts" '[ -z "$(slot_lint "$f")" ]' "$(slot_lint "$f" | head -5)"
done

check "types.manifest ships the default slot, as .spoolway/tracker-slots/github.md" \
  'grep -qP "^100644 [0-9a-f]{64}\t\.spoolway/tracker-slots/github\.md$" "$repo/claude-plugin/spoolway/types.manifest"'

# The default slot: every operation but the optional one is supported, as a command, and the
# commands keep the flags and fields the prompts used before the slot.
for id in $(grep -vx -e link-item-to-code -e capabilities <<<"$ops"); do
  check "the default slot supports $id" 'section "$default_slot" "$id" | grep -qx -- "- status: supported"'
done
check "the default slot gives link-item-to-code as unsupported, with its reason" \
  'section "$default_slot" link-item-to-code | grep -qx -- "- status: unsupported" && section "$default_slot" link-item-to-code | grep -q "^- notes: ."'
check "the default slot has no tool call: every step is a shell command" \
  '! awk "/^  \`\`\`/ { f = !f; next } f && NF && !/^  \\$ /" "$default_slot" | grep -q .'
check "the default slot declares exact bodies and search-first creates are not claimed" \
  'grep -qx -- "- body-fidelity: exact" "$default_slot" && grep -qx -- "- create-idempotence: none" "$default_slot"'
check "read-thread reads the fields the prompts read: state, labels, body, comments and createdAt" \
  'slot_has_fields "$default_slot" read-thread "state labels body comments createdAt"'
check "the default slot's body entries go through issue-body.sh" \
  'slots_all_have "$default_slot" "read-body write-body body-matches" "scripts/spoolway/issue-body.sh"'
check "the default slot's list entries take the state and the limit as inputs" \
  'slots_all_have "$default_slot" "search-items list-items" "--state <state>" && slots_all_have "$default_slot" "search-items list-items" "--limit <limit>"'
check "the default slot's create, comment and label entries keep the gh flags" \
  'section "$default_slot" create-item | grep -q -- "gh issue create --repo <container> --title <title> --body-file <body-file> --label <label>" && section "$default_slot" comment | grep -q -- "gh issue comment <ref> --body-file <body-file>" && section "$default_slot" edit-labels | grep -q -- "--add-label <label> --remove-label <label>"'

# A copy of the default slot to break, one rule at a time. drop_section <file> <id>; the edits below
# are sed on a section, or an append.
mutant() { local m="$work/$1.md"; cp "$default_slot" "$m"; echo "$m"; }
drop_section() { awk -v id="$2" '/^## / { skip = ($0 == "## " id) } !skip' "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
in_section() { sed -i "/^## $2\$/,/^## /{$3}" "$1"; }

m=$(mutant no-whoami); drop_section "$m" whoami
check "mutation: a slot with no section for an operation fails" 'slot_lint "$m" | grep -q "no \`## whoami\` section"'
m=$(mutant no-optional); drop_section "$m" link-item-to-code
check "a slot may leave link-item-to-code out" '[ -z "$(slot_lint "$m")" ]' "$(slot_lint "$m")"
m=$(mutant twice); { echo; section "$default_slot" whoami; } >> "$m"
check "mutation: a section twice fails" 'slot_lint "$m" | grep -q "whoami: the section appears more than once"'
m=$(mutant late-section); printf '\n## Changes\n\nA section after the operations.\n' >> "$m"
check "a section other than an operation may come after them" '[ -z "$(slot_lint "$m")" ]' "$(slot_lint "$m")"
m=$(mutant early-section); sed -i 's/^## parse-ref$/## Changes\n\nText.\n\n## parse-ref/' "$m"
check "mutation: a section before an operation, which is no operation, fails" 'slot_lint "$m" | grep -q "comes after the section"'
m=$(mutant capabilities); printf '\n## capabilities\n\n- status: supported\n' >> "$m"
check "mutation: a capabilities section fails" 'slot_lint "$m" | grep -q "capabilities: has no section"'
m=$(mutant foreign-input); in_section "$m" read-state 's/<ref>/<issue>/'
check "mutation: an input the contract does not name fails" 'slot_lint "$m" | grep -q "<issue>\` is not an input"'
m=$(mutant answer-input); in_section "$m" link-items 's/<answer.id>/<answer>/'
check "mutation: <answer> without a field fails" 'slot_lint "$m" | grep -q "<answer>\` is not an input"'
m=$(mutant tool-no-prefix); in_section "$m" read-labels 's|^  \$ gh issue view <ref> --json labels$|  get_labels {"ref": "<ref>"}|'
check "mutation: a tool call without the prefix fails" 'slot_lint "$m" | grep -q "neither"'
m=$(mutant tool-with-prefix); in_section "$m" read-labels 's|^  \$ gh issue view <ref> --json labels$|  ${TRACKER_MCP_PREFIX}get_labels {"ref": "<ref>"}|'
check "a tool call that begins the prefix passes" '[ -z "$(slot_lint "$m")" ]' "$(slot_lint "$m")"
m=$(mutant literal-prefix); in_section "$m" read-labels 's|^  \$ gh issue view <ref> --json labels$|  mcp__acme_tracker__get_labels {"ref": "<ref>"}|'
check "mutation: a literal MCP tool prefix fails" 'slot_lint "$m" | grep -q "literal MCP tool prefix"'
m=$(mutant other-variable); in_section "$m" whoami 's|^  \$ gh api user --jq .login$|  $ gh api user --hostname ${HOST} --jq .login|'
check "mutation: a variable other than the prefix fails" 'slot_lint "$m" | grep -q "is not \${TRACKER_MCP_PREFIX}"'
m=$(mutant no-declaration); sed -i '/^- state-mapping: verified$/d' "$m"
check "mutation: a missing declaration fails" 'slot_lint "$m" | grep -q "no \`state-mapping:\` line"'
m=$(mutant bad-declaration); sed -i 's/^- body-fidelity: exact$/- body-fidelity: byte-exact/' "$m"
check "mutation: a declaration value outside the contract table fails" 'slot_lint "$m" | grep -q "body-fidelity: byte-exact"'
m=$(mutant normalised); sed -i 's/^- body-fidelity: exact$/- body-fidelity: normalised/' "$m"
check "every value of the contract's table is accepted" '[ -z "$(slot_lint "$m")" ]' "$(slot_lint "$m")"
m=$(mutant contract-2); sed -i 's/^- contract: 1$/- contract: 2/' "$m"
check "mutation: a contract version other than 1 fails" 'slot_lint "$m" | grep -q "not \`1\`"'
m=$(mutant no-server); sed -i '/^- server: /d' "$m"
check "mutation: a slot with no server line fails" 'slot_lint "$m" | grep -q "no \`server:\` line"'
m=$(mutant no-declarations); sed -i 's/^## Declarations$/## Declared/' "$m"
check "mutation: a slot with no Declarations section fails" 'slot_lint "$m" | grep -q "no \`## Declarations\` section"'
m=$(mutant no-call); in_section "$m" read-state '/^- call:$/d'
check "mutation: a supported operation with no call fails" 'slot_lint "$m" | grep -q "read-state: supported but has no \`- call:\`"'
m=$(mutant no-answer); in_section "$m" read-state '/^- answer:/d'
check "mutation: a supported operation with no answer fails" 'slot_lint "$m" | grep -q "read-state: supported but has no \`- answer:\`"'
m=$(mutant no-status); in_section "$m" read-state '/^- status:/d'
check "mutation: an operation with no status fails" 'slot_lint "$m" | grep -q "read-state: no \`- status:\` line"'
m=$(mutant unsupported-call); in_section "$m" whoami 's/^- status: supported$/- status: unsupported/'
check "mutation: an unsupported operation that has a call fails" 'slot_lint "$m" | grep -q "whoami: unsupported but has a \`- call:\`"'
m=$(mutant unsupported-ok); drop_section "$m" whoami; printf '\n## whoami\n\n- status: unsupported\n- notes: the tracker has no such call\n' >> "$m"
check "an unsupported operation with a note and no call passes" '[ -z "$(slot_lint "$m")" ]' "$(slot_lint "$m")"
m=$(mutant body-tool); in_section "$m" read-body 's|^  \$ scripts/spoolway/issue-body.sh read .*$|  ${TRACKER_MCP_PREFIX}get_body {"ref": "<ref>"}|'
check "mutation: a body operation as a tool call fails" 'slot_lint "$m" | grep -q "read-body: a body operation is a shell command"'
m=$(mutant empty-call); in_section "$m" whoami '/^  \$ gh api user/d'
check "mutation: a call block with no step fails" 'slot_lint "$m" | grep -q "whoami: its \`- call:\` block holds no step"'
m=$(mutant bad-bytes); printf '\n\xff\xfe\n' >> "$m"
check "mutation: a slot that is not UTF-8 fails" 'slot_lint "$m" | grep -q "not valid UTF-8"'

# A contract page that lists another operation makes a slot without it fail: the ids are the page's.
m=$work/page.md; cp "$page" "$m"; sed -i 's/^| \[`link-item-to-code`\](#link-item-to-code) |/| [`frobnicate`](#frobnicate) | an operation this slot lacks |\n&/' "$m"
check "an operation id of the contract page, not of this test, is required of a slot" 'slot_lint "$default_slot" "$m" | grep -q "no \`## frobnicate\` section"'

# --- (b) No direct gh issue call in a prompt ---------------------------------------------------

check "no lane prompt instructs a gh issue or issue gh api call" '[ -z "$(direct_issue_calls "$repo")" ]' "$(direct_issue_calls "$repo" | head -5)"

pmutant() { # pmutant <name> <prompt>: a copy of the types under $work/<name>, its root on stdout
  local d="$work/$1"
  mkdir -p "$d/claude-plugin/spoolway"
  cp -r "$repo/claude-plugin/spoolway/types" "$d/claude-plugin/spoolway/types"
  echo "$d"
}
prompt_of() { echo "$1/claude-plugin/spoolway/types/setup/prompts/$2/PROMPT.md"; }

n=0
for line in 'Read it with `gh issue view 3 --json body`.' 'Run gh issue list --state open.' 'Then gh issue close 4.' \
  'Run `gh api repos/o/r/issues/3/comments --paginate`.' 'Run `gh api repos/o/r/issues/3/timeline`.' \
  'Run `gh api -X POST repos/o/r/issues/3/sub_issues -F sub_issue_id=5`.' 'Run `gh api repos/o/r/issues/3/dependencies/blocked_by`.'; do
  n=$((n + 1))
  m=$(pmutant "direct-$n")
  printf '%s\n' "$line" >> "$(prompt_of "$m" materializing-grill)"
  check "mutation: '$line' in a prompt fails" '[ -n "$(direct_issue_calls "$m")" ]'
done
m=$(pmutant direct-prohibition)
printf 'Never run gh issue create yourself.\n' >> "$(prompt_of "$m" developing-report)"
check "mutation: a prohibition that names gh issue fails too: a prompt says it without naming the tool" '[ -n "$(direct_issue_calls "$m")" ]'
m=$(pmutant direct-pr)
printf 'Run `gh pr list --state open` and `gh pr view 3 --json comments`, and `gh api repos/o/r/pulls/3/comments`.\n' >> "$(prompt_of "$m" feeding-back-intake)"
check "a gh pr command and a gh api call on pulls pass" '[ -z "$(direct_issue_calls "$m")" ]' "$(direct_issue_calls "$m")"

# --- (c) Every prompt that names an operation carries the shared section -----------------------

check "no prompt that names an operation lacks the shared section, and they all carry the same" '[ -z "$(slot_section_problems "$repo")" ]' "$(slot_section_problems "$repo" | head -5)"
ref=$(section_of "$(prompt_of "$repo" architecting-chart)")
for phrase in 'companion_env TRACKER_SLOT' '.spoolway/tracker-slots/github.md' 'companion_env TRACKER_MCP_PREFIX' '`docs/agents/issue-tracker.md`' \
  '`docs/agents/triage-labels.md`' 'never fall back to `gh`' '`unsupported`' "slot's \`server:\` line" 'is not at its verified value' \
  'With `body-fidelity: unverified`, change no body' 'the `pi` lanes' 'Unverified: whether'; do
  check "the shared section says: $phrase" 'grep -qF -- "$phrase" <<<"$ref"'
done
check "the shared section says what an unset key means and what a missing default file means" \
  'grep -q "^- Empty: the slot is \`.spoolway/tracker-slots/github.md\`. If that file is missing" <<<"$ref" && grep -qF "for a person:" <<<"$ref"'

m=$(pmutant no-section)
awk '/^## The tracker slot$/ { skip = 1; next } skip && /^## / { skip = 0 } !skip' "$(prompt_of "$m" developing-review)" > "$m/x" && mv "$m/x" "$(prompt_of "$m" developing-review)"
check "mutation: a prompt that names an operation and has no section fails" 'slot_section_problems "$m" | grep -q "^developing-review: "'
m=$(pmutant section-twice)
section_of "$(prompt_of "$m" developing-dod)" >> "$(prompt_of "$m" developing-dod)"
check "mutation: a prompt with the section twice fails" 'slot_section_problems "$m" | grep -q "^developing-dod: names .* but carries 2"'
m=$(pmutant section-differs)
sed -i 's/never fall back to `gh`/fall back to `gh`/' "$(prompt_of "$m" materializing-tickets)"
check "mutation: a section that differs from the others fails" 'slot_section_problems "$m" | grep -q "^materializing-tickets: its .* differs"'
m=$(pmutant new-prompt)
mkdir -p "$m/claude-plugin/spoolway/types/setup/prompts/developing-extra"
printf '# developing-extra\n\nRead the issue with `read-thread` and open one with `create-item`.\n' > "$(prompt_of "$m" developing-extra)"
check "mutation: a new prompt that names operations and has no section fails" 'slot_section_problems "$m" | grep -q "^developing-extra: "'
m=$(pmutant plain-prompt)
mkdir -p "$m/claude-plugin/spoolway/types/setup/prompts/developing-plain"
printf '# developing-plain\n\nRun the checks and report a pass.\n' > "$(prompt_of "$m" developing-plain)"
check "a prompt that names no operation needs no section" '[ -z "$(slot_section_problems "$m")" ]' "$(slot_section_problems "$m")"
m=$(pmutant section-in-report)
printf '%s\n' "$ref" >> "$(prompt_of "$m" developing-report)"
check "a prompt that names no operation may still carry the section, if it is the shared one" '[ -z "$(slot_section_problems "$m")" ]' "$(slot_section_problems "$m")"

# --- (d) The task templates accept a ticket that is not a github.com URL -----------------------

for t in architecting developing feeding-back feeding-back-urgent materializing; do
  f=$types/templates/tasks/$t.md
  check "the $t template names the ticket as the item's URL as the tracker gives it, GitHub's form as the example" \
    'grep -q "^  ticket: <the item.s full URL as the tracker gives it, such as https://github.com/<owner>/<repo>/issues/<n>>" "$f"'
done

echo
if [ "$failures" -eq 0 ]; then
  echo "all passed"
else
  echo "$failures failed"
  exit 1
fi
