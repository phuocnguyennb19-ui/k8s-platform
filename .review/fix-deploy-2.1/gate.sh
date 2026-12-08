#!/usr/bin/env bash
# Static gate of one fix-deploy-2.1 step (section C). Never contacts a cluster.
#   lint --strict (defaults + every example), tests/validate.sh, render.sh twice (byte-identical), kubeconform -strict
#   with CRD schemas and 0 skips, deploy fixtures rendered + kubeconform on 1.30.0 and 1.37.3, compare with the 2.1.0
#   baseline (every difference listed) and with 1.4.1 (identity + selectors only).
# Usage: bash gate.sh <label>
set -uo pipefail
export KUBECONFIG=/dev/null
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CH="$(cd "$H/../../charts/universal-app" && pwd)"
G="$H/gates/$1"; [[ ! -e "$G" ]] || { echo "$G exists" >&2; exit 2; }; mkdir -p "$G"
st() { printf '%-16s %s\n' "$1" "$2" | tee -a "$G/SUMMARY"; }

rc=0
{ helm lint --strict "$CH" || rc=1
  for f in "$CH"/examples/*.yaml; do
    o="$(helm lint --strict "$CH" -f "$f" 2>&1)" || { grep -q 'does not serve' <<<"$o" || { echo "$o"; rc=1; }; }
  done; } >"$G/lint.log" 2>&1
st lint "$([[ $rc == 0 ]] && echo PASS || echo FAIL)"

(cd "$CH" && bash tests/validate.sh) >"$G/validate.log" 2>&1; rc=$?
st validate "$([[ $rc == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/validate.log") PASS, $(grep -c '^FAIL' "$G/validate.log") FAIL)"

bash "$H/render.sh" "$CH" "$G/render" >"$G/render.log" 2>&1
bash "$H/render.sh" "$CH" "$G/render2" >"$G/render2.log" 2>&1
if diff -r "$G/render" "$G/render2" >"$G/determinism.diff"; then st deterministic "PASS (2 renders byte-identical, $(find "$G/render" -name '*.yaml' | wc -l | tr -d ' ') files)"
else st deterministic "FAIL (see determinism.diff)"; fi

bash "$H/kc.sh" "$G/render" >"$G/kubeconform.log" 2>&1; rc=$?
sk="$(grep -o 'Skipped: [1-9][0-9]*' "$G/kubeconform.log" | wc -l | tr -d ' ')"
st kubeconform "$([[ $rc == 0 && $sk == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/kubeconform.log") PASS, $(grep -c '^FAIL' "$G/kubeconform.log") FAIL, files with skips: $sk)"

# Deploy fixtures (section D) on the chart minimum and the newest release; a fixture directory named *-ga must fail on 1.30.
if ls "$H"/fixtures/*/values.yaml >/dev/null 2>&1; then
  mkdir -p "$G/fixtures"; frc=0
  for kv in 1.30.0 1.37.3; do for f in "$H"/fixtures/*/values.yaml; do
    n="$(basename "$(dirname "$f")")"; out="$G/fixtures/$n-$kv.yaml"
    if helm template "$n" "$CH" -n kp-test --kube-version "$kv" -f "$f" >"$out" 2>"$G/fixtures/$n-$kv.err"; then
      if [[ "$n" == *-ga && "$kv" == 1.30.0 ]]; then echo "FAIL $n $kv rendered, expected the F3 refusal"; frc=1; continue; fi
      if o="$(kubeconform -strict -summary -cache "$H/kubeconform-cache" -kubernetes-version "$kv" "$out" 2>&1)" && ! grep -q 'Skipped: [1-9]' <<<"$o"; then
        echo "PASS $n $kv :: $(tail -1 <<<"$o")"; else echo "FAIL $n $kv"; echo "$o"; frc=1; fi
    else
      rm -f "$out"
      if [[ "$n" == *-ga && "$kv" == 1.30.0 ]] && grep -q 'needs Kubernetes' "$G/fixtures/$n-$kv.err"; then
        echo "PASS $n $kv refused :: $(grep -o 'universal-app: [^:]*' "$G/fixtures/$n-$kv.err" | head -1)"
      else echo "FAIL $n $kv render"; cat "$G/fixtures/$n-$kv.err"; frc=1; fi
    fi
  done; done >"$G/fixtures.log" 2>&1
  st fixtures "$([[ $frc == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/fixtures.log") PASS, $(grep -c '^FAIL' "$G/fixtures.log") FAIL)"
fi

python3 -I "$H/tool.py" compare "$H/baseline/render" "$G/render" >"$G/compare-baseline.log" 2>&1
: >"$G/diff-baseline.patch"
(cd "$H/baseline/render" && find . -name '*.yaml' | sort) | while read -r f; do
  [[ -f "$G/render/$f" ]] && ! cmp -s "$H/baseline/render/$f" "$G/render/$f" && diff -u "$H/baseline/render/$f" "$G/render/$f" >>"$G/diff-baseline.patch"
done
st "vs baseline" "identity/selector/fileset errors $(grep -c '^IDENTITY\|^SELECTOR\|^FILESET\|^RENDER-STATE' "$G/compare-baseline.log"); files differing: $(grep -c '^CHANGED' "$G/compare-baseline.log")"

python3 -I "$H/tool.py" compare "$H/../chart-2.0/baseline-1.4.1x/render" "$G/render" >"$G/compare-1.4.1.log" 2>&1
st "vs 1.4.1" "identity/selector errors $(grep -c '^IDENTITY\|^SELECTOR' "$G/compare-1.4.1.log") (files only in one side are expected: prod renders, newer examples)"
cat "$G/SUMMARY"
