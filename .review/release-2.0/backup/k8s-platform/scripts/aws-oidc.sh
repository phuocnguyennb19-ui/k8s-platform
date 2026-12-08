#!/usr/bin/env bash
# Source this file in CI: configures AWS SDK/CLI web-identity credentials from a GitLab ID token.
#
# Requires: AWS_ROLE_ARN (role to assume), AWS_ID_TOKEN (from `id_tokens:` in .gitlab-ci.yml).
# The token is written to a 0600 temp file (removed on exit) and never printed. The AWS CLI,
# SOPS and other AWS SDK clients read AWS_WEB_IDENTITY_TOKEN_FILE + AWS_ROLE_ARN and call
# sts:AssumeRoleWithWebIdentity themselves; no static access keys are involved.

# aws_oidc_setup [expected-role-arn]
#   expected-role-arn: when given, AWS_ROLE_ARN must equal it (no override from outside the job).
aws_oidc_setup() {
  local expected="${1:-}"
  if [[ -z "${AWS_ROLE_ARN:-}" ]]; then
    printf 'error: AWS_ROLE_ARN is not set\n' >&2
    return 1
  fi
  if [[ -n "${expected}" && "${AWS_ROLE_ARN}" != "${expected}" ]]; then
    printf 'error: AWS_ROLE_ARN differs from the role this job defines (%s); refusing\n' "${expected}" >&2
    return 1
  fi
  if [[ -z "${AWS_ID_TOKEN:-}" ]]; then
    printf 'error: AWS_ID_TOKEN is not set (add id_tokens: AWS_ID_TOKEN to the job)\n' >&2
    return 1
  fi
  local token_file
  token_file="$(umask 077 && mktemp)"
  printf '%s' "${AWS_ID_TOKEN}" >"${token_file}"
  # shellcheck disable=SC2064 # expand now: remove this exact file on exit
  trap "rm -f '${token_file}'" EXIT
  export AWS_WEB_IDENTITY_TOKEN_FILE="${token_file}"
  export AWS_ROLE_SESSION_NAME="gitlab-${CI_PROJECT_ID:-local}-${CI_JOB_ID:-0}"
  unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
  printf '==> AWS identity: '
  aws sts get-caller-identity --query Arn --output text
}

# aws_oidc_assert_role <regex>: the ASSUMED role name (arn:...:assumed-role/<name>/<session>)
# must match <regex>, e.g. '-apply-prod$'. Checks the real identity, not a variable.
aws_oidc_assert_role() {
  local pattern="$1" arn role
  arn="$(aws sts get-caller-identity --query Arn --output text)"
  role="$(printf '%s' "${arn}" | awk -F'/' '/:assumed-role\// {print $2}')"
  if [[ -z "${role}" ]] || ! [[ "${role}" =~ ${pattern} ]]; then
    printf 'error: assumed role "%s" does not match required pattern %s\n' "${role:-<none>}" "${pattern}" >&2
    return 1
  fi
}

# helm registry login to ECR with the credentials set up by aws_oidc_setup.
# Usage: ecr_helm_login <registry-host> (AWS_REGION must be set). Password only goes through a pipe.
ecr_helm_login() {
  local registry="$1"
  if [[ -z "${registry}" || -z "${AWS_REGION:-}" ]]; then
    printf 'error: ecr_helm_login needs a registry host and AWS_REGION\n' >&2
    return 1
  fi
  aws ecr get-login-password --region "${AWS_REGION}" |
    helm registry login --username AWS --password-stdin "${registry}"
}
