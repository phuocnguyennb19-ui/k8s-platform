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

{{- define "universal-app.version" -}}
{{- $tag := toString (.Values.image.tag | default "") -}}
{{- if $tag }}{{ regexReplaceAll "[^A-Za-z0-9._-]" $tag "_" | trunc 63 | trimAll "-._" }}{{ end -}}
{{- end -}}

{{/* dict: root, component, labels. Selector labels always win. */}}
{{- define "universal-app.labels" -}}
{{- $root := .root -}}
{{- $l := dict "helm.sh/chart" (printf "%s-%s" $root.Chart.Name $root.Chart.Version | replace "+" "_") "app.kubernetes.io/managed-by" $root.Release.Service -}}
{{- with include "universal-app.version" $root }}{{ $_ := set $l "app.kubernetes.io/version" . }}{{ end -}}
{{- $l = merge (include "universal-app.selectorLabels" . | fromYaml) $l (.labels | default dict) ($root.Values.commonLabels | default dict) -}}
{{- toYaml $l -}}
{{- end -}}

{{/* dict: root, name, component, labels, annotations */}}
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

{{/* dict: root, api, what. Fails when the target cluster does not serve the API. */}}
{{- define "universal-app.requireApi" -}}
{{- if not (.root.Capabilities.APIVersions.Has .api) -}}
{{- fail (printf "universal-app: %s needs API %s, which the target cluster does not serve (offline rendering: pass --api-versions %s)" .what .api .api) -}}
{{- end -}}
{{- end -}}

{{/* dict: image (merged image values), global */}}
{{- define "universal-app.image" -}}
{{- $img := .image -}}
{{- $registry := $img.registry | default (.global | default dict).imageRegistry -}}
{{- $repo := required "universal-app: image.repository is required" $img.repository -}}
{{- $ref := ternary (printf "%s/%s" $registry $repo) $repo (not (empty $registry)) -}}
{{- if $img.digest -}}
{{- printf "%s@%s" $ref $img.digest -}}
{{- else if $img.tag -}}
{{- printf "%s:%v" $ref $img.tag -}}
{{- else -}}
{{- fail (printf "universal-app: image %s needs a tag or a digest" $repo) -}}
{{- end -}}
{{- end -}}

{{/* JSON list of the Deployments that may carry an HPA/PDB: the main one and each enabled worker. */}}
{{- define "universal-app.deploymentTargets" -}}
{{- $items := list -}}
{{- if .Values.deployment.enabled -}}
{{- $items = append $items (dict "suffix" "" "component" "main" "kind" (.Values.deployment.kind | default "Deployment") "autoscaling" (.Values.autoscaling | default dict) "podDisruptionBudget" (.Values.podDisruptionBudget | default dict)) -}}
{{- end -}}
{{- range $key := keys ($.Values.workers | default dict) | sortAlpha -}}
{{- $w := get $.Values.workers $key | default dict -}}
{{- if dig "enabled" true $w -}}
{{- $items = append $items (dict "suffix" $key "component" (printf "worker-%s" $key) "kind" "Deployment" "autoscaling" ($w.autoscaling | default dict) "podDisruptionBudget" ($w.podDisruptionBudget | default dict)) -}}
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
{{- $img := merge (dict) ($w.image | default dict) $V.image -}}
{{- $env := merge (dict) ($w.env | default dict) ($V.env | default dict) -}}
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
{{- $containerSC := coalesce $w.securityContext $V.securityContext -}}
{{- $sidecarSrc := $w.sidecars | default list -}}
{{- if not .batch }}{{ $sidecarSrc = concat $sidecarSrc ($V.extraContainers | default list) }}{{ end -}}
{{- /* Init containers and sidecars without their own securityContext inherit the main container's,
       so the pod still meets the namespace's Pod Security level. */ -}}
{{- $inits := list -}}
{{- range concat ($V.extraInitContainers | default list) ($w.initContainers | default list) -}}
{{- $inits = append $inits (ternary . (merge (dict "securityContext" $containerSC) .) (or (hasKey . "securityContext") (empty $containerSC))) -}}
{{- end -}}
{{- $sidecars := list -}}
{{- range $sidecarSrc -}}
{{- $sidecars = append $sidecars (ternary . (merge (dict "securityContext" $containerSC) .) (or (hasKey . "securityContext") (empty $containerSC))) -}}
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
{{- /* Escape hatch for pod spec fields the chart does not model; a chart-managed field is refused so it never
       silently replaces what the chart renders (containers, volumes, security...). */ -}}
{{- $extraPod := merge (dict) ($w.extraPodSpec | default dict) ($V.extraPodSpec | default dict) -}}
{{- range $key := list "serviceAccountName" "automountServiceAccountToken" "imagePullSecrets" "securityContext" "priorityClassName" "terminationGracePeriodSeconds" "restartPolicy" "nodeSelector" "tolerations" "affinity" "topologySpreadConstraints" "initContainers" "containers" "volumes" -}}
{{- if hasKey $extraPod $key -}}
{{- fail (printf "universal-app: extraPodSpec.%s is managed by the chart; set it through its own value instead" $key) -}}
{{- end -}}
{{- end -}}
{{- $ann := merge (dict) ($w.podAnnotations | default dict) ($V.podAnnotations | default dict) -}}
{{- if $useCM }}{{ $_ := set $ann "checksum/config" (toYaml $V.configMap | sha256sum) }}{{ end -}}
{{- if $useSecret }}{{ $_ := set $ann "checksum/secret" (toYaml $V.secret | sha256sum) }}{{ end -}}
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
  {{- with coalesce $w.podSecurityContext $V.podSecurityContext }}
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
  {{- with coalesce $w.topologySpreadConstraints $V.topologySpreadConstraints }}
  topologySpreadConstraints:
    {{- range . }}
    - {{ toYaml (merge (dict) . (dict "labelSelector" (dict "matchLabels" $sel))) | nindent 6 | trim }}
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
          value: {{ toString $value | quote }}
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
  {{- include "universal-app.metadata" (dict "root" $root "name" $name "component" .component "labels" $w.labels "annotations" $w.annotations) | nindent 2 }}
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
dict: root, svc (service values), name, component
--------------------------------------------------------------------------- */}}
{{- define "universal-app.service" -}}
{{- $svc := .svc -}}
{{- if not $svc.ports }}{{ fail (printf "universal-app: Service %s needs at least one port (ports)" .name) }}{{ end -}}
apiVersion: v1
kind: Service
metadata:
  {{- include "universal-app.metadata" (dict "root" .root "name" .name "component" .component "labels" $svc.labels "annotations" $svc.annotations) | nindent 2 }}
spec:
  type: {{ $svc.type | default "ClusterIP" }}
  {{- with include "universal-app.pick" (dict "from" $svc "keys" (list "clusterIP" "loadBalancerClass" "loadBalancerSourceRanges" "externalTrafficPolicy" "internalTrafficPolicy" "sessionAffinity" "sessionAffinityConfig" "publishNotReadyAddresses" "externalIPs" "ipFamilyPolicy" "ipFamilies" "trafficDistribution")) }}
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
{{- with include "universal-app.pick" (dict "from" .w "keys" (list "backoffLimit" "activeDeadlineSeconds" "ttlSecondsAfterFinished" "completions" "parallelism" "completionMode" "podFailurePolicy" "podReplacementPolicy" "backoffLimitPerIndex" "maxFailedIndexes" "successPolicy")) }}
{{- . }}
{{ end -}}
template:
  {{- include "universal-app.podTemplate" (dict "root" .root "w" .w "component" .component "batch" true "chartConfig" .chartConfig "serviceAccountName" .serviceAccountName) | nindent 2 }}
{{- end -}}
