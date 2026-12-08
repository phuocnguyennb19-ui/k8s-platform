# ARCHITECTURE — Hợp đồng giữa các phần (contract)

> Nguồn sự thật cho bố cục hai repo, tên chart, cấu trúc dữ liệu application (`deploy/<env>/<app>/`), cấu hình môi
> trường = cluster (`clusters/<env>/config.yaml` + `clusters/<env>/infra/`) và version. Đổi interface → sửa file này trước. Quyết định + lý do:
> `docs/DECISIONS.md` (bố cục 4.0.0: D59). Placeholder `CHANGEME-*`: `docs/PLACEHOLDERS.md`.

## 1. Repo và phân chia

| Repo | Nội dung | Version / tham chiếu |
|---|---|---|
| `k8s-platform` (**logic + cluster**) | chart `charts/universal-app`; `helmfile.yaml.gotmpl`; `clusters/<env>/config.yaml` (cấu hình cluster = env); `clusters/<env>/infra/<component>/` (hạ tầng của cluster đó); `schemas/environment.yaml`; `scripts/`; `ci/k8s-deploy.gitlab-ci.yml` (template deploy) và `.gitlab-ci.yml` (pipeline chart + platform); `.sops.yaml`; `policy/`; `renovate/`; `tests/fixtures/`; `docs/` | platform: `VERSION` (4.0.0) + tag `v<VERSION>` (= `PLATFORM_REF` của template CI); chart: tag `universal-app-v<Chart.yaml version>` → OCI (ECR) |
| `k8s-deploy` (**dữ liệu**) | `deploy/<env>/<app>/values.yaml` (bắt buộc), `deploy/<env>/<app>/secrets.yaml` (tùy chọn, SOPS), `deploy/<env>/whitelist/<app>.yaml` (tùy chọn); `.gitlab-ci.yml` (include template ở **một** `ref:`, hiện `v4.0.0`); `CODEOWNERS` | đổi app = MR vào `deploy/`; đổi logic/cluster/chart version/infra = bump `ref:` lên tag platform mới |

Ranh giới trách nhiệm:

| Phần | Quyết định |
|---|---|
| k8s-deploy `deploy/<env>/<app>/` | deploy app nào, với cấu hình gì |
| `clusters/<env>/config.yaml` | cluster nào (context, tên) + thiết lập cluster (chart version, Pod Security, default-deny, Helm defaults) |
| `clusters/<env>/infra/<component>/` | component hạ tầng nào thuộc cluster đó |
| `charts/universal-app` | app được đóng gói thành manifest thế nào |
| `helmfile.yaml.gotmpl` | phát hiện, kiểm tra, sinh release, điều phối thứ tự (`needs`) |

k8s-deploy hiện chỉ có app mẫu `orders-api` ở dev/staging/prod. `tests/fixtures/deploy/` của k8s-platform là bản sao
giống hệt, để pipeline của platform render được mọi env mà không cần k8s-deploy. App chỉ dùng cho test nằm ở
`tests/fixtures/e2e/deploy/<env>/<app>/`; `scripts/e2e.sh` chép chúng vào bản sao khi chạy, không bao giờ vào dữ liệu thật.

```mermaid
flowchart LR
  subgraph KP["k8s-platform @ tag v4.0.0 (logic)"]
    ENV["clusters/&lt;env&gt;/config.yaml"]
    SCH["schemas/environment.yaml"]
    HF["helmfile.yaml.gotmpl"]
    INF["clusters/&lt;env&gt;/infra/&lt;component&gt;/"]
    CH["charts/universal-app"]
  end
  subgraph KD["k8s-deploy (dữ liệu)"]
    V["deploy/&lt;env&gt;/&lt;app&gt;/values.yaml"]
    S["deploy/&lt;env&gt;/&lt;app&gt;/secrets.yaml"]
    W["deploy/&lt;env&gt;/whitelist/&lt;app&gt;.yaml"]
  end
  REG[("ECR OCI<br/>helm-charts/universal-app")]
  ENV -- ".Values.environment" --> HF
  SCH -- "kiểm key/kiểu" --> HF
  INF -- "VALUES_DIR" --> HF
  V -- "DEPLOY_DIR" --> HF
  S -- "DEPLOY_DIR" --> HF
  W -- "DEPLOY_DIR" --> HF
  CH -- "tag universal-app-v*" --> REG
  REG -- "appChart.chart + version" --> HF
  HF -- "releases: namespaces, infra, 1 release / app" --> OUT["helm (diff / apply)"]
```

## 2. Liên kết

- Entry point: `k8s-platform/helmfile.yaml.gotmpl`, chạy từ thư mục `k8s-platform/`:
  `cd k8s-platform && DEPLOY_DIR=../k8s-deploy/deploy helmfile -e <env> <lệnh>`.
- `DEPLOY_DIR` (**bắt buộc**, không mặc định): thư mục `deploy/` của k8s-deploy (chứa `<env>/<app>/values.yaml`).
  Thiếu → `fail` "DEPLOY_DIR chưa đặt"; không tồn tại → `fail`.
- `VALUES_DIR` (mặc định `.`): thư mục chứa `clusters/`. Helmfile chỉ đọc `VALUES_DIR/clusters/<env>/infra/` của env được
  chọn; thiếu thư mục đó hoặc `_shared/` của nó → `fail`. Còn thư mục gốc `infra/`, `environments/` hoặc `releases/`
  (bố cục cũ) → `fail`, để cây cũ không bao giờ bị bỏ qua âm thầm hay deploy hai lần.
- `APP_CHART`: thay chart của mọi release dùng chart chung bằng đường dẫn local, bỏ `version` (phát triển local:
  `APP_CHART=./charts/universal-app`). `ci-helmfile.sh` từ chối biến này trong CI (SEC-01).
- Một môi trường = một cluster = thư mục `clusters/<env>/`. Môi trường = mọi thư mục của `clusters/` có `config.yaml`
  (tên DNS-1123). Nội dung file được đưa vào Helmfile dưới dạng
  `.Values.environment` (vì vậy `clusters/<env>/infra/external-dns/values.yaml.gotmpl` vẫn dùng `.Values.environment.domain` /
  `.clusterName`). Env không có `clusters/<env>/config.yaml` → `fail` ngay đầu helmfile.yaml.gotmpl: "môi trường '<env>'
  không được hỗ trợ: không có clusters/<env>/config.yaml (...); không fallback sang env khác".
- Key cho phép trong `clusters/<env>/config.yaml` (schema `schemas/environment.yaml`; key lạ, sai kiểu → `fail`):
  `env` (= tên thư mục `clusters/<env>/`, bắt buộc), `kubeContext`, `clusterName`, `domain`, `awsRegion`, `kubeVersion`, `apiVersions`,
  `appChart.chart`, `appChart.version`, `helmDefaults.*` (`wait`, `waitForJobs`, `atomic`, `cleanupOnFail`, `timeout`,
  `createNamespace`, `historyMax`), `podSecurity.*` (`enforce`, `auditWarn`), `namespaces.defaultDeny`. Bắt buộc:
  `env`, `kubeContext`, `kubeVersion`, `appChart`, `helmDefaults`, `podSecurity`, `namespaces`.
- `clusters/<env>/config.yaml` **không bao giờ** tới chart: đó là giá trị Helmfile, không phải chart values.
- Render offline: resource cần CRD (HTTPRoute, ServiceMonitor) chỉ render khi `apiVersions` của env liệt kê API đó
  (mọi env hiện có: `monitoring.coreos.com/v1`).
- `.sops.yaml` ở gốc k8s-platform, dùng cho cả `deploy/<env>/<app>/secrets.yaml` (k8s-deploy, qua `--config`) và
  `clusters/<env>/infra/<component>/secrets.<env>.enc.yaml` (env của thư mục và env trong tên file phải trùng).
- Đổi bố cục dữ liệu hoặc hợp đồng `clusters/` = breaking → bump MAJOR k8s-platform + hướng dẫn chuyển đổi
  (3.x → 4.0.0: README "Nâng cấp từ platform 3.x").

### 2.1 Cách ly môi trường

- Helmfile của env `<env>` chỉ đọc `DEPLOY_DIR/<env>/`. Không có values chung, không kế thừa, không gộp giữa env: mỗi
  `deploy/<env>/<app>/values.yaml` đầy đủ và độc lập.
- Thiếu `DEPLOY_DIR/<env>/` → `fail` ("không fallback sang env khác"). Env không có app nào → `fail` (không deploy rỗng).
- Chart version theo env (`clusters/<env>/config.yaml` → `appChart`), không theo app.
- Hạ tầng theo cluster: chỉ `clusters/<env>/infra/` của env được chọn được đọc; cluster khác có thể có component khác.
- Secret: rule `.sops.yaml` theo đường dẫn `deploy/<env>/...` và `clusters/<env>/infra/...`, mỗi env một KMS key, nên key dev không mã hóa được file prod.
- CI: `ci-helmfile.sh` chỉ deploy `DEPLOY_DIR/<env>/` của chính pipeline (`$CI_PROJECT_DIR/deploy`); kiểm chứng bằng
  `verify.sh assert:<env>` (§7.3).

## 3. Auto-discovery (`helmfile.yaml.gotmpl`)

Phát hiện **chỉ** xảy ra trong `helmfile.yaml.gotmpl`; CI chỉ truyền tên env, không bao giờ truyền danh sách app.

### 3.1 Quét `DEPLOY_DIR/<env>/`

Đọc bằng `readDirEntries`, sort theo tên (thứ tự ổn định). Với mỗi mục:

| Mục | Kết quả |
|---|---|
| tên bắt đầu bằng `.` | bỏ qua |
| không phải thư mục | `fail` |
| thư mục dành riêng (danh sách `$reserved`, khai một lần trong `helmfile.yaml.gotmpl`; hiện chỉ `whitelist`) | bỏ qua (không phải app) |
| tên không DNS-1123 | `fail` |
| tên trùng release hạ tầng **của cùng cluster** (`clusters/<env>/infra/<component>`) hoặc `namespaces` | `fail` (app cùng tên ở env khác không bị ảnh hưởng — case q) |
| trong thư mục có gì khác `values.yaml`, `secrets.yaml` (file ẩn bỏ qua) | `fail` |
| thiếu `values.yaml` | `fail` |
| `values.yaml` không phải map YAML không rỗng | `fail` |
| `namespaceOverride` có nhưng không DNS-1123 | `fail` |
| `secrets.yaml` không có `sops.mac` | `fail` ("chưa mã hóa SOPS") |
| `secrets.yaml` có key cấp cao nhất khác `secret`, `sops` | `fail` |
| YAML sai cú pháp | lỗi `fromYaml` của Helmfile, **không kèm đường dẫn**; `verify.sh assert:<env>` và `config-integrity` chỉ ra file |

### 3.2 Sinh release (template)

Mỗi app → một release:

| Field | Giá trị |
|---|---|
| `name` | tên thư mục |
| `namespace` | `namespaceOverride` trong `values.yaml` (key của chart) nếu có, không thì tên thư mục (orders-api → `orders`) |
| `chart` / `version` | `appChart.chart` / `appChart.version` của `clusters/<env>/config.yaml` (hoặc `APP_CHART`, không version) |
| `kubeVersion`, `apiVersions` | của env |
| `labels` | `{group: apps, app: <thư mục>, source: local}` |
| `needs` | `kube-system/namespaces` + mọi release hạ tầng đang bật của cluster đó |
| `values` | `deploy/<env>/<app>/values.yaml` → `deploy/<env>/whitelist/<app>.yaml` (nếu có) → (overlay e2e, chỉ test) |
| `secrets` | `deploy/<env>/<app>/secrets.yaml` (nếu có; helm-secrets giải mã; giải mã lỗi → release lỗi) |

Không có `release.yaml` cho app. Không có `installed`, chart riêng, `needs`/`labels` riêng, patch, values remote (§10).

### 3.2b Hạ tầng của cluster (`clusters/<env>/infra/`)

Helmfile chỉ đọc `VALUES_DIR/clusters/<env>/infra/` của env được chọn; mỗi cluster có bản riêng và có thể có component
khác nhau. Logic không đổi: `clusters/<env>/infra/<component>/` (trừ `namespaces`, `_*`) cần `release.yaml` có `chart` (+ `chartVersion`
nếu không local); key cho phép `enabled installed namespace chart chartVersion environments needs labels
strategicMergePatches jsonPatches values`; values `values.yaml(.gotmpl)` → `values[]` → `<env>.yaml` →
`secrets.<env>.enc.yaml` (trong thư mục component, nếu có). Helm repo HTTP khai ở `clusters/<env>/infra/_shared/repositories.yaml`
(bắt buộc có thư mục `_shared/`). Labels infra
`group=infra app=<release>`; `needs` = `kube-system/namespaces` + needs riêng.

### 3.3 Whitelist (`deploy/<env>/whitelist/<app>.yaml`)

Mảnh chart values tùy chọn, giới hạn ở 4 đường dẫn (khai một lần: `$whitelistKeys` trong `helmfile.yaml.gotmpl`):
`networkPolicy.ingress` (list), `networkPolicy.egress` (list), `ingress.annotations` (map, vd
`nginx.ingress.kubernetes.io/whitelist-source-range`), `service.loadBalancerSourceRanges` (list).
`fail` khi: không có app tên đó trong env (mồ côi); file không phải `<app>.yaml`; rỗng; key khác; sai kiểu; `<top>.enabled`
không `true` trong `values.yaml`; `values.yaml` đã khai cùng list hoặc cùng key annotation (chỉ **thêm**, không ghi đè).
Không có file → không sinh gì (không allow-all).

### 3.4 Namespace

Release `namespaces` (ns `kube-system`, chart chung với `deployment.enabled: false` + `extraObjects`): Namespace cho
mọi namespace app của env (nhãn PSS theo `podSecurity` của env, `enforce-version` theo `kubeVersion`) + namespace hạ tầng
(mức trong `clusters/<env>/infra/namespaces/values.yaml`) + NetworkPolicy `default-deny` mỗi namespace app khi `namespaces.defaultDeny`.
Namespace có `helm.sh/resource-policy: keep`. Namespace app trùng namespace hạ tầng → `fail`.
`helmDefaults.createNamespace: false`.

## 4. Chart `universal-app`

Tham chiếu values đầy đủ (kiểu, default, cách dùng với Helm/Helmfile/Argo CD/Flux): `charts/universal-app/README.md`;
schema: `charts/universal-app/values.schema.json`. Mục này giữ phần hợp đồng mà Helmfile, `verify.sh` và `e2e.sh` dựa vào.
Cách values đi vào chart và version theo env: `docs/CHART.md`.

- `Chart.yaml`: `apiVersion: v2`, `name: universal-app`, `type: application`, `kubeVersion: ">=1.25.0-0"`, không
  `appVersion`, không dependencies. Helper: `universal-app.*` trong `templates/_helpers.tpl`.
- Tên resource: `fullname` = `fullnameOverride` hoặc tên release. Resource của item: `<fullname>-<key>`. Tên dẫn xuất
  vượt giới hạn → `fail`, không cắt: 63 ký tự, CronJob và StatefulSet 52.
- Namespace mọi resource: `namespaceOverride | default .Release.Namespace`. Helmfile dùng cùng key để chọn namespace
  release (§3.2), nên hai giá trị luôn trùng nhau.
- Labels: `helm.sh/chart`, `app.kubernetes.io/{name,instance,version,managed-by,component}` + `commonLabels`; selector
  labels luôn thắng. `app.kubernetes.io/component` = `main`, `worker-<key>`, `cronjob-<key>`, `job-<key>`; Service,
  Ingress, HTTPRoute chỉ trỏ tới `main`.

**Tích hợp chart OCI.** Chart phát hành bằng tag `universal-app-v<version>` → `oci://<ECR>/helm-charts/universal-app`.
Mỗi env pin chart qua `clusters/<env>/config.yaml` → `appChart.chart` (phải `oci://...`) + `appChart.version` (SemVer cố
định; `latest`/range → `fail`). Đường dẫn local (`./`, `../`, `/`) chỉ cho test; `APP_CHART` cho phát triển local.
CI login ECR qua OIDC (`CHART_REGISTRY`) trước khi kéo chart.

Key cấp cao nhất (schema chặn key lạ ở cấp này và trong mọi object chart định nghĩa):

```yaml
global: {imageRegistry, imagePullSecrets}   nameOverride  fullnameOverride  namespaceOverride  commonLabels  commonAnnotations
image: {registry, repository, tag, digest, pullPolicy}   imagePullSecrets   # tag hoặc digest bắt buộc; registry rỗng → global
# Khóa pod dùng chung cho mọi workload (workload đè hoặc nối thêm, xem quy tắc 2):
podSecurityContext  securityContext  env  extraEnv  envFrom  extraEnvFrom  volumes  volumeMounts  extraVolumes  extraVolumeMounts
extraInitContainers  extraContainers  podAnnotations  podLabels  nodeSelector  affinity  podAntiAffinityPreset  tolerations
topologySpreadConstraints  priorityClassName  extraPodSpec
deployment:  # workload chính: enabled, kind (Deployment | StatefulSet | DaemonSet), replicas, strategy, ports, command, args,
             # env, envFrom, resources, probes, lifecycle, initContainers, sidecars, volumes, volumeMounts, extraPodSpec, ...
workers:     # {<key>: như deployment, luôn là Deployment, + autoscaling, podDisruptionBudget riêng}
cronJobs:    # {<key>: schedule (bắt buộc), timeZone, suspend, concurrencyPolicy, ... + khóa pod}
jobs:        # {<key>: hook, hookWeight, hookDeletePolicy, backoffLimit, ... + khóa pod}
service  ingress  httpRoute  networkPolicy  serviceMonitor  configMap  secret  persistence
autoscaling  podDisruptionBudget  serviceAccount  rbac  extraObjects
```

Quy tắc:
1. Object Kubernetes (probe, resources, affinity, strategy, rule NetworkPolicy, `volumeClaimTemplates`...) truyền thẳng
   bằng `toYaml`.
2. Kế thừa khóa chung → workload: object/scalar của workload (khác rỗng) thắng; list nối khóa chung trước rồi của
   workload; `env` và `extraPodSpec` gộp từng key, key của workload thắng.
3. `extraPodSpec`: field pod spec chart không mô hình hóa (dnsConfig, hostAliases, runtimeClassName...); field chart đã
   render (containers, volumes, securityContext, affinity...) → `fail`.
4. Resource cần CRD (HTTPRoute, ServiceMonitor) kiểm `.Capabilities.APIVersions`; thiếu → `fail`. Không dùng `lookup`.
5. `extraObjects`: map hoặc string, render qua `tpl`.
6. Default an toàn: non-root uid/gid 10001, `readOnlyRootFilesystem`, drop ALL, seccomp `RuntimeDefault`, token
   ServiceAccount không mount. Không còn values chung: chính sách platform (`/tmp` emptyDir, preStop,
   `global.imageRegistry`) khai trong từng `deploy/<env>/<app>/values.yaml` (mẫu: orders-api). Pod
   privileged/hostNetwork/hostPath bị chặn ở `verify.sh policy:<env>` (F-05).
7. `checksum/config`, `checksum/secret` trên pod template khi workload dùng `configMap`/`secret` của chart.
8. Không có chart riêng theo env hay nền tảng: khác biệt EKS/k3s/kubeadm/RKE2 (IngressClass, StorageClass, annotation
   cloud) đi qua values (`examples/10-platform-eks.yaml`, `examples/11-platform-k3s.yaml`).

## 5. Secret
- SOPS + helm-secrets: `deploy/<env>/<app>/secrets.yaml` tự được thêm vào `secrets:` nếu tồn tại; chỉ key `secret`
  (`secret.stringData` / `secret.data`, hợp đồng của chart) và `sops`. `.sops.yaml` của k8s-platform chọn KMS key theo
  env bằng `path_regex` `(^|/)deploy/<env>/[a-z0-9][-a-z0-9]*/secrets\.yaml$` (dev có thêm age); không khớp → không mã hóa
  được. Mã hóa từ gốc k8s-deploy: `sops encrypt --config <k8s-platform>/.sops.yaml --in-place deploy/<env>/<app>/secrets.yaml`.
  Không commit file plaintext (Helmfile `fail` khi thiếu `sops.mac`; `verify.sh sops:files`).
- Infra: `clusters/<env>/infra/<component>/secrets.<env>.enc.yaml`; rule `.sops.yaml`
  `(^|/)clusters/<env>/infra/[^/]+/secrets\.<env>\.enc\.yaml$` (env của thư mục và của tên file phải trùng).
- External Secrets: `SecretStore`/`ExternalSecret` qua `extraObjects` (ví dụ: `deploy/<env>/orders-api/values.yaml` của k8s-deploy).

## 6. Version
- Chart SemVer; tag `universal-app-v<version>` → CI push OCI. Tag `v<version>` là release k8s-platform (`VERSION` = 4.0.0,
  `PLATFORM_REF` = `v4.0.0`, k8s-deploy `include: ref: v4.0.0`).
- `clusters/<env>/config.yaml` → `appChart.version` pin chart theo env; Renovate bump dev trước (minor/patch tự merge),
  rồi staging, prod (MR riêng, duyệt trên Dependency Dashboard). Image app: Renovate theo dõi `deploy/<env>/<app>/values.yaml`.

## 7. Kiểm tra

### 7.1 Lúc render (`helmfile.yaml.gotmpl`, mọi lệnh `helmfile -e <env>`)
- `clusters/<env>/config.yaml`: schema, key bắt buộc, `env` = tên thư mục, `appChart` (oci + SemVer cố định).
- `VALUES_DIR`: có `clusters/<env>/config.yaml`, `clusters/<env>/infra/`, `clusters/<env>/infra/_shared/`; không còn
  `infra/`, `environments/`, `releases/` ở gốc.
- `DEPLOY_DIR`: đặt, tồn tại, có `<env>/`, ít nhất một app; mọi luật ở §3.1 và §3.3.
- Chart: `values.schema.json` của universal-app kiểm chart values (key lạ, sai kiểu) khi Helm render.

### 7.2 Placeholder
Token `CHANGEME-*` (danh sách: `docs/PLACEHOLDERS.md`). `verify.sh placeholders:<env>` quét `helmfile.yaml.gotmpl`,
`clusters/<env>/config.yaml`, mọi YAML của `DEPLOY_DIR/<env>/`, `clusters/<env>/infra/`, rule `.sops.yaml` của env và
biến của env trong `ci/k8s-deploy.gitlab-ci.yml`: prod → FAIL, dev/staging → WARN. Job `diff:prod`/`apply:prod` chạy
`placeholders:prod` trước tiên; `ci-helmfile.sh` từ chối `kubeContext`/`clusterName` bắt đầu bằng `CHANGEME-`.

### 7.3 `scripts/verify.sh`
Một lệnh cho mọi kiểm tra (`--list`); `DEPLOY_DIR` mặc định `tests/fixtures/deploy/` (CI của k8s-deploy đặt dữ liệu thật).
Release được chọn cho list/lint/template: `source=local,chart=universal-app`.
- `env-schema`: mọi `clusters/*/config.yaml`.
- `assert:<env>`: app Helmfile liệt kê == thư mục có `values.yaml`; mọi file values/secrets đến từ `DEPLOY_DIR/<env>/`;
  không inline values (values chung); mọi YAML của env parse được.
- `list`, `lint`, `template`, `policy` (SEC-03), `readiness` (FAIL ở prod), `placeholders`, `infra` (cần mạng) theo env.
- `sops:files` (`deploy/*/*/secrets.yaml` + `clusters/*/infra/`), `sops:encrypt`, `sops:decrypt`, `config-integrity` (`clusters/*/config.yaml`,
  `clusters/*/infra/*/release.yaml`, `DEPLOY_DIR` khi có), `infra-secrets` (kube-prometheus-stack của mọi cluster), `platform-version`, `toolchain`, `chart`, `shellcheck`.
- `discovery`: 17 case a–q (§8.1).

Chart: `bash charts/universal-app/tests/validate.sh` (lint, render mọi example trên K8s 1.25/1.30/1.33, các case lỗi);
`scripts/verify-chart.sh` (kubeconform strict trên bản render, kiểm bump version chart).

## 8. Test

### 8.1 Fixture discovery (`tests/fixtures/discovery/<case>/`)
Mỗi case là một `deploy/` hoàn chỉnh (+ tùy chọn `platform/clusters/...` đè lên bản sao, vd `platform/clusters/dev/config.yaml` cho f, g;
`platform/clusters/dev/infra/extra-tool/` cho q). `verify.sh`
chép platform (`helmfile.yaml.gotmpl`, `schemas/`, `clusters/`) vào `.verify/discovery/<case>/` và chạy
helmfile ở đó với `DEPLOY_DIR` = fixture, không bao giờ trên cây thật.

| Case | Kiểm |
|---|---|
| a | app mới ở mọi env tự thành release |
| b | app chỉ có `values.yaml` |
| c | app chỉ ở dev, vắng ở staging/prod |
| d | thư mục không có `values.yaml` → `fail` |
| e | env rỗng + thiếu thư mục env → `fail` |
| f | `appChart.version: latest` → `fail` |
| g | chart version khác nhau theo env |
| h | key chart lạ → schema chặn |
| i | secrets plaintext / key cấm / stub đã mã hóa |
| j | file lạ trong thư mục app |
| k | thứ tự ổn định |
| l | `namespaceOverride` + needs |
| m | labels |
| n | whitelist hợp lệ / mồ côi / sai key |
| o | whitelist ghi đè / đích đang tắt / trùng annotation |
| p | tên sai / trùng tên infra / YAML lỗi |
| q | hạ tầng riêng theo cluster: `extra-tool` là release infra chỉ của dev, staging có app tên `extra-tool` (hợp lệ), prod không có cả hai |

### 8.2 E2E (`scripts/e2e.sh`)
Kịch bản `render`, a–l trên cluster tạm `tmp-uapp-*` (kind/k3d) hoặc `--offline-only`; làm trên bản sao trong
`<workspace>/.tmp/e2e/`, không sửa file gốc. Dữ liệu: `DEPLOY_DIR`, không có thì `../k8s-deploy/deploy`, không có nữa thì
`tests/fixtures/deploy`; app test từ `tests/fixtures/e2e/deploy/<env>/<app>/`; kịch bản h thêm
`tests/fixtures/e2e/h-new-app/` (app `e2e-hello`); kịch bản i `destroy` theo selector rồi mới xóa thư mục. Chi tiết: README.

> Sau refactor 4.0.0, `scripts/verify.sh` và `scripts/e2e.sh` chưa chạy trong phiên viết tài liệu (hook local chặn);
> các case được tái hiện bằng lệnh `helmfile` trực tiếp. Xác nhận lại bằng lần chạy CI đầu tiên.

## 9. Vòng đời application

| Thao tác | Cách làm (k8s-deploy) | Cluster |
|---|---|---|
| Thêm | tạo `deploy/<env>/<app>/values.yaml` ở mỗi env cần chạy; không sửa k8s-platform | pipeline env đó cài release |
| Đổi | sửa file của env đó (mỗi env một file, không lan sang env khác) | `diff` → `apply` của env đó |
| Đổi chart version | `clusters/<env>/config.yaml` ở k8s-platform → tag mới → bump `ref:` | mọi app của env |
| Đổi chart hạ tầng | `clusters/<env>/infra/<component>/release.yaml`, từng cluster, dev trước | chỉ cluster đó |
| Xóa | **trước**: `helmfile -e <env> -l app=<app> destroy` (T6, phê duyệt rõ ràng, người dùng nêu tên app); **sau**: xóa thư mục (+ whitelist) | xóa thư mục một mình chỉ làm Helmfile thôi quản lý; release vẫn chạy; `apply` không bao giờ gỡ nó; CI không chạy `destroy` |

## 10. Đã bỏ trong 4.0.0

Từ `releases/<svc>/release.yaml` và `releases/_shared/`:
- `releases/` trong k8s-platform (`_shared/common.yaml`, `_shared/<env>.yaml`, `<svc>/release.yaml`, `<svc>/<env>.yaml`,
  `env.yaml.gotmpl`); values chung và chuỗi kế thừa giữa các lớp.
- Cờ `enabled` / `installed`; bộ lọc `environments` (thay bằng có/không có thư mục).
- `chart` / `chartVersion` riêng theo app.
- Thư mục gốc `environments/` và `infra/` dùng chung (giai đoạn đầu 4.0.0): nay là `clusters/<env>/config.yaml` và
  `clusters/<env>/infra/` (overlay `infra/<c>/prod.yaml` gộp vào `clusters/prod/infra/<c>/values.yaml`).
- Remote git values (SEC-03 cho `?ref=`), `REMOTE_VALUES_GIT_BASE`, bước verify `remote:catalog-api`,
  `tests/fixtures/make-remote-fixture.sh`.
- `needs`, `labels` tùy biến; `strategicMergePatches` / `jsonPatches` cho app (infra vẫn hỗ trợ).
