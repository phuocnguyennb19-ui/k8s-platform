#!/usr/bin/env bash
# Structural integrity of the files k8s-platform relies on (D51). Catches a file overwritten by unrelated
# content (incident 2026-11-13: schemas/environment.yaml replaced by an nginx config) before helmfile or CI
# trip over it with an obscure template error.
#
# Usage: scripts/check-config-integrity.sh [<platform-dir>] [<values-dir>] [<deploy-dir>]
#   defaults: the repo containing this script; $VALUES_DIR or that same repo (clusters/<env>/infra/); $DEPLOY_DIR
#   (k8s-deploy deploy/; application checks skipped if unset or absent).
# Output: one line per problem, "OK <n> checks" on success. Exit 1 on any problem, 2 on usage error.
# Needs: yq (mikefarah v4), jq.
set -uo pipefail

PLATFORM="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
VALUES="${2:-${VALUES_DIR:-${PLATFORM}}}"
DEPLOY="${3:-${DEPLOY_DIR:-}}"
command -v yq >/dev/null 2>&1 || { echo "missing tool: yq"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "missing tool: jq"; exit 2; }

problems=0
checks=0
bad() { printf 'FAIL %s: %s\n' "$1" "$2"; problems=$((problems + 1)); }
yaml_ok() { yq '.' "$1" >/dev/null 2>&1; }

# expect <file> <description> <yq boolean expression>
expect() {
  local f="$1" what="$2" expr="$3"
  checks=$((checks + 1))
  if [[ ! -f "${f}" ]]; then bad "${f}" "missing"; return; fi
  if ! yaml_ok "${f}"; then bad "${f}" "not valid YAML (overwritten?)"; return; fi
  [[ "$(yq "${expr}" "${f}" 2>/dev/null)" == "true" ]] || bad "${f}" "${what}"
}

cd "${PLATFORM}" || exit 2

# --- schemas/environment.yaml: flat map "<path>: string|bool|int|map|list", required top-level keys present
expect schemas/environment.yaml "must be a map of key -> string|bool|int|map|list" \
  'tag == "!!map" and ([.[] | select(. != "string" and . != "bool" and . != "int" and . != "map" and . != "list")] | length) == 0 and length > 0'
expect schemas/environment.yaml "must declare kubeContext, kubeVersion, appChart, helmDefaults, podSecurity, namespaces" \
  '(["kubeContext","kubeVersion","appChart","helmDefaults","podSecurity","namespaces"] - keys) | length == 0'

# --- chart
expect charts/universal-app/Chart.yaml "must be chart universal-app with a SemVer version and kubeVersion" \
  '.apiVersion == "v2" and .name == "universal-app" and (.version | test("^[0-9]+\\.[0-9]+\\.[0-9]+")) and (.kubeVersion | type) == "!!str"'
checks=$((checks + 1))
if [[ ! -f charts/universal-app/values.schema.json ]]; then bad charts/universal-app/values.schema.json "missing"
elif ! jq -e '.type == "object" and (.properties.deployment | type) == "object" and (.properties.networkPolicy | type) == "object"' \
  charts/universal-app/values.schema.json >/dev/null 2>&1; then
  bad charts/universal-app/values.schema.json "not the universal-app values schema (JSON object with properties.deployment/networkPolicy)"
fi
expect charts/universal-app/values.yaml "must be the chart defaults (deployment, image, service, networkPolicy)" \
  '(.deployment | tag) == "!!map" and (.image | tag) == "!!map" and (.service | tag) == "!!map" and (.networkPolicy | tag) == "!!map"'

# --- platform configuration
checks=$((checks + 1))
[[ "$(tr -d '[:space:]' <VERSION 2>/dev/null)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || bad VERSION "must hold a SemVer version"
expect .sops.yaml "must have creation_rules, each with a path_regex for a secrets file" \
  '(.creation_rules | length) > 0 and ([.creation_rules[] | select(.path_regex | test("secrets"))] | length) == (.creation_rules | length)'
expect ci/k8s-deploy.gitlab-ci.yml "must be the k8s-deploy CI template (stages, PLATFORM_REF)" \
  '(.stages | length) > 0 and (.variables.PLATFORM_REF | test("^v[0-9]"))'
expect .gitlab-ci.yml "must be the k8s-platform pipeline (workflow, stages)" \
  '(.workflow | tag) == "!!map" and (.stages | length) > 0'
checks=$((checks + 1))
if [[ ! -f helmfile.yaml.gotmpl ]] || ! grep -q '^environments:' helmfile.yaml.gotmpl || ! grep -q '^releases:' helmfile.yaml.gotmpl \
  || ! grep -q 'schemas/environment.yaml' helmfile.yaml.gotmpl; then
  bad helmfile.yaml.gotmpl "missing environments:/releases: sections or the environment schema check"
fi

# --- clusters/<env>/config.yaml: Helmfile settings of each cluster/environment (no chart values)
checks=$((checks + 1))
compgen -G "clusters/*/config.yaml" >/dev/null || bad clusters/ "no clusters/<env>/config.yaml"
for f in clusters/*/config.yaml; do
  [[ -f "${f}" ]] || continue
  expect "${f}" "must be a map with env, kubeContext, appChart.chart and appChart.version" \
    'tag == "!!map" and (.env | type) == "!!str" and (.kubeContext | type) == "!!str" and (.appChart.chart | type) == "!!str" and (.appChart.version | type) == "!!str"'
done

# --- infra release metadata of every cluster
for f in "${VALUES}"/clusters/*/infra/*/release.yaml; do
  [[ -f "${f}" ]] || continue
  expect "${f}" "must be a YAML map (release metadata)" 'tag == "!!map"'
done

# --- application data (optional): every <env>/<app>/values.yaml and whitelist file must be a YAML map
if [[ -n "${DEPLOY}" && -d "${DEPLOY}" ]]; then
  for f in "${DEPLOY}"/*/*/values.yaml "${DEPLOY}"/*/whitelist/*.yaml; do
    [[ -f "${f}" ]] || continue
    expect "${f}" "must be a YAML map (application values)" 'tag == "!!map"'
  done
fi

if [[ "${problems}" -gt 0 ]]; then
  printf '%d problem(s) in %d checks\n' "${problems}" "${checks}"
  exit 1
fi
printf 'OK %d checks\n' "${checks}"
