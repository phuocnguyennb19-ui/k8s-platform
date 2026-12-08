#!/usr/bin/env bash
# E: apply steps/<id>.patch in steps/ORDER order to a copy of backup/ (chart + docs/CHART.md) and compare with the
# current tree byte for byte. Usage: bash verify-chain.sh <empty scratch dir>
set -uo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$1"; [[ -d "$W" && -z "$(ls -A "$W")" ]] || { echo "scratch dir must exist and be empty" >&2; exit 2; }
rsync -a "$H/backup/universal-app/" "$W/universal-app/"; cp "$H/backup/CHART.md" "$W/CHART.md"
fail=0
while read -r s; do
  [[ -n "$s" ]] || continue
  if (cd "$W" && patch -s -p0 --no-backup-if-mismatch <"$H/steps/$s.patch"); then echo "applied $s"; else echo "FAIL $s does not apply"; fail=1; fi
done <"$H/steps/ORDER"
if diff -r "$W/universal-app" "$H/../../charts/universal-app" >"$W/chart.diff" && diff "$W/CHART.md" "$H/../../docs/CHART.md" >"$W/doc.diff"; then
  echo "content: backup + steps == current charts/universal-app and docs/CHART.md"
else echo "content: DIFF"; cat "$W/chart.diff" "$W/doc.diff" | head -20; fail=1; fi
find "$W" -name '*.orig' -o -name '*.rej' | grep . && fail=1
[[ $fail == 0 ]] && echo "CHAIN OK" || echo "CHAIN FAILED"
exit $fail
