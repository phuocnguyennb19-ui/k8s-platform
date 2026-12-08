#!/usr/bin/env bash
# Offline regression for VAP kp-service-exposure (F-09, 2026-11-30): kyverno CLI evaluates the policy rendered from
# k8s-cluster-infra (no cluster). Usage: bash tests/service-exposure/run.sh <rendered infra manifest>
#   e.g. cd k8s-cluster-infra && APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev template --skip-deps > /tmp/infra.yaml
# Checks: (1) without exceptions: ok-* pass, deny-* fail, the infra namespace is out of scope;
#         (2) allow list k8s-deploy:orders/deny-lb (namespace orders belongs to k8s-deploy): deny-lb passes, the others fail;
#         (3) allow list k8s-platform-service:orders/deny-lb (other repo, R-11): deny-lb still fails;
#         externalIPs fail in every case (R-04).
# --rbac-exception: the render already carries consumers.k8s-deploy.externalServices [orders/deny-lb] from rbac/<env>.yaml
#   (path rbac -> platform-vap.yaml.gotmpl -> VAP, R-10); only check (2) runs, on the VAP as rendered.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RENDER="${1:?usage: run.sh <rendered k8s-cluster-infra manifest> [--rbac-exception]}"
MODE="${2:-}"
W="$(mktemp -d "${TMPDIR:-/tmp}/svc-exposure.XXXXXX")"; trap 'rm -rf "$W"' EXIT
yq 'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == "kp-service-exposure")' "$RENDER" >"$W/vap.yaml"
yq 'select(.kind == "ValidatingAdmissionPolicyBinding" and .metadata.name == "kp-service-exposure")' "$RENDER" >"$W/binding.yaml"
[[ -s "$W/vap.yaml" && -s "$W/binding.yaml" ]] || { echo "FAIL: kp-service-exposure not found in $RENDER"; exit 1; }
fails=0
check() { # label vap-file expected-failing-names...
  local label="$1" vap="$2"; shift 2
  local out got want
  out="$(kyverno apply "$vap" "$W/binding.yaml" --resource "$HERE/services.yaml" --values-file "$HERE/values.yaml" 2>&1 || true)"
  got="$({ grep -oE 'resource [a-z-]+/Service/[a-z-]+ failed' <<<"$out" || true; } | sed -E 's#.*/([a-z-]+) failed#\1#' | sort | tr '\n' ' ')"
  want="$(printf '%s\n' "$@" | sort | tr '\n' ' ')"
  if [[ "$got" == "$want" ]]; then echo "PASS $label (denied: ${got:-none})"; else echo "FAIL $label (denied: '$got', want '$want')"; echo "$out"; fails=$((fails + 1)); fi
}
if [[ "$MODE" == --rbac-exception ]]; then
  check "rbac exception k8s-deploy orders/deny-lb (rendered)" "$W/vap.yaml" deny-externalips deny-externalname deny-lb-extip deny-nodeport
else
  check "no exceptions" "$W/vap.yaml" deny-externalips deny-externalname deny-lb deny-lb-extip deny-nodeport
  yq '(.spec.variables[] | select(.name == "allowed")).expression = "[\"k8s-deploy:orders/deny-lb\", \"k8s-deploy:orders/deny-lb-extip\"]"' "$W/vap.yaml" >"$W/vap-exc.yaml"
  check "exception k8s-deploy:orders/deny-lb (+ deny-lb-extip: externalIPs still refused)" "$W/vap-exc.yaml" deny-externalips deny-externalname deny-lb-extip deny-nodeport
  yq '(.spec.variables[] | select(.name == "allowed")).expression = "[\"k8s-platform-service:orders/deny-lb\"]"' "$W/vap.yaml" >"$W/vap-other.yaml"
  check "exception of another repo does not apply" "$W/vap-other.yaml" deny-externalips deny-externalname deny-lb deny-lb-extip deny-nodeport
fi
if [[ $fails -ne 0 ]]; then echo "FAILED: $fails"; exit 1; fi
echo "ALL CHECKS PASSED"
