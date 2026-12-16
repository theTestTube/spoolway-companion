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

# --- (a2) The Azure DevOps remote MCP server template ----------------------------------------------

azure=$repo/claude-plugin/templates/tracker-slots/azure-devops-remote-mcp.md

# call_lines <slot>: every line inside a fenced block, trimmed.
call_lines() { awk '/^[ \t]*```/ { f = !f; next } f { sub(/^[ \t]+/, ""); print }' "$1"; }

# flat <file>: the text on one line, so that a phrase the template wraps is still one phrase.
flat() { tr '\n' ' ' < "$1" | sed 's/  */ /g'; }

# azure_statement_problems <slot>: a statement the template must make and does not. The fixed
# phrases are the template's own words; the page is linked, never quoted.
azure_statement_problems() {
  local f=$1 p text
  text=$(flat "$f")
  for p in 'https://learn.microsoft.com/en-us/azure/devops/mcp-server/remote-mcp-server' \
    'Azure DevOps Services only, not Azure DevOps Server' 'Authentication is Microsoft Entra ID' \
    'The parameters are undocumented' 'other than `action` is unverified' \
    '.spoolway/tracker-slots/azure-devops-remote-mcp.md' 'A consumer with this slot and no provider gets no body operation' \
    'SET-WORK-ITEM-TYPE' 'cannot hold through this slot as a barrier'; do
    grep -qF -- "$p" <<<"$text" || echo "$f: does not say \`$p\`"
  done
}

# azure_declaration_problems <slot>: a declaration above its least verified value. Nothing was
# measured against an organisation, so nothing may claim it.
azure_declaration_problems() {
  local f=$1 d
  for d in body-fidelity:unverified marker-survival:unverified citation-discovery:unverified author-association:unverified \
    state-mapping:unverified create-idempotence:none; do
    grep -qx -- "- ${d%%:*}: ${d#*:}" "$f" || echo "$f: ${d%%:*} is not ${d#*:}"
  done
}

# azure_unsupported_problems <slot>: whoami and link-item-to-code are unsupported, with a reason and no call.
azure_unsupported_problems() {
  local f=$1 id
  for id in whoami link-item-to-code; do
    section "$f" "$id" | grep -qx -- "- status: unsupported" && section "$f" "$id" | grep -q "^- notes: ." \
      && ! section "$f" "$id" | grep -q "^- call:" || echo "$f: $id is not unsupported with a reason and no call"
  done
}

# azure_tool_problems <slot>: a tool step that names a tool or an action the Microsoft page does not
# list for the wit and core toolsets, a comment edit (a comment is never edited), a `gh` step, and a
# body entry that does not begin with the provider check.
azure_tool_problems() {
  local f=$1
  call_lines "$f" | awk -v file="$f" '
    BEGIN {
      split("wit_work_item:get,get_batch,list_comments,my,list_revisions,list_for_iteration,get_type wit_work_item_write:create,update,update_batch,add_child wit_work_item_comment_write:add,update wit_work_item_link_write:link,unlink,link_to_pull_request,add_artifact_link wit_query:get,get_results,search,list", t, " ")
      for (i in t) { split(t[i], kv, ":"); acts[kv[1]] = "," kv[2] "," }
      n = split("search_workitem wit_query_by_wiql core_list_projects", o, " "); for (i = 1; i <= n; i++) plain[o[i]] = 1
    }
    /^\$ gh( |$)/ { print file ": a step runs gh: " $0; next }
    /^\$\{TRACKER_MCP_PREFIX\}/ {
      tool = $0; sub(/^\$\{TRACKER_MCP_PREFIX\}/, "", tool); sub(/[ {].*/, "", tool)
      if (tool in plain) next
      if (!(tool in acts)) { print file ": `" tool "` is not a wit or core tool of the page"; next }
      if (match($0, /"action": "[a-z_]+"/)) { a = substr($0, RSTART + 11, RLENGTH - 12) } else a = ""
      if (a == "" || index(acts[tool], "," a ",") == 0) print file ": `" tool "` has action `" a "`, not one the page lists for it"
      if (tool == "wit_work_item_comment_write" && a == "update") print file ": a comment is edited, and a comment is never edited"
    }'
  local id
  for id in read-body write-body body-matches; do
    [ "$(section "$f" "$id" | grep -m1 -A0 -F '$ ' )" = '  $ . scripts/spoolway/lib.sh && [ -n "$(companion_env TRACKER_PROVIDER)" ]' ] || echo "$f: $id does not begin with the TRACKER_PROVIDER check"
  done
}

check "the Azure DevOps template says what it must: the page, Services only, Entra ID, undocumented parameters, its copy path, no provider, the type to set, no barrier on titles" \
  '[ -z "$(azure_statement_problems "$azure")" ]' "$(azure_statement_problems "$azure" | head -5)"
check "the Azure DevOps template declares nothing above its least verified value" \
  '[ -z "$(azure_declaration_problems "$azure")" ]' "$(azure_declaration_problems "$azure" | head -5)"
check "every tool and action the Azure DevOps template calls is one the page lists, and no step runs gh or edits a comment" \
  '[ -z "$(azure_tool_problems "$azure")" ]' "$(azure_tool_problems "$azure" | head -5)"
check "the Azure DevOps template gives whoami and link-item-to-code as unsupported, each with its reason: no documented tool serves them" \
  '[ -z "$(azure_unsupported_problems "$azure")" ]' "$(azure_unsupported_problems "$azure" | head -5)"
check "the Azure DevOps template names the server and the date its tool list was read" \
  'grep -qE "^- server: the remote Azure DevOps MCP server, .* 2026-12-16" "$azure"'
check "the Azure DevOps template maps by state category and never by a state name or System.Reason" \
  'section "$azure" read-state | grep -q "by category, never by the name of the state" && section "$azure" close-item | grep -q "never written in \`System.Reason\`"'

for phrase in 'Azure DevOps Services only, not Azure DevOps Server' 'Authentication is Microsoft Entra ID' 'The parameters are undocumented' \
  'https://learn.microsoft.com/en-us/azure/devops/mcp-server/remote-mcp-server' 'A consumer with this slot and no provider gets no body operation' \
  'cannot hold through this slot as a barrier'; do
  m=$work/azure-no-statement.md
  text=$(flat "$azure"); printf '%s\n' "${text//"$phrase"/}" > "$m"
  check "mutation: the Azure DevOps template without '$phrase' fails" 'azure_statement_problems "$m" | grep -qF -- "$phrase"'
done
m=$work/azure-verified.md; sed 's/^- body-fidelity: unverified$/- body-fidelity: exact/' "$azure" > "$m"
check "mutation: a declaration raised without a measurement fails" 'azure_declaration_problems "$m" | grep -q "body-fidelity is not unverified"'
m=$work/azure-idem.md; sed 's/^- create-idempotence: none$/- create-idempotence: search-first/' "$azure" > "$m"
check "mutation: create-idempotence claimed without a measurement fails" 'azure_declaration_problems "$m" | grep -q "create-idempotence is not none"'
m=$work/azure-artifact.md; sed 's|^  \${TRACKER_MCP_PREFIX}core_list_projects .*|  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "list_for_artifact", "project": "<container>"}|' "$azure" > "$m"
check "mutation: an action of the local server that the page does not list fails" 'azure_tool_problems "$m" | grep -q "list_for_artifact"'
m=$work/azure-tool.md; sed 's|^  \${TRACKER_MCP_PREFIX}core_list_projects .*|  ${TRACKER_MCP_PREFIX}core_get_identity_ids {"searchFilter": "<answer.project>"}|' "$azure" > "$m"
check "mutation: a tool of the local server that the page does not list fails" 'azure_tool_problems "$m" | grep -q "core_get_identity_ids"'
m=$work/azure-edit-comment.md; sed '0,/"action": "add", "project": "<container>", "workItemId": <number>, "text": "<body-file>"/s//"action": "update", "project": "<container>", "workItemId": <number>, "text": "<body-file>"/' "$azure" > "$m"
check "mutation: a comment edited fails" 'azure_tool_problems "$m" | grep -q "a comment is never edited"'
m=$work/azure-gh.md; sed 's|^  \$ scripts/spoolway/issue-body.sh read .*|  $ gh issue view <ref> --json body|' "$azure" > "$m"
check "mutation: a gh step fails" 'azure_tool_problems "$m" | grep -q "a step runs gh"'
m=$work/azure-no-guard.md; awk '/^## read-body$/ { on = 1 } /^## / && !/^## read-body$/ { on = 0 } !(on && /companion_env TRACKER_PROVIDER\)" \]$/)' "$azure" > "$m"
check "mutation: a body entry with no provider check fails" 'azure_tool_problems "$m" | grep -q "read-body does not begin with the TRACKER_PROVIDER check"'
m=$work/azure-whoami.md; awk '/^## whoami$/ { on = 1; print; print ""; print "- status: supported"; print "- call:"; print ""; print "  ```text"; print "  ${TRACKER_MCP_PREFIX}wit_work_item {\"action\": \"my\", \"project\": \"<container>\"}"; print "  ```"; print ""; print "- answer: the login"; next } /^## / { on = 0 } !on' "$azure" > "$m"
check "mutation: whoami given a call that no documented tool serves fails the unsupported check" 'azure_unsupported_problems "$m" | grep -q "whoami is not unsupported"'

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
