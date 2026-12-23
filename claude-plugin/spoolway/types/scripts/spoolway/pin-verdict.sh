#!/usr/bin/env bash
# Pin verdict: one answer for whether the installed spoolway-companion matches the project's
# `.spoolway/plugin.lock`, is newer than it, or is older than it. Every gate that asks is a thin
# adapter over this: the companion's `hooks/pin-drift` and `skills/setup/setup.sh` today.
#
# Order comes from the monotonic version in the plugin's `.claude-plugin/plugin.json`, recorded in
# the lock's `version` line beside `revision`. The install's version is the `version` of the
# chosen install record in `installed_plugins.json`, which Claude Code takes from that same
# plugin.json.
#
# There is one record-picking rule for every caller: the newest user-scope record by `lastUpdated`
# in `installed_plugins.json`. Project records are ignored, so a stale project-scope record never
# changes an answer; no user-scope record is undecidable.
#
#   pin-verdict.sh <installed_plugins.json> <lock>
#       print just the verdict: `match` | `install newer` | `install older` | `undecidable`
#
# Sourcing it defines the functions and leaves the caller's shell options alone:
#
#   pin_verdict <installed_plugins.json> <lock>
#       set PIN_VERDICT, PIN_VERDICT_INSTALLED, PIN_VERDICT_LOCKED, PIN_VERDICT_REASON
#   pin_verdict_pick <installed_plugins.json> <id> <field>
#       the field of the chosen record, or nothing
#
# Every failure is `undecidable`, never `match`: no lock, a lock of another plugin, a lock with no
# `version` line, no user-scope record, or a version that is no dotted number. A lock without a
# version names `setup bump`, which writes one.

PIN_VERDICT_PLUGIN=spoolway-companion
PIN_VERDICT_ID=spoolway-companion@spoolway-companion

# pin_verdict_pick <installed_plugins.json> <id> <field>: that field of the newest user-scope
# record, or nothing. The file's absence, malformed JSON and a missing field are all nothing.
pin_verdict_pick() {
  local file=$1 id=$2 field=$3
  [ -f "$file" ] || return 0
  jq -r --arg id "$id" --arg f "$field" '
    [.plugins[$id] // [] | .[] | select(.scope == "user")]
    | sort_by(.lastUpdated // "") | last // {}
    | .[$f] // empty' "$file" 2>/dev/null || true
}

# pin_verdict_numbered <version>: succeeds for a dotted numeric version. A sha-shaped record
# version, or a lock line with no version, is not orderable.
pin_verdict_numbered() {
  case $1 in
    '' | *[!0-9.]* | .* | *..* | *.) return 1 ;;
  esac
  return 0
}

# pin_verdict_newer <a> <b>: succeeds when the dotted numeric version a is strictly newer than b.
pin_verdict_newer() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]
}

# pin_verdict <installed_plugins.json> <lock>: sets the four PIN_VERDICT globals. Always returns 0
# so a caller with `set -e` keeps its own control of the answer.
pin_verdict() {
  local installed=$1 lock=$2 locked inst plugin
  PIN_VERDICT=undecidable
  PIN_VERDICT_INSTALLED= PIN_VERDICT_LOCKED= PIN_VERDICT_REASON=
  if [ ! -f "$lock" ]; then
    PIN_VERDICT_REASON="no lock at $lock"
    return 0
  fi
  plugin=$(sed -n 's/^plugin //p' "$lock" | head -n 1)
  if [ "$plugin" != "$PIN_VERDICT_PLUGIN" ]; then
    PIN_VERDICT_REASON="the lock does not belong to $PIN_VERDICT_PLUGIN"
    return 0
  fi
  locked=$(sed -n 's/^version //p' "$lock" | head -n 1)
  inst=$(pin_verdict_pick "$installed" "$PIN_VERDICT_ID" version)
  PIN_VERDICT_LOCKED=$locked
  PIN_VERDICT_INSTALLED=$inst
  if [ -z "$locked" ]; then
    PIN_VERDICT_REASON="the lock has no version; run setup bump"
    return 0
  fi
  if [ -z "$inst" ]; then
    PIN_VERDICT_REASON="no user-scope install record of $PIN_VERDICT_ID"
    return 0
  fi
  if ! pin_verdict_numbered "$locked" || ! pin_verdict_numbered "$inst"; then
    PIN_VERDICT_REASON="cannot order \"$inst\" against \"$locked\""
    return 0
  fi
  if [ "$inst" = "$locked" ]; then
    PIN_VERDICT=match
    PIN_VERDICT_REASON="version $inst"
  elif pin_verdict_newer "$inst" "$locked"; then
    PIN_VERDICT="install newer"
  elif pin_verdict_newer "$locked" "$inst"; then
    PIN_VERDICT="install older"
  else
    PIN_VERDICT_REASON="cannot order \"$inst\" against \"$locked\""
  fi
  return 0
}

# Only when run, not sourced: print the verdict for the two arguments. A bad call is not a verdict.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  if [ $# -ne 2 ]; then
    echo "usage: pin-verdict.sh <installed_plugins.json> <lock>" >&2
    exit 64
  fi
  pin_verdict "$1" "$2"
  printf '%s\n' "$PIN_VERDICT"
fi
