#!/usr/bin/env bash
# End a step: steps/<step>.<repo>.patch = snapshots/before-<step>/<repo> -> current repo (a/ b/ paths relative to the
# repo root; mode changes appended as git-style lines that patch(1) ignores and verify-chain.sh applies). Empty -> no file.
# Then snapshot for the next step. Usage: bash close.sh <step> [next-step]
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
s=$1; mkdir -p "$R3/steps"
for r in "${REPOS[@]}"; do
  b="$R3/snapshots/before-$s/$r"; out="$R3/steps/$s.$r.patch"
  body="$( (cd "$KROOT" && diff -ruN "${DIFF_EX[@]}" "$b" "$r" || true) \
    | sed -E "s#^diff -ruN (-x [^ ]+ )*$b/([^ ]*) $r/.*#diff -ruN a/\2 b/\2#; s#^--- $b/([^	]*).*#--- a/\1#; s#^\+\+\+ $r/([^	]*).*#+++ b/\1#")"
  modes=""
  while IFS= read -r f; do
    rel="${f#"$KROOT/$r/"}"; old="$b/$rel"
    [[ -e "$old" ]] || continue
    om="$(stat -f '%p' "$old")"; nm="$(stat -f '%p' "$f")"
    [[ "$om" == "$nm" ]] || modes+="$(printf 'diff --git a/%s b/%s\nold mode %s\nnew mode %s' "$rel" "$rel" "$om" "$nm")"$'\n'
  done < <(find "$KROOT/$r" -type f -not -path '*/.git/*' -not -path "$KROOT/k8s-platform/.review/*" -not -path '*/.verify/*' -not -path '*/.validate/*' -not -path '*/.tmp/*' -not -path '*/__pycache__/*' -not -name .DS_Store)
  if [[ -n "$body$modes" ]]; then
    { [[ -z "$body" ]] || printf '%s\n' "$body"; printf '%s' "$modes"; } >"$out"
    echo "$out: $(grep -c '^+++ ' "$out") file(s), $(grep -c '^new mode' "$out") mode change(s)"
  fi
done
if [[ -n "${2:-}" ]]; then bash "$R3/snap.sh" "$R3/snapshots/before-$2" >/dev/null && echo "snapshot before-$2"; fi
