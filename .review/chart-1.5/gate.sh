#!/usr/bin/env bash
# Quality gate of one review step: helm lint --strict, tests/validate.sh, render + kubeconform (CRD schemas loaded),
# compare with the 1.4.1 baseline. Usage: bash .review/chart-1.5/gate.sh <step-code> [attempt]
# Results: .review/chart-1.5/gates/<step>[-try<n>]/{lint,validate,kubeconform,compare}.log, diff.txt, SUMMARY.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
P="$(cd "$HERE/../.." && pwd)"
CH="$P/charts/universal-app"
G="$HERE/gates/$1${2:+-try$2}"
[[ ! -e "$G" ]] || { echo "$G exists" >&2; exit 2; }
mkdir -p "$G"
st() { printf '%-12s %s\n' "$1" "$2" | tee -a "$G/SUMMARY"; }

# 1. lint --strict: defaults and every example (examples that need a CRD API cannot lint: helm lint has no --api-versions).
lint_rc=0
{ helm lint --strict "$CH" || lint_rc=1
  for f in "$CH"/examples/*.yaml; do
    if ! out="$(helm lint --strict "$CH" -f "$f" 2>&1)"; then
      if grep -q 'which the target cluster does not serve' <<<"$out"; then echo "$(basename "$f"): needs a CRD API (covered by template + kubeconform)"
      else echo "$out"; lint_rc=1; fi
    else echo "$(basename "$f"): lint --strict OK"; fi
  done; } >"$G/lint.log" 2>&1
st lint "$([[ $lint_rc == 0 ]] && echo PASS || echo FAIL)"

# 2. tests/validate.sh: 1.25.0 1.30.0 1.33.0 + expect_fail + render assertions.
(cd "$CH" && bash tests/validate.sh) >"$G/validate.log" 2>&1; v_rc=$?
st validate "$([[ $v_rc == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/validate.log") PASS, $(grep -c '^FAIL' "$G/validate.log") FAIL)"

# 3. render everything, kubeconform -strict with CRD schemas (no skip).
bash "$HERE/render.sh" "$CH" "$G/render" >"$G/render.log" 2>&1
bash "$HERE/kc.sh" "$G/render" >"$G/kubeconform.log" 2>&1; k_rc=$?
skipped="$(grep -o 'Skipped: [1-9][0-9]*' "$G/kubeconform.log" | wc -l | tr -d ' ')"
st kubeconform "$([[ $k_rc == 0 && $skipped == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/kubeconform.log") PASS, $(grep -c '^FAIL' "$G/kubeconform.log") FAIL, files with skipped schemas: $skipped)"

# 4. compare with baseline: identity + selectors must not change; every other diff is listed for explanation.
python3 -I "$HERE/tool.py" compare "$HERE/baseline/render" "$G/render" >"$G/compare.log" 2>&1; c_rc=$?
diff -ru "$HERE/baseline/render" "$G/render" >"$G/diff.txt" 2>&1
st compare "$([[ $c_rc == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^CHANGED' "$G/compare.log") changed file(s); $(tail -1 "$G/compare.log"))"
cat "$G/SUMMARY"
