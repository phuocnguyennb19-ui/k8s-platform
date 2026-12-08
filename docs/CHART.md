# Chart universal-app trong k8s-platform

Chart dùng chung của platform team: [`charts/universal-app`](../charts/universal-app/README.md). README của chart viết tay:
kiến trúc, tham chiếu values, cách dùng với Helm CLI, Helmfile, Argo CD, Flux. Đây là chart ứng dụng duy nhất (D56, D57).

Hướng dẫn tổng thể (secret, CI/CD hai repo, nâng version): `PLATFORM.md`. Hợp đồng Helmfile: `ARCHITECTURE.md`.

## Cây thư mục

```
k8s-platform/   (chỉ phần liên quan chart)
├── .gitlab-ci.yml              # pipeline chart: validate.sh (Helm 3, Helm 4), kubeconform, version-bump, package, publish
├── CODEOWNERS                  # serviceaccount (RBAC), extra-objects, _helpers, schema cần platform + security
├── scripts/
│   ├── verify-chart.sh         # kubeconform, version-bump (shellcheck: verify.sh)
│   ├── release-chart.sh        # kiểm tag + package + push OCI (job tag)
│   └── aws-oidc.sh             # GitLab OIDC → AWS role (job publish)
├── charts/universal-app/
│   ├── Chart.yaml              # version (SemVer), kubeVersion >=1.30.0-0 (từ 2.0.0); không có appVersion
│   ├── values.yaml             # default + comment "# --"
│   ├── values.schema.json      # chặn key lạ và kiểu sai
│   ├── README.md               # tài liệu chart (viết tay, được đóng gói)
│   ├── CHANGELOG.md            # thay đổi từ 2.0.0 (Breaking, Added, Changed, Fixed), được đóng gói
│   ├── docs/upgrade-2.0.md     # nâng 1.4.x → 2.0.0: thứ tự cho release hạ tầng, lệnh kiểm trước khi nâng pin
│   ├── .helmignore             # loại examples/, tests/ khỏi gói OCI
│   ├── templates/              # _helpers.tpl + một file cho mỗi loại resource + NOTES.txt (cảnh báo checksumSalt)
│   ├── examples/NN-*.yaml      # 17 bộ values mẫu (01-default … 17-workload-isolation)
│   └── tests/validate.sh       # kiểm tra offline (lint, render nhiều version K8s, ca lỗi)
└── .verify/chart/rendered/     # (gitignored) render K8s 1.30.0 cho bước kubeconform
```

## Values đi vào chart thế nào

Từ platform 4.0.0, chart values của application nằm ở repo **k8s-deploy**, mỗi env một bộ độc lập. Helmfile
(`helmfile.yaml.gotmpl`) đưa vào chart theo thứ tự, **file sau thắng file trước** (map gộp sâu, list bị thay cả cụm):

| # | File | Bắt buộc | Ghi chú |
|---|---|---|---|
| 1 | `values.yaml` của chart (version theo env) | — | default của chart |
| 2 | `deploy/<env>/<app>/values.yaml` | có | chart values đầy đủ của app ở env đó; không có values chung, không gộp với env khác |
| 3 | `deploy/<env>/whitelist/<app>.yaml` | không | chỉ `networkPolicy.ingress`, `networkPolicy.egress`, `ingress.annotations`, `service.loadBalancerSourceRanges`; chỉ thêm, không ghi đè bước 2 |
| 4 | `deploy/<env>/<app>/secrets.yaml` | không | SOPS, helm-secrets giải mã; chỉ `secret.stringData` / `secret.data` |

(`E2E_OVERLAY_DIR` chèn thêm overlay giữa bước 3 và 4, chỉ trong test.)

Key của chart mà Helmfile cũng đọc: `namespaceOverride` → namespace của release (rỗng thì tên thư mục app); `<top>.enabled`
của `networkPolicy` / `ingress` / `service` → điều kiện để whitelist được nhắm tới. Mọi key khác Helmfile chuyển nguyên
cho chart. Render một app không qua Helmfile (đúng khi app không có whitelist/secrets):

```bash
helm template orders-api charts/universal-app -n orders --kube-version 1.30.0 --api-versions monitoring.coreos.com/v1 \
  -f ../k8s-deploy/deploy/dev/orders-api/values.yaml
```

## Version chart theo môi trường

Mỗi env pin chart trong `clusters/<env>/config.yaml` của k8s-platform (giá trị Helmfile, không phải chart values):

```yaml
appChart:
  chart: oci://CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com/helm-charts/universal-app
  version: 1.0.0
```

- Một version cho **mọi** app của env; không pin riêng theo app (bỏ từ 4.0.0).
- `chart` phải là `oci://...`; `version` phải là SemVer cố định (`latest`, range → Helmfile `fail`). Đường dẫn local chỉ
  cho test; `APP_CHART=./charts/universal-app` dùng chart trong repo và bỏ `version` (CI từ chối).
- Hiện tại (2026-11-27): `charts/universal-app/Chart.yaml` = **2.0.0** (chart local, chưa publish; 1.5.0 không phát hành). Layout 4-repo pin
  `appChart.version` trong `environments/<env>.yaml` của từng repo: dev/staging **1.4.1**, prod **1.3.0**.
  `clusters/{dev,staging,prod}/config.yaml` (layout 4.x, chỉ để rollback) vẫn pin **1.0.0**.
- Bump: Renovate mở MR cho `clusters/dev/config.yaml` trước (minor/patch tự merge), `clusters/staging/config.yaml`/`clusters/prod/config.yaml` cần duyệt trên
  Dependency Dashboard. Thay đổi tới k8s-deploy khi `ref:` trỏ tag platform mới. Xem chart/version mỗi env không tải gì:
  `DEPLOY_DIR=../k8s-deploy/deploy helmfile -e <env> list --skip-deps`.

## Kiểm tra schema values

Hai lớp, theo thứ tự:

1. **Helmfile, trước khi gọi Helm** (`helmfile.yaml.gotmpl`): `values.yaml` là map YAML không rỗng; `namespaceOverride`
   là DNS-1123; `secrets.yaml` đã mã hóa và chỉ có `secret`/`sops`; whitelist đúng 4 đường dẫn, đúng kiểu, đích đang
   bật, không ghi đè. Lỗi → `fail` có tên file (trừ YAML sai cú pháp: dùng `scripts/verify.sh --only assert:<env>`).
2. **Chart, lúc render** (`values.schema.json`): Helm kiểm values đã gộp; key lạ ở cấp cao nhất và trong mọi object
   chart định nghĩa, sai kiểu → `values don't meet the specifications of the schema`. Rồi template `fail` cho các luật
   không diễn đạt được bằng schema (Ingress không có host, image thiếu tag/digest, CRD thiếu...).

Kiểm nhanh một app: `APP_CHART=./charts/universal-app DEPLOY_DIR=../k8s-deploy/deploy helmfile -e <env> -l app=<app> lint --skip-deps`.

## Kiểm tra

```bash
bash charts/universal-app/tests/validate.sh                  # lint + render 1.30.0/1.30.14/1.37.3 + ca lỗi, offline
bash charts/universal-app/tests/validate.sh 1.30.0           # chỉ một version Kubernetes
bash tests/second-layer/run.sh dev staging                   # lớp chặn thứ hai: Kyverno CI, RBAC, VAP kp-boundary (D65)
bash tests/policy-admission/run.sh                           # policy/kyverno trên API server thật (kind + Kyverno 1.20; D67)
bash scripts/e2e.sh --offline-only --envs dev,staging        # e2e phần offline, không đụng prod
RENDER_OUT=.verify/chart/rendered bash charts/universal-app/tests/validate.sh   # giữ render 1.30.0 cho kubeconform
VERIFY_NETWORK=1 scripts/verify-chart.sh --only kubeconform
VERIFY_BASE_REF=origin/main scripts/verify-chart.sh --only version-bump
scripts/verify.sh --only chart                               # verify.sh gọi validate.sh
```

File không có quyền thực thi: luôn chạy bằng `bash`. Script chạy được với bash 3.2 của macOS. Exit 0 = `ALL CHECKS
PASSED`, 1 = có FAIL. Có `kubeconform` thì bước 2 kiểm thêm schema; không có → in `SKIP kubeconform`.

| Bước của `validate.sh` | Nội dung |
|---|---|
| 1. lint | `helm lint` với values mặc định và từng `examples/*.yaml`. `helm lint` không có `--api-versions`, nên example cần API của CRD (HTTPRoute, ServiceMonitor) chỉ được kiểm ở bước 2 |
| 2. template | `helm template --kube-version <v> --api-versions gateway.networking.k8s.io/v1 --api-versions monitoring.coreos.com/v1` cho values mặc định và 17 example, với từng version; có kubeconform thì `-strict -ignore-missing-schemas` (bỏ qua CRD; CI nạp schema CRD qua `verify-chart.sh --only kubeconform`) |
| 3. ca lỗi | 14 bộ values sai phải fail với đúng thông báo: key lạ, `service.type` sai, CronJob thiếu `schedule`, Ingress không có Service, image thiếu tag/digest, tên CronJob/StatefulSet quá 52 ký tự, `rbac.create` thiếu rules, Kubernetes < 1.30, ServiceMonitor/HTTPRoute khi cluster không có CRD, preset anti-affinity sai, autoscaling cho DaemonSet, `extraPodSpec` đè field chart quản lý. Từ 2.0.0 thêm: `extraObjects` ngoài allowlist theo chế độ (RBAC, admission, CRD, cluster-scoped, kind lạ, namespace khác, Secret service-account-token), Kubernetes < 1.30, mọi field `extraPodSpec` ngoài allowlist trên từng đường (shared, deployment, worker, job, cronjob, StatefulSet, DaemonSet, cả khi `--skip-schema-validation`), volume `hostPath`, Pod/controller trong `extraObjects`, HPA utilization thiếu request, PDB cho DaemonSet, port Ingress/HTTPRoute không có trong Service, `platform.checksumSalt` ngắn |
| 4. API tùy chọn | ServiceMonitor được render khi cluster phục vụ `monitoring.coreos.com/v1` |
| 5. policy platform (FU-13) | `kyverno apply ../../policy/kyverno` trên mọi example, mọi version: phải 0 fail (example là thứ team app chép). Bỏ qua render `default` (không phải app). Không có `kyverno` (≥ 1.20) → in `SKIP kyverno`. `POLICY_DIR` đổi vị trí policy |

## Ràng buộc của chart từ 2.0.0

Chi tiết cho người viết values: `charts/universal-app/README.md` (mục `extraObjects allowlist`, `extraPodSpec allowlist`),
`CHANGELOG.md`, hướng dẫn nâng cấp `charts/universal-app/docs/upgrade-2.0.md`. Quyết định: D63, D64.
`kubeVersion: ">=1.30.0-0"`; `validate.sh` mặc định kiểm 1.30.0 (sàn), 1.30.14 (cluster thật cao nhất), 1.37.3 (schema
kubeconform mới nhất).

### extraObjects: hai chế độ

| Chế độ (`platform.extraObjects.mode`) | Ai dùng | Kind cho phép (theo kind + API group) | Namespace |
|---|---|---|---|
| `app` (mặc định) | mọi release app/service | ConfigMap, Secret (trừ type `kubernetes.io/service-account-token`), Service (chỉ ClusterIP, kể cả headless; không `externalIPs`), ServiceAccount, PersistentVolumeClaim, NetworkPolicy, ExternalSecret, SecretStore | nếu đặt, phải bằng namespace của release |
| `infrastructure` | `namespaces-apps`, `namespaces-services`, `namespaces-infra`, `platform-rbac`, `platform-vap`, `cluster-issuers` | kind của `app` + Namespace, Role, RoleBinding, ClusterRole, ClusterRoleBinding, ValidatingAdmissionPolicy, ValidatingAdmissionPolicyBinding, ClusterIssuer | tùy ý |

- Cả hai chế độ: từ chối Pod và mọi controller tạo pod. Mọi kind ngoài danh sách bị từ chối, kể cả webhook, CRD và CRD tạo
  pod (KEDA ScaledJob, Argo Rollout). Thêm kind = thay đổi chart có review (và bump version).
- **Cờ `infrastructure` chỉ do lớp platform đặt**: helmfile của k8s-cluster-infra, k8s-deploy, k8s-platform-service, cho
  đúng các release mang object platform. Không bao giờ từ values của app/service. Repo hiện không có lớp `_platform/enforced`;
  helmfile của k8s-deploy và k8s-platform-service từ chối khóa `platform` trong values của app/service (patch ngoài
  `.review/chart-2.0/external-patches/`, đã áp vào bản local 2026-11-27). Lớp chặn thứ hai (D65, `tests/second-layer/`): RBAC của
  danh tính deploy app + VAP `kp-boundary-<repo>` + cổng CI `policy:<env>`; không thêm policy trùng lặp.
- Service: `externalIPs` bị từ chối ở mọi Service (chart, worker, `extraObjects`, cả hai chế độ; CVE-2020-8554). Kyverno
  `disallow-service-externalips` chặn cả nguồn ngoài chart trong manifest đã render; `disallow-node-pinning` chặn
  `nodeName`/`schedulerName`.
- Deprecated (vẫn render, NOTES cảnh báo): `SecretStore` và `ServiceAccount` có annotation workload identity trong
  `extraObjects` của release app. Lộ trình: platform cấp secret store và identity theo env (D65).
- Rollout từng env: `docs/rollout-2.0.md`.
- Cờ đi cùng pin: patch helmfile chỉ bật cờ khi chart ≥ 2.0.0, nên nâng pin = bật cờ trong cùng thay đổi. Nâng pin mà thiếu
  patch → release mang object platform render fail (không apply gì).
- Đường rollback 4.x (`helmfile.yaml.gotmpl` của k8s-platform, `scripts/verify.sh`, `scripts/e2e.sh`) không dùng được với
  chart 2.0.0 (release `namespaces` cần chế độ hạ tầng, file 4.x không được sửa): giữ chart 1.x cho đường đó.

### Các ràng buộc khác

| Ràng buộc | Nội dung | Thoát hiểm |
|---|---|---|
| `extraPodSpec` allowlist | chỉ `dnsConfig`, `dnsPolicy`, `enableServiceLinks`, `hostAliases`, `readinessGates`, `setHostnameAsFQDN`; field chart quản lý → thông báo chỉ key thay thế; field khác (nodeName, hostNetwork, serviceAccount, runtimeClassName...) → fail | không có: thêm field = key riêng, có review |
| Không `hostPath` | mọi danh sách volume của mọi workload | `persistence`, volumeClaimTemplate, emptyDir, configMap, secret, projected |
| `extraObjects` allowlist theo chế độ | xem bảng trên; Pod/controller bị từ chối ở mọi chế độ (kể cả trong `List`, sau `tpl`) | `workers`, `jobs`, `cronJobs`, `deployment.kind` |
| HPA cần request | target `Utilization` (kể cả HPA không có metric = 80% CPU) cần request tương ứng trên container `app` | `autoscaling.allowMissingRequests: true` khi namespace có LimitRange |
| PDB không cho DaemonSet | drain bỏ qua pod DaemonSet | — |
| Port Ingress/HTTPRoute | chuỗi số → `number`; tên DNS-1035 ≤ 15 ký tự; trỏ vào Service của chart thì phải có trong `service.ports` | `paths[].service` cho Service khác |
| `platform.checksumSalt` | salt (≥ 16 ký tự, không render) cho `checksum/secret`; không đặt = hash như 1.4.1 + cảnh báo NOTES | đặt theo env từ file SOPS; đặt lần đầu = rollout một lần |
| `podAntiAffinityPreset` | workload đặt preset riêng thì thay cả khối (không gộp key) | lặp lại `topologyKey`/`weight` trong workload |
| Image pin (FU-13) | `image.tag: latest` (mọi kiểu chữ) hoặc tag rỗng/trắng → fail nếu không có `image.digest` (main, worker, job, cronJob); image chuỗi của init container/sidecar không có tag, hoặc tag `latest`, và không có `@sha256:` → fail. Cùng luật với policy `require-pinned-images`, nên lỗi lộ ra khi render thay vì ở CI/admission | `image.digest` (`<repo>@sha256:...`) |
| `resources` và probe **không kế thừa** | `deployment.resources` và `deployment.*Probe` chỉ áp cho Deployment chính. Mỗi worker, job, cronJob (và mỗi sidecar) tự khai báo `resources`; mỗi workload chạy lâu (Deployment/StatefulSet/DaemonSet chính, mỗi worker) tự khai báo `readinessProbe`. Job/CronJob không cần probe. Policy `require-resources-and-probes` từ chối workload thiếu (CI và admission) | — (khai báo trong từng workload; xem `examples/`) |

Các ràng buộc này là lớp chart (render offline). Ranh giới thật vẫn là admission (Kyverno `policy/kyverno/`, PSA, VAP):
CRD có pod template (Argo Rollout, CR của operator) và container `privileged` không do chart chặn.

## Yêu cầu của chart

Điều kiện để chart render và chạy, trên mọi cluster Kubernetes (kind, k3s, EKS không có platform). Không phụ thuộc
Kyverno, VAP hay namespace của platform.

- Kubernetes `>=1.30` (`kubeVersion` trong `Chart.yaml`).
- CRD chỉ khi values bật tính năng dùng nó: `serviceMonitor` → `monitoring.coreos.com/v1`; `httpRoute` →
  `gateway.networking.k8s.io/v1`; `ExternalSecret`/`SecretStore` (hoặc CR khác) trong `extraObjects` → CRD tương ứng.
  Values mặc định chỉ render object lõi. Thiếu API → render fail, nêu API cần.
- Thành phần cho tính năng tùy chọn: ingress controller + IngressClass (`ingress`), StorageClass (`persistence`),
  metrics-server (`autoscaling`), CNI có NetworkPolicy (`networkPolicy`). Bảng đầy đủ: README chart, mục
  "Chart requirements".

### Field cần Kubernetes mới hơn (Fields that need a newer Kubernetes)

Field có feature gate tắt mặc định ở ít nhất một phiên bản chart hỗ trợ: API server không bật gate nhận object nhưng
**bỏ field lặng lẽ**. Từ 2.1.0 (F3) chart chỉ render field khi phiên bản đích (`helm --kube-version`, `kubeVersion` của
helmfile, hoặc cluster thật khi install) ≥ bản GA; nếu không, render fail và nêu field, phiên bản cần, phiên bản đích.

| Field | Id trong `compatibility.allowBeforeGA` | Alpha | Beta (mặc định) | GA = mức tối thiểu |
|---|---|---|---|---|
| `service.trafficDistribution: PreferClose` (cả Service của worker) | `trafficDistribution` | 1.30 | 1.31 (bật) | 1.33 |
| `trafficDistribution: PreferSameZone` / `PreferSameNode` | `trafficDistribution` | 1.33 | 1.34 (bật) | 1.35 |
| `<workload>.resizePolicy` | `resizePolicy` | 1.27 | 1.33 (bật) | 1.35 |
| `jobs/cronJobs.<key>.successPolicy` | `successPolicy` | 1.30 | 1.31 (bật) | 1.33 |
| `podSecurityContext.seLinuxChangePolicy` | `seLinuxChangePolicy` | 1.32 | 1.33 (bật) | 1.36 |
| `podSecurityContext.supplementalGroupsPolicy` | `supplementalGroupsPolicy` | 1.31 | 1.33 (bật) | chưa GA ở 1.37 → luôn cần id |
| `<workload>.lifecycle.stopSignal` | `stopSignal` | 1.33 (chưa đối chiếu) | — | chưa GA ở 1.37 (chưa đối chiếu) → luôn cần id |
| `lifecycle.{preStop,postStart}.sleep.seconds: 0` | `sleepZero` | 1.32 | 1.33 (bật) | 1.34 |
| `autoscaling.behavior.{scaleUp,scaleDown}.tolerance` | `hpaTolerance` | 1.33 | 1.35 (tắt) | 1.37 |

Nguồn: bảng feature gate trên kubernetes.io (`/docs/reference/command-line-tools-reference/feature-gates/`, bản v1.37,
đọc 2026-12-01). Chưa đối chiếu với KEP/CHANGELOG; `stopSignal` (ContainerStopSignals) không có trong bảng đã đọc nên
coi là chưa GA.

**Cờ bỏ qua** `compatibility.allowBeforeGA: [<id>]`: chỉ dùng khi cluster đã tự bật feature gate. **Rủi ro**: cluster
không bật gate sẽ bỏ field lặng lẽ (Service không có traffic distribution, pod không có resize policy, Job bỏ qua
success policy). Sau lần deploy đầu, kiểm `helm diff` rỗng hoặc `kubectl get -o yaml` còn field.

Không chặn (beta bật mặc định trên mọi phiên bản từ 1.30, API server mặc định giữ field): `sleep` > 0 giây (GA 1.34),
`backoffLimitPerIndex`/`maxFailedIndexes` (1.33), `podReplacementPolicy` (1.34), `podFailurePolicy` (1.31), `ordinals`
(1.31), `persistentVolumeClaimRetentionPolicy` (1.32), PDB `unhealthyPodEvictionPolicy` (1.31), sidecar
`restartPolicy: Always` (1.33). Cluster managed tắt một gate beta mặc định bật thì chart không phát hiện. Object truyền
thẳng (`extraContainers`, `sidecars`, `initContainers`, `volumes`, probe, `extraObjects`) không được soi: ví dụ volume
`image` (ImageVolume) hay `resizePolicy` của sidecar không bị chặn.

## Yêu cầu của cluster do platform quản lý

Hàng rào admission của cluster k8s-platform. **Không phải điều kiện để chart chạy**: là ranh giới bảo mật của platform,
do admin cluster cài; chart chạy được trên cluster không có chúng (kiểm chứng trên kind trắng:
`.review/fix-deploy-2.1/REPORT.md`).

| Thành phần | Ai cài | Kiểm gì |
|---|---|---|
| Namespace PSA `restricted` (`pod-security.kubernetes.io/enforce`) + label `app.kubernetes.io/part-of: k8s-deploy` hoặc `k8s-platform-service` | release `namespaces-apps` / `namespaces-services` | PSA restricted cho mọi pod; label `part-of` để VAP chọn namespace |
| VAP `kp-pod-security`, `kp-service-exposure`, `kp-boundary-<repo>` | release `platform-vap` (k8s-cluster-infra, tier bootstrap-policy) | pod security ngoài PSA, ngoại lệ Service type, quyền của danh tính deploy |
| Kyverno >= 1.20 với ValidatingPolicy trong `policy/kyverno/` | infra của platform | các rule liệt kê ở đó (externalIPs, ghim node...) |

`securityContext`/`podSecurityContext` mặc định của chart đạt PSA restricted. Ghi đè (một phần) có thể tạo pod bị
admission của platform từ chối; trên cluster không có hàng rào, pod đó chạy đúng như values viết.

## Pipeline (`.gitlab-ci.yml`)

```
MR / main               : lint:helm3 ── kubeconform     lint:helm4     shellcheck     version-bump (chỉ MR)
tag universal-app-v<ver>: (các job trên) → package (tag == Chart.yaml version, helm package)
                                         → publish (OIDC → kiểm tên role *-publish → ECR → helm push → đọc lại)
```

- `lint:helm3`, `lint:helm4`: `bash charts/universal-app/tests/validate.sh` trong image `alpine/helm` 3.22.1 và 4.3.1.
  `lint:helm4` kiểm trước rằng `helm version` là v4. `lint:helm3` giữ render 1.30.0 (`RENDER_OUT`) làm artifact
  `.verify/chart/rendered/`.
- `kubeconform`: `scripts/verify-chart.sh --strict --only kubeconform` trên artifact đó, schema `default` +
  datreeio/CRDs-catalog (pin commit). Cần mạng.
- Image CI pin theo version **và** digest (biến `*_IMAGE`), riêng `SHELLCHECK_IMAGE` mới pin tag.
- `publish`: `id_tokens` với `aud: https://CHANGEME-git-host` → role `gitlab-helm-charts-publish` (trust: project
  k8s-platform, **chỉ** tag `universal-app-v*`), account `CHANGEME-aws-account-id`, chỉ push `helm-charts/universal-app`.
  `AWS_ROLE_ARN` phải bằng `CHART_PUBLISH_ROLE_ARN` và tên role thật phải kết thúc bằng `-publish`. Trust mẫu: `PLATFORM.md` §3.
- `CODEOWNERS`: pipeline, scripts và các template tạo RBAC/object tùy ý cần platform + security duyệt.

## Quy trình release

1. MR thay đổi chart **kèm** bump `version` trong `charts/universal-app/Chart.yaml` (job `version-bump`).
2. Merge vào `main`.
3. Maintainer tạo tag `universal-app-v<version>` trên commit đã merge. Tag phải là **protected tag** (Settings →
   Repository → Protected tags: `v*` cho platform, `universal-app-v*` cho chart, chỉ Maintainer): role AWS chỉ tin tag
   theo tên, không biết tag có protected hay không. Tag `v<version>` trần là release k8s-platform; `release-chart.sh`
   từ chối nó.
4. Pipeline tag: tag ≠ version trong Chart.yaml → fail trước khi đóng gói. Thành công → chart ở
   `oci://CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com/helm-charts/universal-app:<version>`.
5. Bật **tag immutability** trên ECR repo: version đã publish không bao giờ bị ghi đè; muốn sửa thì release version mới.
6. Các env nhận version mới qua Renovate (`appChart.version` trong `clusters/<env>/config.yaml`, dev trước), xem `PLATFORM.md` §7.

Lần đầu: `clusters/{dev,staging,prod}/config.yaml` pin `universal-app` 1.0.0, nên phải publish `universal-app-v1.0.0` (hoặc
tag version hiện tại 1.3.0 rồi đổi pin) trước khi pipeline deploy chạy. Trust policy của role publish (ngoài repo) phải nhận
`universal-app-v*` trước đó.

## Quy tắc SemVer cho universal-app

Người dùng chart là các file `deploy/<env>/<app>/values.yaml` của k8s-deploy (và mọi repo dùng chart qua OCI). "Phá vỡ" = values đang hợp lệ cho ra kết quả khác ý hoặc bị từ chối.

| Bump | Khi nào | Ví dụ |
|---|---|---|
| **MAJOR** | Đổi/xóa key values, đổi default làm thay đổi resource đang chạy, đổi tên resource hoặc **selector labels** (Deployment không cho đổi selector → phải xóa/tạo lại), tăng `kubeVersion` tối thiểu, schema chặt hơn làm values cũ fail | đổi `deployment.ports` thành map |
| **MINOR** | Thêm tính năng tương thích ngược: key mới với default không đổi output cũ, loại resource mới (tắt mặc định) | thêm `httpRoute` |
| **PATCH** | Sửa lỗi template không đổi interface, sửa README, sửa schema cho đúng hợp đồng đã viết | sửa indent annotation |

- Pre-release để thử: `1.1.0-rc.1` (tag `universal-app-v1.1.0-rc.1`), chỉ dùng ở dev.
- Chart không có `appVersion`: tag image luôn đến từ values (`image.tag` hoặc `image.digest`; thiếu → render fail).
- Thay đổi chỉ trong `tests/`, `examples/` (bị `.helmignore` loại khỏi gói) không cần bump. `README.md` được đóng gói,
  nên sửa README cũng cần bump PATCH.
- Các thay đổi chặt hơn của bản nháp 1.5.0 (chưa phát hành) được gộp vào **2.0.0** (MAJOR), không có ngoại lệ (D64).

## Chưa kiểm chứng

- Pipeline chưa chạy trên GitLab thật; job `kubeconform` chưa chạy (máy kiểm không có kubeconform).
- `universal-app` chưa có version nào được publish lên ECR (repo đang ở 1.3.0; `clusters/<env>/config.yaml` pin 1.0.0).
