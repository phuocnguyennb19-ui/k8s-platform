#!/usr/bin/env bash
# E8: apply every steps/<step>.<repo>.patch in step order on a copy of backup/<repo>, then the git-style mode lines that
# patch(1) cannot carry, and compare with the current repo (source only: same excludes as snap.sh), content and modes.
# Usage: bash verify-chain.sh <scratch-dir>
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
W="$1/chain"; rm -rf "$W"; mkdir -p "$W"
STEPS=(P1 P2 P3 P4 P5 P6 P7)
fail=0
for r in "${REPOS[@]}"; do
  rsync -a "$R3/backup/$r/" "$W/$r/"
  applied=""
  for s in "${STEPS[@]}"; do
    p="$R3/steps/$s.$r.patch"; [[ -f "$p" ]] || continue
    if grep -q '^+++ ' "$p"; then (cd "$W/$r" && patch -s -p1 <"$p") || { echo "FAIL $r: $s does not apply"; fail=1; continue; }; fi
    awk '/^diff --git /{f=$3} /^new mode /{print substr(f,3), $3}' "$p" | while read -r f m; do chmod "${m: -3}" "$W/$r/$f"; done
    applied+="$s "
  done
  rsync -a --delete "${RSYNC_EX[@]}" "$KROOT/$r/" "$W/current-$r/"
  if d="$(diff -r "$W/$r" "$W/current-$r" 2>&1)"; then c=OK; else c=DIFF; fail=1; fi
  m() { (cd "$1" && find . -type f -exec stat -f '%p %N' {} + | sort -k2); }
  if md="$(diff <(m "$W/$r") <(m "$W/current-$r"))"; then cm=OK; else cm=DIFF; fail=1; fi
  printf '%-22s patches: %-24s content: %-4s modes: %s\n' "$r" "${applied:-none}" "$c" "$cm"
  [[ "$c" == OK ]] || echo "$d" | head -10
  [[ "$cm" == OK ]] || echo "$md" | head -10
done
[[ $fail == 0 ]] && echo "CHAIN OK: backup + steps == current tree for every repo" || echo "CHAIN FAILED"
exit $fail
