# Changelog: universal-app

Versions before 2.0.0 are described in `README.md` (Upgrade notes) and `docs/DECISIONS.md` of k8s-platform.

## 2.1.0 (2026-11-30, not yet published)

First 2.x release: **2.0.0 was never published and is withdrawn** (no registry, no consumer); every 2.0.0 item below is part
of 2.1.0. Upgrade from 1.4.x directly to 2.1.0. Source: remediation of the 2026-11-30 audit (`kubernetes/docs/audit/`,
tracker `kubernetes/docs/remediation/08-FINDING-TRACKER.md`).

### Fixed

- **F-01: securityContext leak between containers** (present since 1.3.0). An init container or sidecar with its own
  `securityContext` merged its keys into the securityContext of container `app` and of every container that inherits it:
  `ternary . (merge (dict "securityContext" $containerSC) .) ...` evaluated `merge` for every container (Go templates
  evaluate all arguments) and sprig `merge` writes into the shared map. A sidecar with `runAsUser: 1337`, `privileged`,
  `capabilities.add` or `seccompProfile: Unconfined` changed `app`. Now each container gets an independent deep copy;
  values are never modified. Regression tests: `tests/validate.sh` "F-01 ..." (25 cases on Deployment, worker, Job, CronJob).

- **extraObjects allowlist bypass through hidden YAML documents** (round-3 review, present since the 2.0.0 allowlist). The
  check split items on lines that are exactly `---` and read one document per piece, while Helm splits on any line starting
  with `---`: `--- {kind: ClusterRoleBinding ...}`, `--- # comment` or `---\r\n` emitted an unchecked object (cluster RBAC,
  Pods, NetworkPolicies...). Such a separator now fails the render (`contains a document separator`).
- **extraObjects emits only what it checked** (round-4 review): an allowed kind carrying an `items` field (Kubernetes decodes
  any object with `items` as a list, Helm flattens it at install) smuggled cluster RBAC and workloads; CR-only line endings and
  `...` markers hid further documents. Now: an object with `items` fails, `\r` and `...` fail, and the template emits
  `toYaml` of each checked object instead of the raw text, so Helm can only receive validated documents. Visible change:
  extraObjects output is re-serialized (sorted keys, normalized quoting, a `kind: List` is emitted as its items); the platform
  renders are semantically identical (yq `sort_keys` comparison, dev and staging of all repos).
- **tpl in extraObjects may not change `.Values` / `.Release`** (round-5 review, present since tpl was applied to
  extraObjects): `tpl` runs with the live root context, so `{{ $_ := set .Values "namespaceOverride" "kube-system" }}` or
  `set .Release "Namespace" ...` in an item moved the workloads rendered afterwards (Deployment) to another namespace, and
  `set .Values "platform" ...` granted the egress exception, all after the schema and the helmfile checks. Every tpl call is
  now wrapped in a before/after comparison of `.Values` and `.Release`; any change fails. Reading values stays allowed.
  Note: values emitted from extraObjects go through `fromYaml`/`toYaml`, so integers above 2^53 lose precision and YAML 1.1
  keys such as `y`/`on` become `"true"` — the same coercion Helm's own manifest parser applies to raw YAML.
- **No `lookup` in extraObjects templates** (round-6 review): `lookup` would read the live cluster with the deploy identity
  at install/upgrade (other applications' Secrets, Helm release records) and could copy the result into an allowed object.
  An item that contains template delimiters and the word `lookup` fails (conservative: the word in plain data next to a
  template expression is refused too; split such an item). `docs/ARCHITECTURE.md` already said "no lookup".

- **F1: numbers in exponent form** (fix-deploy-2.1, deep audit DA-2, present before 2.1.0). Helm reads numbers from values
  files as float64; `toString` prints those from 1e6 upwards in exponent form, so `env`, `configMap.data` and
  `secret.stringData` received `1.048576e+07` for `10485760` and `1.2345678e+07` for a PIN `12345678` (`--set` gives int64
  and hid it). New helper `universal-app.str`: strings unchanged, booleans `true`/`false`, numbers in full decimal form
  (JSON form). Fails instead of rendering a wrong value: an integer beyond 2^53 (already rounded by the values parser),
  a number below 1e-6 (no plain decimal form), a non-string in `secret.data` (base64 text; plain values go to
  `stringData`, which the API server encodes). Consumer renders of dev/staging are byte-identical to before.
- **F2: shared topologySpreadConstraints selector leak** (deep audit DA-1, present since topologySpreadConstraints got
  the automatic selector). `merge (dict) . (dict "labelSelector" ...)` wrote into the shared item when it already had a
  `labelSelector`, so every workload rendered after the first spread on the first workload's pods. Items are deep-copied
  before the merge, and a `labelSelector` in the shared list fails (see Breaking 6).
- **F3: fields silently dropped by an older API server** (deep audit potential risk). `trafficDistribution`,
  `resizePolicy`, `successPolicy` and five other fields (README "Fields that need a newer Kubernetes") rendered for
  every Kubernetes >= 1.30 although their feature gate is off by default on some of those versions; an API server
  without the gate drops the field and reports nothing. They now render only from their GA release (see Breaking 7).

### Breaking (relative to 1.4.x, in addition to the 2.0.0 list)

1. **Egress rules need a destination** (F-08). A `networkPolicy.egress` rule without `to` allowed its ports to every IP,
   the Internet included; it now fails unless `networkPolicy.allowEgressToAnyDestination: true`. So do an `ipBlock` wider
   than IPv4 /8 or IPv6 /16 (`0.0.0.0/0`, `::/0`), in `egress` or in `dnsTo`, and `dnsTo: []` (review R-05). The flag
   itself needs `platform.egressException: true`, which only the platform layer sets. The width is summed over every peer of
   every egress rule and `dnsTo` (more than one IPv4 /8 or one IPv6 /16 in total fails; IPv4-mapped `::ffff:` counts as IPv4),
   so splitting `0.0.0.0/0` into narrower blocks does not pass (round-3 review).
5. **NetworkPolicy in `extraObjects` (app mode) needs `platform.egressException: true`** (was allowed in the 2.0.0
   allowlist): a hand-written policy can allow any egress. Checked after `tpl` and `List` expansion.
2. **DNS egress goes to the cluster DNS only** (F-08): new `networkPolicy.dnsTo`, default the kube-system pods labelled
   `k8s-app: kube-dns` (was: port 53 to any destination). Node-local DNS: add its `ipBlock`; `[]` restores the old rule.
3. **A PDB that blocks drains fails** (F-19): `minAvailable` ≥ replicas (≥ `autoscaling.minReplicas` with the HPA; a
   percentage is rounded up like Kubernetes does, so 50% of 1 replica blocks), or `maxUnavailable: 0`, main and workers;
   0 replicas never count as blocking. Exception: `podDisruptionBudget.allowBlockingDrain: true`.
4. **Ingress TLS covers every rule host** (F-20): with `ingress.tls` set, a host absent from all `tls[].hosts` fails
   (a `*.domain` entry covers one label; a tls entry without `hosts` covers every host, as the controller matches it by
   the certificate's names).

6. **No `labelSelector` in the shared `topologySpreadConstraints`** (F2): it fails with `labelSelector is set in the
   shared topologySpreadConstraints`. Each workload already gets its own selector; a custom selector goes in
   `<workload>.topologySpreadConstraints` (the workload's selector labels are added to it, as before).
7. **Version-gated fields** (F3): `trafficDistribution` (PreferClose >= 1.33, PreferSameZone/PreferSameNode >= 1.35),
   `resizePolicy` (>= 1.35), `successPolicy` (>= 1.33), `podSecurityContext.seLinuxChangePolicy` (>= 1.36),
   `lifecycle.*.sleep.seconds: 0` (>= 1.34), `autoscaling.behavior.*.tolerance` (>= 1.37) fail below that version
   (`needs Kubernetes >= X, but the target is Y`); `podSecurityContext.supplementalGroupsPolicy` and `lifecycle.stopSignal`
   (not GA in 1.37) always need an opt-in. Opt-in for a cluster that enables the gate: `compatibility.allowBeforeGA`.
   Render with the cluster's real version (`--kube-version`, helmfile `kubeVersion`).
8. **Images are pinned at render time** (FU-13): `image.tag: latest` (any case) or a blank tag fails unless `image.digest`
   is set (main, worker, job, cronJob image); an init container or sidecar image without a tag, or with the tag `latest`,
   and without `@sha256:` fails (`workload <w>, container <c>: image ... has no tag`). Same rule as the platform policy
   `require-pinned-images`, which refused these at CI and admission already: values that deployed before still render.

### Added

- `networkPolicy.dnsTo`, `networkPolicy.allowEgressToAnyDestination`, `podDisruptionBudget.allowBlockingDrain` (and per worker),
  `platform.egressException` (platform layer only, never rendered).
- `compatibility.allowBeforeGA` (F3): ids of version-gated fields allowed before their GA release.
- README: "Chart requirements" (what the chart needs) split from "Cluster requirements managed by the platform"
  (Kyverno, VAP, PSA restricted + `part-of` namespaces: the platform's guards, not a condition for the chart to run) (F4).

### Changed

- `tests/validate.sh` validates CRD-backed objects (ServiceMonitor, HTTPRoute, ExternalSecret...) against the CRDs catalog
  pinned like `scripts/validate-repo.sh` instead of skipping them (`-ignore-missing-schemas` removed, F-30).
- Examples 10 and 17: egress rules have explicit (example) destinations.
- Every example passes the platform policies (`policy/kyverno`, FU-13): `resources` on every container of every workload
  (Jobs and CronJobs included, they inherit nothing from `deployment`) and a `readinessProbe` on every long-running
  workload. `tests/validate.sh` step 5 runs `kyverno apply` on every example and version (skipped without kyverno).
- README/values.yaml: `resources` and probes are not inherited from `deployment` by workers, Jobs and CronJobs.

Platform check (2026-11-30): k8s-deploy dev/staging renders differ from 2.0.0 only by the DNS `to`, the egress destinations
added to orders-api values, and (dev) the PSA enforce labels of the environment change; k8s-cluster-infra dev/staging differ
only by the new VAP `kp-service-exposure`. Evidence: `kubernetes/docs/remediation/evidence/renders/`.

## 2.0.0 (2026-11-27, withdrawn: never published, superseded by 2.1.0)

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
