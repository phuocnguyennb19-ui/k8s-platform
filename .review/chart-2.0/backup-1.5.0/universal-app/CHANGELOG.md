# Changelog: universal-app

Versions before 1.5.0 are described in `README.md` (Upgrade notes) and `docs/DECISIONS.md` of k8s-platform.

## 1.5.0 (2026-11-27)

Review of 1.4.1 (`.review/chart-1.5/` in k8s-platform). Version 1.5.0 although some changes are stricter: decision
D63 in `docs/DECISIONS.md` (no platform consumer is affected: all render byte-identical except `helm.sh/chart`).

Self-check for any change below: render your values with 1.4.1 and 1.5.0 and compare.

```bash
helm template <app> oci://<registry>/universal-app --version 1.4.1 -n <ns> -f values.yaml > old.yaml
helm template <app> oci://<registry>/universal-app --version 1.5.0 -n <ns> -f values.yaml > new.yaml
diff old.yaml new.yaml     # expected: helm.sh/chart, plus the items below that apply to your values
```

### Breaking/Stricter

Values that rendered with 1.4.1 and now fail. Each failure names the key; nothing changes silently.

- **`extraPodSpec` is an allowlist** (shared and per workload, every `deployment.kind`): `dnsConfig`, `dnsPolicy`,
  `enableServiceLinks`, `hostAliases`, `readinessGates`, `setHostnameAsFQDN`. 1.4.1 refused 14 chart-managed fields and
  passed everything else, including `nodeName`, `schedulerName`, `hostNetwork`, `hostPID`, `hostIPC`, `hostUsers`,
  `serviceAccount` (deprecated alias that bypassed the `serviceAccountName` refusal), `runtimeClassName`,
  `shareProcessNamespace`, `preemptionPolicy`, `ephemeralContainers`, `overhead`, `os`, `resourceClaims`, `schedulingGates`.
  - Self-check: `grep -rn -A20 extraPodSpec <values>`; the render fails with
    `extraPodSpec.<field> is not allowed in <workload>` or `... is managed by the chart; set it through its own value instead (<key>)`.
  - Fix: chart-managed fields → the key in the message. Other fields are not exposed; if one is really needed, ask the
    platform team (a dedicated, reviewed key is the way to add it).
- **`hostPath` volumes fail** in `volumes`, `extraVolumes` and every `<workload>.volumes`.
  - Self-check: `grep -rn hostPath <values>`. Fix: `persistence`, a `volumeClaimTemplate`, `emptyDir`, `configMap`,
    `secret` or a projected volume.
- **Pods and pod controllers fail in `extraObjects`** (`Pod`, `PodTemplate`, `ReplicationController`, `ReplicaSet`,
  `Deployment`, `StatefulSet`, `DaemonSet`, `Job`, `CronJob`, also inside a `List`, after `tpl`).
  - Self-check: `extraObjects[<i>] renders a <Kind>`. Fix: move the workload to `workers.<key>`, `jobs.<key>`,
    `cronJobs.<key>` or `deployment.kind`.
- **HPA `Utilization` target without the matching request on container `app` fails** (main and workers): the CPU/memory
  percentages, a `Resource` metric, a `ContainerResource` metric on `app`, or no metrics at all (Kubernetes then uses
  80% CPU). Such an HPA reported `missing request` and never scaled.
  - Self-check: `... scales on <cpu|memory> utilization but container app has no <path>.resources.requests.<res>`.
  - Fix: set `resources.requests.<res>`; or, when a LimitRange supplies default requests,
    `autoscaling.allowMissingRequests: true` (`workers.<key>.autoscaling.allowMissingRequests` for a worker).
- **PDB on `deployment.kind: DaemonSet` fails**: drain skips DaemonSet pods, so the PDB protected nothing.
  - Fix: remove `podDisruptionBudget.enabled`.
- **Ingress and HTTPRoute ports are checked against the chart's Service.** `ingress.hosts[].paths[].port` (when
  `paths[].service` is empty or the chart's Service): a number must be one of `service.ports[].port`, a name one of
  `service.ports[].name`. Names must be DNS-1035 labels of at most 15 characters (schema, and the template under
  `--skip-schema-validation`). HTTPRoute `backendRefs[].port`: a non-numeric string fails (no named ports in Gateway API);
  a backendRef to the chart's Service must use one of `service.ports[].port`.
  - Self-check: `ingress.hosts[i].paths[j].port ... is not a port ... of Service <name>`.
  - Fix: use a declared port, or set `paths[].service` when the backend is another Service.

### Added

- `autoscaling.allowMissingRequests` (and per worker), default `false`. Not rendered.
- `platform.checksumSalt` (string, at least 16 characters, no default): salts the `checksum/secret` pod annotation, which
  1.4.1 computed as an unsalted sha256 of the `secret` block (readable by anyone allowed to read pods). Never rendered.
  Unset: the 1.4.1 hash is kept (no rollout on upgrade) and the install NOTES print a warning. Setting or changing it
  rolls every pod that uses the chart Secret once.
  - Self-check: `helm template ... | grep checksum/secret` is unchanged without the salt and different with it;
    `helm template ... | grep -c <salt>` is 0.
- `templates/NOTES.txt` (the checksumSalt warning; printed by `helm install/upgrade`, not part of the manifests).

### Changed

- A worker with its own `workers.<key>.image.tag` gets that tag as `app.kubernetes.io/version` on its Deployment,
  Service, HPA and PDB (1.4.1: the shared tag). Same sanitizing as before (invalid characters → `_`, at most 63
  characters). Not a selector label: no recreation, metadata-only change. Jobs, CronJobs and the main workload keep the
  shared tag.
  - Self-check: the only expected diff is that label on the worker's objects.
- `examples/09-init-sidecars.yaml` no longer sets `shareProcessNamespace` (outside the allowlist).
- Documentation: `podAntiAffinityPreset` of a workload replaces the shared block whole (behavior unchanged since 1.0;
  now documented and tested). A worker that needs the shared `topologyKey` repeats it.

### Fixed

- Ingress `paths[].port` given as a string of digits (`"8080"`) rendered `port: {name: "8080"}`, which the API server
  rejects; it now renders `port: {number: 8080}`. HTTPRoute `backendRefs[].port: "8080"` now renders `8080`.
