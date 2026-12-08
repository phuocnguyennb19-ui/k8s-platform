#!/usr/bin/env bash
# Offline validation of the repository in the current directory (k8s-cluster-infra, k8s-deploy or k8s-platform-service)
# for the 4-repo layout. Replaces scripts/verify.sh for consumer data; verify.sh stays for the platform 4.x path
# until step 9 (docs/MIGRATION.md). Never touches a cluster.
#
# Usage: cd <repo> && <k8s-platform>/scripts/validate-repo.sh [--strict] [--only step[,step...]] <env> [<env>...]
#   steps (default all, in this order):
#     yamllint      YAML syntax/style of the repo (ci/yamllint.yaml of k8s-platform; *.gotmpl excluded)
#     sops          every secrets file is SOPS-encrypted (sops.mac + ENC[...] under data/stringData)
#     schema:<env>  helmfile parses environments/<env>.yaml (schema, ownership, discovery) -> `helmfile list`
#     placeholders:<env>  CHANGEME left in the files deployed for <env>: environments/<env>.yaml, deploy/<env>/,
#                   services/<env>/, clusters/<env>/, rbac/<env>.yaml (those that exist; SOPS secrets files skipped).
#                   FAIL for prod, WARN otherwise. Reports file:line only, never the line content.
#     template:<env> helmfile template, one directory per release (.validate/rendered/<env>/<release>.yaml)
#     kubeconform:<env> rendered manifests against Kubernetes <kubeVersion> schemas (+ CRDs catalog, network)
#     policy:<env>  Kyverno (policy/kyverno of k8s-platform) on every release except namespaces-*; namespaces-*
#                   may only contain Namespace/NetworkPolicy/RoleBinding to kp-app-{writer,reader}. Repos whose policies/cluster-scoped-allowlist.yaml has
#                   allowAllClusterScoped: true (k8s-cluster-infra) only get require-pinned-images.
#     infra-allowlist:<env> (k8s-cluster-infra, with policy) cluster-scoped/kube-system objects listed in rbac/<env>.yaml; every
#                   rendered ClusterIssuer has exactly the spec of clusterInfra.clusterIssuers and is a content fence required by
#                   environments/<env>.yaml admissionPolicies (SEC-01, wave 2)
#     chart-version  appChart.version of every <env> given; WARN when non-prod envs pin different versions (wave 2)
#   --strict  a missing tool or a skipped step is a FAIL (CI). Without it, SKIP.
#
# Environment: PLATFORM_DIR (default: parent of this script), APP_CHART (local chart, read by helmfile; tests only),
#   VALIDATE_DECRYPT=1 render even when SOPS secrets exist (needs decrypt access; MR jobs never set it, D18),
#   KUBECONFORM_CATALOG_REF datreeio/CRDs-catalog commit (default below).
# Exit: 0 = no FAIL, 1 = at least one FAIL, 2 = usage.
set -euo pipefail

PLATFORM_DIR="${PLATFORM_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CATALOG_REF="${KUBECONFORM_CATALOG_REF:-49729e49e8f062933e3716a26540d41b0cd0856c}"
OUT=".validate"
STRICT=0
ONLY=""
ENVS=()

usage() {
  printf 'usage: %s [--strict] [--only step,...] <env> [<env>...]   (run from the repo root)\n' "$0" >&2
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --strict) STRICT=1 ;;
    --only) ONLY="${2:-}"; shift ;;
    -h | --help) usage ;;
    -*) usage ;;
    *) ENVS+=("$1") ;;
  esac
  shift
done
[[ ${#ENVS[@]} -gt 0 && -f helmfile.yaml.gotmpl ]] || usage
for e in "${ENVS[@]}"; do
  [[ "${e}" =~ ^[a-z0-9-]+$ && -f "environments/${e}.yaml" ]] || { printf 'error: no environments/%s.yaml\n' "${e}" >&2; exit 2; }
done

RESULTS=()
record() { # status step message
  RESULTS+=("$(printf '%-5s %-22s %s' "$1" "$2" "$3")")
  printf '%-5s %-22s %s\n' "$1" "$2" "$3"
}
skip() { # step message
  if [[ "${STRICT}" -eq 1 ]]; then record FAIL "$1" "$2 (--strict)"; else record SKIP "$1" "$2"; fi
}
want() { # step-name (without :env)
  [[ -z "${ONLY}" ]] || [[ ",${ONLY}," == *",$1,"* ]]
}
have() { command -v "$1" >/dev/null 2>&1; }

# R-06 (2026-11-30): environments/secrets/<env>.yaml (platform.checksumSalt, rollout patch 60) is a secrets file too; its
# template (checksum-salt.template.yaml) is not.
secrets_files() { # [env]
  find . -path ./.validate -prune -o -path ./.git -prune -o -type f \( -name secrets.yaml -o -name 'secrets.*.enc.yaml' \
      -o \( -path './environments/secrets/*.yaml' ! -name '*.template.yaml' \) \) -print |
    { if [[ -n "${1:-}" ]]; then grep -E "/(deploy|services|clusters)/$1/|/environments/secrets/$1\.yaml$" || true; else cat; fi; } | sort
}

step_yamllint() {
  have yamllint || { skip yamllint "yamllint not installed"; return; }
  local out
  if out="$(yamllint -c "${PLATFORM_DIR}/ci/yamllint.yaml" . 2>&1)"; then
    record PASS yamllint "no errors"
  else
    printf '%s\n' "${out}" | head -40 >&2
    record FAIL yamllint "$(grep -c ' error ' <<<"${out}" || true) errors"
  fi
}

# Files encrypted with encrypted_regex (k8s-deploy, k8s-cluster-infra): every value under data/stringData is ENC[...].
# Without encrypted_regex (k8s-platform-service): every string value outside the sops block is ENC[...].
step_sops() {
  local f bad=() n=0 plain
  while IFS= read -r f; do
    [[ -z "${f}" ]] && continue
    n=$((n + 1))
    if [[ "${f}" == ./environments/secrets/* ]]; then
      # Salt file: platform.checksumSalt must be SOPS ciphertext (the helmfile only checks that sops.mac exists).
      plain="$(yq -r '.platform.checksumSalt // ""' "${f}" 2>/dev/null | grep -v '^ENC\[AES256_GCM' || true)"
    elif [[ -n "$(yq -r '.sops.encrypted_regex // ""' "${f}")" ]]; then
      plain="$(yq -r '.. | select(tag == "!!map") | select(has("stringData") or has("data")) | ((.stringData // {}) + (.data // {})) | .[]' "${f}" 2>/dev/null | grep -v '^ENC\[' || true)"
    else
      plain="$(yq -r 'del(.sops) | .. | select(tag == "!!str")' "${f}" 2>/dev/null | grep -v '^ENC\[' || true)"
    fi
    if [[ -z "$(yq -r '.sops.mac // ""' "${f}")" || -n "${plain}" ]]; then
      bad+=("${f}")
    fi
  done < <(secrets_files)
  if [[ ${#bad[@]} -gt 0 ]]; then
    record FAIL sops "not encrypted: ${bad[*]}"
  else
    record PASS sops "${n} secrets file(s) encrypted"
  fi
}

step_schema() { # env
  local out
  if out="$(helmfile -e "$1" --allow-no-matching-release list --skip-charts 2>&1)"; then
    record PASS "schema:$1" "$(($(wc -l <<<"${out}") - 1)) release(s)"
  else
    printf '%s\n' "${out}" | tail -5 >&2
    record FAIL "schema:$1" "$(grep -m1 -oE 'fail[^:]*: .*|error.*' <<<"${out}" | head -c 200)"
  fi
}

# Env-scoped paths a repository deploys for <env>, only those present in this repo (audit 2026-11-25, CI-08):
# environments/<env>.yaml (every repo), deploy/<env>/ (k8s-deploy), services/<env>/ (k8s-platform-service),
# clusters/<env>/ and rbac/<env>.yaml (k8s-cluster-infra).
placeholder_paths() { # env
  local p
  for p in "environments/$1.yaml" "deploy/$1" "services/$1" "clusters/$1" "rbac/$1.yaml"; do
    if [[ -e "${p}" ]]; then printf '%s\n' "${p}"; fi
  done
}

# SOPS secrets files are skipped: their values are ciphertext and are not read here. Any line containing CHANGEME
# counts, comments included (fails closed). grep errors fail the step instead of passing it.
step_placeholders() { # env
  local p f provider paths=() files=() hits rc=0 n where
  while IFS= read -r p; do paths+=("${p}"); done < <(placeholder_paths "$1")
  # provider-<p>.yaml of another provider than environments/<env>.yaml `provider` is never loaded (k8s-cluster-infra):
  # its CHANGEME do not deploy for <env> (2026-12-03: on-premise envs keep the dormant provider-aws.yaml).
  provider="$(yq -r '.provider // ""' "environments/$1.yaml" 2>/dev/null)"
  while IFS= read -r f; do
    if [[ "${f##*/}" == provider-*.yaml && "${f##*/}" != "provider-${provider}.yaml" ]]; then continue; fi
    files+=("${f}")
  done < <(find "${paths[@]}" -type f ! -name secrets.yaml ! -name 'secrets.*.enc.yaml' | LC_ALL=C sort)
  if [[ ${#files[@]} -eq 0 ]]; then
    record FAIL "placeholders:$1" "no files found in ${paths[*]}"
    return 0
  fi
  hits="$(grep -nH 'CHANGEME' "${files[@]}")" || rc=$?
  if [[ "${rc}" -gt 1 ]]; then
    record FAIL "placeholders:$1" "grep failed (rc=${rc}) on ${paths[*]}"
    return 0
  fi
  if [[ -z "${hits}" ]]; then
    record PASS "placeholders:$1" "none in ${paths[*]}"
    return 0
  fi
  n="$(grep -c . <<<"${hits}")"
  where="$(cut -d: -f1,2 <<<"${hits}" | awk -F: '{ l[$1] = ($1 in l) ? l[$1] "," $2 : $2 } END { for (f in l) print f ":" l[f] }' | LC_ALL=C sort | paste -s -d' ' -)"
  if [[ "$1" == "prod" ]]; then
    record FAIL "placeholders:$1" "${n} CHANGEME line(s): ${where}"
  else
    record WARN "placeholders:$1" "${n} CHANGEME line(s): ${where} (blocks deploy, not render)"
  fi
}

step_template() { # env -> 0 when rendered
  local env="$1" dir="${OUT}/rendered/$1" raw="${OUT}/raw/$1" r
  if [[ -n "$(secrets_files "${env}")" && "${VALIDATE_DECRYPT:-}" != "1" ]]; then
    record SKIP "template:${env}" "SOPS secrets present; set VALIDATE_DECRYPT=1 where decrypt is allowed (never in MR jobs, D18)"
    return 1
  fi
  rm -rf "${dir}" "${raw}"
  mkdir -p "${dir}" "${raw}"
  if ! helmfile -e "${env}" --allow-no-matching-release template --skip-deps --output-dir "${raw}" \
    --output-dir-template '{{ .OutputDir }}/{{ .Release.Name }}' >"${OUT}/template-${env}.log" 2>&1; then
    tail -5 "${OUT}/template-${env}.log" >&2
    record FAIL "template:${env}" "helmfile template failed (${OUT}/template-${env}.log)"
    return 1
  fi
  for r in "${raw}"/*/; do
    r="${r%/}"
    find "${r}" -type f -name '*.yaml' | sort | while IFS= read -r f; do cat "${f}"; printf '\n---\n'; done >"${dir}/$(basename "${r}").yaml"
  done
  record PASS "template:${env}" "$(find "${dir}" -name '*.yaml' | wc -l | tr -d ' ') release(s), $(cat "${dir}"/*.yaml | grep -c '^kind:') object(s)"
}

step_kubeconform() { # env
  local env="$1" kv out
  have kubeconform || { skip "kubeconform:${env}" "kubeconform not installed"; return; }
  kv="$(yq -r '.kubeVersion' "environments/${env}.yaml")"
  if out="$(cat "${OUT}/rendered/${env}"/*.yaml | kubeconform -strict -summary -kubernetes-version "${kv}" \
    -schema-location default \
    -schema-location "https://raw.githubusercontent.com/datreeio/CRDs-catalog/${CATALOG_REF}/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
    -skip CustomResourceDefinition 2>&1)"; then
    record PASS "kubeconform:${env}" "$(tail -1 <<<"${out}")"
  else
    grep -v '^Summary' <<<"${out}" | head -20 >&2
    record FAIL "kubeconform:${env}" "$(tail -1 <<<"${out}")"
  fi
}

# Allowlist entries {kind, name} -> one policies.kyverno.io PolicyException covering every platform policy.
write_exceptions() { # file -> 0 if written
  local allow="policies/cluster-scoped-allowlist.yaml" cond
  [[ -f "${allow}" ]] || return 1
  cond="$(yq -r '[(.allow // [])[] | select(.kind | test("^[A-Z]")) | "(object.kind == \"" + .kind + "\" && object.metadata.name == \"" + .name + "\")"] | join(" || ")' "${allow}")"
  [[ -n "${cond}" ]] || return 1
  cat >"$1" <<EOF
apiVersion: policies.kyverno.io/v1
kind: PolicyException
metadata:
  name: repo-allowlist
spec:
  policyRefs:
$(for p in "${PLATFORM_DIR}"/policy/kyverno/*.yaml; do printf '    - name: %s\n      kind: ValidatingPolicy\n' "$(yq -r '.metadata.name' "${p}")"; done)
  matchConditions:
    - name: allowlist
      expression: '${cond}'
EOF
}

step_policy() { # env
  local env="$1" dir="${OUT}/rendered/$1" files=() nsbad="" out exc="${OUT}/exceptions.yaml" args=() policies f
  have kyverno || { skip "policy:${env}" "kyverno not installed"; return; }
  for f in "${dir}"/*.yaml; do
    case "$(basename "${f}")" in
      namespaces-*)
        nsbad+="$(yq e -r 'select(.kind != null and .kind != "Namespace" and .kind != "NetworkPolicy" and
          (.kind != "RoleBinding" or .roleRef.kind != "ClusterRole" or
           (.roleRef.name != "kp-app-writer" and .roleRef.name != "kp-app-reader" and .roleRef.name != "kp-infra-writer"))) |
          .kind + "/" + .metadata.name' "${f}" |
          grep -v '^---$' || true)"
        ;;
      *) files+=(--resource "${f}") ;;
    esac
  done
  if [[ -n "${nsbad}" ]]; then
    record FAIL "policy:${env}" "namespaces-* release renders other kinds: ${nsbad//$'\n'/ }"
    return
  fi
  if [[ ${#files[@]} -eq 0 ]]; then
    record PASS "policy:${env}" "no workload releases"
    return
  fi
  if [[ "$(yq -r '.allowAllClusterScoped // false' policies/cluster-scoped-allowlist.yaml 2>/dev/null)" == "true" ]]; then
    policies="${PLATFORM_DIR}/policy/kyverno/require-pinned-images.yaml"
  else
    policies="${PLATFORM_DIR}/policy/kyverno"
  fi
  if write_exceptions "${exc}"; then args=(--exception "${exc}"); fi
  if out="$(kyverno apply "${policies}" "${files[@]}" ${args[@]+"${args[@]}"} 2>&1)"; then
    record PASS "policy:${env}" "$(grep -E '^pass:' <<<"${out}" | tr -s ' ')"
  else
    grep -E 'failed|^ *[0-9]+\. |message|error' <<<"${out}" | head -30 >&2
    record FAIL "policy:${env}" "$(grep -E '^pass:' <<<"${out}" | tr -s ' ')"
  fi
}

# k8s-cluster-infra: every cluster-scoped / kube-system object rendered by the pipeline releases must be listed in
# rbac/<env>.yaml (clusterInfra.clusterObjects / kubeSystemObjects): the infra deploy identity can create nothing else.
step_allowlist() { # env
  local env="$1" rb="rbac/$1.yaml" f rel extra=""
  [[ -f "${rb}" ]] || return 0
  for f in "${OUT}/rendered/${env}"/*.yaml; do
    rel="$(basename "${f}" .yaml)"
    [[ "${rel}" == namespaces-* || "${rel}" == platform-rbac || "${rel}" == platform-vap ]] && continue
    extra+="$(yq e -r 'select(.kind != null and .kind != "Namespace") |
      select(.metadata.namespace == null or .metadata.namespace == "kube-system") |
      (.metadata.namespace // "") + "|" + .kind + "/" + .metadata.name' "${f}" | grep -v '^---$' |
      while IFS='|' read -r ns ref; do
        if [[ -z "${ns}" ]]; then
          yq -e ".clusterInfra.clusterObjects[] | select(. == \"${ref}\")" "${rb}" >/dev/null 2>&1 || printf '%s ' "${ref}"
        else
          yq -e ".clusterInfra.kubeSystemObjects[] | select(. == \"${ref}\")" "${rb}" >/dev/null 2>&1 || printf 'kube-system/%s ' "${ref}"
        fi
      done)"
  done
  # SEC-01 (wave 2): a ClusterIssuer is fenced by content. Its rendered spec must equal the reviewed one (the VAP compares the same
  # two), and the deploy preflight must be told to require that fence on the live VAP.
  local ci name want got fence=""
  ci="$(cat "${OUT}/rendered/${env}"/*.yaml | yq e -r 'select(.kind == "ClusterIssuer") | .metadata.name' - | grep -v '^---$' || true)"
  while IFS= read -r name; do
    [[ -z "${name}" ]] && continue
    want="$(yq -o=json -I0 ".clusterInfra.clusterIssuers[\"${name}\"] // null | sort_keys(..)" "${rb}")"
    got="$(cat "${OUT}/rendered/${env}"/*.yaml | yq e -o=json -I0 "select(.kind == \"ClusterIssuer\" and .metadata.name == \"${name}\") | .spec | sort_keys(..)" -)"
    [[ "${want}" != "null" && "${want}" == "${got}" ]] || fence+="ClusterIssuer/${name}(spec differs from ${rb} clusterInfra.clusterIssuers) "
    yq -e ".admissionPolicies[][] | select(. == \"ClusterIssuer/${name}\")" "environments/${env}.yaml" >/dev/null 2>&1 ||
      fence+="ClusterIssuer/${name}(not in environments/${env}.yaml admissionPolicies) "
  done <<<"${ci}"
  if [[ -n "${extra}" ]]; then
    record FAIL "infra-allowlist:${env}" "not in ${rb} (security review + bootstrap needed): ${extra}"
  elif [[ -n "${fence}" ]]; then
    record FAIL "infra-allowlist:${env}" "content fence: ${fence}"
  else
    record PASS "infra-allowlist:${env}" "every cluster-scoped/kube-system object is reviewed in ${rb}; $(grep -c . <<<"${ci}" || true) ClusterIssuer(s) match the reviewed spec"
  fi
}

# Chart pin per env (wave 2): dev and staging drifting apart is usually an accident (promotion is DEV -> STAGING -> PROD; prod may
# lag on purpose and is reported only). Versions are immutable once published: a fix gets a new version, never the same one.
step_chart_version() {
  local e v line="" nonprod=""
  for e in "${ENVS[@]}"; do
    v="$(yq -r '.appChart.version // "-"' "environments/${e}.yaml")"
    line+="${e}=${v} "
    [[ "${e}" == prod ]] || nonprod+="${v}"$'\n'
  done
  if [[ "$(grep -v '^$' <<<"${nonprod}" | sort -u | grep -c .)" -gt 1 ]]; then
    record WARN chart-version "${line}(non-prod envs pin different universal-app versions)"
  else
    record PASS chart-version "${line% }"
  fi
}

main() {
  local need=(helmfile helm yq) t env
  for t in "${need[@]}"; do have "${t}" || { printf 'error: missing tool %s\n' "${t}" >&2; exit 2; }; done
  mkdir -p "${OUT}"
  printf '==> validate %s (envs: %s)\n' "$(basename "$(pwd)")" "${ENVS[*]}"
  want yamllint && step_yamllint
  want sops && step_sops
  want chart-version && step_chart_version
  for env in "${ENVS[@]}"; do
    want schema && step_schema "${env}"
    want placeholders && step_placeholders "${env}"
    if want template || want kubeconform || want policy; then
      if step_template "${env}"; then
        want kubeconform && step_kubeconform "${env}"
        want policy && step_policy "${env}"
        want policy && step_allowlist "${env}"
      else
        want kubeconform && record SKIP "kubeconform:${env}" "no render"
        want policy && record SKIP "policy:${env}" "no render"
      fi
    fi
  done
  printf '\n==> summary\n'
  printf '%s\n' "${RESULTS[@]}"
  if printf '%s\n' "${RESULTS[@]}" | grep -q '^FAIL'; then exit 1; fi
}

main
