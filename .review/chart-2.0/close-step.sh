#!/usr/bin/env bash
# Close a review step: steps/<step>.patch = diff of snapshots/before-<step> -> working tree (chart + docs/CHART.md + DECISIONS.md),
# with a/ b/ paths relative to k8s-platform. Mode changes (diff cannot carry them) are appended as git-style
# "old mode/new mode" lines that patch(1) ignores and verify-chain.sh applies. Then snapshots the tree for the next step.
# Usage: bash close-step.sh <step> [next-step]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; P="$(cd "$HERE/../.." && pwd)"; cd "$P"
s=$1; b=".review/chart-2.0/snapshots/before-$s"; out=".review/chart-2.0/steps/$s.patch"
{ diff -ruN "$b/universal-app" charts/universal-app || true
  for d in CHART.md DECISIONS.md; do diff -uN --label "a/docs/$d" --label "b/docs/$d" "$b/docs/$d" "docs/$d" || true; done; } \
  | sed -E "s#^--- $b/universal-app/([^	]*).*#--- a/charts/universal-app/\1#; s#^\+\+\+ charts/universal-app/([^	]*).*#+++ b/charts/universal-app/\1#; s#^diff -ruN $b/universal-app/([^ ]*) charts/universal-app/.*#diff -ruN a/charts/universal-app/\1 b/charts/universal-app/\1#" >"$out"
while IFS= read -r f; do
  rel="${f#charts/universal-app/}"; old="$b/universal-app/$rel"
  [[ -e "$old" ]] || continue
  om="$(stat -f '%p' "$old")"; nm="$(stat -f '%p' "$f")"
  [[ "$om" == "$nm" ]] || printf 'diff --git a/charts/universal-app/%s b/charts/universal-app/%s\nold mode %s\nnew mode %s\n' "$rel" "$rel" "$om" "$nm" >>"$out"
done < <(find charts/universal-app -type f)
echo "$out: $(grep -c '^+++ ' "$out") file(s), $(grep -c '^new mode' "$out") mode change(s)"
if [[ -n "${2:-}" ]]; then n=".review/chart-2.0/snapshots/before-$2"; mkdir -p "$n/docs"; cp -Rp charts/universal-app "$n/"; cp -p docs/CHART.md docs/DECISIONS.md "$n/docs/"; echo "snapshot $n"; fi
