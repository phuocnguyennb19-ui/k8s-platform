# Second layer behind the extraObjects allowlist (universal-app 2.0.0) — local, offline

Question (release 2.0, D65): if an application release set `platform.extraObjects.mode: infrastructure` itself (the helmfile
of k8s-deploy refuses the key since patch 01, but values could still reach the chart some other way), what stops the
cluster-scoped, RBAC and admission objects the chart would then render? Level: local (static RBAC evaluation, kyverno CLI
CEL evaluation of the rendered policies). Not API-server or runtime evidence.

```bash
bash tests/second-layer/run.sh dev staging        # from k8s-platform; exit 0 = every case as expected
# APP_CHART, INFRA_DIR, DEPLOY_REPO select the chart / k8s-cluster-infra / k8s-deploy trees (default: next to this repo)
```

Never contacts a cluster (`KUBECONFIG=/dev/null`), never renders prod. Needs kyverno ≥ 1.20, helm, helmfile, yq, python3.

## What it checks

| Section | Layer | Source of truth | Cases |
|---|---|---|---|
| `kyverno` | CI policy step (`scripts/validate-repo.sh policy:<env>` runs `policy/kyverno` on every rendered release except `namespaces-*`) | `policy/kyverno/*.yaml` | `cases-kyverno.tsv`: the 2.0.0 rules `disallow-node-pinning` (nodeName / schedulerName on Pod, Deployment, Job, CronJob) and `disallow-service-externalips`, positive and negative |
| `kyverno-misuse` | same, on a chart render | `app-misuse-values.yaml` rendered with the chart, split per object | Namespace, ClusterRole, ClusterRoleBinding, ValidatingAdmissionPolicy(+Binding), ClusterIssuer and a RoleBinding to `admin` must fail (`disallow-cluster-scoped`, `disallow-admin-bindings`); the Deployment and ServiceAccount pass |
| `rbac:<env>` | RBAC of the app deploy identity (`consumers.k8s-deploy.applyGroup` of `rbac/<env>.yaml`) | render of `platform-rbac` (tier bootstrap) + `namespaces-apps` | `rbac-expectations.tsv`, evaluated by `rbac_check.py` (RBAC matching: wildcards, resourceNames) |
| `vap:<env>` | admission: VAP `kp-boundary-k8s-deploy` of release `platform-vap` | render of `platform-vap` (tier bootstrap-policy) | `cases-vap.tsv` with the requester and namespace objects of `tests/clusterissuer-fence/ctx/` (same harness and CRD shim as that test) |

## Result (2026-11-27, chart 2.0.0, dev + staging): 89 OK, 0 MISMATCH

Conclusion: **RBAC + the existing VAP boundary already are the second layer**; no duplicate policy was added for these kinds.

- The app deploy identity has **no** RBAC to create ClusterRole, ClusterRoleBinding, ValidatingAdmissionPolicy(+Binding),
  webhook configurations, CRDs, ClusterIssuer, PriorityClass, StorageClass or PersistentVolume, cannot `escalate`, and may
  `bind` only `kp-app-writer` / `kp-app-reader` (R-* rows).
- RBAC **does** allow it to create Namespaces (`kp-namespace-writer`) and RoleBindings in any namespace
  (`kp-rolebinding-writer`): the `namespaces-apps` release of the same pipeline needs them. VAP `kp-boundary-k8s-deploy`
  confines both: a Namespace only with `app.kubernetes.io/part-of=k8s-deploy`, every other write only in namespaces carrying
  that label (V-* rows). Pods in such namespaces stay under `kp-pod-security` (selected by the same label).
- Residual, documented: a release of the k8s-deploy pipeline can create a Namespace labelled `part-of=k8s-deploy` and
  RoleBindings to `kp-app-writer/reader` there, which is what `namespaces-apps` does (V-P-NS-OWN). The Namespace must carry
  the platform PSA profile (`rbac/<env>.yaml` `consumers.k8s-deploy.podSecurity`, restricted today); without it the VAP
  denies (V-N-NS-NO-PSA, 2026-12-03).
- The CI policy step refuses every cluster-scoped object and admin binding of an application release even when the chart
  rendered it (kyverno-misuse rows).

New in 2.0.0, CI step only (`validationActions: [Deny]`, the convention of the other `policy/kyverno` files): no rendered
release of k8s-deploy or the fixtures uses `nodeName`, `schedulerName` or `externalIPs` (82 renders checked). The admission
counterpart (a VAP on pods/services) is a followup for k8s-cluster-infra (`rbac/platform-vap.yaml.gotmpl`).
