{{/* ---------------------------------------------------------------------------
Names
--------------------------------------------------------------------------- */}}

{{- define "universal-app.name" -}}
{{- default .Release.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "universal-app.fullname" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "universal-app.namespace" -}}
{{- default .Release.Namespace .Values.namespaceOverride -}}
{{- end -}}

{{/* <fullname> or <fullname>-<suffix>; fails instead of truncating so two items never collide. */}}
{{- define "universal-app.resourceName" -}}
{{- $base := include "universal-app.fullname" .root -}}
{{- $name := ternary $base (printf "%s-%s" $base .suffix) (empty .suffix) -}}
{{- $max := int (.max | default 63) -}}
{{- if gt (len $name) $max -}}
{{- fail (printf "universal-app: name %q has %d characters, the limit for this object is %d; shorten the release name, fullnameOverride or the item key" $name (len $name) $max) -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{- define "universal-app.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "universal-app.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
Labels and metadata
--------------------------------------------------------------------------- */}}

{{/* dict: root, component (optional) */}}
{{- define "universal-app.selectorLabels" -}}
{{- $l := dict "app.kubernetes.io/name" (include "universal-app.name" .root) "app.kubernetes.io/instance" .root.Release.Name -}}
{{- with .component }}{{ $_ := set $l "app.kubernetes.io/component" (. | trunc 63 | trimSuffix "-") }}{{ end -}}
{{- toYaml $l -}}
{{- end -}}

{{/* Image tag -> label value: invalid characters to "_", at most 63 characters, alphanumeric at both ends. */}}
{{- define "universal-app.versionLabel" -}}
{{- $tag := toString (. | default "") -}}
{{- if $tag }}{{ regexReplaceAll "[^A-Za-z0-9._-]" $tag "_" | trunc 63 | trimAll "-._" }}{{ end -}}
{{- end -}}

{{- define "universal-app.version" -}}
{{- include "universal-app.versionLabel" .Values.image.tag -}}
{{- end -}}

{{/* Version label of a worker that runs its own image tag (workers.<key>.image.tag); "" = the shared one. Not in any
     selector, so it may differ per worker. */}}
{{- define "universal-app.workerVersion" -}}
{{- include "universal-app.versionLabel" (dig "image" "tag" "" (. | default dict)) -}}
{{- end -}}

{{/* dict: root, component, labels, version (optional: a worker's own image tag). Selector labels always win. */}}
{{- define "universal-app.labels" -}}
{{- $root := .root -}}
{{- $l := dict "helm.sh/chart" (printf "%s-%s" $root.Chart.Name $root.Chart.Version | replace "+" "_") "app.kubernetes.io/managed-by" $root.Release.Service -}}
{{- with .version | default (include "universal-app.version" $root) }}{{ $_ := set $l "app.kubernetes.io/version" . }}{{ end -}}
{{- $l = merge (include "universal-app.selectorLabels" . | fromYaml) $l (.labels | default dict) ($root.Values.commonLabels | default dict) -}}
{{- toYaml $l -}}
{{- end -}}

{{/* dict: root, name, component, labels, annotations, version (optional) */}}
{{- define "universal-app.metadata" -}}
{{- $root := .root -}}
name: {{ .name }}
namespace: {{ include "universal-app.namespace" $root }}
labels:
  {{- include "universal-app.labels" . | nindent 2 }}
{{- with merge (dict) (.annotations | default dict) ($root.Values.commonAnnotations | default dict) }}
annotations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/* ---------------------------------------------------------------------------
Utilities
--------------------------------------------------------------------------- */}}

{{/* dict: from (map), keys (list). YAML of the keys that are set (null and "" are unset). */}}
{{- define "universal-app.pick" -}}
{{- $out := dict -}}
{{- range $key := .keys -}}
{{- $v := get $.from $key -}}
{{- if not (or (kindIs "invalid" $v) (and (kindIs "string" $v) (empty $v))) -}}
{{- $_ := set $out $key $v -}}
{{- end -}}
{{- end -}}
{{- if $out }}{{ toYaml $out }}{{ end -}}
{{- end -}}

{{/* dict: v (value), where (value path, for errors). The text of a plain value (env, configMap.data, secret.stringData),
     so authors need not quote numbers or booleans. Helm reads numbers from values files as float64, and toString prints
     those from 1e6 upwards in exponent form (10485760 -> "1.048576e+07"); toJson prints them in full. A float64 cannot
     carry an integer beyond 2^53 exactly and the value is already rounded when the chart sees it, so those fail, as do
     numbers JSON still prints in exponent form (below 1e-6). */}}
{{- define "universal-app.str" -}}
{{- $v := .v -}}
{{- if kindIs "string" $v -}}
{{- $v -}}
{{- else if kindIs "bool" $v -}}
{{- toString $v -}}
{{- else if kindIs "float64" $v -}}
{{- if or (ge $v 9007199254740992.0) (le $v -9007199254740992.0) -}}
{{- fail (printf "universal-app: %s is the number %v, larger than a values file can carry exactly (2^53); quote it so it stays a string" .where $v) -}}
{{- end -}}
{{- $s := toJson $v -}}
{{- if regexMatch "[eE]" $s }}{{ fail (printf "universal-app: %s is the number %s, which has no plain decimal form; quote it so it stays a string" .where $s) }}{{ end -}}
{{- $s -}}
{{- else if or (kindIs "int" $v) (kindIs "int64" $v) (kindIs "uint64" $v) (kindIs "int32" $v) -}}
{{- toString $v -}}
{{- else -}}
{{- fail (printf "universal-app: %s must be a string, number or boolean (got %s)" .where (kindOf $v)) -}}
{{- end -}}
{{- end -}}

{{/* dict: root, api, what. Fails when the target cluster does not serve the API. Used for CRD-backed APIs only: the
     built-in APIs the chart renders (apps/v1, batch/v1, autoscaling/v2, policy/v1, networking.k8s.io/v1) are GA on every
     Kubernetes the chart supports (kubeVersion >= 1.30). */}}
{{- define "universal-app.requireApi" -}}
{{- if not (.root.Capabilities.APIVersions.Has .api) -}}
{{- fail (printf "universal-app: %s needs API %s, which the target cluster does not serve (offline rendering: pass --api-versions %s)" .what .api .api) -}}
{{- end -}}
{{- end -}}

{{/* dict: root, id, field (value path), ga ("" = not GA in any release the chart knows). A field whose feature gate is
     off by default on some Kubernetes the chart supports (>= 1.30) renders only when the target is at or above the
     release where the field is GA: an API server without the gate drops the field silently, so the manifest would not be
     what the cluster runs (F3). compatibility.allowBeforeGA lists the ids allowed anyway, for clusters that enable the
     gate themselves. Version table: docs/CHART.md "Fields that need a newer Kubernetes". */}}
{{- define "universal-app.requireGA" -}}
{{- $allow := dig "allowBeforeGA" list (.root.Values.compatibility | default dict) -}}
{{- if not (has .id $allow) -}}
{{- $have := .root.Capabilities.KubeVersion.Version -}}
{{- if not .ga -}}
{{- fail (printf "universal-app: %s needs a Kubernetes release where it is GA, and no release up to 1.37 has it GA (the feature is alpha/beta; target %s). If the cluster enables the feature gate, add %q to compatibility.allowBeforeGA" .field $have .id) -}}
{{- else if not (semverCompare (printf ">=%s-0" .ga) $have) -}}
{{- fail (printf "universal-app: %s needs Kubernetes >= %s (GA there; an older API server drops it silently unless its feature gate is on), but the target is %s. Render for the cluster's real version (helm --kube-version, helmfile kubeVersion) or, if the cluster enables the feature gate, add %q to compatibility.allowBeforeGA" .field .ga $have .id) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* dict: spec (merged extraPodSpec), where (workload). extraPodSpec is an allowlist: a pod field that changes node
     placement, host access, identity or the runtime (nodeName, hostNetwork, serviceAccount, runtimeClassName...) never
     reaches a pod through it, including fields Kubernetes adds later. A field the chart renders points to its own value. */}}
{{- define "universal-app.checkExtraPodSpec" -}}
{{- $allowed := list "dnsConfig" "dnsPolicy" "enableServiceLinks" "hostAliases" "readinessGates" "setHostnameAsFQDN" -}}
{{- $managed := dict
  "serviceAccountName" "serviceAccount.name or <workload>.serviceAccountName"
  "serviceAccount" "serviceAccount.name or <workload>.serviceAccountName"
  "automountServiceAccountToken" "serviceAccount.automountServiceAccountToken or <workload>.automountServiceAccountToken"
  "imagePullSecrets" "imagePullSecrets or global.imagePullSecrets"
  "securityContext" "podSecurityContext or <workload>.podSecurityContext"
  "priorityClassName" "priorityClassName or <workload>.priorityClassName"
  "terminationGracePeriodSeconds" "<workload>.terminationGracePeriodSeconds"
  "restartPolicy" "jobs.<key>.restartPolicy or cronJobs.<key>.restartPolicy"
  "nodeSelector" "nodeSelector or <workload>.nodeSelector"
  "tolerations" "tolerations or <workload>.tolerations"
  "affinity" "affinity, podAntiAffinityPreset or their <workload> keys"
  "topologySpreadConstraints" "topologySpreadConstraints or <workload>.topologySpreadConstraints"
  "initContainers" "extraInitContainers or <workload>.initContainers"
  "containers" "extraContainers or <workload>.sidecars"
  "volumes" "volumes, extraVolumes or <workload>.volumes" -}}
{{- range $key := keys .spec | sortAlpha -}}
{{- if hasKey $managed $key -}}
{{- fail (printf "universal-app: extraPodSpec.%s is managed by the chart; set it through its own value instead (%s)" $key (get $managed $key)) -}}
{{- else if not (has $key $allowed) -}}
{{- fail (printf "universal-app: extraPodSpec.%s is not allowed in %s; extraPodSpec accepts only %s (fields that change node placement, host access, identity or the container runtime are not exposed)" $key $.where (join ", " $allowed)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* JSON list of the objects extraObjects renders (after tpl; List items flattened). Read by NOTES.txt only, so the
     deprecation notices there never change the manifests; templates/extra-objects.yaml does its own checks. */}}
{{- define "universal-app.extraObjectsJson" -}}
{{- $objs := list -}}
{{- range $item := .Values.extraObjects -}}
{{- $raw := ternary $item (toYaml $item) (kindIs "string" $item) -}}
{{- if and (contains "{{" $raw) (regexMatch "\\blookup\\b" $raw) }}{{ fail "universal-app: an extraObjects item uses lookup in a template; extraObjects may not read the cluster (lookup)" }}{{ end -}}
{{- $before := toJson (dict "values" $.Values "release" $.Release) -}}
{{- $rendered := tpl (ternary $item (toYaml $item) (kindIs "string" $item)) $ -}}
{{- if ne $before (toJson (dict "values" $.Values "release" $.Release)) }}{{ fail "universal-app: an extraObjects item modifies .Values or .Release while it is rendered by tpl; extraObjects may read values, never change them" }}{{ end -}}
{{- range $doc := regexSplit "(?m)^---[ \t]*$" $rendered -1 -}}
{{- $obj := fromYaml $doc -}}
{{- if and $obj (not (hasKey $obj "Error")) -}}
{{- if eq (toString $obj.kind) "List" }}{{ $objs = concat $objs ($obj.items | default list) }}{{ else }}{{ $objs = append $objs $obj }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $objs -}}
{{- end -}}

{{/* dict: image (raw container image string), where. Init containers and sidecars are raw containers, so their image is
     a string. It needs a digest, or a tag that is not latest; the tag is looked for in the last path segment only, so a
     registry port (reg.example:5000/app) is not taken for a tag. Same rule as policy/kyverno require-pinned-images. */}}
{{- define "universal-app.pinnedRawImage" -}}
{{- $img := trim (toString (.image | default "")) -}}
{{- if and $img (not (contains "@" $img)) -}}
{{- $last := last (splitList "/" $img) -}}
{{- if not (contains ":" $last) }}{{ fail (printf "universal-app: %s: image %q has no tag; pin a version tag or a digest (no tag means latest)" .where $img) }}{{ end -}}
{{- if eq (lower (last (splitList ":" $last))) "latest" }}{{ fail (printf "universal-app: %s: image %q uses tag latest; pin a version tag or a digest" .where $img) }}{{ end -}}
{{- end -}}
{{- end -}}

{{/* dict: image (merged image values), global */}}
{{- define "universal-app.image" -}}
{{- $img := .image -}}
{{- $registry := $img.registry | default (.global | default dict).imageRegistry -}}
{{- $repo := required "universal-app: image.repository is required" $img.repository -}}
{{- $ref := ternary (printf "%s/%s" $registry $repo) $repo (not (empty $registry)) -}}
{{- /* A digest pins the image whatever the tag says. Without one, `latest` (any case) moves under the workload and a
       blank tag pulls latest: both fail here, at render time, instead of at admission (require-pinned-images). */ -}}
{{- $tag := trim (toString ($img.tag | default "")) -}}
{{- if $img.digest -}}
{{- printf "%s@%s" $ref $img.digest -}}
{{- else if eq (lower $tag) "latest" -}}
{{- fail (printf "universal-app: image %s uses tag %q; pin a version tag or set image.digest (latest is never pinned)" $repo $tag) -}}
{{- else if $tag -}}
{{- printf "%s:%v" $ref $img.tag -}}
{{- else -}}
{{- fail (printf "universal-app: image %s needs a tag or a digest" $repo) -}}
{{- end -}}
{{- end -}}

{{/* JSON list of the Deployments that may carry an HPA/PDB: the main one and each enabled worker. */}}
{{- define "universal-app.deploymentTargets" -}}
{{- $items := list -}}
{{- if .Values.deployment.enabled -}}
{{- $items = append $items (dict "suffix" "" "component" "main" "values" "deployment" "kind" (.Values.deployment.kind | default "Deployment") "autoscaling" (.Values.autoscaling | default dict) "podDisruptionBudget" (.Values.podDisruptionBudget | default dict) "requests" (dig "resources" "requests" dict .Values.deployment) "replicas" (ternary 1 .Values.deployment.replicas (kindIs "invalid" .Values.deployment.replicas))) -}}
{{- end -}}
{{- range $key := keys ($.Values.workers | default dict) | sortAlpha -}}
{{- $w := get $.Values.workers $key | default dict -}}
{{- if dig "enabled" true $w -}}
{{- $items = append $items (dict "suffix" $key "component" (printf "worker-%s" $key) "values" (printf "workers.%s" $key) "kind" "Deployment" "autoscaling" ($w.autoscaling | default dict) "podDisruptionBudget" ($w.podDisruptionBudget | default dict) "requests" (dig "resources" "requests" dict $w) "version" (include "universal-app.workerVersion" $w) "replicas" (ternary 1 $w.replicas (kindIs "invalid" $w.replicas))) -}}
{{- end -}}
{{- end -}}
{{- toJson $items -}}
{{- end -}}

{{/* ---------------------------------------------------------------------------
Pod template, shared by every workload.
dict: root, w (workload values), component, main (mounts persistence),
      batch (Job pod), chartConfig (reference the chart's ConfigMap/Secret),
      serviceAccountName (optional default)
--------------------------------------------------------------------------- */}}
{{- define "universal-app.podTemplate" -}}
{{- $root := .root -}}
{{- $V := $root.Values -}}
{{- $w := .w -}}
{{- $fullname := include "universal-app.fullname" $root -}}
{{- $sel := include "universal-app.selectorLabels" (dict "root" $root "component" .component) | fromYaml -}}
{{- $useCM := and .chartConfig $V.configMap.enabled -}}
{{- $useSecret := and .chartConfig $V.secret.enabled -}}
{{- $useData := and .main $V.persistence.enabled -}}
{{- $wImg := $w.image | default dict -}}
{{- $img := merge (dict) $wImg $V.image -}}
{{- /* A workload that names its own tag or repository runs another image: the shared digest must not pin it (F2). */ -}}
{{- if and (or $wImg.tag $wImg.repository) (not $wImg.digest) }}{{ $_ := set $img "digest" "" }}{{ end -}}
{{- /* env and securityContexts: key-by-key overlay, the workload's key replacing the shared one whole (a deep merge
       could mix two valueFrom sources, and could not turn a shared `true` into `false`). A null key removes it (F3/F4).
       null is a removal, never a value: in the shared env, or for a key the shared env lacks, it fails instead of
       rendering "<nil>" or vanishing silently (the schema rejects the first case too; this guard also holds under
       --skip-schema-validation). */ -}}
{{- range $k, $v := ($V.env | default dict) }}{{ if kindIs "invalid" $v }}{{ fail (printf "universal-app: env.%s is null: set a value (\"\" for an empty one) or remove the key; null only drops a shared key inside a workload env" $k) }}{{ end }}{{ end -}}
{{- $env := deepCopy ($V.env | default dict) -}}
{{- range $k, $v := ($w.env | default dict) -}}
{{- if kindIs "invalid" $v -}}
{{- if not (hasKey $env $k) }}{{ fail (printf "universal-app: env.%s is null in %s but the shared env has no %s to drop: remove the key or give it a value" $k ($.component | default "the pod") $k) }}{{ end -}}
{{- $_ := unset $env $k -}}
{{- else }}{{ $_ := set $env $k $v }}{{ end -}}
{{- end -}}
{{- $extraEnv := concat ($V.extraEnv | default list) ($w.extraEnv | default list) -}}
{{- $envFrom := concat ($V.envFrom | default list) ($V.extraEnvFrom | default list) ($w.envFrom | default list) -}}
{{- $mounts := concat ($V.volumeMounts | default list) ($V.extraVolumeMounts | default list) ($w.volumeMounts | default list) -}}
{{- $volumes := concat ($V.volumes | default list) ($V.extraVolumes | default list) ($w.volumes | default list) -}}
{{- if $useCM -}}
{{- if $V.configMap.asEnv }}{{ $envFrom = append $envFrom (dict "configMapRef" (dict "name" $fullname)) }}{{ end -}}
{{- if $V.configMap.mountPath -}}
{{- $mounts = append $mounts (dict "name" "chart-config" "mountPath" $V.configMap.mountPath "readOnly" true) -}}
{{- $volumes = append $volumes (dict "name" "chart-config" "configMap" (dict "name" $fullname)) -}}
{{- end -}}
{{- end -}}
{{- if $useSecret -}}
{{- if $V.secret.asEnv }}{{ $envFrom = append $envFrom (dict "secretRef" (dict "name" $fullname)) }}{{ end -}}
{{- if $V.secret.mountPath -}}
{{- $mounts = append $mounts (dict "name" "chart-secret" "mountPath" $V.secret.mountPath "readOnly" true) -}}
{{- $volumes = append $volumes (dict "name" "chart-secret" "secret" (dict "secretName" $fullname)) -}}
{{- end -}}
{{- end -}}
{{- $devices := $w.volumeDevices | default list -}}
{{- if $useData -}}
{{- /* A Block-mode claim is a raw device: the kubelet refuses it as a volumeMount. */ -}}
{{- if eq (toString $V.persistence.volumeMode) "Block" -}}
{{- if $V.persistence.subPath }}{{ fail "universal-app: persistence.subPath cannot be used with persistence.volumeMode: Block" }}{{ end -}}
{{- $devices = append $devices (dict "name" "chart-data" "devicePath" $V.persistence.mountPath) -}}
{{- else -}}
{{- $m := dict "name" "chart-data" "mountPath" $V.persistence.mountPath -}}
{{- with $V.persistence.subPath }}{{ $_ := set $m "subPath" . }}{{ end -}}
{{- $mounts = append $mounts $m -}}
{{- end -}}
{{- $volumes = append $volumes (dict "name" "chart-data" "persistentVolumeClaim" (dict "claimName" (default $fullname $V.persistence.existingClaim))) -}}
{{- end -}}
{{- $containerSC := deepCopy ($V.securityContext | default dict) -}}
{{- range $k, $v := ($w.securityContext | default dict) }}{{ if kindIs "invalid" $v }}{{ $_ := unset $containerSC $k }}{{ else }}{{ $_ := set $containerSC $k $v }}{{ end }}{{ end -}}
{{- $podSC := deepCopy ($V.podSecurityContext | default dict) -}}
{{- range $k, $v := ($w.podSecurityContext | default dict) }}{{ if kindIs "invalid" $v }}{{ $_ := unset $podSC $k }}{{ else }}{{ $_ := set $podSC $k $v }}{{ end }}{{ end -}}
{{- /* Fields that need a newer Kubernetes than the chart minimum (F3, universal-app.requireGA). */ -}}
{{- $at := .component | default "the pod" -}}
{{- if $w.resizePolicy }}{{ include "universal-app.requireGA" (dict "root" $root "id" "resizePolicy" "field" (printf "resizePolicy (%s)" $at) "ga" "1.35.0") }}{{ end -}}
{{- if get $podSC "supplementalGroupsPolicy" }}{{ include "universal-app.requireGA" (dict "root" $root "id" "supplementalGroupsPolicy" "field" (printf "podSecurityContext.supplementalGroupsPolicy (%s)" $at) "ga" "") }}{{ end -}}
{{- if get $podSC "seLinuxChangePolicy" }}{{ include "universal-app.requireGA" (dict "root" $root "id" "seLinuxChangePolicy" "field" (printf "podSecurityContext.seLinuxChangePolicy (%s)" $at) "ga" "1.36.0") }}{{ end -}}
{{- with $w.lifecycle -}}
{{- if .stopSignal }}{{ include "universal-app.requireGA" (dict "root" $root "id" "stopSignal" "field" (printf "lifecycle.stopSignal (%s)" $at) "ga" "") }}{{ end -}}
{{- range $hook := list "postStart" "preStop" -}}
{{- $secs := dig $hook "sleep" "seconds" nil $w.lifecycle -}}
{{- if and (not (kindIs "invalid" $secs)) (eq (toString $secs) "0") }}{{ include "universal-app.requireGA" (dict "root" $root "id" "sleepZero" "field" (printf "lifecycle.%s.sleep.seconds: 0 (%s)" $hook $at) "ga" "1.34.0") }}{{ end -}}
{{- end -}}
{{- end -}}
{{- /* Shared extraInitContainers / extraContainers reach every workload unless it opts out (inheritExtraContainers: false). */ -}}
{{- $inherit := ternary true $w.inheritExtraContainers (kindIs "invalid" $w.inheritExtraContainers) -}}
{{- $sidecarSrc := $w.sidecars | default list -}}
{{- if and $inherit (not .batch) }}{{ $sidecarSrc = concat $sidecarSrc ($V.extraContainers | default list) }}{{ end -}}
{{- $initSrc := $w.initContainers | default list -}}
{{- if $inherit }}{{ $initSrc = concat ($V.extraInitContainers | default list) $initSrc }}{{ end -}}
{{- /* Init containers and sidecars without their own securityContext inherit a COPY of the main container's, so the
       pod still meets the namespace's Pod Security level. Never merge into $containerSC: it is rendered for container
       app afterwards, and a container's own securityContext must not leak into it (F-01, 2.1.0: the former
       `ternary . (merge ...)` evaluated merge for every container, which deep-merged its keys into $containerSC). */ -}}
{{- $inits := list -}}
{{- range $initSrc -}}
{{- $c := deepCopy . -}}
{{- if and (not (hasKey $c "securityContext")) (not (empty $containerSC)) }}{{ $_ := set $c "securityContext" (deepCopy $containerSC) }}{{ end -}}
{{- $inits = append $inits $c -}}
{{- end -}}
{{- $sidecars := list -}}
{{- range $sidecarSrc -}}
{{- $c := deepCopy . -}}
{{- if and (not (hasKey $c "securityContext")) (not (empty $containerSC)) }}{{ $_ := set $c "securityContext" (deepCopy $containerSC) }}{{ end -}}
{{- $sidecars = append $sidecars $c -}}
{{- end -}}
{{- /* The API server rejects a pod whose containers share a name; say which workload and name instead. */ -}}
{{- $names := list "app" -}}
{{- range concat $inits $sidecars -}}
{{- $n := required (printf "universal-app: every init container and sidecar of %s needs a name" ($.component | default "the pod")) .name -}}
{{- if has $n $names }}{{ fail (printf "universal-app: container name %q is used twice in %s (shared extraInitContainers/extraContainers + the workload's own; set inheritExtraContainers: false or rename)" $n ($.component | default "the pod")) }}{{ end -}}
{{- include "universal-app.pinnedRawImage" (dict "image" .image "where" (printf "workload %s, container %s" ($.component | default "main") $n)) -}}
{{- $names = append $names $n -}}
{{- end -}}
{{- $sa := coalesce $w.serviceAccountName .serviceAccountName (include "universal-app.serviceAccountName" $root) -}}
{{- $affinity := deepCopy (coalesce $w.affinity $V.affinity | default dict) -}}
{{- $preset := coalesce $w.podAntiAffinityPreset $V.podAntiAffinityPreset | default dict -}}
{{- $presetType := toString (get $preset "type") -}}
{{- /* Spread replicas of long-running workloads; Job pods are short-lived and skipped. */ -}}
{{- if and (not .batch) $presetType (not (hasKey $affinity "podAntiAffinity")) -}}
{{- $term := dict "labelSelector" (dict "matchLabels" $sel) "topologyKey" (get $preset "topologyKey" | default "kubernetes.io/hostname") -}}
{{- if eq $presetType "soft" -}}
{{- $_ := set $affinity "podAntiAffinity" (dict "preferredDuringSchedulingIgnoredDuringExecution" (list (dict "weight" (int (get $preset "weight" | default 100)) "podAffinityTerm" $term))) -}}
{{- else if eq $presetType "hard" -}}
{{- $_ := set $affinity "podAntiAffinity" (dict "requiredDuringSchedulingIgnoredDuringExecution" (list $term)) -}}
{{- else -}}
{{- fail (printf "universal-app: podAntiAffinityPreset.type must be \"\", soft or hard (got %q)" $presetType) -}}
{{- end -}}
{{- end -}}
{{- $extraPod := merge (dict) ($w.extraPodSpec | default dict) ($V.extraPodSpec | default dict) -}}
{{- include "universal-app.checkExtraPodSpec" (dict "spec" $extraPod "where" (.component | default "the pod")) -}}
{{- /* hostPath gives the pod the node's filesystem; no workload of this chart may mount one (Kyverno also denies it). */ -}}
{{- range $volumes -}}
{{- if hasKey . "hostPath" }}{{ fail (printf "universal-app: volume %q of %s is a hostPath volume, which the chart does not allow (node filesystem access); use persistence, a volumeClaimTemplate, emptyDir, configMap, secret or a projected volume" (.name | default "") ($.component | default "the pod")) }}{{ end -}}
{{- end -}}
{{- $ann := merge (dict) ($w.podAnnotations | default dict) ($V.podAnnotations | default dict) -}}
{{- if $useCM }}{{ $_ := set $ann "checksum/config" (toYaml $V.configMap | sha256sum) }}{{ end -}}
{{- /* Unsalted, the annotation is a hash of the Secret values that anyone allowed to read pods can test guesses
       against. platform.checksumSalt (never rendered) prefixes the hashed text; without it the 1.4.1 hash is kept so
       upgrading the chart does not roll pods. */ -}}
{{- if $useSecret }}{{ $_ := set $ann "checksum/secret" (printf "%s%s" (dig "checksumSalt" "" ($V.platform | default dict)) (toYaml $V.secret) | sha256sum) }}{{ end -}}
metadata:
  labels:
    {{- toYaml (merge (dict) $sel ($w.podLabels | default dict) ($V.podLabels | default dict) ($V.commonLabels | default dict)) | nindent 4 }}
  {{- with $ann }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  serviceAccountName: {{ $sa }}
  {{- /* A workload may opt in or out of the API token on its own (null: follow serviceAccount). */}}
  automountServiceAccountToken: {{ ternary ($V.serviceAccount.automountServiceAccountToken | default false) $w.automountServiceAccountToken (kindIs "invalid" $w.automountServiceAccountToken) }}
  {{- with concat ($V.global.imagePullSecrets | default list) ($V.imagePullSecrets | default list) }}
  imagePullSecrets:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $podSC }}
  securityContext:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with coalesce $w.priorityClassName $V.priorityClassName }}
  priorityClassName: {{ . }}
  {{- end }}
  {{- if not (kindIs "invalid" $w.terminationGracePeriodSeconds) }}
  terminationGracePeriodSeconds: {{ $w.terminationGracePeriodSeconds }}
  {{- end }}
  {{- if .batch }}
  restartPolicy: {{ $w.restartPolicy | default "Never" }}
  {{- end }}
  {{- range $key := list "nodeSelector" "tolerations" }}
  {{- with coalesce (get $w $key) (get $V $key) }}
  {{ $key }}:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- end }}
  {{- with $affinity }}
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- /* Every workload (main, workers, jobs, cron jobs) inherits the shared constraints and gets its OWN pod selector
         added; a labelSelector there would make every workload spread on the same pods, so it is refused. Each item is
         deep-copied before the merge: merge writes into the maps it is given, and a shared item used to keep the first
         workload's selector for the next ones (DA-1). */}}
  {{- range $i, $c := ($V.topologySpreadConstraints | default list) }}
  {{- if and (kindIs "map" $c) (hasKey $c "labelSelector") }}
  {{- fail (printf "universal-app: topologySpreadConstraints[%d].labelSelector is set in the shared topologySpreadConstraints, which every workload inherits; the chart adds each workload's own pod selector there. Remove labelSelector, or set it in <workload>.topologySpreadConstraints (deployment, workers.<key>, jobs.<key>, cronJobs.<key>) for the workload it is meant for" $i) }}
  {{- end }}
  {{- end }}
  {{- with coalesce $w.topologySpreadConstraints $V.topologySpreadConstraints }}
  topologySpreadConstraints:
    {{- range . }}
    - {{ toYaml (merge (dict) (deepCopy .) (dict "labelSelector" (dict "matchLabels" (deepCopy $sel)))) | nindent 6 | trim }}
    {{- end }}
  {{- end }}
  {{- with $inits }}
  initContainers:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  containers:
    - name: app
      image: {{ include "universal-app.image" (dict "image" $img "global" $V.global) | quote }}
      {{- with $img.pullPolicy }}
      imagePullPolicy: {{ . }}
      {{- end }}
      {{- range $key := list "command" "args" }}
      {{- with get $w $key }}
      {{ $key }}:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- end }}
      {{- with $w.workingDir }}
      workingDir: {{ . | quote }}
      {{- end }}
      {{- with $w.ports }}
      ports:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if or $env $extraEnv }}
      env:
        {{- range $name := keys $env | sortAlpha }}
        {{- $value := get $env $name }}
        - name: {{ $name | quote }}
          {{- if kindIs "map" $value }}
          {{- toYaml $value | nindent 10 }}
          {{- else }}
          value: {{ include "universal-app.str" (dict "v" $value "where" (printf "env.%s" $name)) | quote }}
          {{- end }}
        {{- end }}
        {{- with $extraEnv }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      {{- end }}
      {{- with $envFrom }}
      envFrom:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- range $key := list "terminationMessagePath" "terminationMessagePolicy" }}
      {{- with get $w $key }}
      {{ $key }}: {{ . | quote }}
      {{- end }}
      {{- end }}
      {{- range $key := list "resources" "resizePolicy" "livenessProbe" "readinessProbe" "startupProbe" "lifecycle" }}
      {{- with get $w $key }}
      {{ $key }}:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- end }}
      {{- with $containerSC }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $mounts }}
      volumeMounts:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $devices }}
      volumeDevices:
        {{- toYaml . | nindent 8 }}
      {{- end }}
    {{- with $sidecars }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- with $volumes }}
  volumes:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $extraPod }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
{{- end -}}

{{/* ---------------------------------------------------------------------------
Long-running workload, shared by the main workload and workers.
dict: root, w, suffix, component, autoscaling, main, kind (Deployment | StatefulSet | DaemonSet; workers: Deployment)
--------------------------------------------------------------------------- */}}
{{- define "universal-app.deployment" -}}
{{- $root := .root -}}
{{- $w := .w -}}
{{- $kind := .kind | default "Deployment" -}}
{{- if not (has $kind (list "Deployment" "StatefulSet" "DaemonSet")) -}}
{{- fail (printf "universal-app: deployment.kind %q is not supported (Deployment | StatefulSet | DaemonSet)" $kind) -}}
{{- end -}}
{{- /* StatefulSet pods carry controller-revision-hash = <name>-<hash>, so the name must stay <= 52. */ -}}
{{- $name := include "universal-app.resourceName" (dict "root" $root "suffix" .suffix "max" (ternary 52 63 (eq $kind "StatefulSet"))) -}}
{{- /* Fields another kind would silently drop. Empty values stay allowed so layered values files can unset them. */ -}}
{{- if ne $kind "StatefulSet" -}}
{{- range $k := list "serviceName" "podManagementPolicy" "persistentVolumeClaimRetentionPolicy" "volumeClaimTemplates" "ordinals" -}}
{{- if get $w $k }}{{ fail (printf "universal-app: deployment.%s needs deployment.kind: StatefulSet (got %s)" $k $kind) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- if and (ne $kind "Deployment") (not (kindIs "invalid" $w.progressDeadlineSeconds)) -}}
{{- fail (printf "universal-app: deployment.progressDeadlineSeconds needs deployment.kind: Deployment (got %s)" $kind) -}}
{{- end -}}
{{- $strategy := deepCopy ($w.strategy | default dict) -}}
{{- $stype := toString (get $strategy "type") -}}
{{- $allowed := ternary (list "RollingUpdate" "Recreate") (list "RollingUpdate" "OnDelete") (eq $kind "Deployment") -}}
{{- if and $stype (not (has $stype $allowed)) -}}
{{- fail (printf "universal-app: strategy.type %s is not valid for a %s (allowed: %s)" $stype $kind (join ", " $allowed)) -}}
{{- end -}}
{{- /* Deep-merged value layers may leave rollingUpdate under Recreate/OnDelete, or Deployment-only fields under a
       StatefulSet/DaemonSet; keep only the fields the target kind accepts. */ -}}
{{- if or (eq $stype "Recreate") (eq $stype "OnDelete") }}{{ $_ := unset $strategy "rollingUpdate" }}{{ end -}}
{{- if hasKey $strategy "rollingUpdate" -}}
{{- $ru := get $strategy "rollingUpdate" | default dict -}}
{{- if eq $kind "StatefulSet" }}{{ $ru = pick $ru "partition" }}{{ end -}}
{{- if eq $kind "DaemonSet" -}}
{{- $ru = pick $ru "maxSurge" "maxUnavailable" -}}
{{- /* A DaemonSet accepts maxSurge only while maxUnavailable is 0. */ -}}
{{- if and (hasKey $ru "maxUnavailable") (not (has (toString (get $ru "maxUnavailable")) (list "0" "0%"))) }}{{ $ru = omit $ru "maxSurge" }}{{ end -}}
{{- end -}}
{{- if $ru }}{{ $_ := set $strategy "rollingUpdate" $ru }}{{ else }}{{ $_ := unset $strategy "rollingUpdate" }}{{ end -}}
{{- end -}}
{{- $specKeys := list "revisionHistoryLimit" "minReadySeconds" -}}
{{- if eq $kind "Deployment" }}{{ $specKeys = append $specKeys "progressDeadlineSeconds" }}{{ end -}}
{{- if eq $kind "StatefulSet" }}{{ $specKeys = concat $specKeys (list "podManagementPolicy" "persistentVolumeClaimRetentionPolicy" "ordinals") }}{{ end -}}
apiVersion: apps/v1
kind: {{ $kind }}
metadata:
  {{- include "universal-app.metadata" (dict "root" $root "name" $name "component" .component "labels" $w.labels "annotations" $w.annotations "version" (ternary (include "universal-app.workerVersion" $w) "" (not (empty .suffix)))) | nindent 2 }}
spec:
  {{- if and (ne $kind "DaemonSet") (not (dig "enabled" false (.autoscaling | default dict))) }}
  replicas: {{ ternary 1 $w.replicas (kindIs "invalid" $w.replicas) }}
  {{- end }}
  {{- if eq $kind "StatefulSet" }}
  serviceName: {{ $w.serviceName | default (printf "%s-headless" $name) }}
  {{- end }}
  {{- with include "universal-app.pick" (dict "from" $w "keys" $specKeys) }}
  {{- . | nindent 2 }}
  {{- end }}
  {{- with $strategy }}
  {{ ternary "strategy" "updateStrategy" (eq $kind "Deployment") }}:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "universal-app.selectorLabels" (dict "root" $root "component" .component) | nindent 6 }}
  template:
    {{- include "universal-app.podTemplate" (dict "root" $root "w" $w "component" .component "main" .main "chartConfig" true) | nindent 4 }}
  {{- if eq $kind "StatefulSet" }}
  {{- with $w.volumeClaimTemplates }}
  volumeClaimTemplates:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- end }}
{{- end -}}

{{/* ---------------------------------------------------------------------------
Service selecting one workload's pods; shared by the main Service and worker Services.
dict: root, svc (service values), name, component, version (optional)
--------------------------------------------------------------------------- */}}
{{- define "universal-app.service" -}}
{{- $svc := .svc -}}
{{- if not $svc.ports }}{{ fail (printf "universal-app: Service %s needs at least one port (ports)" .name) }}{{ end -}}
{{- /* CVE-2020-8554: whoever creates a Service with externalIPs can intercept traffic to those IPs inside the cluster. */ -}}
{{- with $svc.trafficDistribution -}}
{{- $ga := ternary "1.35.0" "1.33.0" (has (toString .) (list "PreferSameZone" "PreferSameNode")) -}}
{{- include "universal-app.requireGA" (dict "root" $.root "id" "trafficDistribution" "field" (printf "Service %s spec.trafficDistribution: %s" $.name (toString .)) "ga" $ga) -}}
{{- end -}}
{{- if $svc.externalIPs }}{{ fail (printf "universal-app: Service %s sets externalIPs, which the chart refuses (CVE-2020-8554: it intercepts traffic to those IPs cluster-wide); expose it with type LoadBalancer, ingress or httpRoute" .name) }}{{ end -}}
apiVersion: v1
kind: Service
metadata:
  {{- include "universal-app.metadata" (dict "root" .root "name" .name "component" .component "labels" $svc.labels "annotations" $svc.annotations "version" .version) | nindent 2 }}
spec:
  type: {{ $svc.type | default "ClusterIP" }}
  {{- with include "universal-app.pick" (dict "from" $svc "keys" (list "clusterIP" "loadBalancerClass" "loadBalancerSourceRanges" "externalTrafficPolicy" "internalTrafficPolicy" "sessionAffinity" "sessionAffinityConfig" "publishNotReadyAddresses" "ipFamilyPolicy" "ipFamilies" "trafficDistribution")) }}
  {{- . | nindent 2 }}
  {{- end }}
  ports:
    {{- range $svc.ports }}
    - name: {{ required "universal-app: every service.ports item needs a name" .name }}
      port: {{ required "universal-app: every service.ports item needs a port" .port }}
      targetPort: {{ .targetPort | default .name }}
      protocol: {{ .protocol | default "TCP" }}
      {{- with .nodePort }}
      nodePort: {{ . }}
      {{- end }}
      {{- with .appProtocol }}
      appProtocol: {{ . }}
      {{- end }}
    {{- end }}
  selector:
    {{- include "universal-app.selectorLabels" (dict "root" .root "component" .component) | nindent 4 }}
{{- end -}}

{{/* ---------------------------------------------------------------------------
Job spec, shared by Jobs and CronJobs.
dict: root, w, component, chartConfig, serviceAccountName
--------------------------------------------------------------------------- */}}
{{- define "universal-app.jobSpec" -}}
{{- if .w.successPolicy }}{{ include "universal-app.requireGA" (dict "root" .root "id" "successPolicy" "field" (printf "successPolicy (%s)" (.component | default "the job")) "ga" "1.33.0") }}{{ end -}}
{{- with include "universal-app.pick" (dict "from" .w "keys" (list "backoffLimit" "activeDeadlineSeconds" "ttlSecondsAfterFinished" "completions" "parallelism" "completionMode" "podFailurePolicy" "podReplacementPolicy" "backoffLimitPerIndex" "maxFailedIndexes" "successPolicy")) }}
{{- . }}
{{ end -}}
template:
  {{- include "universal-app.podTemplate" (dict "root" .root "w" .w "component" .component "batch" true "chartConfig" .chartConfig "serviceAccountName" .serviceAccountName) | nindent 2 }}
{{- end -}}
