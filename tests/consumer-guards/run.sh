#!/usr/bin/env bash
# Offline regression for the parse-time guards of the consumer helmfiles (2026-11-30 remediation):
#   F-02  appChart.chart with a CHANGEME placeholder fails with BLOCKED_EXTERNAL_INPUT (when APP_CHART is not set)
#   F-09  a Service other than ClusterIP needs policies/service-exposure.yaml (main service and workers.<key>.service)
#   F-11  environments/<env>.yaml images.requireDigest: image, workload image overrides, init containers, sidecars
#   F-05  k8s-cluster-infra: a component with `providers: [p]` needs provider-<p>.yaml
# Works on throw-away COPIES of the repos (env dev only, never prod); never contacts a cluster.
# Usage: bash tests/consumer-guards/run.sh            (from k8s-platform, siblings k8s-deploy, k8s-platform-service, k8s-cluster-infra)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PLATFORM="$(cd "${HERE}/../.." && pwd)"
ROOT="$(cd "${PLATFORM}/.." && pwd)"
CHART="${PLATFORM}/charts/universal-app"
for t in helmfile helm yq; do command -v "$t" >/dev/null 2>&1 || { echo "BLOCKED: missing tool $t" >&2; exit 2; }; done
W="$(mktemp -d "${TMPDIR:-/tmp}/consumer-guards.XXXXXX")"
trap 'rm -rf "$W"' EXIT
export KUBECONFIG=/dev/null
fails=0
pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

# expect <label> <ok|fail> <grep pattern or ""> -- command...
expect() {
  local label="$1" want="$2" pattern="$3"; shift 4
  local rc=0
  "$@" >"$W/out.log" 2>&1 || rc=$?
  if [[ "$want" == ok && $rc -eq 0 ]]; then pass "$label"
  elif [[ "$want" == fail && $rc -ne 0 ]] && grep -q -- "$pattern" "$W/out.log"; then pass "$label"
  else fail "$label (rc=$rc, want $want${pattern:+ /$pattern/})"; tail -5 "$W/out.log"; fi
}

new_repo() { # <repo> -> fresh copy at $W/<repo>
  rm -rf "${W:?}/$1"
  cp -R "${ROOT}/$1" "$W/$1"
}
app() { # <repo-copy-dir> <deploy-dir> <app> <values yaml>
  mkdir -p "$1/$2/dev/$3"
  printf '%s\n' "$4" >"$1/$2/dev/$3/values.yaml"
}
tmpl() { (cd "$1" && APP_CHART="$CHART" DEPLOY_DIR="${2:-deploy}" SERVICES_DIR="${2:-services}" helmfile -e dev template --skip-deps); }

BASE='image: {repository: example/app, tag: "1.0.0"}'
DIGEST='image: {repository: example/app, tag: "1.0.0", digest: "sha256:0000000000000000000000000000000000000000000000000000000000000000"}'

# ------------------------------------------------------------------ k8s-deploy
R="$W/k8s-deploy"
new_repo k8s-deploy
expect "F-02 registry placeholder without APP_CHART" fail "BLOCKED_EXTERNAL_INPUT" -- bash -c "cd '$R' && helmfile -e dev list --skip-deps"
expect "baseline dev renders" ok "" -- tmpl "$R"

mkdir -p "$R/fx"
app "$R" fx lbapp "$BASE
service: {enabled: true, type: LoadBalancer}"
expect "F-09 LoadBalancer not in allowlist" fail "type LoadBalancer cần ngoại lệ" -- tmpl "$R" fx
yq -i '.dev = ["lbapp/lbapp"]' "$R/policies/service-exposure.yaml"
expect "F-09 LoadBalancer allowlisted" ok "" -- tmpl "$R" fx
yq -i '.dev = []' "$R/policies/service-exposure.yaml"
rm -rf "$R/fx/dev/lbapp"
app "$R" fx lbdisabled "$BASE
service: {enabled: false, type: LoadBalancer}"
expect "F-09 disabled Service ignored" ok "" -- tmpl "$R" fx
rm -rf "$R/fx/dev/lbdisabled"
app "$R" fx wk "$BASE
workers:
  w:
    command: [a]
    service: {enabled: true, type: NodePort, ports: [{name: m, port: 9090}]}"
expect "F-09 worker NodePort not in allowlist" fail "wk/wk-w type NodePort" -- tmpl "$R" fx
rm -rf "$R/fx/dev/wk"
app "$R" fx wkoff "$BASE
workers:
  w:
    enabled: false
    command: [a]
    service: {enabled: true, type: NodePort, ports: [{name: m, port: 9090}]}"
expect "R-09 disabled worker needs no exception" ok "" -- tmpl "$R" fx
rm -rf "$R/fx/dev/wkoff"
app "$R" fx fo "$BASE
fullnameOverride: custom-
service: {enabled: true, type: LoadBalancer}"
yq -i '.dev = ["fo/custom"]' "$R/policies/service-exposure.yaml"
expect "R-09 exception uses the chart name (trimSuffix)" ok "" -- tmpl "$R" fx
yq -i '.dev = []' "$R/policies/service-exposure.yaml"
rm -rf "$R/fx/dev/fo"

# R-05 (round-2 fix): the helmfile grants platform.egressException only to apps in policies/egress-exceptions.yaml; the chart
# refuses the any-destination exception and hand-written NetworkPolicies without it, after tpl and List expansion.
app "$R" fx anyeg "$BASE
networkPolicy: {enabled: true, allowEgressToAnyDestination: true, egress: [{ports: [{port: 443}]}]}"
expect "R-05 allowEgressToAnyDestination without exception" fail "needs platform.egressException" -- tmpl "$R" fx
yq -i '.dev = ["anyeg"]' "$R/policies/egress-exceptions.yaml"
expect "R-05 allowEgressToAnyDestination with exception" ok "" -- tmpl "$R" fx
yq -i '.dev = []' "$R/policies/egress-exceptions.yaml"
rm -rf "$R/fx/dev/anyeg"
app "$R" fx npobj "$BASE
extraObjects:
  - {apiVersion: networking.k8s.io/v1, kind: NetworkPolicy, metadata: {name: open}, spec: {podSelector: {}, policyTypes: [Egress], egress: [{}]}}"
expect "R-05 NetworkPolicy in extraObjects without exception" fail "renders a NetworkPolicy" -- tmpl "$R" fx
rm -rf "$R/fx/dev/npobj"
app "$R" fx nplist "$BASE
extraObjects:
  - {apiVersion: v1, kind: List, items: [{apiVersion: networking.k8s.io/v1, kind: NetworkPolicy, metadata: {name: open}, spec: {podSelector: {}}}]}"
expect "R-05 NetworkPolicy inside a List (round-2 F2)" fail "renders a NetworkPolicy" -- tmpl "$R" fx
rm -rf "$R/fx/dev/nplist"
app "$R" fx nptpl "$BASE
extraObjects:
  - |
    apiVersion: networking.k8s.io/v1
    kind: Network{{ \"\" }}Policy
    metadata: {name: open}
    spec: {podSelector: {}}"
expect "R-05 NetworkPolicy hidden by tpl (round-2 F2)" fail "renders a NetworkPolicy" -- tmpl "$R" fx
rm -rf "$R/fx/dev/nptpl"
app "$R" fx dnswide "$BASE
networkPolicy: {enabled: true, dnsTo: [{ipBlock: {cidr: 0.0.0.0/0}}]}"
expect "R-05 dnsTo 0.0.0.0/0 (round-2 F1)" fail "too wide a destination (ipBlock 0.0.0.0/0)" -- tmpl "$R" fx
rm -rf "$R/fx/dev/dnswide"
# Round-3 F1: a hidden second YAML document in an extraObjects string (allowlist bypass) fails through the helmfile too.
app "$R" fx hidden "$BASE
extraObjects:
  - |
    apiVersion: v1
    kind: ConfigMap
    metadata: {name: a}
    --- {apiVersion: networking.k8s.io/v1, kind: NetworkPolicy, metadata: {name: open}, spec: {podSelector: {}, egress: [{}]}}"
expect "R3-F1 hidden document in extraObjects" fail "contains a document separator" -- tmpl "$R" fx
rm -rf "$R/fx/dev/hidden"

yq -i '.images.requireDigest = true' "$R/environments/dev.yaml"
app "$R" fx nodigest "$BASE"
expect "F-11 image without digest" fail "yêu cầu image.digest" -- tmpl "$R" fx
rm -rf "$R/fx/dev/nodigest"
app "$R" fx digest "$DIGEST"
expect "F-11 image with digest" ok "" -- tmpl "$R" fx
app "$R" fx wimg "$DIGEST
workers:
  w:
    command: [a]
    image: {tag: \"2.0.0\"}"
expect "F-11 worker image override without digest" fail "workers.w.image đổi repository/tag" -- tmpl "$R" fx
rm -rf "$R/fx/dev/wimg"
app "$R" fx side "$DIGEST
extraContainers:
  - {name: proxy, image: \"envoyproxy/envoy:v1.31.0\"}"
expect "F-11 sidecar without digest" fail "container proxy" -- tmpl "$R" fx
rm -rf "$R/fx/dev/side"
app "$R" fx jobinit "$DIGEST
jobs:
  m:
    command: [a]
    initContainers:
      - {name: wait, image: \"busybox:1.36\"}"
expect "F-11 job init container without digest" fail "container wait" -- tmpl "$R" fx

# F-22: environments/secrets/<env>.yaml (checksumSalt) must be SOPS-encrypted and hold only platform.checksumSalt.
R2="$W/k8s-deploy-salt"
rm -rf "$R2"; cp -R "${ROOT}/k8s-deploy" "$R2"
expect "F-22 no salt file: renders" ok "" -- tmpl "$R2"
mkdir -p "$R2/environments/secrets"
printf 'platform:\n  checksumSalt: plaintext-salt-0123456789abcdef\n' >"$R2/environments/secrets/dev.yaml"
expect "F-22 plaintext salt file refused" fail "chưa mã hóa SOPS" -- tmpl "$R2"
printf 'platform:\n  checksumSalt: x\n  extraObjects: {mode: infrastructure}\nsops: {mac: fake}\n' >"$R2/environments/secrets/dev.yaml"
expect "F-22 salt file with another platform key refused" fail "platform.extraObjects' không được phép" -- tmpl "$R2"
# R-06: validate-repo.sh sops step reads the salt file; a plaintext salt with a (fake) sops.mac fails, ciphertext passes.
printf 'platform:\n  checksumSalt: plaintext-salt-0123456789abcdef\nsops: {mac: fake}\n' >"$R2/environments/secrets/dev.yaml"
expect "R-06 plaintext salt fails validate-repo sops" fail "not encrypted: ./environments/secrets/dev.yaml" -- bash -c "cd '$R2' && bash '${PLATFORM}/scripts/validate-repo.sh' --only sops dev"
printf 'platform:\n  checksumSalt: ENC[AES256_GCM,data:abc,iv:def,tag:ghi,type:str]\nsops:\n  mac: "ENC[AES256_GCM,data:x]"\n' >"$R2/environments/secrets/dev.yaml"
expect "R-06 encrypted salt passes validate-repo sops" ok "" -- bash -c "cd '$R2' && bash '${PLATFORM}/scripts/validate-repo.sh' --only sops dev"

# ------------------------------------------------------------------ k8s-platform-service
S="$W/k8s-platform-service"
new_repo k8s-platform-service
yq -i '.owned = ["svcns"]' "$S/policies/namespaces.yaml"
mkdir -p "$S/fx/dev/lb"
printf '%s\nnamespaceOverride: svcns\nservice: {enabled: true, type: LoadBalancer}\n' "$BASE" >"$S/fx/dev/lb/values.yaml"
expect "F-09 platform-service LoadBalancer not in allowlist" fail "svcns/lb type LoadBalancer" -- tmpl "$S" fx
yq -i '.dev = ["svcns/lb"]' "$S/policies/service-exposure.yaml"
expect "F-09 platform-service LoadBalancer allowlisted" ok "" -- tmpl "$S" fx
yq -i '.images.requireDigest = true' "$S/environments/dev.yaml"
expect "F-11 platform-service image without digest" fail "yêu cầu image.digest" -- tmpl "$S" fx

# ------------------------------------------------------------------ k8s-cluster-infra
I="$W/k8s-cluster-infra"
new_repo k8s-cluster-infra
expect "F-05 infra baseline lists" ok "" -- bash -c "cd '$I' && APP_CHART='$CHART' helmfile -e dev list --skip-deps"
# dev is provider generic since 2026-12-03 (on-premise first): external-dns (providers: [aws]) only renders on aws, so the
# copy switches back to aws for this case.
yq -i '.provider = "aws" | .clusterName = "consumer-guards-test" | .awsRegion = "ap-southeast-1"' "$I/environments/dev.yaml"
rm "$I/clusters/dev/infra/external-dns/provider-aws.yaml"
expect "F-05 providers without provider file" fail "thiếu clusters/dev/infra/external-dns/provider-aws.yaml" -- bash -c "cd '$I' && APP_CHART='$CHART' helmfile -e dev list --skip-deps"

# R-10: an exception in rbac/<env>.yaml reaches VAP kp-service-exposure through the real render path (rbac -> gotmpl -> VAP).
new_repo k8s-cluster-infra
yq -i '.consumers["k8s-deploy"].externalServices = ["orders/deny-lb"]' "$I/rbac/dev.yaml"
vap_render() { (cd "$I" && APP_CHART="$CHART" helmfile -e dev --selector tier=bootstrap-policy template --skip-deps) >"$W/vap-render.yaml"; }
expect "R-10 rbac exception renders" ok "" -- vap_render
expect "R-10 rbac exception evaluated (kyverno)" ok "" -- bash "${PLATFORM}/tests/service-exposure/run.sh" "$W/vap-render.yaml" --rbac-exception
yq -i '.consumers["k8s-deploy"].externalServices = ["orders"]' "$I/rbac/dev.yaml"
expect "R-10 malformed exception refused" fail "phải là <namespace>/<service>" -- vap_render

echo
if [[ $fails -ne 0 ]]; then echo "FAILED: $fails check(s)"; exit 1; fi
echo "ALL CHECKS PASSED"
