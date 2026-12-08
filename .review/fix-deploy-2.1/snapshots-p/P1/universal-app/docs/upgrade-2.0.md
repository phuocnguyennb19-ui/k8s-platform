# Upgrading universal-app from 1.4.x to 2.0.0

What changed and why: [`CHANGELOG.md`](../CHANGELOG.md). Decision: D64 in k8s-platform `docs/DECISIONS.md`.
Every command here is offline: run it with `KUBECONFIG=/dev/null` so nothing can reach a cluster by accident.

## Who has to do something

| Release | Repo | Change needed |
|---|---|---|
| Applications (`deploy/<env>/<app>`, `services/<env>/<svc>` on universal-app) | k8s-deploy, k8s-platform-service | none if the self-checks below pass (true for every app on 2026-11-27) |
| `namespaces-apps` | k8s-deploy | infrastructure mode |
| `namespaces-services` | k8s-platform-service | infrastructure mode |
| `namespaces-infra`, `cluster-issuers` | k8s-cluster-infra | infrastructure mode |
| `platform-rbac` (tier bootstrap), `platform-vap` (tier bootstrap-policy) | k8s-cluster-infra | infrastructure mode; applied by the cluster admin |
| 4.x rollback layout (`k8s-platform/helmfile.yaml.gotmpl`, `scripts/verify.sh`, `scripts/e2e.sh`) | k8s-platform | never point it at 2.0.0: its `namespaces` release needs infrastructure mode and that layout is frozen |

The platform repos get two patches each (k8s-platform `.review/chart-2.0/external-patches/`):

- `<repo>--01-extraobjects-infrastructure-mode.patch`: the helmfile sets `platform.extraObjects.mode: infrastructure` on
  its object-carrier releases **only when the chart is 2.x** (pinned `appChart.version` >= 2.0.0, or a local `APP_CHART`
  whose schema knows the key). With chart 1.x it changes nothing, so it can be merged first, on its own. k8s-deploy and
  k8s-platform-service also refuse a `platform` key in application values (the mode is the platform's decision).
- `<repo>--02-pin-2.0.0-dev-staging.patch`: `appChart.version` 1.4.1 → 2.0.0 in `environments/dev.yaml` and
  `environments/staging.yaml`. Prod is not included.

## Deprecations (still rendered in 2.x)

| What | Where | Replacement (roadmap) |
|---|---|---|
| `SecretStore` in `extraObjects` of an application release | `orders-api` (k8s-deploy, all envs) | a ClusterSecretStore or per-namespace SecretStore provisioned by the platform; the app keeps only `ExternalSecret` |
| `ServiceAccount` in `extraObjects` with `eks.amazonaws.com/role-arn` (or the GKE/Azure equivalent) | `orders-api` (k8s-deploy, all envs) | workload identity provisioned and bound by the platform per environment |

`helm upgrade` prints a DEPRECATED notice for each; nothing changes in the manifests. Removal waits for the platform side.

## Also refused since 2.0.0: externalIPs and Service types

`externalIPs` fails on every Service of the chart and in `extraObjects` (both modes); in the `app` mode a Service in
`extraObjects` must be `ClusterIP` (headless included). No platform consumer uses either (checked 2026-11-27).
Self-check: `grep -rn -e externalIPs -e 'kind: Service' deploy/<env> services/<env>`.

## Required order

Platform runbook with every step, check, failure sign and rollback (prod 1.4.1 first, then the second layer, publish,
dev, staging, prod, version-gate removal, salt): k8s-platform `docs/rollout-2.0.md`.

1. Merge patch **01** in k8s-cluster-infra, k8s-platform-service and k8s-deploy (no output change while the pin is 1.x).
2. Publish chart 2.0.0 (tag `universal-app-v2.0.0`).
3. Per environment, dev first, then staging, then prod, and per repo in deploy order:
   1. Run the checks below for that environment.
   2. Raise the pin (patch **02**, or the Renovate MR).
   3. k8s-cluster-infra: the admin applies `platform-rbac` (`helmfile-deploy.sh <env> bootstrap`) and then `platform-vap`
      (`helmfile-deploy.sh <env> bootstrap-policy`); the pipeline applies `namespaces-infra` and `cluster-issuers`.
   4. Then k8s-platform-service, then k8s-deploy.

**Never raise the pin to 2.0.0 in a repo without patch 01.** Its object-carrier releases then fail to render (`extraObjects[0]
renders a Namespace (v1), a cluster-scoped kind ...`). Nothing is applied in that case (Helmfile fails before diff/apply),
but the pipeline is blocked until patch 01 is in. Raising the pin with patch 01 switches the mode in the same change.

## Checks before raising the pin in an environment

Run in each platform repo, with patch 01 applied, `<env>` = the environment, `<chart-2.0.0>` = a local copy of the chart
(for example `../k8s-platform/charts/universal-app` at tag `universal-app-v2.0.0`), `<chart-current>` = the chart version
the environment uses now.

```bash
export KUBECONFIG=/dev/null

# 1. Cluster version: kubeVersion must be >= 1.30.0.
grep -n '^kubeVersion' environments/<env>.yaml

# 2. Same output with the new chart (only helm.sh/chart may differ), for every release of the repo.
APP_CHART=<chart-current> helmfile -e <env> template --skip-deps > /tmp/old.yaml
APP_CHART=<chart-2.0.0>   helmfile -e <env> template --skip-deps > /tmp/new.yaml
diff <(sed 's/universal-app-[0-9.]*/universal-app-X/' /tmp/old.yaml) <(sed 's/universal-app-[0-9.]*/universal-app-X/' /tmp/new.yaml)

# 2b. k8s-cluster-infra only: bootstrap tiers render only with an explicit selector.
for sel in tier=bootstrap tier=bootstrap-policy; do
  APP_CHART=<chart-current> helmfile -e <env> --selector $sel template --skip-deps > /tmp/old-$sel.yaml
  APP_CHART=<chart-2.0.0>   helmfile -e <env> --selector $sel template --skip-deps > /tmp/new-$sel.yaml
  diff <(sed 's/universal-app-[0-9.]*/universal-app-X/' /tmp/old-$sel.yaml) <(sed 's/universal-app-[0-9.]*/universal-app-X/' /tmp/new-$sel.yaml)
done

# 3. Application values that 2.0.0 refuses (any hit: read CHANGELOG "Breaking" for the fix).
grep -rn -e 'platform:' -e 'hostPath' -e 'extraPodSpec' deploy/<env> services/<env> 2>/dev/null
APP_CHART=<chart-2.0.0> helmfile -e <env> lint --skip-deps

# 4. Repository validation of the platform (template, kubeconform, policy...), from the repo directory.
APP_CHART=<chart-2.0.0> ../k8s-platform/scripts/validate-repo.sh --only schema:<env>,template:<env>,kubeconform:<env>,policy:<env> <env>
```

Prod is pinned to 1.3.0: moving it to 2.0.0 also brings the 1.4.0 changes (README "Upgrade notes: 1.4.0"). Claude does not
run `-e prod`; the operator runs the checks above with `-e prod`.

## Rollback

Set `appChart.version` back to the previous version in `environments/<env>.yaml` (Git revert of patch 02). Patch 01 switches
the mode off by itself with chart 1.x, so it can stay. Objects rendered by both versions are identical apart from
`helm.sh/chart`, so a rollback changes no resource.
