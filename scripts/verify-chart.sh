#!/usr/bin/env bash
# Chart checks that need more than the offline suite charts/universal-app/tests/validate.sh
# (lint, render on several Kubernetes versions, failure paths; run by verify.sh step `chart` and CI lint:helm3/helm4).
# Shellcheck of scripts/ is verify.sh step `shellcheck`.
#
# Usage: scripts/verify-chart.sh [--strict] [--only step[,step...]] [--list]
#   steps: kubeconform version-bump
#   kubeconform    strict schema validation of the renders kept by validate.sh (RENDER_OUT), CRDs from the catalog
#   version-bump   chart files changed vs the base ref -> Chart.yaml version must go up
#   --strict   SKIP counts as FAIL (CI uses this)
#
# Exit: 0 = no FAIL (SKIP allowed unless --strict) · 1 = at least one FAIL · 2 = usage error
#
# Environment:
#   CHART_DIR             chart path (default charts/universal-app)
#   KUBERNETES_VERSION    default 1.30.0
#   VERIFY_NETWORK=1      allow network (kubeconform schema download, git fetch of base ref).
#                         Default: offline — HTTP(S)_PROXY points to a closed local port so any
#                         accidental download fails instead of reaching the internet.
#   VERIFY_BASE_REF       ref to compare for version-bump (CI: origin/<MR target branch>)
#   CRDS_CATALOG_REF      datreeio/CRDs-catalog commit for CRD schemas
#
# Caches and renders live in <repo>/.verify/chart/ (gitignored).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

ALL_STEPS=(kubeconform version-bump)
CHART_DIR="${CHART_DIR:-charts/universal-app}"
KUBERNETES_VERSION="${KUBERNETES_VERSION:-1.30.0}"
CRDS_CATALOG_REF="${CRDS_CATALOG_REF:-49729e49e8f062933e3716a26540d41b0cd0856c}"
VERIFY_NETWORK="${VERIFY_NETWORK:-0}"
VERIFY_DIR="${REPO_ROOT}/.verify/chart"
RENDER_DIR="${VERIFY_DIR}/rendered"
BUMP_IGNORE_REGEX="^${CHART_DIR}/(tests/|examples/)"
STRICT=0

# ---------------------------------------------------------------- reporting
declare -a ROWS=()
FAILS=0
SKIPS=0
record() { # status step detail
  ROWS+=("$(printf '| %-13s | %-5s | %s |' "$2" "$1" "$3")")
  case "$1" in
    FAIL) FAILS=$((FAILS + 1)) ;;
    SKIP) SKIPS=$((SKIPS + 1)) ;;
  esac
}
log() { printf '==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
skip_missing() { # step tool install-hint
  record SKIP "$1" "missing tool: $2 — install: $3, then: scripts/verify-chart.sh --only $1"
}

isolate_env() {
  mkdir -p "${VERIFY_DIR}/helm/cache" "${VERIFY_DIR}/helm/config"
  export HELM_CACHE_HOME="${VERIFY_DIR}/helm/cache"
  export HELM_CONFIG_HOME="${VERIFY_DIR}/helm/config"
  export HELM_REPOSITORY_CONFIG="${VERIFY_DIR}/helm/config/repositories.yaml"
  export HELM_REPOSITORY_CACHE="${VERIFY_DIR}/helm/cache/repository"
  export HELM_REGISTRY_CONFIG="${VERIFY_DIR}/helm/config/registry/config.json"
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then
    local blackhole="http://127.0.0.1:9"
    export HTTP_PROXY="${blackhole}" HTTPS_PROXY="${blackhole}" ALL_PROXY="${blackhole}"
    export http_proxy="${blackhole}" https_proxy="${blackhole}" all_proxy="${blackhole}"
    export NO_PROXY="" no_proxy=""
  fi
}

# ---------------------------------------------------------------- steps
step_kubeconform() {
  have kubeconform || { skip_missing kubeconform kubeconform "https://github.com/yannh/kubeconform#installation"; return 0; }
  if [[ "${VERIFY_NETWORK}" != "1" ]]; then
    record SKIP kubeconform "needs network for JSON schemas — run: VERIFY_NETWORK=1 scripts/verify-chart.sh --only kubeconform"
    return 0
  fi
  # CI passes the renders of job lint:helm3 as an artifact; locally, produce them with validate.sh.
  if ! compgen -G "${RENDER_DIR}/*.yaml" >/dev/null; then
    have helm || { skip_missing kubeconform helm "https://helm.sh/docs/intro/install/"; return 0; }
    log "kubeconform: no renders in ${RENDER_DIR#"${REPO_ROOT}"/} -> RENDER_OUT=... bash ${CHART_DIR}/tests/validate.sh ${KUBERNETES_VERSION}"
    local kube_version="${KUBERNETES_VERSION}"
    RENDER_OUT="${RENDER_DIR}" KUBERNETES_VERSION="${kube_version}" bash "${CHART_DIR}/tests/validate.sh" "${kube_version}" >/dev/null ||
      { record FAIL kubeconform "validate.sh failed while producing renders"; return 0; }
  fi
  local crds="https://raw.githubusercontent.com/datreeio/CRDs-catalog/${CRDS_CATALOG_REF}/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"
  mkdir -p "${VERIFY_DIR}/kubeconform-cache"
  log "kubeconform -strict (Kubernetes ${KUBERNETES_VERSION})"
  if kubeconform -strict -summary -kubernetes-version "${KUBERNETES_VERSION}" \
    -cache "${VERIFY_DIR}/kubeconform-cache" \
    -schema-location default -schema-location "${crds}" "${RENDER_DIR}"/*.yaml; then
    record PASS kubeconform "Kubernetes ${KUBERNETES_VERSION}, strict"
  else
    record FAIL kubeconform "see log above"
  fi
}

step_version_bump() {
  local base_ref="${VERIFY_BASE_REF:-}"
  if [[ -z "${base_ref}" && -n "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}" ]]; then
    base_ref="origin/${CI_MERGE_REQUEST_TARGET_BRANCH_NAME}"
  fi
  if [[ -z "${base_ref}" ]]; then
    record SKIP version-bump "no base ref — run: VERIFY_BASE_REF=origin/main scripts/verify-chart.sh --only version-bump"
    return 0
  fi
  have git || { skip_missing version-bump git "https://git-scm.com/downloads"; return 0; }
  if ! git rev-parse --verify --quiet "${base_ref}^{commit}" >/dev/null; then
    if [[ "${VERIFY_NETWORK}" != "1" ]]; then
      record SKIP version-bump "${base_ref} not available locally — run: VERIFY_NETWORK=1 scripts/verify-chart.sh --only version-bump"
      return 0
    fi
    local branch="${base_ref#origin/}"
    git fetch --no-tags origin "+refs/heads/${branch}:refs/remotes/origin/${branch}"
  fi
  local base changed old new highest
  base="$(git merge-base "${base_ref}" HEAD)"
  changed="$(git diff --name-only "${base}" HEAD -- "${CHART_DIR}" | grep -Ev "${BUMP_IGNORE_REGEX}" || true)"
  if [[ -z "${changed}" ]]; then
    record PASS version-bump "no packaged chart files changed vs ${base_ref}"
    return 0
  fi
  if ! git cat-file -e "${base}:${CHART_DIR}/Chart.yaml" 2>/dev/null; then
    record PASS version-bump "Chart.yaml is new on this branch"
    return 0
  fi
  old="$(git show "${base}:${CHART_DIR}/Chart.yaml" | chart_version)"
  new="$(chart_version <"${CHART_DIR}/Chart.yaml")"
  if [[ "${old}" == "${new}" ]]; then
    record FAIL version-bump "chart files changed but version is still ${new} — bump Chart.yaml (docs/CHART.md SemVer rules)"
    return 0
  fi
  # sort -V orders the SemVer core; pre-release ordering is not SemVer-exact.
  highest="$(printf '%s\n%s\n' "${old}" "${new}" | sort -V | tail -n1)"
  if [[ "${highest}" != "${new}" ]]; then
    record FAIL version-bump "version went backwards: ${old} -> ${new}"
  else
    record PASS version-bump "${old} -> ${new}"
  fi
}

chart_version() {
  awk '/^version:/ { v = $2; gsub(/["\047]/, "", v); print v; exit }'
}

run_step() {
  case "$1" in
    kubeconform) step_kubeconform ;;
    version-bump) step_version_bump ;;
    *)
      printf 'error: unknown step %s (valid: %s)\n' "$1" "${ALL_STEPS[*]}" >&2
      exit 2
      ;;
  esac
}

usage() {
  sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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
      --list) printf '%s\n' "${ALL_STEPS[@]}"; exit 0 ;;
      -h | --help) usage 0 ;;
      *) printf 'error: unknown argument %s\n' "$1" >&2; usage 2 ;;
    esac
    shift
  done
  if [[ ! -f "${CHART_DIR}/Chart.yaml" ]]; then
    printf 'error: %s/Chart.yaml not found\n' "${CHART_DIR}" >&2
    exit 2
  fi
  isolate_env
  local steps=()
  if [[ -n "${only}" ]]; then IFS=',' read -r -a steps <<<"${only}"; else steps=("${ALL_STEPS[@]}"); fi
  for s in "${steps[@]}"; do run_step "${s}"; done

  printf '\n| %-13s | %-5s | %s |\n|---|---|---|\n' "step" "result" "detail"
  printf '%s\n' "${ROWS[@]}"
  printf '\nFAIL=%d SKIP=%d strict=%d network=%s\n' "${FAILS}" "${SKIPS}" "${STRICT}" "${VERIFY_NETWORK}"
  if [[ "${FAILS}" -gt 0 ]]; then exit 1; fi
  if [[ "${STRICT}" -eq 1 && "${SKIPS}" -gt 0 ]]; then
    printf 'strict: %d skipped step(s) count as failure\n' "${SKIPS}"
    exit 1
  fi
  exit 0
}

main "$@"
