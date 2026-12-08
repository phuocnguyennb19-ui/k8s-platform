#!/usr/bin/env bash
# Round P (FINAL-REPORT): snapshot of every path in scope after step <label>, and steps/<label>.patch = diff from the
# previous snapshot (first: backup-p). Tree layout of a snapshot (and of backup-p after normalisation):
#   universal-app/  kyverno/  docs/CHART.md  docs/DECISIONS.md  policy-admission/ (tests/policy-admission, new)
# Usage: bash snap-p.sh <label> <previous: backup-p | snapshots-p/<label>>
set -euo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; R="$(cd "$H/../.." && pwd)"
S="$H/snapshots-p/$1"; P="$H/$2"
[[ ! -e "$S" ]] || { echo "$S exists" >&2; exit 2; }
mkdir -p "$S/docs" "$S/policy-admission"
rsync -a "$R/charts/universal-app/" "$S/universal-app/"
rsync -a "$R/policy/kyverno/" "$S/kyverno/"
cp "$R/docs/CHART.md" "$R/docs/DECISIONS.md" "$S/docs/"
[[ ! -d "$R/tests/policy-admission" ]] || rsync -a "$R/tests/policy-admission/" "$S/policy-admission/"
mkdir -p "$H/steps"
(cd "$H" && diff -ruN "$2" "snapshots-p/$1" >"steps/$1.patch") || true
echo "$1" >>"$H/steps/ORDER-P"
echo "steps/$1.patch: $(grep -c '^+++ ' "$H/steps/$1.patch") file(s)"
