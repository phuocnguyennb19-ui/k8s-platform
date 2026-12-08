#!/usr/bin/env bash
# Provider adapter: AWS EKS (trạng thái: Designed but not validated — chưa chạy trên GitLab/AWS thật).
# Được scripts/helmfile-deploy.sh `source` khi PROVIDER=aws. Một provider phải cung cấp đúng hai hàm:
#   provider_auth <diff|apply> <env>        lấy danh tính deploy cho env (CI: OIDC; local: credential hiện có)
#   provider_kubeconfig <context> <cluster> tạo kubeconfig tạm cho context (CI) hoặc kiểm tra context có sẵn (local)
# Chart registry (GitLab OCI) không phụ thuộc provider: helmfile-deploy.sh tự login bằng CI_JOB_TOKEN.
#
# CI (biến do .gitlab-ci.yml của repo consumer định nghĩa qua inputs của ci/templates/deploy-helmfile.yml, SEC-01):
#   AWS_REGION, AWS_ID_TOKEN, AWS_ROLE_ARN, PLAN_ROLE_ARN, APPLY_ROLE_ARN, EXPECTED_AWS_ACCOUNT_ID
#   Sau khi assume, TÊN role phải kết thúc bằng -plan-<env> (diff) hoặc -apply-<env> (apply).

# shellcheck source-path=SCRIPTDIR/../../scripts source=aws-oidc.sh
source "${PLATFORM_DIR:?PLATFORM_DIR not set}/scripts/aws-oidc.sh"

provider_auth() { # mode env
  local mode="$1" env="$2" expected_arn account
  if [[ "${CI:-}" != "true" ]]; then
    printf '==> provider aws: local run, using your current AWS credentials (if any)\n'
    return 0
  fi
  case "${mode}" in
    apply) expected_arn="${APPLY_ROLE_ARN:-}" ;;
    *) expected_arn="${PLAN_ROLE_ARN:-}" ;;
  esac
  if [[ -z "${expected_arn}" ]]; then
    printf 'error: %s role ARN for %s is not defined by the job\n' "${mode}" "${env}" >&2
    return 1
  fi
  aws_oidc_setup "${expected_arn}"
  if [[ "${mode}" == "apply" ]]; then
    aws_oidc_assert_role "-apply-${env}$"
  else
    aws_oidc_assert_role "-plan-${env}$"
  fi
  account="$(aws sts get-caller-identity --query Account --output text)"
  if [[ "${account}" != "${EXPECTED_AWS_ACCOUNT_ID:-}" ]]; then
    printf 'error: assumed identity is in account %s, expected %s for %s\n' \
      "${account}" "${EXPECTED_AWS_ACCOUNT_ID:-<unset>}" "${env}" >&2
    return 1
  fi
}

provider_kubeconfig() { # context cluster
  local ctx="$1" cluster="$2"
  if [[ "${CI:-}" == "true" ]]; then
    KUBECONFIG="$(mktemp)"
    export KUBECONFIG
    aws eks update-kubeconfig --region "${AWS_REGION:?AWS_REGION not set}" --name "${cluster:?clusterName is required in environments/<env>.yaml for provider aws}" \
      --alias "${ctx}" --kubeconfig "${KUBECONFIG}"
  elif ! kubectl config get-contexts "${ctx}" >/dev/null 2>&1; then
    printf 'error: kube context %s not found in your kubeconfig\n' "${ctx}" >&2
    return 1
  fi
}
