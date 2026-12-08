#!/usr/bin/env bash
# P5 check: after applying patch 01 to the real consumer repos, (1) renders with the chart of the current pins (1.4.1) equal
# the renders made before (baseline/render-pin141/helmfile), (2) renders with chart 2.0.0 (pin 2.0.0 simulated through
# APP_CHART) equal baseline-2.0/helmfile-patched (copies with patch 01). dev/staging only. Usage: bash p5-check.sh <out>
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
OUT="$1"; mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
P="$KROOT/k8s-platform"
norm() { sed -E 's#helm.sh/chart: universal-app-[0-9][^ ]*#helm.sh/chart: universal-app-X#; s#/var/folders/[^ ]*/T/helmfile[0-9]+#<tmp>#g; s#\([0-9]+ bytes\)#(N bytes)#g; s#chart=[^ ]*universal-app#chart=<chart>#g' "$1"; }
for c in "1.4.1:$P/.review/chart-1.5/backup-1.4.1/universal-app:$R3/baseline/render-pin141/helmfile" "2.0:$P/charts/universal-app:$R3/baseline-2.0/helmfile-patched"; do
  IFS=: read -r lbl chart base <<<"$c"
  mkdir -p "$OUT/r-$lbl"; same=0; diffc=0
  for env in dev staging; do
    for spec in "k8s-deploy:" "k8s-platform-service:" "k8s-cluster-infra:name=namespaces-infra" "k8s-cluster-infra:name=platform-rbac" "k8s-cluster-infra:name=platform-vap" "k8s-cluster-infra:name=cluster-issuers"; do
      repo="${spec%%:*}"; sel="${spec#*:}"; f="$repo--$env${sel:+--${sel#name=}}.yaml"
      if ! err="$(cd "$KROOT/$repo" && APP_CHART="$chart" helmfile -e "$env" ${sel:+--selector "$sel"} template --skip-deps 2>&1 >"$OUT/r-$lbl/$f")"; then
        printf 'RENDER-FAILED\n%s\n' "$err" >"$OUT/r-$lbl/$f"
      fi
      if cmp -s <(norm "$OUT/r-$lbl/$f") <(norm "$base/$f"); then same=$((same+1)); else diffc=$((diffc+1)); echo "DIFF $lbl $f"; fi
    done
  done
  echo "chart $lbl: $same identical, $diffc differing (vs ${base#"$R3/"})"
done | tee "$OUT/P5-check.txt"
