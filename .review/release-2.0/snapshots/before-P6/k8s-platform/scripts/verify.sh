#!/usr/bin/env bash
# SC2329: discovery cases run through "disc_${l}" (step_discovery); their helpers are only called from those cases.
# shellcheck disable=SC2329
# Single entry point for every check of k8s-platform: chart, Helmfile logic and the values it deploys (local and CI).
# Runs from the k8s-platform checkout. Application data: DEPLOY_DIR (k8s-deploy deploy/<env>/<app>/); cluster config and
# infra: clusters/<env>/{config.yaml,infra/}
# of this repo (VALUES_DIR overrides). ARCHITECTURE §7.3.
#
# Usage: scripts/verify.sh [--strict] [--only step[,step...]] [--list]
#   per env (dev|staging|prod): list:<env> lint:<env> template:<env> assert:<env>
#                               policy:<env> readiness:<env> placeholders:<env> infra:<env>
#   global: config-integrity chart toolchain platform-version env-schema infra-secrets sops:files sops:encrypt sops:decrypt shellcheck
#           discovery (all cases) | discovery:<a..q> (one case; fixtures in tests/fixtures/discovery/)
#   --strict   SKIP counts as FAIL (CI)
#
# Exit: 0 = no FAIL (WARN/SKIP allowed unless --strict) · 1 = at least one FAIL · 2 = usage error
#
# Environment:
#   DEPLOY_DIR           directory with <env>/<app>/values.yaml (k8s-deploy/deploy). Default: tests/fixtures/deploy
#                        (sample data, so the platform pipeline can render every env); CI of k8s-deploy sets it.
#   VALUES_DIR           directory with clusters/<env>/infra/ (default: this repo).
#   APP_CHART            chart for shared-chart releases. Default: ./charts/universal-app (chart lives in this repo)
#                        when that directory exists; otherwise the pinned OCI chart (needs
#                        VERIFY_NETWORK=1 and a registry login; in CI done here via OIDC).
#   VERIFY_NETWORK=1     allow network (OCI/HTTP charts, infra). Default offline:
#                        HTTP(S)_PROXY -> closed local port; helmfile runs with --skip-deps/--skip-refresh.
#   VERIFY_SOPS_DECRYPT=1  run sops:decrypt and allow lint/template of envs with a deploy/<env>/<app>/secrets.yaml (or infra secrets.<env>.enc.yaml)
#
# Release selector for list/lint/template/assert: source=local,chart=universal-app (ARCHITECTURE §7).
# Caches: <repo>/.verify/ (gitignored). HELM_PLUGINS stays at its default (read-only).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

ENVS=(dev staging prod)
GLOBAL_STEPS=(config-integrity chart toolchain platform-version env-schema infra-secrets sops:files sops:encrypt sops:decrypt shellcheck discovery)
SELECTOR="source=local,chart=universal-app"
VERIFY_NETWORK="${VERIFY_NETWORK:-0}"
VERIFY_SOPS_DECRYPT="${VERIFY_SOPS_DECRYPT:-0}"
VERIFY_DIR="${REPO_ROOT}/.verify"
FIXTURE_SOPS="tests/fixtures/sops"
VALUES_DIR="${VALUES_DIR:-${REPO_ROOT}}"
DEPLOY_DIR="${DEPLOY_DIR:-${REPO_ROOT}/tests/fixtures/deploy}"
# Steps that read values call need_values; steps that do not (chart, shellcheck, platform-version) run without it.
if [[ -d "${VALUES_DIR}/clusters" && -d "${DEPLOY_DIR}" ]]; then
  VALUES_DIR="$(cd "${VALUES_DIR}" && pwd)"
  DEPLOY_DIR="$(cd "${DEPLOY_DIR}" && pwd)"
  export VALUES_DIR DEPLOY_DIR
  VALUES_OK=1
else
  VALUES_OK=0
fi
STRICT=0

# ---------------------------------------------------------------- reporting
declare -a ROWS=()
FAILS=0
SKIPS=0
WARNS=0
record() { # status step detail
  ROWS+=("$(printf '| %-20s | %-5s | %s |' "$2" "$1" "$3")")
  case "$1" in
    FAIL) FAILS=$((FAILS + 1)) ;;
    SKIP) SKIPS=$((SKIPS + 1)) ;;
    WARN) WARNS=$((WARNS + 1)) ;;
  esac
}
log() { printf '==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
missing() { # step tool hint
  local t
  for t in helmfile helm yq; do
    if [[ "$2" == "${t}" ]]; then
      record SKIP "$1" "missing REQUIRED tool: $2 — install: $3, then: scripts/verify.sh --only $1"
      return 0
    fi
  done
  record SKIP "$1" "missing tool: $2 — install: $3, then: scripts/verify.sh --only $1"
}
need_values() { # step -> 0 if VALUES_DIR holds clusters/ and DEPLOY_DIR exists, else FAIL row
  if [[ "${VALUES_OK}" -ne 1 ]]; then
    record FAIL "$1" "VALUES_DIR=${VALUES_DIR} must contain clusters/ and DEPLOY_DIR=${DEPLOY_DIR} must exist"
    return 1
  fi
}
need_core() { # step -> 0 if helmfile/helm/yq present and VALUES_DIR is usable
  need_values "$1" || return 1
  have helmfile || { missing "$1" helmfile "https://helmfile.readthedocs.io/en/latest/#installation"; return 1; }
  have helm || { missing "$1" helm "https://helm.sh/docs/intro/install/"; return 1; }
  have yq || { missing "$1" yq "https://github.com/mikefarah/yq#install"; return 1; }
}

# ---------------------------------------------------------------- environment
isolate_env() {
  mkdir -p "${VERIFY_DIR}/helm/cache" "${VERIFY_DIR}/helm/config" "${VERIFY_DIR}/rendered"
  export HELM_CACHE_HOME="${VERIFY_DIR}/helm/cache"
  export HELM_CONFIG_HOME="${VERIFY_DIR}/helm/config"
  export HELM_REPOSITORY_CONFIG="${VERIFY_DIR}/helm/config/repositories.yaml"
  export HELM_REPOSITORY_CACHE="${VERIFY_DIR}/helm/cache/repository"
  export HELM_REGISTRY_CONFIG="${VERIFY_DIR}/helm/config/registry/config.json"
  export HELMFILE_CACHE_HOME="${VERIFY_DIR}/helmfile-cache"
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then
    local blackhole="http://127.0.0.1:9"
    export HTTP_PROXY="${blackhole}" HTTPS_PROXY="${blackhole}" ALL_PROXY="${blackhole}"
    export http_proxy="${blackhole}" https_proxy="${blackhole}" all_proxy="${blackhole}"
    export NO_PROXY="" no_proxy=""
  fi
  CHART_SOURCE="oci"
  if [[ -z "${APP_CHART:-}" && -d "charts/universal-app" ]]; then
    # The 4.x layout (helmfile.yaml.gotmpl, frozen for rollback) renders its namespaces release through extraObjects in
    # app mode; universal-app >= 2.0.0 refuses that (D64). Use the repo chart only while it is 1.x; otherwise the
    # operator passes APP_CHART=<a 1.x chart> explicitly, or the pinned OCI chart is used.
    local major
    major="$(awk '/^version:/ { split($2, v, "."); gsub(/["\047]/, "", v[1]); print v[1]; exit }' charts/universal-app/Chart.yaml)"
    if [[ "${major}" =~ ^[0-9]+$ && "${major}" -lt 2 ]]; then
      export APP_CHART="./charts/universal-app"
    else
      log "charts/universal-app is ${major}.x: not used for the 4.x layout (set APP_CHART to a 1.x chart to test it locally)"
    fi
  fi
  if [[ -n "${APP_CHART:-}" ]]; then CHART_SOURCE="local:${APP_CHART}"; fi
  REGISTRY_READY=0
}

offline_flags() { # helmfile subcommand flags that keep it offline (space separated)
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then printf '%s' "--skip-deps --skip-refresh"; else printf '%s' "--skip-deps"; fi
}

# The shared chart from OCI needs the network and, in CI, an ECR login via OIDC.
chart_available() { # step
  if [[ "${CHART_SOURCE}" != "oci" ]]; then return 0; fi
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then
    record SKIP "$1" "universal-app chart not available offline — run: APP_CHART=./charts/universal-app scripts/verify.sh --only $1"
    return 1
  fi
  if [[ "${REGISTRY_READY}" -eq 0 && "${CI:-}" == "true" && -n "${AWS_ID_TOKEN:-}" ]]; then
    # shellcheck source=aws-oidc.sh
    source "${SCRIPT_DIR}/aws-oidc.sh"
    # verify.sh is read-only: it may run with a plan or chart-pull role, never an apply role.
    if [[ -n "${HELMFILE_EXTRA_ARGS:-}" ]]; then
      printf 'error: HELMFILE_EXTRA_ARGS must not be set in CI\n' >&2
      exit 1
    fi
    aws_oidc_setup
    aws_oidc_assert_role '-(plan-(dev|staging|prod)|chart-pull)$'
    ecr_helm_login "${CHART_REGISTRY:?CHART_REGISTRY must be set in CI}"
  fi
  REGISTRY_READY=1
}

secrets_block() { # step env -> 0 if blocked (recorded SKIP)
  local files
  files="$( { find "${DEPLOY_DIR}/$2" -mindepth 2 -maxdepth 2 -name secrets.yaml; find "${VALUES_DIR}/clusters/$2/infra" -name "secrets.$2.enc.yaml"; } 2>/dev/null | sort | tr '\n' ' ')"
  if [[ -n "${files}" && "${VERIFY_SOPS_DECRYPT}" != "1" ]]; then
    record SKIP "$1" "needs sops decrypt of ${files}— run: VERIFY_SOPS_DECRYPT=1 scripts/verify.sh --only $1"
    return 0
  fi
  return 1
}

hf() { # env args... (global flags first)
  local env="$1"
  shift
  helmfile -e "${env}" "$@"
}

# ---------------------------------------------------------------- per-env steps
step_list() {
  local env="$1" step="list:$1" out="${VERIFY_DIR}/rendered/list-$1.json"
  need_core "${step}" || return 0
  log "${step}: helmfile -e ${env} -l ${SELECTOR} list"
  if hf "${env}" -l "${SELECTOR}" list --output json >"${out}"; then
    record PASS "${step}" "$(yq -p json -o yaml -r '[.[].name] | join(",")' "${out}")"
  else
    record FAIL "${step}" "helmfile list failed (see log)"
  fi
}

step_lint() {
  local env="$1" step="lint:$1" flags
  need_core "${step}" || return 0
  chart_available "${step}" || return 0
  secrets_block "${step}" "${env}" && return 0
  read -r -a flags <<<"$(offline_flags)"
  log "${step}: helmfile -e ${env} -l ${SELECTOR} lint ${flags[*]}"
  if hf "${env}" -l "${SELECTOR}" lint "${flags[@]}"; then
    record PASS "${step}" "chart=${CHART_SOURCE}"
  else
    record FAIL "${step}" "helmfile lint failed (see log)"
  fi
}

step_template() {
  local env="$1" step="template:$1" out="${VERIFY_DIR}/rendered/$1.yaml" flags
  need_core "${step}" || return 0
  chart_available "${step}" || return 0
  secrets_block "${step}" "${env}" && return 0
  read -r -a flags <<<"$(offline_flags)"
  log "${step}: helmfile -e ${env} -l ${SELECTOR} template ${flags[*]} > ${out#"${REPO_ROOT}"/}"
  if hf "${env}" -l "${SELECTOR}" template "${flags[@]}" >"${out}"; then
    record PASS "${step}" "$(yq ea '[.] | length' "${out}" | tail -1) docs -> .verify/rendered/$1.yaml"
  else
    record FAIL "${step}" "helmfile template failed (see log)"
  fi
}

# Environment isolation: the apps Helmfile lists for <env> are exactly the directories DEPLOY_DIR/<env>/*/ holding a
# values.yaml, and every values/secrets file of an app release comes from DEPLOY_DIR/<env>/ (never another env).
# Every YAML file of DEPLOY_DIR/<env>/ must parse (helmfile's own parse error does not name the file).
step_assert() {
  local env="$1" step="assert:$1" state="${VERIFY_DIR}/rendered/build-$1.yaml"
  need_core "${step}" || return 0
  local problems=() f want got list_all="${VERIFY_DIR}/rendered/list-all-$1.json" foreign
  [[ -d "${DEPLOY_DIR}/${env}" ]] || { record FAIL "${step}" "DEPLOY_DIR/${env}/ missing"; return 0; }
  while IFS= read -r f; do
    yq '.' "${f}" >/dev/null 2>&1 || problems+=("${f#"${DEPLOY_DIR}"/}: not valid YAML")
  done < <(find "${DEPLOY_DIR}/${env}" -type f -name '*.yaml' | sort)
  if [[ ${#problems[@]} -gt 0 ]]; then record FAIL "${step}" "${problems[*]}"; return 0; fi
  want="$(find "${DEPLOY_DIR}/${env}" -mindepth 2 -maxdepth 2 -name values.yaml -exec dirname {} \; | while IFS= read -r d; do printf '%s\n' "${d##*/}"; done | LC_ALL=C sort | paste -s -d, -)"
  if hf "${env}" -l group=apps list --output json >"${list_all}"; then
    got="$(yq -p json -o yaml -r '[.[].name] | sort | join(",")' "${list_all}")"
    [[ "${got}" == "${want}" ]] || problems+=("apps listed '${got}', directories '${want}'")
  else
    problems+=("helmfile list failed")
  fi
  log "${step}: helmfile -e ${env} -l group=apps build (values only from DEPLOY_DIR/${env}/)"
  if hf "${env}" -l group=apps build >"${state}" 2>/dev/null; then
    # shellcheck disable=SC2016 # $n is a yq variable, not a shell expansion
    foreign="$(DIR="${DEPLOY_DIR}/${env}/" yq ea -r '.releases[]? | .name as $n | ((.values // []) + (.secrets // []))[] | select(tag == "!!str") | select(test("^tests/fixtures/e2e/") | not) | select(startswith(strenv(DIR)) | not) | $n + ":" + .' "${state}" | { grep -v '^---$' || true; })" || foreign="yq-error"
    local inline
    # shellcheck disable=SC2016 # $n is a yq variable, not a shell expansion
    inline="$(yq ea -r '.releases[]? | .name as $n | (.values // [])[] | select(tag == "!!map") | $n' "${state}" | { grep -v '^---$' || true; })" || inline="yq-error"
    [[ -z "${foreign}" ]] || problems+=("values outside DEPLOY_DIR/${env}/: ${foreign//$'\n'/ }")
    [[ -z "${inline}" ]] || problems+=("inline values (shared values are not allowed): ${inline//$'\n'/ }")
  else
    problems+=("helmfile build failed")
  fi
  if [[ ${#problems[@]} -eq 0 ]]; then
    record PASS "${step}" "apps = directories (${want}); values only from DEPLOY_DIR/${env}/"
  else
    record FAIL "${step}" "${problems[*]}"
  fi
}

# Files whose content can reach env <env>; comment lines are ignored.
placeholder_scan() { # env -> prints file:line hits
  local env="$1" f
  local files=(helmfile.yaml.gotmpl "clusters/${env}/config.yaml")
  while IFS= read -r f; do files+=("${f}"); done < <(
    find "${DEPLOY_DIR}/${env}" -type f -name '*.yaml' 2>/dev/null | sort
    find "${VALUES_DIR}/clusters/${env}/infra" -mindepth 2 -maxdepth 2 -type f \( -name 'values.yaml' -o -name 'values.yaml.gotmpl' \
      -o -name release.yaml -o -name repositories.yaml -o -name "${env}.yaml" \) 2>/dev/null
  )
  for f in "${files[@]}"; do
    [[ -f "${f}" ]] || continue
    grep -nE 'CHANGEME-' "${f}" | grep -vE '^[0-9]+:[[:space:]]*#' | sed "s|^|${f#"${VALUES_DIR}"/}:|" | sed "s|^${DEPLOY_DIR}/|deploy/|" || true
  done
  # .sops.yaml: only the rule for this env. .gitlab-ci.yml: global variables, OIDC template, env block.
  if [[ -f .sops.yaml ]]; then
    ENVN="${env}" yq -r '.creation_rules[] | select((.path_regex | contains("secrets\\." + strenv(ENVN))) or (.path_regex | contains("deploy/" + strenv(ENVN) + "/"))) | .. | select(tag == "!!str") | select(test("CHANGEME-"))' .sops.yaml |
      sed 's|^|.sops.yaml:|'
  fi
  if [[ -f ci/k8s-deploy.gitlab-ci.yml ]]; then
    ENVN="${env}" yq -r '[.variables, .[".helmfile-aws"], .[".env-" + strenv(ENVN)]] | .. | select(tag == "!!str") | select(test("CHANGEME-"))' ci/k8s-deploy.gitlab-ci.yml |
      sed 's|^|ci/k8s-deploy.gitlab-ci.yml:|'
  fi
}

step_placeholders() {
  local env="$1" step="placeholders:$1" hits n
  need_values "${step}" || return 0
  have yq || { missing "${step}" yq "https://github.com/mikefarah/yq#install"; return 0; }
  hits="$(placeholder_scan "${env}")"
  if [[ -z "${hits}" ]]; then
    record PASS "${step}" "no CHANGEME- values reach ${env}"
    return 0
  fi
  n="$(printf '%s\n' "${hits}" | wc -l | tr -d ' ')"
  log "${step}: ${n} placeholder value(s) reach ${env}:"
  printf '%s\n' "${hits}" | sed 's/^/    /'
  if [[ "${env}" == "prod" ]]; then
    record FAIL "${step}" "${n} CHANGEME- value(s) in prod-affecting files (listed above)"
  else
    record WARN "${step}" "${n} CHANGEME- value(s) (listed above); FAIL only for prod"
  fi
}

step_infra() {
  local env="$1" step="infra:$1"
  need_core "${step}" || return 0
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then
    record SKIP "${step}" "upstream charts need network — run: VERIFY_NETWORK=1 scripts/verify.sh --only ${step}"
    return 0
  fi
  secrets_block "${step}" "${env}" && return 0
  log "${step}: helmfile -e ${env} -l group=infra template"
  if hf "${env}" -l group=infra template --skip-deps >"${VERIFY_DIR}/rendered/infra-${env}.yaml"; then
    record PASS "${step}" "-> .verify/rendered/infra-${env}.yaml"
  else
    record FAIL "${step}" "helmfile template (infra) failed"
  fi
}

# SEC-03: apps must not create cluster-scoped objects or bind powerful ClusterRoles.
POLICY_KINDS='^(ClusterRole|ClusterRoleBinding|CustomResourceDefinition|MutatingWebhookConfiguration|ValidatingWebhookConfiguration|PriorityClass|Namespace|StorageClass|PersistentVolume|ClusterSecretStore)$'
POLICY_ROLES='^(cluster-admin|admin|edit)$'
POLICY_ALLOWLIST="policy/cluster-scoped-allowlist.yaml"

step_policy() {
  local env="$1" step="policy:$1" out="${VERIFY_DIR}/rendered/policy-$1.yaml" sel="group=apps" note="" flags
  need_core "${step}" || return 0
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then
    sel="source=local,chart=universal-app"
    note=" (offline: universal-app local releases only; full group=apps needs VERIFY_NETWORK=1)"
  fi
  chart_available "${step}" || return 0
  secrets_block "${step}" "${env}" && return 0
  read -r -a flags <<<"$(offline_flags)"
  log "${step}: helmfile -e ${env} -l ${sel} template -> policy check"
  if ! hf "${env}" -l "${sel}" template "${flags[@]}" >"${out}"; then
    record FAIL "${step}" "helmfile template failed"
    return 0
  fi
  local found allowed violations
  # `yq e` (per document), not `ea`: in eval-all mode `.kind + "/" + .metadata.name` combines fields of
  # different documents (cartesian product) and pairs kinds with the wrong names.
  found="$(KINDS="${POLICY_KINDS}" ROLES="${POLICY_ROLES}" yq e -r '
    select(.kind != null)
    | select((.kind | test(strenv(KINDS)))
        or ((.kind == "RoleBinding" or .kind == "ClusterRoleBinding") and ((.roleRef.name // "") | test(strenv(ROLES)))))
    | .kind + "/" + (.metadata.name // "?")' "${out}" | { grep -v '^---$' || true; })" || found="yq-error/parse"
  # SEC-04 opt-out is invisible in rendered output: flag any service values enabling it.
  local priv
  priv=""
  local pf
  for pf in "${DEPLOY_DIR}/${env}"/*/values.yaml "${DEPLOY_DIR}/${env}"/whitelist/*.yaml; do
    [[ -f "${pf}" ]] || continue
    if [[ "$(yq '.rbac.allowPrivileged // false' "${pf}" 2>/dev/null)" == "true" ]]; then
      priv="$(printf '%s\nrbac.allowPrivileged/%s' "${priv}" "$(basename "$(dirname "${pf}")")")"
    fi
  done
  [[ -z "${priv}" ]] || found="$(printf '%s\n%s' "${found}" "${priv}")"
  # AUDIT F-05: privileged pod settings in the rendered workloads (host namespaces, hostPath, privileged or
  # privilege escalation on any container). The chart has no opt-in, so each hit needs review + allowlist entry.
  # @POD@ is replaced by the pod spec path of Deployment/StatefulSet/DaemonSet/Job and of CronJob.
  local pod_check secpriv
  pod_check='((@POD@.hostNetwork // false) or (@POD@.hostPID // false) or (@POD@.hostIPC // false)
    or (((@POD@.volumes // []) | map(select(has("hostPath"))) | length) > 0)
    or ((((@POD@.containers // []) + (@POD@.initContainers // []))
         | map(select((.securityContext.privileged // false) or (.securityContext.allowPrivilegeEscalation // false)))
         | length) > 0))'
  secpriv="$(yq e -r "select(.kind != null)
    | select(${pod_check//@POD@/.spec.template.spec} or ${pod_check//@POD@/.spec.jobTemplate.spec.template.spec})
    | \"PrivilegedPod/\" + .kind + \"/\" + .metadata.name" "${out}" | { grep -v '^---$' || true; })" || secpriv="yq-error/privileged-scan"
  [[ -z "${secpriv}" ]] || found="$(printf '%s\n%s' "${found}" "${secpriv}")"
  allowed=""
  if [[ -f "${POLICY_ALLOWLIST}" ]]; then
    allowed="$(yq -r '(.allow // [])[] | .kind + "/" + .name' "${POLICY_ALLOWLIST}")" || allowed=""
  fi
  violations="$(printf '%s\n' "${found}" | { grep -v '^$' || true; } | { if [[ -n "${allowed}" ]]; then grep -vxF -f <(printf '%s\n' "${allowed}") || true; else cat; fi; })"
  if [[ -n "${violations}" ]]; then
    record FAIL "${step}" "forbidden objects: ${violations//$'\n'/ } (allowlist: ${POLICY_ALLOWLIST})"
  elif [[ -n "${note}" ]]; then
    record WARN "${step}" "no forbidden objects${note}"
  else
    record PASS "${step}" "no cluster-scoped kinds or admin/edit bindings"
  fi
}

# SEC-07: committed secrets files must be SOPS-encrypted under data/stringData.
step_sops_files() {
  local step="sops:files" f bad=() n=0
  need_values "${step}" || return 0
  have yq || { missing "${step}" yq "https://github.com/mikefarah/yq#install"; return 0; }
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    n=$((n + 1))
    if [[ "$(yq -r 'has("sops")' "${f}")" != "true" ]]; then
      bad+=("${f}: not a SOPS file")
      continue
    fi
    if [[ -n "$(yq -r '.. | select(has("data") or has("stringData")) | (.data // {}), (.stringData // {}) | .. | select(tag == "!!str") | select(test("^ENC\\[") | not)' "${f}" 2>/dev/null)" ]]; then
      bad+=("${f}: plaintext value under data/stringData")
    fi
  done < <( { find "${DEPLOY_DIR}" -mindepth 3 -maxdepth 3 -type f -name 'secrets.yaml'; find "${VALUES_DIR}/clusters" -path '*/infra/*' -type f -name 'secrets.*.yaml'; } 2>/dev/null | sort)
  if [[ ${#bad[@]} -gt 0 ]]; then
    record FAIL "${step}" "${bad[*]}"
  else
    record PASS "${step}" "${n} secrets file(s) encrypted"
  fi
}

# ---------------------------------------------------------------- global steps
# Decision 2026-11-12 (AUDIT F-09): deploys use Helm 3. The CI image and local runs must provide Helm 3.
step_toolchain() {
  local step="toolchain" major
  have helm || { missing "${step}" helm "https://helm.sh/docs/intro/install/"; return 0; }
  major="$(helm version --template '{{.Version}}' 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/')"
  if [[ "${major}" == "3" ]]; then
    record PASS "${step}" "helm $(helm version --template '{{.Version}}') (Helm 3 required)"
  else
    record FAIL "${step}" "helm major version '${major}', Helm 3 required (decision 2026-11-12)"
  fi
}

# D51: structure of critical config files (schemas, chart metadata, CI, .sops.yaml, clusters/) — detects a file
# overwritten by unrelated content (incident 2026-11-13) with a clear message instead of a template error.
step_config_integrity() {
  local step="config-integrity" out rc=0
  out="$(scripts/check-config-integrity.sh . "${VALUES_DIR}" "${DEPLOY_DIR}" 2>&1)" || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    record PASS "${step}" "${out}"
  else
    record FAIL "${step}" "$(printf '%s' "${out}" | tr '\n' ';')"
  fi
}

# The shared chart lives in this repo (charts/universal-app, D50): its own offline checks (lint, render of every
# example on several Kubernetes versions, kubeconform when installed, failure cases) run in its tests/validate.sh.
# This step runs them and records one row.
step_chart() {
  local step="chart" rc=0
  log "${step}: bash charts/universal-app/tests/validate.sh"
  bash charts/universal-app/tests/validate.sh >"${VERIFY_DIR}/chart.log" 2>&1 || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    record PASS "${step}" "$(tail -1 "${VERIFY_DIR}/chart.log") (log: .verify/chart.log)"
  else
    record FAIL "${step}" "validate.sh exit ${rc}: $(tail -1 "${VERIFY_DIR}/chart.log") (log: .verify/chart.log)"
  fi
}

# Spec C4: k8s-deploy pins k8s-platform in ONE place (include ref); the template clones PLATFORM_REF, which must
# equal v$(cat VERSION) so that the included template and the cloned scripts are the same release.
step_platform_version() {
  local step="platform-version" v ref
  have yq || { missing "${step}" yq "https://github.com/mikefarah/yq#install"; return 0; }
  v="$(tr -d '[:space:]' <VERSION 2>/dev/null)"
  ref="$(yq -r '.variables.PLATFORM_REF' ci/k8s-deploy.gitlab-ci.yml 2>/dev/null)"
  if [[ -n "${v}" && "v${v}" == "${ref}" ]]; then
    record PASS "${step}" "VERSION ${v} == PLATFORM_REF ${ref}"
  else
    record FAIL "${step}" "VERSION '${v}' vs ci/k8s-deploy.gitlab-ci.yml PLATFORM_REF '${ref}' (must be v<VERSION>)"
  fi
}

# AUDIT F-20: clusters/<env>/config.yaml may only use keys of schemas/environment.yaml; `env` must equal the directory name.
step_env_schema() {
  local step="env-schema" schema="schemas/environment.yaml" f line key typ want bad=() n=0
  have yq || { missing "${step}" yq "https://github.com/mikefarah/yq#install"; return 0; }
  [[ -f "${schema}" ]] || { record FAIL "${step}" "${schema} missing"; return 0; }
  for f in clusters/*/config.yaml; do
    [[ -f "${f}" ]] || continue
    n=$((n + 1))
    if [[ "$(yq 'tag' "${f}")" != "!!map" ]]; then bad+=("${f}: not a map"); continue; fi
    [[ "$(yq -r '.env // ""' "${f}")" == "$(basename "$(dirname "${f}")")" ]] || bad+=("${f}: env must equal the directory name")
    while IFS= read -r line; do
      [[ -n "${line}" ]] || continue
      key="${line%=*}"
      typ="${line##*=}"
      want="$(KEY="${key}" yq '.[strenv(KEY)] // ""' "${schema}")"
      case "${want}" in
        string) want='!!str' ;;
        bool) want='!!bool' ;;
        int) want='!!int' ;;
        map) want='!!map' ;;
        list) want='!!seq' ;;
        "") bad+=("${f}: unknown key '${key}'"); continue ;;
        *) bad+=("${schema}: bad type '${want}' for ${key}"); continue ;;
      esac
      [[ "${typ}" == "${want}" ]] || bad+=("${f}: '${key}' is ${typ}, want ${want}")
    done < <(yq '.. | select(path | length > 0) | select([path[] | tag] | any_c(. == "!!int") | not) | (path | join(".")) + "=" + tag' "${f}")
  done
  [[ "${n}" -gt 0 ]] || bad+=("no clusters/*/config.yaml")
  if [[ ${#bad[@]} -gt 0 ]]; then
    record FAIL "${step}" "${bad[*]}"
  else
    record PASS "${step}" "${n} clusters/*/config.yaml match ${schema}"
  fi
}

# AUDIT F-07b: Grafana admin credentials come from an existing Secret, never from values.
step_infra_secrets() {
  local step="infra-secrets" f c kps bad=() n=0
  need_values "${step}" || return 0
  have yq || { missing "${step}" yq "https://github.com/mikefarah/yq#install"; return 0; }
  for c in "${VALUES_DIR}"/clusters/*/; do
    kps="${c}infra/kube-prometheus-stack"
    [[ -d "${kps}" ]] || continue
    n=$((n + 1))
    for f in "${kps}"/*.yaml; do
      [[ -f "${f}" ]] || continue
      if [[ "$(yq '.grafana | has("adminPassword")' "${f}" 2>/dev/null)" == "true" ]]; then bad+=("${f#"${VALUES_DIR}"/}: grafana.adminPassword set"); fi
    done
    if [[ -z "$(yq '.grafana.admin.existingSecret // ""' "${kps}/values.yaml")" ]]; then
      bad+=("${kps#"${VALUES_DIR}"/}/values.yaml: grafana.admin.existingSecret missing (chart default password would be used)")
    fi
  done
  if [[ ${#bad[@]} -gt 0 ]]; then
    record FAIL "${step}" "${bad[*]}"
  else
    record PASS "${step}" "grafana admin from an existing Secret in ${n} cluster(s) with kube-prometheus-stack"
  fi
}

# AUDIT F-18 (C checklist): rules the external audit caught and policy:<env> did not.
# Long-running workloads: replicas >= 2 or HPA min >= 2, PDB, NetworkPolicy, preStop when a Service selects them;
# Job/CronJob: NetworkPolicy. prod -> FAIL, other envs -> WARN.
step_readiness() {
  local env="$1" step="readiness:$1" out="${VERIFY_DIR}/rendered/readiness-$1.yaml" flags problems=() w kind ns name inst
  need_core "${step}" || return 0
  chart_available "${step}" || return 0
  secrets_block "${step}" "${env}" && return 0
  read -r -a flags <<<"$(offline_flags)"
  log "${step}: helmfile -e ${env} -l ${SELECTOR} template -> readiness rules"
  if ! hf "${env}" -l "${SELECTOR}" template "${flags[@]}" >"${out}"; then
    record FAIL "${step}" "helmfile template failed"
    return 0
  fi
  # Workloads are listed with `yq e` (per document): `yq ea` would emit the cartesian product of
  # kind/namespace/name/instance over all documents (N^4 lines) and this loop would never finish.
  while IFS= read -r w; do
    [[ -n "${w}" && "${w}" != "---" ]] || continue
    read -r kind ns name inst <<<"${w}"
    has() { # yq-filter -> 0 if at least one document matches
      [[ "$(KIND="${kind}" NS="${ns}" NAME="${name}" INST="${inst}" yq ea "[$1] | length" "${out}" | tail -1)" != "0" ]]
    }
    # One NetworkPolicy per release selects every pod of the release (instance label), workers and CronJobs included.
    if ! has 'select(.kind == "NetworkPolicy" and .metadata.namespace == strenv(NS) and .spec.podSelector.matchLabels."app.kubernetes.io/instance" == strenv(INST))'; then
      problems+=("${ns}/${kind}/${name}: no NetworkPolicy selecting its pods")
    fi
    case "${kind}" in Deployment | StatefulSet) ;; *) continue ;; esac
    if ! has 'select(.kind == "HorizontalPodAutoscaler" and .metadata.namespace == strenv(NS) and .spec.scaleTargetRef.name == strenv(NAME) and .spec.minReplicas >= 2)' &&
      ! has 'select(.kind == strenv(KIND) and .metadata.namespace == strenv(NS) and .metadata.name == strenv(NAME) and (.spec.replicas // 1) >= 2)'; then
      problems+=("${ns}/${kind}/${name}: replicas < 2 and no HPA with minReplicas >= 2")
    fi
    if ! has 'select(.kind == "PodDisruptionBudget" and .metadata.namespace == strenv(NS) and .spec.selector.matchLabels."app.kubernetes.io/instance" == strenv(INST))'; then
      problems+=("${ns}/${kind}/${name}: no PodDisruptionBudget")
    fi
    if has 'select(.kind == "Service" and .metadata.namespace == strenv(NS) and .spec.selector."app.kubernetes.io/instance" == strenv(INST) and .spec.selector."app.kubernetes.io/component" == "main")' &&
      ! has 'select(.kind == strenv(KIND) and .metadata.namespace == strenv(NS) and .metadata.name == strenv(NAME) and (.spec.template.spec.containers[0].lifecycle.preStop != null))'; then
      problems+=("${ns}/${kind}/${name}: behind a Service but no preStop (requests dropped on rollout)")
    fi
  done < <(KIND="" yq e 'select(.kind == "Deployment" or .kind == "StatefulSet" or .kind == "DaemonSet" or .kind == "CronJob" or (.kind == "Job" and (.metadata.annotations."helm.sh/hook" // "") == "")) | .kind + " " + .metadata.namespace + " " + .metadata.name + " " + (.metadata.labels."app.kubernetes.io/instance" // "-")' "${out}")
  if [[ ${#problems[@]} -eq 0 ]]; then
    record PASS "${step}" "replicas/HPA, PDB, NetworkPolicy, preStop OK for every workload"
  elif [[ "${env}" == "prod" ]]; then
    record FAIL "${step}" "${problems[*]}"
  else
    record WARN "${step}" "${#problems[@]} gap(s) (FAIL only for prod): ${problems[*]}"
  fi
}

sops_paths() { # key in expectations.yaml
  yq -r ".$1[]" "${FIXTURE_SOPS}/expectations.yaml"
}

step_sops_encrypt() {
  local step="sops:encrypt" work="${VERIFY_DIR}/sops"
  for t in sops age-keygen yq; do
    have "${t}" || { missing "${step}" "${t}" "https://github.com/getsops/sops / https://github.com/FiloSottile/age"; return 0; }
  done
  [[ -f "${FIXTURE_SOPS}/secrets.template.yaml" ]] || { record FAIL "${step}" "${FIXTURE_SOPS}/secrets.template.yaml missing"; return 0; }
  rm -rf "${work}"
  mkdir -p "${work}"
  (umask 077 && age-keygen -o "${work}/key.txt" 2>/dev/null)
  local pub
  pub="$(age-keygen -y "${work}/key.txt")"
  # Real path rules + encrypted_regex; KMS removed, age replaced by the throwaway test key.
  PUB="${pub}" yq '.creation_rules |= map(del(.kms) | .age = strenv(PUB))' .sops.yaml >"${work}/.sops.yaml"

  local problems=() p f v
  while IFS= read -r p; do
    mkdir -p "${work}/$(dirname "${p}")"
    cp "${FIXTURE_SOPS}/secrets.template.yaml" "${work}/${p}"
    if ! (cd "${work}" && env -u SOPS_AGE_RECIPIENTS -u SOPS_KMS_ARN -u SOPS_PGP_FP \
      sops encrypt --config .sops.yaml --in-place "${p}" 2>"${work}/err.txt"); then
      problems+=("${p}: not encrypted ($(head -c 120 "${work}/err.txt"))")
      continue
    fi
    while IFS= read -r f; do
      v="$(yq -r "${f}" "${work}/${p}")"
      [[ "${v}" == ENC\[* ]] || problems+=("${p}${f} not encrypted")
    done < <(sops_paths encrypted)
    while IFS= read -r f; do
      v="$(yq -r "${f}" "${work}/${p}")"
      [[ "${v}" == "$(yq -r "${f}" "${FIXTURE_SOPS}/secrets.template.yaml")" ]] || problems+=("${p}${f} changed (expected plaintext)")
    done < <(sops_paths plaintext)
  done < <(sops_paths accepted_paths)
  while IFS= read -r p; do
    mkdir -p "${work}/$(dirname "${p}")"
    cp "${FIXTURE_SOPS}/secrets.template.yaml" "${work}/${p}"
    if (cd "${work}" && sops encrypt --config .sops.yaml "${p}" >/dev/null 2>&1); then
      problems+=("${p}: encrypted but must be rejected")
    fi
    rm -f "${work:?}/${p}"
  done < <(sops_paths rejected_paths)
  if [[ ${#problems[@]} -eq 0 ]]; then
    record PASS "${step}" "$(sops_paths accepted_paths | wc -l | tr -d ' ') paths encrypted as expected, $(sops_paths rejected_paths | wc -l | tr -d ' ') rejected"
  else
    record FAIL "${step}" "${problems[*]}"
  fi
}

# Decrypts only the throwaway fixture, compares without printing values.
step_sops_decrypt() {
  local step="sops:decrypt" work="${VERIFY_DIR}/sops"
  if [[ "${VERIFY_SOPS_DECRYPT}" != "1" ]]; then
    record SKIP "${step}" "devops-guard requires confirmation for sops decrypt — run: VERIFY_SOPS_DECRYPT=1 scripts/verify.sh --only sops:encrypt,sops:decrypt"
    return 0
  fi
  have sops || { missing "${step}" sops "https://github.com/getsops/sops"; return 0; }
  local p problems=() out="${work}/decrypted.tmp.yaml"
  if [[ ! -f "${work}/key.txt" ]]; then
    record FAIL "${step}" "run sops:encrypt first"
    return 0
  fi
  while IFS= read -r p; do
    [[ -f "${work}/${p}" ]] || { problems+=("${p} missing"); continue; }
    if ! (cd "${work}" && SOPS_AGE_KEY_FILE="${work}/key.txt" sops decrypt --config .sops.yaml --output "${out}" "${p}" 2>/dev/null); then
      problems+=("${p}: decrypt failed")
      continue
    fi
    if ! cmp -s <(yq -o json -I0 'sort_keys(..)' "${out}") \
      <(yq -o json -I0 'sort_keys(..)' "${FIXTURE_SOPS}/secrets.template.yaml"); then
      problems+=("${p}: round-trip differs")
    fi
    rm -f "${out}"
  done < <(sops_paths accepted_paths)
  if [[ ${#problems[@]} -eq 0 ]]; then record PASS "${step}" "round-trip equal (values not printed)"; else record FAIL "${step}" "${problems[*]}"; fi
}

step_shellcheck() {
  have shellcheck || { missing shellcheck shellcheck "https://github.com/koalaman/shellcheck#installing"; return 0; }
  if (cd scripts && shellcheck -x -s bash ./*.sh ../providers/*/provider.sh); then record PASS shellcheck "scripts/*.sh providers/*/provider.sh"; else record FAIL shellcheck "see log above"; fi
}

# ---------------------------------------------------------------- discovery (auto-discovery behaviour)
# Each case copies the platform (helmfile.yaml.gotmpl, schemas/, clusters/) into .verify/discovery/<case>/
# (never the real tree), lays <case>/platform/ over it when present, and runs helmfile there with
# DEPLOY_DIR=tests/fixtures/discovery/<case>/deploy (a complete deploy/ tree). Offline: --skip-deps (+ --skip-refresh),
# E2E_OVERLAY_DIR unset. Template cases use the local chart (APP_CHART); version cases (f, g) unset it on purpose,
# because APP_CHART drops `version` by design.
DISCOVERY_FIXTURES="tests/fixtures/discovery"
DISCOVERY_CASES="a b c d e f g h i j k l m n o p q"
DISC_CHART=""

disc_case_dir() { # letter -> fixture dir name
  local d
  for d in "${DISCOVERY_FIXTURES}/$1"-*; do
    [[ -d "${d}" ]] && { basename "${d}"; return 0; }
  done
  return 1
}

disc_copy() { # fixture-name -> prints the copy path
  local dst="${VERIFY_DIR}/discovery/$1"
  rm -rf "${dst:?}"
  mkdir -p "${dst}/_out" "${dst}/platform"
  cp -R helmfile.yaml.gotmpl schemas "${dst}/platform/"
  cp -R "${VALUES_DIR}/clusters" "${dst}/platform/"
  if [[ -d "${DISCOVERY_FIXTURES}/$1/platform" ]]; then cp -R "${DISCOVERY_FIXTURES}/$1/platform/." "${dst}/platform/"; fi
  printf '%s' "${dst}"
}

dhf() { # dir chart-mode(local|pinned) env args... ; helmfile inside the copy, data from the fixture's deploy/
  local dir="$1" mode="$2" env="$3" deploy
  shift 3
  deploy="${REPO_ROOT}/${DISCOVERY_FIXTURES}/$(basename "${dir}")/deploy"
  if [[ "${mode}" == "local" && -n "${DISC_CHART}" ]]; then
    (cd "${dir}/platform" && env -u E2E_OVERLAY_DIR -u VALUES_DIR DEPLOY_DIR="${deploy}" APP_CHART="${DISC_CHART}" helmfile -e "${env}" "$@")
  else
    (cd "${dir}/platform" && env -u E2E_OVERLAY_DIR -u VALUES_DIR -u APP_CHART DEPLOY_DIR="${deploy}" helmfile -e "${env}" "$@")
  fi
}

disc_list() { # dir mode env out [selector] -> list --output json into out (stderr: out.err)
  local dir="$1" mode="$2" env="$3" out="$4"
  if [[ -n "${5:-}" ]]; then
    dhf "${dir}" "${mode}" "${env}" -l "$5" list --skip-deps --output json >"${out}" 2>"${out}.err"
  else
    dhf "${dir}" "${mode}" "${env}" list --skip-deps --output json >"${out}" 2>"${out}.err"
  fi
}

disc_count() { # list.json name -> number of releases with that name
  yq -p json -o yaml -r "[.[] | select(.name == \"$2\")] | length" "$1" 2>/dev/null || printf 'yq-error'
}

disc_field() { # list.json name field -> value of that field for the release
  yq -p json -o yaml -r ".[] | select(.name == \"$2\") | .$3" "$1" 2>/dev/null || printf 'yq-error'
}

disc_apps() { # list.json -> comma separated app names in list order
  yq -p json -o yaml -r '[.[] | select(.labels | test("group:apps")) | .name] | join(",")' "$1" 2>/dev/null || printf 'yq-error'
}

disc_template() { # dir env app out -> template one release with the local/available chart
  local flags
  read -r -a flags <<<"$(offline_flags)"
  dhf "$1" local "$2" -l "app=$3" template "${flags[@]}" >"$4" 2>"$4.err"
}

# Chart version as Helmfile resolved it, WITHOUT APP_CHART, from `list --output json` (`build` would pull the OCI chart).
DISC_VER=""
disc_version() { # dir env app -> sets DISC_VER
  local out="$1/_out/list-$2-$3.json"
  if disc_list "$1" pinned "$2" "${out}" "app=$3"; then
    DISC_VER="$(disc_field "${out}" "$3" version)"
  else
    DISC_VER="list-error"
  fi
}

disc_fail_msg() { # stderr file -> the helmfile `fail` message (first 150 chars)
  sed -n 's/.*error calling fail: //p' "$1" | head -1 | cut -c1-150
}

disc_expect_fail() { # step dir env pattern what [mode] -> 0 if list fails with stderr matching pattern (else FAIL row)
  local s="$1" d="$2" e="$3" pat="$4" what="$5" mode="${6:-local}" out="$2/_out/list-$3.json"
  if disc_list "${d}" "${mode}" "${e}" "${out}"; then
    record FAIL "${s}" "${what}: helmfile -e ${e} list succeeded, expected failure"
    return 1
  elif grep -qE "${pat}" "${out}.err"; then
    return 0
  else
    record FAIL "${s}" "${what}: failed for another reason: $(grep -m1 -iE 'err|fail' "${out}.err" | cut -c1-160)"
    return 1
  fi
}

# (a) new app directory in every env -> release in every env, helmfile untouched; image from its own global.imageRegistry.
disc_a() {
  local s="discovery:a" c d app="inventory-api" e img
  c="$(disc_case_dir a)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  cmp -s helmfile.yaml.gotmpl "${d}/platform/helmfile.yaml.gotmpl" || { record FAIL "${s}" "helmfile.yaml.gotmpl differs in the copy"; return 0; }
  for e in "${ENVS[@]}"; do
    disc_list "${d}" local "${e}" "${d}/_out/list-${e}.json" || { record FAIL "${s}" "list ${e} failed: $(disc_fail_msg "${d}/_out/list-${e}.json.err")"; return 0; }
    [[ "$(disc_count "${d}/_out/list-${e}.json" "${app}")" == "1" ]] || { record FAIL "${s}" "${app} not in list:${e}"; return 0; }
  done
  chart_available "${s}" || return 0
  disc_template "${d}" dev "${app}" "${d}/_out/template.yaml" || { record FAIL "${s}" "template failed: $(head -c 160 "${d}/_out/template.yaml.err")"; return 0; }
  img="$(yq ea -r "select(.kind == \"Deployment\" and .metadata.name == \"${app}\") | .spec.template.spec.containers[0].image" "${d}/_out/template.yaml" | { grep -v '^---$' || true; })"
  if [[ "${img}" == "registry.example.com/team-inventory/inventory-api:1.0.0" ]]; then
    record PASS "${s}" "${app} listed in dev/staging/prod, Deployment image ${img}; helmfile.yaml.gotmpl unchanged"
  else
    record FAIL "${s}" "Deployment image '${img}'"
  fi
}

# (b) values.yaml only (no secrets.yaml, no whitelist) -> renders in every env.
disc_b() {
  local s="discovery:b" c d app="values-only-svc" e ok=""
  c="$(disc_case_dir b)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  chart_available "${s}" || return 0
  for e in "${ENVS[@]}"; do
    disc_template "${d}" "${e}" "${app}" "${d}/_out/template-${e}.yaml" || { record FAIL "${s}" "template ${e} failed: $(head -c 160 "${d}/_out/template-${e}.yaml.err")"; return 0; }
    [[ -n "$(yq ea -r "select(.kind == \"Deployment\" and .metadata.name == \"${app}\") | .kind" "${d}/_out/template-${e}.yaml" | { grep -v '^---$' || true; })" ]] ||
      { record FAIL "${s}" "no Deployment ${app} in ${e}"; return 0; }
    ok="${ok}${e},"
  done
  record PASS "${s}" "${app} (values.yaml only) rendered a Deployment in ${ok%,}"
}

# (c) app directory only in deploy/dev/ -> absent from staging/prod.
disc_c() {
  local s="discovery:c" c d app="dev-only-svc" e got=""
  c="$(disc_case_dir c)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  for e in "${ENVS[@]}"; do
    disc_list "${d}" local "${e}" "${d}/_out/list-${e}.json" || { record FAIL "${s}" "list ${e} failed"; return 0; }
    got="${got}${e}=$(disc_count "${d}/_out/list-${e}.json" "${app}") "
  done
  if [[ "${got}" == "dev=1 staging=0 prod=0 " ]]; then record PASS "${s}" "${app} count ${got% }"; else record FAIL "${s}" "${app} count ${got% } (want dev=1 staging=0 prod=0)"; fi
}

# (d) app directory without values.yaml -> fail (never silently skipped).
disc_d() {
  local s="discovery:d" c d
  c="$(disc_case_dir d)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_expect_fail "${s}" "${d}" dev "half-svc: thiếu values.yaml" "dir without values.yaml" || return 0
  record PASS "${s}" "$(disc_fail_msg "${d}/_out/list-dev.json.err")"
}

# (e) env with no app -> fail; env directory missing -> fail; staging (control) lists.
disc_e() {
  local s="discovery:e" c d
  c="$(disc_case_dir e)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_list "${d}" local staging "${d}/_out/list-staging.json" || { record FAIL "${s}" "control: staging list failed"; return 0; }
  disc_expect_fail "${s}" "${d}" dev "không có app nào" "empty env" || return 0
  disc_expect_fail "${s}" "${d}" prod "prod/ không tồn tại" "missing env dir" || return 0
  record PASS "${s}" "empty dev and missing prod/ fail; staging lists"
}

# (f) appChart.version latest -> fail (pinned mode: APP_CHART would drop the version).
disc_f() {
  local s="discovery:f" c d
  c="$(disc_case_dir f)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_expect_fail "${s}" "${d}" dev "appChart.version .latest." "chart version latest" pinned || return 0
  record PASS "${s}" "$(disc_fail_msg "${d}/_out/list-dev.json.err")"
}

# (g) chart version per env: clusters/dev/config.yaml 2.1.0 (fixture), staging/prod from this repo.
disc_g() {
  local s="discovery:g" c d vd vs vp ws wp
  c="$(disc_case_dir g)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_version "${d}" dev base-svc
  vd="${DISC_VER}"
  disc_version "${d}" staging base-svc
  vs="${DISC_VER}"
  disc_version "${d}" prod base-svc
  vp="${DISC_VER}"
  ws="$(yq '.appChart.version' clusters/staging/config.yaml)"
  wp="$(yq '.appChart.version' clusters/prod/config.yaml)"
  if [[ "${vd}" == "2.1.0" && "${vs}" == "${ws}" && "${vp}" == "${wp}" ]]; then
    record PASS "${s}" "list (no APP_CHART) base-svc: dev=${vd}, staging=${vs}, prod=${vp}"
  else
    record FAIL "${s}" "list base-svc: dev=${vd} staging=${vs} prod=${vp} (want 2.1.0/${ws}/${wp})"
  fi
}

# (h) unknown chart key in values.yaml -> the chart schema rejects it at render time.
disc_h() {
  local s="discovery:h" c d
  c="$(disc_case_dir h)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  chart_available "${s}" || return 0
  if disc_template "${d}" dev typo-svc "${d}/_out/template.yaml"; then record FAIL "${s}" "template succeeded with deployment.replicaz"; return 0; fi
  if grep -q "replicaz" "${d}/_out/template.yaml.err"; then record PASS "${s}" "values.schema.json rejects deployment.replicaz"; else record FAIL "${s}" "failed for another reason: $(head -c 160 "${d}/_out/template.yaml.err")"; fi
}

# (i) secrets.yaml: plaintext (dev) and a key other than secret (prod) fail; an encrypted stub (staging) is accepted.
disc_i() {
  local s="discovery:i" c d
  c="$(disc_case_dir i)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_list "${d}" local staging "${d}/_out/list-staging.json" || { record FAIL "${s}" "staging (encrypted stub) list failed: $(disc_fail_msg "${d}/_out/list-staging.json.err")"; return 0; }
  disc_expect_fail "${s}" "${d}" dev "leaky-svc/secrets.yaml: chưa mã hóa SOPS" "plaintext secrets.yaml" || return 0
  disc_expect_fail "${s}" "${d}" prod "key .image. không được phép" "secrets.yaml outside secret" || return 0
  record PASS "${s}" "plaintext and non-secret keys refused; encrypted secrets.yaml accepted"
}

# (j) leftover files: dev.yaml in an app dir (old layout) and a file in deploy/<env>/ -> fail.
disc_j() {
  local s="discovery:j" c d
  c="$(disc_case_dir j)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_expect_fail "${s}" "${d}" dev "legacy-svc/dev.yaml: không được phép" "old-layout file" || return 0
  disc_expect_fail "${s}" "${d}" staging "notes.yaml: chỉ cho phép thư mục" "file in env dir" || return 0
  record PASS "${s}" "old-layout file and stray file refused"
}

# (k) two list runs identical; apps sorted by name whatever the creation order.
disc_k() {
  local s="discovery:k" c d n1 n2
  c="$(disc_case_dir k)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_list "${d}" local dev "${d}/_out/list-1.json" group=apps || { record FAIL "${s}" "list run 1 failed"; return 0; }
  disc_list "${d}" local dev "${d}/_out/list-2.json" group=apps || { record FAIL "${s}" "list run 2 failed"; return 0; }
  cmp -s "${d}/_out/list-1.json" "${d}/_out/list-2.json" || { record FAIL "${s}" "two list runs differ"; return 0; }
  n1="$(disc_apps "${d}/_out/list-1.json")"
  n2="$(printf '%s\n' "${n1}" | tr ',' '\n' | LC_ALL=C sort | paste -s -d, -)"
  if [[ "${n1}" == "${n2}" && "${n1}" == "aa-first-svc,mm-mid-svc,zz-last-svc" ]]; then record PASS "${s}" "2 runs identical, sorted: ${n1}"; else record FAIL "${s}" "order '${n1}'"; fi
}

# (l) namespace = values.yaml namespaceOverride, else the directory name; needs = namespaces + every infra release.
disc_l() {
  local s="discovery:l" c d n1 n2 needs
  c="$(disc_case_dir l)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_list "${d}" local dev "${d}/_out/list.json" || { record FAIL "${s}" "list failed"; return 0; }
  n1="$(disc_field "${d}/_out/list.json" needy-svc namespace)"
  n2="$(disc_field "${d}/_out/list.json" plain-svc namespace)"
  chart_available "${s}" || return 0
  dhf "${d}" local dev -l app=needy-svc build --skip-deps >"${d}/_out/build.yaml" 2>"${d}/_out/build.err" || { record FAIL "${s}" "build failed"; return 0; }
  needs="$(yq ea -r '.releases[]? | select(.name == "needy-svc") | (.needs // []) | join(",")' "${d}/_out/build.yaml" | { grep -v '^---$' || true; })"
  if [[ "${n1}" == "needy-ns" && "${n2}" == "plain-svc" && "${needs}" == *"/kube-system/namespaces"* && "${needs}" == *"/cert-manager/cert-manager"* ]]; then
    record PASS "${s}" "needy-svc -> ${n1}, plain-svc -> ${n2}; needs namespaces + infra"
  else
    record FAIL "${s}" "namespaces '${n1}'/'${n2}' (want needy-ns/plain-svc), needs '${needs}'"
  fi
}

# (m) default labels group=apps, app=<dir>, source=local are selectable.
disc_m() {
  local s="discovery:m" c d labels n1
  c="$(disc_case_dir m)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_list "${d}" local dev "${d}/_out/list.json" group=apps,app=labelled-svc,source=local || { record FAIL "${s}" "list -l failed"; return 0; }
  n1="$(disc_apps "${d}/_out/list.json")"
  labels="$(disc_field "${d}/_out/list.json" labelled-svc labels)"
  if [[ "${n1}" == "labelled-svc" && "${labels}" == *"group:apps"* && "${labels}" == *"app:labelled-svc"* && "${labels}" == *"source:local"* ]]; then
    record PASS "${s}" "-l group=apps,app=labelled-svc,source=local -> ${n1} (${labels})"
  else
    record FAIL "${s}" "selected '${n1}', labels '${labels}'"
  fi
}

# (n) whitelist: applied in dev; orphan file (staging) and a key outside the whitelist set (prod) fail.
disc_n() {
  local s="discovery:n" c d ann
  c="$(disc_case_dir n)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_expect_fail "${s}" "${d}" staging "whitelist mồ côi" "orphan whitelist" || return 0
  disc_expect_fail "${s}" "${d}" prod "deployment.replicas. không được phép trong whitelist" "whitelist key" || return 0
  chart_available "${s}" || return 0
  disc_template "${d}" dev web-svc "${d}/_out/template.yaml" || { record FAIL "${s}" "template failed: $(head -c 160 "${d}/_out/template.yaml.err")"; return 0; }
  ann="$(yq ea -r 'select(.kind == "Ingress") | .metadata.annotations["nginx.ingress.kubernetes.io/whitelist-source-range"]' "${d}/_out/template.yaml" | { grep -v '^---$' || true; })"
  if [[ "${ann}" == "10.0.0.0/8,192.168.0.0/16" ]]; then record PASS "${s}" "dev Ingress whitelist-source-range=${ann}; orphan + bad key refused"; else record FAIL "${s}" "dev Ingress annotation '${ann}'"; fi
}

# (o) whitelist guards: replacing a list of values.yaml (dev), a disabled target (staging), an annotation clash (prod).
disc_o() {
  local s="discovery:o" c d
  c="$(disc_case_dir o)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_expect_fail "${s}" "${d}" dev "networkPolicy.ingress. đã có trong values.yaml" "whitelist overwrite" || return 0
  disc_expect_fail "${s}" "${d}" staging "cần networkPolicy.enabled: true" "whitelist on disabled NetworkPolicy" || return 0
  disc_expect_fail "${s}" "${d}" prod "whitelist-source-range. đã có trong values.yaml" "annotation clash" || return 0
  record PASS "${s}" "overwrite, disabled target and annotation clash refused"
}

# (p) names: non-DNS-1123 directory (dev), infra release name (staging); invalid YAML (prod) fails the render.
disc_p() {
  local s="discovery:p" c d
  c="$(disc_case_dir p)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  disc_expect_fail "${s}" "${d}" dev "Bad_Name: tên thư mục app phải là DNS-1123" "bad directory name" || return 0
  disc_expect_fail "${s}" "${d}" staging "trùng tên release hạ tầng .cert-manager." "infra name" || return 0
  disc_expect_fail "${s}" "${d}" prod "fromYaml" "invalid YAML (assert:<env> names the file)" || return 0
  record PASS "${s}" "bad name, infra name and invalid YAML refused"
}

# (q) infra belongs to its cluster: clusters/dev/infra/extra-tool (fixture) is a dev release only; staging may then use the
#     name for an application (no collision there), prod has neither.
disc_q() {
  local s="discovery:q" c d dv sg pr
  c="$(disc_case_dir q)" || { record FAIL "${s}" "fixture missing"; return 0; }
  d="$(disc_copy "${c}")"
  for e in "${ENVS[@]}"; do
    disc_list "${d}" local "${e}" "${d}/_out/list-${e}.json" || { record FAIL "${s}" "list ${e} failed: $(disc_fail_msg "${d}/_out/list-${e}.json.err")"; return 0; }
  done
  dv="$(yq -p json -o yaml -r '[.[] | select(.name == "extra-tool") | .labels] | join(";")' "${d}/_out/list-dev.json")"
  sg="$(yq -p json -o yaml -r '[.[] | select(.name == "extra-tool") | .labels] | join(";")' "${d}/_out/list-staging.json")"
  pr="$(disc_count "${d}/_out/list-prod.json" extra-tool)"
  if [[ "${dv}" == *"group:infra"* && "${sg}" == *"group:apps"* && "${sg}" != *"group:infra"* && "${pr}" == "0" ]]; then
    record PASS "${s}" "extra-tool: dev infra release, staging application, prod absent"
  else
    record FAIL "${s}" "extra-tool labels dev='${dv}' staging='${sg}', prod count=${pr}"
  fi
}

step_discovery() { # [letter]
  local cases="${1:-${DISCOVERY_CASES}}" l
  need_core discovery || return 0
  [[ -d "${DISCOVERY_FIXTURES}" ]] || { record FAIL discovery "${DISCOVERY_FIXTURES}/ missing"; return 0; }
  DISC_CHART=""
  if [[ "${CHART_SOURCE}" == local:* ]]; then
    DISC_CHART="${APP_CHART}"
    if [[ -d "${DISC_CHART}" ]]; then DISC_CHART="$(cd "${DISC_CHART}" && pwd)"; fi
  fi
  log "discovery: cases ${cases} on copies in .verify/discovery/ (chart=${DISC_CHART:-oci})"
  for l in ${cases}; do
    case "${l}" in
      a | b | c | d | e | f | g | h | i | j | k | l | m | n | o | p | q) "disc_${l}" ;;
      *) printf 'error: unknown discovery case %s (a..q)\n' "${l}" >&2; exit 2 ;;
    esac
  done
}

# ---------------------------------------------------------------- driver
all_steps() {
  local e
  for e in "${ENVS[@]}"; do printf '%s\n' "list:${e}" "lint:${e}" "template:${e}" "assert:${e}" "policy:${e}" "readiness:${e}" "placeholders:${e}" "infra:${e}"; done
  printf '%s\n' "${GLOBAL_STEPS[@]}"
}

run_step() {
  local name="${1%%:*}" arg="${1#*:}"
  case "$1" in
    list:* | lint:* | template:* | assert:* | policy:* | readiness:* | placeholders:* | infra:*)
      case "${arg}" in dev | staging | prod) ;; *) printf 'error: unknown env in %s\n' "$1" >&2; exit 2 ;; esac
      case "${name}" in
        list) step_list "${arg}" ;;
        lint) step_lint "${arg}" ;;
        template) step_template "${arg}" ;;
        assert) step_assert "${arg}" ;;
        policy) step_policy "${arg}" ;;
        readiness) step_readiness "${arg}" ;;
        placeholders) step_placeholders "${arg}" ;;
        infra) step_infra "${arg}" ;;
      esac
      ;;
    config-integrity) step_config_integrity ;;
    chart) step_chart ;;
    toolchain) step_toolchain ;;
    platform-version) step_platform_version ;;
    env-schema) step_env_schema ;;
    infra-secrets) step_infra_secrets ;;
    sops:files) step_sops_files ;;
    sops:encrypt) step_sops_encrypt ;;
    sops:decrypt) step_sops_decrypt ;;
    shellcheck) step_shellcheck ;;
    discovery) step_discovery ;;
    discovery:*) step_discovery "${arg}" ;;
    *) printf 'error: unknown step %s (see --list)\n' "$1" >&2; exit 2 ;;
  esac
}

usage() {
  sed -n '2,24p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

main() {
  local only="" s
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --strict) STRICT=1 ;;
      --only)
        [[ $# -ge 2 ]] || usage 2
        only="$2"
        shift
        ;;
      --list) all_steps; exit 0 ;;
      -h | --help) usage 0 ;;
      *) printf 'error: unknown argument %s\n' "$1" >&2; usage 2 ;;
    esac
    shift
  done
  isolate_env
  local steps=()
  if [[ -n "${only}" ]]; then
    IFS=',' read -r -a steps <<<"${only}"
  else
    while IFS= read -r s; do steps+=("${s}"); done < <(all_steps)
  fi
  for s in "${steps[@]}"; do run_step "${s}"; done

  printf '\n| %-20s | %-5s | %s |\n|---|---|---|\n' "step" "result" "detail"
  printf '%s\n' "${ROWS[@]}"
  printf '\nFAIL=%d WARN=%d SKIP=%d strict=%d network=%s chart=%s\n' \
    "${FAILS}" "${WARNS}" "${SKIPS}" "${STRICT}" "${VERIFY_NETWORK}" "${CHART_SOURCE}"
  if [[ "${FAILS}" -gt 0 ]]; then exit 1; fi
  if [[ "${STRICT}" -eq 1 && "${SKIPS}" -gt 0 ]]; then
    printf 'strict: %d skipped step(s) count as failure\n' "${SKIPS}"
    exit 1
  fi
  exit 0
}

main "$@"
