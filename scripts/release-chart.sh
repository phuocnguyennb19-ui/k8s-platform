#!/usr/bin/env bash
# Release steps for the universal-app chart, run by the tag pipeline.
#
# Usage: scripts/release-chart.sh verify|package|push
#   verify   tag (CI_COMMIT_TAG: universal-app-v<ver>) must equal Chart.yaml version. Bare v<ver> tags belong to
#            k8s-platform itself (same repo since 2026-11-13) and are refused here.
#   package  helm package -> dist/universal-app-<ver>.tgz (+ .sha256), lint + render of the package itself
#   push     GitLab OCI registry login (job token) -> helm push -> read back -> dist/push.env (CHART_REF, CHART_DIGEST)
#
# Registry: GitLab container registry of THIS project (decision D2, migrate 2026-11-20; ECR removed, audit H5).
# Environment (push): CI_REGISTRY (host), CI_REGISTRY_USER + CI_REGISTRY_PASSWORD or CI_JOB_TOKEN (predefined in
#   GitLab CI), OCI_NAMESPACE (default: $CI_PROJECT_PATH/charts -> oci://<registry>/<group>/k8s-platform/charts/universal-app).
# Immutability: protect the tag pattern universal-app-v* and the container tags of charts/universal-app
#   (protected container tags; immutable tags need GitLab Ultimate). A version is never re-pushed: push refuses an
#   existing version.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}/.."

CHART_DIR="${CHART_DIR:-charts/universal-app}"
DIST_DIR="${DIST_DIR:-dist}"

chart_field() {
  awk -v k="$1:" '$1 == k { v = $2; gsub(/["\047]/, "", v); print v; exit }' "${CHART_DIR}/Chart.yaml"
}

CHART_NAME="$(chart_field name)"
CHART_VERSION="$(chart_field version)"

verify() {
  local tag="${CI_COMMIT_TAG:-${1:-}}" tag_version
  if [[ -z "${tag}" ]]; then
    printf 'error: no tag (CI_COMMIT_TAG empty and no argument)\n' >&2
    return 1
  fi
  case "${tag}" in
    "${CHART_NAME}-v"*) tag_version="${tag#"${CHART_NAME}-v"}" ;;
    *)
      printf 'error: tag %s must be %s-v<version> (v<version> tags release k8s-platform, not the chart)\n' "${tag}" "${CHART_NAME}" >&2
      return 1
      ;;
  esac
  if [[ "${tag_version}" != "${CHART_VERSION}" ]]; then
    printf 'FAIL: tag %s (version %s) != %s/Chart.yaml version %s\n' \
      "${tag}" "${tag_version}" "${CHART_DIR}" "${CHART_VERSION}" >&2
    return 1
  fi
  printf 'OK: tag %s matches %s %s\n' "${tag}" "${CHART_NAME}" "${CHART_VERSION}"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi
}

package() {
  local pkg="${DIST_DIR}/${CHART_NAME}-${CHART_VERSION}.tgz"
  mkdir -p "${DIST_DIR}"
  helm package "${CHART_DIR}" --destination "${DIST_DIR}"
  # The artifact itself must lint and render with its defaults (catches files dropped by .helmignore).
  helm lint "${pkg}" >/dev/null
  KUBECONFIG=/dev/null helm template release-check "${pkg}" >/dev/null
  # Checksum kept next to the package (CI artifact) so a later download can be compared before use (F-02, 2026-11-30).
  (cd "${DIST_DIR}" && sha256_of "$(basename "${pkg}")" >"$(basename "${pkg}").sha256")
  ls -l "${pkg}" "${pkg}.sha256"
  cat "${pkg}.sha256"
}

push() {
  local pkg="${DIST_DIR}/${CHART_NAME}-${CHART_VERSION}.tgz" registry="${CI_REGISTRY:-}" ns user password out digest
  ns="${OCI_NAMESPACE:-${CI_PROJECT_PATH:+${CI_PROJECT_PATH}/charts}}"
  user="${CI_REGISTRY_USER:-gitlab-ci-token}"
  password="${CI_REGISTRY_PASSWORD:-${CI_JOB_TOKEN:-}}"
  if [[ -z "${registry}" || -z "${ns}" || -z "${password}" ]]; then
    printf 'error: CI_REGISTRY, OCI_NAMESPACE/CI_PROJECT_PATH and CI_REGISTRY_PASSWORD/CI_JOB_TOKEN must be set\n' >&2
    return 1
  fi
  if [[ ! -f "${pkg}" ]]; then
    printf 'error: %s not found (run the package step first)\n' "${pkg}" >&2
    return 1
  fi
  printf '%s' "${password}" | helm registry login "${registry}" --username "${user}" --password-stdin
  # Never overwrite a published version (consumers pin it; registry tag protection is the second line).
  if helm show chart "oci://${registry}/${ns}/${CHART_NAME}" --version "${CHART_VERSION}" >/dev/null 2>&1; then
    printf 'error: %s %s already exists in oci://%s/%s; bump Chart.yaml version\n' "${CHART_NAME}" "${CHART_VERSION}" "${registry}" "${ns}" >&2
    return 1
  fi
  out="$(helm push "${pkg}" "oci://${registry}/${ns}" 2>&1)"
  printf '%s\n' "${out}"
  digest="$(awk '/^Digest:/ {print $2}' <<<"${out}")"
  printf '==> read back pushed chart\n'
  helm show chart "oci://${registry}/${ns}/${CHART_NAME}" --version "${CHART_VERSION}"
  printf 'CHART_REF=%s/%s/%s\nCHART_DIGEST=%s\n' "${registry}" "${ns}" "${CHART_NAME}" "${digest}" >"${DIST_DIR}/push.env"
  helm registry logout "${registry}"
}

case "${1:-}" in
  verify) verify "${2:-}" ;;
  package) package ;;
  push) push ;;
  *)
    printf 'usage: %s verify|package|push\n' "$0" >&2
    exit 2
    ;;
esac
