#!/usr/bin/env bash
# Provider adapter: generic Kubernetes (kubeadm, on-prem, bare metal, k3s, RKE2, minikube, kind, and managed clusters
# reached through a plain kubeconfig). Only the Kubernetes API is used: no cloud CLI, no cloud credentials.
# Sourced by scripts/helmfile-deploy.sh when the environment's provider is `generic`. Same contract as every provider:
#   provider_auth <diff|apply> <env>        obtain the deploy identity for env
#   provider_kubeconfig <context> <cluster> make <context> usable and prove who we are on it
#
# Identity sources, in order:
#   1. KUBECONFIG set by the CI job: a GitLab "agent for Kubernetes" context, or an environment-scoped File variable
#      (OIDC exec plugin or a short-lived ServiceAccount token; never a cluster-admin client certificate).
#   2. Outside CI: the operator's own kubeconfig.
# CI asserts the identity the cluster sees (`kubectl auth whoami`, SelfSubjectReview, GA in Kubernetes 1.28):
#   EXPECTED_K8S_USERNAME_PLAN / EXPECTED_K8S_USERNAME_APPLY  exact username for diff / apply jobs.
# The cluster's RBAC for that username (k8s-cluster-infra rbac/<env>.yaml) is the real boundary, not this check.

provider_auth() { # mode env
  local mode="$1" env="$2"
  if [[ "${CI:-}" != "true" ]]; then
    printf '==> provider generic: local run, using your kubeconfig\n'
    return 0
  fi
  if [[ -z "${KUBECONFIG:-}" || ! -s "${KUBECONFIG%%:*}" ]]; then
    printf 'error: provider generic needs KUBECONFIG in CI for %s (%s): GitLab agent or environment-scoped File variable\n' \
      "${env}" "${mode}" >&2
    return 1
  fi
}

provider_kubeconfig() { # context cluster
  local ctx="$1" expected user
  if ! kubectl config get-contexts "${ctx}" >/dev/null 2>&1; then
    printf 'error: kube context %s not found in the kubeconfig\n' "${ctx}" >&2
    return 1
  fi
  [[ "${CI:-}" == "true" ]] || return 0
  case "${MODE:-diff}" in
    apply) expected="${EXPECTED_K8S_USERNAME_APPLY:-}" ;;
    *) expected="${EXPECTED_K8S_USERNAME_PLAN:-}" ;;
  esac
  if [[ -z "${expected}" ]]; then
    printf 'error: expected Kubernetes username for %s is not defined by the job\n' "${MODE:-diff}" >&2
    return 1
  fi
  user="$(kubectl --context "${ctx}" auth whoami -o jsonpath='{.status.userInfo.username}')"
  if [[ "${user}" != "${expected}" ]]; then
    printf 'error: cluster sees identity %s, expected %s\n' "${user:-<none>}" "${expected}" >&2
    return 1
  fi
  printf '==> provider generic: identity %s on %s\n' "${user}" "${ctx}"
}
