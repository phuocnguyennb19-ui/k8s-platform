# universal-app

One Helm chart deploys any in-house application on any CNCF-conformant Kubernetes cluster, with Helm CLI, Helmfile, Argo CD or Flux. A developer supplies the chart version and a `values.yaml`, and never edits a template.

| Item | Value |
|---|---|
| Chart name | `universal-app` |
| Chart version | `1.4.0` (SemVer) |
| Kubernetes | `>=1.30` (2.0.0) |
| Distribution | OCI artifact, e.g. `oci://$ECR_REGISTRY/helm-charts/universal-app` |
| Values validation | `values.schema.json` (JSON Schema draft-07) |

## Architecture and design principles

The chart turns one values file into the Kubernetes objects of one application.

```mermaid 
flowchart LR
  V["values.yaml<br/>(app + env + platform)"] --> S{values.schema.json}
  S -->|valid| T[templates + _helpers.tpl]
  C[".Capabilities<br/>(cluster APIs, version)"] --> T
  T --> M["Deployment, workers, CronJobs, Jobs,<br/>Service, Ingress, HPA, PDB, ..."]
  H[Helm / Helmfile / Argo CD / Flux] -->|renders| T
```

The tool only renders the chart; templates check cluster APIs through `.Capabilities`.

- **One chart, one source of truth.** No chart per environment, per cloud or per tool.
- **Values only.** Ingress class, StorageClass, cloud annotations (IRSA, load balancer), domains and secrets live in values. The chart hardcodes none of them.
- **Off by default.** The default render is one Deployment and its ServiceAccount. Every other resource has an `enabled` flag.
- **Shared helpers.** The main Deployment, workers, CronJobs and Jobs share one pod template (`universal-app.podTemplate`), so a feature added once works for every workload.
- **Secure defaults.** Pods run non-root with seccomp `RuntimeDefault`, a read-only root filesystem and all capabilities dropped. They do not mount a ServiceAccount token. This meets Pod Security Standard `restricted`.
- **Fail early.** The schema rejects unknown keys and wrong types. Templates fail with a message naming the key, for example `universal-app: cronJobs.cleanup.schedule is required`.

## Repository structure

```text
universal-app/
├── Chart.yaml
├── values.yaml              # every key, with defaults and comments
├── values.schema.json       # validation run by helm lint/template/install
├── README.md
├── examples/                # one values file per validation scenario (not packaged)
├── tests/validate.sh        # offline validation (not packaged)
└── templates/
    ├── _helpers.tpl         # names, labels, image, pod template, Deployment and Job specs
    ├── deployment.yaml      # main workload: Deployment, StatefulSet or DaemonSet
    ├── worker.yaml          # one Deployment per workers.<key>
    ├── cronjob.yaml         # one CronJob per cronJobs.<key>
    ├── job.yaml             # one Job per jobs.<key>
    ├── service.yaml
    ├── ingress.yaml
    ├── httproute.yaml       # Gateway API HTTPRoute
    ├── networkpolicy.yaml
    ├── configmap.yaml
    ├── secret.yaml
    ├── pvc.yaml
    ├── hpa.yaml             # main Deployment and workers
    ├── pdb.yaml             # main Deployment and workers
    ├── serviceaccount.yaml  # ServiceAccount, optional Role/RoleBinding
    ├── servicemonitor.yaml  # Prometheus Operator ServiceMonitor
    └── extra-objects.yaml
```

## Values reference

`values.yaml` is the complete reference: every key has a comment and a default. The tables below group the keys the way readers look them up. Object names use `<fullname>`, which is the release name or `fullnameOverride`.

### Inheritance between workloads

`deployment`, `workers.<key>`, `cronJobs.<key>` and `jobs.<key>` all read the shared pod keys at the top level. Each kind of key merges differently:

| Kind of key | Rule | Keys |
|---|---|---|
| Objects and scalars | The workload's non-empty value wins over the shared one | `image.*`, `podSecurityContext`, `securityContext`, `nodeSelector`, `affinity`, `podAntiAffinityPreset`, `tolerations`, `topologySpreadConstraints`, `priorityClassName`, `serviceAccountName` |
| Lists | Shared entries first, then the workload's | `extraEnv`, `envFrom` (+ `extraEnvFrom`), `volumes`, `volumeMounts`, `initContainers` (after `extraInitContainers`) |
| `env`, `extraPodSpec` maps | Merged key by key; the workload's key wins | `env`, `extraPodSpec` |
| Per-workload only | Not shared | `command`, `args`, `workingDir`, `ports`, `volumeDevices`, `resources`, probes, `lifecycle`, `sidecars`, `terminationGracePeriodSeconds`, `podAnnotations`, `podLabels` (merged over the shared ones) |

Init containers and sidecars without a `securityContext` inherit the main container's. A workload item without `enabled` is enabled.

**`resources` and probes are never inherited.** `deployment.resources` and `deployment.*Probe` apply to the main
Deployment only: every worker, Job and CronJob (and every sidecar) declares its own `resources`, and every long-running
workload (main Deployment/StatefulSet/DaemonSet, each worker) its own `readinessProbe`. The platform policy
`require-resources-and-probes` (k8s-platform `policy/kyverno`) refuses a workload whose containers lack
`resources.requests.cpu`, `resources.requests.memory` and `resources.limits.memory`, or a Deployment/StatefulSet/DaemonSet
whose `app` container has no `readinessProbe`. Jobs and CronJobs need no probe (they run to completion). The examples
show the pattern; each one passes `policy/kyverno` (`tests/validate.sh` step 5).

`podAntiAffinityPreset` is replaced as a whole block, never merged key by key: a workload that sets its own preset keeps
none of the shared `topologyKey` or `weight`, and the missing keys fall back to the chart defaults
(`kubernetes.io/hostname`, `100`). Repeat every key the workload needs:

```yaml
podAntiAffinityPreset:            # shared: soft, spread across zones
  type: soft
  topologyKey: topology.kubernetes.io/zone
workers:
  consumer:
    podAntiAffinityPreset:        # whole block: without topologyKey this worker would spread by hostname
      type: hard
      topologyKey: topology.kubernetes.io/zone
```

### Naming and metadata

| Key | Type | Default | Purpose |
|---|---|---|---|
| `nameOverride` | string | `""` | Value of `app.kubernetes.io/name` (default: release name). Changing it on a live release changes the selector. |
| `fullnameOverride` | string | `""` | Base name of every object (default: release name). |
| `namespaceOverride` | string | `""` | Namespace of every object (default: `-n`). |
| `commonLabels` | map | `{}` | Labels on every object and pod. Cannot override selector labels. |
| `commonAnnotations` | map | `{}` | Annotations on every object (pods: `podAnnotations`). |

### Image and shared pod settings

| Key | Type | Default | Purpose |
|---|---|---|---|
| `global.imageRegistry` | string | `""` | Registry prefixed to images with an empty `image.registry`. |
| `global.imagePullSecrets`, `imagePullSecrets` | list of `{name}` | `[]` | Pull secrets for every pod. |
| `image.registry` | string | `""` | Registry for this image. |
| `image.repository` | string | `registry.k8s.io/pause` | Placeholder so `helm lint .` passes without values. Every app sets its own. |
| `image.tag` | string | `"3.10"` | Required unless `digest` is set. `latest` (any case) and a blank tag fail unless `digest` is set. |
| `image.digest` | string | `""` | `sha256:...`. Wins over `tag`. |
| `image.pullPolicy` | enum | `IfNotPresent` | `IfNotPresent`, `Always`, `Never`. |
| `podSecurityContext` | object | non-root `10001`, seccomp `RuntimeDefault` | Pod securityContext. |
| `securityContext` | object | no privilege escalation, read-only root fs, drop `ALL` | Main container securityContext. |
| `env` | map | `{}` | `KEY: value` or `KEY: {valueFrom: ...}`, rendered sorted by name. Numbers and booleans become strings in full decimal form (`10485760`, never `1.048576e+07`); no quotes needed. An integer beyond 2^53 fails (a values file cannot carry it exactly): quote it. |
| `extraEnv` | list | `[]` | Raw env entries after `env`. |
| `envFrom`, `extraEnvFrom` | list | `[]` | Raw `envFrom` sources. |
| `volumes`, `extraVolumes` | list | `[]` | Raw pod volumes. A `hostPath` volume fails the render, in these lists and in every `<workload>.volumes`. |
| `volumeMounts`, `extraVolumeMounts` | list | `[]` | Raw mounts on the main container. |
| `extraInitContainers` | list | `[]` | Init containers on every pod. |
| `extraContainers` | list | `[]` | Sidecars on Deployment and worker pods only. A sidecar would keep a Job from completing. |
| `podAnnotations`, `podLabels` | map | `{}` | Metadata on every pod. |
| `nodeSelector`, `affinity`, `tolerations` | object/list | empty | Scheduling for every pod. |
| `podAntiAffinityPreset.type` | enum | `""` | `soft` or `hard` anti-affinity between replicas of each Deployment and worker; Jobs skipped. Ignored when `affinity.podAntiAffinity` is set. A workload's own preset replaces the shared block whole (see [Inheritance](#inheritance-between-workloads)). |
| `podAntiAffinityPreset.topologyKey`, `weight` | string, int | `kubernetes.io/hostname`, `100` | Spread domain and `soft` weight. |
| `topologySpreadConstraints` | list | `[]` | Every workload gets its own pod selector as `labelSelector`. A `labelSelector` here fails the render (2.1.0): set it in `<workload>.topologySpreadConstraints`, where it stays on that workload (its own selector labels are added to it). |
| `priorityClassName` | string | `""` | PriorityClass for every pod. |
| `extraPodSpec` | object | `{}` | Allowlist of pod spec fields the chart does not model: `dnsConfig`, `dnsPolicy`, `enableServiceLinks`, `hostAliases`, `readinessGates`, `setHostnameAsFQDN`. Added to every pod; a workload's own `extraPodSpec` merges over it. Any other field fails the render: a field the chart renders (`containers`, `volumes`, `securityContext`, `affinity`, `serviceAccount`...) names the value to use instead; fields that change node placement, host access, identity or the runtime (`nodeName`, `schedulerName`, `hostNetwork`, `hostPID`, `hostIPC`, `hostUsers`, `runtimeClassName`, `shareProcessNamespace`, `ephemeralContainers`, `preemptionPolicy`, `os`, `overhead`, `resourceClaims`, `schedulingGates`...) are not exposed. See [extraPodSpec allowlist](#extrapodspec-allowlist). |

### Workloads

| Key | Type | Default | Purpose |
|---|---|---|---|
| `deployment.enabled` | bool | `true` | Main workload `<fullname>`. `service` selects its pods. |
| `deployment.kind` | enum | `Deployment` | `Deployment`, `StatefulSet` (name ≤ 52 characters) or `DaemonSet` (no replicas, no autoscaling). Workers are always Deployments. |
| `deployment.replicas` | int | `1` | Ignored when `autoscaling.enabled` and for a DaemonSet. |
| `deployment.serviceName`, `podManagementPolicy`, `persistentVolumeClaimRetentionPolicy`, `volumeClaimTemplates` | string, enum, object, list | unset | StatefulSet only; set on another kind, rendering fails. Empty `serviceName`: the chart renders the headless Service `<fullname>-headless`. |
| `deployment.revisionHistoryLimit`, `minReadySeconds`, `progressDeadlineSeconds` | int | `10`, null, null | Deployment spec fields; null leaves the Kubernetes default. |
| `deployment.strategy` | object | RollingUpdate, `maxSurge: 25%`, `maxUnavailable: 0` | Deployment `strategy` (RollingUpdate, Recreate), or `updateStrategy` of a StatefulSet/DaemonSet (RollingUpdate, OnDelete); another type fails. `Recreate`/`OnDelete` drop `rollingUpdate`; fields the kind does not accept are dropped (StatefulSet keeps `partition`; DaemonSet keeps `maxSurge` only while `maxUnavailable` is 0). |
| `deployment.ports` | list | `http` → `8080/TCP` | Container ports; `service.ports[].targetPort` refers to their names. |
| `deployment.command`, `args` | list | `[]` | Override ENTRYPOINT and CMD. |
| `deployment.workingDir` | string | `""` | Container working directory (empty: image WORKDIR). |
| `deployment.volumeDevices` | list | `[]` | Raw block devices (`[{name, devicePath}]`), e.g. a Block-mode volumeClaimTemplate. |
| `deployment.resources` | object | `{}` | `requests`, `limits`, `claims` (other keys are rejected). Recommended: CPU and memory requests, memory limit. |
| `deployment.resizePolicy` | list | `[]` | In-place resize policy `[{resourceName, restartPolicy}]`. |
| `deployment.livenessProbe`, `readinessProbe`, `startupProbe` | object | `{}` | One handler (`exec`, `httpGet`, `tcpSocket`, `grpc`) plus timing fields; unknown keys are rejected. |
| `deployment.lifecycle` | object | `{}` | `postStart`, `preStop`, `stopSignal`. |
| `deployment.terminationMessagePolicy`, `terminationMessagePath` | string | `""` | Container termination message (empty: Kubernetes default). |
| `deployment.automountServiceAccountToken` | bool or null | `null` | Token for this workload's pods only; null follows `serviceAccount.automountServiceAccountToken`. |
| `deployment.ordinals.start` | int | unset | StatefulSet first ordinal (K8s >= 1.31). |
| `deployment.initContainers`, `sidecars` | list | `[]` | Containers for this workload only. |
| `deployment.annotations`, `labels` | map | `{}` | Metadata on the Deployment object. |
| `workers.<key>` | map | `{}` | Deployment `<fullname>-<key>`. Accepts every `deployment` key plus `autoscaling`, `podDisruptionBudget` and `service` (same shape as the top-level `service`; renders Service `<fullname>-<key>` selecting only that worker). |
| `cronJobs.<key>` | map | `{}` | CronJob `<fullname>-<key>` (name ≤ 52 characters). `schedule` is required. Also: `timeZone`, `concurrencyPolicy` (default `Forbid`), `suspend`, `successfulJobsHistoryLimit`, `failedJobsHistoryLimit`, `startingDeadlineSeconds` and the Job fields. |
| `jobs.<key>` | map | `{}` | Job `<fullname>-<key>`. Fields: `hook`, `hookWeight`, `hookDeletePolicy` (default `before-hook-creation,hook-succeeded`), `backoffLimit`, `activeDeadlineSeconds`, `ttlSecondsAfterFinished`, `completions`, `parallelism`, `completionMode`, `podFailurePolicy`, `podReplacementPolicy`, `backoffLimitPerIndex`, `maxFailedIndexes`, `successPolicy` (each needs a Kubernetes version that serves it), `restartPolicy` (default `Never`). |

Keys of `workers`, `cronJobs` and `jobs` must be lowercase DNS labels of at most 40 characters.

### Networking

| Key | Type | Default | Purpose |
|---|---|---|---|
| `service.enabled` | bool | `false` | Service `<fullname>` for the main Deployment. Needs `deployment.enabled`. |
| `service.type` | enum | `ClusterIP` | `ClusterIP`, `NodePort`, `LoadBalancer`. On the platform a type other than ClusterIP needs an exception in the consumer repo's `policies/service-exposure.yaml` and in k8s-cluster-infra `rbac/<env>.yaml` (`consumers.<repo>.externalServices`, VAP `kp-service-exposure`); the chart itself only renders what values ask for. |
| `service.ports` | list | `http: 80 → http` | `name`, `port`, `targetPort` (default: name), `protocol`, `nodePort`, `appProtocol`. |
| `service.annotations` | map | `{}` | e.g. cloud load balancer settings. |
| `service.clusterIP`, `loadBalancerClass`, `loadBalancerSourceRanges`, `externalTrafficPolicy`, `internalTrafficPolicy`, `sessionAffinity`, `sessionAffinityConfig`, `publishNotReadyAddresses`, `trafficDistribution`, `ipFamilyPolicy`, `ipFamilies` | various | unset | Passed through to the Service spec. `service.externalIPs` (and on worker Services) fails the render since 2.0.0 (CVE-2020-8554). |
| `ingress.enabled` | bool | `false` | Ingress `<fullname>`. Needs `service.enabled`. |
| `ingress.className` | string | `""` | `ingressClassName`; empty uses the cluster's default IngressClass. |
| `ingress.annotations` | map | `{}` | Controller-specific settings. |
| `ingress.hosts` | list | `[]` | `{host, paths: [{path: /, pathType: Prefix, port: <first service port>, service: <fullname>}]}`. An empty `host` matches every hostname. `port` is a number (a string of digits such as `"8080"` renders as a number) or a port name (DNS-1035 label, at most 15 characters); when `service` is the chart's own Service the number must be one of `service.ports[].port` and the name one of `service.ports[].name`, otherwise the render fails. |
| `ingress.tls` | list | `[]` | Raw TLS entries. When set, every `ingress.hosts[].host` must be in some `tls[].hosts` (a `*.example.com` entry covers one label; an entry without `hosts` covers every host), otherwise the render fails (2.1.0): such a host would get the controller's default certificate. |
| `httpRoute.enabled` | bool | `false` | HTTPRoute `<fullname>` (Gateway API). Needs `service.enabled`. |
| `httpRoute.parentRefs` | list | `[]` | Gateways to attach to; required when enabled. |
| `httpRoute.hostnames`, `rules` | list | `[]` | Empty `rules`: PathPrefix `/` to the main Service on its first port. A `backendRefs[].port` string of digits renders as a number; any other string fails (Gateway API has no named ports); a backendRef to the chart's own Service must use one of `service.ports[].port`. |
| `networkPolicy.enabled` | bool | `false` | NetworkPolicy `<fullname>` for every pod of the release. Traffic not allowed by a rule is denied. |
| `networkPolicy.policyTypes` | list | `[Ingress, Egress]` | Directions the policy restricts. |
| `networkPolicy.allowDNS` | bool | `true` | Egress to port 53 UDP/TCP towards `dnsTo`. |
| `networkPolicy.dnsTo` | list | kube-system pods `k8s-app: kube-dns` | Destinations of the DNS rule (2.1.0; was any destination). Node-local DNS: add its `ipBlock`. `[]`: any destination. |
| `networkPolicy.ingress`, `egress` | list | `[]` | Raw rules. Every egress rule needs `to` (2.1.0): a rule without it, or an `ipBlock` wider than IPv4 /8 / IPv6 /16, allows its ports to (almost) every IP and fails the render. |
| `networkPolicy.allowEgressToAnyDestination` | bool | `false` | Explicit exception: accept egress rules without `to`, wide ipBlocks, `dnsTo: []`. Needs `platform.egressException: true` (platform layer only; NetworkPolicy objects in app-mode `extraObjects` need it too). |

### Configuration and storage

| Key | Type | Default | Purpose |
|---|---|---|---|
| `configMap.enabled` | bool | `false` | ConfigMap `<fullname>`. A change rolls the pods (`checksum/config`). |
| `configMap.data`, `binaryData` | map | `{}` | `data` values are converted to strings like `env` (full decimal form). |
| `configMap.asEnv` | bool | `true` | Add to every workload's `envFrom`. |
| `configMap.mountPath` | string | `""` | Also mount it read-only as files. |
| `secret.enabled` | bool | `false` | Secret `<fullname>`. A change rolls the pods (`checksum/secret`, salted with `platform.checksumSalt` when set). |
| `secret.type` | string | `Opaque` | Secret type. |
| `secret.stringData`, `data` | map | `{}` | `stringData`: plain values, converted to strings like `env` (the API server base64-encodes them). `data`: base64 text only, passed through; a number or boolean there fails, use `stringData`. Never commit real values. |
| `secret.asEnv`, `mountPath` | bool, string | `true`, `""` | Same as `configMap`. |
| `persistence.enabled` | bool | `false` | PVC `<fullname>` mounted in the main Deployment. |
| `persistence.existingClaim` | string | `""` | Mount this claim instead of creating one. |
| `persistence.mountPath`, `subPath` | string | `/data`, `""` | Mount location. |
| `persistence.storageClassName` | string or null | `null` | null: cluster default; `""`: no dynamic provisioning. |
| `persistence.accessModes`, `size`, `volumeMode` | list, string, enum | `[ReadWriteOnce]`, `1Gi`, `""` | PVC spec. `volumeMode: Block` attaches the claim as a raw device at `mountPath` (no `subPath`). |
| `persistence.keep` | bool | `true` | `helm.sh/resource-policy: keep` on the PVC. |
| `persistence.dataSource`, `dataSourceRef`, `selector` | object | `{}` | Restore from a VolumeSnapshot or clone a PVC; bind to labelled static PVs. |
| `platform.extraObjects.mode` | enum | `app` | `app` or `infrastructure`; selects the `extraObjects` allowlist. Set only by the platform layer (the helmfile of a platform repo, for releases that carry platform objects), never in application values. |
| `platform.checksumSalt` | string (≥ 16) | unset | Platform value per environment, not per app. Prefixes the text hashed into `checksum/secret`, so the pod annotation is not an unsalted hash of the Secret values that anyone allowed to read pods can test guesses against. Never rendered. Unset: the 1.4.1 hash (no rollout on upgrade) and a warning in the install NOTES. Setting or changing it rolls every pod that uses the chart Secret once. Keep it in an encrypted per-environment file. |

### Scaling and availability

The top-level keys apply to the main Deployment. `workers.<key>.autoscaling` and `workers.<key>.podDisruptionBudget` take the same shape.

| Key | Type | Default | Purpose |
|---|---|---|---|
| `autoscaling.enabled` | bool | `false` | HorizontalPodAutoscaler (`autoscaling/v2`). |
| `autoscaling.minReplicas`, `maxReplicas` | int | `1`, `3` | Scaling range. |
| `autoscaling.targetCPUUtilizationPercentage` | int | `80` | Percentage of CPU requests; null disables it. |
| `autoscaling.targetMemoryUtilizationPercentage` | int | null | Percentage of memory requests. |
| `autoscaling.metrics` | list | `[]` | Raw metrics. When set they replace the CPU and memory targets. |
| `autoscaling.behavior` | object | `{}` | Raw scaling behavior. |
| `autoscaling.allowMissingRequests` | bool | `false` | A `Utilization` target (the CPU/memory percentages, a `Resource` metric, a `ContainerResource` metric on container `app`, or no metrics at all, which Kubernetes treats as 80% CPU) needs container `app` to request that resource; otherwise the HPA never scales and the render fails. `true` renders anyway, for a namespace whose LimitRange supplies default requests. Workers: `workers.<key>.autoscaling.allowMissingRequests`. |
| `podDisruptionBudget.enabled` | bool | `false` | PodDisruptionBudget (`policy/v1`). Fails with `deployment.kind: DaemonSet`: drain skips DaemonSet pods, so the PDB would protect nothing. |
| `podDisruptionBudget.minAvailable` | int or % | null | Wins over `maxUnavailable` when set. |
| `podDisruptionBudget.maxUnavailable` | int or % | null (→ `1`) | `0` blocks node drains. |
| `podDisruptionBudget.allowBlockingDrain` | bool | `false` | A budget allowing no voluntary disruption (`minAvailable` ≥ replicas, or ≥ `autoscaling.minReplicas` with the HPA; percentages rounded up, so 50% of 1 replica blocks; `maxUnavailable: 0`; 0 replicas never block) fails the render (2.1.0); `true` renders it anyway. |
| `podDisruptionBudget.unhealthyPodEvictionPolicy` | enum | `""` | `IfHealthyBudget`, `AlwaysAllow`. |

### Identity, access and extras

| Key | Type | Default | Purpose |
|---|---|---|---|
| `serviceAccount.create` | bool | `true` | ServiceAccount `<fullname>` (or `name`). |
| `serviceAccount.name` | string | `""` | Empty: `<fullname>` when created, `default` otherwise. |
| `serviceAccount.annotations` | map | `{}` | Workload identity, e.g. `eks.amazonaws.com/role-arn`. |
| `serviceAccount.automountServiceAccountToken` | bool | `false` | Token on the ServiceAccount and pods. Enable only for apps that call the Kubernetes API. |
| `rbac.create`, `rbac.rules` | bool, list | `false`, `[]` | Role and RoleBinding for the ServiceAccount (namespace scope). |
| `rbac.clusterRoles` | list | `[]` | Existing ClusterRoles (e.g. `view`) granted in this namespace only, through RoleBinding `<fullname>-<role>`. The chart never renders a ClusterRole or ClusterRoleBinding. |
| `serviceMonitor.enabled` | bool | `false` | ServiceMonitor for the main Service. Needs `service.enabled`. |
| `serviceMonitor.path`, `interval`, `scrapeTimeout` | string | `/metrics`, `""`, `""` | Default endpoint on the first service port. |
| `serviceMonitor.relabelings`, `metricRelabelings` | list | `[]` | Added to the default endpoint. |
| `serviceMonitor.jobLabel`, `targetLabels` | string, list | `""`, `[]` | ServiceMonitor spec fields. |
| `serviceMonitor.endpoints` | list | `[]` | Raw endpoints replacing the default. |
| `serviceMonitor.labels` | map | `{}` | e.g. the label Prometheus selects ServiceMonitors by. |
| `extraObjects` | list | `[]` | Extra objects, as maps or YAML strings, rendered through `tpl`. An allowlist of kinds in two modes (`platform.extraObjects.mode`), see [extraObjects allowlist](#extraobjects-allowlist). Pods and pod controllers fail in both modes. |

#### extraObjects allowlist

Matched on kind **and** API group, after `tpl`, for every object (also inside a `List`). Anything not listed fails with a
message that names the kind and what to use instead.

| Mode | Kinds | Namespace |
|---|---|---|
| `app` (default) | `ConfigMap`, `Secret` (not type `kubernetes.io/service-account-token`), `Service` (`ClusterIP` only, headless included), `ServiceAccount`, `PersistentVolumeClaim`, `NetworkPolicy` (networking.k8s.io), `ExternalSecret`, `SecretStore` (external-secrets.io) | `metadata.namespace`, if set, must be the release namespace |
| `infrastructure` | the app kinds plus `Namespace`, `Role`, `RoleBinding`, `ClusterRole`, `ClusterRoleBinding` (rbac.authorization.k8s.io), `ValidatingAdmissionPolicy`, `ValidatingAdmissionPolicyBinding` (admissionregistration.k8s.io), `ClusterIssuer` (cert-manager.io) | any |

Refused in `app` mode, with a dedicated message: RBAC (use `rbac.rules` / `rbac.clusterRoles`), webhooks and admission
policies, `CustomResourceDefinition`, cluster-scoped kinds, and kinds not listed (custom resources that create pods, such
as KEDA `ScaledJob` or Argo `Rollout`, included). Refused in both modes: `Pod`, `PodTemplate`, `ReplicationController`,
`ReplicaSet`, `Deployment`, `StatefulSet`, `DaemonSet`, `Job`, `CronJob`, and `Secret`s of type
`kubernetes.io/service-account-token`, and Services with `spec.externalIPs` (CVE-2020-8554). Deprecated in `app` mode (rendered, with a
NOTES notice): `SecretStore`, and `ServiceAccount`s with a cloud workload identity annotation; the platform will provide
both. The `infrastructure` mode exists for the platform's object-carrier releases
(`namespaces-*`, `platform-rbac`, `platform-vap`, `cluster-issuers`): their helmfile sets it; application values never do
(the platform helmfiles refuse a `platform` key in application values).

#### extraPodSpec allowlist

`extraPodSpec` (shared, and in `deployment`, `workers.<key>`, `jobs.<key>`, `cronJobs.<key>`, for every `deployment.kind`)
accepts only the fields below. The check runs in the template, so it also holds with `--skip-schema-validation`.

| Field | Notes |
|---|---|
| `dnsConfig`, `dnsPolicy` | `dnsPolicy: None` needs `dnsConfig`. |
| `enableServiceLinks` | `false` drops the `<SERVICE>_PORT` variables. |
| `hostAliases` | Extra `/etc/hosts` entries. |
| `readinessGates` | Extra pod conditions (e.g. a load balancer controller). |
| `setHostnameAsFQDN` | |

| Field given in `extraPodSpec` | Use instead |
|---|---|
| `serviceAccountName`, `serviceAccount` | `serviceAccount.name` or `<workload>.serviceAccountName` |
| `automountServiceAccountToken` | `serviceAccount.automountServiceAccountToken` or `<workload>.automountServiceAccountToken` |
| `imagePullSecrets` | `imagePullSecrets`, `global.imagePullSecrets` |
| `securityContext` | `podSecurityContext`, `<workload>.podSecurityContext` |
| `priorityClassName` | `priorityClassName`, `<workload>.priorityClassName` |
| `terminationGracePeriodSeconds` | `<workload>.terminationGracePeriodSeconds` |
| `restartPolicy` | `jobs.<key>.restartPolicy`, `cronJobs.<key>.restartPolicy` |
| `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints` | their own keys (shared or per workload), `podAntiAffinityPreset` |
| `initContainers`, `containers` | `extraInitContainers`, `<workload>.initContainers`, `extraContainers`, `<workload>.sidecars` |
| `volumes` | `volumes`, `extraVolumes`, `<workload>.volumes` |
| anything else | not exposed by the chart |


## Application examples

`examples/` holds one values file per scenario. Each one renders with `helm template t . -f examples/<file>`.

| File | Shows |
|---|---|
| `01-default.yaml` | Default Deployment |
| `02-web-ingress.yaml` | Deployment, Service, Ingress, probes |
| `03-config-secret.yaml` | ConfigMap and Secret as env and as files |
| `04-hpa-pdb.yaml` | HPA, PDB, topology spread |
| `05-worker.yaml` | Worker-only app with two workers |
| `06-cronjobs.yaml` | Three CronJobs, one disabled |
| `07-jobs.yaml` | Migration hook, post-install hook, plain Job |
| `08-persistence.yaml` | PVC and extra volumes |
| `09-init-sidecars.yaml` | Init containers and sidecars |
| `10-platform-eks.yaml` | EKS: ALB, IRSA, gp3, ECR |
| `11-platform-k3s.yaml` | k3s/on-premise: Traefik, local-path, private registry |
| `12-statefulset.yaml` | StatefulSet with volumeClaimTemplates and headless Service |
| `13-daemonset.yaml` | DaemonSet on every node |
| `14-httproute.yaml` | Gateway API HTTPRoute |
| `15-container-options.yaml` | `workingDir`, Block-mode PVC as a raw device, Service session affinity config |
| `16-production.yaml` | Production-shaped service: probes, resources, graceful shutdown, zero-downtime rollout, HPA + PDB, zone spreading, NetworkPolicy, Ingress TLS, ServiceMonitor relabeling, least-privilege RBAC, worker with its own metrics Service and API token |

The four workload kinds side by side:

```yaml
image:
  repository: ghcr.io/example/orders
  tag: "3.0.0"
deployment:                      # HTTP API
  replicas: 2
  readinessProbe:
    httpGet: {path: /healthz, port: http}
service:
  enabled: true
workers:                         # queue consumer
  email:
    command: ["./orders", "worker", "email"]
cronJobs:                        # nightly task
  cleanup:
    schedule: "0 3 * * *"
    command: ["./orders", "cleanup"]
jobs:                            # migration before each install/upgrade
  migrate:
    hook: pre-install,pre-upgrade
    command: ["./orders", "migrate", "up"]
    envFrom:
      - secretRef: {name: orders-db}
```

Hook Jobs `pre-install` and `pre-upgrade` (other hooks, including `pre-delete` and `pre-rollback`, behave like plain Jobs) run before this release's ConfigMap, Secret and ServiceAccount exist. They therefore skip the chart's ConfigMap and Secret and, when the chart creates the ServiceAccount, run as `default` unless `serviceAccountName` is set. With `serviceAccount.create: false` they run as `serviceAccount.name`, which already exists. Their secrets must exist before the release.

## Deployment tool compatibility

Every tool renders the same chart version with the same values. The examples pin version `1.0.0`.

### Helm CLI

```bash
helm upgrade --install my-app oci://$ECR_REGISTRY/helm-charts/universal-app \
  --version 1.0.0 \
  -f values.yaml \
  -n staging --create-namespace
```

### Helmfile

```yaml
repositories:
  - name: platform
    url: {{ requiredEnv "ECR_REGISTRY" }}/helm-charts
    oci: true

releases:
  - name: my-app
    namespace: staging
    chart: platform/universal-app
    version: 1.0.0
    values:
      - apps/my-app/values.yaml
      - apps/my-app/staging.yaml
```

Run `helm registry login` first; see ECR authentication below.

### Argo CD

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: my-app-staging
  namespace: argocd
spec:
  project: default
  destination:
    server: https://kubernetes.default.svc
    namespace: staging
  sources:
    - repoURL: <ECR_REGISTRY>/helm-charts      # no oci:// prefix
      chart: universal-app
      targetRevision: 1.0.0
      helm:
        valueFiles:
          - $values/apps/my-app/values.yaml
          - $values/apps/my-app/staging.yaml
    - repoURL: https://git.example.com/platform/deploy-values.git
      targetRevision: main
      ref: values
  syncPolicy:
    syncOptions: [CreateNamespace=true]
```

Register the registry as a Helm repository with `enableOCI: "true"`. Argo CD maps Helm hooks to its own hooks (`pre-install` and `pre-upgrade` become `PreSync`). It ignores `helm.sh/resource-policy: keep`; use `argocd.argoproj.io/sync-options: Prune=false` in `persistence.annotations` to keep a PVC.

### Flux

```yaml
apiVersion: source.toolkit.fluxcd.io/v1beta2
kind: OCIRepository
metadata:
  name: universal-app
  namespace: flux-system
spec:
  interval: 10m
  url: oci://<ECR_REGISTRY>/helm-charts/universal-app
  ref:
    semver: "1.0.0"
  provider: aws            # Flux fetches ECR credentials from the controller's IAM identity
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: my-app
  namespace: staging
spec:
  interval: 10m
  chartRef:
    kind: OCIRepository
    name: universal-app
    namespace: flux-system
  valuesFrom:
    - kind: ConfigMap
      name: my-app-values
  values:
    image:
      tag: "1.2.0"
```

## ECR publishing and consumption

The chart is published as an OCI artifact: repository `helm-charts/universal-app`, one immutable tag per chart version. Set these variables first; nothing in the chart or this guide hardcodes them.

```bash
export AWS_REGION=<region>
export AWS_ACCOUNT_ID=<account-id>
export ECR_REGISTRY=${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com
```

### Publish a version

1. Create the repository once, with immutable tags so a version can never be overwritten:
   ```bash
   aws ecr create-repository --region "$AWS_REGION" \
     --repository-name helm-charts/universal-app \
     --image-tag-mutability IMMUTABLE
   ```
2. Bump `version` in `Chart.yaml` (see Versioning), then validate:
   ```bash
   helm lint .
   for f in examples/*.yaml; do helm template t . -f "$f" > /dev/null || echo "FAIL $f"; done
   ```
3. Log in. The token is valid for 12 hours:
   ```bash
   aws ecr get-login-password --region "$AWS_REGION" \
     | helm registry login --username AWS --password-stdin "$ECR_REGISTRY"
   ```
4. Package and push. Helm appends the chart name to the URL, giving `helm-charts/universal-app:1.0.0`:
   ```bash
   helm package .
   helm push universal-app-1.0.0.tgz "oci://$ECR_REGISTRY/helm-charts"
   ```
5. Record the digest that `helm push` prints. It identifies the artifact even if tag rules change.

The publisher needs `ecr:GetAuthorizationToken`, `ecr:BatchCheckLayerAvailability`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload` and `ecr:PutImage` on the repository. Publish from CI with an OIDC role, not from a laptop.

### Consume a version

Consumers need `ecr:GetAuthorizationToken`, `ecr:BatchGetImage` and `ecr:GetDownloadUrlForLayer`.

```bash
aws ecr get-login-password --region "$AWS_REGION" \
  | helm registry login --username AWS --password-stdin "$ECR_REGISTRY"
helm show values oci://$ECR_REGISTRY/helm-charts/universal-app --version 1.0.0
helm pull oci://$ECR_REGISTRY/helm-charts/universal-app --version 1.0.0
```

| Consumer | How it authenticates |
|---|---|
| Developer, CI | `helm registry login` as above |
| Helmfile | The same login, before `helmfile` runs |
| Argo CD | Helm repository credential with `enableOCI: "true"`; refresh the 12-hour token with a job or an operator, e.g. an External Secrets `ECRAuthorizationToken` generator |
| Flux | `provider: aws` on the `OCIRepository`, using the source-controller's IAM role (IRSA or Pod Identity) |

Clusters outside AWS (k3s, on-premise) can pull from ECR with the same credentials, or from a registry mirror of the chart.

## Versioning and upgrades

The chart follows SemVer. Deployments always pin an exact version; never use a range in production.

| Change | Bump | Examples |
|---|---|---|
| A values key is removed or renamed, or a default changes the rendered output of existing releases | MAJOR | rename `service.ports`, change selector labels |
| A new optional feature, off by default | MINOR | a new `enabled` block |
| A fix that leaves the rendered output of valid values unchanged, or fixes broken output | PATCH | a whitespace or wrong-indentation fix |

To upgrade an application:

1. Read the chart changes between the two versions.
2. Render both versions with the same values and compare, e.g. `helm template` twice and `diff`, or `helm diff upgrade` with the helm-diff plugin.
3. Promote the new version environment by environment: dev, then staging, then prod.
4. Roll back by pinning the previous version again (Git revert for Argo CD and Flux, `helm rollback` for Helm CLI).

### Upgrade notes: 2.1.0

2.0.0 was never published and is withdrawn: 2.1.0 is the first 2.x release. It contains everything listed for 2.0.0
below plus the changes here; upgrade from 1.4.x straight to 2.1.0 (CHANGELOG.md, `docs/upgrade-2.0.md`).

- **Fix (F-01, every version since 1.3.0)**: an init container or sidecar with its own `securityContext` no longer changes
  the securityContext of container `app` or of other containers. Before, its keys were merged into the shared context
  (e.g. a sidecar's `runAsUser: 1337` or `capabilities.add` reached `app`). Output changes only for releases with such
  containers; review them, the new output is what the values always asked for.
- **Breaking**: egress rules need `to`; the DNS rule targets the cluster DNS (`networkPolicy.dnsTo`). Self-check: render
  fails with `networkPolicy.egress[<i>] has no \`to\``. Fix: add `to` (`ipBlock`, `namespaceSelector`, `podSelector`) or set
  `networkPolicy.allowEgressToAnyDestination: true`. With node-local DNS, add its address to `dnsTo`.
- **Breaking**: a PDB that blocks `kubectl drain` fails (`allows no voluntary disruption`); fix the numbers or set
  `podDisruptionBudget.allowBlockingDrain: true`.
- **Breaking**: with `ingress.tls`, a rule host missing from every `tls[].hosts` fails.
- **Fix (F1, fix-deploy-2.1)**: numbers in `env`, `configMap.data` and `secret.stringData` render in full decimal form.
  Helm reads numbers from values files as float64 and the chart printed those from 1e6 upwards in exponent form
  (`10485760` became `"1.048576e+07"`, a PIN `12345678` became `"1.2345678e+07"`); `--set` hid it. Output changes only
  for such values. An integer beyond 2^53 or a number below 1e-6 now fails: quote it. `secret.data` with a non-string
  value fails (it holds base64 text; use `stringData`).
- **Fix / Breaking (F2, DA-1)**: a shared `topologySpreadConstraints` item no longer takes the first workload's selector
  for every other workload (main and worker B spread on worker A's pods). A `labelSelector` in the shared list now fails
  (`labelSelector is set in the shared topologySpreadConstraints`); move it to `<workload>.topologySpreadConstraints`.
- **Breaking (F3)**: fields whose feature gate is off by default on some supported Kubernetes render only at or above
  their GA release (`needs Kubernetes >= ...`), see [Fields that need a newer Kubernetes](#fields-that-need-a-newer-kubernetes).
  Render for the cluster's real version, or list the field in `compatibility.allowBeforeGA` when the cluster enables the gate.

**Trust boundary (F-18)**: `platform.extraObjects.mode: infrastructure` lets `extraObjects` render Namespaces, cluster RBAC and
admission policies. The chart cannot tell who wrote the values: the platform helmfiles refuse a `platform` key in application
values, and the cluster (deploy RBAC without `bind`/`escalate`, VAPs) is the real boundary. Deploying this chart outside the
platform helmfiles (Helm CLI, Argo CD, Flux) puts that responsibility on whoever controls the values.

### Upgrade notes: 2.0.0

MAJOR release (2026-11-27): every breaking change of the 1.4.1 review (1.5.0 was never published). Step-by-step upgrade,
including the order for platform releases: [`docs/upgrade-2.0.md`](docs/upgrade-2.0.md). Full list with self-checks:
`CHANGELOG.md`. Every application of the platform and every fixture renders byte-identical to 1.4.1 except
`helm.sh/chart`; the platform's object-carrier releases do too once they set the infrastructure mode.

- `extraObjects` is an allowlist of kinds with two modes (`platform.extraObjects.mode`: `app` by default, `infrastructure`
  for platform releases). Releases that render Namespaces, RBAC, admission policies or ClusterIssuers through
  `extraObjects` must set the infrastructure mode **in the same change** that raises the pin to 2.0.0.
- Kubernetes `>=1.30` (`kubeVersion`).
- `extraPodSpec` is an allowlist: `dnsConfig`, `dnsPolicy`, `enableServiceLinks`, `hostAliases`, `readinessGates`,
  `setHostnameAsFQDN`. `examples/09` drops `shareProcessNamespace`.
- `hostPath` volumes fail in every volume list; Pods and pod controllers fail in `extraObjects`.
- An HPA `Utilization` target needs the matching request on container `app` (opt-out `autoscaling.allowMissingRequests`).
- A PDB on `deployment.kind: DaemonSet` fails.
- Ingress `paths[].port`: a string of digits renders as `number`; ports of the chart's own Service must exist in
  `service.ports`. HTTPRoute `backendRefs[].port` likewise.
- A worker with its own `image.tag` labels its objects with that `app.kubernetes.io/version` (not a selector label).
- New `platform.checksumSalt`: unset keeps the 1.4.1 `checksum/secret`; setting it rolls the pods using the chart Secret once.

### Upgrade notes: 1.4.0

Fixes from the 2026-11-25/26 audits (F1-F4, AUD-05). Every example and the platform's apps render byte-identical except
the `helm.sh/chart` label and the cases below; render both versions and compare before promoting.

- `env`, `podSecurityContext` and `securityContext` of a workload are overlaid on the shared ones key by key (F3, F4).
  Before, `env` was deep-merged (two `valueFrom` sources could mix into one invalid entry, and an empty value could not
  replace a shared one), and a workload's securityContext replaced the shared one whole, so setting one key (e.g.
  `readOnlyRootFilesystem: false`) silently dropped `allowPrivilegeEscalation: false` and `capabilities.drop: [ALL]`.
  Now each key the workload sets replaces only that key; `false`/`0` count. A workload `env` key set to `null` drops
  the shared variable. Output changes only for workloads that set part of a securityContext (they now keep the other
  restricted keys) or that set a map env value over a shared map value. Watch for:
  - The overlay is one level deep. A workload `capabilities: {add: [...]}` replaces the whole shared `capabilities`, so
    `drop: [ALL]` is gone unless the workload repeats it (same as 1.3.0; PSA restricted rejects the pod).
  - A shared securityContext key cannot be removed per workload (the schema refuses `null` there): set it explicitly.
    E.g. `deployment.podSecurityContext: {runAsUser: 0}` now keeps the shared `runAsNonRoot: true` and the kubelet refuses
    to start the container, where 1.3.0 ran it as root. A workload that must run as root sets `runAsNonRoot: false` too.
- A workload with its own `image.tag` or `image.repository` and no `image.digest` no longer inherits the shared
  `image.digest` (F2: a worker running another image was pinned to the main image's digest).
- New per-workload key `inheritExtraContainers` (default `true`): `false` keeps the shared `extraInitContainers` and
  `extraContainers` out of that workload (deployment, a worker, a Job or a CronJob). Its own `initContainers` and
  `sidecars` still apply, in the same order.
- Rendering fails when two containers of one pod share a name (shared + own init containers/sidecars, or a sidecar
  named `app`), or when an init container/sidecar has no name. The API server rejected these pods before.
- `networkPolicy.enabled` with a `pre-install`/`pre-upgrade` hook Job also renders hook NetworkPolicy `<fullname>-hooks`
  (same rules; hook weight = lowest such Job weight - 1; deleted after the hooks succeed). On a first install into a
  namespace with default-deny, the Job used to start before the release's NetworkPolicy existed and had no egress but DNS
  (F1/AUD-05). The regular NetworkPolicy is unchanged.

HPA and `replicas`: with `autoscaling.enabled` the chart omits `replicas` so Helm never fights the HPA. When a running
release switches from a fixed `replicas` to the HPA, the upgrade removes the field and Kubernetes sets the Deployment
to 1 replica until the HPA scales it back: set `autoscaling.minReplicas` and switch outside peak hours.

### Upgrade notes: 1.3.0

- Output: unchanged for existing values (every example and the platform's `orders-api` render byte-identical except
  the `helm.sh/chart` label), with two fixes:
  - The StatefulSet headless Service `<fullname>-headless` is labelled `app.kubernetes.io/component: headless`
    (was `main`). The ServiceMonitor selects `component: main` and used to match both Services, so every pod was
    scraped twice. Its selector is unchanged.
  - A `pre-install`/`pre-upgrade` hook Job runs as `serviceAccount.name` when `serviceAccount.create` is false (the
    account exists before the release). It still runs as `default` when the chart creates the account.
- Validation is stricter: `securityContext`, `podSecurityContext`, probes, `resources`, `lifecycle`, container `ports`
  and `ingress.className` now reject keys or values the Kubernetes API does not define. Such values used to render and
  were silently dropped by the API server (a misspelled `readOnlyRootFilesystem` meant no read-only root filesystem).
  A release that fails here had a setting that never took effect: fix the key.
- A securityContext field added to Kubernetes after this chart version needs a chart update before it can be set.
- `deployment.strategy.type` must suit `deployment.kind` (Deployment: RollingUpdate, Recreate; StatefulSet and
  DaemonSet: RollingUpdate, OnDelete). Other pairs used to render and were rejected by the API server.
- Rendering fails, instead of dropping the field, for: StatefulSet-only fields (`serviceName`, `podManagementPolicy`,
  `persistentVolumeClaimRetentionPolicy`, `volumeClaimTemplates`, `ordinals`) on another kind;
  `progressDeadlineSeconds` on a StatefulSet or DaemonSet; a worker `headless` with a Service next to a StatefulSet's
  headless Service; two `rbac.clusterRoles` entries that give the same RoleBinding name.
- `pre-delete` and `pre-rollback` hook Jobs now use the chart's ServiceAccount, ConfigMap and Secret like other Jobs
  (they were treated like `pre-install`).

Selector labels (`app.kubernetes.io/name`, `instance`, `component`) are immutable on Deployments. A change to `nameOverride`, the release name or a worker key means deleting and recreating that workload.

## Chart requirements

What the chart itself needs to render and run. Nothing here depends on the k8s-platform policies: on a plain Kubernetes
cluster (kind, k3s, EKS without the platform) the chart works with these alone. The chart needs only core Kubernetes
APIs; the table lists what each optional feature relies on. Rendering fails with a clear message when a required API is
missing.

| Feature | Needs in the cluster | Notes |
|---|---|---|
| All | Kubernetes `>=1.30` | Enforced by `kubeVersion` in `Chart.yaml` (`>=1.30.0-0` since 2.0.0). |
| `httpRoute` | Gateway API CRDs (`gateway.networking.k8s.io/v1`) and a Gateway controller | Rendering fails without the API; offline, pass `--api-versions gateway.networking.k8s.io/v1`. |
| `ingress` | An ingress controller and an IngressClass | e.g. ingress-nginx, Traefik (k3s default), AWS Load Balancer Controller (`alb`). |
| `service.type: LoadBalancer` | A load balancer implementation | Cloud controller on EKS, ServiceLB on k3s, MetalLB on bare metal. |
| `autoscaling` with CPU or memory | metrics-server (or another `metrics.k8s.io` provider) and resource requests | Custom metrics need an adapter, e.g. KEDA or prometheus-adapter. |
| `persistence` | A StorageClass, or `storageClassName: ""` with pre-created PVs | e.g. `gp3` (EBS CSI) on EKS, `local-path` on k3s. |
| `networkPolicy` | A CNI that enforces NetworkPolicy | Calico, Cilium, the k3s embedded controller, or the VPC CNI with network policy enabled. Flannel alone does not enforce it. |
| `cronJobs.*.timeZone` | Kubernetes `>=1.27` | Field ignored or rejected on older clusters. |
| `lifecycle.preStop.sleep` | Kubernetes `>=1.30` | Use an `exec` sleep on older clusters. |
| `serviceAccount.annotations` for IRSA | EKS Pod Identity webhook | Platform-specific, set in values only. |
| `serviceMonitor` | Prometheus Operator CRDs (`monitoring.coreos.com/v1`) | Rendering fails without the API; offline, pass `--api-versions monitoring.coreos.com/v1`. |
| `extraObjects` with custom resources | The matching CRDs and operators | e.g. External Secrets, cert-manager. |

CRDs are needed only when the values turn on the feature that uses them: `serviceMonitor` (Prometheus Operator),
`httpRoute` (Gateway API), `ExternalSecret`/`SecretStore` or other custom resources in `extraObjects`. Default values
render core objects only.

### Fields that need a newer Kubernetes

These fields have a feature gate that is off by default on at least one Kubernetes the chart supports (`>=1.30`). An
API server without the gate accepts the object and silently drops the field, so the cluster would not run what the
manifest says. Since 2.1.0 the chart renders such a field only when the target version (`helm --kube-version`, the
helmfile `kubeVersion`, or the live cluster on install) is at or above its GA release; otherwise rendering fails with
the field, the version it needs and the target version.

| Field | Id for `compatibility.allowBeforeGA` | Alpha | Beta (default) | GA = chart minimum |
|---|---|---|---|---|
| `service.trafficDistribution: PreferClose` (and worker Services) | `trafficDistribution` | 1.30 | 1.31 (on) | 1.33 |
| `service.trafficDistribution: PreferSameZone` / `PreferSameNode` | `trafficDistribution` | 1.33 | 1.34 (on) | 1.35 |
| `<workload>.resizePolicy` | `resizePolicy` | 1.27 | 1.33 (on) | 1.35 |
| `jobs.<key>.successPolicy`, `cronJobs.<key>.successPolicy` | `successPolicy` | 1.30 | 1.31 (on) | 1.33 |
| `podSecurityContext.seLinuxChangePolicy` (shared or workload) | `seLinuxChangePolicy` | 1.32 | 1.33 (on) | 1.36 |
| `podSecurityContext.supplementalGroupsPolicy` | `supplementalGroupsPolicy` | 1.31 | 1.33 (on) | not GA in 1.37: always needs the id |
| `<workload>.lifecycle.stopSignal` | `stopSignal` | 1.33 (unverified) | — | not GA in 1.37 (unverified): always needs the id |
| `<workload>.lifecycle.{preStop,postStart}.sleep.seconds: 0` | `sleepZero` | 1.32 | 1.33 (on) | 1.34 |
| `autoscaling.behavior.{scaleUp,scaleDown}.tolerance` (and workers) | `hpaTolerance` | 1.33 | 1.35 (off) | 1.37 |

Source: the feature gate tables of kubernetes.io (`/docs/reference/command-line-tools-reference/feature-gates/`, v1.37
view, read 2026-12-01), gates ServiceTrafficDistribution, PreferSameTrafficDistribution, InPlacePodVerticalScaling,
JobSuccessPolicy, SELinuxChangePolicy, SupplementalGroupsPolicy, PodLifecycleSleepActionAllowZero,
HPAConfigurableTolerance. `stopSignal` (ContainerStopSignals) was not in the checked table: treated as not GA.

`compatibility.allowBeforeGA: [<id>, ...]` lets a field render before its GA release, for a cluster that turns the
feature gate on. **Risk**: on a cluster without the gate the field is dropped silently (Service without traffic
distribution, pod without resize policy, Job that ignores its success policy); check with
`helm diff`/`kubectl get -o yaml` after the first deploy that the field is there.

Not gated, because they are beta and on by default on every supported version (1.30+), so a default API server keeps
them: `lifecycle.*.sleep` with seconds > 0 (GA 1.34), `backoffLimitPerIndex`/`maxFailedIndexes` (GA 1.33),
`podReplacementPolicy` (GA 1.34), `podFailurePolicy` (GA 1.31), StatefulSet `ordinals` (GA 1.31) and
`persistentVolumeClaimRetentionPolicy` (GA 1.32), PDB `unhealthyPodEvictionPolicy` (GA 1.31), init containers with
`restartPolicy: Always` (sidecars, GA 1.33). A managed cluster that turns a default-on beta gate off is not detected.
Fields inside pass-through objects (`extraContainers`, `sidecars`, `initContainers`, `volumes`, probes, `extraObjects`)
are not inspected: e.g. an `image` volume (ImageVolume) or a sidecar's own `resizePolicy` is not gated.

## Cluster requirements managed by the platform

The k8s-platform clusters add admission guards around every release. They are **not** a condition for the chart to
run: they are the platform's security boundary, installed by the cluster admin. The chart's defaults are written to
pass them; a deploy test against them is recorded in `.review/fix-deploy-2.1/REPORT.md` (k8s-platform).

| Component | Installed by | What it checks |
|---|---|---|
| Namespace with Pod Security `restricted` (`pod-security.kubernetes.io/enforce`) and `app.kubernetes.io/part-of: k8s-deploy` or `k8s-platform-service` | release `namespaces-apps` / `namespaces-services` | PSA restricted on every pod; the `part-of` label selects the namespace for the VAPs below |
| ValidatingAdmissionPolicies `kp-pod-security`, `kp-service-exposure`, `kp-boundary-<repo>` | release `platform-vap` (k8s-cluster-infra, tier bootstrap-policy) | pod security beyond PSA, Service type exceptions, what each deploy identity may create |
| Kyverno >= 1.20 with the ValidatingPolicies of `k8s-platform/policy/kyverno/` | platform infra | the rules listed there (e.g. Service externalIPs, node pinning) |

The chart's default `securityContext`/`podSecurityContext` meet PSA `restricted`. Overriding them (partly) can produce a
pod that the platform admission rejects; on a cluster without the platform guards that pod runs as written.

## Configuration coverage

Every row is wired values → `values.schema.json` → template → rendered manifest. The examples render each area, and
`tests/validate.sh` asserts the fields listed under Validation and testing; it does not assert every field.

| Area | Values | Rendered as |
|---|---|---|
| Main workload | `deployment.kind`: Deployment, StatefulSet (headless Service, volumeClaimTemplates, ordinals), DaemonSet | `apps/v1` |
| Extra workloads | `workers.<key>` (Deployments), `jobs.<key>` (incl. Helm hooks, Indexed), `cronJobs.<key>` | `apps/v1`, `batch/v1` |
| Container | image (registry, digest), command, args, workingDir, ports, env/envFrom (+ `extra*`), resources, resizePolicy, probes, lifecycle, terminationMessage*, volumeMounts, volumeDevices, securityContext | container spec |
| Pod | init containers, sidecars (incl. native), volumes, nodeSelector, affinity + anti-affinity preset, tolerations, topologySpread, priorityClass, grace period, pull secrets, pod securityContext, ServiceAccount token per workload, `extraPodSpec` for the rest | pod spec |
| Networking | `service` (main), `workers.<key>.service`, `ingress` (TLS), `httpRoute`, `networkPolicy` | Service, Ingress, HTTPRoute, NetworkPolicy |
| Config and storage | `configMap`, `secret` (env and/or files, checksum rollout), `persistence` (PVC, existing claim, Block, dataSource) | ConfigMap, Secret, PVC |
| Scaling | `autoscaling`, `podDisruptionBudget` (main and per worker) | HPA `autoscaling/v2`, PDB `policy/v1` |
| Identity | `serviceAccount`, `rbac.rules`, `rbac.clusterRoles` (namespace-scoped bindings) | ServiceAccount, Role, RoleBinding |
| Observability | `serviceMonitor` (relabelings, jobLabel, targetLabels, raw endpoints) | ServiceMonitor |
| Anything else | `extraObjects` (maps or templated strings; allowlist of kinds per mode) | as given |

Not modelled: pod `dnsPolicy`, `dnsConfig`, `hostAliases`, `enableServiceLinks`, `readinessGates`, `setHostnameAsFQDN`
(through the `extraPodSpec` allowlist); pod `runtimeClassName`, `hostUsers`, `schedulingGates`, `os`, `nodeName`,
`schedulerName`, host namespaces and `hostPath` volumes (not exposed since 2.0.0); container `stdin`, `tty`; Ingress
`defaultBackend` and a second Ingress; PodMonitor; GRPCRoute/TCPRoute; ClusterRole/ClusterRoleBinding (by design);
VerticalPodAutoscaler; a Service for Jobs.

The schema checks the chart's own keys and the top level of securityContext, podSecurityContext, probes, resources,
lifecycle and ports. Raw Kubernetes objects are only type-checked (object or list): probe handlers, lifecycle handlers,
env/envFrom items, volumes, volumeMounts, init containers and sidecars, affinity, tolerations, topologySpread,
`extraPodSpec`, `volumeClaimTemplates`, `strategy.rollingUpdate`, HPA metrics and behavior, Ingress TLS, HTTPRoute
rules, NetworkPolicy rules, RBAC rules, ServiceMonitor endpoints and relabelings, `extraObjects`. Server-side dry-run
or kubeconform validates those.

## Validation and testing

`tests/validate.sh` runs every offline check, then exits non-zero if any failed. It needs no cluster:

```bash
bash tests/validate.sh                    # Kubernetes 1.30.0, 1.30.14, 1.37.3
bash tests/validate.sh 1.29.0 1.31.0      # other versions
```

1. `helm lint` with the defaults and with every file in `examples/`.
2. `helm template` of the defaults and every example on each version, as on a cluster that serves the Gateway API and Prometheus Operator CRDs, then `kubeconform -strict` when it is installed (`brew install kubeconform`).
3. Invalid inputs that must fail with their message: unknown keys (top level, securityContext, podSecurityContext, probes, resources, lifecycle), bad enums, an Ingress class that is not RFC 1123, CronJob without schedule, Ingress without Service, image without tag, names over the length limit, RBAC without rules, Kubernetes 1.29, CRD-backed objects without their API, unknown anti-affinity preset, autoscaling a DaemonSet, `extraPodSpec` on a chart-managed field, Block persistence with `subPath`, a worker Service without ports, a `strategy.type` the workload kind does not accept, a field of another workload kind, Service and RoleBinding name collisions. Since 2.0.0: every `extraObjects` kind outside the allowlist of its mode (RBAC, admission, CRD, cluster-scoped, unknown kinds, another namespace, service-account-token Secrets), Kubernetes below 1.30, every `extraPodSpec` field outside the allowlist on each workload path and kind, `hostPath` volumes, Pods and pod controllers in `extraObjects`, an HPA utilization target without the matching request, a PDB on a DaemonSet, Ingress/HTTPRoute ports that are not ports of the chart's Service, a short `platform.checksumSalt`.
4. Value-to-manifest assertions (needs `yq`): each optional field reaches the rendered object (workingDir, volumeDevices, Service options, Job retry fields, worker Service selector, per-workload token, ClusterRole binding through RoleBinding, ServiceMonitor relabeling, PVC dataSource, StatefulSet ordinals, resizePolicy, one Service per ServiceMonitor with a StatefulSet, hook Job ServiceAccount; since 2.0.0: the kinds each `extraObjects` mode accepts, the `extraPodSpec` allowlist, HPA with requests or `allowMissingRequests`, each Ingress/HTTPRoute port form, worker version labels, `checksum/secret` with and without salt, the anti-affinity preset block rule).
5. Toggle matrix: each optional resource renders exactly when its own switch is on and nothing else is required beyond its documented dependency.
6. ServiceMonitor renders when `--api-versions monitoring.coreos.com/v1` is given.

The individual commands:

```bash
helm lint .
helm template my-app . -f examples/02-web-ingress.yaml
```

With access to a test cluster, run a dry run that the API server validates:

```bash
helm install my-app . -f examples/02-web-ingress.yaml -n demo --dry-run=server --debug --kube-context <test-context>
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `values don't meet the specifications of the schema(s) ... additional properties 'x' not allowed` | Unknown or misspelled key | Fix the key; `values.yaml` lists every valid one. |
| `image ... needs a tag or a digest` | `image.tag` and `image.digest` are both empty (or the tag is blank) | Set `image.tag` (quoted) or `image.digest`. |
| `image ... uses tag "latest"` | `image.tag: latest` (any case) without `image.digest` | Pin a version tag or set `image.digest`. |
| `workload <w>, container <c>: image ... has no tag` / `uses tag latest` | An init container or sidecar image (a string) has no tag, or the tag `latest`, and no `@sha256:` digest | Write `<repo>:<version>` or `<repo>@sha256:...`. |
| `name "..." has N characters, the limit for this object is 52` | Release name plus CronJob key is too long | Shorten the release name, `fullnameOverride` or the key. |
| `... needs API autoscaling/v2, which the target cluster does not serve` | The cluster, or the `--api-versions` given to `helm template`, lacks the API | Upgrade the cluster or pass `--kube-version`/`--api-versions` when rendering offline. |
| `ingress.enabled needs service.enabled` | Ingress points at a Service that is not rendered | Set `service.enabled: true`. |
| Pods rejected with `violates PodSecurity "restricted"` | A container overrides `securityContext` with weaker settings | Remove the override or relax the namespace's Pod Security level after review. |
| App crashes writing to `/tmp` or its home directory | Read-only root filesystem | Mount an `emptyDir` with `volumes` and `volumeMounts`. |
| Upgrade fails with `field is immutable` on a Job | Plain Jobs cannot change their pod template | Make it a hook (`jobs.<key>.hook`) or rename the key. |
| Upgrade fails with `field is immutable` on `spec.selector` | `nameOverride`, the release name or a worker key changed | Delete the Deployment and let the tool recreate it. |
| Pre-install hook Job waits until timeout | It needs a ConfigMap, Secret or ServiceAccount the release has not created yet | Reference objects created outside the release, or use a `post-install` hook. |
| `Multi-Attach error` on a PVC | A `ReadWriteOnce` volume used by pods on two nodes during a rolling update | Use `deployment.strategy.type: Recreate` or a `ReadWriteMany` StorageClass. |
| HPA shows `<unknown>` targets | No metrics provider or no resource requests | Install metrics-server and set `resources.requests`. |
| `... scales on cpu utilization but container app has no ....resources.requests.cpu` | Utilization is a percentage of the request | Set the request; or `autoscaling.allowMissingRequests: true` when a LimitRange supplies defaults. |
| `extraObjects[i] renders a <Kind> (...)` | The kind is outside the allowlist of the release's mode (2.0.0) | Use the value the message names; a platform release sets `platform.extraObjects.mode: infrastructure` from its helmfile ([extraObjects allowlist](#extraobjects-allowlist)). |
| `chart requires kubeVersion: >=1.30.0-0` | The cluster is older than 1.30 (2.0.0) | Upgrade the cluster or stay on 1.4.x. |
| `extraPodSpec.<field> is not allowed in <workload>` | The field is outside the allowlist (2.0.0) | Use the key the message names, or drop the field; see [extraPodSpec allowlist](#extrapodspec-allowlist). |
| `ingress.hosts[i].paths[j].port ... is not a port ... of Service` | The port is not in `service.ports` | Use a declared port name or number, or set `paths[].service` when the backend is another Service. |
| NetworkPolicy has no effect | The CNI does not enforce NetworkPolicy | Use a CNI that enforces it; see Prerequisites. |
| `401 Unauthorized` pulling the chart from ECR | Registry token expired (12 hours) or missing IAM permission | Run `helm registry login` again; check the consumer permissions above. |
