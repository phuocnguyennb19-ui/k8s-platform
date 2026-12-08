# Changelog: universal-app

Versions before 2.0.0 are described in `README.md` (Upgrade notes) and `docs/DECISIONS.md` of k8s-platform.

## 2.0.0 (2026-11-27, not yet published)

MAJOR release (D64 in k8s-platform `docs/DECISIONS.md`): every breaking change of the 1.4.1 review in one version.
1.5.0 was prepared (D63) but never published; its changes are part of 2.0.0. Step-by-step upgrade from 1.4.x:
[`docs/upgrade-2.0.md`](docs/upgrade-2.0.md).

Self-check for any item below: render your values with the old and the new chart and compare (offline, no cluster).

```bash
export KUBECONFIG=/dev/null
helm template <app> oci://<registry>/universal-app --version 1.4.1 -n <ns> -f values.yaml > old.yaml
helm template <app> oci://<registry>/universal-app --version 2.0.0 -n <ns> -f values.yaml > new.yaml
diff old.yaml new.yaml     # expected: helm.sh/chart, plus the items below that apply to your values
```

Platform check (2026-11-27): the application releases of k8s-deploy (`orders-api`, `grafana`) and every fixture render
byte-identical to 1.4.1 except `helm.sh/chart`. The six platform releases that carry objects through `extraObjects` render
byte-identical once they set the infrastructure mode (item 1).

### Breaking

1. **`extraObjects` is an allowlist of kinds** (kind + API group), in two modes set by `platform.extraObjects.mode`.
   - `app` (default): `ConfigMap`, `Secret` (not of type `kubernetes.io/service-account-token`), `Service`,
     `ServiceAccount`, `PersistentVolumeClaim`, `NetworkPolicy` (networking.k8s.io), `ExternalSecret` and `SecretStore`
     (external-secrets.io). `metadata.namespace`, when set, must be the release namespace. Everything else fails: RBAC
     (`Role`, `RoleBinding`, `ClusterRole`, `ClusterRoleBinding`), webhooks and admission (`MutatingWebhookConfiguration`,
     `ValidatingWebhookConfiguration`, `ValidatingAdmissionPolicy` and its binding), `CustomResourceDefinition`, every
     cluster-scoped kind (`Namespace`, `ClusterIssuer`, `PriorityClass`...), and every kind not listed, custom resources
     that create pods included (KEDA `ScaledJob`, Argo `Rollout`...).
   - `infrastructure`: the app kinds plus `Namespace`, `Role`, `RoleBinding`, `ClusterRole`, `ClusterRoleBinding`,
     `ValidatingAdmissionPolicy`, `ValidatingAdmissionPolicyBinding`, `ClusterIssuer` (cert-manager.io), in any namespace.
     Still an allowlist. Set only by the platform layer (the helmfile of a platform repo), never in application values.
   - Both modes: Pods and pod controllers fail (`Pod`, `PodTemplate`, `ReplicationController`, `ReplicaSet`, `Deployment`,
     `StatefulSet`, `DaemonSet`, `Job`, `CronJob`, also inside a `List`, after `tpl`).
   - **Who is affected**: releases that use the chart as an object carrier: `namespaces-apps` (k8s-deploy),
     `namespaces-services` (k8s-platform-service), `namespaces-infra`, `platform-rbac`, `platform-vap`, `cluster-issuers`
     (k8s-cluster-infra). Application releases that keep to the kinds above are not affected.
   - **Self-check**: `extraObjects[<i>] renders a <Kind> (<apiVersion>) ...` (the message says why and what to use), or
     `... with metadata.namespace "<ns>", but this release deploys to "<release ns>"`.
   - **Fix**: platform releases: set `platform: {extraObjects: {mode: infrastructure}}` from the platform helmfile **in the
     same change** that raises the pin to 2.0.0 (chart 1.x rejects the key). Ready patches for the three platform repos switch
     the flag on automatically with the pin (`docs/upgrade-2.0.md`). Applications: RBAC through `rbac.rules` /
     `rbac.clusterRoles`; workloads through `deployment`, `workers`, `jobs`, `cronJobs`; drop `metadata.namespace`;
     another kind: ask the platform team for a reviewed chart change.
2. **Kubernetes 1.30 or newer** (`kubeVersion: ">=1.30.0-0"`, was `>=1.25.0-0`).
   - **Who is affected**: clusters older than 1.30. Every platform environment is 1.30.0 (`environments/*.yaml`).
   - **Self-check**: `chart requires kubeVersion: >=1.30.0-0 which is incompatible with Kubernetes v1.29...`.
   - **Fix**: upgrade the cluster, or stay on 1.4.x there.
3. **`extraPodSpec` is an allowlist**: `dnsConfig`, `dnsPolicy`, `enableServiceLinks`, `hostAliases`, `readinessGates`,
   `setHostnameAsFQDN` (shared and per workload, every `deployment.kind`; checked by the template, also with
   `--skip-schema-validation`). 1.4.1 refused 14 chart-managed fields and passed everything else, including `nodeName`,
   `schedulerName`, `hostNetwork`, `hostPID`, `hostIPC`, `hostUsers`, `serviceAccount` (deprecated alias that bypassed the
   `serviceAccountName` refusal), `runtimeClassName`, `shareProcessNamespace`, `preemptionPolicy`, `ephemeralContainers`,
   `overhead`, `os`, `resourceClaims`, `schedulingGates`.
   - **Who is affected**: values that set any other field in `extraPodSpec`. Platform: none (only `examples/09`, changed).
   - **Self-check**: `extraPodSpec.<field> is not allowed in <workload>` or
     `extraPodSpec.<field> is managed by the chart; set it through its own value instead (<key>)`.
   - **Fix**: chart-managed fields → the key in the message; other fields are not exposed (a reviewed chart key is the way
     to add one).
4. **`hostPath` volumes fail** in `volumes`, `extraVolumes` and every `<workload>.volumes`.
   - **Who**: values mounting node paths. Platform: none. **Self-check**: `volume "<name>" of <workload> is a hostPath volume`.
   - **Fix**: `persistence`, a `volumeClaimTemplate`, `emptyDir`, `configMap`, `secret` or a projected volume.
5. **HPA utilization target without the matching request on container `app` fails** (main and workers): the CPU/memory
   percentages, a `Resource` metric, a `ContainerResource` metric on `app`, or no metrics at all (Kubernetes then uses
   80% CPU). Such an HPA reported `missing request` and never scaled.
   - **Who**: `autoscaling.enabled` without `resources.requests`. Platform: none.
   - **Self-check**: `... scales on <cpu|memory> utilization but container app has no <path>.resources.requests.<res>`.
   - **Fix**: set the request; or `autoscaling.allowMissingRequests: true` (`workers.<key>.autoscaling.allowMissingRequests`)
     when a LimitRange supplies default requests.
6. **PDB on `deployment.kind: DaemonSet` fails**: drain skips DaemonSet pods, so the PDB protected nothing.
   - **Who**: DaemonSet releases with `podDisruptionBudget.enabled`. Platform: none. **Fix**: remove it.
7. **Ingress and HTTPRoute ports are checked against the chart's Service.** `ingress.hosts[].paths[].port` (backend = the
   chart's Service): a number must be one of `service.ports[].port`, a name one of `service.ports[].name`; names must be
   DNS-1035 labels of at most 15 characters. HTTPRoute `backendRefs[].port`: a non-numeric string fails; a backendRef to the
   chart's Service must use one of `service.ports[].port`.
   - **Who**: ports that point nowhere. Platform: none (every port is `http`).
   - **Self-check**: `ingress.hosts[i].paths[j].port ... is not a port ... of Service <name>`.
   - **Fix**: use a declared port, or set `paths[].service` when the backend is another Service.

8. **`externalIPs` is refused** on every Service the chart renders (`service`, `workers.<key>.service`) and on Services
   in `extraObjects`, in both modes (CVE-2020-8554: whoever sets `externalIPs` intercepts traffic to those IPs inside the
   cluster). In the `app` mode, a Service in `extraObjects` must also be `ClusterIP` (headless included): `NodePort`,
   `LoadBalancer` and `ExternalName` fail. The chart's own `service.type` is unchanged.
   - **Who is affected**: values with `service.externalIPs` or Services in `extraObjects`. Platform: none (inventory
     2026-11-27: no `externalIPs` anywhere, no Service in any `extraObjects`; the only LoadBalancer is the upstream
     ingress-nginx chart).
   - **Self-check**: `Service <name> sets externalIPs, which the chart refuses`, `extraObjects[<i>] is a Service with
     spec.externalIPs`, `extraObjects[<i>] is a Service of type <type>`.
   - **Fix**: expose through the chart's `service` (`type: LoadBalancer`/`NodePort`), `ingress` or `httpRoute`; never
     `externalIPs`.

### Deprecated

- `SecretStore` (external-secrets.io) in `extraObjects` of an application release (`app` mode), and a `ServiceAccount` in
  `extraObjects` with a cloud workload identity annotation (`eks.amazonaws.com/role-arn`, `iam.gke.io/gcp-service-account`,
  `azure.workload.identity/client-id`). Both still render in 2.x; `helm install/upgrade` prints a DEPRECATED notice
  (NOTES, not part of the manifests). Roadmap: the platform provisions secret stores (a ClusterSecretStore, or a
  SecretStore per application namespace) and workload identity per environment; applications declare only
  `ExternalSecret`. The removal is a later major version, after the platform side exists (followup #9 of the release review).
  - **Who**: `orders-api` (k8s-deploy, every env) renders both.
  - **Self-check**: the NOTES of `helm upgrade`, or `helm template` of the chart with the NOTES trick in `tests/validate.sh`.

### Added

- `platform.extraObjects.mode` (`app` | `infrastructure`, default `app`). Not rendered.
- `autoscaling.allowMissingRequests` (and per worker), default `false`. Not rendered.
- `platform.checksumSalt` (string, at least 16 characters, no default): salts the `checksum/secret` pod annotation, which
  1.4.1 computed as an unsalted sha256 of the `secret` block. Never rendered. Unset: the 1.4.1 hash is kept (no rollout
  on upgrade) and the install NOTES print a warning. Setting or changing it rolls every pod that uses the chart Secret once.
- `templates/NOTES.txt` (the checksumSalt warning and the deprecation notices), `docs/upgrade-2.0.md`.

### Changed

- A worker with its own `workers.<key>.image.tag` gets that tag as `app.kubernetes.io/version` on its Deployment, Service,
  HPA and PDB (1.4.1: the shared tag). Not a selector label: metadata only, no recreation.
- `extraObjects`: a `Secret` of type `kubernetes.io/service-account-token` fails in both modes (it mints a long-lived
  token for the ServiceAccount it names).
- Offline checks need no `--api-versions` for built-in APIs any more: the API checks for `autoscaling/v2`, `policy/v1` and
  `networking.k8s.io/v1` are gone (GA on every supported Kubernetes). ServiceMonitor and HTTPRoute still need their CRD API.
- `tests/validate.sh` runs on Kubernetes 1.30.0, 1.30.14 and 1.37.3 by default and is executable.
- `examples/09-init-sidecars.yaml` no longer sets `shareProcessNamespace`.
- Documentation: a workload's `podAntiAffinityPreset` replaces the shared block whole (behavior unchanged since 1.0).

### Fixed

- Ingress `paths[].port` given as a string of digits (`"8080"`) rendered `port: {name: "8080"}`, which the API server
  rejects; it now renders `port: {number: 8080}`. HTTPRoute `backendRefs[].port: "8080"` now renders `8080`.
