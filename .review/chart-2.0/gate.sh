#!/usr/bin/env bash
# Quality gate of one chart-2.0 step. Never contacts a cluster (KUBECONFIG=/dev/null).
# Usage: bash .review/chart-2.0/gate.sh <step> [attempt]
#   1. helm lint --strict (defaults + every example that needs no CRD API)
#   2. bash tests/validate.sh on the new matrix (1.30.0 1.30.14 1.37.3)
#   3. render examples + consumers (+ consumer copies with external-patches applied, PATCHED_ROOT) and kubeconform -strict
#      with CRD schemas (no skip)
#   4. compare with baseline 1.4.1 (re-rendered with this render set) and 1.5.0: identity/selector must not change;
#      every other diff is listed (normalized: helm.sh/chart label ignored) for explanation
set -uo pipefail
export KUBECONFIG=/dev/null
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
P="$(cd "$HERE/../.." && pwd)"
CH="$P/charts/universal-app"
G="$HERE/gates/$1${2:+-try$2}"
[[ ! -e "$G" ]] || { echo "$G exists" >&2; exit 2; }
mkdir -p "$G"
st() { printf '%-12s %s\n' "$1" "$2" >>"$G/SUMMARY"; }
MATRIX=(1.30.0 1.30.14 1.37.3)

lint_rc=0
{ helm lint --strict "$CH" || lint_rc=1
  for f in "$CH"/examples/*.yaml; do
    if ! out="$(helm lint --strict "$CH" -f "$f" 2>&1)"; then
      if grep -q 'which the target cluster does not serve' <<<"$out"; then echo "$(basename "$f"): needs a CRD API (template + kubeconform)"
      else echo "$out"; lint_rc=1; fi
    else echo "$(basename "$f"): lint --strict OK"; fi
  done; } >"$G/lint.log" 2>&1
st lint "$([[ $lint_rc == 0 ]] && echo PASS || echo FAIL)"

(cd "$CH" && bash tests/validate.sh "${MATRIX[@]}") >"$G/validate.log" 2>&1; v_rc=$?
st validate "$([[ $v_rc == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/validate.log") PASS, $(grep -c '^FAIL ' "$G/validate.log") FAIL) matrix ${MATRIX[*]}"

PATCHED_ROOT="$HERE/consumers-patched" bash "$HERE/render.sh" "$CH" "$G/render" >"$G/render.log" 2>&1
bash "$HERE/kc.sh" "$G/render" >"$G/kubeconform.log" 2>&1; k_rc=$?
skipped="$(grep -o 'Skipped: [1-9][0-9]*' "$G/kubeconform.log" | wc -l | tr -d ' ')"
st kubeconform "$([[ $k_rc == 0 && $skipped == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/kubeconform.log") PASS, $(grep -c '^FAIL' "$G/kubeconform.log") FAIL, skipped schemas: $skipped, failed renders not validated: $(grep -c '^SKIP-FAILED-RENDER' "$G/kubeconform.log"))"

norm() { sed -E 's#helm.sh/chart: universal-app-[0-9][^ ]*#helm.sh/chart: universal-app-X#' "$1"; }
for b in 1.4.1x 1.5; do
  B="$HERE/baseline-$b/render"
  : >"$G/compare-$b.log"
  for sub in examples fixtures consumers helmfile; do
    python3 -I "$HERE/tool.py" compare "$B/$sub" "$G/render/$sub" >>"$G/compare-$b.log" 2>&1 || echo "ERRORS in $sub" >>"$G/compare-$b.log"
  done
  # consumer copies with external-patches vs the unpatched baseline: must match (patches only switch the mode on)
  python3 -I "$HERE/tool.py" compare "$B/helmfile" "$G/render/helmfile-patched" >>"$G/compare-$b.log" 2>&1 || echo "ERRORS in helmfile-patched" >>"$G/compare-$b.log"
  { for sub in examples fixtures consumers helmfile; do
      for f in $(cd "$B/$sub" && find . -name '*.yaml' | sort); do
        [[ -f "$G/render/$sub/$f" ]] || { echo "ONLY-IN-BASE $sub/$f"; continue; }
        cmp -s <(norm "$B/$sub/$f") <(norm "$G/render/$sub/$f") || echo "DIFF $sub/${f#./}"
      done
    done
    for f in $(cd "$B/helmfile" && find . -name '*.yaml' | sort); do
      cmp -s <(norm "$B/helmfile/$f") <(norm "$G/render/helmfile-patched/$f") || echo "DIFF helmfile-patched/${f#./}"
    done; } >"$G/normalized-diff-$b.txt"
  st "vs $b" "identity/selector errors: $(grep -c '^IDENTITY\|^SELECTOR\|^FILESET' "$G/compare-$b.log"), render ok->failed: $(grep -c 'base=ok new=FAILED' "$G/compare-$b.log"), files differing beyond helm.sh/chart: $(wc -l <"$G/normalized-diff-$b.txt" | tr -d ' ')"
done
cat "$G/SUMMARY"
