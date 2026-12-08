#!/usr/bin/env bash
# kubeconform -strict on every successful render of a render.sh output dir, CRD schemas loaded (never skipped):
# HTTPRoute/ServiceMonitor from the local copy (datreeio/CRDs-catalog @ CRDS_CATALOG_REF of scripts/verify-chart.sh),
# other CRDs (consumer extraObjects) from the same catalog commit. No -ignore-missing-schemas.
# Usage: bash .review/chart-1.5/kc.sh <render-dir>
set -uo pipefail
export KUBECONFIG=/dev/null
DIR="$(cd "$1" && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REF=49729e49e8f062933e3716a26540d41b0cd0856c
LOC=(-schema-location default
     -schema-location "$HERE/../chart-1.5/crd-schemas/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"
     -schema-location "https://raw.githubusercontent.com/datreeio/CRDs-catalog/$REF/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json")
mkdir -p "$HERE/kubeconform-cache"
rc=0
while IFS= read -r f; do
  rel="${f#"$DIR"/}"
  if head -1 "$f" | grep -q '^RENDER-FAILED'; then echo "SKIP-FAILED-RENDER $rel"; continue; fi
  kv=1.30.0
  case "$rel" in examples/*/*) kv="$(echo "$rel" | cut -d/ -f2)" ;; esac
  if out="$(kubeconform -strict -summary -cache "$HERE/kubeconform-cache" -kubernetes-version "$kv" "${LOC[@]}" "$f" 2>&1)"; then
    echo "PASS $rel :: $(echo "$out" | tail -1)"
  else
    echo "FAIL $rel"; echo "$out" | sed 's/^/    /'; rc=1
  fi
done < <(find "$DIR" -name '*.yaml' | sort)
exit $rc
