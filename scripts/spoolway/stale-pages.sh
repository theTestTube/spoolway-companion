#!/usr/bin/env bash
# The stale-pages gate: a page that cites a path deleted or changed since its pin.
#
# It is the default `PAGES_GATE` (`scripts/spoolway/pins.sh`), shipped as a type beside
# `stale-pages-stub.sh`, and a consumer with pages may take it. It reads the pages directory from
# `PAGES_DIR` and names no project, product or repository.
#
#   STALE_PAGES_RECORDS=1  the record contract `scripts/spoolway/pins.sh` documents: one TAB
#                          separated record per page, then a closing `=== GREEN` or `=== RED`.
#                          Without it the gate prints one prose line per page.
#   STALE_PAGES_SCOPE=branch  judge every page at `STALE_PAGES_BASE` as well, so a red this branch
#                          caused is `owed-by branch` and one only the base carries is `owed-by
#                          base`, reported and never blocking. Unset: the full gate.
#   STALE_PAGES_BASE       the commit the branch left its base at (branch scope).
#   GATES_ROOT             the checkout measured; default: this script's repository.
#
# A page's pin is its `verified_commit:` when it carries one, else its `source_commit:`. A cited
# path is a backticked token that resolved to a file of this repository in the pin's tree, as a
# full path, a path suffix or a bare basename. Tokens that never resolved there (another
# repository's files, globs, prose) are not this gate's concern, and neither are anchored mentions
# (`<name>@<rev>:<path>`) or paths under the pages directory.
#
#   deleted  the token resolved at the pin and resolves to nothing now
#   changed  the token resolved to exactly one path at the pin, and that path differs now
#
# The fix is to read `git diff <pin> -- <paths>` against the page, then either move
# `verified_commit` (the page still holds) or recompile it. `pins.sh` runs this gate in records
# mode; it exits 1 when a record is owed by the branch, and 0 when its reds are all owed by the
# base or there is none.
#
# The verdict depends only on the tree being measured: no dates, no moving refs. It needs the
# pin's objects (asked of origin once when missing), so a shallow clone turns a page RED rather
# than skipping it. A pin that is not an ancestor of HEAD, as after a squash merge, is judged the
# same way: GREEN while no cited path differs from the pin's, RED naming the path otherwise.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

root=${GATES_ROOT:-$(cd "$here/../.." && pwd)}
cd "$root"

pages_dir=$(companion_env PAGES_DIR)
pages_dir=${pages_dir#./}
pages_dir=${pages_dir%/}
if [ -z "$pages_dir" ]; then
  printf '=== GREEN — no pages directory is named (PAGES_DIR)\n'
  exit 0
fi

scope=${STALE_PAGES_SCOPE:-all}
records_mode=${STALE_PAGES_RECORDS:-}
records=()
rec_red=0
n_pages=0

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# stale_fm <file> <key>: a 40-hex frontmatter value, or nothing.
stale_fm() {
  awk -v key="$2" '
    $0 == "---" { if (++fences == 2) exit; next }
    fences == 0 { exit }
    index($0, key ":") == 1 {
      v = substr($0, length(key) + 2); gsub(/[[:space:]"]/, "", v)
      if (v ~ /^[0-9a-f]+$/ && length(v) == 40) print v
      exit
    }' "$1"
}

# stale_tokens <file>: the backticked tokens that could be a path.
stale_tokens() {
  grep -o -E '`[^` ]+`' "$1" | tr -d '`' \
    | grep -E '[./]' | grep -v -E '@[^:]*:|[*<>{}$]|^https?:|^[~/]|^\.\./' | sort -u || true
}

# stale_resolve <tokens> <pin tree> <tree now>: per token that resolved at the pin, one line
#   <token> TAB <paths at the pin, space-separated> TAB <paths now, space-separated>
stale_resolve() {
  awk -F'\t' '
    function index_path(p, full, suf,    i) {
      full[p] = 1
      for (i = index(p, "/"); i > 0; ) {
        p = substr(p, i + 1)
        # compare with "", never `p in suf`: mawk creates suf[p] for the assignment before the ternary reads it
        suf[p] = (suf[p] == "") ? full_name : suf[p] " " full_name
        i = index(p, "/")
      }
    }
    FILENAME == ARGV[1] { tokens[++n] = $0; next }
    FILENAME == ARGV[2] { full_name = $0; index_path($0, pin_full, pin_suf); next }
    { full_name = $0; index_path($0, now_full, now_suf) }
    END {
      for (i = 1; i <= n; i++) {
        t = tokens[i]
        at_pin = (t in pin_full) ? t : pin_suf[t]
        if (at_pin == "") continue
        now = (t in now_full) ? t : now_suf[t]
        printf "%s\t%s\t%s\n", t, at_pin, now
      }
    }' "$1" "$2" "$3"
}

# stale_join: its arguments joined with `;`, the record's path separator.
stale_join() { local IFS=';'; printf '%s' "$*"; }

# stale_emit <slug> <pin> <pin-in-history> <deleted> <changed> <owed-by> <compile-proof>: the
# contract's record in records mode; one prose line otherwise. A record owed by the branch sets
# `rec_red`, which is what the closing line and the exit code answer for.
stale_emit() {
  local slug=$1 pin=$2 hist=$3 del=$4 chg=$5 owed=$6 proof=$7
  [ "$owed" != branch ] || rec_red=1
  if [ -n "$records_mode" ]; then
    records+=("$slug"$'\t'"$pin"$'\t'"$hist"$'\t'"$del"$'\t'"$chg"$'\t'"$owed"$'\t'"$proof")
    return 0
  fi
  local reason=""
  [ -z "$del" ] || reason="deleted: $del"
  [ -z "$chg" ] || reason="$reason${reason:+; }changed: $chg"
  if [ "$owed" = none ]; then
    printf 'stale-pages/%s GREEN (no cited path deleted or changed since %s)\n' "$slug" "${pin:0:7}"
  else
    printf 'stale-pages/%s RED (owed by %s: %s)\n' "$slug" "$owed" "${reason:-red}"
  fi
}

# Tracked files present on disk, so an uncommitted deletion counts, without the pages themselves.
comm -23 <(git -C "$root" ls-files | LC_ALL=C sort) \
  <(git -C "$root" ls-files --deleted | LC_ALL=C sort) \
  | grep -v "^$pages_dir/" > "$tmp/now" || true

if [ "$scope" = branch ]; then
  base=${STALE_PAGES_BASE:-}
  if [ -z "$base" ] || ! git -C "$root" diff --name-only "$base" > "$tmp/branch" 2> /dev/null; then
    echo "ENVIRONMENT: the stale-pages gate has no base to compare the branch against (STALE_PAGES_BASE)" >&2
    exit 2
  fi
fi

for page in "$pages_dir"/*.md; do
  [ -f "$page" ] || continue
  slug=$(basename "$page" .md)
  case $slug in _*) continue ;; esac
  n_pages=$((n_pages + 1))
  pin=$(stale_fm "$page" verified_commit)
  [ -n "$pin" ] || pin=$(stale_fm "$page" source_commit)
  if [ -z "$pin" ]; then
    stale_emit "$slug" "" "false" "" "" branch "n/a"
    continue
  fi
  if ! git -C "$root" cat-file -e "$pin^{commit}" 2> /dev/null; then
    # A squash-merged branch leaves its commits on origin only: ask for the pin once.
    if git -C "$root" remote get-url origin > /dev/null 2>&1; then
      timeout 30 git -C "$root" fetch -q origin "$pin" > /dev/null 2>&1 < /dev/null || true
    fi
  fi
  if ! git -C "$root" cat-file -e "$pin^{commit}" 2> /dev/null; then
    stale_emit "$slug" "$pin" "false" "" "" branch "n/a"
    continue
  fi
  pin_hist=true
  git -C "$root" merge-base --is-ancestor "$pin" HEAD 2> /dev/null || pin_hist=false
  stale_tokens "$page" > "$tmp/tokens"
  git -C "$root" ls-tree -r --name-only "$pin" | grep -v "^$pages_dir/" > "$tmp/pin" || true
  deleted=() changed=() paths=()
  while IFS=$'\t' read -r token at_pin now; do
    if [ -z "$now" ]; then
      # Every path the token resolved to at the pin is gone now.
      for p in $at_pin; do deleted+=("$p"); done
    elif [[ $at_pin != *' '* ]]; then
      paths+=("$at_pin")
    fi
  done < <(stale_resolve "$tmp/tokens" "$tmp/pin" "$tmp/now")
  if [ "${#paths[@]}" -gt 0 ]; then
    while IFS= read -r p; do
      [ -n "$p" ] && changed+=("$p")
    done < <(git -C "$root" diff --name-only "$pin" -- "${paths[@]}" | LC_ALL=C sort -u)
  fi
  # The full verdict, before the branch-scope filter, so a red the base carries is told apart
  # from one this branch caused.
  full_deleted=("${deleted[@]}")
  full_changed=("${changed[@]}")
  if [ "$scope" = branch ]; then
    mapfile -t deleted < <(printf '%s\n' "${deleted[@]}" | grep -x -F -f "$tmp/branch" || true)
    mapfile -t changed < <(printf '%s\n' "${changed[@]}" | grep -x -F -f "$tmp/branch" || true)
  fi
  if [ "${#deleted[@]}" -gt 0 ] || [ "${#changed[@]}" -gt 0 ]; then
    owed=branch
  elif [ "${#full_deleted[@]}" -gt 0 ] || [ "${#full_changed[@]}" -gt 0 ]; then
    owed=base
    deleted=("${full_deleted[@]}")
    changed=("${full_changed[@]}")
  else
    owed=none
  fi
  stale_emit "$slug" "$pin" "$pin_hist" "$(stale_join "${deleted[@]}")" "$(stale_join "${changed[@]}")" "$owed" "n/a"
done

if [ -n "$records_mode" ] && [ "${#records[@]}" -gt 0 ]; then
  printf '%s\n' "${records[@]}"
fi

if [ "$rec_red" -eq 0 ]; then
  printf '=== GREEN — %d page(s), none stale\n' "$n_pages"
  exit 0
fi
printf '=== RED — %d page(s)\n' "$n_pages"
exit 1
