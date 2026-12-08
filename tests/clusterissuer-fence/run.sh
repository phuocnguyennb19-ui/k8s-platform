#!/usr/bin/env bash
# Automates the procedure in README.md (2026-11-30): render platform-vap of k8s-cluster-infra <env>, build the per-operation
# harness policies, run every line of cases.tsv with the kyverno CLI and compare with the expected result.
# Offline (KUBECONFIG=/dev/null); never renders prod. Usage: bash tests/clusterissuer-fence/run.sh [dev|staging] [results.tsv]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PLATFORM="$(cd "${HERE}/../.." && pwd)"
INFRA="${INFRA_DIR:-$(cd "${PLATFORM}/../k8s-cluster-infra" && pwd)}"
ENV_NAME="${1:-dev}"
[[ "${ENV_NAME}" =~ ^(dev|staging)$ ]] || { echo "env must be dev or staging" >&2; exit 2; }
OUTFILE="${2:-}"
export KUBECONFIG=/dev/null
W="$(mktemp -d "${TMPDIR:-/tmp}/ci-fence.XXXXXX")"; trap 'rm -rf "$W"' EXIT

(cd "${INFRA}" && APP_CHART="${APP_CHART:-${PLATFORM}/charts/universal-app}" \
  helmfile -e "${ENV_NAME}" template --skip-deps --selector tier=bootstrap-policy) >"$W/vap.yaml" 2>"$W/render.log"
# One harness policy per (VAP named in the cases.tsv policy column, operation).
cut -f2 "${HERE}/cases.tsv" | grep -v '^policy$' | sort -u >"$W/policies.txt"
while IFS= read -r pol; do
  yq "select(.kind == \"ValidatingAdmissionPolicy\" and .metadata.name == \"${pol}\")" "$W/vap.yaml" >"$W/${pol}.yaml"
  [[ -s "$W/${pol}.yaml" ]] || { echo "FAIL: ${pol} not rendered"; cat "$W/render.log"; exit 1; }
  for op in CREATE UPDATE DELETE; do
    yq "(.spec.variables[] | select(.name == \"ns\") | .expression) = \"request.kind.kind == 'ClusterIssuer' ? '' : (has(request.namespace) ? request.namespace : '')\" \
      | (.spec.validations[].expression) |= sub(\"request.operation\", \"'${op}'\")" "$W/${pol}.yaml" >"$W/${pol}.${op}.yaml"
  done
done <"$W/policies.txt"

ok=0 bad=0
: >"$W/results.tsv"
while IFS=$'\t' read -r id policy op user expected why; do
  [[ "$id" == id || -z "$id" ]] && continue
  crd="${HERE}/crds/clusterissuers.yaml"
  [[ "$id" == N-NS-03 ]] && crd="${HERE}/crds/issuers.yaml"
  out="$(kyverno apply "$W/${policy}.${op}.yaml" --resource "${HERE}/cases/${id}.json" --userinfo "${HERE}/ctx/user-${user}.yaml" \
    --values-file "${HERE}/ctx/values.yaml" --crd-paths "$crd" 2>&1 | tail -1 || true)"
  p="$(sed -nE 's/.*pass: ([0-9]+).*/\1/p' <<<"$out")"; f="$(sed -nE 's/.*fail: ([0-9]+).*/\1/p' <<<"$out")"
  e="$(sed -nE 's/.*error: ([0-9]+).*/\1/p' <<<"$out")"
  if [[ "${e:-1}" != 0 ]]; then got=error; elif [[ "${f:-0}" != 0 ]]; then got=fail; elif [[ "${p:-0}" != 0 ]]; then got=pass; else got=skip; fi
  if [[ "$got" == "$expected" ]]; then st=OK; ok=$((ok + 1)); else st=MISMATCH; bad=$((bad + 1)); fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$expected" "$got" "$st" "$why" | tee -a "$W/results.tsv"
done <"${HERE}/cases.tsv"
# Round-2 F3: the ClusterIssuer the cluster-issuers release really renders must pass the fence (CREATE and UPDATE, infra
# identity). A drift between clusters/<env>/infra/cluster-issuers/values.yaml and rbac/<env>.yaml clusterIssuers fails here,
# while the static fixture P-CI-01 would still pass.
(cd "${INFRA}" && APP_CHART="${APP_CHART:-${PLATFORM}/charts/universal-app}" \
  helmfile -e "${ENV_NAME}" template --skip-deps --selector app=cluster-issuers) 2>>"$W/render.log" |
  yq -o=json 'select(.kind == "ClusterIssuer")' >"$W/rendered-issuer.json"
if [[ ! -s "$W/rendered-issuer.json" ]]; then
  printf 'P-CI-RENDER\tpass\tmissing\tMISMATCH\tcluster-issuers rendered no ClusterIssuer\n'; bad=$((bad + 1))
else
  for op in CREATE UPDATE; do
    out="$(kyverno apply "$W/kp-boundary-k8s-cluster-infra.${op}.yaml" --resource "$W/rendered-issuer.json" \
      --userinfo "${HERE}/ctx/user-infra.yaml" --values-file "${HERE}/ctx/values.yaml" --crd-paths "${HERE}/crds/clusterissuers.yaml" 2>&1 | tail -1 || true)"
    if [[ "$out" == *"pass: 1"*"fail: 0"*"error: 0"* ]]; then st=OK; ok=$((ok + 1)); else st=MISMATCH; bad=$((bad + 1)); fi
    printf 'P-CI-RENDER-%s\tpass\t%s\t%s\trendered cluster-issuers ClusterIssuer vs approved spec\n' "$op" "$out" "$st" | tee -a "$W/results.tsv"
  done
fi
[[ -z "$OUTFILE" ]] || cp "$W/results.tsv" "$OUTFILE"
echo "# ${ok} OK, ${bad} MISMATCH (env ${ENV_NAME})"
[[ $bad -eq 0 ]]
