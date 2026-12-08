# k8s-platform

Shared Kubernetes deployment platform: one Helm chart (`universal-app`) plus Helmfile and GitLab CI templates. Each
application or service supplies only a `values.yaml`. The platform renders, validates, secures and deploys it per
environment (dev → staging → prod), on any cluster. AWS is one provider, not a requirement.

| | |
|---|---|
| Platform version | `VERSION` = 4.2.0 (tag `v4.2.0`, consumed by the other repos through `include: ref:`) |
| Chart | `charts/universal-app`, own SemVer (`Chart.yaml` = 2.1.0, `kubeVersion >=1.30`), released by tag `universal-app-v*` |
| Layout | 4 repositories (migration 2026-11-20, ADR D61): this repo holds the logic, three consumer repos hold the data |

Reference docs: `docs/ARCHITECTURE.md` (contracts), `docs/CHART.md` (chart release and SemVer rules),
`docs/DECISIONS.md` (ADRs), `docs/MIGRATION.md` (4-repo migration, rollback to 4.x), `docs/PLACEHOLDERS.md`
(`CHANGEME-*` values). Chart values reference: `charts/universal-app/README.md`.

> **Removed documents.** Review evidence and historical reports were removed from the working tree on 2026-12-08:
> `.review/`, `docs/PLATFORM.md` (guide for the 4.x path), `docs/AUDIT-2026-11-25*.md`, `docs/evidence/`,
> `docs/phase-3*/`, `docs/rollout-2.0.md`, `tree.txt`. Older docs, the chart docs and code comments still cite them.
> Read any of them from git history: `git show ec42bf5:<path>` (e.g. `git show ec42bf5:docs/phase-3.3/PART-2A-REMEDIATION-PREFLIGHT.md`).

## The four repositories

| Repo | Owns | Deploys |
|---|---|---|
| **k8s-platform** (this repo) | chart `charts/universal-app`, CI templates `ci/templates/`, `scripts/`, `providers/`, `policy/kyverno/`, `preflight/`, `renovate/`, `tests/` | nothing by itself |
| **k8s-cluster-infra** | `clusters/<env>/infra/<component>/`, `namespaces/<env>.yaml`, `rbac/<env>.yaml` | infra releases, `namespaces-infra`, bootstrap tiers `platform-rbac` / `platform-vap` |
| **k8s-platform-service** | `services/<env>/<svc>/` | shared services, `namespaces-services` |
| **k8s-deploy** | `deploy/<env>/<app>/` | business applications, `namespaces-apps` |

Each consumer repo has the same shape: `helmfile.yaml.gotmpl` (auto-discovery), `environments/<env>.yaml` (Helmfile
config per env: provider, kube context, chart version, required APIs and admission policies), `schemas/`, `policies/`,
and a `.gitlab-ci.yml` that includes the templates of this repo at one pinned tag.

```mermaid
flowchart LR
  subgraph KP["k8s-platform (tag v*, chart tag universal-app-v*)"]
    CH["charts/universal-app"]
    TPL["ci/templates/*.yml"]
    SC["scripts/validate-repo.sh<br/>scripts/helmfile-deploy.sh"]
    PR["providers/{aws,generic}"]
  end
  REG[("GitLab OCI registry<br/>charts/universal-app")]
  subgraph CON["consumer repos"]
    INF["k8s-cluster-infra"]
    SVC["k8s-platform-service"]
    APP["k8s-deploy"]
  end
  subgraph CL["one cluster per env"]
    DEV["dev"] --- STG["staging"] --- PRD["prod"]
  end
  CH -- "tag universal-app-v*: package, SBOM, push, sign" --> REG
  REG -- "environments/&lt;env&gt;.yaml appChart.version" --> CON
  TPL -- "include ref: v4.2.0" --> CON
  CON -- "validate → diff → apply (dev → staging → prod)" --> CL
```

## Chart flow end to end

1. **Change the chart** in `charts/universal-app`. Every chart change bumps `Chart.yaml` `version`
   (`scripts/verify-chart.sh` step `version-bump` fails otherwise). A new option also goes into
   `values.schema.json`, and usually into an `examples/NN-*.yaml`; the examples are the render tests.
2. **MR pipeline of k8s-platform** (`.gitlab-ci.yml`): `charts/universal-app/tests/validate.sh` with Helm 3 and
   Helm 4 (lint, render every example on several Kubernetes versions, failure paths), `scripts/verify-chart.sh
   --strict --only kubeconform,version-bump`, shellcheck, and gitleaks (`ci/templates/security-scan.yml`).
3. **Release the chart**: a maintainer pushes the protected tag `universal-app-v<version>` (it must equal
   `Chart.yaml` `version`). `ci/templates/chart-release.yml` runs `chart:package` → `chart:sbom` (syft) →
   `chart:publish` (`helm push` to the GitLab OCI registry of this project; an existing version is never re-pushed) →
   `chart:sign` (cosign keyless). The steps live in `scripts/release-chart.sh`.
4. **Release the platform**: tag `v<version>` (must equal `VERSION`) when CI templates, scripts, providers or policies
   change. Consumers move by bumping `ref:` / `platform_ref` in their `.gitlab-ci.yml`.
5. **Adopt the chart per environment**: in each consumer repo, `environments/<env>.yaml` → `appChart.{chart,version}`.
   The version applies to every release of that env, never per app. Bump dev first, then staging, then prod, in
   separate MRs (Renovate preset `renovate/consumers.json`).
6. **Validate** (MR pipeline of the consumer, `ci/templates/validate.yml`): `scripts/validate-repo.sh --strict <env>`
   for dev, staging and prod. No cloud credential, no cluster and no SOPS decrypt on MRs.
7. **Deploy** (default branch, `ci/templates/deploy-helmfile.yml`): `scripts/helmfile-deploy.sh <env> diff|apply`,
   promoted dev → staging → prod.

> Status: neither the chart nor the platform tag has been published yet. Until they are, render with the local chart:
> `APP_CHART=../k8s-platform/charts/universal-app`. The CI templates are designed but not validated on a real GitLab
> instance (`docs/MIGRATION.md`).

## Values precedence

For an application release in k8s-deploy (k8s-platform-service works the same way), **later wins**. Maps merge
deeply; lists are replaced as a whole.

1. chart defaults (`charts/universal-app/values.yaml`, at the version pinned by `appChart`)
2. `deploy/<env>/<app>/values.yaml`
3. platform-set values (for example `platform.egressException` from `policies/egress-exceptions.yaml`)
4. `deploy/<env>/whitelist/<app>.yaml` (optional, additive only)
5. `deploy/<env>/<app>/secrets.yaml` (optional, SOPS-encrypted, decrypted by helm-secrets)

There are no common files and no inheritance between environments: each `values.yaml` is complete on its own. A list
may be declared in only one place (a whitelist that sets `networkPolicy.ingress` fails if `values.yaml` sets it too).

## Auto-discovery contract

There is no hand-written release list. For the selected env, the consumer `helmfile.yaml.gotmpl`:

- loads `environments/<env>.yaml` as `.Values.environment` and checks it against `schemas/environment.yaml`;
- creates one release per directory `deploy/<env>/<app>/` (sorted by name). Release name = directory name
  (DNS-1123); namespace = `namespaceOverride` in values, else the directory name;
- fails when an app directory contains anything other than `values.yaml` and an optional `secrets.yaml`, when
  `secrets.yaml` is not SOPS-encrypted, when the env has no app, or when a namespace belongs to another repo
  (`policies/namespaces.yaml`);
- accepts only `networkPolicy.ingress`, `networkPolicy.egress`, `ingress.annotations` and
  `service.loadBalancerSourceRanges` in a whitelist file, and each one requires the target resource to be enabled in
  `values.yaml`;
- allows a Service other than ClusterIP only for entries in `policies/service-exposure.yaml`.

An app that runs in only some envs simply has a directory in those envs only. Deleting a directory does **not**
uninstall the release; uninstall first (see [Remove an application](#remove-an-application)).

## Add an application

In **k8s-deploy** (nothing changes in k8s-platform):

```bash
mkdir -p deploy/dev/inventory-api            # repeat for staging and prod when needed
```

`deploy/dev/inventory-api/values.yaml`, a minimal starting point:

```yaml
image:
  registry: <registry>
  repository: team-inventory/inventory-api
  tag: "1.0.0"                               # pinned; prod also requires a digest (images.requireDigest)
deployment:
  readinessProbe:
    httpGet: {path: /ready, port: http}
  livenessProbe:
    httpGet: {path: /healthz, port: http}
  resources:
    requests: {cpu: 100m, memory: 128Mi}
    limits: {memory: 256Mi}
```

- Container port `http` defaults to 8080. The Service is off by default; `service: {enabled: true}` maps 80 → `http`.
- Add ingress, HPA, PDB, NetworkPolicy, jobs and so on by copying blocks from `charts/universal-app/examples/`
  (`16-production.yaml` shows a production-ready workload). Don't start from `orders-api`: it depends on its own
  ExternalSecret and migration hook.
- Pod Security is enforced at `restricted` in every env, so containers must run as non-root with a read-only root
  filesystem (the chart defaults already do).

Check offline before opening the MR:

```bash
cd k8s-deploy
export APP_CHART=../k8s-platform/charts/universal-app
helmfile -e dev list --skip-deps
helmfile -e dev template --skip-deps -l app=inventory-api
../k8s-platform/scripts/validate-repo.sh dev staging prod
```

## Validation (`scripts/validate-repo.sh`)

Run it from a consumer repo. It never touches a cluster. Steps, in order:

| Step | Checks |
|---|---|
| `yamllint` | YAML syntax and style (`ci/yamllint.yaml`; `*.gotmpl` excluded) |
| `sops` | every secrets file is SOPS-encrypted |
| `schema:<env>` | Helmfile parses `environments/<env>.yaml` (schema, namespace ownership, discovery) |
| `placeholders:<env>` | `CHANGEME-` left in files deployed for `<env>`: FAIL for prod, WARN otherwise |
| `template:<env>` | `helmfile template`, one file per release under `.validate/rendered/<env>/` |
| `kubeconform:<env>` | rendered manifests against the env's `kubeVersion` schemas plus the CRD catalog |
| `policy:<env>` | Kyverno policies in `policy/kyverno/` |
| `infra-allowlist:<env>` | k8s-cluster-infra only: cluster-scoped and kube-system objects listed in `rbac/<env>.yaml`, ClusterIssuer fence |
| `chart-version` | `appChart.version` across the given envs |

`--strict` (used by CI) turns a missing tool or a skipped step into a FAIL. `--only step[,step...]` runs a subset,
e.g. `--only template:dev`. Exit codes: 0 = no FAIL, 1 = at least one FAIL, 2 = usage error.

## Deployment (`scripts/helmfile-deploy.sh`)

| Env | After a merge to the default branch | Gate |
|---|---|---|
| dev | `diff:dev` → `apply:dev`, automatic | — |
| staging | `diff:staging` → `apply:staging`, manual | automatic when `staging_auto_apply` is set |
| prod | `placeholders:prod` + `diff:prod` → `apply:prod`, manual | protected environment, runner `prod-deployer`, no `CHANGEME-` left |

MR pipelines never get a cloud or cluster identity; MRs get offline validation only.

For one env of the repo in the current directory, `helmfile-deploy.sh`:

1. **Authenticates** through the provider adapter selected by `provider` in `environments/<env>.yaml`
   (`providers/aws`: GitLab OIDC → IAM role; `providers/generic`: kubeconfig from the GitLab agent or a file variable,
   with the identity checked by `kubectl auth whoami`). See `providers/README.md`.
2. **Runs the preflight**, read-only, before both diff and apply: every `apiVersions` entry is served by the cluster
   (CRDs come from k8s-cluster-infra), every `admissionPolicies` VAP and its binding exist live with Deny, every
   `requiredSecrets` entry exists, and no placeholder is left in prod. Each failure prints the owner, a check command
   and the action from `preflight/requirements.yaml`.
3. **Runs diff** (read-only) or **apply** with Helm `atomic`. After apply, every release of the repo must be
   `deployed` and its workloads must finish their rollout. A release that fails is rolled back to its previous
   revision (never uninstalled), and the job fails.

In CI the script refuses `APP_CHART`, `DEPLOY_DIR`, `SERVICES_DIR`, `HELMFILE_EXTRA_ARGS` and `KUBE_CONTEXT`: the target
comes only from `environments/<env>.yaml`. It refuses releases stuck in `pending-*` or `uninstalling` instead of
letting Helmfile skip them silently (recovery: `docs/MIGRATION.md` §9.4).

### Deploy order on a new cluster

1. **bootstrap** (cluster admin, manual): `helmfile-deploy.sh <env> bootstrap` in k8s-cluster-infra →
   `platform-rbac` (release homes, RBAC for the CI identities).
2. **bootstrap-policy** (cluster admin, separate approval): `helmfile-deploy.sh <env> bootstrap-policy` →
   `platform-vap` (5 ValidatingAdmissionPolicies). On a real cluster, never apply `platform-rbac` without
   `platform-vap` right after it.
3. k8s-cluster-infra: group `namespaces`, then the `grafana-admin` Secret, kube-prometheus-stack and the other infra
   (cert-manager, cluster-issuers, external-dns, external-secrets, ingress-nginx).
4. k8s-platform-service.
5. k8s-deploy.

Pipelines run with `tier!=bootstrap,tier!=bootstrap-policy`, so CI identities can't touch either bootstrap tier.

### Running locally

Rendering needs no cluster. Cluster commands need an explicit context and the owner's approval. Staging and prod are
deployed only through CI.

```bash
cd k8s-deploy
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev template --skip-deps
KUBE_CONTEXT=<throwaway-context> ../k8s-platform/scripts/helmfile-deploy.sh dev diff
```

### Verify a deploy

```bash
helm --kube-context <ctx> -n <namespace> status <app>
helm --kube-context <ctx> -n <namespace> history <app> --max 5
kubectl --context <ctx> -n <namespace> rollout status deploy/<app> --timeout 120s
```

To undo a change that deployed fine but is unwanted, revert the commit and let the pipeline apply again.

## Remove an application

Deleting `deploy/<env>/<app>/` leaves the release running, because Helmfile no longer sees it. Per env
(dev → staging → prod), at the app owner's request and with approval for that env:

1. While the directory still exists, uninstall the release:
   `helmfile -e <env> --kube-context <ctx> -l app=<app> destroy`. Always pass `-l app=<app>`: without a selector,
   `destroy` removes every release of the env.
2. Confirm with `helm --kube-context <ctx> -n <namespace> list`.
3. Then delete `deploy/<env>/<app>/` and `deploy/<env>/whitelist/<app>.yaml` in an MR.

Uninstall does not delete PVCs from `volumeClaimTemplates`, resources with `helm.sh/resource-policy: keep`, Helm hook
resources or the namespace.

## Secrets

- App secrets go in `deploy/<env>/<app>/secrets.yaml`, SOPS-encrypted, with only `secret.stringData` /
  `secret.data`. Encrypt with `sops encrypt --config <k8s-platform>/.sops.yaml --in-place <file>`.
- Runtime secrets from Vault or AWS Secrets Manager come through External Secrets Operator (installed by
  k8s-cluster-infra).
- If a plaintext secret reaches git, rotate it first, then clean the history.

## Repository layout

```
k8s-platform/
├── charts/universal-app/       # the chart: templates, values.schema.json, examples/, tests/validate.sh, CHANGELOG.md
├── ci/templates/               # validate.yml, security-scan.yml, deploy-helmfile.yml, chart-release.yml
├── ci/yamllint.yaml            # yamllint config used by validate-repo.sh
├── scripts/                    # validate-repo.sh, helmfile-deploy.sh, release-chart.sh, verify-chart.sh,
│                               # check-config-integrity.sh, aws-oidc.sh (+ 4.x rollback: verify.sh, ci-helmfile.sh, e2e.sh)
├── providers/{aws,generic}/    # provider.sh: provider_auth, provider_kubeconfig
├── preflight/requirements.yaml # owner/check/action for each preflight requirement
├── policy/kyverno/             # Kyverno ValidatingPolicy set (Kyverno >= 1.20)
├── renovate/                   # Renovate presets for the consumer repos
├── tests/                      # offline policy and guard regression suites, fixtures
├── docs/                       # ARCHITECTURE, CHART, DECISIONS, MIGRATION, PLACEHOLDERS
└── .gitlab-ci.yml, .sops.yaml, CODEOWNERS, VERSION
```

**4.x rollback path.** These files are kept unchanged only for rollback and are removed in v5.0.0:
`helmfile.yaml.gotmpl`, `clusters/`, `schemas/environment.yaml`, `ci/k8s-deploy.gitlab-ci.yml`,
`scripts/{verify,ci-helmfile}.sh`. New work never goes there. See `docs/MIGRATION.md`.

## Tests

All of these run offline:

```bash
cd charts/universal-app && tests/validate.sh               # lint + render every example + failure paths
scripts/verify-chart.sh --only kubeconform,version-bump    # VERIFY_NETWORK=1 to allow downloads
bash tests/consumer-guards/run.sh                          # Helmfile parse-time guards on copies of the 3 consumer repos
bash tests/policy-vap/run.sh dev                           # draft VAPs, local CEL evaluation only
bash tests/second-layer/run.sh dev                         # extraObjects misuse: Kyverno + rbac_check.py + VAP
scripts/check-config-integrity.sh                          # structure of the files the platform reads (yq v4, jq)
shellcheck scripts/*.sh
```

`tests/policy-admission/run.sh` creates a kind cluster, so it counts as a cluster operation.
