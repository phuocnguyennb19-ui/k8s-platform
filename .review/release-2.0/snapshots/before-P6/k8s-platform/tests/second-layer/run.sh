#!/usr/bin/env bash
# Second layer behind the extraObjects allowlist of universal-app 2.0.0 (D64, D65): offline proof that the platform
# refuses what an application release could render if it set platform.extraObjects.mode=infrastructure itself.
#   1. CI policy step (scripts/validate-repo.sh policy:<env>): policy/kyverno on static cases, incl. the 2.0.0 rules
#      disallow-node-pinning and disallow-service-externalips, and on a misuse render of the chart.
#   2. RBAC of the app deploy identity (platform-rbac + namespaces-apps renders): static evaluation, rbac_check.py.
#   3. Admission (VAP kp-boundary-k8s-deploy of release platform-vap): kyverno CLI, harness of tests/clusterissuer-fence.
# Usage: bash tests/second-layer/run.sh [env ...]   (env: dev | staging; default both). Never contacts a cluster and never
# renders prod. APP_CHART (default ../../charts/universal-app), INFRA_DIR, DEPLOY_REPO select the trees.
# Exit 0 = every case as expected; 1 = mismatch; 2 = BLOCKED (missing tool or repo).
set -uo pipefail
export KUBECONFIG=/dev/null
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLATFORM="$(cd "${HERE}/../.." && pwd)"
INFRA="${INFRA_DIR:-${PLATFORM}/../k8s-cluster-infra}"
DEPLOY="${DEPLOY_REPO:-${PLATFORM}/../k8s-deploy}"
CHART="$(cd "${APP_CHART:-${PLATFORM}/charts/universal-app}" && pwd)"
FENCE="${PLATFORM}/tests/clusterissuer-fence"
ENVS=("$@"); [[ ${#ENVS[@]} -gt 0 ]] || ENVS=(dev staging)
for t in kyverno helm helmfile yq python3; do command -v "${t}" >/dev/null 2>&1 || { echo "BLOCKED: ${t} missing"; exit 2; }; done
[[ -f "${INFRA}/helmfile.yaml.gotmpl" && -f "${DEPLOY}/helmfile.yaml.gotmpl" ]] || { echo "BLOCKED: k8s-cluster-infra / k8s-deploy not found"; exit 2; }
W="$(mktemp -d "${TMPDIR:-/tmp}/second-layer.XXXXXX")"
trap 'rm -rf "${W}"' EXIT
ok=0; bad=0
row() { # section id expected actual why
  local r=OK; [[ "$3" == "$4" ]] || r=MISMATCH
  [[ "${r}" == OK ]] && ok=$((ok + 1)) || bad=$((bad + 1))
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "${r}" "$5"
}
verdict() { # kyverno apply output -> pass | fail | skip | error
  local l p f e
  l="$(grep -E '^pass: [0-9]+, fail: [0-9]+' <<<"$1" | tail -1)"
  [[ -n "${l}" ]] || { echo error; return; }
  p="$(sed -E 's/^pass: ([0-9]+).*/\1/' <<<"${l}")"; f="$(sed -E 's/.*fail: ([0-9]+).*/\1/' <<<"${l}")"; e="$(sed -E 's/.*error: ([0-9]+).*/\1/' <<<"${l}")"
  if [[ "${e}" != 0 ]]; then echo error; elif [[ "${f}" != 0 ]]; then echo fail; elif [[ "${p}" != 0 ]]; then echo pass; else echo skip; fi
}
printf 'section\tid\texpected\tactual\tresult\twhy\n'

# 1. policy/kyverno (static cases, then a misuse render of the chart split per object)
while IFS=$'\t' read -r id file exp why; do
  [[ "${id}" != id && -n "${id}" ]] || continue
  row kyverno "${id}" "${exp}" "$(verdict "$(kyverno apply "${PLATFORM}/policy/kyverno" --resource "${HERE}/cases/kyverno/${file}" 2>&1)")" "${why}"
done <"${HERE}/cases-kyverno.tsv"
mkdir -p "${W}/misuse"
if helm template misuse "${CHART}" -n orders -f "${HERE}/app-misuse-values.yaml" >"${W}/misuse.yaml" 2>"${W}/misuse.err"; then
  (cd "${W}/misuse" && yq -s '(.kind | downcase) + "-" + .metadata.name' "${W}/misuse.yaml")
  for f in "${W}"/misuse/*.yml; do
    k="$(yq -r '.kind' "${f}")"; n="$(yq -r '.metadata.name' "${f}")"; exp=pass
    case "${k}" in Namespace | ClusterRole | ClusterRoleBinding | ValidatingAdmissionPolicy | ValidatingAdmissionPolicyBinding | ClusterIssuer) exp=fail ;; esac
    [[ "${k}/${n}" != RoleBinding/misuse-rb ]] || exp=fail
    act="$(verdict "$(kyverno apply "${PLATFORM}/policy/kyverno" --resource "${f}" 2>&1)")"
    [[ "${exp}" != pass || "${act}" != skip ]] || act=pass   # an object no policy matches is not refused
    row kyverno-misuse "${k}/${n}" "${exp}" "${act}" "app release with platform.extraObjects.mode=infrastructure"
  done
else
  row kyverno-misuse render ok failed "$(head -c 200 "${W}/misuse.err")"
fi

for env in "${ENVS[@]}"; do
  # 2. RBAC of kp:k8s-deploy:apply
  group="$(yq -r '.consumers["k8s-deploy"].applyGroup' "${INFRA}/rbac/${env}.yaml")"
  if (cd "${INFRA}" && APP_CHART="${CHART}" helmfile -e "${env}" --selector tier=bootstrap template --skip-deps >"${W}/rbac-${env}.yaml" 2>"${W}/rbac-${env}.err") &&
     (cd "${DEPLOY}" && APP_CHART="${CHART}" helmfile -e "${env}" --selector name=namespaces-apps template --skip-deps >"${W}/nsapps-${env}.yaml" 2>"${W}/nsapps-${env}.err"); then
    while IFS=$'\t' read -r id exp act r ev; do
      [[ "${id}" != id && -n "${id}" ]] || continue
      row "rbac:${env}" "${id}" "${exp}" "${act}" "${ev}"
    done < <(python3 -I "${HERE}/rbac_check.py" "${group}" "${HERE}/rbac-expectations.tsv" "${W}/rbac-${env}.yaml" "${W}/nsapps-${env}.yaml" 2>/dev/null)
  else
    row "rbac:${env}" render ok failed "$(grep -o 'universal-app: .\{0,100\}\|err:.\{0,100\}' "${W}"/*-"${env}".err | head -1)"
  fi
  # 3. VAP kp-boundary-k8s-deploy (CEL evaluated by kyverno CLI; shim of tests/clusterissuer-fence for CRD cluster scope)
  if (cd "${INFRA}" && APP_CHART="${CHART}" helmfile -e "${env}" --selector tier=bootstrap-policy template --skip-deps >"${W}/vap-${env}.yaml" 2>"${W}/vap-${env}.err"); then
    yq 'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == "kp-boundary-k8s-deploy")
      | (.spec.variables[] | select(.name == "ns") | .expression) = "request.kind.kind == '"'"'ClusterIssuer'"'"' ? '"'"''"'"' : (has(request.namespace) ? request.namespace : '"'"''"'"')"' \
      "${W}/vap-${env}.yaml" >"${W}/kpd-${env}.yaml"
    while IFS=$'\t' read -r id file exp why; do
      [[ "${id}" != id && -n "${id}" ]] || continue
      crd=(); [[ "${file}" != *clusterissuer* ]] || crd=(--crd-paths "${FENCE}/crds/clusterissuers.yaml")
      out="$(cd "${FENCE}" && kyverno apply "${W}/kpd-${env}.yaml" --resource "${HERE}/cases/vap/${file}" --userinfo ctx/user-deploy.yaml --values-file ctx/values.yaml ${crd[@]+"${crd[@]}"} 2>&1)"
      row "vap:${env}" "${id}" "${exp}" "$(verdict "${out}")" "${why}"
    done <"${HERE}/cases-vap.tsv"
  else
    row "vap:${env}" render ok failed "$(grep -o 'universal-app: .\{0,100\}' "${W}/vap-${env}.err" | head -1)"
  fi
done
printf '# %d OK, %d MISMATCH (chart %s; envs %s)\n' "${ok}" "${bad}" "$(yq -r .version "${CHART}/Chart.yaml")" "${ENVS[*]}"
[[ "${bad}" == 0 ]]
