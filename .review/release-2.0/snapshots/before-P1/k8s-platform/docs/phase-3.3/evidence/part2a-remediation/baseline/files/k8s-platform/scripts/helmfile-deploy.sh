#!/usr/bin/env bash
# Cluster operation (diff/apply) for ONE environment of the repository in the current directory
# (k8s-cluster-infra, k8s-deploy or k8s-platform-service). Replaces scripts/ci-helmfile.sh for the 4-repo layout;
# ci-helmfile.sh stays for the platform 4.x path until step 9 (docs/MIGRATION.md).
#
# Usage: cd <repo> && <k8s-platform>/scripts/helmfile-deploy.sh <env> <diff|apply>
#   diff       helm diff against the cluster (read-only)
#   bootstrap  apply ONLY releases labelled tier=bootstrap (k8s-cluster-infra platform-rbac: releaseHome namespaces, RBAC,
#              ValidatingAdmissionPolicy) with the operator's cluster-admin kubeconfig. Manual break-glass step, refused in
#              CI. diff/apply never touch tier=bootstrap releases (the CI identities cannot, by design).
#   apply  helmfile apply (writes to the cluster), then every release of THIS repo must be `deployed` AND its
#          workloads (Deployment/StatefulSet/DaemonSet labelled app.kubernetes.io/instance=<release>) must finish
#          their rollout. A release that fails this check is rolled back to its previous revision (never uninstalled)
#          and the job fails. Helm `atomic` (helmDefaults) already rolls back a release whose own wait fails.
#
# Target: kubeContext (+ clusterName when the provider needs it) and provider from environments/<env>.yaml of the repo
# (no override in CI). The provider adapter (providers/<provider>/provider.sh) does every platform-specific step;
# this script only uses the Kubernetes API, Helm and Helmfile.
# Only the releases rendered by the repo's own helmfile.yaml.gotmpl are touched: no selector, no extra args in CI.
# Before apply on a consumer repo, every environments/<env>.yaml apiVersions entry must exist on the cluster
# (CRDs installed by k8s-cluster-infra): k8s-cluster-infra deploys first.
#
# Environment:
#   PROVIDER          optional; when set (CI template input) it must equal `provider` in environments/<env>.yaml
#   HEALTH_TIMEOUT    rollout wait per workload after apply (default 300s)
#   PLATFORM_DIR      k8s-platform checkout (default: the directory of this script's parent)
#   KUBE_CONTEXT      local runs only: deploy to this context instead of environments/<env>.yaml kubeContext
#                     (deploy tests on a throwaway local cluster). Refused in CI.
#   APP_CHART         local runs only: local universal-app chart path (read by helmfile.yaml.gotmpl). Refused in CI.
#   HELMFILE_EXTRA_ARGS, DEPLOY_DIR   local runs only. Refused in CI (SEC-01: no overridable deploy inputs).
# Helm 3 is required (decision 2026-11-12, AUDIT F-09).
set -euo pipefail

PLATFORM_DIR="${PLATFORM_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export PLATFORM_DIR
ENV_NAME="${1:-}"
MODE="${2:-}"
ENV_FILE="environments/${ENV_NAME}.yaml"

usage() {
  printf 'usage: %s <env> <diff|apply|bootstrap>   (run from the repo root; env = environments/<env>.yaml)\n' "$0" >&2
  exit 2
}

if [[ -z "${ENV_NAME}" || ! "${ENV_NAME}" =~ ^[a-z0-9-]+$ || ! -f "${ENV_FILE}" || ! -f helmfile.yaml.gotmpl ]]; then usage; fi
case "${MODE}" in diff | apply | bootstrap) ;; *) usage ;; esac
# Releases this run may touch: bootstrap mode = tier=bootstrap only; pipeline modes = everything else.
if [[ "${MODE}" == "bootstrap" ]]; then SCOPE="tier=bootstrap"; else SCOPE="tier!=bootstrap"; fi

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

require_helm3() {
  local major
  major="$(helm version --template '{{.Version}}' 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/')"
  if [[ "${major}" != "3" ]]; then
    printf 'error: helm major version %s; deploys require Helm 3\n' "${major:-<unknown>}" >&2
    exit 3
  fi
  if ! helm plugin list 2>/dev/null | awk 'NR > 1 {print $1}' | grep -qx diff; then
    printf 'error: missing helm plugin: diff\n' >&2
    exit 3
  fi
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

guard_inputs() {
  local var
  if in_ci && [[ "${MODE}" == "bootstrap" ]]; then
    printf 'error: bootstrap is a manual break-glass step with the cluster-admin identity; never run it in CI\n' >&2
    exit 1
  fi
  if in_ci; then
    for var in APP_CHART HELMFILE_EXTRA_ARGS DEPLOY_DIR KUBE_CONTEXT; do
      if [[ -n "${!var:-}" ]]; then
        printf 'error: %s must not be set in CI (SEC-01: no overridable deploy inputs)\n' "${var}" >&2
        exit 1
      fi
    done
    if [[ "$(pwd -P)" != "$(cd "${CI_PROJECT_DIR:?CI_PROJECT_DIR not set}" && pwd -P)" ]]; then
      printf 'error: must run from CI_PROJECT_DIR (the pipeline project deploys only its own data)\n' >&2
      exit 1
    fi
  fi
}

# The chart registry is GitLab's (decision D2). In CI the job token reads it (job token allowlist on k8s-platform).
registry_login() {
  if in_ci && [[ -n "${CI_REGISTRY:-}" ]]; then
    printf '%s' "${CI_JOB_TOKEN:?CI_JOB_TOKEN not set}" |
      helm registry login "${CI_REGISTRY}" --username gitlab-ci-token --password-stdin
  fi
}

# Consumer repos rely on CRDs from k8s-cluster-infra; fail before any write if they are not there.
check_api_versions() { # context
  local ctx="$1" have api missing=()
  have="$(kubectl --context "${ctx}" api-versions)"
  while IFS= read -r api; do
    [[ -z "${api}" ]] && continue
    grep -qx "${api}" <<<"${have}" || missing+=("${api}")
  done < <(yq -r '(.apiVersions // [])[]' "${ENV_FILE}")
  if [[ ${#missing[@]} -gt 0 ]]; then
    printf 'error: cluster %s lacks %s (deploy k8s-cluster-infra first)\n' "${ctx}" "${missing[*]}" >&2
    exit 1
  fi
}

# After apply: every release of this repo's helmfile must be `deployed` with healthy workloads (scoped to this repo's
# releases: the deploy role may not list others). Unhealthy releases are rolled back, and the job fails either way.
verify_releases() { # context
  local ctx="$1" ns name status health bad=()
  while IFS=$'\t' read -r name ns; do
    status="$(helm status "${name}" --kube-context "${ctx}" -n "${ns}" -o json | yq -p json -r '.info.status')"
    health="healthy"
    if [[ "${status}" != "deployed" ]]; then
      health="-"
      bad+=("${name}"$'\t'"${ns}")
    elif ! release_healthy "${ctx}" "${name}" "${ns}"; then
      health="UNHEALTHY"
      bad+=("${name}"$'\t'"${ns}")
    fi
    printf '    %-28s %-18s %-10s %s\n' "${name}" "${ns}" "${status}" "${health}"
  done < <(repo_releases "${ctx}")
  if [[ ${#bad[@]} -eq 0 ]]; then
    printf '==> all releases deployed and healthy on %s\n' "${ctx}"
    return 0
  fi
  for name in "${bad[@]}"; do
    rollback_release "${ctx}" "${name%%$'\t'*}" "${name#*$'\t'}" || true
  done
  printf 'error: %d release(s) not deployed cleanly on %s (rolled back where a previous revision exists)\n' \
    "${#bad[@]}" "${ctx}" >&2
  exit 1
}

# The environment file names its provider; a CI input may only confirm it, never switch it.
resolve_provider() {
  local p
  p="$(env_value provider)"
  if [[ -n "${PROVIDER:-}" && "${PROVIDER}" != "${p}" ]]; then
    printf 'error: PROVIDER=%s but %s says provider: %s\n' "${PROVIDER}" "${ENV_FILE}" "${p}" >&2
    exit 1
  fi
  if [[ ! "${p}" =~ ^[a-z0-9-]+$ || ! -f "${PLATFORM_DIR}/providers/${p}/provider.sh" ]]; then
    printf 'error: provider %s has no adapter (providers/%s/provider.sh)\n' "${p}" "${p}" >&2
    exit 1
  fi
  PROVIDER="${p}"
  export PROVIDER
}

# Releases of THIS repo's helmfile: "<name>\t<namespace>" lines.
repo_releases() { # context
  helmfile --environment "${ENV_NAME}" --kube-context "$1" --allow-no-matching-release --selector "${SCOPE}" list \
    --skip-charts --output json |
    yq -p json -r '.[] | select(.enabled and .installed) | [.name, .namespace] | @tsv'
}

# Diff skips releases whose namespace does not exist yet (first deploy): the plan identity has no rights there, and the
# whole release is new anyway. Prints a helmfile selector (AND of name!=...) or nothing.
existing_namespace_selector() { # context
  local ctx="$1" name ns sel="${SCOPE}"
  while IFS=$'\t' read -r name ns; do
    if ! kubectl --context "${ctx}" get namespace "${ns}" >/dev/null 2>&1; then
      printf '==> diff: release %s is new (namespace %s not created yet): not diffed\n' "${name}" "${ns}" >&2
      sel+=",name!=${name}"
    fi
  done < <(repo_releases "${ctx}")
  printf '%s' "${sel}"
}

# Before diff/apply: a release left in uninstalling / pending-* / uninstalled (kept history) is skipped by helmfile apply
# with exit code 0 (helm-diff reports no change; seen 2026-11-20 on kp-generic-clean). Fail instead of reporting a
# deploy that did not happen. Recovery is manual (docs/MIGRATION.md §9.4): it may need the bootstrap identity.
check_release_states() { # context
  local ctx="$1" name ns st stuck=0
  while IFS=$'\t' read -r name ns; do
    st="$(helm status "${name}" --kube-context "${ctx}" -n "${ns}" -o json 2>/dev/null | yq -p json -r '.info.status')" || st=""
    case "${st}" in
      "" | deployed | failed) ;;
      *)
        printf 'error: release %s/%s is "%s"; helmfile would skip it silently. Recover it first (docs/MIGRATION.md §9.4)\n' \
          "${ns}" "${name}" "${st}" >&2
        stuck=1
        ;;
    esac
  done < <(repo_releases "${ctx}")
  [[ "${stuck}" -eq 0 ]] || exit 1
}

# Helm status `deployed` is not enough: every workload of the release must complete its rollout.
release_healthy() { # context name namespace
  local ctx="$1" name="$2" ns="$3" w ok=0
  while IFS= read -r w; do
    [[ -z "${w}" ]] && continue
    if ! kubectl --context "${ctx}" -n "${ns}" rollout status "${w}" --timeout "${HEALTH_TIMEOUT:-300s}" >/dev/null 2>&1; then
      printf '    unhealthy: %s/%s (release %s)\n' "${ns}" "${w}" "${name}" >&2
      ok=1
    fi
  done < <(kubectl --context "${ctx}" -n "${ns}" get deployment,statefulset,daemonset \
    -l "app.kubernetes.io/instance=${name}" -o name 2>/dev/null)
  return "${ok}"
}

# Roll back to the previous revision. A first install (revision 1) is left for a human: uninstall is destructive.
rollback_release() { # context name namespace
  local ctx="$1" name="$2" ns="$3" rev
  rev="$(helm status "${name}" --kube-context "${ctx}" -n "${ns}" -o json | yq -p json -r '.version')"
  if [[ "${rev}" -le 1 ]]; then
    printf '    %s: revision %s has no previous revision; NOT uninstalled (decide manually)\n' "${name}" "${rev}" >&2
    return 1
  fi
  printf '==> rollback %s/%s: revision %s -> previous\n' "${ns}" "${name}" "${rev}" >&2
  helm rollback "${name}" 0 --kube-context "${ctx}" -n "${ns}" --wait --timeout "${HEALTH_TIMEOUT:-300s}"
}

main() {
  require_tools helmfile helm yq kubectl
  require_helm3
  guard_inputs
  resolve_provider
  local ctx cluster extra=()
  ctx="$(env_value kubeContext)"
  cluster="$(yq -r '.clusterName // ""' "${ENV_FILE}")"
  if [[ -n "${KUBE_CONTEXT:-}" ]]; then
    printf '==> local override: KUBE_CONTEXT=%s (environments/%s.yaml says %s)\n' "${KUBE_CONTEXT}" "${ENV_NAME}" "${ctx}"
    ctx="${KUBE_CONTEXT}"
  elif [[ "${ctx}" == CHANGEME-* || "${cluster}" == CHANGEME-* ]]; then
    printf 'error: placeholder target (kubeContext=%s clusterName=%s); replace CHANGEME- values first\n' "${ctx}" "${cluster}" >&2
    exit 1
  fi
  if [[ -n "${HELMFILE_EXTRA_ARGS:-}" ]]; then
    read -r -a extra <<<"${HELMFILE_EXTRA_ARGS}"
  fi
  if [[ -z "${KUBE_CONTEXT:-}" ]]; then
    # shellcheck source-path=SCRIPTDIR/.. source=providers/generic/provider.sh
    source "${PLATFORM_DIR}/providers/${PROVIDER}/provider.sh"
    provider_auth "${MODE}" "${ENV_NAME}"
    provider_kubeconfig "${ctx}" "${cluster}"
  elif ! kubectl config get-contexts "${ctx}" >/dev/null 2>&1; then
    printf 'error: kube context %s not found in your kubeconfig\n' "${ctx}" >&2
    exit 1
  fi
  registry_login
  printf '==> target: repo=%s env=%s provider=%s context=%s server=%s mode=%s\n' "$(basename "$(pwd)")" "${ENV_NAME}" \
    "${PROVIDER}" "${ctx}" "$(kubectl config view --context "${ctx}" --minify -o jsonpath='{.clusters[0].cluster.server}')" "${MODE}"
  check_release_states "${ctx}"
  case "${MODE}" in
    diff)
      local sel
      sel="$(existing_namespace_selector "${ctx}")"
      helmfile --environment "${ENV_NAME}" --kube-context "${ctx}" --allow-no-matching-release --selector "${sel}" \
        ${extra[@]+"${extra[@]}"} diff --suppress-secrets --context 3
      ;;
    apply)
      check_api_versions "${ctx}"
      # Namespaces (and their RoleBindings) first: a least-privilege deploy identity has no rights in a namespace that
      # does not exist yet, so helm cannot even look up a release there before namespaces-* has run.
      helmfile --environment "${ENV_NAME}" --kube-context "${ctx}" --allow-no-matching-release \
        --selector "group=namespaces,${SCOPE}" ${extra[@]+"${extra[@]}"} apply --suppress-secrets --context 3
      helmfile --environment "${ENV_NAME}" --kube-context "${ctx}" --allow-no-matching-release --selector "${SCOPE}" \
        ${extra[@]+"${extra[@]}"} apply --suppress-secrets --context 3
      verify_releases "${ctx}"
      ;;
    bootstrap)
      helmfile --environment "${ENV_NAME}" --kube-context "${ctx}" --allow-no-matching-release --selector "${SCOPE}" \
        ${extra[@]+"${extra[@]}"} apply --suppress-secrets --context 3
      verify_releases "${ctx}"
      ;;
  esac
}

main
