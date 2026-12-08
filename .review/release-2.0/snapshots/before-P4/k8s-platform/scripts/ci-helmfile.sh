#!/usr/bin/env bash
# Cluster operations for one environment with an explicit target (CI deploy jobs).
# Offline checks (list/lint/template/asserts/placeholders/SOPS) live in scripts/verify.sh.
#
# Usage: scripts/ci-helmfile.sh <dev|staging|prod> <diff|apply>
#   diff   helm diff against the cluster (read-only)
#   apply  helmfile apply (writes to the cluster), then checks for failed/pending releases
#
# Runs from the k8s-platform checkout. Application data: DEPLOY_DIR (k8s-deploy deploy/, must contain <env>/; required);
# cluster config + infra: clusters/<env>/ (VALUES_DIR = directory with clusters/, default: this repo).
# Target: kubeContext and clusterName come from clusters/<env>/config.yaml of this repo (no override).
# Only the applications of DEPLOY_DIR/<env>/ are deployed: discovery lives in helmfile.yaml.gotmpl, not here.
#         Locally the script uses your kubeconfig and
#         AWS profile and never rewrites your kubeconfig.
# CI environment (all defined in .gitlab-ci.yml; pipeline variables are disabled, SEC-01):
#   AWS_REGION, AWS_ID_TOKEN, PLAN_ROLE_ARN, APPLY_ROLE_ARN, AWS_ROLE_ARN (must equal the role
#   for MODE: diff -> PLAN_ROLE_ARN, apply -> APPLY_ROLE_ARN), EXPECTED_AWS_ACCOUNT_ID,
#   CHART_REGISTRY. After assuming, the role NAME must end in -plan-<env> (diff) or
#   -apply-<env> (apply); anything else aborts.
# HELMFILE_EXTRA_ARGS: local runs only (refused in CI). E2E_OVERLAY_DIR (scripts/e2e.sh test values) is refused in CI.
# kustomize is required only when an infra release declares jsonPatches/strategicMergePatches.
# Helm 3 is required (decision 2026-11-12, AUDIT F-09): any other major version aborts before touching the cluster.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}/.."

ENV_NAME="${1:-}"
MODE="${2:-}"

usage() {
  printf 'usage: %s <env> <diff|apply>   (env = a directory clusters/<env>/ with config.yaml)\n' "$0" >&2
  exit 2
}

VALUES_DIR="${VALUES_DIR:-.}"
if [[ ! -d "${VALUES_DIR}/clusters" ]]; then
  printf 'error: VALUES_DIR=%s must contain clusters/\n' "${VALUES_DIR}" >&2
  exit 2
fi
VALUES_DIR="$(cd "${VALUES_DIR}" && pwd)"
export VALUES_DIR
ENV_FILE="clusters/${ENV_NAME}/config.yaml"
if [[ -z "${ENV_NAME}" || ! "${ENV_NAME}" =~ ^[a-z0-9-]+$ || ! -f "${ENV_FILE}" ]]; then usage; fi
case "${MODE}" in diff | apply) ;; *) usage ;; esac
if [[ -z "${DEPLOY_DIR:-}" || ! -d "${DEPLOY_DIR}/${ENV_NAME}" ]]; then
  printf 'error: DEPLOY_DIR=%s must contain %s/ (k8s-deploy deploy/ directory)\n' "${DEPLOY_DIR:-<unset>}" "${ENV_NAME}" >&2
  exit 2
fi
DEPLOY_DIR="$(cd "${DEPLOY_DIR}" && pwd)"
export DEPLOY_DIR

in_ci() { [[ "${CI:-}" == "true" ]]; }

require_tools() {
  local missing=() t
  for t in "$@"; do
    command -v "${t}" >/dev/null 2>&1 || missing+=("${t}")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    printf 'error: missing tools: %s\n' "${missing[*]}" >&2
    exit 3
  fi
}

require_helm_plugins() {
  local plugins p
  plugins="$(helm plugin list 2>/dev/null | awk 'NR > 1 {print $1}')"
  for p in "$@"; do
    if ! grep -qx "${p}" <<<"${plugins}"; then
      printf 'error: missing helm plugin: %s\n' "${p}" >&2
      exit 3
    fi
  done
}

env_value() { # key
  local v
  v="$(yq -r ".$1 // \"\"" "${ENV_FILE}")"
  if [[ -z "${v}" ]]; then
    printf 'error: %s has no %s\n' "${ENV_FILE}" "$1" >&2
    exit 1
  fi
  printf '%s' "${v}"
}

guard_target() {
  if in_ci; then
    local var
    for var in APP_CHART HELMFILE_EXTRA_ARGS EKS_ACCESS_ROLE_ARN E2E_OVERLAY_DIR; do
      if [[ -n "${!var:-}" ]]; then
        printf 'error: %s must not be set in CI (SEC-01: no overridable deploy inputs)\n' "${var}" >&2
        exit 1
      fi
    done
    # The data deployed is always the deploy/ directory of the pipeline's own project (k8s-deploy).
    if [[ "${DEPLOY_DIR}" != "$(cd "${CI_PROJECT_DIR:?CI_PROJECT_DIR not set}/deploy" 2>/dev/null && pwd)" ]]; then
      printf 'error: DEPLOY_DIR=%s must be %s/deploy in CI (SEC-01)\n' "${DEPLOY_DIR}" "${CI_PROJECT_DIR}" >&2
      exit 1
    fi
  fi
  if [[ "$1" == CHANGEME-* || "$2" == CHANGEME-* ]]; then
    printf 'error: placeholder target (kubeContext=%s clusterName=%s); replace CHANGEME- values first\n' "$1" "$2" >&2
    exit 1
  fi
}

aws_setup() {
  if ! in_ci; then
    printf '==> local run: using your current AWS credentials\n'
    return 0
  fi
  local expected_arn role_suffix
  if [[ "${MODE}" == "apply" ]]; then
    expected_arn="${APPLY_ROLE_ARN:-}"
    role_suffix="-apply-${ENV_NAME}$"
  else
    expected_arn="${PLAN_ROLE_ARN:-}"
    role_suffix="-plan-${ENV_NAME}$"
  fi
  if [[ -z "${expected_arn}" ]]; then
    printf 'error: %s role ARN for %s is not defined by the job\n' "${MODE}" "${ENV_NAME}" >&2
    exit 1
  fi
  # shellcheck source=aws-oidc.sh
  source "${SCRIPT_DIR}/aws-oidc.sh"
  aws_oidc_setup "${expected_arn}"
  aws_oidc_assert_role "${role_suffix}"
  local account
  account="$(aws sts get-caller-identity --query Account --output text)"
  if [[ "${account}" != "${EXPECTED_AWS_ACCOUNT_ID:-}" ]]; then
    printf 'error: assumed identity is in account %s, expected %s for %s\n' \
      "${account}" "${EXPECTED_AWS_ACCOUNT_ID:-<unset>}" "${ENV_NAME}" >&2
    exit 1
  fi
  if [[ -n "${CHART_REGISTRY:-}" ]]; then
    ecr_helm_login "${CHART_REGISTRY}"
  fi
}

kubeconfig_setup() { # context cluster
  local ctx="$1" cluster="$2"
  if in_ci; then
    KUBECONFIG="$(mktemp)"
    export KUBECONFIG
    aws eks update-kubeconfig --region "${AWS_REGION:?AWS_REGION not set}" --name "${cluster}" \
      --alias "${ctx}" --kubeconfig "${KUBECONFIG}"
  elif ! kubectl config get-contexts "${ctx}" >/dev/null 2>&1; then
    printf 'error: kube context %s not found in your kubeconfig\n' "${ctx}" >&2
    exit 1
  fi
  printf '==> target: env=%s context=%s cluster=%s server=%s\n' "${ENV_NAME}" "${ctx}" "${cluster}" \
    "$(kubectl config view --context "${ctx}" --minify -o jsonpath='{.clusters[0].cluster.server}')"
}

# After apply: any release left failed/pending means the deploy is not healthy.
verify_releases() {
  local ctx="$1" bad
  bad="$(helm list --kube-context "${ctx}" --all-namespaces --failed --pending -q)"
  if [[ -n "${bad}" ]]; then
    printf 'error: releases not deployed cleanly on %s:\n%s\n' "${ctx}" "${bad}" >&2
    exit 1
  fi
  printf '==> no failed/pending releases on %s\n' "${ctx}"
}

require_helm3() {
  local major
  major="$(helm version --template '{{.Version}}' 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/')"
  if [[ "${major}" != "3" ]]; then
    printf 'error: helm major version %s; deploys require Helm 3 (decision 2026-11-12)\n' "${major:-<unknown>}" >&2
    exit 3
  fi
}

uses_patches() {
  grep -qsE '^[[:space:]]*(jsonPatches|strategicMergePatches):' "${VALUES_DIR}/clusters/${ENV_NAME}"/infra/*/release.yaml
}

main() {
  require_tools helmfile helm yq kubectl aws sops git
  if uses_patches; then require_tools kustomize; fi
  require_helm3
  require_helm_plugins secrets diff
  local ctx cluster extra=()
  ctx="$(env_value kubeContext)"
  cluster="$(env_value clusterName)"
  if [[ -n "${HELMFILE_EXTRA_ARGS:-}" ]]; then
    read -r -a extra <<<"${HELMFILE_EXTRA_ARGS}"
  fi
  guard_target "${ctx}" "${cluster}"
  aws_setup
  kubeconfig_setup "${ctx}" "${cluster}"
  case "${MODE}" in
    diff)
      helmfile --environment "${ENV_NAME}" --kube-context "${ctx}" ${extra[@]+"${extra[@]}"} \
        diff --suppress-secrets --context 3
      ;;
    apply)
      helmfile --environment "${ENV_NAME}" --kube-context "${ctx}" ${extra[@]+"${extra[@]}"} \
        apply --suppress-secrets --context 3
      verify_releases "${ctx}"
      ;;
  esac
}

main
