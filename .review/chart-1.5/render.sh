#!/usr/bin/env bash
# Render every example and every consumer values set with one chart directory, for baseline/diff (review chart 1.5).
# Usage: bash .review/chart-1.5/render.sh <chart-dir> <out-dir>      (out-dir must not exist yet)
# A failed render is kept as "RENDER-FAILED" + the error text, so failure parity is diffed too.
# Offline except helmfile (local chart via APP_CHART, --skip-deps). Never targets a cluster.
set -uo pipefail

CHART="$(cd "$1" && pwd)"
OUT="$2"
[[ ! -e "$OUT" ]] || { echo "out-dir $OUT exists" >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"   # .../kubernetes
P="$ROOT/k8s-platform"
CRD=(--api-versions gateway.networking.k8s.io/v1 --api-versions monitoring.coreos.com/v1)
mkdir -p "$OUT/examples" "$OUT/fixtures" "$OUT/consumers" "$OUT/helmfile"
OUT="$(cd "$OUT" && pwd)"

# r <out-file> <release> <namespace> <kube-version> [values files...]
r() {
  local file=$1 rel=$2 ns=$3 kv=$4 err; shift 4
  local args=()
  for f in "$@"; do args+=(-f "$f"); done
  if ! err="$(helm template "$rel" "$CHART" -n "$ns" --kube-version "$kv" "${CRD[@]}" ${args[@]+"${args[@]}"} 2>&1 >"$file")"; then
    printf 'RENDER-FAILED\n%s\n' "$err" >"$file"
  fi
}

# values.yaml of an app dir -> release + namespace as the consumer helmfile derives them.
app_render() {
  local values=$1 dest=$2; shift 2
  local appdir app envdir ns wl slug
  appdir="$(dirname "$values")"; app="$(basename "$appdir")"; envdir="$(dirname "$appdir")"
  ns="$(yq '.namespaceOverride // ""' "$values" 2>/dev/null)"; [[ -n "$ns" && "$ns" != "null" ]] || ns="$app"
  slug="$(echo "${values#"$ROOT"/}" | sed 's#/values.yaml$##; s#/#__#g')"
  r "$dest/$slug.yaml" "$app" "$ns" 1.30.0 "$values"
  wl="$envdir/whitelist/$app.yaml"
  [[ ! -f "$wl" ]] || r "$dest/$slug+whitelist.yaml" "$app" "$ns" 1.30.0 "$values" "$wl"
  # e2e: overlays are loaded last for every release (scripts/e2e.sh E2E_OVERLAY_DIR).
  if [[ "$values" == "$P/tests/fixtures/e2e/deploy/"* ]]; then
    local ov=("$values")
    [[ ! -f "$wl" ]] || ov+=("$wl")
    ov+=("$P/tests/fixtures/e2e/overlays/deploy/common.yaml")
    [[ ! -f "$P/tests/fixtures/e2e/overlays/deploy/$app.yaml" ]] || ov+=("$P/tests/fixtures/e2e/overlays/deploy/$app.yaml")
    r "$dest/$slug+overlay-deploy.yaml" "$app" "$ns" 1.30.0 "${ov[@]}"
    r "$dest/$slug+overlay-dry-run.yaml" "$app" "$ns" 1.30.0 "$values" "$P/tests/fixtures/e2e/overlays/dry-run/common.yaml"
  fi
}

# 1. Defaults + examples on the 3 Kubernetes versions of tests/validate.sh.
for v in 1.25.0 1.30.0 1.33.0; do
  mkdir -p "$OUT/examples/$v"
  r "$OUT/examples/$v/default.yaml" demo demo "$v"
  for f in "$CHART"/examples/*.yaml; do
    r "$OUT/examples/$v/$(basename "$f")" demo demo "$v" "$f"
  done
done

# 2. Platform fixtures (deploy, e2e, discovery).
while IFS= read -r f; do app_render "$f" "$OUT/fixtures"; done < <(
  find "$P/tests/fixtures/deploy" "$P/tests/fixtures/e2e" "$P/tests/fixtures/discovery" -name values.yaml | sort)

# 3. Consumer repos reachable on disk: app values of k8s-deploy (all envs, incl. prod: offline render only).
while IFS= read -r f; do app_render "$f" "$OUT/consumers"; done < <(
  find "$ROOT/k8s-deploy/deploy" "$ROOT/k8s-platform-service/services" -name values.yaml 2>/dev/null | sort)

# 4. Consumer repos through their own helmfile (universal-app releases only), dev + staging (prod: never by Claude).
for repo in k8s-deploy k8s-platform-service k8s-cluster-infra; do
  for env in dev staging; do
    sel=()
    [[ "$repo" != k8s-cluster-infra ]] || sel=(--selector name=namespaces-infra)
    file="$OUT/helmfile/$repo--$env.yaml"
    if ! err="$(cd "$ROOT/$repo" && APP_CHART="$CHART" helmfile -e "$env" ${sel[@]+"${sel[@]}"} template --skip-deps 2>&1 >"$file")"; then
      printf 'RENDER-FAILED\n%s\n' "$err" >"$file"
    fi
  done
done

find "$OUT" -name '*.yaml' | wc -l | xargs echo "files:"
grep -rl '^RENDER-FAILED' "$OUT" | sed "s#^$OUT/##" | sort | sed 's/^/failed: /'
