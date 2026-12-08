#!/usr/bin/env bash
# Offline validation of the universal-app chart: lint, render every example on
# several Kubernetes versions, check failure paths, and (when kubeconform is
# installed) validate rendered manifests against the Kubernetes OpenAPI schemas.
# Usage: tests/validate.sh [kube-version ...]   (default: 1.30.0 1.30.14 1.37.3 = the chart's minimum, the highest
# version of a real platform cluster, the newest version with kubeconform schemas; chart 2.0.0, D64)
# RENDER_OUT=<dir>: also keep the renders made for KUBERNETES_VERSION (default 1.30.0) as <dir>/<name>.yaml
# (CI: input of the kubeconform job, scripts/verify-chart.sh --only kubeconform).
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSIONS=("$@")
[[ ${#VERSIONS[@]} -gt 0 ]] || VERSIONS=(1.30.0 1.30.14 1.37.3)
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
fails=0
[[ -z "${RENDER_OUT:-}" ]] || mkdir -p "$RENDER_OUT"

pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

# datreeio/CRDs-catalog commit for CRD schemas (same default as scripts/validate-repo.sh).
KUBECONFORM_CATALOG_REF="${KUBECONFORM_CATALOG_REF:-49729e49e8f062933e3716a26540d41b0cd0856c}"
# Examples may use CRD-backed objects (HTTPRoute, ServiceMonitor): render them as on a cluster that serves those APIs.
CRD_APIS=(--api-versions gateway.networking.k8s.io/v1 --api-versions monitoring.coreos.com/v1)

# 1. Lint with the defaults and with every example.
if helm lint "$CHART_DIR" >"$OUT/lint.log" 2>&1; then pass "lint defaults"; else fail "lint defaults"; cat "$OUT/lint.log"; fi
for f in "$CHART_DIR"/examples/*.yaml; do
  name="$(basename "$f" .yaml)"
  # helm lint has no --api-versions: an example that needs a CRD API fails here on purpose and is covered by step 2.
  if helm lint "$CHART_DIR" -f "$f" >"$OUT/lint.log" 2>&1; then pass "lint $name"
  elif grep -q 'which the target cluster does not serve' "$OUT/lint.log"; then pass "lint $name (needs a CRD API: checked by template)"
  else fail "lint $name"; cat "$OUT/lint.log"; fi
done

# 2. Render the defaults and every example on each Kubernetes version.
has_kubeconform=false
command -v kubeconform >/dev/null 2>&1 && has_kubeconform=true
for v in "${VERSIONS[@]}"; do
  for f in default "$CHART_DIR"/examples/*.yaml; do
    name="$(basename "$f" .yaml)"
    args=()
    [[ "$f" == default ]] || args=(-f "$f")
    manifest="$OUT/$name-$v.yaml"
    # ${args[@]+...} keeps bash 3.2 (macOS) happy with an empty array under set -u.
    if ! helm template demo "$CHART_DIR" -n demo --kube-version "$v" "${CRD_APIS[@]}" ${args[@]+"${args[@]}"} >"$manifest" 2>"$OUT/err.log"; then
      fail "template $name k8s-$v"; cat "$OUT/err.log"; continue
    fi
    if [[ -n "${RENDER_OUT:-}" && "$v" == "${KUBERNETES_VERSION:-1.30.0}" ]]; then cp "$manifest" "$RENDER_OUT/$name.yaml"; fi
    # Go's printing of a nil value: a null slipped through to the manifest (R-01).
    if grep -q '<nil>' "$manifest"; then fail "no <nil> in $name k8s-$v"; grep -n '<nil>' "$manifest"; fi
    if $has_kubeconform; then
      # CRD-backed objects (ServiceMonitor, HTTPRoute, ExternalSecret...) are validated against the CRDs catalog pinned
      # like scripts/validate-repo.sh (2.1.0, F-30: they used to be skipped with -ignore-missing-schemas). A kind with no
      # schema in either location fails.
      if kubeconform -strict -summary -kubernetes-version "$v" -schema-location default \
           -schema-location "https://raw.githubusercontent.com/datreeio/CRDs-catalog/${KUBECONFORM_CATALOG_REF}/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
           "$manifest" >"$OUT/kc.log" 2>&1; then
        pass "template+kubeconform $name k8s-$v"
      else
        fail "kubeconform $name k8s-$v"; cat "$OUT/kc.log"
      fi
    else
      pass "template $name k8s-$v"
    fi
  done
done
$has_kubeconform || echo "SKIP kubeconform (not installed: brew install kubeconform)"

# 3. Invalid values must fail with a clear message.
expect_fail() {
  local label="$1" pattern="$2"; shift 2
  if helm template demo "$CHART_DIR" "$@" >/dev/null 2>"$OUT/err.log"; then
    fail "$label (rendered, expected an error)"
  elif grep -q -- "$pattern" "$OUT/err.log"; then
    pass "$label"
  else
    fail "$label (wrong error)"; cat "$OUT/err.log"
  fi
}
expect_fail "schema: unknown key"           "additional properties 'replicaz'" --set deployment.replicaz=1
expect_fail "schema: bad service type"      "service/type"                    --set service.type=Foo
expect_fail "cronjob without schedule"      "schedule"                        --set 'cronJobs.x.command={a}'
expect_fail "ingress without service"       "needs service.enabled"           --set ingress.enabled=true --set 'ingress.hosts[0].host=a'
expect_fail "image without tag"             "needs a tag or a digest"         --set image.tag=
expect_fail "cronjob name over 52 chars"    "the limit for this object is 52" --set fullnameOverride=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --set 'cronJobs.backup.schedule=0 1 * * *'
expect_fail "rbac without rules"            "needs rbac.rules"                --set rbac.create=true
expect_fail "kubernetes below 1.30"         "incompatible with Kubernetes"    --kube-version 1.29.15
expect_fail "duplicate container name"      'container name "x" is used twice' --set 'extraInitContainers[0].name=x' --set 'extraInitContainers[0].image=a:1' --set 'deployment.initContainers[0].name=x' --set 'deployment.initContainers[0].image=b:1'
expect_fail "sidecar named app"             'container name "app" is used twice' --set 'extraContainers[0].name=app' --set 'extraContainers[0].image=a:1'
expect_fail "init container without name"   "needs a name"                    --set 'extraInitContainers[0].image=a:1'
expect_fail "schema: inheritExtraContainers" "inheritExtraContainers"         --set deployment.inheritExtraContainers=maybe
# null is a removal, never a value (R-01): the shared env rejects it in the schema, a workload env only for a shared key.
expect_fail "schema: shared env null"       "at '/env/A'"                     --set-json 'env={"A":null}'
expect_fail "shared env null without schema" "env.A is null: set a value"     --skip-schema-validation --set-json 'env={"A":null}'
expect_fail "schema: env {value: null}"     "at '/env/A/value'"               --set-json 'env={"A":{"value":null}}'
expect_fail "schema: env empty object"      "at '/env/A'"                     --set-json 'env={"A":{}}'
expect_fail "schema: env empty valueFrom"   "at '/env/A'"                     --set-json 'env={"A":{"valueFrom":{}}}'
expect_fail "main env null, no shared key"  "env.B is null in main"           --set-json 'deployment.env={"B":null}'
expect_fail "worker env null, no shared key" "env.B is null in worker-w"      --set-json 'workers={"w":{"command":["a"],"env":{"B":null}}}'
expect_fail "job env null, no shared key"   "env.B is null in job-j"          --set-json 'jobs={"j":{"command":["a"],"env":{"B":null}}}'
expect_fail "cronjob env null, no shared key" "env.B is null in cronjob-c"    --set-json 'cronJobs={"c":{"schedule":"0 1 * * *","command":["a"],"env":{"B":null}}}'
expect_fail "servicemonitor without CRD"    "needs API monitoring.coreos.com/v1" --set service.enabled=true --set serviceMonitor.enabled=true
expect_fail "bad anti-affinity preset"      "podAntiAffinityPreset"           --set podAntiAffinityPreset.type=medium
expect_fail "httproute without CRD"         "needs API gateway.networking.k8s.io/v1" --set service.enabled=true --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw'
expect_fail "autoscaling a DaemonSet"       "cannot target a DaemonSet"       --set deployment.kind=DaemonSet --set autoscaling.enabled=true
expect_fail "extraPodSpec on a chart field"  "extraPodSpec.containers is managed by the chart" --set 'extraPodSpec.containers[0].name=x'
expect_fail "statefulset name over 52 chars" "the limit for this object is 52" --set deployment.kind=StatefulSet --set fullnameOverride=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
expect_fail "block persistence with subPath" "subPath cannot be used with persistence.volumeMode: Block" --set persistence.enabled=true --set persistence.volumeMode=Block --set persistence.subPath=x
expect_fail "schema: volumeDevices without devicePath" "devicePath" --set 'deployment.volumeDevices[0].name=x'
# Typos in security, probe and resource fields would otherwise be dropped by the API server with only a warning.
expect_fail "schema: securityContext typo"  "readOnlyRootFileSystem"          --set securityContext.readOnlyRootFileSystem=true
expect_fail "schema: podSecurityContext typo" "runAsNonroot"                  --set podSecurityContext.runAsNonroot=true
# 2.1.0 F1 (fix-deploy-2.1): numbers a values file cannot carry exactly, and plain values in secret.data.
expect_fail "F1 env integer beyond 2^53"    "larger than a values file can carry exactly" --set-json 'env={"A":12345678901234567890}'
expect_fail "F1 configMap tiny number"      "has no plain decimal form"       --set configMap.enabled=true --set-json 'configMap.data={"A":0.0000001}'
expect_fail "F2 shared spread labelSelector" "topologySpreadConstraints\[0\].labelSelector is set in the shared" --set-json 'topologySpreadConstraints=[{"maxSkew":1,"topologyKey":"kubernetes.io/hostname","whenUnsatisfiable":"ScheduleAnyway","labelSelector":{"matchLabels":{"a":"b"}}}]'
expect_fail "F2 shared spread labelSelector, worker" "labelSelector is set in the shared" --set deployment.enabled=false --set-json 'workers={"w":{"command":["a"]}}' --set-json 'topologySpreadConstraints=[{"maxSkew":1,"topologyKey":"k","whenUnsatisfiable":"DoNotSchedule","labelSelector":{"matchExpressions":[]}}]'
# 2.1.0 F3 (fix-deploy-2.1): fields whose feature gate is off by default on 1.30 fail before their GA release.
expect_fail "F3 trafficDistribution on 1.30"  "trafficDistribution: PreferClose needs Kubernetes >= 1.33.0" --kube-version 1.30.0 --set service.enabled=true --set service.trafficDistribution=PreferClose
expect_fail "F3 PreferSameZone on 1.34"       "needs Kubernetes >= 1.35.0"      --kube-version 1.34.0 --set service.enabled=true --set service.trafficDistribution=PreferSameZone
expect_fail "F3 worker trafficDistribution"   "Service demo-w spec.trafficDistribution" --kube-version 1.32.0 --set-json 'workers={"w":{"command":["a"],"service":{"enabled":true,"ports":[{"name":"http","port":80}],"trafficDistribution":"PreferClose"}}}'
expect_fail "F3 resizePolicy on 1.34"         "resizePolicy (main) needs Kubernetes >= 1.35.0" --kube-version 1.34.0 --set 'deployment.resizePolicy[0].resourceName=cpu' --set 'deployment.resizePolicy[0].restartPolicy=NotRequired'
expect_fail "F3 successPolicy on 1.32"        "successPolicy (job-j) needs Kubernetes >= 1.33.0" --kube-version 1.32.0 --set-json 'jobs={"j":{"command":["a"],"completionMode":"Indexed","completions":2,"parallelism":2,"successPolicy":{"rules":[{"succeededCount":1}]}}}'
expect_fail "F3 cronjob successPolicy"        "successPolicy (cronjob-c)"       --kube-version 1.30.0 --set-json 'cronJobs={"c":{"schedule":"0 1 * * *","command":["a"],"successPolicy":{"rules":[{"succeededCount":1}]}}}'
expect_fail "F3 seLinuxChangePolicy on 1.35"  "seLinuxChangePolicy (main) needs Kubernetes >= 1.36.0" --kube-version 1.35.0 --set podSecurityContext.seLinuxChangePolicy=Recursive
expect_fail "F3 supplementalGroupsPolicy"     "no release up to 1.37 has it GA" --kube-version 1.37.3 --set podSecurityContext.supplementalGroupsPolicy=Strict
expect_fail "F3 stopSignal"                   "lifecycle.stopSignal (main)"     --kube-version 1.37.3 --set deployment.lifecycle.stopSignal=SIGUSR1
expect_fail "F3 sleep 0 on 1.33"              "lifecycle.preStop.sleep.seconds: 0 (main) needs Kubernetes >= 1.34.0" --kube-version 1.33.0 --set deployment.lifecycle.preStop.sleep.seconds=0
expect_fail "F3 hpa tolerance on 1.36"        "behavior.scaleDown.tolerance needs Kubernetes >= 1.37.0" --kube-version 1.36.0 --set deployment.resources.requests.cpu=100m --set autoscaling.enabled=true --set autoscaling.maxReplicas=3 --set autoscaling.behavior.scaleDown.tolerance=0.1
expect_fail "F3 schema: unknown allow id"     "allowBeforeGA"                   --set 'compatibility.allowBeforeGA[0]=everything'
expect_fail "F1 secret.data number"         "put the plain value in secret.stringData.X" --skip-schema-validation --set secret.enabled=true --set-json 'secret.data={"X":123}'
expect_fail "schema: probe typo"            "intialDelaySeconds"              --set deployment.livenessProbe.intialDelaySeconds=5
expect_fail "schema: resources typo"        "request"                         --set deployment.resources.request.cpu=1
expect_fail "schema: lifecycle typo"        "preStopp"                        --set 'workers.w.lifecycle.preStopp.sleep.seconds=1'
expect_fail "schema: ingress class not RFC 1123" "className"                   --set ingress.className=My_Class
expect_fail "worker service without ports" "needs at least one port"         --set 'workers.w.command={a}' --set workers.w.service.enabled=true
expect_fail "Recreate on a StatefulSet"     "strategy.type Recreate is not valid for a StatefulSet" --set deployment.kind=StatefulSet --set deployment.strategy.type=Recreate
expect_fail "OnDelete on a Deployment"      "strategy.type OnDelete is not valid for a Deployment"  --set deployment.strategy.type=OnDelete
expect_fail "worker Service named headless" "reuse the name of the StatefulSet headless Service" --set deployment.kind=StatefulSet --set 'workers.headless.command={a}' --set workers.headless.service.enabled=true --set 'workers.headless.service.ports[0].name=m' --set 'workers.headless.service.ports[0].port=9'
expect_fail "clusterRoles same binding name" "already used"                   --set rbac.create=true --set 'rbac.clusterRoles={system:view,system-view}'
expect_fail "StatefulSet field on a Deployment" "deployment.serviceName needs deployment.kind: StatefulSet" --set deployment.serviceName=x
expect_fail "progressDeadline on a StatefulSet" "progressDeadlineSeconds needs deployment.kind: Deployment" --set deployment.kind=StatefulSet --set deployment.progressDeadlineSeconds=60
# 1.5.0 C1: extraPodSpec is an allowlist on every workload path; hostPath and pod-bearing extraObjects fail.
NOT_ALLOWED="is not allowed in"
expect_fail "extraPodSpec nodeName (shared)"          "extraPodSpec.nodeName $NOT_ALLOWED main"          --set-json 'extraPodSpec={"nodeName":"n1"}'
expect_fail "extraPodSpec schedulerName (deployment)" "extraPodSpec.schedulerName $NOT_ALLOWED main"     --set-json 'deployment.extraPodSpec={"schedulerName":"s"}'
expect_fail "extraPodSpec hostNetwork (worker)"       "extraPodSpec.hostNetwork $NOT_ALLOWED worker-w"   --set-json 'workers={"w":{"command":["a"],"extraPodSpec":{"hostNetwork":true}}}'
expect_fail "extraPodSpec hostPID (job)"              "extraPodSpec.hostPID $NOT_ALLOWED job-j"          --set-json 'jobs={"j":{"command":["a"],"extraPodSpec":{"hostPID":true}}}'
expect_fail "extraPodSpec hostIPC (cronjob)"          "extraPodSpec.hostIPC $NOT_ALLOWED cronjob-c"      --set-json 'cronJobs={"c":{"schedule":"0 1 * * *","command":["a"],"extraPodSpec":{"hostIPC":true}}}'
expect_fail "extraPodSpec hostUsers"                  "extraPodSpec.hostUsers $NOT_ALLOWED"              --set-json 'extraPodSpec={"hostUsers":false}'
expect_fail "extraPodSpec serviceAccount alias"       "extraPodSpec.serviceAccount is managed by the chart; set it through its own value instead (serviceAccount.name or <workload>.serviceAccountName)" --set-json 'extraPodSpec={"serviceAccount":"other"}'
expect_fail "extraPodSpec serviceAccountName names its key" "(serviceAccount.name or <workload>.serviceAccountName)" --set-json 'deployment.extraPodSpec={"serviceAccountName":"other"}'
expect_fail "extraPodSpec runtimeClassName"           "extraPodSpec.runtimeClassName $NOT_ALLOWED"       --set-json 'extraPodSpec={"runtimeClassName":"gvisor"}'
expect_fail "extraPodSpec shareProcessNamespace"      "extraPodSpec.shareProcessNamespace $NOT_ALLOWED"  --set-json 'deployment.extraPodSpec={"shareProcessNamespace":true}'
expect_fail "extraPodSpec ephemeralContainers"        "extraPodSpec.ephemeralContainers $NOT_ALLOWED"    --set-json 'extraPodSpec={"ephemeralContainers":[{"name":"x","image":"a:1"}]}'
expect_fail "extraPodSpec preemptionPolicy"           "extraPodSpec.preemptionPolicy $NOT_ALLOWED"       --set-json 'extraPodSpec={"preemptionPolicy":"Never"}'
expect_fail "extraPodSpec schedulingGates"            "extraPodSpec.schedulingGates $NOT_ALLOWED"        --set-json 'extraPodSpec={"schedulingGates":[{"name":"g"}]}'
expect_fail "extraPodSpec resourceClaims"             "extraPodSpec.resourceClaims $NOT_ALLOWED"         --set-json 'extraPodSpec={"resourceClaims":[{"name":"g","resourceClaimName":"g"}]}'
expect_fail "extraPodSpec os/overhead"                "extraPodSpec.os $NOT_ALLOWED"                     --set-json 'extraPodSpec={"os":{"name":"linux"},"overhead":{"cpu":"1"}}'
expect_fail "extraPodSpec volumes names its key"      "(volumes, extraVolumes or <workload>.volumes)"   --set-json 'extraPodSpec={"volumes":[]}'
expect_fail "extraPodSpec on a StatefulSet"           "extraPodSpec.hostNetwork $NOT_ALLOWED main"       --set deployment.kind=StatefulSet --set-json 'deployment.extraPodSpec={"hostNetwork":true}'
expect_fail "extraPodSpec on a DaemonSet"             "extraPodSpec.nodeName $NOT_ALLOWED main"          --set deployment.kind=DaemonSet --set-json 'extraPodSpec={"nodeName":"n1"}'
expect_fail "extraPodSpec guard without schema"       "extraPodSpec.hostNetwork $NOT_ALLOWED"            --skip-schema-validation --set-json 'extraPodSpec={"hostNetwork":true}'
HOSTPATH='[{"name":"h","hostPath":{"path":"/"}}]'
expect_fail "hostPath in volumes"                     'volume "h" of main is a hostPath volume'          --set-json "volumes=$HOSTPATH"
expect_fail "hostPath in extraVolumes"                'volume "h" of main is a hostPath volume'          --set-json "extraVolumes=$HOSTPATH"
expect_fail "hostPath in worker volumes"              'volume "h" of worker-w is a hostPath volume'      --set-json "workers={\"w\":{\"command\":[\"a\"],\"volumes\":$HOSTPATH}}"
expect_fail "hostPath in job volumes"                 'volume "h" of job-j is a hostPath volume'         --set-json "jobs={\"j\":{\"command\":[\"a\"],\"volumes\":$HOSTPATH}}"
expect_fail "hostPath in cronjob volumes"             'volume "h" of cronjob-c is a hostPath volume'     --set-json "cronJobs={\"c\":{\"schedule\":\"0 1 * * *\",\"command\":[\"a\"],\"volumes\":$HOSTPATH}}"
expect_fail "hostPath in a DaemonSet"                 'volume "h" of main is a hostPath volume'          --set deployment.kind=DaemonSet --set-json "deployment.volumes=$HOSTPATH"
expect_fail "extraObjects Pod (map)"                  "extraObjects\[0\] renders a Pod"                  --set-json 'extraObjects=[{"apiVersion":"v1","kind":"Pod","metadata":{"name":"x"}}]'
expect_fail "extraObjects DaemonSet (string, 2nd doc)" "extraObjects\[1\] renders a DaemonSet"           --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"a"}},"apiVersion: v1\nkind: ConfigMap\nmetadata: {name: b}\n---\napiVersion: apps/v1\nkind: DaemonSet\nmetadata: {name: c}"]'
expect_fail "extraObjects Deployment in a List"       "extraObjects\[0\] renders a Deployment"           --set-json 'extraObjects=[{"apiVersion":"v1","kind":"List","items":[{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"x"}}]}]'
expect_fail "extraObjects Job via tpl"                "extraObjects\[0\] renders a Job"                  --set-json 'extraObjects=["apiVersion: batch/v1\nkind: {{ \"Job\" }}\nmetadata: {name: x}"]'
# 2.0.0 C1: extraObjects is an allowlist of kinds. App mode (default): namespaced app kinds in the release namespace only.
eo() { printf 'extraObjects=[{"apiVersion":"%s","kind":"%s","metadata":{"name":"x"%s}%s}]' "$1" "$2" "${3:+,\"namespace\":\"$3\"}" "${4:-}"; }
INFRA=(--set platform.extraObjects.mode=infrastructure)
expect_fail "app mode: Namespace (cluster-scoped)"     "renders a Namespace (v1), a cluster-scoped kind"          --set-json "$(eo v1 Namespace)"
expect_fail "app mode: PriorityClass (cluster-scoped)" "a cluster-scoped kind"                                     --set-json "$(eo scheduling.k8s.io/v1 PriorityClass)"
expect_fail "app mode: ClusterIssuer (cluster-scoped)" "renders a ClusterIssuer (cert-manager.io/v1), a cluster-scoped kind" --set-json "$(eo cert-manager.io/v1 ClusterIssuer)"
expect_fail "app mode: Role"                            "renders a Role (rbac.authorization.k8s.io/v1); an application gets RBAC from rbac.rules" --set-json "$(eo rbac.authorization.k8s.io/v1 Role)"
expect_fail "app mode: RoleBinding"                     "renders a RoleBinding (rbac.authorization.k8s.io/v1); an application gets RBAC" --set-json "$(eo rbac.authorization.k8s.io/v1 RoleBinding)"
expect_fail "app mode: ClusterRole"                     "renders a ClusterRole (rbac.authorization.k8s.io/v1); an application gets RBAC" --set-json "$(eo rbac.authorization.k8s.io/v1 ClusterRole)"
expect_fail "app mode: ClusterRoleBinding"              "renders a ClusterRoleBinding (rbac.authorization.k8s.io/v1); an application gets RBAC" --set-json "$(eo rbac.authorization.k8s.io/v1 ClusterRoleBinding)"
expect_fail "app mode: MutatingWebhookConfiguration"    "webhooks and admission policies are platform objects"     --set-json "$(eo admissionregistration.k8s.io/v1 MutatingWebhookConfiguration)"
expect_fail "app mode: ValidatingWebhookConfiguration"  "webhooks and admission policies are platform objects"     --set-json "$(eo admissionregistration.k8s.io/v1 ValidatingWebhookConfiguration)"
expect_fail "app mode: ValidatingAdmissionPolicy"       "webhooks and admission policies are platform objects"     --set-json "$(eo admissionregistration.k8s.io/v1 ValidatingAdmissionPolicy)"
expect_fail "app mode: ValidatingAdmissionPolicyBinding" "webhooks and admission policies are platform objects"    --set-json "$(eo admissionregistration.k8s.io/v1 ValidatingAdmissionPolicyBinding)"
expect_fail "app mode: CustomResourceDefinition"        "CRDs are installed by the platform"                       --set-json "$(eo apiextensions.k8s.io/v1 CustomResourceDefinition)"
expect_fail "app mode: KEDA ScaledJob (not listed)"     "renders a ScaledJob (keda.sh/v1alpha1), which is not in the extraObjects allowlist" --set-json "$(eo keda.sh/v1alpha1 ScaledJob)"
expect_fail "app mode: Argo Rollout (not listed)"       "renders a Rollout (argoproj.io/v1alpha1), which is not in the extraObjects allowlist" --set-json "$(eo argoproj.io/v1alpha1 Rollout)"
expect_fail "app mode: ConfigMap of another group"      "renders a ConfigMap (evil.example.com/v1), which is not in the extraObjects allowlist" --set-json "$(eo evil.example.com/v1 ConfigMap)"
expect_fail "app mode: object without kind"             "renders a  (v1), which is not in the extraObjects allowlist" --set-json 'extraObjects=[{"apiVersion":"v1","metadata":{"name":"x"}}]'
expect_fail "app mode: namespace of another release"    'renders a ConfigMap (v1) with metadata.namespace "other", but this release deploys to "default"' --set-json "$(eo v1 ConfigMap other)"
expect_fail "app mode: other namespace via namespaceOverride" 'with metadata.namespace "demo", but this release deploys to "shop"' --set namespaceOverride=shop --set-json "$(eo v1 ConfigMap demo)"
expect_fail "app mode: other namespace inside a List"   'renders a Secret (v1) with metadata.namespace "kube-system"' --set-json 'extraObjects=[{"apiVersion":"v1","kind":"List","items":[{"apiVersion":"v1","kind":"Secret","metadata":{"name":"s","namespace":"kube-system"}}]}]'
expect_fail "app mode: RBAC in a tpl string"            "renders a ClusterRoleBinding"                             --set-json 'extraObjects=["apiVersion: rbac.authorization.k8s.io/v1\nkind: {{ \"ClusterRoleBinding\" }}\nmetadata: {name: x}"]'
expect_fail "service-account-token Secret (app)"        "kubernetes.io/service-account-token, which mints a long-lived" --set-json "$(eo v1 Secret '' ',"type":"kubernetes.io/service-account-token"')"
expect_fail "service-account-token Secret (infra)"      "kubernetes.io/service-account-token, which mints a long-lived" "${INFRA[@]}" --set-json "$(eo v1 Secret '' ',"type":"kubernetes.io/service-account-token"')"
expect_fail "infra mode: Pod still refused"             "renders a Pod (v1); workloads come from"                  "${INFRA[@]}" --set-json "$(eo v1 Pod)"
expect_fail "infra mode: DaemonSet still refused"       "renders a DaemonSet (apps/v1); workloads come from"       "${INFRA[@]}" --set-json "$(eo apps/v1 DaemonSet)"
expect_fail "infra mode: webhook not in allowlist"      "renders a MutatingWebhookConfiguration (admissionregistration.k8s.io/v1), which is not in the infrastructure-mode allowlist" "${INFRA[@]}" --set-json "$(eo admissionregistration.k8s.io/v1 MutatingWebhookConfiguration)"
expect_fail "infra mode: CRD not in allowlist"          "which is not in the infrastructure-mode allowlist"        "${INFRA[@]}" --set-json "$(eo apiextensions.k8s.io/v1 CustomResourceDefinition)"
expect_fail "infra mode: ClusterSecretStore not listed" "which is not in the infrastructure-mode allowlist"        "${INFRA[@]}" --set-json "$(eo external-secrets.io/v1 ClusterSecretStore)"
expect_fail "schema: unknown extraObjects mode"         "/platform/extraObjects/mode"                              --set platform.extraObjects.mode=all
expect_fail "unknown mode without schema"               "platform.extraObjects.mode must be app or infrastructure" --skip-schema-validation --set platform.extraObjects.mode=all --set-json "$(eo v1 ConfigMap)"
# 2.0.0 P1: externalIPs never (chart Services and extraObjects, both modes); app-mode extraObjects Services are ClusterIP only.
svc_eo() { printf 'extraObjects=[{"apiVersion":"v1","kind":"Service","metadata":{"name":"s"},"spec":{%s"ports":[{"port":80}]}}]' "$1"; }
expect_fail "service externalIPs"                      "Service demo sets externalIPs, which the chart refuses"   --set service.enabled=true --set 'service.externalIPs={203.0.113.10}'
expect_fail "worker service externalIPs"               "Service demo-w sets externalIPs"                           --set 'workers.w.command={a}' --set workers.w.service.enabled=true --set 'workers.w.service.ports[0].name=m' --set 'workers.w.service.ports[0].port=9' --set 'workers.w.service.externalIPs={203.0.113.10}'
expect_fail "extraObjects Service externalIPs (app)"   "is a Service with spec.externalIPs"                        --set-json "$(svc_eo '"externalIPs":["203.0.113.10"],')"
expect_fail "extraObjects Service externalIPs (infra)" "is a Service with spec.externalIPs"                        --set platform.extraObjects.mode=infrastructure --set-json "$(svc_eo '"externalIPs":["203.0.113.10"],')"
expect_fail "extraObjects Service NodePort (app)"      "is a Service of type NodePort; an application release adds only ClusterIP" --set-json "$(svc_eo '"type":"NodePort",')"
expect_fail "extraObjects Service LoadBalancer (app)"  "is a Service of type LoadBalancer"                         --set-json "$(svc_eo '"type":"LoadBalancer",')"
expect_fail "extraObjects Service ExternalName (app)"  "is a Service of type ExternalName"                         --set-json "$(svc_eo '"type":"ExternalName","externalName":"db.example.com",')"
# 1.5.0 C2: a Utilization target needs the request on container app (main and workers), unless allowMissingRequests.
expect_fail "HPA cpu target without cpu request"      "autoscaling scales on cpu utilization but container app has no deployment.resources.requests.cpu" --set autoscaling.enabled=true
expect_fail "HPA without metrics (K8s default cpu)"   "autoscaling scales on cpu utilization"            --set autoscaling.enabled=true --set autoscaling.targetCPUUtilizationPercentage=null
expect_fail "HPA memory target, only cpu request"     "no deployment.resources.requests.memory"          --set autoscaling.enabled=true --set autoscaling.targetMemoryUtilizationPercentage=70 --set deployment.resources.requests.cpu=1
expect_fail "HPA on a StatefulSet without request"    "no deployment.resources.requests.cpu"             --set deployment.kind=StatefulSet --set autoscaling.enabled=true
expect_fail "worker HPA without request"              "workers.w.autoscaling scales on cpu utilization but container app has no workers.w.resources.requests.cpu" --set 'workers.w.command={a}' --set workers.w.autoscaling.enabled=true
expect_fail "HPA raw Resource Utilization metric"     "scales on memory utilization"                     --set autoscaling.enabled=true --set deployment.resources.requests.cpu=1 --set-json 'autoscaling.metrics=[{"type":"Resource","resource":{"name":"memory","target":{"type":"Utilization","averageUtilization":70}}}]'
expect_fail "HPA ContainerResource on app"            "scales on memory utilization"                     --set autoscaling.enabled=true --set-json 'autoscaling.metrics=[{"type":"ContainerResource","containerResource":{"name":"memory","container":"app","target":{"type":"Utilization","averageUtilization":70}}}]'
expect_fail "schema: allowMissingRequests type"       "allowMissingRequests"                             --set autoscaling.enabled=true --set autoscaling.allowMissingRequests=maybe
# 1.5.0 C3: Ingress/HTTPRoute ports: numbers, digit strings, names; the chart's own Service must declare them.
ING=(--set service.enabled=true --set ingress.enabled=true --set 'ingress.hosts[0].host=a.example.com')
expect_fail "ingress port name not in service"        'ingress.hosts\[0\].paths\[0\].port "grpc" is not a port name of Service demo' "${ING[@]}" --set 'ingress.hosts[0].paths[0].port=grpc'
expect_fail "ingress port number not in service"      'ingress.hosts\[0\].paths\[0\].port 8080 is not a port of Service demo'        "${ING[@]}" --set 'ingress.hosts[0].paths[0].port=8080'
expect_fail "ingress digit string not in service"     'port 8080 is not a port of Service demo'          "${ING[@]}" --set-string 'ingress.hosts[0].paths[0].port=8080'
expect_fail "schema: ingress port name not DNS-1035"  "/ingress/hosts/0/paths/0/port"                    "${ING[@]}" --set 'ingress.hosts[0].paths[0].port=Bad_Name'
expect_fail "ingress port name check without schema"  'is neither a port number nor a valid port name'   "${ING[@]}" --skip-schema-validation --set 'ingress.hosts[0].paths[0].port=Bad_Name'
expect_fail "ingress 2nd host, 2nd path"              'ingress.hosts\[1\].paths\[1\].port "metrics"'    "${ING[@]}" --set 'ingress.hosts[1].host=b.example.com' --set 'ingress.hosts[1].paths[0].path=/' --set 'ingress.hosts[1].paths[1].path=/m' --set 'ingress.hosts[1].paths[1].port=metrics'
HR=(--api-versions gateway.networking.k8s.io/v1 --set service.enabled=true --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw')
expect_fail "httproute named port"                    'httpRoute.rules\[0\].backendRefs\[0\].port "http" must be a port number' "${HR[@]}" --set-json 'httpRoute.rules=[{"backendRefs":[{"name":"demo","port":"http"}]}]'
expect_fail "httproute port not in service"           'httpRoute.rules\[0\].backendRefs\[0\].port 8080 is not a port of Service demo' "${HR[@]}" --set-json 'httpRoute.rules=[{"backendRefs":[{"name":"demo","port":8080}]}]'
# 1.5.0 C5: platform.checksumSalt is a string of at least 16 characters.
expect_fail "schema: checksumSalt too short"          "checksumSalt"                                     --set platform.checksumSalt=short
# 1.5.0 C6: a PDB on a DaemonSet protects nothing (drain skips DaemonSet pods).
expect_fail "PDB on a DaemonSet"                      "podDisruptionBudget cannot target a DaemonSet"    --set deployment.kind=DaemonSet --set podDisruptionBudget.enabled=true
expect_fail "schema: unknown platform key"            "additional properties 'salt' not allowed"         --set platform.salt=x
# 2.1.0 F-08: an egress rule without `to` reaches every destination.
expect_fail "F-08 egress without to"                  "networkPolicy.egress\[0\] has no \`to\`"          --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"ports":[{"port":443}]}]'
expect_fail "F-08 egress with empty to"               "networkPolicy.egress\[1\] has no \`to\`"          --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"podSelector":{}}]},{"to":[],"ports":[{"port":443}]}]'
expect_fail "F-08 schema: allowEgressToAnyDestination" "allowEgressToAnyDestination"                     --set networkPolicy.allowEgressToAnyDestination=yes
expect_fail "R-05 egress to 0.0.0.0/0"                "too wide a destination (ipBlock 0.0.0.0/0)"                         --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"0.0.0.0/0"}}]}]'
expect_fail "R-05 egress to ::/0"                     "too wide a destination (ipBlock ::/0)"                              --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"::/0"}}],"ports":[{"port":443}]}]'
expect_fail "R-05 egress to 0.0.0.0/1"                "too wide a destination (ipBlock 0.0.0.0/1)"                         --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"podSelector":{}},{"ipBlock":{"cidr":"0.0.0.0/1"}}]}]'
expect_fail "R-05 dnsTo [] without exception"         "dnsTo: \[\] allows port 53"                         --set networkPolicy.enabled=true --set-json 'networkPolicy.dnsTo=[]'
# Round-2 F1/F2/F5.
expect_fail "R2-F1 dnsTo 0.0.0.0/0"                    "too wide a destination (ipBlock 0.0.0.0/0)"                   --set networkPolicy.enabled=true --set-json 'networkPolicy.dnsTo=[{"ipBlock":{"cidr":"0.0.0.0/0"}}]'
expect_fail "R2-F2 allowEgressToAnyDestination without platform" "needs platform.egressException"         --set networkPolicy.enabled=true --set networkPolicy.allowEgressToAnyDestination=true
expect_fail "R2-F2 extraObjects NetworkPolicy (map)"   "renders a NetworkPolicy; application releases"    --set-json 'extraObjects=[{"apiVersion":"networking.k8s.io/v1","kind":"NetworkPolicy","metadata":{"name":"o"},"spec":{"podSelector":{}}}]'
expect_fail "R2-F2 extraObjects NetworkPolicy in a List" "renders a NetworkPolicy; application releases"  --set-json 'extraObjects=[{"apiVersion":"v1","kind":"List","items":[{"apiVersion":"networking.k8s.io/v1","kind":"NetworkPolicy","metadata":{"name":"o"},"spec":{"podSelector":{}}}]}]'
expect_fail "R2-F2 extraObjects NetworkPolicy via tpl" "renders a NetworkPolicy; application releases"    --set-json 'extraObjects=["apiVersion: networking.k8s.io/v1\nkind: Network{{ \"\" }}Policy\nmetadata: {name: o}\nspec: {podSelector: {}}"]'
expect_fail "R2-F5 mixed tls entries: uncovered host"  'ingress.hosts\[1\].host "b.example.com"'          --set service.enabled=true --set ingress.enabled=true --set-json 'ingress.hosts=[{"host":"a.example.com"},{"host":"b.example.com"}]' --set-json 'ingress.tls=[{"hosts":["a.example.com"],"secretName":"a"},{"secretName":"x"}]'
# Round-3: aggregate breadth (split ranges, IPv4-mapped IPv6) and hidden YAML documents in extraObjects.
R3_PEERS='{"ipBlock":{"cidr":"0.0.0.0/8"}},{"ipBlock":{"cidr":"1.0.0.0/8"}},{"ipBlock":{"cidr":"2.0.0.0/8"}},{"ipBlock":{"cidr":"3.0.0.0/8"}},{"ipBlock":{"cidr":"4.0.0.0/8"}},{"ipBlock":{"cidr":"5.0.0.0/8"}},{"ipBlock":{"cidr":"6.0.0.0/8"}},{"ipBlock":{"cidr":"7.0.0.0/8"}},{"ipBlock":{"cidr":"8.0.0.0/8"}},{"ipBlock":{"cidr":"9.0.0.0/8"}},{"ipBlock":{"cidr":"10.0.0.0/8"}},{"ipBlock":{"cidr":"11.0.0.0/8"}},{"ipBlock":{"cidr":"12.0.0.0/8"}},{"ipBlock":{"cidr":"13.0.0.0/8"}},{"ipBlock":{"cidr":"14.0.0.0/8"}},{"ipBlock":{"cidr":"15.0.0.0/8"}},{"ipBlock":{"cidr":"16.0.0.0/8"}},{"ipBlock":{"cidr":"17.0.0.0/8"}},{"ipBlock":{"cidr":"18.0.0.0/8"}},{"ipBlock":{"cidr":"19.0.0.0/8"}},{"ipBlock":{"cidr":"20.0.0.0/8"}},{"ipBlock":{"cidr":"21.0.0.0/8"}},{"ipBlock":{"cidr":"22.0.0.0/8"}},{"ipBlock":{"cidr":"23.0.0.0/8"}},{"ipBlock":{"cidr":"24.0.0.0/8"}},{"ipBlock":{"cidr":"25.0.0.0/8"}},{"ipBlock":{"cidr":"26.0.0.0/8"}},{"ipBlock":{"cidr":"27.0.0.0/8"}},{"ipBlock":{"cidr":"28.0.0.0/8"}},{"ipBlock":{"cidr":"29.0.0.0/8"}},{"ipBlock":{"cidr":"30.0.0.0/8"}},{"ipBlock":{"cidr":"31.0.0.0/8"}},{"ipBlock":{"cidr":"32.0.0.0/8"}},{"ipBlock":{"cidr":"33.0.0.0/8"}},{"ipBlock":{"cidr":"34.0.0.0/8"}},{"ipBlock":{"cidr":"35.0.0.0/8"}},{"ipBlock":{"cidr":"36.0.0.0/8"}},{"ipBlock":{"cidr":"37.0.0.0/8"}},{"ipBlock":{"cidr":"38.0.0.0/8"}},{"ipBlock":{"cidr":"39.0.0.0/8"}},{"ipBlock":{"cidr":"40.0.0.0/8"}},{"ipBlock":{"cidr":"41.0.0.0/8"}},{"ipBlock":{"cidr":"42.0.0.0/8"}},{"ipBlock":{"cidr":"43.0.0.0/8"}},{"ipBlock":{"cidr":"44.0.0.0/8"}},{"ipBlock":{"cidr":"45.0.0.0/8"}},{"ipBlock":{"cidr":"46.0.0.0/8"}},{"ipBlock":{"cidr":"47.0.0.0/8"}},{"ipBlock":{"cidr":"48.0.0.0/8"}},{"ipBlock":{"cidr":"49.0.0.0/8"}},{"ipBlock":{"cidr":"50.0.0.0/8"}},{"ipBlock":{"cidr":"51.0.0.0/8"}},{"ipBlock":{"cidr":"52.0.0.0/8"}},{"ipBlock":{"cidr":"53.0.0.0/8"}},{"ipBlock":{"cidr":"54.0.0.0/8"}},{"ipBlock":{"cidr":"55.0.0.0/8"}},{"ipBlock":{"cidr":"56.0.0.0/8"}},{"ipBlock":{"cidr":"57.0.0.0/8"}},{"ipBlock":{"cidr":"58.0.0.0/8"}},{"ipBlock":{"cidr":"59.0.0.0/8"}},{"ipBlock":{"cidr":"60.0.0.0/8"}},{"ipBlock":{"cidr":"61.0.0.0/8"}},{"ipBlock":{"cidr":"62.0.0.0/8"}},{"ipBlock":{"cidr":"63.0.0.0/8"}},{"ipBlock":{"cidr":"64.0.0.0/8"}},{"ipBlock":{"cidr":"65.0.0.0/8"}},{"ipBlock":{"cidr":"66.0.0.0/8"}},{"ipBlock":{"cidr":"67.0.0.0/8"}},{"ipBlock":{"cidr":"68.0.0.0/8"}},{"ipBlock":{"cidr":"69.0.0.0/8"}},{"ipBlock":{"cidr":"70.0.0.0/8"}},{"ipBlock":{"cidr":"71.0.0.0/8"}},{"ipBlock":{"cidr":"72.0.0.0/8"}},{"ipBlock":{"cidr":"73.0.0.0/8"}},{"ipBlock":{"cidr":"74.0.0.0/8"}},{"ipBlock":{"cidr":"75.0.0.0/8"}},{"ipBlock":{"cidr":"76.0.0.0/8"}},{"ipBlock":{"cidr":"77.0.0.0/8"}},{"ipBlock":{"cidr":"78.0.0.0/8"}},{"ipBlock":{"cidr":"79.0.0.0/8"}},{"ipBlock":{"cidr":"80.0.0.0/8"}},{"ipBlock":{"cidr":"81.0.0.0/8"}},{"ipBlock":{"cidr":"82.0.0.0/8"}},{"ipBlock":{"cidr":"83.0.0.0/8"}},{"ipBlock":{"cidr":"84.0.0.0/8"}},{"ipBlock":{"cidr":"85.0.0.0/8"}},{"ipBlock":{"cidr":"86.0.0.0/8"}},{"ipBlock":{"cidr":"87.0.0.0/8"}},{"ipBlock":{"cidr":"88.0.0.0/8"}},{"ipBlock":{"cidr":"89.0.0.0/8"}},{"ipBlock":{"cidr":"90.0.0.0/8"}},{"ipBlock":{"cidr":"91.0.0.0/8"}},{"ipBlock":{"cidr":"92.0.0.0/8"}},{"ipBlock":{"cidr":"93.0.0.0/8"}},{"ipBlock":{"cidr":"94.0.0.0/8"}},{"ipBlock":{"cidr":"95.0.0.0/8"}},{"ipBlock":{"cidr":"96.0.0.0/8"}},{"ipBlock":{"cidr":"97.0.0.0/8"}},{"ipBlock":{"cidr":"98.0.0.0/8"}},{"ipBlock":{"cidr":"99.0.0.0/8"}},{"ipBlock":{"cidr":"100.0.0.0/8"}},{"ipBlock":{"cidr":"101.0.0.0/8"}},{"ipBlock":{"cidr":"102.0.0.0/8"}},{"ipBlock":{"cidr":"103.0.0.0/8"}},{"ipBlock":{"cidr":"104.0.0.0/8"}},{"ipBlock":{"cidr":"105.0.0.0/8"}},{"ipBlock":{"cidr":"106.0.0.0/8"}},{"ipBlock":{"cidr":"107.0.0.0/8"}},{"ipBlock":{"cidr":"108.0.0.0/8"}},{"ipBlock":{"cidr":"109.0.0.0/8"}},{"ipBlock":{"cidr":"110.0.0.0/8"}},{"ipBlock":{"cidr":"111.0.0.0/8"}},{"ipBlock":{"cidr":"112.0.0.0/8"}},{"ipBlock":{"cidr":"113.0.0.0/8"}},{"ipBlock":{"cidr":"114.0.0.0/8"}},{"ipBlock":{"cidr":"115.0.0.0/8"}},{"ipBlock":{"cidr":"116.0.0.0/8"}},{"ipBlock":{"cidr":"117.0.0.0/8"}},{"ipBlock":{"cidr":"118.0.0.0/8"}},{"ipBlock":{"cidr":"119.0.0.0/8"}},{"ipBlock":{"cidr":"120.0.0.0/8"}},{"ipBlock":{"cidr":"121.0.0.0/8"}},{"ipBlock":{"cidr":"122.0.0.0/8"}},{"ipBlock":{"cidr":"123.0.0.0/8"}},{"ipBlock":{"cidr":"124.0.0.0/8"}},{"ipBlock":{"cidr":"125.0.0.0/8"}},{"ipBlock":{"cidr":"126.0.0.0/8"}},{"ipBlock":{"cidr":"127.0.0.0/8"}},{"ipBlock":{"cidr":"128.0.0.0/8"}},{"ipBlock":{"cidr":"129.0.0.0/8"}},{"ipBlock":{"cidr":"130.0.0.0/8"}},{"ipBlock":{"cidr":"131.0.0.0/8"}},{"ipBlock":{"cidr":"132.0.0.0/8"}},{"ipBlock":{"cidr":"133.0.0.0/8"}},{"ipBlock":{"cidr":"134.0.0.0/8"}},{"ipBlock":{"cidr":"135.0.0.0/8"}},{"ipBlock":{"cidr":"136.0.0.0/8"}},{"ipBlock":{"cidr":"137.0.0.0/8"}},{"ipBlock":{"cidr":"138.0.0.0/8"}},{"ipBlock":{"cidr":"139.0.0.0/8"}},{"ipBlock":{"cidr":"140.0.0.0/8"}},{"ipBlock":{"cidr":"141.0.0.0/8"}},{"ipBlock":{"cidr":"142.0.0.0/8"}},{"ipBlock":{"cidr":"143.0.0.0/8"}},{"ipBlock":{"cidr":"144.0.0.0/8"}},{"ipBlock":{"cidr":"145.0.0.0/8"}},{"ipBlock":{"cidr":"146.0.0.0/8"}},{"ipBlock":{"cidr":"147.0.0.0/8"}},{"ipBlock":{"cidr":"148.0.0.0/8"}},{"ipBlock":{"cidr":"149.0.0.0/8"}},{"ipBlock":{"cidr":"150.0.0.0/8"}},{"ipBlock":{"cidr":"151.0.0.0/8"}},{"ipBlock":{"cidr":"152.0.0.0/8"}},{"ipBlock":{"cidr":"153.0.0.0/8"}},{"ipBlock":{"cidr":"154.0.0.0/8"}},{"ipBlock":{"cidr":"155.0.0.0/8"}},{"ipBlock":{"cidr":"156.0.0.0/8"}},{"ipBlock":{"cidr":"157.0.0.0/8"}},{"ipBlock":{"cidr":"158.0.0.0/8"}},{"ipBlock":{"cidr":"159.0.0.0/8"}},{"ipBlock":{"cidr":"160.0.0.0/8"}},{"ipBlock":{"cidr":"161.0.0.0/8"}},{"ipBlock":{"cidr":"162.0.0.0/8"}},{"ipBlock":{"cidr":"163.0.0.0/8"}},{"ipBlock":{"cidr":"164.0.0.0/8"}},{"ipBlock":{"cidr":"165.0.0.0/8"}},{"ipBlock":{"cidr":"166.0.0.0/8"}},{"ipBlock":{"cidr":"167.0.0.0/8"}},{"ipBlock":{"cidr":"168.0.0.0/8"}},{"ipBlock":{"cidr":"169.0.0.0/8"}},{"ipBlock":{"cidr":"170.0.0.0/8"}},{"ipBlock":{"cidr":"171.0.0.0/8"}},{"ipBlock":{"cidr":"172.0.0.0/8"}},{"ipBlock":{"cidr":"173.0.0.0/8"}},{"ipBlock":{"cidr":"174.0.0.0/8"}},{"ipBlock":{"cidr":"175.0.0.0/8"}},{"ipBlock":{"cidr":"176.0.0.0/8"}},{"ipBlock":{"cidr":"177.0.0.0/8"}},{"ipBlock":{"cidr":"178.0.0.0/8"}},{"ipBlock":{"cidr":"179.0.0.0/8"}},{"ipBlock":{"cidr":"180.0.0.0/8"}},{"ipBlock":{"cidr":"181.0.0.0/8"}},{"ipBlock":{"cidr":"182.0.0.0/8"}},{"ipBlock":{"cidr":"183.0.0.0/8"}},{"ipBlock":{"cidr":"184.0.0.0/8"}},{"ipBlock":{"cidr":"185.0.0.0/8"}},{"ipBlock":{"cidr":"186.0.0.0/8"}},{"ipBlock":{"cidr":"187.0.0.0/8"}},{"ipBlock":{"cidr":"188.0.0.0/8"}},{"ipBlock":{"cidr":"189.0.0.0/8"}},{"ipBlock":{"cidr":"190.0.0.0/8"}},{"ipBlock":{"cidr":"191.0.0.0/8"}},{"ipBlock":{"cidr":"192.0.0.0/8"}},{"ipBlock":{"cidr":"193.0.0.0/8"}},{"ipBlock":{"cidr":"194.0.0.0/8"}},{"ipBlock":{"cidr":"195.0.0.0/8"}},{"ipBlock":{"cidr":"196.0.0.0/8"}},{"ipBlock":{"cidr":"197.0.0.0/8"}},{"ipBlock":{"cidr":"198.0.0.0/8"}},{"ipBlock":{"cidr":"199.0.0.0/8"}},{"ipBlock":{"cidr":"200.0.0.0/8"}},{"ipBlock":{"cidr":"201.0.0.0/8"}},{"ipBlock":{"cidr":"202.0.0.0/8"}},{"ipBlock":{"cidr":"203.0.0.0/8"}},{"ipBlock":{"cidr":"204.0.0.0/8"}},{"ipBlock":{"cidr":"205.0.0.0/8"}},{"ipBlock":{"cidr":"206.0.0.0/8"}},{"ipBlock":{"cidr":"207.0.0.0/8"}},{"ipBlock":{"cidr":"208.0.0.0/8"}},{"ipBlock":{"cidr":"209.0.0.0/8"}},{"ipBlock":{"cidr":"210.0.0.0/8"}},{"ipBlock":{"cidr":"211.0.0.0/8"}},{"ipBlock":{"cidr":"212.0.0.0/8"}},{"ipBlock":{"cidr":"213.0.0.0/8"}},{"ipBlock":{"cidr":"214.0.0.0/8"}},{"ipBlock":{"cidr":"215.0.0.0/8"}},{"ipBlock":{"cidr":"216.0.0.0/8"}},{"ipBlock":{"cidr":"217.0.0.0/8"}},{"ipBlock":{"cidr":"218.0.0.0/8"}},{"ipBlock":{"cidr":"219.0.0.0/8"}},{"ipBlock":{"cidr":"220.0.0.0/8"}},{"ipBlock":{"cidr":"221.0.0.0/8"}},{"ipBlock":{"cidr":"222.0.0.0/8"}},{"ipBlock":{"cidr":"223.0.0.0/8"}},{"ipBlock":{"cidr":"224.0.0.0/8"}},{"ipBlock":{"cidr":"225.0.0.0/8"}},{"ipBlock":{"cidr":"226.0.0.0/8"}},{"ipBlock":{"cidr":"227.0.0.0/8"}},{"ipBlock":{"cidr":"228.0.0.0/8"}},{"ipBlock":{"cidr":"229.0.0.0/8"}},{"ipBlock":{"cidr":"230.0.0.0/8"}},{"ipBlock":{"cidr":"231.0.0.0/8"}},{"ipBlock":{"cidr":"232.0.0.0/8"}},{"ipBlock":{"cidr":"233.0.0.0/8"}},{"ipBlock":{"cidr":"234.0.0.0/8"}},{"ipBlock":{"cidr":"235.0.0.0/8"}},{"ipBlock":{"cidr":"236.0.0.0/8"}},{"ipBlock":{"cidr":"237.0.0.0/8"}},{"ipBlock":{"cidr":"238.0.0.0/8"}},{"ipBlock":{"cidr":"239.0.0.0/8"}},{"ipBlock":{"cidr":"240.0.0.0/8"}},{"ipBlock":{"cidr":"241.0.0.0/8"}},{"ipBlock":{"cidr":"242.0.0.0/8"}},{"ipBlock":{"cidr":"243.0.0.0/8"}},{"ipBlock":{"cidr":"244.0.0.0/8"}},{"ipBlock":{"cidr":"245.0.0.0/8"}},{"ipBlock":{"cidr":"246.0.0.0/8"}},{"ipBlock":{"cidr":"247.0.0.0/8"}},{"ipBlock":{"cidr":"248.0.0.0/8"}},{"ipBlock":{"cidr":"249.0.0.0/8"}},{"ipBlock":{"cidr":"250.0.0.0/8"}},{"ipBlock":{"cidr":"251.0.0.0/8"}},{"ipBlock":{"cidr":"252.0.0.0/8"}},{"ipBlock":{"cidr":"253.0.0.0/8"}},{"ipBlock":{"cidr":"254.0.0.0/8"}},{"ipBlock":{"cidr":"255.0.0.0/8"}}'
expect_fail "R3-F2 256 x /8 in one rule"               "too wide a destination (the sum of the listed"          --set networkPolicy.enabled=true --set-json "networkPolicy.egress=[{\"to\":[$R3_PEERS]}]"
expect_fail "R3-F2 /8 in egress + /9 in dnsTo"         "too wide a destination"                           --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"10.0.0.0/8"}}]}]' --set-json 'networkPolicy.dnsTo=[{"ipBlock":{"cidr":"11.0.0.0/9"}}]'
expect_fail "R3-F2 IPv4-mapped ::ffff:0:0/96"          "too wide a destination (ipBlock ::ffff:0:0/96)"   --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"::ffff:0:0/96"}}]}]'
expect_fail "R3-F1 hidden document '--- {...}'"        "contains a document separator"                    --set-json 'extraObjects=["apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}\n--- {apiVersion: rbac.authorization.k8s.io/v1, kind: ClusterRoleBinding, metadata: {name: x}}"]'
expect_fail "R3-F1 hidden document '--- # comment'"    "contains a document separator"                    --set-json 'extraObjects=["apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}\n--- # next\napiVersion: v1\nkind: Pod\nmetadata: {name: p}"]'
expect_fail "R3-F1 hidden document CRLF separator"     "contains a carriage return"                    --set-json 'extraObjects=["apiVersion: v1\r\nkind: ConfigMap\r\nmetadata: {name: a}\r\n---\r\napiVersion: v1\r\nkind: Pod\r\nmetadata: {name: p}"]'
# Round-4: `items` on an allowed kind, CR/`...` hidden documents, IPv4-mapped spellings in ::/16, IPv6 sum without overflow.
expect_fail "R4-F1 ConfigMap with items (map item)"   "has an object with an \`items\` field"           --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"a"},"items":[{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"x"}}]}]'
expect_fail "R4-F1 items inside a List item"          "has an object with an \`items\` field"           --set-json 'extraObjects=[{"apiVersion":"v1","kind":"List","items":[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"a"},"items":[{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"x"}}]}]}]'
expect_fail "R4-F2 CR-only line endings"              "contains a carriage return"                        --set-json 'extraObjects=["apiVersion: v1\rkind: ConfigMap\rmetadata: {name: a}\r---\rapiVersion: v1\rkind: Pod\rmetadata: {name: p}"]'
expect_fail "R4-F2 '...' document marker"             "document marker"                                   --set-json 'extraObjects=["apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}\n...\napiVersion: v1\nkind: Pod\nmetadata: {name: p}"]'
expect_fail "R4-F3 0:0:0:0:0:ffff:0.0.0.0/96"         "too wide a destination (ipBlock 0:0:0:0:0:ffff"   --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"0:0:0:0:0:ffff:0.0.0.0/96"}}]}]'
expect_fail "R4-F3 ::fffe:0:0/95"                     "too wide a destination (ipBlock ::fffe:0:0/95)"   --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"::fffe:0:0/95"}}]}]'
expect_fail "R4-F4 IPv6 sum over one /16"             "too wide a destination (the sum of the listed"     --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"2000::/16"}},{"ipBlock":{"cidr":"2001::/16"}}]}]'
# Round-5: tpl inside extraObjects may not change .Values / .Release (it runs with the live root context).
# shellcheck disable=SC2016  # $_ is a Go template variable, not shell
expect_fail "R5 tpl sets .Values.platform"            "modifies .Values or .Release"                      --set-json 'extraObjects=["{{- $_ := set .Values \"platform\" (dict \"egressException\" true) }}apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}"]'
# shellcheck disable=SC2016  # $_ is a Go template variable, not shell
expect_fail "R5 tpl sets .Values.namespaceOverride"   "modifies .Values or .Release"                      --set-json 'extraObjects=["{{- $_ := set .Values \"namespaceOverride\" \"kube-system\" }}apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}"]'
# shellcheck disable=SC2016  # $_ is a Go template variable, not shell
expect_fail "R5 tpl sets .Release.Namespace"          "modifies .Values or .Release"                      --set-json 'extraObjects=["{{- $_ := set .Release \"Namespace\" \"kube-system\" }}apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}"]'
# shellcheck disable=SC2016  # $_ is a Go template variable, not shell
expect_fail "R5 tpl unsets .Values.securityContext"   "modifies .Values or .Release"                      --set-json 'extraObjects=["{{- $_ := unset .Values \"securityContext\" }}apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}"]'
# Round-6: lookup inside an extraObjects template would read the live cluster with the deploy identity.
expect_fail "R6 lookup in extraObjects string"        "uses lookup in a template"                         --set-json 'extraObjects=["apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}\ndata: {d: {{ lookup \"v1\" \"Secret\" \"kube-system\" \"\" | toJson | quote }}}"]'
expect_fail "R6 lookup in extraObjects map item"      "uses lookup in a template"                         --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"a"},"data":{"d":"{{ (lookup \"v1\" \"Secret\" \"\" \"\") | toJson }}"}}]'
expect_fail "R-07 PDB 50% of 1 replica"               "allows no voluntary disruption"                   --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=50%
# 2.1.0 F-19: a PDB that allows no voluntary disruption blocks kubectl drain.
expect_fail "F-19 PDB minAvailable = replicas"        "allows no voluntary disruption"                   --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=1
expect_fail "F-19 PDB minAvailable 100%"              "allows no voluntary disruption"                   --set deployment.replicas=3 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=100%
expect_fail "F-19 PDB maxUnavailable 0"               "allows no voluntary disruption"                   --set deployment.replicas=3 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.maxUnavailable=0
expect_fail "F-19 PDB minAvailable = HPA minimum"     "allows no voluntary disruption"                   --set deployment.resources.requests.cpu=100m --set autoscaling.enabled=true --set autoscaling.minReplicas=2 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=2
expect_fail "F-19 worker PDB"                         "workers.w.podDisruptionBudget allows no"          --set 'workers.w.command={a}' --set workers.w.podDisruptionBudget.enabled=true --set workers.w.podDisruptionBudget.minAvailable=1
# 2.1.0 F-20: with TLS configured, every rule host needs a tls entry.
expect_fail "F-20 rule host without tls"              'ingress.hosts\[0\].host "a.example.com" is not in any ingress.tls' --set service.enabled=true --set ingress.enabled=true --set-json 'ingress.hosts=[{"host":"a.example.com"}]' --set-json 'ingress.tls=[{"hosts":["b.example.com"],"secretName":"b"}]'
expect_fail "F-20 wildcard covers one label only"     'ingress.hosts\[0\].host "x.a.example.com"'        --set service.enabled=true --set ingress.enabled=true --set-json 'ingress.hosts=[{"host":"x.a.example.com"}]' --set-json 'ingress.tls=[{"hosts":["*.example.com"],"secretName":"w"}]'
# 2.1.0 FU-13: images are pinned at render time, as policy/kyverno require-pinned-images does at CI and admission.
expect_fail "FU-13 image tag latest"                  'uses tag "latest"; pin a version tag'             --set image.tag=latest
expect_fail "FU-13 image tag LATEST"                  'uses tag "LATEST"; pin a version tag'             --set image.tag=LATEST
expect_fail "FU-13 image tag blank"                   "needs a tag or a digest"                          --set-string 'image.tag= '
expect_fail "FU-13 worker image tag latest"           'uses tag "latest"'                                --set 'workers.w.command={a}' --set workers.w.image.tag=latest
expect_fail "FU-13 job image tag latest"              'uses tag "latest"'                                --set 'jobs.j.command={a}' --set jobs.j.image.tag=latest
expect_fail "FU-13 sidecar without tag"               'container s: image "busybox" has no tag'          --set-json 'extraContainers=[{"name":"s","image":"busybox"}]'
expect_fail "FU-13 sidecar registry port, no tag"     'image "reg.example:5000/busybox" has no tag'      --set-json 'extraContainers=[{"name":"s","image":"reg.example:5000/busybox"}]'
expect_fail "FU-13 init container :Latest"            'image "busybox:Latest" uses tag latest'           --set-json 'extraInitContainers=[{"name":"i","image":"busybox:Latest"}]'
expect_fail "FU-13 worker sidecar :latest"            'workload worker-w, container s: image "busybox:latest"'  --set 'workers.w.command={a}' --set-json 'workers.w.sidecars=[{"name":"s","image":"busybox:latest"}]'
expect_fail "FU-13 cronjob init without tag"          'image "busybox" has no tag'                       --set 'cronJobs.c.schedule=0 1 * * *' --set 'cronJobs.c.command={a}' --set-json 'cronJobs.c.initContainers=[{"name":"i","image":"busybox"}]'

# 3b. Values reach the rendered manifest (values -> schema -> template -> output).
expect_render() {
  local label="$1" expr="$2" want="$3"; shift 3
  local got
  if ! helm template demo "$CHART_DIR" "$@" >"$OUT/r.yaml" 2>"$OUT/err.log"; then fail "$label (render failed)"; cat "$OUT/err.log"; return; fi
  got="$(yq ea -r "$expr" "$OUT/r.yaml" | grep -v '^---$' | tr '\n' ' ' | sed 's/ *$//')"
  if [[ "$got" == "$want" ]]; then pass "$label"; else fail "$label (got '$got', want '$want')"; fi
}
if command -v yq >/dev/null 2>&1; then
  EX15=(-f "$CHART_DIR/examples/15-container-options.yaml")
  expect_render "workingDir"              'select(.kind == "Deployment") | .spec.template.spec.containers[0].workingDir' "/srv/app" "${EX15[@]}"
  expect_render "block persistence"       'select(.kind == "Deployment") | .spec.template.spec.containers[0].volumeDevices[0].devicePath' "/dev/xvdb" "${EX15[@]}"
  expect_render "block not mounted"       'select(.kind == "Deployment") | .spec.template.spec.containers[0].volumeMounts // [] | length' "0" "${EX15[@]}"
  expect_render "service affinity config" 'select(.kind == "Service") | .spec.sessionAffinityConfig.clientIP.timeoutSeconds' "600" "${EX15[@]}"
  expect_render "service not-ready addrs" 'select(.kind == "Service") | .spec.publishNotReadyAddresses' "true" "${EX15[@]}"
  expect_render "job retry fields" \
    'select(.kind == "Job") | [.spec.podReplacementPolicy, .spec.backoffLimitPerIndex, .spec.maxFailedIndexes, .spec.completionMode] | join(",")' \
    "Failed,1,2,Indexed" \
    --set 'jobs.x.command={a}' --set jobs.x.completionMode=Indexed --set jobs.x.completions=3 \
    --set jobs.x.podReplacementPolicy=Failed --set jobs.x.backoffLimitPerIndex=1 --set jobs.x.maxFailedIndexes=2
  expect_render "cronjob job fields"      'select(.kind == "CronJob") | .spec.jobTemplate.spec.podReplacementPolicy' "Failed" \
    --set 'cronJobs.c.schedule=0 1 * * *' --set cronJobs.c.podReplacementPolicy=Failed

  # 1.3.0 features, through examples/16-production.yaml where possible.
  EX16=(-f "$CHART_DIR/examples/16-production.yaml" --api-versions monitoring.coreos.com/v1)
  expect_render "worker service selects worker" 'select(.kind == "Service" and .metadata.name == "demo-consumer") | .spec.selector["app.kubernetes.io/component"]' "worker-consumer" "${EX16[@]}"
  expect_render "main service unchanged"  'select(.kind == "Service" and .metadata.name == "demo") | .spec.selector["app.kubernetes.io/component"]' "main" "${EX16[@]}"
  expect_render "token off by default"    'select(.kind == "Deployment" and .metadata.name == "demo") | .spec.template.spec.automountServiceAccountToken' "false" "${EX16[@]}"
  expect_render "token opted in (worker)" 'select(.kind == "Deployment" and .metadata.name == "demo-consumer") | .spec.template.spec.automountServiceAccountToken' "true" "${EX16[@]}"
  expect_render "token off (hook job)"    'select(.kind == "Job") | .spec.template.spec.automountServiceAccountToken' "false" "${EX16[@]}"
  expect_render "clusterRole via RoleBinding" 'select(.kind == "RoleBinding" and .metadata.name == "demo-view") | .roleRef.kind + "/" + .roleRef.name' "ClusterRole/view" "${EX16[@]}"
  expect_render "no ClusterRoleBinding"   '[select(.kind == "ClusterRoleBinding" or .kind == "ClusterRole")] | length' "0" "${EX16[@]}"
  expect_render "servicemonitor relabel"  'select(.kind == "ServiceMonitor") | .spec.endpoints[0].metricRelabelings[0].action' "drop" "${EX16[@]}"
  expect_render "termination message"     'select(.kind == "Deployment" and .metadata.name == "demo") | .spec.template.spec.containers[0].terminationMessagePolicy' "FallbackToLogsOnError" "${EX16[@]}"
  expect_render "clusterRole name sanitized" 'select(.kind == "RoleBinding") | .metadata.name' "demo-system-aggregate-to-view" \
    --set rbac.create=true --set 'rbac.clusterRoles[0]=system:aggregate-to-view'
  expect_render "pvc dataSource"          'select(.kind == "PersistentVolumeClaim") | .spec.dataSource.kind' "VolumeSnapshot" \
    --set persistence.enabled=true --set persistence.dataSource.kind=VolumeSnapshot --set persistence.dataSource.name=snap \
    --set persistence.dataSource.apiGroup=snapshot.storage.k8s.io
  STS_SM=(-f "$CHART_DIR/examples/12-statefulset.yaml" --set serviceMonitor.enabled=true --api-versions monitoring.coreos.com/v1)
  expect_render "one Service per ServiceMonitor" '[select(.kind == "Service" and .metadata.labels["app.kubernetes.io/component"] == "main")] | length' "1" "${STS_SM[@]}"
  expect_render "headless still selects main" 'select(.metadata.name == "demo-headless") | .metadata.labels["app.kubernetes.io/component"] + "/" + .spec.selector["app.kubernetes.io/component"]' "headless/main" "${STS_SM[@]}"
  expect_render "pre-hook SA (chart-created)" 'select(.kind == "Job") | .spec.template.spec.serviceAccountName' "default" --set 'jobs.m.command={a}' --set jobs.m.hook=pre-install
  expect_render "pre-hook SA (existing)"  'select(.kind == "Job") | .spec.template.spec.serviceAccountName' "app-sa" --set 'jobs.m.command={a}' --set jobs.m.hook=pre-install --set serviceAccount.create=false --set serviceAccount.name=app-sa
  expect_render "pre-delete hook keeps chart SA" 'select(.kind == "Job") | .spec.template.spec.serviceAccountName + " " + .spec.template.spec.containers[0].envFrom[0].configMapRef.name' "demo demo" --set configMap.enabled=true --set configMap.data.A=b --set 'jobs.c.command={a}' --set jobs.c.hook=pre-delete
  expect_render "raw volumeDevices"       'select(.kind == "Deployment") | .spec.template.spec.containers[0].volumeDevices[0].devicePath' "/dev/xvda" --set 'deployment.volumeDevices[0].name=raw' --set 'deployment.volumeDevices[0].devicePath=/dev/xvda'
  expect_render "statefulset ordinals"    'select(.kind == "StatefulSet") | .spec.ordinals.start' "1" --set deployment.kind=StatefulSet --set deployment.ordinals.start=1
  expect_render "job suspend"             'select(.kind == "Job") | .spec.suspend' "true" --set 'jobs.x.command={a}' --set jobs.x.suspend=true
  expect_render "service trafficDistribution" 'select(.kind == "Service") | .spec.trafficDistribution' "PreferClose" --set service.enabled=true --set service.trafficDistribution=PreferClose
  expect_render "resizePolicy"            'select(.kind == "Deployment") | .spec.template.spec.containers[0].resizePolicy[0].resourceName' "cpu" \
    --set 'deployment.resizePolicy[0].resourceName=cpu' --set 'deployment.resizePolicy[0].restartPolicy=NotRequired'

  # 1.4.0: per-workload isolation and the hook NetworkPolicy, through examples/17-workload-isolation.yaml.
  EX17=(-f "$CHART_DIR/examples/17-workload-isolation.yaml")
  expect_render "main inherits shared init+sidecar" 'select(.kind == "Deployment" and .metadata.name == "demo") | ([.spec.template.spec.initContainers[].name] + [.spec.template.spec.containers[].name]) | join(",")' "wait-for-db,app,log-shipper" "${EX17[@]}"
  expect_render "worker opts out of shared containers" 'select(.kind == "Deployment" and .metadata.name == "demo-thumbnails") | ([.spec.template.spec.initContainers // [] | .[].name] + [.spec.template.spec.containers[].name]) | join(",")' "app" "${EX17[@]}"
  expect_render "job opts out of shared init" 'select(.kind == "Job") | .spec.template.spec.initContainers // [] | length' "0" "${EX17[@]}"
  expect_render "worker image not pinned by shared digest" 'select(.metadata.name == "demo-thumbnails") | .spec.template.spec.containers[0].image' "ghcr.io/example/shop-thumbnailer:0.9.3" "${EX17[@]}"
  expect_render "main image pinned by digest" 'select(.kind == "Deployment" and .metadata.name == "demo") | .spec.template.spec.containers[0].image | test("@sha256:")' "true" "${EX17[@]}"
  expect_render "env overlay (null drops, own key added)" 'select(.metadata.name == "demo-thumbnails") | [.spec.template.spec.containers[0].env[].name] | join(",")' "CONCURRENCY,LOG_LEVEL" "${EX17[@]}"
  expect_render "securityContext overlay keeps drop ALL" 'select(.metadata.name == "demo-thumbnails") | .spec.template.spec.containers[0].securityContext | [.readOnlyRootFilesystem, .allowPrivilegeEscalation, .capabilities.drop[0]] | join(",")' "false,false,ALL" "${EX17[@]}"
  expect_render "env valueFrom replaced whole" 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[0].valueFrom | keys | join(",")' "configMapKeyRef" \
    --set env.A.valueFrom.secretKeyRef.name=s --set env.A.valueFrom.secretKeyRef.key=k \
    --set deployment.env.A.valueFrom.configMapKeyRef.name=c --set deployment.env.A.valueFrom.configMapKeyRef.key=k
  env_of() { printf 'select(.kind == "%s") | [.spec%s.template.spec.containers[0].env // [] | .[] | .name + "=" + (.value // "<from>")] | join(",")' "$1" "$2"; }
  expect_render "env: string, empty, number, {value}" "$(env_of Deployment '')" "A=x,B=,C=5,D=y,E=<from>" \
    --set-json 'env={"A":"x","B":"","C":5,"D":{"value":"y"},"E":{"valueFrom":{"fieldRef":{"fieldPath":"metadata.name"}}}}'
  expect_render "env: missing key renders no env" 'select(.kind == "Deployment") | .spec.template.spec.containers[0] | has("env")' "false"
  expect_render "env: main override + null drop" "$(env_of Deployment '')" "A=main,C=3" \
    --set-json 'env={"A":"x","B":"y","C":"3"}' --set-json 'deployment.env={"A":"main","B":null}'
  ENV_W=(--set-json 'env={"A":"x","B":"y"}' --set-json 'workers={"w":{"command":["a"],"env":{"B":null}}}')
  expect_render "env: worker null drop" 'select(.metadata.name == "demo-w") | [.spec.template.spec.containers[0].env[].name] | join(",")' "A" "${ENV_W[@]}"
  expect_render "env: main keeps shared" 'select(.metadata.name == "demo" and .kind == "Deployment") | [.spec.template.spec.containers[0].env[].name] | join(",")' "A,B" "${ENV_W[@]}"
  expect_render "env: job override" "$(env_of Job '')" "A=job,B=y" \
    --set-json 'env={"A":"x","B":"y"}' --set-json 'jobs={"j":{"command":["a"],"env":{"A":"job"}}}'
  expect_render "env: cronjob null drop" "$(env_of CronJob '.jobTemplate.spec')" "A=x" \
    --set-json 'env={"A":"x","B":"y"}' --set-json 'cronJobs={"c":{"schedule":"0 1 * * *","command":["a"],"env":{"B":null}}}'
  expect_render "hook NetworkPolicy before the first pre-hook Job" 'select(.metadata.name == "demo-hooks") | .metadata.annotations["helm.sh/hook"] + " " + .metadata.annotations["helm.sh/hook-weight"]' "pre-install,pre-upgrade -6" "${EX17[@]}"
  expect_render "hook NetworkPolicy uses the lowest weight" 'select(.metadata.name == "demo-hooks") | .metadata.annotations["helm.sh/hook-weight"]' "-11" \
    --set networkPolicy.enabled=true --set 'jobs.a.command={a}' --set jobs.a.hook=pre-upgrade --set jobs.a.hookWeight=3 --set 'jobs.b.command={a}' --set jobs.b.hook=pre-install --set jobs.b.hookWeight=-10
  toggle_np() { expect_render "hook NetworkPolicy: $1" '[select(.kind == "NetworkPolicy")] | length' "$2" --set networkPolicy.enabled=true "${@:3}"; }
  toggle_np "none without jobs"     1
  toggle_np "none for post-install" 1 --set 'jobs.s.command={a}' --set jobs.s.hook=post-install
  toggle_np "none for disabled job" 1 --set 'jobs.m.command={a}' --set jobs.m.hook=pre-install --set jobs.m.enabled=false

  # 1.5.0 C1: allowlisted extraPodSpec fields reach every workload; non-pod extraObjects render unchanged.
  ALLOWED_POD='{"dnsPolicy":"None","dnsConfig":{"nameservers":["10.0.0.2"]},"enableServiceLinks":false,"setHostnameAsFQDN":true,"readinessGates":[{"conditionType":"x/ready"}],"hostAliases":[{"ip":"10.0.0.9","hostnames":["h"]}]}'
  pod_fields='[.dnsPolicy, .dnsConfig.nameservers[0], .enableServiceLinks, .setHostnameAsFQDN, .readinessGates[0].conditionType, .hostAliases[0].ip] | join(",")'
  expect_render "extraPodSpec allowlist (deployment)" "select(.kind == \"Deployment\" and .metadata.name == \"demo\") | .spec.template.spec | $pod_fields" "None,10.0.0.2,false,true,x/ready,10.0.0.9" --set-json "extraPodSpec=$ALLOWED_POD"
  expect_render "extraPodSpec allowlist (worker)" "select(.metadata.name == \"demo-w\") | .spec.template.spec | $pod_fields" "None,10.0.0.2,false,true,x/ready,10.0.0.9" --set 'workers.w.command={a}' --set-json "workers.w.extraPodSpec=$ALLOWED_POD"
  expect_render "extraPodSpec allowlist (cronjob)" "select(.kind == \"CronJob\") | .spec.jobTemplate.spec.template.spec | $pod_fields" "None,10.0.0.2,false,true,x/ready,10.0.0.9" --set 'cronJobs.c.schedule=0 1 * * *' --set-json "cronJobs.c.extraPodSpec=$ALLOWED_POD"
  expect_render "extraObjects non-pod kinds" '[select(.metadata.name == "eo-a" or .metadata.name == "eo-b") | .kind] | sort | join(",")' "ConfigMap,NetworkPolicy" --set platform.egressException=true \
    --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"eo-a"}},"apiVersion: networking.k8s.io/v1\nkind: NetworkPolicy\nmetadata: {name: eo-b}\nspec: {podSelector: {}}"]'

  # 1.5.0 C2: requests present, the opt-out flag, and metrics that do not depend on requests still render an HPA.
  hpa_count='[select(.kind == "HorizontalPodAutoscaler")] | length'
  expect_render "HPA with cpu request"                 "$hpa_count" "1" --set autoscaling.enabled=true --set deployment.resources.requests.cpu=100m
  expect_render "HPA allowMissingRequests (main)"      "$hpa_count" "1" --set autoscaling.enabled=true --set autoscaling.allowMissingRequests=true
  expect_render "HPA allowMissingRequests (worker)"    "$hpa_count" "1" --set 'workers.w.command={a}' --set workers.w.autoscaling.enabled=true --set workers.w.autoscaling.maxReplicas=3 --set workers.w.autoscaling.allowMissingRequests=true
  expect_render "HPA flag not rendered"                'select(.kind == "HorizontalPodAutoscaler") | .spec | has("allowMissingRequests")' "false" --set autoscaling.enabled=true --set autoscaling.allowMissingRequests=true
  expect_render "HPA AverageValue needs no request"    "$hpa_count" "1" --set autoscaling.enabled=true --set-json 'autoscaling.metrics=[{"type":"Resource","resource":{"name":"cpu","target":{"type":"AverageValue","averageValue":"500m"}}}]'
  expect_render "HPA ContainerResource on a sidecar"   "$hpa_count" "1" --set autoscaling.enabled=true --set-json 'autoscaling.metrics=[{"type":"ContainerResource","containerResource":{"name":"cpu","container":"proxy","target":{"type":"Utilization","averageUtilization":70}}}]'
  expect_render "HPA External metric needs no request" "$hpa_count" "1" --set autoscaling.enabled=true --set-json 'autoscaling.metrics=[{"type":"External","external":{"metric":{"name":"queue"},"target":{"type":"AverageValue","averageValue":"30"}}}]'

  # 1.5.0 C3: what each port form renders to.
  ING=(--set service.enabled=true --set ingress.enabled=true --set 'ingress.hosts[0].host=a.example.com')
  ing_port='select(.kind == "Ingress") | .spec.rules[0].http.paths[0].backend.service.port | to_entries | .[0].key + "=" + (.[0].value | tostring)'
  expect_render "ingress port default (first name)"  "$ing_port" "name=http"   "${ING[@]}"
  expect_render "ingress port number"                "$ing_port" "number=80"   "${ING[@]}" --set 'ingress.hosts[0].paths[0].port=80'
  expect_render "ingress port digit string"          "$ing_port" "number=80"   "${ING[@]}" --set-string 'ingress.hosts[0].paths[0].port=80'
  expect_render "ingress port name"                  "$ing_port" "name=http"   "${ING[@]}" --set 'ingress.hosts[0].paths[0].port=http'
  expect_render "ingress other service: digit string" "$ing_port" "number=8080" "${ING[@]}" --set 'ingress.hosts[0].paths[0].service=other' --set-string 'ingress.hosts[0].paths[0].port=8080'
  expect_render "ingress other service: any name"    "$ing_port" "name=grpc"   "${ING[@]}" --set 'ingress.hosts[0].paths[0].service=other' --set 'ingress.hosts[0].paths[0].port=grpc'
  HR=(--api-versions gateway.networking.k8s.io/v1 --set service.enabled=true --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw')
  hr_port='select(.kind == "HTTPRoute") | .spec.rules[0].backendRefs[0].port | tag + "=" + tostring'
  expect_render "httproute default port"             "$hr_port" '!!int=80'     "${HR[@]}"
  expect_render "httproute digit string"             "$hr_port" '!!int=80'     "${HR[@]}" --set-json 'httpRoute.rules=[{"backendRefs":[{"name":"demo","port":"80"}]}]'
  expect_render "httproute other backend not checked" "$hr_port" '!!int=8080'  "${HR[@]}" --set-json 'httpRoute.rules=[{"backendRefs":[{"name":"other","port":8080}]}]'

  # 1.5.0 C4: a worker with its own image tag carries that version label (Deployment, Service, HPA, PDB); never in selectors.
  ver='.metadata.labels["app.kubernetes.io/version"]'
  expect_render "worker own tag -> version label"  "select(.metadata.name == \"demo-thumbnails\") | $ver" "0.9.3" "${EX17[@]}"
  expect_render "main keeps shared version label"  "select(.kind == \"Deployment\" and .metadata.name == \"demo\") | $ver" "2.1.0" "${EX17[@]}"
  expect_render "job keeps shared version label"   "select(.kind == \"Job\") | $ver" "2.1.0" "${EX17[@]}"
  WV=(--set 'workers.w.command={a}' --set-string 'workers.w.image.tag=v2.0.0+build/7' --set workers.w.service.enabled=true --set 'workers.w.service.ports[0].name=m' --set 'workers.w.service.ports[0].port=9'
      --set workers.w.autoscaling.enabled=true --set workers.w.autoscaling.maxReplicas=3 --set workers.w.resources.requests.cpu=1 --set workers.w.podDisruptionBudget.enabled=true)
  expect_render "worker objects share its version" "[select(.metadata.name == \"demo-w\") | .kind + \"=\" + $ver] | sort | join(\",\")" \
    "Deployment=v2.0.0_build_7,HorizontalPodAutoscaler=v2.0.0_build_7,PodDisruptionBudget=v2.0.0_build_7,Service=v2.0.0_build_7" "${WV[@]}"
  expect_render "worker version not in selectors"  '[select(.metadata.name == "demo-w") | (.spec.selector.matchLabels // .spec.selector // {}) | has("app.kubernetes.io/version")] | any' "false" "${WV[@]}"
  expect_render "worker without own tag: shared"   "select(.metadata.name == \"demo-w\") | $ver" "3.10" --set 'workers.w.command={a}'
  LONG_TAG="$(printf 'a%.0s' {1..70})-"
  expect_render "worker version label truncated"   "select(.metadata.name == \"demo-w\") | $ver | length" "63" --set 'workers.w.command={a}' --set-string "workers.w.image.tag=$LONG_TAG"

  # 1.5.0 C5: checksum/secret: no salt = the 1.4.1 hash (no rollout on upgrade); salt = another, deterministic hash.
  # The salt below is a test placeholder, never a real value.
  SALT=CHANGEME-placeholder-salt-0001
  SEC=(--set secret.enabled=true --set secret.stringData.PW=1234)
  sum='select(.kind == "Deployment") | .spec.template.metadata.annotations["checksum/secret"]'
  expect_render "checksum/secret without salt = 1.4.1" "$sum" "1fae666418180ef71cad259c892423b42b985f86021e9e353b0fca204c193b85" "${SEC[@]}"
  expect_render "checksum/secret with salt"            "$sum" "6a5a28e40c60648694c2d1c01c6afd10ff8b18a1590f7cf3ed6a3bc7fefb6bde" "${SEC[@]}" --set "platform.checksumSalt=$SALT"
  expect_render "checksum/config ignores the salt"     'select(.kind == "Deployment") | .spec.template.metadata.annotations["checksum/config"] == "'"$(helm template demo "$CHART_DIR" --set configMap.enabled=true | yq 'select(.kind == "Deployment") | .spec.template.metadata.annotations["checksum/config"]')"'"' "true" \
    --set configMap.enabled=true --set "platform.checksumSalt=$SALT"
  salted="$(helm template demo "$CHART_DIR" "${SEC[@]}" --set configMap.enabled=true --set 'workers.w.command={a}' --set 'jobs.j.command={a}' --set 'cronJobs.c.schedule=0 1 * * *' --set "platform.checksumSalt=$SALT" 2>&1)"
  if grep -q "$SALT" <<<"$salted"; then fail "checksumSalt never rendered"; else pass "checksumSalt never rendered"; fi
  if [[ "$(grep -c 'checksum/secret: 6a5a28e4' <<<"$salted")" == 4 ]]; then pass "salted checksum on every workload"; else fail "salted checksum on every workload"; fi

  # 1.5.0 C7 (behavior unchanged, now documented): a workload's podAntiAffinityPreset replaces the shared block whole.
  PRESET=(--set podAntiAffinityPreset.type=soft --set podAntiAffinityPreset.topologyKey=topology.kubernetes.io/zone --set 'workers.w.command={a}')
  expect_render "preset: shared block on main" 'select(.kind == "Deployment" and .metadata.name == "demo") | .spec.template.spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.topologyKey' "topology.kubernetes.io/zone" "${PRESET[@]}"
  expect_render "preset: worker block replaces whole" 'select(.metadata.name == "demo-w") | .spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey' "kubernetes.io/hostname" "${PRESET[@]}" --set workers.w.podAntiAffinityPreset.type=hard
  expect_render "preset: worker repeats topologyKey" 'select(.metadata.name == "demo-w") | .spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey' "topology.kubernetes.io/zone" "${PRESET[@]}" --set workers.w.podAntiAffinityPreset.type=hard --set workers.w.podAntiAffinityPreset.topologyKey=topology.kubernetes.io/zone

  # 2.0.0 C1: what each mode accepts.
  eo_kinds='[select(.metadata.name == "eo") | .kind] | sort | join(",")'
  APP_EO='extraObjects=[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"eo"}},{"apiVersion":"v1","kind":"Secret","metadata":{"name":"eo"}},{"apiVersion":"v1","kind":"Service","metadata":{"name":"eo","namespace":"demo"},"spec":{"ports":[{"port":80}]}},{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"eo"}},{"apiVersion":"v1","kind":"PersistentVolumeClaim","metadata":{"name":"eo"}},{"apiVersion":"networking.k8s.io/v1","kind":"NetworkPolicy","metadata":{"name":"eo"},"spec":{"podSelector":{}}},{"apiVersion":"external-secrets.io/v1","kind":"ExternalSecret","metadata":{"name":"eo"}},{"apiVersion":"external-secrets.io/v1","kind":"SecretStore","metadata":{"name":"eo"}}]'
  expect_render "app mode: allowlist renders" "$eo_kinds" "ConfigMap,ExternalSecret,NetworkPolicy,PersistentVolumeClaim,Secret,SecretStore,Service,ServiceAccount" -n demo --set platform.egressException=true --set-json "$APP_EO"
  INFRA_EO='extraObjects=[{"apiVersion":"v1","kind":"Namespace","metadata":{"name":"eo"}},{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"Role","metadata":{"name":"eo","namespace":"kube-system"}},{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"RoleBinding","metadata":{"name":"eo","namespace":"other"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"Role","name":"eo"}},{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"eo"}},{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"eo"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"eo"}},{"apiVersion":"admissionregistration.k8s.io/v1","kind":"ValidatingAdmissionPolicy","metadata":{"name":"eo"}},{"apiVersion":"admissionregistration.k8s.io/v1","kind":"ValidatingAdmissionPolicyBinding","metadata":{"name":"eo"}},{"apiVersion":"cert-manager.io/v1","kind":"ClusterIssuer","metadata":{"name":"eo"}},{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"eo","namespace":"other"}}]'
  expect_render "infra mode: platform kinds render" "$eo_kinds" "ClusterIssuer,ClusterRole,ClusterRoleBinding,ConfigMap,Namespace,Role,RoleBinding,ValidatingAdmissionPolicy,ValidatingAdmissionPolicyBinding" "${INFRA[@]}" --set-json "$INFRA_EO"
  expect_render "app mode: explicit mode=app" "$eo_kinds" "ConfigMap" --set platform.extraObjects.mode=app --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"eo"}}]'
  expect_render "mode flag never rendered" '[.. | select(tag == "!!str" and . == "infrastructure")] | length' "0" "${INFRA[@]}" --set-json "$INFRA_EO"

  # 2.0.0 P1: what still renders.
  svc_type='[select(.kind == "Service" and .metadata.name == "s") | (.spec.type // "ClusterIP") + "/" + (.spec.clusterIP // "-")] | join(",")'
  expect_render "extraObjects Service ClusterIP (app)"  "$svc_type" "ClusterIP/-"    --set-json "$(svc_eo '')"
  expect_render "extraObjects Service headless (app)"   "$svc_type" "ClusterIP/None" --set-json "$(svc_eo '"clusterIP":"None",')"
  expect_render "extraObjects Service NodePort (infra)" "$svc_type" "NodePort/-"     --set platform.extraObjects.mode=infrastructure --set-json "$(svc_eo '"type":"NodePort",')"
  expect_render "chart Service LoadBalancer unchanged"  'select(.kind == "Service") | .spec.type + "/" + (.spec | has("externalIPs") | tostring)' "LoadBalancer/false" --set service.enabled=true --set service.type=LoadBalancer

  # 2.0.0 P2: NOTES.txt (not part of the manifests) rendered through a copy of the chart: deprecations and the salt warning.
  notes_of() { # helm-args... -> rendered NOTES text
    local c="$OUT/notes-chart"
    if [[ ! -d "$c" ]]; then
      cp -R "$CHART_DIR" "$c"; cp "$CHART_DIR/templates/NOTES.txt" "$c/notes.txt"
      printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: notes-check}\ndata:\n  notes: {{ tpl (.Files.Get "notes.txt") . | quote }}\n' >"$c/templates/zz-notes-check.yaml"
    fi
    helm template demo "$c" --show-only templates/zz-notes-check.yaml "$@" 2>&1 | yq -r '.data.notes'
  }
  expect_notes() { # label pattern want(yes|no) helm-args...
    local label="$1" pattern="$2" want="$3" got=no; shift 3
    if notes_of "$@" | grep -q -- "$pattern"; then got=yes; fi
    if [[ "$got" == "$want" ]]; then pass "$label"; else fail "$label (pattern '$pattern' present=$got, want $want)"; fi
  }
  STORE='extraObjects=[{"apiVersion":"external-secrets.io/v1","kind":"SecretStore","metadata":{"name":"store"}}]'
  IRSA='extraObjects=[{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"sa","annotations":{"eks.amazonaws.com/role-arn":"arn:aws:iam::000000000000:role/CHANGEME"}}}]'
  expect_notes "NOTES: SecretStore deprecation (app)"        "DEPRECATED: extraObjects renders SecretStore store" yes --set-json "$STORE"
  expect_notes "NOTES: no SecretStore notice (infra mode)"   "DEPRECATED"                                        no  --set-json "$STORE" --set platform.extraObjects.mode=infrastructure
  expect_notes "NOTES: identity deprecation (IRSA)"          "ServiceAccount sa (eks.amazonaws.com/role-arn)"     yes --set-json "$IRSA"
  expect_notes "NOTES: identity deprecation (GKE)"           "ServiceAccount sa (iam.gke.io/gcp-service-account)" yes --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"sa","annotations":{"iam.gke.io/gcp-service-account":"x@y.iam.gserviceaccount.com"}}}]'
  expect_notes "NOTES: plain ServiceAccount, no notice"      "DEPRECATED"                                        no  --set-json 'extraObjects=[{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"sa"}}]'
  expect_notes "NOTES: salt warning without salt"            "platform.checksumSalt is not set"                  yes --set secret.enabled=true
  expect_notes "NOTES: no salt warning with salt"            "platform.checksumSalt is not set"                  no  --set secret.enabled=true --set platform.checksumSalt=CHANGEME-placeholder-salt-0001
  expect_render "NOTES never in the manifests"               '[select(.data.notes != null)] | length' "0" --set-json "$STORE"

  # Every optional resource renders only when its own switch is on (one object each, nothing else needed).
  toggle() { # label kind expected-count helm-args...
    local label="$1" kind="$2" want="$3"; shift 3
    expect_render "toggle $label" "[select(.kind == \"$kind\")] | length" "$want" "$@"
  }
  toggle "defaults: no Service"        Service                 0
  toggle "service on"                  Service                 1 --set service.enabled=true
  toggle "ingress on"                  Ingress                 1 --set service.enabled=true --set ingress.enabled=true --set 'ingress.hosts[0].host=a.example.com'
  toggle "httpRoute on"                HTTPRoute               1 --api-versions gateway.networking.k8s.io/v1 --set service.enabled=true --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw'
  toggle "networkPolicy on"            NetworkPolicy           1 --set networkPolicy.enabled=true
  toggle "serviceMonitor on"           ServiceMonitor          1 --api-versions monitoring.coreos.com/v1 --set service.enabled=true --set serviceMonitor.enabled=true
  toggle "configMap on"                ConfigMap               1 --set configMap.enabled=true
  toggle "secret on"                   Secret                  1 --set secret.enabled=true
  toggle "persistence on"              PersistentVolumeClaim   1 --set persistence.enabled=true
  toggle "persistence existingClaim"   PersistentVolumeClaim   0 --set persistence.enabled=true --set persistence.existingClaim=shared
  toggle "autoscaling on"              HorizontalPodAutoscaler 1 --set autoscaling.enabled=true --set deployment.resources.requests.cpu=100m
  toggle "pdb on"                      PodDisruptionBudget     1 --set podDisruptionBudget.enabled=true
  toggle "serviceAccount off"          ServiceAccount          0 --set serviceAccount.create=false
  toggle "rbac on"                     Role                    1 --set rbac.create=true --set 'rbac.rules[0].apiGroups[0]=' --set 'rbac.rules[0].resources[0]=pods' --set 'rbac.rules[0].verbs[0]=get'
  toggle "deployment off"              Deployment              0 --set deployment.enabled=false
  toggle "worker disabled"             Deployment              1 --set 'workers.w.command={a}' --set workers.w.enabled=false
  toggle "worker service off"          Service                 0 --set 'workers.w.command={a}'
  toggle "worker service on"           Service                 1 --set 'workers.w.command={a}' --set workers.w.service.enabled=true --set 'workers.w.service.ports[0].name=m' --set 'workers.w.service.ports[0].port=9090'

  # ---------------------------------------------------------------------------------------------------------------
  # 2.1.0 F-01: a container's own securityContext never changes container app or another container (the former
  # `ternary . (merge ...)` merged every init container/sidecar securityContext into the shared one).
  # ---------------------------------------------------------------------------------------------------------------
  APP_DEFAULT='{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"readOnlyRootFilesystem":true}'
  sc_of() { printf 'select(.kind == "%s") | .spec.template.spec.%s[] | select(.name == "%s") | .securityContext | @json' "$1" "$2" "$3"; }
  APP_SC="$(sc_of Deployment containers app)"
  OWN_INIT='{"name":"i1","image":"a:1","securityContext":{"runAsUser":0,"runAsNonRoot":false,"capabilities":{"add":["NET_ADMIN","NET_RAW"]}}}'
  OWN_SIDE='{"name":"s1","image":"a:1","securityContext":{"runAsUser":1337,"privileged":true,"allowPrivilegeEscalation":true,"readOnlyRootFilesystem":false,"seccompProfile":{"type":"Unconfined"}}}'
  expect_render "F-01 app only"                    "$APP_SC" "$APP_DEFAULT"
  expect_render "F-01 init only: app unchanged"    "$APP_SC" "$APP_DEFAULT" --set-json "extraInitContainers=[$OWN_INIT]"
  expect_render "F-01 init only: init keeps own"   "$(sc_of Deployment initContainers i1)" '{"capabilities":{"add":["NET_ADMIN","NET_RAW"]},"runAsNonRoot":false,"runAsUser":0}' --set-json "extraInitContainers=[$OWN_INIT]"
  expect_render "F-01 sidecar only: app unchanged" "$APP_SC" "$APP_DEFAULT" --set-json "extraContainers=[$OWN_SIDE]"
  expect_render "F-01 init + sidecar: app"         "$APP_SC" "$APP_DEFAULT" --set-json "extraInitContainers=[$OWN_INIT]" --set-json "extraContainers=[$OWN_SIDE]"
  expect_render "F-01 init + sidecar: inheriting sidecar gets app's" "$(sc_of Deployment containers s2)" "$APP_DEFAULT" \
    --set-json "extraInitContainers=[$OWN_INIT]" --set-json "extraContainers=[$OWN_SIDE,{\"name\":\"s2\",\"image\":\"a:1\"}]"
  expect_render "F-01 init + sidecar: inheriting init gets app's" "$(sc_of Deployment initContainers i2)" "$APP_DEFAULT" \
    --set-json "extraInitContainers=[$OWN_INIT,{\"name\":\"i2\",\"image\":\"a:1\"}]" --set-json "extraContainers=[$OWN_SIDE]"
  expect_render "F-01 multiple inits independent" "$(sc_of Deployment initContainers i3)" '{"runAsUser":7}' \
    --set-json "extraInitContainers=[$OWN_INIT,{\"name\":\"i3\",\"image\":\"a:1\",\"securityContext\":{\"runAsUser\":7}}]"
  expect_render "F-01 multiple sidecars independent" "$(sc_of Deployment containers s3)" '{"readOnlyRootFilesystem":true}' \
    --set-json "extraContainers=[$OWN_SIDE,{\"name\":\"s3\",\"image\":\"a:1\",\"securityContext\":{\"readOnlyRootFilesystem\":true}}]"
  # One key each: none of them may reach container app.
  for kv in 'capabilities:{"add":["SYS_ADMIN"]}' 'runAsUser:0' 'runAsNonRoot:false' 'readOnlyRootFilesystem:false' 'allowPrivilegeEscalation:true' 'seccompProfile:{"type":"Unconfined"}'; do
    k="${kv%%:*}"; v="${kv#*:}"
    expect_render "F-01 sidecar $k does not reach app" "$APP_SC" "$APP_DEFAULT" --set-json "extraContainers=[{\"name\":\"s\",\"image\":\"a:1\",\"securityContext\":{\"$k\":$v}}]"
    expect_render "F-01 init $k does not reach app"    "$APP_SC" "$APP_DEFAULT" --set-json "deployment.initContainers=[{\"name\":\"i\",\"image\":\"a:1\",\"securityContext\":{\"$k\":$v}}]"
  done
  expect_render "F-01 workload override still applies" "$APP_SC" '{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"readOnlyRootFilesystem":false}' \
    --set deployment.securityContext.readOnlyRootFilesystem=false --set-json "extraContainers=[$OWN_SIDE]"
  expect_render "F-01 worker app unchanged" "$(sc_of Deployment containers app) | select(. != null)" "$APP_DEFAULT $APP_DEFAULT" \
    --set 'workers.w.command={a}' --set-json "workers.w.sidecars=[$OWN_SIDE]"
  expect_render "F-01 job app unchanged" 'select(.kind == "Job") | .spec.template.spec.containers[] | select(.name == "app") | .securityContext | @json' "$APP_DEFAULT" \
    --set 'jobs.j.command={a}' --set-json "jobs.j.initContainers=[$OWN_INIT]"
  expect_render "F-01 cronjob app unchanged" 'select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.containers[] | select(.name == "app") | .securityContext | @json' "$APP_DEFAULT" \
    --set 'cronJobs.c.schedule=0 1 * * *' --set-json "extraInitContainers=[$OWN_INIT]"

  # 2.1.0 F-08: DNS only to the cluster DNS by default; egress rules need a destination unless explicitly allowed.
  expect_render "F-08 DNS rule targets kube-dns" 'select(.kind == "NetworkPolicy") | .spec.egress[0].to[0].podSelector.matchLabels["k8s-app"]' "kube-dns" --set networkPolicy.enabled=true
  expect_render "F-08 dnsTo [] = any destination (with explicit exception)" 'select(.kind == "NetworkPolicy") | .spec.egress[0] | has("to")' "false" --set networkPolicy.enabled=true --set networkPolicy.allowEgressToAnyDestination=true --set platform.egressException=true --set-json 'networkPolicy.dnsTo=[]'
  expect_render "R4 narrow IPv6 and IPv4-mapped blocks render" '[select(.kind == "NetworkPolicy") | .spec.egress[1].to[].ipBlock.cidr] | join(",")' "2001:db8::/32,::ffff:10.0.0.0/120" \
    --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"2001:db8::/32"}},{"ipBlock":{"cidr":"::ffff:10.0.0.0/120"}}]}]'
  expect_render "R5 tpl may read values" 'select(.kind == "ConfigMap" and .metadata.name == "demo-x") | .data.ns' "demo" \
    -n demo --set-json 'extraObjects=["apiVersion: v1\nkind: ConfigMap\nmetadata: {name: {{ .Release.Name }}-x}\ndata: {ns: {{ .Release.Namespace }}}"]'
  expect_render "R3 one /8 renders" 'select(.kind == "NetworkPolicy") | .spec.egress[1].to[0].ipBlock.cidr' "10.0.0.0/8" \
    --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"10.0.0.0/8"}}]}]'
  expect_render "R3-F1 multi-document item with a plain separator renders" '[select(.kind == "ConfigMap") | .metadata.name] | join(",")' "a,b" \
    --set-json 'extraObjects=["apiVersion: v1\nkind: ConfigMap\nmetadata: {name: a}\n---\napiVersion: v1\nkind: ConfigMap\nmetadata: {name: b}\ndata:\n  doc: |\n    title\n    ---\n    body"]'
  expect_render "R-05 narrow ipBlock renders" 'select(.kind == "NetworkPolicy") | .spec.egress[1].to[0].ipBlock.cidr' "10.0.0.0/8" \
    --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"10.0.0.0/8"}}]}]'
  expect_render "R-07 PDB 50% of 3 replicas renders" 'select(.kind == "PodDisruptionBudget") | .spec.minAvailable' "50%" \
    --set deployment.replicas=3 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=50%
  expect_render "R-07 PDB with 0 replicas renders" 'select(.kind == "PodDisruptionBudget") | .spec.minAvailable' "0" \
    --set deployment.replicas=0 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=0
  expect_render "R-08 tls entry without hosts covers every host" 'select(.kind == "Ingress") | .spec.tls[0].secretName' "x" \
    --set service.enabled=true --set ingress.enabled=true --set-json 'ingress.hosts=[{"host":"a.example.com"}]' --set-json 'ingress.tls=[{"secretName":"x"}]'
  expect_render "F-08 egress with to renders" 'select(.kind == "NetworkPolicy") | .spec.egress[1].to[0].ipBlock.cidr' "10.0.0.0/8" \
    --set networkPolicy.enabled=true --set-json 'networkPolicy.egress=[{"to":[{"ipBlock":{"cidr":"10.0.0.0/8"}}],"ports":[{"port":5432}]}]'
  expect_render "F-08 explicit any-destination exception" 'select(.kind == "NetworkPolicy") | .spec.egress | length' "2" \
    --set networkPolicy.enabled=true --set networkPolicy.allowEgressToAnyDestination=true --set platform.egressException=true --set-json 'networkPolicy.egress=[{"ports":[{"port":443}]}]'

  # 2.1.0 F-20: TLS covers every rule host.
  expect_render "F-20 wildcard tls host covers rule host" 'select(.kind == "Ingress") | .spec.rules[0].host' "a.example.com" \
    --set service.enabled=true --set ingress.enabled=true --set-json 'ingress.hosts=[{"host":"a.example.com"}]' --set-json 'ingress.tls=[{"hosts":["*.example.com"],"secretName":"w"}]'
  expect_render "F-20 no tls: plain host allowed" 'select(.kind == "Ingress") | .spec.rules[0].host' "a.example.com" \
    --set service.enabled=true --set ingress.enabled=true --set-json 'ingress.hosts=[{"host":"a.example.com"}]'

  # 2.1.0 F1 (fix-deploy-2.1): plain values become strings without exponent form. --set-json numbers are float64,
  # like numbers read from a values file (--set gives int64 and hid the defect).
  expect_render "F1 env numbers and booleans" 'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | .value' \
    "10485760 false 0.25 1234567.5 123456789012 8080 1000000 -2500000 1e6 true" \
    --set-json 'env={"BIG":10485760,"BOOL":false,"FLOAT":0.25,"MILLION":1000000,"HUGE":123456789012,"INT":8080,"FRAC":1234567.5,"NEG":-2500000,"QUOTED":"1e6","YES":true}'
  expect_render "F1 env empty and --set int" 'select(.kind == "Deployment") | [.spec.template.spec.containers[0].env[] | .value] | join("|")' "1000000|" \
    --set env.A=1000000 --set-json 'env.B=""'
  expect_render "F1 configMap data numbers" 'select(.kind == "ConfigMap") | .data | [.BIG, .BOOL, .FLOAT, .Q] | join(",")' "10485760,true,0.5,007" \
    --set configMap.enabled=true --set-json 'configMap.data={"BIG":10485760,"BOOL":true,"FLOAT":0.5,"Q":"007"}'
  expect_render "F1 secret stringData numbers" 'select(.kind == "Secret") | .stringData | [.PIN, .ON, .E] | join(",")' "12345678,true," \
    --set secret.enabled=true --set-json 'secret.stringData={"PIN":12345678,"ON":true,"E":""}'
  expect_render "F1 worker env number" 'select(.kind == "Deployment" and .metadata.name == "demo-w") | .spec.template.spec.containers[0].env[0].value' "2000000" \
    --set-json 'workers={"w":{"command":["a"],"env":{"N":2000000}}}'

  # 2.1.0 F2 (fix-deploy-2.1, DA-1): each workload spreads on its own pods.
  TSC='topologySpreadConstraints=[{"maxSkew":1,"topologyKey":"topology.kubernetes.io/zone","whenUnsatisfiable":"ScheduleAnyway"}]'
  WAB='workers={"a":{"command":["a"]},"b":{"command":["b"]}}'
  expect_render "F2 shared spread: own selector per workload" \
    'select(.kind == "Deployment") | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels."app.kubernetes.io/component"' \
    "main worker-a worker-b" --set-json "$TSC" --set-json "$WAB"
  expect_render "F2 shared spread: job own selector" \
    'select(.kind == "Job") | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels."app.kubernetes.io/component"' \
    "job-j" --set-json "$TSC" --set-json 'jobs={"j":{"command":["a"]}}'
  expect_render "F2 shared spread: cronjob own selector" \
    'select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels."app.kubernetes.io/component"' \
    "cronjob-c" --set-json "$TSC" --set-json 'cronJobs={"c":{"schedule":"0 1 * * *","command":["a"]}}'
  WLS='workers={"a":{"command":["a"],"topologySpreadConstraints":[{"maxSkew":1,"topologyKey":"kubernetes.io/hostname","whenUnsatisfiable":"ScheduleAnyway","labelSelector":{"matchLabels":{"tier":"x"}}}]},"b":{"command":["b"]}}'
  expect_render "F2 workload labelSelector stays on its workload" \
    'select(.kind == "Deployment") | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels | keys | join(",")' \
    "app.kubernetes.io/component,app.kubernetes.io/instance,app.kubernetes.io/name app.kubernetes.io/component,app.kubernetes.io/instance,app.kubernetes.io/name,tier app.kubernetes.io/component,app.kubernetes.io/instance,app.kubernetes.io/name" \
    --set-json "$TSC" --set-json "$WLS"
  expect_render "F2 workload labelSelector: components" \
    'select(.kind == "Deployment") | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels."app.kubernetes.io/component"' \
    "main worker-a worker-b" --set-json "$TSC" --set-json "$WLS"

  # 2.1.0 F3 (fix-deploy-2.1): the same fields render at their GA release, and before it with compatibility.allowBeforeGA.
  expect_render "F3 trafficDistribution on 1.33" 'select(.kind == "Service") | .spec.trafficDistribution' "PreferClose" --kube-version 1.33.0 --set service.enabled=true --set service.trafficDistribution=PreferClose
  expect_render "F3 trafficDistribution allowed on 1.30" 'select(.kind == "Service") | .spec.trafficDistribution' "PreferClose" --kube-version 1.30.0 --set service.enabled=true --set service.trafficDistribution=PreferClose --set 'compatibility.allowBeforeGA[0]=trafficDistribution'
  expect_render "F3 resizePolicy on 1.35" 'select(.kind == "Deployment") | .spec.template.spec.containers[0].resizePolicy[0].restartPolicy' "NotRequired" --kube-version 1.35.0 --set 'deployment.resizePolicy[0].resourceName=cpu' --set 'deployment.resizePolicy[0].restartPolicy=NotRequired'
  expect_render "F3 successPolicy on 1.33" 'select(.kind == "Job") | .spec.successPolicy.rules[0].succeededCount' "1" --kube-version 1.33.0 --set-json 'jobs={"j":{"command":["a"],"completionMode":"Indexed","completions":2,"parallelism":2,"successPolicy":{"rules":[{"succeededCount":1}]}}}'
  expect_render "F3 sleep 5 on 1.30 (beta, on by default)" 'select(.kind == "Deployment") | .spec.template.spec.containers[0].lifecycle.preStop.sleep.seconds' "5" --kube-version 1.30.0 --set deployment.lifecycle.preStop.sleep.seconds=5
  expect_render "F3 hpa tolerance on 1.37" 'select(.kind == "HorizontalPodAutoscaler") | .spec.behavior.scaleDown.tolerance' "0.1" --kube-version 1.37.0 --set deployment.resources.requests.cpu=100m --set autoscaling.enabled=true --set autoscaling.maxReplicas=3 --set autoscaling.behavior.scaleDown.tolerance=0.1
  expect_render "F3 stopSignal allowed" 'select(.kind == "Deployment") | .spec.template.spec.containers[0].lifecycle.stopSignal' "SIGUSR1" --kube-version 1.37.3 --set deployment.lifecycle.stopSignal=SIGUSR1 --set 'compatibility.allowBeforeGA[0]=stopSignal'
  # FU-13: a digest pins the image even when the tag says latest; a registry port is not a tag.
  expect_render "FU-13 latest + digest renders the digest" 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' \
    "registry.k8s.io/pause@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" \
    --set image.tag=latest --set image.digest=sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
  expect_render "FU-13 sidecar registry port + tag" 'select(.kind == "Deployment") | .spec.template.spec.containers[1].image' \
    "reg.example:5000/busybox:1.37.0" --set-json 'extraContainers=[{"name":"s","image":"reg.example:5000/busybox:1.37.0"}]'

  # 2.1.0 F-19: PDB floor.
  expect_render "F-19 PDB minAvailable below replicas" 'select(.kind == "PodDisruptionBudget") | .spec.minAvailable' "1" \
    --set deployment.replicas=2 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=1
  expect_render "F-19 PDB floor from HPA minReplicas" 'select(.kind == "PodDisruptionBudget") | .spec.minAvailable' "2" \
    --set deployment.resources.requests.cpu=100m --set autoscaling.enabled=true --set autoscaling.minReplicas=3 --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=2
  expect_render "F-19 explicit blocking PDB" 'select(.kind == "PodDisruptionBudget") | .spec.minAvailable' "1" \
    --set podDisruptionBudget.enabled=true --set podDisruptionBudget.minAvailable=1 --set podDisruptionBudget.allowBlockingDrain=true
else
  echo "SKIP render assertions (yq not installed)"
fi

# 4. Optional APIs render when the cluster serves them.
if helm template demo "$CHART_DIR" --api-versions monitoring.coreos.com/v1 --set service.enabled=true \
     --set serviceMonitor.enabled=true 2>"$OUT/err.log" | grep -q '^kind: ServiceMonitor'; then
  pass "servicemonitor with CRD"
else
  fail "servicemonitor with CRD"; cat "$OUT/err.log"
fi

# 5. Platform policies (FU-13): every example, rendered for every version above, passes policy/kyverno of k8s-platform
#    offline, as scripts/validate-repo.sh step policy runs it on consumer releases. Examples are what app teams copy, so
#    they must be deployable as written. The `default` render is not an app (no resources, no probe) and is skipped.
#    Needs kyverno >= 1.20 (CEL ValidatingPolicy; ci/templates/validate.yml). POLICY_DIR overrides the policy location.
POLICY_DIR="${POLICY_DIR:-$CHART_DIR/../../policy/kyverno}"
if command -v kyverno >/dev/null 2>&1 && [[ -d "$POLICY_DIR" ]]; then
  for v in "${VERSIONS[@]}"; do
    for f in "$CHART_DIR"/examples/*.yaml; do
      name="$(basename "$f" .yaml)"
      manifest="$OUT/$name-$v.yaml"
      [[ -s "$manifest" ]] || { fail "kyverno $name k8s-$v (no render)"; continue; }
      if out="$(kyverno apply "$POLICY_DIR" --resource "$manifest" 2>&1)"; then
        pass "kyverno $name k8s-$v ($(grep -E '^pass:' <<<"$out" | tr -s ' ' | sed 's/ *$//'))"
      else
        fail "kyverno $name k8s-$v"; grep -E 'failed|validation|^pass:' <<<"$out" | head -20
      fi
    done
  done
else
  echo "SKIP kyverno (not installed or no $POLICY_DIR: brew install kyverno; >= 1.20)"
fi

echo
if [[ $fails -gt 0 ]]; then echo "FAILED: $fails check(s)"; exit 1; fi
echo "ALL CHECKS PASSED"
