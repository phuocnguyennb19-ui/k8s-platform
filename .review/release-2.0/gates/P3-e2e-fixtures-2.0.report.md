# E2E report — k8s-platform + universal-app

- Started: 2026-11-27T09:04:41Z · finished: 2026-11-27T09:05:01Z · exit: 0
- Mode: offline · tool: none · cluster: none · context: none
- Chart: local copy .tmp/e2e/charts/1.0.0/universal-app (APP_CHART); g uses state values per env
- Tools: v3.20.1+ga2369ca · helmfile v1.4.2 · yq v4.53.6
- Result: PASS=7 FAIL=0 SKIP=10

| check                        | result | evidence |
|---|---|---|
| render:dev                   | PASS | 28 docs -> .tmp/e2e/rendered/dev.yaml; images: docker.io/busybox:1.37.0 docker.io/nginxinc/nginx-unprivileged:1.27-alpine docker.io/nicolaka/netshoot:v0.14; all containers non-root + readOnlyRootFilesystem; 0 CHANGEME-; hooks Secret orders-api-db(-10) < Job orders-api-migrate(-5); no ESO objects |
| render:namespaces:dev        | PASS | 11 Namespace(s) via extraObjects, chart 2.0.0 (infrastructure mode set by the copy's version gate when 2.x) |
| render:staging               | PASS | 16 docs -> .tmp/e2e/rendered/staging.yaml; images: docker.io/team-finance/report-cron:0.9.1 docker.io/team-orders/orders-api:1.4.2 docker.io/team-payments/payments-api:3.1.0; all containers non-root + readOnlyRootFilesystem; 3 CHANGEME- left on purpose: CHANGEME-aws-account-id CHANGEME-base-domain CHANGEME-orders-api-secrets-staging (orders-api ESO hooks kept as in staging) |
| render:namespaces:staging    | PASS | 8 Namespace(s) via extraObjects, chart 2.0.0 (infrastructure mode set by the copy's version gate when 2.x) |
| a                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only a |
| b                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only b |
| c                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only c |
| d                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only d |
| e                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only e |
| f                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only f |
| g:chart-version-per-env      | PASS |  dev: helm.sh/chart=universal-app-1.1.0 (helmfile list version=1.1.0); staging: helm.sh/chart=universal-app-1.0.0 (helmfile list version=1.0.0); original chart still 2.0.0 |
| h:auto-discovery             | PASS | new dirs deploy/<env>/e2e-hello -> release in dev staging (renders: Deployment Service ServiceAccount ); dev-only e2e-sts + debug-tools absent from the other envs; helmfile.yaml.gotmpl sha256 unchanged (79fe20f5d070..); dev=[e2e-hello e2e-sts orders-api]; staging=[e2e-hello orders-api]; |
| i                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only i |
| j                            | SKIP | needs temp cluster (--offline-only) — run: scripts/e2e.sh --only j |
| k:render:staging             | PASS | client-side, 16 docs in .tmp/e2e/rendered/k-staging/: apiVersion in EKS 1.30 allowlist, kind/name set, namespace absent or = release namespace; CronJob=1 Deployment=2 ExternalSecret=1 HorizontalPodAutoscaler=1 Ingress=1 Job=1 PodDisruptionBudget=1 SecretStore=1 Service=2 ServiceAccount=4 ServiceMonitor=1 |
| k:server-dry-run:staging     | SKIP | needs temp cluster — run: scripts/e2e.sh --only k (kubeconform not used: schemas need a download) |
| l:helm4                      | SKIP | HELM4_BIN not set (Helm 3 used everywhere: v3.20.1+ga2369ca) — run: HELM4_BIN=/path/to/helm4 scripts/e2e.sh --only l |

## Details

### render — Render dev/staging/prod with e2e overlay

Commands (deduplicated, in order):

```
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/deploy APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e dev -l chart=universal-app,source=local template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e dev -l app=namespaces template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l chart=universal-app,source=local template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l app=namespaces template --skip-deps --skip-refresh)
```

- **PASS** `render:dev`: 28 docs -> .tmp/e2e/rendered/dev.yaml; images: docker.io/busybox:1.37.0 docker.io/nginxinc/nginx-unprivileged:1.27-alpine docker.io/nicolaka/netshoot:v0.14; all containers non-root + readOnlyRootFilesystem; 0 CHANGEME-; hooks Secret orders-api-db(-10) < Job orders-api-migrate(-5); no ESO objects
- **PASS** `render:namespaces:dev`: 11 Namespace(s) via extraObjects, chart 2.0.0 (infrastructure mode set by the copy's version gate when 2.x)
- **PASS** `render:staging`: 16 docs -> .tmp/e2e/rendered/staging.yaml; images: docker.io/team-finance/report-cron:0.9.1 docker.io/team-orders/orders-api:1.4.2 docker.io/team-payments/payments-api:3.1.0; all containers non-root + readOnlyRootFilesystem; 3 CHANGEME- left on purpose: CHANGEME-aws-account-id CHANGEME-base-domain CHANGEME-orders-api-secrets-staging (orders-api ESO hooks kept as in staging)
- **PASS** `render:namespaces:staging`: 8 Namespace(s) via extraObjects, chart 2.0.0 (infrastructure mode set by the copy's version gate when 2.x)

Log: `.tmp/e2e/logs/render.log`

### a — helmfile -e dev apply (all releases)

- **SKIP** `a`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only a

### b — Smoke HTTP via Service and Ingress/HTTPRoute

- **SKIP** `b`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only b

### c — Workload kinds + migration hook order

- **SKIP** `c`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only c

### d — HPA, PDB, SA, RBAC, NetworkPolicy, ServiceMonitor

- **SKIP** `d`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only d

### e — Idempotency (diff empty after 2nd apply)

- **SKIP** `e`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only e

### f — Checksum restart vs no restart

- **SKIP** `f`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only f

### g — Chart version per env

Commands (deduplicated, in order):

```
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/deploy helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.chart-1.1.0.yaml -e dev -l name=payments-api template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/deploy helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.chart-1.1.0.yaml -e dev -l name=payments-api list --output json)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.chart-1.0.0.yaml -e staging -l name=payments-api template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.chart-1.0.0.yaml -e staging -l name=payments-api list --output json)
```

- **PASS** `g:chart-version-per-env`:  dev: helm.sh/chart=universal-app-1.1.0 (helmfile list version=1.1.0); staging: helm.sh/chart=universal-app-1.0.0 (helmfile list version=1.0.0); original chart still 2.0.0

Log: `.tmp/e2e/logs/g.log`

### h — Auto-discovery

Commands (deduplicated, in order):

```
rsync -a k8s-platform/ .tmp/e2e/h/k8s-platform/ && rsync -a <DEPLOY_DIR>/ .tmp/e2e/h/k8s-platform/deploy/
(cd .tmp/e2e/h/k8s-platform && APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/h/k8s-platform/tests/fixtures/e2e/state-values.yaml -e dev -l chart=universal-app,source=local list --output json)
add deploy/{dev,staging,prod}/e2e-hello/ and deploy/dev/e2e-sts/   (in the h copy; no helmfile edit)
(cd .tmp/e2e/h/k8s-platform && APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/h/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l chart=universal-app,source=local list --output json)
(cd .tmp/e2e/h/k8s-platform && APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/h/k8s-platform/tests/fixtures/e2e/state-values.yaml -e dev -l name=e2e-hello template --skip-deps --skip-refresh)
```

- **PASS** `h:auto-discovery`: new dirs deploy/<env>/e2e-hello -> release in dev staging (renders: Deployment Service ServiceAccount ); dev-only e2e-sts + debug-tools absent from the other envs; helmfile.yaml.gotmpl sha256 unchanged (79fe20f5d070..); dev=[e2e-hello e2e-sts orders-api]; staging=[e2e-hello orders-api];

Log: `.tmp/e2e/logs/h.log`

### i — Remove service (installed: false)

- **SKIP** `i`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only i

### j — Rollback after bad image

- **SKIP** `j`: needs temp cluster (--offline-only) — run: scripts/e2e.sh --only j

### k — Staging/prod render + server dry-run

Commands (deduplicated, in order):

```
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l chart=universal-app,source=local list --output json)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l name=orders-api template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l name=payments-api template --skip-deps --skip-refresh)
(cd .tmp/e2e/k8s-platform && E2E_OVERLAY_DIR=tests/fixtures/e2e/overlays/dry-run APP_CHART=.tmp/e2e/charts/1.0.0/universal-app helmfile --state-values-file /Users/dylansmartbit.one/Dylan/kubernetes/.tmp/e2e/k8s-platform/tests/fixtures/e2e/state-values.yaml -e staging -l name=report-cron template --skip-deps --skip-refresh)
```

- **PASS** `k:render:staging`: client-side, 16 docs in .tmp/e2e/rendered/k-staging/: apiVersion in EKS 1.30 allowlist, kind/name set, namespace absent or = release namespace; CronJob=1 Deployment=2 ExternalSecret=1 HorizontalPodAutoscaler=1 Ingress=1 Job=1 PodDisruptionBudget=1 SecretStore=1 Service=2 ServiceAccount=4 ServiceMonitor=1
- **SKIP** `k:server-dry-run:staging`: needs temp cluster — run: scripts/e2e.sh --only k (kubeconform not used: schemas need a download)

Log: `.tmp/e2e/logs/k.log`

### l — Helm 4

- **SKIP** `l:helm4`: HELM4_BIN not set (Helm 3 used everywhere: v3.20.1+ga2369ca) — run: HELM4_BIN=/path/to/helm4 scripts/e2e.sh --only l

## Cluster cleanup

- No cluster was created by this run (--offline-only).
