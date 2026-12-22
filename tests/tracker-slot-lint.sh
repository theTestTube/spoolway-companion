#!/usr/bin/env bash
# Lints a tracker slot file against the contract page (docs/tracker-slot.md): the operation ids, the
# declarations and the slot file format are all read from that page, so a slot written for the
# contract is checked by the contract and by nothing kept here. It prints one problem per line and
# exits 1 when there is any; a slot with none prints nothing and exits 0.
#
# Usage: tests/tracker-slot-lint.sh <slot-file>... [-c <contract page>]
#   the contract page defaults to docs/tracker-slot.md of this repository.
# Sourced instead, it defines slot_lint <slot-file> [<contract page>] and the contract readers, which
# tests/spoolway-tracker-slot.test.sh uses. Needs bash, awk, grep and sed.
#
# What it checks, for each slot file:
#   - a title, and a `## Declarations` section with `contract: 1`, a `server:` line and one value
#     from the contract's table for each of the six declarations;
#   - a `## <id>` section for every operation id of the contract, each at most once, spelled as the
#     id; only `link-item-to-code` may be left out, and `capabilities` has none; other sections
#     come after the operations;
#   - in each section a `status:` of supported or unsupported; supported has a `call:` fenced block
#     of steps and an `answer:` line, unsupported has no call and a `notes:` line;
#   - in a call, a step is `$ <shell command>` or a tool call that begins `${TRACKER_MCP_PREFIX}`, an
#     input is one of the names the contract lists (or `<answer.field>`), and the slot holds no other
#     `${...}` and no literal MCP tool prefix;
#   - the entries of `read-body`, `write-body` and `body-matches` are shell commands only.

contract_default="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/docs/tracker-slot.md"

# contract_ops <page>: the operation ids of the page's table, one per line, in its order.
contract_ops() { sed -nE 's/^\| \[`([a-z]+(-[a-z]+)*)`\]\(#[^)]*\) \|.*/\1/p' "$1"; }

# contract_declarations <page>: one line per declaration, `<name> <value> <value>...`.
contract_declarations() {
  awk '/^\| Declaration \| Values \|$/ { on = 1; next } on && /^\|---/ { next }
    on && /^\| `/ { n = $2; gsub(/`/, "", n); v = $0; sub(/^\| `[^`]*` \| /, "", v); gsub(/[`,|]/, "", v); gsub(/ +/, " ", v); sub(/ +$/, "", v); print n " " v; next }
    on { on = 0 }' "$1"
}

# contract_inputs <page>: the input names the format bullet lists, without brackets, one per line.
contract_inputs() {
  awk '/^- Inputs are written / { on = 1 } on && /^- / && !/^- Inputs are written / { on = 0 }
    on { while (match($0, /`<[a-z]+(-[a-z]+)*>`/)) { v = substr($0, RSTART + 2, RLENGTH - 4); if (v != "name") print v; $0 = substr($0, RSTART + RLENGTH) } }' "$1"
}

# slot_lint <slot-file> [<contract page>]: the problems, one per line, each starting with the file.
slot_lint() {
  local slot=$1 page=${2:-$contract_default}
  [ -r "$slot" ] || { echo "$slot: cannot be read"; return 0; }
  [ -r "$page" ] || { echo "$slot: the contract page $page cannot be read"; return 0; }
  local ops decls names
  ops=$(contract_ops "$page" | tr '\n' ' ')
  decls=$(contract_declarations "$page" | tr '\n' ';')
  names=$(contract_inputs "$page" | tr '\n' ' ')
  [ -n "$ops" ] && [ -n "$decls" ] && [ -n "$names" ] || { echo "$slot: the contract page $page lists no operations, declarations or inputs"; return 0; }
  iconv -f UTF-8 -t UTF-8 "$slot" > /dev/null 2>&1 || echo "$slot: is not valid UTF-8"
  grep -q $'\xef\xbf\xbd' "$slot" && echo "$slot: holds U+FFFD"
  grep -qE 'mcp__' "$slot" && echo "$slot: holds a literal MCP tool prefix: write \${TRACKER_MCP_PREFIX}"
  awk -v file="$slot" -v ops="$ops" -v decls="$decls" -v names="$names" '
    function bad(m) { print file ": " m }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function finish(   id) {
      if (sec == "") return
      if (sec == "Declarations" || sec == "capabilities") return
      if (!(sec in isop)) return
      if (!(sec in count) || count[sec] != 1) return
      id = sec
      if (status == "") bad("## " id ": no `- status:` line")
      else if (status != "supported" && status != "unsupported") bad("## " id ": status is `" status "`, not supported or unsupported")
      if (status == "supported") {
        if (!hascall) bad("## " id ": supported but has no `- call:`")
        else if (steps == 0) bad("## " id ": its `- call:` block holds no step")
        if (!hasanswer) bad("## " id ": supported but has no `- answer:`")
      }
      if (status == "unsupported") {
        if (hascall) bad("## " id ": unsupported but has a `- call:`")
        if (!hasnotes) bad("## " id ": unsupported but has no `- notes:` saying why")
      }
    }
    BEGIN {
      n = split(ops, o, " "); for (i = 1; i <= n; i++) { isop[o[i]] = 1; order[++k] = o[i] }
      n = split(decls, d, ";"); for (i = 1; i <= n; i++) if (d[i] != "") { split(d[i], dv, " "); dname[dv[1]] = 1; dlist = dlist " " dv[1]; dvals[dv[1]] = " " substr(d[i], length(dv[1]) + 2) " " }
      n = split(names, nm, " "); for (i = 1; i <= n; i++) okname[nm[i]] = 1
    }
    /^[ \t]*```/ { if (infence) { if (incall) callclosed = 1; infence = 0; incall = 0 } else { infence = 1; incall = hascall && !callclosed }; next }
    infence {
      line = trim($0)
      if (!incall || line == "") next
      steps++
      shell = (line ~ /^\$ /)
      if (!shell && line !~ /^\$\{TRACKER_MCP_PREFIX\}[A-Za-z0-9_]+( |$)/) bad("## " sec ": the step `" line "` is neither `$ <command>` nor a tool call that begins ${TRACKER_MCP_PREFIX}")
      if (!shell && (sec == "read-body" || sec == "write-body" || sec == "body-matches")) bad("## " sec ": a body operation is a shell command that moves files, never a tool call")
      rest = line
      while (match(rest, /\$\{[^}]*\}/)) {
        if (substr(rest, RSTART, RLENGTH) != "${TRACKER_MCP_PREFIX}") bad("## " sec ": `" substr(rest, RSTART, RLENGTH) "` is not ${TRACKER_MCP_PREFIX}")
        rest = substr(rest, RSTART + RLENGTH)
      }
      rest = line
      while (match(rest, /<[A-Za-z][A-Za-z0-9.-]*>/)) {
        nmx = substr(rest, RSTART + 1, RLENGTH - 2)
        if (!(nmx in okname) && nmx !~ /^answer\.[a-z]+(-[a-z]+)*$/) bad("## " sec ": `<" nmx ">` is not an input the contract names")
        rest = substr(rest, RSTART + RLENGTH)
      }
      next
    }
    /^# / && !title { title = 1; next }
    /^## / {
      finish()
      sec = trim(substr($0, 4)); status = ""; hascall = 0; hasanswer = 0; hasnotes = 0; steps = 0; callclosed = 0
      count[sec]++
      if (count[sec] == 2) bad("## " sec ": the section appears more than once")
      if (sec == "Declarations") { seendecl = 1 }
      else if (sec == "capabilities") bad("## capabilities: has no section; Declarations is the slot'"'"'s capabilities")
      else if (sec in isop) { if (unknownbefore != "") bad("## " sec ": comes after the section `" unknownbefore "`, which no operation is called; other sections go after the operations") }
      else if (unknownbefore == "") unknownbefore = sec
      next
    }
    sec == "Declarations" && /^- [a-z-]+:/ {
      key = $0; sub(/^- /, "", key); val = key; sub(/:.*/, "", key); sub(/^[^:]*:[ \t]*/, "", val); val = trim(val)
      decl[key] = val; next
    }
    sec in isop && /^- status:/ { status = trim(substr($0, 10)); next }
    sec in isop && /^- call:/ { hascall = 1; next }
    sec in isop && /^- answer:/ { hasanswer = 1; next }
    sec in isop && /^- notes:/ { hasnotes = 1; next }
    END {
      finish()
      if (!title) bad("no `# <name>` title line")
      if (!seendecl) bad("no `## Declarations` section")
      else {
        if (decl["contract"] != "1") bad("Declarations: `contract` is `" decl["contract"] "`, not `1`")
        if (decl["server"] == "") bad("Declarations: no `server:` line")
        n = split(dlist, dl, " ")
        for (i = 1; i <= n; i++) {
          if (!(dl[i] in decl)) bad("Declarations: no `" dl[i] ":` line")
          else if (index(dvals[dl[i]], " " decl[dl[i]] " ") == 0) bad("Declarations: `" dl[i] ": " decl[dl[i]] "` is not one of" dvals[dl[i]])
        }
      }
      for (i = 1; i <= k; i++) {
        id = order[i]
        if (id == "capabilities" || id == "link-item-to-code") continue
        if (!(id in count)) bad("no `## " id "` section")
      }
    }
  ' "$slot"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -u
  page=$contract_default
  files=()
  while [ $# -gt 0 ]; do
    case $1 in
      -c) page=${2:?-c needs a contract page}; shift 2 ;;
      *) files+=("$1"); shift ;;
    esac
  done
  [ ${#files[@]} -gt 0 ] || { echo "usage: tests/tracker-slot-lint.sh <slot-file>... [-c <contract page>]" >&2; exit 64; }
  problems=0
  for f in "${files[@]}"; do
    out=$(slot_lint "$f" "$page")
    [ -z "$out" ] || { printf '%s\n' "$out"; problems=1; }
  done
  exit "$problems"
fi
