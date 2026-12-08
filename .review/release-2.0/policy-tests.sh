#!/usr/bin/env bash
# Runs the documented kyverno-CLI regressions of k8s-platform/tests on dev and staging, offline, on copies (the test
# directories of the repo are never written). Last line: "<STATUS>\t<summary>".
#   bash policy-tests.sh fence     <chart-dir> <out-dir>   tests/clusterissuer-fence (README "Run"), vs results.<env>.tsv
#   bash policy-tests.sh bootstrap <chart-dir> <out-dir>   tests/phase-3.3/bootstrap-vap (README), vs results.tsv / staging summary
# INFRA_DIR (default ../k8s-cluster-infra next to k8s-platform) selects the k8s-cluster-infra tree to render.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
kind=$1; CHART="$(cd "$2" && pwd)"; OUT=$3
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
P="$KROOT/k8s-platform"; INFRA="${INFRA_DIR:-$KROOT/k8s-cluster-infra}"
verdict() { # kyverno apply output -> pass|fail|skip|error
  local l; l="$(grep -E '^pass: [0-9]+, fail: [0-9]+' <<<"$1" | tail -1)"
  [[ -n "$l" ]] || { echo error; return; }
  local p f e; p="$(sed -E 's/^pass: ([0-9]+).*/\1/' <<<"$l")"; f="$(sed -E 's/.*fail: ([0-9]+).*/\1/' <<<"$l")"; e="$(sed -E 's/.*error: ([0-9]+).*/\1/' <<<"$l")"
  if [[ "$e" != 0 ]]; then echo error; elif [[ "$f" != 0 ]]; then echo fail; elif [[ "$p" != 0 ]]; then echo pass; else echo skip; fi
}
total_ok=0; total=0; notes=""; status=PASS
case "$kind" in
fence)
  T="$P/tests/clusterissuer-fence"
  for env in dev staging; do
    if ! (cd "$INFRA" && APP_CHART="$CHART" helmfile -e "$env" template --skip-deps --selector tier=bootstrap-policy >"$OUT/vap-$env.yaml" 2>"$OUT/vap-$env.err"); then
      status=FAIL; notes+="$env: render of tier=bootstrap-policy failed ($(grep -o 'universal-app: .\{0,80\}' "$OUT/vap-$env.err" | head -1)); "; continue
    fi
    for pol in $(awk -F'\t' 'NR > 1 {print $2}' "$T/cases.tsv" | sort -u); do
      POL="$pol" yq 'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == strenv(POL))' "$OUT/vap-$env.yaml" >"$OUT/p-$env-$pol.yaml"
      for op in CREATE UPDATE DELETE; do
        yq "(.spec.variables[] | select(.name == \"ns\") | .expression) = \"request.kind.kind == 'ClusterIssuer' ? '' : (has(request.namespace) ? request.namespace : '')\" \
          | (.spec.validations[].expression) |= sub(\"request.operation\", \"'$op'\")" "$OUT/p-$env-$pol.yaml" >"$OUT/p-$env-$pol.$op.yaml"
      done
    done
    printf 'id\toperation\tuser\texpected\tactual\tresult\twhy\n' >"$OUT/results.$env.tsv"
    ok=0; n=0
    while IFS=$'\t' read -r id pol op user exp why; do
      [[ "$id" != id && -n "$id" ]] || continue
      crd="$T/crds/clusterissuers.yaml"; [[ "$id" != N-NS-03 ]] || crd="$T/crds/issuers.yaml"
      out="$(cd "$T" && kyverno apply "$OUT/p-$env-$pol.$op.yaml" --resource "cases/$id.json" --userinfo "ctx/user-$user.yaml" --values-file ctx/values.yaml --crd-paths "$crd" 2>&1)"
      act="$(verdict "$out")"; r=MISMATCH; [[ "$act" == "$exp" ]] && { r=OK; ok=$((ok+1)); }; n=$((n+1))
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$op" "$user" "$exp" "$act" "$r" "$why" >>"$OUT/results.$env.tsv"
    done <"$T/cases.tsv"
    same="differs from"; cmp -s "$OUT/results.$env.tsv" "$T/results.$env.tsv" && same="identical to"
    [[ $ok == "$n" && "$same" == "identical to" ]] || status=FAIL
    notes+="$env: $ok/$n OK, table $same results.$env.tsv; "; total_ok=$((total_ok+ok)); total=$((total+n))
  done ;;
bootstrap)
  for env in dev staging; do
    R="$OUT/r-$env"; mkdir -p "$R"
    if ! (cd "$INFRA" && APP_CHART="$CHART" helmfile -e "$env" template --skip-deps --output-dir "$R" --output-dir-template '{{ .OutputDir }}/{{ .Release.Name }}' >"$OUT/render-$env.log" 2>&1 \
          && APP_CHART="$CHART" helmfile -e "$env" --selector tier=bootstrap-policy template --skip-deps --output-dir "$R" --output-dir-template '{{ .OutputDir }}/{{ .Release.Name }}' >>"$OUT/render-$env.log" 2>&1 \
          && APP_CHART="$CHART" helmfile -e "$env" --selector tier=bootstrap template --skip-deps --output-dir "$R" --output-dir-template '{{ .OutputDir }}/{{ .Release.Name }}' >>"$OUT/render-$env.log" 2>&1); then
      status=FAIL; notes+="$env: render failed ($(grep -o 'universal-app: .\{0,80\}' "$OUT/render-$env.log" | head -1)); "; continue
    fi
    B="$OUT/bv-$env"; rsync -a --exclude policy/ --exclude cases/ --exclude cases.tsv "$P/tests/phase-3.3/bootstrap-vap/" "$B/"
    (cd "$B" && python3 -I gen_cases.py "$R") >"$OUT/gen-$env.log" 2>&1 || { status=FAIL; notes+="$env: gen_cases failed; "; continue; }
    printf 'id\tuser\texpected\tactual\tresult\twhy\n' >"$OUT/results.$env.tsv"
    ok=0; n=0
    while IFS=$'\t' read -r id pol grp exp why; do
      [[ "$id" != id && -n "$id" ]] || continue
      case "$grp" in *k8s-cluster-infra*) u=infra ;; *k8s-deploy*) u=deploy ;; *) u=admin ;; esac
      out="$(cd "$B" && kyverno apply "policy/$pol.yaml" --resource "cases/$id.yaml" --userinfo "ctx/user-$u.yaml" --values-file ctx/values.yaml 2>&1)"
      act="$(verdict "$out")"; r=MISMATCH; [[ "$act" == "$exp" ]] && { r=OK; ok=$((ok+1)); }; n=$((n+1))
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$u" "$exp" "$act" "$r" "$why" >>"$OUT/results.$env.tsv"
    done <"$B/cases.tsv"
    ref=""; if [[ "$env" == dev ]]; then cmp -s "$OUT/results.$env.tsv" "$P/tests/phase-3.3/bootstrap-vap/results.tsv" && ref="table identical to results.tsv" || ref="table differs from results.tsv"; else ref="recorded: $(head -1 "$P/tests/phase-3.3/bootstrap-vap/results-staging-summary.txt")"; fi
    [[ $ok == "$n" ]] || status=FAIL
    notes+="$env: $ok/$n OK ($ref); "; total_ok=$((total_ok+ok)); total=$((total+n))
  done ;;
*) echo "usage" >&2; exit 2 ;;
esac
printf '%s\t%s\n' "$status" "${total_ok}/${total} OK; ${notes}"
