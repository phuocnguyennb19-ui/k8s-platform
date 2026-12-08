# k8s-platform — Helmfile + chart chung deploy mọi application lên dev / staging / prod

> **Platform 4.2.0 (2026-11-30, D66; 4.1.0: bố cục 4 repo, migrate 2026-11-20, D61).** Từ phiên bản này, repo này chứa phần dùng chung:
> - chart `charts/universal-app` (phát hành lên GitLab OCI registry qua `ci/templates/chart-release.yml`);
> - CI templates `ci/templates/{validate,security-scan,deploy-helmfile,chart-release}.yml`;
> - scripts `scripts/{validate-repo,helmfile-deploy}.sh`;
> - provider adapter `providers/` và policy Kyverno `policy/kyverno/`;
> - Renovate preset `renovate/consumers.json`.
>
> Dữ liệu deploy và Helmfile riêng nằm ở ba repo:
> - `k8s-cluster-infra`: hạ tầng, namespace hạ tầng;
> - `k8s-deploy`: app;
> - `k8s-platform-service`: shared service.
>
> Trạng thái từng bước, bằng chứng kiểm tra và rollback: `docs/MIGRATION.md`.
>
> Phần còn lại của README này mô tả **đường 4.x**: `helmfile.yaml.gotmpl` + `clusters/` + `ci/k8s-deploy.gitlab-ci.yml`. Đường này được giữ nguyên để rollback và sẽ bị gỡ ở v5.0.0 (bước 9, cần duyệt riêng).

Platform 4.0.0 (`VERSION`) tách **logic** và **dữ liệu** thành hai repo:

- **k8s-platform** (repo này) = logic + cluster: chart `charts/universal-app`, `helmfile.yaml.gotmpl` (auto-discovery),
  `clusters/<env>/` (một env = một cluster: `config.yaml` + hạ tầng `infra/<component>/`), scripts kiểm tra, template CI.
- **k8s-deploy** = dữ liệu: `deploy/<env>/<app>/values.yaml` (+ `secrets.yaml`, `deploy/<env>/whitelist/<app>.yaml`),
  `.gitlab-ci.yml` (include template CI của repo này ở **một** `ref:` = tag platform, hiện `v4.0.0`) và `CODEOWNERS`.

| Thành phần | Ở đâu | Version |
|---|---|---|
| Chart ứng dụng duy nhất | `charts/universal-app` (README: `charts/universal-app/README.md`) | SemVer riêng, tag `universal-app-v*` → OCI/ECR |
| Cấu hình cluster (= env) | `clusters/<env>/config.yaml` (schema `schemas/environment.yaml`) | theo tag platform |
| Hạ tầng của cluster | `clusters/<env>/infra/<component>/`, `clusters/<env>/infra/_shared/repositories.yaml`, `clusters/<env>/infra/namespaces/` | theo tag platform |
| Logic + kiểm tra | `helmfile.yaml.gotmpl`, `schemas/`, `scripts/`, `ci/`, `policy/`, `tests/fixtures/` | `VERSION`, tag `v*` |
| Values application | repo **k8s-deploy**: `deploy/<env>/<app>/` (app mẫu: `orders-api`) | commit của k8s-deploy |

> Người mới: bạn gần như chỉ thêm/sửa thư mục `deploy/<env>/<app>/` trong **k8s-deploy**; không sửa gì ở k8s-platform.
> Mọi lệnh Helmfile chạy **từ thư mục k8s-platform** với `DEPLOY_DIR` trỏ tới `deploy/` của k8s-deploy (bắt buộc,
> không có mặc định).
>
> Ai quyết định gì:
> | Câu hỏi | Nơi trả lời |
> |---|---|
> | Deploy app nào, cấu hình gì | k8s-deploy `deploy/<env>/<app>/` |
> | Cluster nào + thiết lập cluster (context, chart version, Pod Security) | `clusters/<env>/config.yaml` |
> | Hạ tầng nào thuộc cluster đó | `clusters/<env>/infra/<component>/` |
> | App được đóng gói thế nào | `charts/universal-app` |
> | Phát hiện, kiểm tra, sinh release, thứ tự cài | `helmfile.yaml.gotmpl` |
>
> Hợp đồng chi tiết: `docs/ARCHITECTURE.md`. Lý do quyết định: `docs/DECISIONS.md` (D59 cho bố cục 4.0.0).
> **Placeholder** `CHANGEME-...`: `docs/PLACEHOLDERS.md`; còn `CHANGEME-` trong file ảnh hưởng prod → `scripts/verify.sh` FAIL ở prod.

```bash
# Hai repo cạnh nhau: <workspace>/k8s-platform và <workspace>/k8s-deploy
cd k8s-platform
export DEPLOY_DIR=../k8s-deploy/deploy
helmfile -e dev list --skip-deps
APP_CHART=./charts/universal-app helmfile -e dev template --skip-deps     # chart chưa phát hành (không sửa file)
helm template orders-api charts/universal-app -n orders \
  -f ../k8s-deploy/deploy/dev/orders-api/values.yaml                    # chart + values, không Helmfile
```

Mục lục: [Bức tranh tổng thể](#bức-tranh-tổng-thể) · [Cây thư mục](#cây-thư-mục) ·
[Thứ tự values](#thứ-tự-values-precedence) · [Thư mục app](#thư-mục-app--hợp-đồng-với-helmfile) ·
[Auto-discovery](#auto-discovery-hoạt-động-thế-nào) · [Hướng dẫn từng bước](#hướng-dẫn-từng-bước) ·
[Deploy từng env](#deploy-từng-môi-trường) · [Kiểm tra deploy](#kiểm-tra-một-lần-deploy) ·
[Lệnh hằng ngày](#lệnh-hằng-ngày) · [verify.sh](#kiểm-tra-toàn-bộ-scriptsverifysh) · [Secret](#secret) ·
[Runbook](#runbook) · [Lỗi thường gặp](#lỗi-thường-gặp) · [Best practices](#best-practices) ·
[Nâng cấp từ 3.x](#nâng-cấp-từ-platform-3x)

---

## Bức tranh tổng thể

```mermaid
flowchart LR
  subgraph KP["repo k8s-platform = logic (tag v*; chart tag universal-app-v*)"]
    CH["charts/universal-app<br/>(SemVer riêng)"]
    HF["helmfile.yaml.gotmpl<br/>schemas/ scripts/ ci/"]
    ENV["clusters/&lt;env&gt;/config.yaml<br/>(kubeContext, appChart, podSecurity...)"]
    INF["clusters/&lt;env&gt;/infra/&lt;component&gt;/<br/>+ infra/namespaces/"]
  end
  subgraph KD["repo k8s-deploy = dữ liệu"]
    CI[".gitlab-ci.yml<br/>include k8s-platform@v4.0.0"]
    APP["deploy/&lt;env&gt;/&lt;app&gt;/<br/>values.yaml, secrets.yaml"]
    WL["deploy/&lt;env&gt;/whitelist/&lt;app&gt;.yaml"]
  end
  REG[("OCI registry (ECR)<br/>helm-charts/universal-app")]
  subgraph CL["Cluster (mỗi env 1 cluster)"]
    DEV["CHANGEME-eks-cluster-dev"]
    STG["CHANGEME-eks-cluster-staging"]
    PRD["CHANGEME-eks-cluster-prod"]
  end
  CH -- "CI: helm package + push" --> REG
  REG -- "version theo env (appChart)" --> HF
  ENV --> HF
  INF --> HF
  APP -- "DEPLOY_DIR" --> HF
  WL -- "DEPLOY_DIR" --> HF
  CI -- "ref: tag" --> KP
  HF -- "helmfile -e dev apply" --> DEV
  HF -- "helmfile -e staging apply" --> STG
  HF -- "helmfile -e prod apply (manual approve)" --> PRD
```

- Mỗi env một cluster; `kubeContext` khai báo ở `clusters/<env>/config.yaml`, Helmfile luôn dùng context đó (không phụ
  thuộc context bạn đang chọn trong kubectl).
- Một env = một cluster = thư mục `clusters/<env>/` (có `config.yaml`) của k8s-platform **và** thư mục `deploy/<env>/`
  của k8s-deploy. Env không có `clusters/<env>/config.yaml` → `fail` ("môi trường '<env>' không được hỗ trợ ... không
  fallback sang env khác"); có config nhưng thiếu `deploy/<env>/` → `fail`.
- Mỗi cluster có bộ hạ tầng riêng (`clusters/<env>/infra/`); các cluster có thể có component khác nhau.
- Một env chỉ thấy `deploy/<env>/`: không values chung, không kế thừa, không gộp giữa các env.

## Cây thư mục

```
k8s-platform/
├── charts/universal-app/          # chart ứng dụng duy nhất (tag universal-app-v* → OCI)
├── helmfile.yaml.gotmpl           # entry point Helmfile duy nhất (auto-discovery)
├── clusters/                      # một env = một cluster = một thư mục
│   └── <env>/                     # dev, staging, prod
│       ├── config.yaml            # cấu hình Helmfile của cluster (KHÔNG phải chart values)
│       └── infra/
│           ├── _shared/repositories.yaml  # Helm repo HTTP cho infra của cluster này
│           ├── namespaces/values.yaml     # mức Pod Security của namespace hạ tầng
│           └── <component>/       # cert-manager, external-dns, external-secrets, ingress-nginx, kube-prometheus-stack
├── schemas/environment.yaml       # schema của clusters/<env>/config.yaml
├── scripts/                       # verify.sh, verify-chart.sh, release-chart.sh, ci-helmfile.sh, e2e.sh, aws-oidc.sh, check-config-integrity.sh
├── tests/fixtures/                # deploy/ (bản mẫu = orders-api), discovery/ (a–q), e2e/, sops/
├── ci/k8s-deploy.gitlab-ci.yml    # template pipeline deploy (repo k8s-deploy include)
├── .gitlab-ci.yml                 # pipeline chart + platform
├── policy/  renovate/  .sops.yaml  CODEOWNERS  VERSION
└── docs/                          # ARCHITECTURE, CHART, PLATFORM, PLACEHOLDERS, DECISIONS

k8s-deploy/
├── .gitlab-ci.yml                 # include: project k8s-platform, ref v4.0.0, file ci/k8s-deploy.gitlab-ci.yml
├── CODEOWNERS
└── deploy/
    ├── dev/
    │   ├── orders-api/
    │   │   ├── values.yaml        # BẮT BUỘC: chart values đầy đủ của app ở env này
    │   │   └── secrets.yaml       # tùy chọn: mã hóa SOPS, chỉ secret.stringData / secret.data
    │   └── whitelist/
    │       └── orders-api.yaml    # tùy chọn: rule truy cập theo nguồn (4 đường dẫn chart được phép)
    ├── staging/orders-api/values.yaml
    └── prod/orders-api/values.yaml
```

Hiện tại k8s-deploy chỉ có `deploy/{dev,staging,prod}/orders-api/values.yaml` (không có `secrets.yaml`, không có
`whitelist/`). `tests/fixtures/deploy/` của k8s-platform là bản sao giống hệt (dùng cho pipeline của platform).

Hai loại "values" — đừng nhầm:

| Loại | Ở đâu | Ai đọc | Ví dụ |
|---|---|---|---|
| Giá trị **Helmfile** | `clusters/<env>/config.yaml` (k8s-platform, schema `schemas/environment.yaml`), `clusters/<env>/infra/<component>/release.yaml` | chỉ Helmfile | kubeContext, domain, version chart, Pod Security |
| **Chart** values | `deploy/<env>/<app>/values.yaml`, `secrets.yaml`, `whitelist/<app>.yaml` (k8s-deploy); `clusters/<env>/infra/<component>/*.yaml` | chart (Helm) | image, replicas, ingress, resources, namespaceOverride |

## Thứ tự values (precedence)

Với mỗi app, **file sau thắng file trước** (map gộp sâu, list bị thay cả cụm):

1. `values.yaml` mặc định của chart `universal-app` (version theo `clusters/<env>/config.yaml` → `appChart`)
2. `deploy/<env>/<app>/values.yaml`
3. `deploy/<env>/whitelist/<app>.yaml` (nếu có — chỉ **thêm**, không được ghi đè gì của bước 2, xem [mục 4](#4-mở-truy-cập-theo-nguồn-whitelist))
4. `deploy/<env>/<app>/secrets.yaml` (nếu có — SOPS, giải mã bởi helm-secrets; giải mã lỗi → release lỗi)

Không có bước nào khác: không file chung (`common`), không file của env khác, không inline values. Xem chính xác:
`helmfile -e <env> -l app=<app> build` (lưu ý: `build` tải chart OCI, xem [Lệnh hằng ngày](#lệnh-hằng-ngày)).

> **List bị thay, không gộp.** Nếu thêm whitelist cho `networkPolicy.ingress` thì `values.yaml` **không** được khai
> `networkPolicy.ingress` (Helmfile `fail`): một list chỉ được nằm ở một chỗ.

## Thư mục app — hợp đồng với Helmfile

Không còn `release.yaml` cho application: mọi thứ Helmfile cần được suy ra từ đường dẫn và từ chart values.

| Thuộc tính release | Lấy từ | Ghi chú |
|---|---|---|
| Tên release | tên thư mục `deploy/<env>/<app>/` | DNS-1123 (chữ thường, số, `-`); trùng tên release hạ tầng **của cùng cluster** hoặc `namespaces` → `fail` |
| Namespace | `namespaceOverride` trong `values.yaml` (key của chart), không có thì tên thư mục | orders-api: `namespaceOverride: orders` |
| Chart + version | `clusters/<env>/config.yaml` → `appChart.chart` / `appChart.version` | cùng một chart cho **mọi** app của env; không pin riêng theo app |
| Có/không ở env | thư mục có tồn tại trong `deploy/<env>/` hay không | thay cho `environments:` / `enabled:` cũ |
| Thứ tự cài (`needs`) | tự động: `kube-system/namespaces` + mọi release hạ tầng đang bật của cluster | không khai thêm được |
| Labels | tự động: `group: apps`, `app: <thư mục>`, `source: local` | không thêm được |
| Secret | `deploy/<env>/<app>/secrets.yaml` nếu có | chỉ key cấp cao nhất `secret` và `sops` |

Thư mục app chỉ được chứa `values.yaml` và `secrets.yaml` (file ẩn bỏ qua). File khác (vd `dev.yaml` còn sót từ bố cục cũ)
hoặc thư mục con → `fail`.

Nhãn mỗi release (dùng với `-l`):

| Nhãn | Giá trị | Ví dụ lệnh |
|---|---|---|
| `group` | `apps` (application) hoặc `infra` | `-l group=apps` |
| `app` | tên app / release | `-l app=orders-api` |
| `source` | `local` (mọi app) | `-l source=local` |
| `chart` | tên chart ngắn — **Helmfile tự thêm** | `-l chart=universal-app` |
| `name`, `namespace` | Helmfile tự thêm | `-l namespace=orders` |

## Auto-discovery hoạt động thế nào

Không có danh sách release viết tay. Mỗi lần chạy, `k8s-platform/helmfile.yaml.gotmpl`:

1. Môi trường = mọi thư mục `clusters/<env>/` có `config.yaml` (tên DNS-1123); env được chọn không có
   `clusters/<env>/config.yaml` → `fail`. Nội dung file thành `.Values.environment`, kiểm theo
   `schemas/environment.yaml`: key lạ, sai kiểu, thiếu key bắt buộc, hoặc `env` khác tên thư mục → `fail`.
2. Kiểm tra `VALUES_DIR` (thư mục chứa `clusters/`, mặc định `.`) có `clusters/<env>/infra/` và `clusters/<env>/infra/_shared/`;
   còn thư mục gốc `infra/`, `environments/` hoặc `releases/` (bố cục cũ) → `fail`.
3. Kiểm tra `appChart`: `oci://...` phải có version SemVer cố định (`latest`, range → `fail`); đường dẫn local chỉ cho
   test. `APP_CHART` thay chart bằng đường dẫn local và bỏ version.
4. Đọc **chỉ** `clusters/<env>/infra/<component>/release.yaml` của cluster được chọn (logic không đổi so với 3.x).
5. Đọc **chỉ** `DEPLOY_DIR/<env>/`, sort theo tên (thứ tự ổn định). Mỗi mục:
   tên bắt đầu bằng `.` → bỏ qua; không phải thư mục → `fail`; thư mục dành riêng (`whitelist`) → bỏ qua;
   tên không DNS-1123 hoặc trùng release hạ tầng của cluster này/`namespaces` → `fail`; thiếu `values.yaml` → `fail`;
   `values.yaml` không phải map YAML không rỗng → `fail`; `secrets.yaml` chưa mã hóa (không có `sops.mac`) hoặc có key
   khác `secret`/`sops` → `fail`.
6. Env không có app nào → `fail` (không deploy rỗng). Thiếu `DEPLOY_DIR` hoặc thiếu `DEPLOY_DIR/<env>/` → `fail`.
7. Đọc `DEPLOY_DIR/<env>/whitelist/<app>.yaml` và kiểm tra (xem [mục 4](#4-mở-truy-cập-theo-nguồn-whitelist)).
8. Sinh release `namespaces` (namespace của mọi app + namespace hạ tầng), release hạ tầng, rồi một release cho mỗi app.

YAML sai cú pháp: Helmfile báo lỗi `fromYaml` **không kèm tên file**; `scripts/verify.sh --only assert:<env>` và
`config-integrity` chỉ ra file. Phiên bản Helmfile tối thiểu: **v1.0** (`.gotmpl`, `readDirEntries`, `isDir`, `isFile`,
`readFile`, `fromYaml`); kiểm chứng trên v1.4.2.

## Hướng dẫn từng bước

### 1. Thêm application mới

Cần có: `helm`, `helmfile` (≥ v1.0, đã kiểm trên v1.4.2), hai repo clone cạnh nhau. Chart nằm trong k8s-platform
(`./charts/universal-app`) nên kiểm tra offline được. Ví dụ dùng tên `inventory-api`; thay bằng tên app của bạn.

> **Đừng chép `orders-api/values.yaml` làm điểm xuất phát.** App đó cố ý dùng nhiều thứ nâng cao:
> - `envFrom` trỏ Secret `orders-api-db`, do ExternalSecret của chính orders-api tạo (`extraObjects`). App của bạn không
>   có Secret này, nên pod kẹt ở `CreateContainerConfigError`.
> - `jobs.migrate` là hook `pre-install` chạy lệnh migrate của orders-api, nên lần cài đầu sẽ lỗi.
> - IRSA role `CHANGEME-orders-api-secrets-<env>` và host `orders.<env>.CHANGEME-base-domain` là của orders-api.
>
> Hãy bắt đầu từ starter bên dưới. Thêm ingress/HPA/PDB/jobs sau, khi đã render được.

1. Trong **k8s-deploy**, tạo thư mục cho **mỗi env cần chạy app**. Tên thư mục = tên release (chữ thường, số, `-`):
   ```bash
   mkdir -p deploy/dev/inventory-api deploy/staging/inventory-api deploy/prod/inventory-api
   ```
2. Tạo `deploy/<env>/inventory-api/values.yaml` cho từng env. Mỗi file **đầy đủ và độc lập** (không có values chung):
   ```yaml
   global:
     imageRegistry: <registry>                  # vd ECR của account tooling; không values chung nên mỗi file tự khai
   image:
     repository: team-inventory/inventory-api
     tag: "1.0.0"                               # pin tag, không dùng latest
   deployment:
     readinessProbe:
       httpGet: {path: /ready, port: http}
     livenessProbe:
       httpGet: {path: /healthz, port: http}
     resources:
       requests: {cpu: 100m, memory: 128Mi}
       limits: {memory: 256Mi}
   ```
   - **Registry image**: chart lấy `image.registry`, rỗng thì `global.imageRegistry`. Trước 4.0.0 giá trị này đến từ file
     chung; giờ **mỗi** `values.yaml` phải tự khai (orders-api khai `CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com`).
   - **Port mặc định** của chart: container port tên `http` = 8080 (`deployment.ports`). Service tắt mặc định;
     bật `service: {enabled: true}` thì port 80 → `http`. App nghe port khác → đặt `deployment.ports`.
   - **Namespace**: mặc định = tên thư mục. Muốn khác → `namespaceOverride: <ns>` (key của chart, DNS-1123).
   - Chính sách trước đây nằm ở file chung (`/tmp` emptyDir, `preStop`, `commonLabels`) giờ phải khai trong từng file;
     xem `deploy/<env>/orders-api/values.yaml` làm mẫu cho **từng khối**.
   - **prod**: `scripts/verify.sh readiness:prod` FAIL nếu workload thiếu NetworkPolicy, PDB, replicas ≥ 2 (hoặc HPA
     `minReplicas` ≥ 2), hay thiếu `preStop` khi đứng sau Service (dev/staging chỉ WARN). `clusters/prod/config.yaml` bật
     `namespaces.defaultDeny: true` nên app prod không có `networkPolicy` sẽ bị chặn toàn bộ traffic.
   - Workload chính luôn nằm dưới `deployment:`; key lạ bị schema của chart chặn.
   - Thêm tính năng: `charts/universal-app/examples/` và README của chart. Chép **từng khối** cần dùng.
3. (Tùy chọn) `secrets.yaml` (xem [Secret](#secret)) và `deploy/<env>/whitelist/inventory-api.yaml` (xem mục 4).
4. **Không sửa gì ở k8s-platform**: release được sinh từ thư mục.
5. Kiểm tra **offline**, không cần cluster, registry hay mạng (từ thư mục `k8s-platform/`):
   ```bash
   export DEPLOY_DIR=../k8s-deploy/deploy
   export APP_CHART=./charts/universal-app            # chart local thay cho chart OCI
   helmfile -e dev  -l app=inventory-api list --skip-deps        # có dòng inventory-api
   helmfile -e dev  -l app=inventory-api template --skip-deps    # manifest: Deployment, ServiceAccount (+ Service khi bật)
   helmfile -e dev  -l app=inventory-api lint --skip-deps
   helmfile -e prod -l app=inventory-api template --skip-deps    # nên chạy cả prod (lý do: bước 6)
   unset APP_CHART
   ```
   Vì sao cần `APP_CHART`: chart mặc định là `oci://CHANGEME-aws-account-id.dkr.ecr...` với version theo env.
   `template`, `lint` và `build` (kể cả với `--skip-deps`) đều **tải chart từ ECR**: cần mạng, quyền đọc ECR,
   `helm registry login` và registry thật thay cho `CHANGEME-`. `list` không tải chart nào.
   Hoặc chạy bộ kiểm tra: `DEPLOY_DIR=../k8s-deploy/deploy scripts/verify.sh --only list:dev,template:dev,assert:dev`.
6. Mở MR vào k8s-deploy. Mọi thay đổi dưới `deploy/` (hoặc `.gitlab-ci.yml`) chạy **cả ba** job MR
   (`ci/k8s-deploy.gitlab-ci.yml`, `.changes-all`):

   | Job MR | Chạy gì |
   |---|---|
   | `mr:verify:dev` + `mr:diff:dev` | config-integrity, toolchain, env-schema, infra-secrets, list/lint/template/assert/policy/readiness/placeholders cho **dev**, sops:files/encrypt/decrypt, discovery + `helmfile diff` với cluster dev |
   | `mr:verify:staging` | env-schema, list/assert/policy/readiness/placeholders cho staging; **không** lint, **không** diff |
   | `mr:verify:prod` | env-schema, infra-secrets, list/assert/policy/readiness cho prod; **không** lint, **không** diff |

   **Cố ý** (D18, `docs/DECISIONS.md`): branch MR không được bảo vệ, ai push branch cũng sửa được
   `.gitlab-ci.yml`. Vì vậy role đọc cluster/KMS của staging/prod chỉ tin `main`, và MR không giải mã
   secret, không đọc cluster staging/prod. Sau khi merge vào `main`, `diff:staging` / `diff:prod` chạy đủ
   lint + template + diff ngay trước nút apply. Hệ quả: lỗi values chỉ có ở prod chỉ lộ ra sau merge.
   Vì thế hãy tự chạy `template` cho prod ở bước 5 trước khi mở MR.
7. Sau merge: dev apply tự động; staging apply bằng tay (hoặc tự động nếu `STAGING_AUTO_APPLY=true`);
   prod apply bằng tay + protected environment.

### 2. Thêm môi trường mới (vd `qa`)

Một env = một cluster, nên thêm env = thêm **ba** thứ: `clusters/<env>/config.yaml`, `clusters/<env>/infra/`, `deploy/<env>/`.

1. **k8s-platform** (MR riêng, platform team):
   - `clusters/qa/config.yaml` (chép `clusters/staging/config.yaml`, sửa `env: qa` — phải trùng **tên thư mục** —,
     `kubeContext`, `clusterName`, `domain`, `appChart`, `podSecurity`, `namespaces`).
   - `clusters/qa/infra/`: bắt buộc có `_shared/repositories.yaml` và `namespaces/values.yaml`; thêm các component
     cluster này cần (chép từ `clusters/staging/infra/<component>/`). Cluster được phép có bộ component khác các cluster khác.
   - Rule `.sops.yaml` cho `deploy/qa/...` và `clusters/qa/infra/.../secrets.qa.enc.yaml` (key riêng), job CI cho env
     mới, context/role cluster. Phát hành tag platform mới.
2. **k8s-deploy**: tạo `deploy/qa/<app>/values.yaml` cho từng app cần chạy ở qa (ít nhất một app — env rỗng bị `fail`),
   rồi bump `ref:` lên tag platform mới.
3. Kiểm tra: `cd k8s-platform && DEPLOY_DIR=../k8s-deploy/deploy helmfile -e qa list --skip-deps`. Thiếu
   `clusters/qa/config.yaml` → "môi trường 'qa' không được hỗ trợ"; thiếu `clusters/qa/infra/` hoặc `_shared/` → `fail`.

> UNVERIFIED: các bước CI cho env mới (job `.env-qa`, role OIDC, `scripts/verify.sh` hiện lặp cố định `dev staging prod`)
> — nguồn cần kiểm: `ci/k8s-deploy.gitlab-ci.yml`, biến `ENVS` trong `scripts/verify.sh`; platform team xác nhận.

### 3. Application chỉ có ở một số env

Chỉ tạo thư mục ở env cần chạy, vd chỉ `deploy/dev/<app>/` (fixture test: `tests/fixtures/discovery/c-env-filter/`).
Ở staging/prod release không tồn tại trong state → Helmfile không cài và không gỡ.
Lưu ý: nếu app **đã cài** ở staging mà bạn xóa `deploy/staging/<app>/`, nó **vẫn chạy** ở staging (Helmfile không còn
quản lý). Muốn gỡ → làm theo mục 7 cho env đó trước.

### 4. Mở truy cập theo nguồn: whitelist

File tùy chọn `deploy/<env>/whitelist/<app>.yaml` — một mảnh chart values, chỉ được chứa 4 đường dẫn (khai một lần ở
`$whitelistKeys` trong `helmfile.yaml.gotmpl`):

| Đường dẫn | Kiểu | Cần trong `values.yaml` |
|---|---|---|
| `networkPolicy.ingress` | list | `networkPolicy.enabled: true` |
| `networkPolicy.egress` | list | `networkPolicy.enabled: true` |
| `ingress.annotations` | map (vd `nginx.ingress.kubernetes.io/whitelist-source-range`) | `ingress.enabled: true` |
| `service.loadBalancerSourceRanges` | list | `service.enabled: true` |

```yaml
# deploy/prod/whitelist/orders-api.yaml
ingress:
  annotations:
    nginx.ingress.kubernetes.io/whitelist-source-range: "<cidr-1>,<cidr-2>"
```

Helmfile `fail` khi: không có app tên đó trong env (whitelist mồ côi), key khác 4 đường dẫn trên, sai kiểu, tài nguyên
đích đang tắt trong `values.yaml`, hoặc `values.yaml` đã khai cùng list / cùng key annotation (whitelist chỉ **thêm**,
không ghi đè). Không có file → không sinh gì (không có "allow-all"). Sửa whitelist prod cần security + prod-approvers
(`k8s-deploy/CODEOWNERS`).

### 5. Thứ tự cài (`needs`)

Không khai được `needs` cho app. Mọi release app tự `needs` `kube-system/namespaces` và mọi release hạ tầng đang bật
(một helmfile duy nhất). Giữa các app không có thứ tự: app phải chịu được việc phụ thuộc của nó chưa sẵn sàng
(readiness probe, retry).

### 6. Bump chart chỉ cho dev

`clusters/dev/config.yaml` (k8s-platform; giá trị Helmfile, không phải chart values):
```yaml
appChart:
  chart: oci://CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com/helm-charts/universal-app
  version: 1.1.0
```
staging/prod giữ version trong `clusters/<env>/config.yaml` của chúng. Version áp cho **mọi** app của env; không có pin
theo app. Renovate (`renovate/k8s-deploy.json`) mở MR bump `clusters/dev/config.yaml` trước (minor/patch tự merge),
staging/prod là MR riêng cần duyệt trên Dependency Dashboard.

Trạng thái commit hiện tại: **mọi env = 1.0.0** (`clusters/{dev,staging,prod}/config.yaml`). Chỉ bump khi version
đã có trên registry (`helm show chart oci://.../universal-app --version <v>`), nếu không `apply` dev sẽ lỗi
khi pull chart. Bump có hiệu lực ở k8s-deploy khi `ref:` trỏ tới tag platform chứa thay đổi đó:
```bash
# 1. k8s-platform: clusters/dev/config.yaml → version: 1.1.0; MR, merge, tag platform mới
DEPLOY_DIR=../k8s-deploy/deploy helmfile -e dev list --skip-deps | grep universal-app   # dev → 1.1.0, staging/prod vẫn 1.0.0
# 2. k8s-deploy: bump ref: → pipeline diff/apply dev
# 3. dev ổn định → MR riêng cho clusters/staging/config.yaml, rồi clusters/prod/config.yaml
```

### 7. Xóa application an toàn

Xóa thư mục **KHÔNG gỡ** release khỏi cluster — Helmfile chỉ quản lý release nó còn thấy, `helmfile apply` không bao
giờ xóa release mồ côi; nó vẫn chạy và tốn tài nguyên. CI **không bao giờ** chạy `destroy`. Quy trình đúng, cho từng env
(dev → staging → prod):

1. **Gỡ trước** — thao tác phá hủy (**T6**): chỉ làm khi chủ app yêu cầu đích danh `<app>` + `<env>` và người có quyền
   apply env đó phê duyệt rõ ràng; xác minh context trước. Từ `k8s-platform/`, khi thư mục app **còn** tồn tại:
   ```bash
   export DEPLOY_DIR=../k8s-deploy/deploy
   kubectl config view --context <kubeContext của env> --minify -o jsonpath='{.clusters[0].cluster.server}'   # đúng cluster?
   helmfile -e <env> --kube-context <kubeContext của env> -l app=<app> diff --suppress-secrets   # trạng thái hiện tại
   helmfile -e <env> --kube-context <kubeContext của env> -l app=<app> destroy                   # T6: helm uninstall <app>
   ```
   **Luôn có `-l app=<app>`**: `destroy` không selector gỡ **mọi** release của env (cả hạ tầng).
2. Kiểm tra: `helm --kube-context <kubeContext của env> -n <namespace> list` không còn release (namespace = `namespaceOverride`
   hoặc tên thư mục).
3. **Sau đó** MR vào k8s-deploy xóa `deploy/<env>/<app>/` (và `deploy/<env>/whitelist/<app>.yaml` nếu có — whitelist
   mồ côi làm Helmfile `fail`).

Lưu ý: PVC tạo bởi StatefulSet (`volumeClaimTemplates`) và resource có `helm.sh/resource-policy: keep`
**không** bị xóa khi uninstall; Secret `orders-api-db` (ESO `Orphan`) cũng vậy. Resource là hook Helm
(orders-api: ServiceAccount + SecretStore `orders-api-secrets`, ExternalSecret `orders-api-db`) cũng **không**
bị uninstall xóa → dọn tay sau khi gỡ. Namespace không bị xóa.
Xóa dữ liệu là quyết định riêng, có backup.

### 8. Khi nào dùng Helmfile patches (`strategicMergePatches` / `jsonPatches`)

Chỉ cho **release hạ tầng** (`clusters/<env>/infra/<component>/release.yaml`), và chỉ khi chart upstream không có value cho thứ bạn cần.
Application **không** dùng được patch (bỏ từ 4.0.0): dùng key của universal-app (`deployment.*`, `extraContainers`,
`extraInitContainers`, `extraVolumes`, ...) hoặc `extraObjects`. Patch:
- **`kustomize` là dependency BẮT BUỘC** cho mọi release có `jsonPatches`/`strategicMergePatches`
  (hiện tại: không release nào; `ci-helmfile.sh` chỉ đòi `kustomize` khi có). Helmfile gọi binary `kustomize` độc lập (`kustomize version`, `kustomize build`);
  `kubectl kustomize` **không** thay thế được. Thiếu binary → `exec: "kustomize": executable file not found`.
  Cài trên máy bạn và trong image CI (repo này không tự cài):
  ```bash
  brew install kustomize                                         # macOS
  go install sigs.k8s.io/kustomize/kustomize/v5@v5.7.1           # mọi OS có Go
  kustomize version                                              # kiểm tra: v5.x
  ```
  Khuyến nghị kustomize **v5.7.1** (cùng bản được nhúng trong kubectl 1.35 — thấy qua `kubectl version --client`);
  mọi v5.x đều được kỳ vọng hoạt động nhưng chưa kiểm chứng với Helmfile v1.4.2 trên máy này (không có binary).
  `scripts/verify.sh` SKIP release có patch khi thiếu `kustomize` (`--strict` → FAIL);
- biến chart thành chart tạm (chartify) → `helm diff` khó đọc hơn, chậm hơn;
- vỡ âm thầm khi upstream đổi tên resource → luôn xem `template` sau khi bump chart.

## Deploy từng môi trường

**Đường chuẩn = CI của k8s-deploy** (template `ci/k8s-deploy.gitlab-ci.yml`, chi tiết `docs/PLATFORM.md` §6). Mỗi job
clone k8s-platform ở `PLATFORM_REF` (`v4.0.0`), đặt `DEPLOY_DIR="$CI_PROJECT_DIR/deploy"` rồi chạy
`scripts/ci-helmfile.sh <env> diff|apply` (đọc `kubeContext`/`clusterName` từ `clusters/<env>/config.yaml`, từ chối mọi
`DEPLOY_DIR` khác trong CI — SEC-01).

| Env | Sau merge `main` | Điều kiện |
|---|---|---|
| dev | `diff:dev` → `apply:dev` tự động | — |
| staging | `diff:staging` → `apply:staging` bấm tay | tự động nếu `STAGING_AUTO_APPLY=true` |
| prod | `diff:prod` (placeholder gate) → `apply:prod` bấm tay | protected environment `production` + runner `prod-deployer` |

Job chạy khi MR/commit đổi `.gitlab-ci.yml` (tag platform) hoặc `deploy/**/*`. Mỗi env chỉ deploy `deploy/<env>/`;
thay đổi ở env khác cho diff rỗng.

**Chạy trên máy** (từ `k8s-platform/`; lệnh render không đụng cluster):

```bash
export DEPLOY_DIR=../k8s-deploy/deploy            # BẮT BUỘC
helmfile -e <env> list --skip-deps                # release nào, chart/version nào (không tải chart)
APP_CHART=./charts/universal-app helmfile -e <env> lint --skip-deps
APP_CHART=./charts/universal-app helmfile -e <env> template --skip-deps > /tmp/<env>.yaml
```

Lệnh đụng cluster — chỉ khi được phép, với context tường minh; staging/prod **không** apply từ máy cá nhân:

```bash
helmfile -e <env> --kube-context <kubeContext của env> -l app=<app> diff --suppress-secrets --context 3   # đọc cluster
helmfile -e <env> --kube-context <kubeContext của env> -l app=<app> apply --suppress-secrets              # ghi cluster (cần phê duyệt)
```

`destroy` chỉ dùng theo [mục 7](#7-xóa-application-an-toàn): luôn có selector `-l app=<app>`, cần phê duyệt (T6).
`scripts/ci-helmfile.sh <env> diff` dùng được trên máy khi bạn cố ý diff một cluster có quyền (dùng kubeconfig/AWS
profile của bạn, không sửa kubeconfig).

## Kiểm tra một lần deploy

1. Job `apply:<env>` xanh: `ci-helmfile.sh` chạy `helm list --failed --pending` sau apply và in
   `==> no failed/pending releases on <ctx>`; còn release lỗi → job fail với `releases not deployed cleanly`.
2. Kiểm tra từ máy (chỉ đọc, context tường minh):
   ```bash
   helm --kube-context <ctx> -n <namespace> status <app>                   # STATUS: deployed
   helm --kube-context <ctx> -n <namespace> history <app> --max 5
   kubectl --context <ctx> -n <namespace> rollout status deploy/<app> --timeout 120s
   kubectl --context <ctx> -n <namespace> get pods -l app.kubernetes.io/instance=<app>
   ```
   Tên Deployment = tên release (hoặc `fullnameOverride`); namespace = `namespaceOverride` hoặc tên thư mục.
3. Không còn drift: `helmfile -e <env> --kube-context <ctx> -l app=<app> diff --suppress-secrets` không in thay đổi.

## Lệnh hằng ngày

Chạy từ thư mục `k8s-platform/` với `DEPLOY_DIR` đã đặt. Lệnh render/lint không đụng cluster; `diff` đọc cluster; `apply` ghi cluster.

```bash
export DEPLOY_DIR=../k8s-deploy/deploy

# Chart (charts/universal-app trong repo này; kiểm đầy đủ: bash charts/universal-app/tests/validate.sh)
helm lint charts/universal-app
helm template orders-api charts/universal-app -n orders --kube-version 1.30.0 --api-versions monitoring.coreos.com/v1 \
  -f "$DEPLOY_DIR/dev/orders-api/values.yaml"     # đủ cho app không có whitelist/secrets

# Helmfile — luôn ghi rõ -e <env>
helmfile -e dev list --skip-deps                  # release nào, chart/version nào, nhãn gì
helmfile -e dev build                             # state đã resolve: values file theo thứ tự (không giải mã secret)
helmfile -e dev lint                              # helm lint từng release
helmfile -e dev template > /tmp/dev.yaml          # manifest cuối cùng
helmfile -e dev -l app=orders-api template        # 1 app
helmfile -e dev -l group=infra list --skip-deps   # chỉ hạ tầng

# Cần cluster (CI làm việc này, chạy tay chỉ khi được phép)
helmfile -e dev --kube-context <ctx> -l app=orders-api diff --suppress-secrets --context 3
helmfile -e dev --kube-context <ctx> -l app=orders-api apply --suppress-secrets
```

`helmfile build` (v1.4.2) **có tải chart OCI**, kể cả với `--skip-deps` (đã kiểm chứng: báo `basic credential
not found` khi chưa `helm registry login` ECR) → cần quyền đọc registry, hoặc dùng `APP_CHART`. Muốn xem chart/version
mỗi env mà không tải gì: `helmfile -e <env> list --skip-deps` (cột CHART/VERSION).

### Thử chart chưa phát hành (APP_CHART)

```bash
APP_CHART=./charts/universal-app helmfile -e dev -l chart=universal-app lint --skip-deps
APP_CHART=./charts/universal-app helmfile -e dev -l app=orders-api template --skip-deps
```
- Áp cho mọi release dùng chart chung (mọi app + release `namespaces`), bỏ `version`.
- Đường dẫn tương đối với thư mục `k8s-platform/` (hoặc dùng đường dẫn tuyệt đối).
- Không commit, không `apply` lên staging/prod bằng chart local (`ci-helmfile.sh` từ chối biến này trong CI).

### Offline / không có quyền registry

- Helmfile `repo add` **mọi** repo HTTP khai báo (ingress-nginx, external-dns) kể cả khi `-l group=apps`
  (đã kiểm chứng) → thêm `--skip-refresh` (hoặc `--skip-deps`) để bỏ bước đó.
- Ví dụ lint mọi app, không mạng:
  `APP_CHART=./charts/universal-app helmfile -e dev -l group=apps lint --skip-deps`
- Muốn không đụng cache Helm của máy: đặt `HELM_CACHE_HOME`, `HELM_CONFIG_HOME`, `HELM_REPOSITORY_CONFIG`,
  `HELMFILE_CACHE_HOME` vào một thư mục tạm (verify.sh dùng `.verify/`, đã gitignore).

## Kiểm tra toàn bộ: `scripts/verify.sh`

Script do platform team viết và bảo trì (xem chính file đó để biết chi tiết); CI gọi đúng script này.
Chạy từ `k8s-platform/`. `DEPLOY_DIR` mặc định = `tests/fixtures/deploy/` (bản mẫu, để pipeline của platform render
được mọi env); muốn kiểm dữ liệu thật thì trỏ vào k8s-deploy:

```bash
scripts/verify.sh                                           # mọi kiểm tra offline trên bản mẫu; in bảng PASS | FAIL | SKIP
DEPLOY_DIR=../k8s-deploy/deploy scripts/verify.sh --strict  # như CI của k8s-deploy: SKIP cũng tính là FAIL
VERIFY_NETWORK=1 scripts/verify.sh                          # thêm release cần mạng (infra, chart upstream)
VERIFY_SOPS_DECRYPT=1 scripts/verify.sh                     # thêm bước giải mã SOPS bằng khóa age test (cần xác nhận)
```
- `env-schema`: mọi `clusters/*/config.yaml` theo `schemas/environment.yaml`.
- `assert:<env>`: app Helmfile liệt kê == các thư mục có `values.yaml`; mọi file values/secrets của app đến từ
  `DEPLOY_DIR/<env>/`; không có inline values (values chung); mọi YAML của env parse được (chỉ ra file lỗi).
- `sops:files`: mọi `deploy/*/*/secrets.yaml` và secret của `clusters/*/infra/` phải là file SOPS, không plaintext dưới `data/stringData`.
- `config-integrity`: `clusters/*/config.yaml`, `clusters/*/infra/*/release.yaml`, và `DEPLOY_DIR` khi có.
- `infra-secrets`: kube-prometheus-stack của **mọi** cluster; `placeholders:<env>` quét `clusters/<env>/config.yaml` + `clusters/<env>/infra/`.
- `discovery` (`--only discovery` hoặc `--only discovery:a`): 17 case a–q trên **bản sao** của platform trong
  `.verify/discovery/<case>/` (không đụng cây thật), dữ liệu `tests/fixtures/discovery/<case>/deploy` (+ tùy chọn
  `platform/clusters/<env>/...`): app mới ở mọi env, chỉ values, app chỉ-dev, thư mục thiếu `values.yaml`, env rỗng + thiếu
  thư mục env, `appChart.version: latest`, version chart theo env, key chart lạ, secrets plaintext/key cấm/stub mã hóa,
  file lạ, thứ tự ổn định, `namespaceOverride` + needs, labels, whitelist hợp lệ/mồ côi/sai key, whitelist ghi đè/đích
  tắt/trùng annotation, tên sai/trùng infra/YAML lỗi, hạ tầng riêng theo cluster (q: `extra-tool` là infra của dev,
  staging được có app cùng tên, prod không có cả hai).
- Thiếu tool (kustomize, kubeconform, sops...) → SKIP kèm lệnh để bạn tự chạy; script không tự cài gì.
- Còn `CHANGEME-` trong file prod → FAIL; dev/staging → WARN.

> Sau refactor 4.0.0, `scripts/verify.sh` chưa được chạy trong phiên viết tài liệu này (hook local chặn); các case đã
> được tái hiện bằng lệnh `helmfile` trực tiếp. Kết quả của script cần xác nhận lại ở lần chạy CI đầu tiên.

## E2E trên cluster tạm: `scripts/e2e.sh`

Kiểm thử thật trên một cluster **local tạm** (kind ưu tiên, hoặc k3d) tên `tmp-uapp-<suffix>`,
1 control-plane + 3 worker gắn nhãn `topology.kubernetes.io/zone=e2e-zone-{a,b,c}`. Kịch bản a–l
(mô tả ở đầu `scripts/e2e.sh`); báo cáo ghi vào `../.tmp/e2e/report.md` (lệnh, PASS/FAIL/SKIP, bằng chứng).
Dữ liệu: `DEPLOY_DIR`, không có thì `../k8s-deploy/deploy`, không có nữa thì `tests/fixtures/deploy`.

```bash
scripts/e2e.sh --offline-only          # không cluster, không mạng: render dev/staging/prod + g, h, phần render của k (và l nếu có HELM4_BIN)
scripts/e2e.sh                         # đầy đủ a–l: tạo cluster, cài CRD + ingress-nginx, chạy, XÓA cluster
scripts/e2e.sh --only a,b,f            # chỉ vài kịch bản (luôn chạy theo thứ tự render, a … l)
scripts/e2e.sh --tool k3d              # dùng k3d thay kind
HELM4_BIN=/path/to/helm4 scripts/e2e.sh --only l
```

| Mã | Kiểm tra |
|---|---|
| render | dev (overlay `deploy`) / staging, prod (overlay `dry-run`): image public pin tag, mọi container non-root + readOnlyRootFilesystem, dev không còn `CHANGEME-`, thứ tự hook orders-api |
| a | `helmfile -e dev apply` toàn bộ app → release `deployed`, rollout xong, pod Ready, không CrashLoopBackOff |
| b | curl trong cluster (pod debug-tools) qua Service và Ingress (ingress-nginx); HTTPRoute: chỉ kiểm được manifest (không có Gateway controller) |
| c | Deployment, StatefulSet (`e2e-sts`: PVC Bound qua volumeClaimTemplate, 3 node/3 zone), DaemonSet (`e2e-ds`), Job tạo tay từ CronJob, hook migrate chạy sau Secret |
| d | HPA, PDB, ServiceAccount, RBAC (`auth can-i`), NetworkPolicy (thử chặn thật; CNI không thực thi → "chỉ kiểm được manifest"), ServiceMonitor |
| e | apply lần 2 → `helmfile diff --detailed-exitcode` = 0 |
| f | đổi `configMap` → pod thay mới (checksum/config); đổi annotation Service → pod giữ nguyên |
| g | chart 1.1.0 (bản sao, chỉ đổi `Chart.yaml`) cho dev, 1.0.0 cho staging/prod → nhãn `helm.sh/chart` |
| h | thêm thư mục `deploy/<env>/e2e-hello/` (`tests/fixtures/e2e/h-new-app/`) → có release ở mọi env, `helmfile.yaml.gotmpl` không đổi; app chỉ-dev vắng ở staging/prod |
| i | `helmfile -e dev -l app=e2e-sts destroy` → release bị gỡ, không còn object/PVC/PV → **rồi** xóa thư mục `deploy/dev/e2e-sts` |
| j | `helm upgrade` image sai (không atomic) → rollout fail → `helm rollback` → healthy |
| k | render staging/prod theo từng release → `kubectl -n <ns> apply --dry-run=server` |
| l | Helm 4 (`HELM4_BIN`): render giống Helm 3 + upgrade một release; không có → SKIP |

Cơ chế và an toàn:
- **App của kịch bản** (`debug-tools`, `e2e-ds`, `e2e-sts`, `payments-api`, `report-cron`; `e2e-hello` cho h) là fixture
  trong `tests/fixtures/e2e/deploy/<env>/<app>/` và `tests/fixtures/e2e/h-new-app/`, chỉ được chép vào `deploy/` của bản
  sao; `deploy/` thật chỉ có `orders-api`.
- **Không sửa file gốc.** Script chép repo vào `../.tmp/e2e/k8s-platform` (dữ liệu vào `../.tmp/e2e/k8s-platform/deploy/`)
  và chart vào `../.tmp/e2e/charts/<version>/`; mọi thay đổi (app tạm, secret test, sửa values ở f/i) chỉ xảy ra trong
  bản sao. `.tmp/` đã gitignore.
- **Placeholder** `CHANGEME-` thay bằng giá trị test, chỉ qua:
  `tests/fixtures/e2e/state-values.yaml` (`--state-values-file`: kubeContext, domain `e2e.local`, clusterName) và
  **`E2E_OVERLAY_DIR`** của `helmfile.yaml.gotmpl`: thêm `<dir>/common.yaml` và `<dir>/<app>.yaml` vào chuỗi values
  (sau whitelist, trước secrets). Chỉ nhận thư mục tương đối trong `tests/fixtures/e2e/`; `ci-helmfile.sh` từ chối biến
  này trong CI. Overlay: `tests/fixtures/e2e/overlays/deploy` (dev trên cluster tạm: image public
  `nginxinc/nginx-unprivileged:1.27-alpine`, `busybox:1.37.0`, `nicolaka/netshoot:v0.14`) và
  `tests/fixtures/e2e/overlays/dry-run` (staging/prod, giữ nguyên ESO hooks để dry-run kiểm với CRD ESO).
- **Secret**: orders-api ở overlay `deploy` thay SecretStore/ExternalSecret (cần AWS) bằng Secret hook weight -10 lấy
  từ `deploy/dev/orders-api/secrets.yaml` — file này chỉ có trong bản sao, mã hóa SOPS bằng khóa age test sinh vào
  `../.tmp/e2e/age/` (`tests/fixtures/e2e/orders-api.secrets-dev.template.yaml`, giá trị giả). helm-secrets giải mã lúc apply.
- **Cluster**: `KUBECONFIG=../.tmp/kubeconfig` (không đụng `~/.kube`). `guard_context` chạy trước MỌI lệnh
  kubectl/helm/helmfile tới cluster: KUBECONFIG đúng file, current-context = `kind-|k3d-tmp-uapp-<suffix>`,
  server loopback; sai → dừng. Mọi lệnh có `--context`/`--kube-context`. `trap` xóa cluster khi kết thúc (kể cả lỗi,
  Ctrl-C) và ghi output `kind get clusters`/`k3d cluster list` vào báo cáo.
- **Chỉ cài**: CRD Gateway API (standard v1.3.0), CRD ServiceMonitor (prometheus-operator v0.82.0), CRD ESO (theo
  version chart ESO trong `clusters/dev/infra/`), ingress-nginx (version trong `clusters/dev/infra/ingress-nginx/release.yaml`, values
  `tests/fixtures/e2e/ingress-nginx-values.yaml`). Không cài stack monitoring. URL/image pin trong đầu script; tải khi chạy.
- **Thiếu tool** (kind/k3d, kubectl, docker, helm, helmfile, yq, age, sops, plugin helm-diff/helm-secrets) → in
  `SKIP` + lệnh cài, **exit 3**, không tạo gì. `--offline-only` chỉ cần helm, helmfile, yq, rsync.
- Từ 2026-11-12 (`createNamespace: false`): kịch bản a apply release `namespaces` (infra) trước release app.
- **Chưa chạy**: e2e chưa từng chạy trên cluster (không có kind/k3d trên máy kiểm); sau refactor 4.0.0 cả
  `--offline-only` cũng chưa chạy trong phiên này (hook local chặn).
- Giới hạn: HTTPRoute không có Gateway controller → chỉ kiểm manifest; HPA không có metrics-server → chỉ kiểm object;
  image node kind/k3s và version CRD được pin nhưng chưa kiểm chứng offline (đổi bằng `E2E_KIND_NODE_IMAGE`,
  `E2E_K3S_IMAGE`). Exit: 0 không FAIL · 1 có FAIL · 2 sai tham số · 3 thiếu điều kiện.

## Secret

Hai cơ chế, chọn theo **lúc nào cần giá trị**:

| | helm-secrets + SOPS | External Secrets Operator (khuyến nghị) |
|---|---|---|
| Giá trị nằm ở | file `deploy/<env>/<app>/secrets.yaml` (k8s-deploy) mã hóa trong Git | AWS Secrets Manager / SSM |
| Giải mã lúc | `helmfile lint/diff/apply` (máy/CI cần KMS) | runtime, trong cluster |
| Dùng cho | giá trị chart cần lúc render (ít) | secret ứng dụng (DB password, API key) |
| Xoay vòng | commit mới + deploy | đổi ở Secrets Manager, ESO tự sync (`refreshInterval`) |

**SOPS**: rule KMS theo env nằm trong `.sops.yaml` của **k8s-platform** (path `deploy/<env>/<app>/secrets.yaml`; dev có
thêm age). Đứng ở **gốc k8s-deploy**:
```bash
sops encrypt --config <k8s-platform>/.sops.yaml --in-place deploy/<env>/<app>/secrets.yaml   # file mới
sops edit    --config <k8s-platform>/.sops.yaml deploy/<env>/<app>/secrets.yaml             # sửa file đã mã hóa
```
File tồn tại → Helmfile tự thêm vào `secrets:`. Chỉ được có key cấp cao nhất `secret` (và `sops` do SOPS thêm); thiếu
`sops.mac` (chưa mã hóa) → Helmfile `fail`. Nội dung là chart values, vd:
```yaml
secret:
  enabled: true
  stringData:
    API_KEY: <redacted>
```
Không bao giờ commit file chưa mã hóa; `helmfile template`/`write-values` in ra giá trị đã giải mã — đừng
dán output vào MR/chat. CI `diff`/`apply` chạy với `--suppress-secrets`.

**ESO — mỗi app một `SecretStore` (SEC-02)**: xem `deploy/<env>/orders-api/values.yaml` (k8s-deploy) → `extraObjects`
(`external-secrets.io/v1`; ESO 2.x không còn phục vụ v1beta1). Mỗi app tự tạo trong namespace của mình:
- ServiceAccount `<app>-secrets` với IRSA `arn:aws:iam::CHANGEME-aws-account-id:role/CHANGEME-<app>-secrets-<env>`
  — role chỉ được đọc `<env>/<app>/*` trong Secrets Manager (tạo bởi Terraform/platform);
- `SecretStore` `<app>-secrets` (provider aws SecretsManager, region `ap-southeast-1`, auth `jwt` qua SA trên);
- `ExternalSecret` trỏ `secretStoreRef: {kind: SecretStore, name: <app>-secrets}`, key viết thẳng theo env
  (orders-api dev: `dev/orders-api/db`) vì mỗi file values chỉ thuộc một env.

**Không** dùng `ClusterSecretStore` chung: store cấp cluster cho phép bất kỳ namespace nào tạo ExternalSecret
đọc secret của app khác (vd payments đọc `prod/orders-api/db`). Thêm policy (Kyverno) ép key có tiền tố
`<env>/<namespace>/` là việc của platform.

> **Nâng cao — vì sao SA/SecretStore/ExternalSecret của orders-api là hook.** Job migrate là hook
> `pre-install`, chạy trước mọi resource thường, nên mọi thứ nó cần cũng phải là hook với weight nhỏ hơn:
> SA `-12` → SecretStore `-11` → ExternalSecret `-10` → migrate `-5`. Delete policy chỉ
> `before-hook-creation` (không `hook-succeeded`): chúng phải tồn tại liên tục để ESO refresh Secret.
> `creationPolicy: Orphan` để Secret không bị xóa khi Helm tạo lại ExternalSecret lần upgrade sau.
> Đánh đổi: gỡ release không xóa các hook này và Secret (dọn tay, mục 7).
>
> **Nâng cao — ClusterIssuer.** Không đặt trong chart cert-manager/ESO (CRD chưa đăng ký
> lúc Helm cài lần đầu → `no matches for kind`). Việc tiếp theo: một release riêng trong
> `clusters/<env>/infra/<component>/release.yaml` (vd chart universal-app `deployment.enabled: false` + `extraObjects`) với
> `needs: [cert-manager/cert-manager, external-secrets/external-secrets]`.

## Hạ tầng của cluster (`clusters/<env>/infra/`)

Mỗi cluster có bộ hạ tầng riêng; Helmfile chỉ đọc `clusters/<env>/infra/` của env được chọn. Hiện tại dev, staging, prod
có cùng 5 component với cùng version chart (bảng dưới); chỉ values khác: `clusters/prod/infra/ingress-nginx/values.yaml`
(`replicaCount: 3`, PDB) và `clusters/prod/infra/kube-prometheus-stack/values.yaml` (retention 15d, 2 replicas, storage)
— trước đây là overlay `prod.yaml`, nay đã gộp vào `values.yaml` của cluster prod.

| Release | Chart | Version | Nguồn |
|---|---|---|---|
| kube-prometheus-stack | `oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack` | 93.2.0 | OCI |
| cert-manager | `oci://quay.io/jetstack/charts/cert-manager` | v1.21.3 | OCI |
| external-secrets | `oci://ghcr.io/external-secrets/charts/external-secrets` | 2.15.0 | OCI |
| ingress-nginx | `ingress-nginx/ingress-nginx` | 4.15.1 | HTTP repo |
| external-dns | `external-dns/external-dns` | 1.23.0 | HTTP repo |

Các version trên **đã kiểm tra tồn tại** ngày 2026-11-11 (`helm show chart`, `index.yaml`). Trước khi
apply hoặc bump: kiểm tra lại bằng `helm search repo <repo>/<chart> --versions` /
`helm show chart oci://... --version <v>`, và **tự kiểm tra support matrix với version Kubernetes của
cluster** (Kubernetes 1.30, quyết định 2026-11-12; chưa kiểm chứng bằng render vì cần mạng).

Logic infra không đổi: `clusters/<env>/infra/<component>/release.yaml` (`chart`, `chartVersion`, `namespace`, `needs`...)
+ `values.yaml` (+ `<env>.yaml`, `secrets.<env>.enc.yaml` trong thư mục component, vẫn được đọc nếu có).
`clusters/<env>/infra/external-dns/values.yaml.gotmpl` đọc `.Values.environment.domain` / `.clusterName` từ
`clusters/<env>/config.yaml`.

**Bump chart hạ tầng = theo từng cluster, dev trước.** Mỗi cluster có bản `release.yaml` riêng: sửa
`clusters/dev/infra/<component>/release.yaml` (`chartVersion`) → MR → tag → bump `ref:` → kiểm dev; rồi staging; rồi
prod (`clusters/prod/infra/**` luôn cần duyệt trên Dependency Dashboard của Renovate, CODEOWNERS `/clusters/prod/` cần
thêm security). Renovate mở một cập nhật cho mỗi cluster.

### ingress-nginx: rủi ro và kế hoạch thay

Quyết định 2026-11-12: **giữ ingress-nginx tạm thời**. Dự án đã được Kubernetes SIG Network công bố ngừng phát
triển (11/2025, bảo trì best-effort tới 3/2026) → không còn bản vá bảo mật mới cho controller public. Giảm rủi ro
trong lúc chờ: không bật snippet annotations (mặc định chart tắt), theo dõi CVE, giới hạn LoadBalancer bằng
security group. Kế hoạch thay (cần quyết định riêng): Gateway API controller → đổi `ingress` của app sang
`httpRoute` (universal-app đã hỗ trợ) + thêm rule cho namespace gateway vào `networkPolicy.ingress`.

### Grafana admin

`clusters/<env>/infra/kube-prometheus-stack/values.yaml` (mọi cluster) dùng `grafana.admin.existingSecret: grafana-admin` (key `admin-user`,
`admin-password`) thay cho mật khẩu mặc định của chart. **Secret này phải được tạo trước** trong namespace
`monitoring` (ExternalSecret hoặc Terraform), nếu không pod Grafana không khởi động. `verify.sh --only
infra-secrets` FAIL nếu ai đó đặt `grafana.adminPassword`.

### Namespace và Pod Security

Release `namespaces` (sinh bởi `k8s-platform/helmfile.yaml.gotmpl` từ danh sách namespace app tự tính + mức
hạ tầng trong `clusters/<env>/infra/namespaces/values.yaml`; chart universal-app, lưu ở `kube-system`) tạo mọi
namespace và chạy trước mọi release khác (`needs`). `helmDefaults.createNamespace: false`.
Mức Pod Security và default-deny của namespace app lấy từ `clusters/<env>/config.yaml` (`podSecurity`, `namespaces.defaultDeny`).

| Namespace | Pod Security | NetworkPolicy |
|---|---|---|
| của app (tự tính từ `deploy/<env>/`: `namespaceOverride` hoặc tên thư mục) | dev: audit+warn `restricted` (không enforce); staging/prod: enforce `restricted` | prod: `default-deny` (Ingress+Egress, chừa DNS) + policy của từng app |
| `monitoring` | enforce `privileged` (node-exporter) | không |
| `ingress-nginx`, `cert-manager`, `external-secrets`, `external-dns` | enforce `baseline`, audit/warn `restricted` | không |

Mức của namespace hạ tầng là giả định theo chart upstream, **chưa kiểm** (cần render với mạng). Namespace có
`helm.sh/resource-policy: keep`: gỡ release `namespaces` không xóa namespace.

**Lần apply đầu trên cluster đã có namespace** (do `createNamespace` cũ): Helm từ chối nhận object đã tồn tại.
Nhận từng namespace vào release (người có quyền, đúng context, sau khi kiểm tra):
```bash
kubectl --context <ctx> annotate namespace <ns> meta.helm.sh/release-name=namespaces meta.helm.sh/release-namespace=kube-system
kubectl --context <ctx> label namespace <ns> app.kubernetes.io/managed-by=Helm
helmfile -e <env> --kube-context <ctx> -l app=namespaces diff     # xem nhãn PSS sẽ thêm; enforce restricted có thể chặn pod mới không đạt
```
Bật enforce `restricted` ở prod chỉ sau khi `helmfile -e prod --kube-context <ctx> -l group=infra,app=namespaces diff` và mọi pod đang
chạy đạt chuẩn (`kubectl --context <ctx> label --dry-run=server --overwrite ns <ns> pod-security.kubernetes.io/enforce=restricted`
in cảnh báo cho pod vi phạm).

## Runbook

### Release kẹt `pending-install` / `pending-upgrade` / `pending-rollback`

Triệu chứng: apply lỗi `another operation (install/upgrade/rollback) is in progress`, hoặc job `apply:<env>` báo
`releases not deployed cleanly` (`ci-helmfile.sh` kiểm `helm list --failed --pending` sau apply). Thường do job
bị hủy/timeout giữa chừng. Chỉ người có quyền apply env đó, sau khi xác nhận context:

```bash
CTX=<context của env>; NS=<namespace>; REL=<release>
kubectl config view --context "$CTX" --minify -o jsonpath='{.clusters[0].cluster.server}'   # đúng cluster?
helm --kube-context "$CTX" -n "$NS" status "$REL"            # trạng thái pending-*
helm --kube-context "$CTX" -n "$NS" history "$REL" --max 10   # tìm revision "deployed" gần nhất
# Không có job/hook nào của release đang chạy?
kubectl --context "$CTX" -n "$NS" get jobs,pods -l app.kubernetes.io/instance="$REL"
helm --kube-context "$CTX" -n "$NS" rollback "$REL" <revision-deployed> --wait --timeout 10m
```
Rồi chạy lại pipeline của commit đó (không apply tay từ máy cá nhân). **Không** xóa Secret `sh.helm.release.v1.*`
trừ khi rollback thất bại và đã escalate platform: xóa sai revision làm mất lịch sử rollback.
`pending-install` (lần cài đầu) không có revision để rollback: `helm uninstall` release đó là thao tác phá hủy
(T6) — chỉ làm khi chủ app đồng ý và đã xem `kubectl get all` của namespace.

### Migration DB (hook `pre-upgrade`) và rollback

`atomic: true` rollback **Kubernetes object**, không rollback **schema DB**. Job migrate (orders-api) chạy trước
khi Deployment mới lên; nếu Deployment mới lỗi, pod cũ chạy lại trên schema đã đổi. Quy tắc bắt buộc:
- Migration phải **tương thích ngược** (expand → deploy → contract): thêm cột/bảng nullable trước, code mới dùng
  chúng, xóa/đổi tên ở **release sau** khi bản cũ không còn chạy.
- Không gộp migration phá hủy (drop/rename/đổi kiểu) vào cùng release với code dùng schema mới.
- Migration lỗi → hook fail → upgrade dừng, Deployment không đổi; sửa migration và chạy lại pipeline.
- SA/SecretStore/ExternalSecret của orders-api là hook `before-hook-creation`: mỗi upgrade được tạo lại; Secret
  `orders-api-db` được giữ (`creationPolicy: Orphan`). Lần cài **đầu**, Helm không chờ ESO đồng bộ: Job migrate
  có thể báo `CreateContainerConfigError` vài giây tới khi Secret xuất hiện (giới hạn `activeDeadlineSeconds: 600`).

### Kiểm tra cấu hình GitLab (ngoài repo, AUDIT F-17)

Repo không chứng minh được các thiết lập này; người quản trị project xác nhận và ghi lại trước khi bật prod:
- Protected environment `production`: approval bắt buộc (≥ 1, không phải người merge), chỉ nhóm deployer.
- "Prevent outdated deployment jobs" bật; branch `main` và tag protected; "Minimum role to use pipeline
  variables" = No one allowed; runner `prod-deployer` chỉ chạy protected ref.
- Trust policy role OIDC prod giới hạn `sub` theo project + `ref_type:branch:ref:main` + environment `production`
  (`aws iam get-role --role-name gitlab-k8s-deploy-apply-prod --query Role.AssumeRolePolicyDocument`).
- `apply:prod` chạy `helmfile apply` (tính lại diff tại thời điểm apply): so sánh với log `diff:prod` của cùng
  commit; khác biệt bất ngờ → hủy job.

## Lỗi thường gặp

| Triệu chứng | Nguyên nhân | Cách sửa |
|---|---|---|
| `DEPLOY_DIR chưa đặt` | Chạy helmfile không có `DEPLOY_DIR` | `export DEPLOY_DIR=../k8s-deploy/deploy` |
| `env <env>: thư mục .../<env>/ không tồn tại ...; không fallback sang env khác` | Sai env hoặc sai `DEPLOY_DIR` | Kiểm tra `ls $DEPLOY_DIR` |
| `môi trường '<env>' không được hỗ trợ: không có clusters/<env>/config.yaml` | Không có `clusters/<env>/config.yaml` | Dùng env có thư mục `clusters/<env>/config.yaml` (không fallback sang env khác) |
| `VALUES_DIR='...' còn thư mục infra/` (hoặc `environments/`) `ở gốc` | Cây cũ trước `clusters/` | Xóa thư mục gốc; cấu hình nằm ở `clusters/<env>/` |
| `thiếu thư mục .../clusters/<env>/infra/` (hoặc `_shared/`) | Cluster chưa có hạ tầng | Tạo `clusters/<env>/infra/_shared/repositories.yaml` |
| `env <env>: ... không có app nào` | `deploy/<env>/` rỗng | Thêm ít nhất một `<app>/values.yaml` |
| `còn thư mục releases/ (bố cục trước k8s-platform 4.0.0)` | `VALUES_DIR` còn `releases/` | Xóa `releases/` (dữ liệu đã ở k8s-deploy) |
| `deploy/<env>/<app>/<file>: không được phép` | File lạ trong thư mục app (vd `dev.yaml` cũ) | Gộp vào `values.yaml`, xóa file |
| `thiếu values.yaml` | Thư mục app không có `values.yaml` | Tạo `values.yaml` hoặc xóa thư mục |
| `trùng tên release hạ tầng` / `phải là DNS-1123` | Tên thư mục không hợp lệ | Đổi tên thư mục |
| `secrets.yaml: chưa mã hóa SOPS` | `secrets.yaml` plaintext | `sops encrypt --config <k8s-platform>/.sops.yaml --in-place ...`; nếu đã push plaintext: xoay secret trước (`docs/PLATFORM.md` §2.4) |
| `whitelist mồ côi` / `key '...' không được phép trong whitelist` / `whitelist không được ghi đè` / `cần <x>.enabled: true` | Whitelist sai hợp đồng | [Mục 4](#4-mở-truy-cập-theo-nguồn-whitelist) |
| `appChart.version '...' phải là SemVer cố định` | `latest` hoặc range trong `clusters/<env>/config.yaml` | Pin `X.Y.Z` |
| Lỗi `fromYaml` không có tên file | YAML sai cú pháp trong `deploy/<env>/` | `scripts/verify.sh --only assert:<env>` chỉ ra file |
| `basic credential not found` / `401` khi pull chart | Chưa login registry OCI | `aws ecr get-login-password ... \| helm registry login ...` hoặc `APP_CHART` |
| `looks like "https://..." is not a valid chart repository` | Offline, Helmfile `repo add` | `--skip-refresh` |
| `executable file not found: kustomize` | Release infra có patches | Cài `kustomize` hoặc bỏ release đó khỏi selector |
| `values don't meet the specifications of the schema` | Key sai trong chart values (schema universal-app chặn key lạ, vd probe/resources đặt ngoài `deployment:`) | Xem `helm show values` / README chart |
| Xóa thư mục nhưng pod vẫn chạy | Xóa thư mục không gỡ release | Mục 7 |
| `UPGRADE FAILED: ... field is immutable` | Đổi `nameOverride`/selector/`volumeClaimTemplates` | Không đổi trên release đang chạy; cần kế hoạch recreate |
| `context deadline exceeded` lúc apply | Pod không Ready (probe, image, quota) → `atomic` rollback | `kubectl --context <ctx> -n <ns> describe pod`, events |

## Best practices

- Một app = một thư mục **mỗi env**; mỗi `values.yaml` đầy đủ, đọc riêng là hiểu (không values chung).
- Đổi giống nhau cho nhiều env → sửa từng file trong cùng MR (hoặc MR riêng để promote dev → staging → prod).
- Pin mọi thứ: version chart (`clusters/<env>/config.yaml`), tag image (prod nên dùng `digest`).
- Bump chart theo thứ tự dev → staging → prod, mỗi env một MR.
- Luôn xem `diff` trước `apply`; `apply` có selector (`-l app=...`) khi chỉ đổi một app.
- Không `kubectl edit` resource do Helmfile quản lý — lần apply sau sẽ ghi đè.
- Xóa app: `destroy` có selector trước (được phê duyệt), xóa thư mục sau.
- Secret ứng dụng → ESO; SOPS chỉ cho giá trị cần lúc render.
- PDB `maxUnavailable: 1` (không `minAvailable` = replicas) để drain node không bị chặn.

## Nâng cấp từ platform 3.x

4.0.0 là **breaking** (D59): bố cục dữ liệu đổi, không tương thích ngược.

| 3.x (k8s-platform) | 4.0.0 |
|---|---|
| `releases/_shared/common.yaml`, `releases/_shared/<env>.yaml` khối `environment:` | `clusters/<env>/config.yaml` (k8s-platform) |
| `releases/_shared/*.yaml` phần chart values (values chung) | không còn: chép vào từng `deploy/<env>/<app>/values.yaml` |
| `releases/<svc>/values.yaml` + `<env>.yaml` + `env.yaml.gotmpl` | một file `deploy/<env>/<svc>/values.yaml` (k8s-deploy) |
| `releases/<svc>/secrets.<env>.enc.yaml` | `deploy/<env>/<svc>/secrets.yaml` |
| `release.yaml`: `namespace` | `namespaceOverride` trong `values.yaml` |
| `release.yaml`: `environments`, `enabled` | có/không có thư mục `deploy/<env>/<svc>/` |
| `release.yaml`: `installed: false` | `helmfile -e <env> -l app=<svc> destroy` (T6, phê duyệt) rồi xóa thư mục |
| `release.yaml`: `chart`, `chartVersion`, `needs`, `labels`, patches, remote git values | **bỏ** (không có thay thế cho app) |
| `VALUES_DIR` chứa `releases/` + `infra/` | `VALUES_DIR` chứa `clusters/`; `DEPLOY_DIR` bắt buộc |
| `infra/<component>/` (chung mọi env) + `infra/<component>/prod.yaml` | `clusters/<env>/infra/<component>/` (mỗi cluster một bản; overlay prod gộp vào `values.yaml` của prod) |

orders-api đã được chuyển bằng cách gộp các lớp cũ; render của `helmfile template` dev/staging/prod giống hệt trước
khi chuyển (261/263/265 document, 0 dòng diff); bước chuyển `environments/` + `infra/` → `clusters/<env>/` cũng cho
`helmfile template` và `list` giống hệt, `lint` 7/7 mỗi env — theo báo cáo của người thực hiện refactor, chưa chạy lại
khi viết tài liệu này.
# k8s-platform
