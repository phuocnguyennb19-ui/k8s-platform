#!/usr/bin/env bash
# Gate of one step (chart side of section E): lint --strict, validate.sh on the matrix, render + kubeconform with CRD
# schemas, compare with baseline-2.0 (state before this session) and 1.4.1. Usage: bash step-gate.sh <step> [attempt]
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
G="$R3/gates/$1${2:+-try$2}"; [[ ! -e "$G" ]] || { echo "$G exists" >&2; exit 2; }; mkdir -p "$G"
P="$KROOT/k8s-platform"; CH="$P/charts/universal-app"; R2="$P/.review/chart-2.0"
st() { printf '%-14s %s\n' "$1" "$2" | tee -a "$G/SUMMARY"; }
rc=0; { helm lint --strict "$CH" || rc=1; for f in "$CH"/examples/*.yaml; do o="$(helm lint --strict "$CH" -f "$f" 2>&1)" || { grep -q 'does not serve' <<<"$o" || { echo "$o"; rc=1; }; }; done; } >"$G/lint.log" 2>&1
st lint "$([[ $rc == 0 ]] && echo PASS || echo FAIL)"
(cd "$CH" && bash tests/validate.sh 1.30.0 1.30.14 1.37.3) >"$G/validate.log" 2>&1; rc=$?
st validate "$([[ $rc == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/validate.log") PASS, $(grep -c '^FAIL ' "$G/validate.log") FAIL)"
SIM="$G/sim"; for r in k8s-deploy k8s-cluster-infra k8s-platform-service; do
  rsync -a "${RSYNC_EX[@]}" "$KROOT/$r/" "$SIM/$r/"
  grep -q 'carrierMode\|infraValues' "$SIM/$r/helmfile.yaml.gotmpl" || (cd "$SIM/$r" && patch -s -p1 <"$R3/external-patches/$r--01-extraobjects-infrastructure-mode.patch")
done
PATCHED_ROOT="$SIM" bash "$R2/render.sh" "$CH" "$G/render" >"$G/render.log" 2>&1
bash "$R3/../chart-2.0/kc.sh" "$G/render" >"$G/kubeconform.log" 2>&1; rc=$?
sk="$(grep -o 'Skipped: [1-9][0-9]*' "$G/kubeconform.log" | wc -l | tr -d ' ')"
st kubeconform "$([[ $rc == 0 && $sk == 0 ]] && echo PASS || echo FAIL) ($(grep -c '^PASS' "$G/kubeconform.log") PASS, $(grep -c '^FAIL' "$G/kubeconform.log") FAIL, skipped $sk)"
norm() { sed -E 's#helm.sh/chart: universal-app-[0-9][^ ]*#helm.sh/chart: universal-app-X#; s#/var/folders/[^ ]*/T/helmfile[0-9]+#<tmp>#g; s#\([0-9]+ bytes\)#(N bytes)#g; s#chart=[^ ]*universal-app#chart=<chart>#g' "$1"; }
for b in 2.0:"$R3/baseline-2.0" 1.4.1:"$R2/baseline-1.4.1x/render"; do
  lbl="${b%%:*}"; B="${b#*:}"; e=0; : >"$G/diff-$lbl.txt"
  for sub in examples fixtures consumers helmfile-patched; do
    base="$B/$sub"; [[ "$sub" != helmfile-patched || -d "$base" ]] || base="$B/helmfile"
    python3 -I "$R2/tool.py" compare "$base" "$G/render/$sub" >>"$G/compare-$lbl.log" 2>&1 || e=1
    for f in $(cd "$base" && find . -name '*.yaml' | sort); do cmp -s <(norm "$base/$f") <(norm "$G/render/$sub/$f") || echo "DIFF $sub/${f#./}" >>"$G/diff-$lbl.txt"; done
  done
  st "vs $lbl" "identity/selector errors $(grep -c '^IDENTITY\|^SELECTOR\|^FILESET' "$G/compare-$lbl.log"); files differing beyond helm.sh/chart: $(wc -l <"$G/diff-$lbl.txt" | tr -d ' ')"
done
