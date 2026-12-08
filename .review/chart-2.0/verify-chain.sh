#!/usr/bin/env bash
# Apply steps/C1..C5.patch in order on backup-1.5.0 (copy in a temp dir) with patch(1), then the mode lines that diff
# cannot carry, and compare with the working tree (chart + docs/CHART.md + docs/DECISIONS.md), content and file modes.
# Usage: bash verify-chain.sh <scratch-dir>
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; P="$(cd "$HERE/../.." && pwd)"
W="$1/chain"; rm -rf "$W"; mkdir -p "$W/charts" "$W/docs"
cp -Rp "$HERE/backup-1.5.0/universal-app" "$W/charts/"; cp -p "$HERE/backup-1.5.0/docs/"*.md "$W/docs/"
cd "$W"
for s in C1 C2 C3 C4 C5; do
  ! grep -q "^+++ " "$HERE/steps/$s.patch" || patch -s -p1 <"$HERE/steps/$s.patch"   # C4 carries only a mode change
  awk '/^diff --git /{f=$3} /^new mode /{print substr(f,3), $3}' "$HERE/steps/$s.patch" | while read -r f m; do chmod "${m: -3}" "$f"; done
  echo "applied $s"
done
diff -r "$W/charts/universal-app" "$P/charts/universal-app"
diff "$W/docs/CHART.md" "$P/docs/CHART.md"; diff "$W/docs/DECISIONS.md" "$P/docs/DECISIONS.md"
modes() { (cd "$1" && find . -type f -exec stat -f '%p %N' {} + | sort -k2); }
diff <(modes "$W/charts/universal-app") <(modes "$P/charts/universal-app")
echo "CHAIN OK: backup-1.5.0 + C1..C5 == working tree (content and file modes)"
