#!/usr/bin/env bash
# Render examples + every consumer with one chart directory (copy of chart-2.0/render.sh for fix-deploy-2.1;
# prod values are never rendered: DL-03). Never contacts a cluster.
# Usage: bash .review/chart-2.0/render.sh <chart-dir> <out-dir>
#   PATCHED_ROOT=<dir>  also render the consumer helmfiles from <dir>/{k8s-deploy,k8s-platform-service,k8s-cluster-infra}
#                       (copies with external-patches applied) into <out>/helmfile-patched/
#   K8S_VERSIONS="..."  example matrix (default: the validate.sh matrix 1.30.0 1.30.14 1.37.3)
set -uo pipefail
export KUBECONFIG=/dev/null
CHART="$(cd "$1" && pwd)"
OUT="$2"
[[ ! -e "$OUT" ]] || { echo "out-dir $OUT exists" >&2; exit 2; }
mkdir -p "$OUT/examples" "$OUT/fixtures" "$OUT/consumers" "$OUT/helmfile"
OUT="$(cd "$OUT" && pwd)"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"   # .../kubernetes
P="$ROOT/k8s-platform"
CRD=(--api-versions gateway.networking.k8s.io/v1 --api-versions monitoring.coreos.com/v1)
read -r -a VERSIONS <<<"${K8S_VERSIONS:-1.30.0 1.30.14 1.37.3}"

r() {   # r <out-file> <release> <namespace> <kube-version> [values files...]
  local file=$1 rel=$2 ns=$3 kv=$4 err; shift 4
  local args=()
  for f in "$@"; do args+=(-f "$f"); done
  if ! err="$(helm template "$rel" "$CHART" -n "$ns" --kube-version "$kv" "${CRD[@]}" ${args[@]+"${args[@]}"} 2>&1 >"$file")"; then
    printf 'RENDER-FAILED\n%s\n' "$err" >"$file"
  fi
}

app_render() {   # same release/namespace derivation as the consumer helmfiles
  local values=$1 dest=$2
  local appdir app envdir ns wl slug
  appdir="$(dirname "$values")"; app="$(basename "$appdir")"; envdir="$(dirname "$appdir")"
  ns="$(yq '.namespaceOverride // ""' "$values" 2>/dev/null)"; [[ -n "$ns" && "$ns" != "null" ]] || ns="$app"
  slug="$(echo "${values#"$ROOT"/}" | sed 's#/values.yaml$##; s#/#__#g')"
  r "$dest/$slug.yaml" "$app" "$ns" 1.30.0 "$values"
  wl="$envdir/whitelist/$app.yaml"
  [[ ! -f "$wl" ]] || r "$dest/$slug+whitelist.yaml" "$app" "$ns" 1.30.0 "$values" "$wl"
  if [[ "$values" == "$P/tests/fixtures/e2e/deploy/"* ]]; then
    local ov=("$values")
    [[ ! -f "$wl" ]] || ov+=("$wl")
    ov+=("$P/tests/fixtures/e2e/overlays/deploy/common.yaml")
    [[ ! -f "$P/tests/fixtures/e2e/overlays/deploy/$app.yaml" ]] || ov+=("$P/tests/fixtures/e2e/overlays/deploy/$app.yaml")
    r "$dest/$slug+overlay-deploy.yaml" "$app" "$ns" 1.30.0 "${ov[@]}"
    r "$dest/$slug+overlay-dry-run.yaml" "$app" "$ns" 1.30.0 "$values" "$P/tests/fixtures/e2e/overlays/dry-run/common.yaml"
  fi
}

hf() {   # hf <consumer-root> <dest-dir>: universal-app releases of the 3 consumer repos, dev + staging (never prod)
  local croot=$1 dest=$2 repo env sel file err
  mkdir -p "$dest"
  for env in dev staging; do
    for spec in "k8s-deploy:" "k8s-platform-service:" "k8s-cluster-infra:name=namespaces-infra" "k8s-cluster-infra:name=platform-rbac" \
                "k8s-cluster-infra:name=platform-vap" "k8s-cluster-infra:name=cluster-issuers"; do
      repo="${spec%%:*}"; sel="${spec#*:}"
      file="$dest/$repo--$env${sel:+--${sel#name=}}.yaml"
      if ! err="$(cd "$croot/$repo" && APP_CHART="$CHART" helmfile -e "$env" ${sel:+--selector "$sel"} template --skip-deps 2>&1 >"$file")"; then
        printf 'RENDER-FAILED\n%s\n' "$err" >"$file"
      fi
    done
  done
}

for v in "${VERSIONS[@]}"; do
  mkdir -p "$OUT/examples/$v"
  r "$OUT/examples/$v/default.yaml" demo demo "$v"
  for f in "$CHART"/examples/*.yaml; do r "$OUT/examples/$v/$(basename "$f")" demo demo "$v" "$f"; done
done
while IFS= read -r f; do app_render "$f" "$OUT/fixtures"; done < <(
  find "$P/tests/fixtures/deploy" "$P/tests/fixtures/e2e" "$P/tests/fixtures/discovery" -name values.yaml -not -path '*/prod/*' | sort)
while IFS= read -r f; do app_render "$f" "$OUT/consumers"; done < <(
  find "$ROOT/k8s-deploy/deploy" "$ROOT/k8s-platform-service/services" -name values.yaml -not -path '*/prod/*' 2>/dev/null | sort)
hf "$ROOT" "$OUT/helmfile"
[[ -z "${PATCHED_ROOT:-}" ]] || hf "$(cd "$PATCHED_ROOT" && pwd)" "$OUT/helmfile-patched"

find "$OUT" -name '*.yaml' | wc -l | xargs echo "files:"
grep -rl '^RENDER-FAILED' "$OUT" | sed "s#^$OUT/##" | sort | sed 's/^/failed: /'
