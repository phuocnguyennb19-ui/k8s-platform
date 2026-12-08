# Báo cáo: universal-app 2.0.0 (từ 1.5.0 chưa phát hành, 2026-11-27)

## 1. Tóm tắt

- **Version: 2.0.0** (MAJOR, đúng bảng SemVer của `docs/CHART.md`; ngoại lệ của D63 đã bỏ; D64). 1.5.0 không phát hành:
  không có pin, tag hay gói 1.5.0 nào trong 3 repo consumer, k8s-platform hay `audit/` (grep). Registry không kiểm
  (placeholder `CHANGEME-`, không được truy cập).
- Chưa publish. Không chạy `-e prod`. Không dùng git. Mọi lệnh helm/helmfile/kubeconform chạy với `KUBECONFIG=/dev/null`,
  không lệnh nào liên lạc với cluster.
- Mọi bước qua cổng ngay lần đầu, không bước nào bị loại.
- **Selector labels và tên resource của mọi consumer giống hệt 1.4.1** (0 lỗi identity/selector trên 161 file render).
- **Consumer bị ảnh hưởng: 6 release nền tảng** dùng chart làm "object carrier" (Namespace, RBAC, VAP, ClusterIssuer qua
  `extraObjects`): phải bật chế độ hạ tầng **cùng lúc** nâng pin. Patch sẵn trong `external-patches/` (chưa áp). Đã vá thử
  trên bản sao: 8/8 render hạ tầng dev/staging giống baseline 1.5.0 **từng byte**; k8s-deploy chỉ khác `helm.sh/chart`.
  App (`orders-api`, `grafana`) và mọi fixture: không ảnh hưởng.

| Bước | Trạng thái | Cổng | validate.sh | Khác biệt render mới so với bước trước |
|---|---|---|---|---|
| Backup | `backup-1.5.0/` (chart + CHART.md + DECISIONS.md) | — | — | — |
| B1 baseline | `baseline-1.5/` + `baseline-1.4.1x/` (1.4.1 render lại bằng bộ render mới; 107/107 file trùng giống hệt baseline cũ) | `C0-sanity` PASS | 264/0 | — |
| B2 kiểm kê | `extraobjects-inventory.md` | — | — | — |
| B3 k8s-cluster-infra | `extraobjects-inventory.md` §B3 | — | — | — |
| C1 extraObjects allowlist + 2 chế độ | PASS lần 1 | `gates/C1` | 297/0 | 10 render helmfile nền tảng chưa vá → fail (có chủ đích); bản đã vá: 0 khác |
| C2 version 2.0.0, D64, bỏ ngoại lệ | PASS lần 1; version-bump PASS (1.5.0→2.0.0, 1.4.1→2.0.0) | `gates/C2` | 297/0 | chỉ nhãn `helm.sh/chart` |
| C3 kubeVersion ≥ 1.30, ma trận mới | PASS lần 1 | `gates/C3` | 297/0 | 0 (render giống C2 từng byte, trừ tên thư mục tạm trong thông báo lỗi helmfile) |
| C4 `chmod +x tests/validate.sh` | PASS lần 1 | `gates/C4` | 297/0 | 0 |
| C5 tài liệu | PASS lần 1 | `gates/C5` (= trạng thái cuối) | 297/0 | 0 |

## 2. Kiểm kê extraObjects và allowlist cuối cùng

Chi tiết từng release, số lượng, namespace: `extraobjects-inventory.md`. Tóm tắt:

| Nơi dùng | Kind |
|---|---|
| App `orders-api` (k8s-deploy, 3 env) + fixtures | ExternalSecret, SecretStore (external-secrets.io), ServiceAccount; không đặt namespace |
| `namespaces-apps` (k8s-deploy) | Namespace, RoleBinding, NetworkPolicy (ở namespace khác release) |
| `namespaces-infra` | Namespace, RoleBinding |
| `platform-rbac` | ClusterRole, ClusterRoleBinding, Namespace, Role, RoleBinding, NetworkPolicy |
| `platform-vap` | ValidatingAdmissionPolicy, ValidatingAdmissionPolicyBinding |
| `cluster-issuers` | ClusterIssuer (cert-manager.io) |
| `namespaces-services` (k8s-platform-service) | Namespace, RoleBinding, NetworkPolicy (cùng khung `namespaces-apps`; hiện không có release vì chưa có service) |

**Chế độ `app` (mặc định)**: so khớp theo kind + API group; `metadata.namespace` nếu có phải bằng namespace của release.

| Kind | Lý do |
|---|---|
| ConfigMap | tập tối thiểu an toàn: cấu hình, không quyền |
| Secret (trừ type `kubernetes.io/service-account-token`) | tập tối thiểu; type service-account-token bị chặn vì khiến token controller cấp token dài hạn cho ServiceAccount bất kỳ được nêu tên (D-07) |
| Service | tập tối thiểu (Service phụ, vd. headless); rủi ro `externalIPs` ghi ở followups G6 |
| PersistentVolumeClaim | tập tối thiểu; chỉ là yêu cầu lưu trữ trong namespace |
| NetworkPolicy (networking.k8s.io) | tập tối thiểu; chart đã cho app đặt rule qua `networkPolicy`, thêm qua extraObjects không mở thêm năng lực, chỉ trong namespace của app |
| ServiceAccount | **consumer dùng** (`orders-api`): danh tính cho SecretStore/IRSA; không có quyền nếu không có RBAC (bị chặn ở chế độ app) |
| ExternalSecret (external-secrets.io) | **consumer dùng** (`orders-api`), namespaced |
| SecretStore (external-secrets.io) | **consumer dùng** (`orders-api`), namespaced; rủi ro provider auth ghi ở G6 |

**Chế độ `infrastructure`** (chỉ lớp platform đặt): tập của `app` + các kind dưới đây, namespace tùy ý.

| Kind | Release cần (B2) |
|---|---|
| Namespace | namespaces-apps, namespaces-services, namespaces-infra, platform-rbac |
| Role | platform-rbac |
| RoleBinding | namespaces-apps, namespaces-services, namespaces-infra, platform-rbac |
| ClusterRole, ClusterRoleBinding | platform-rbac |
| ValidatingAdmissionPolicy, ValidatingAdmissionPolicyBinding | platform-vap |
| ClusterIssuer (cert-manager.io) | cluster-issuers |

Luôn bị từ chối: Pod, PodTemplate, ReplicationController, ReplicaSet, Deployment, StatefulSet, DaemonSet, Job, CronJob (mọi
chế độ); ở chế độ app thêm RBAC, webhook/admission, CRD, mọi kind cluster-scoped, mọi kind không có trong danh sách (KEDA
ScaledJob, Argo Rollout, ConfigMap của API group lạ...). Không đưa vào hạ tầng những kind không ai dùng (webhook, CRD,
ClusterSecretStore...): thêm kind = thay đổi chart có review. Mỗi nhóm có `expect_fail` (29 ca mới) và test render
cho từng chế độ.

## 3. Consumer bị ảnh hưởng và patch

| Consumer | Ảnh hưởng với 2.0.0 khi chưa vá | Patch (`external-patches/`) | Kết quả trên bản sao đã vá |
|---|---|---|---|
| k8s-cluster-infra: `namespaces-infra`, `platform-rbac`, `platform-vap`, `cluster-issuers` (dev, staging) | render fail (`renders a Namespace (v1), a cluster-scoped kind`, `ValidatingAdmissionPolicy ... platform objects`, `ClusterIssuer ... cluster-scoped`) | `k8s-cluster-infra--01-extraobjects-infrastructure-mode.patch` (cờ, tự bật theo chart ≥ 2), `k8s-cluster-infra--02-pin-2.0.0-dev-staging.patch` | 8/8 file giống baseline 1.5.0 từng byte (và giống 1.4.1 sau chuẩn hóa nhãn chart) |
| k8s-deploy: `namespaces-apps` (dev, staging) | render fail → cả helmfile của repo fail | `k8s-deploy--01-...patch` (cờ + từ chối khóa `platform` trong values app), `k8s-deploy--02-pin-...patch` | dev/staging: chỉ khác `helm.sh/chart`; guard bắt được `platform` trong `deploy/dev/grafana/values.yaml` (thử trên bản sao) |
| k8s-platform-service: `namespaces-services` | (khi có service) render fail | `k8s-platform-service--01-...patch`, `--02-pin-...patch` | thêm service giả `demo-cache` trên bản sao: chưa vá + 2.0.0 fail; đã vá + 2.0.0 = chưa vá + 1.5.0 (manifest giống hệt); guard bắt `platform` trong values service |
| k8s-platform đường 4.x (`scripts/verify.sh`, `scripts/e2e.sh`, helmfile 4.x cấm sửa) | release `namespaces` fail nếu dùng chart local 2.0.0 | `k8s-platform--03-verify-sh-4x-layout-keeps-chart-1x.patch` (verify.sh); e2e.sh: followup G3 | `bash -n` OK; chưa chạy |
| App `orders-api`, `grafana`, 79 fixture | không | — | giống 1.4.1 trừ `helm.sh/chart` |

Cờ đi cùng pin: patch 01 đặt cờ khi `appChart.version` ≥ 2.0.0, hoặc khi chart local (`APP_CHART`) có `platform.extraObjects`
trong schema. Kiểm nhánh theo version bằng một state helmfile tối thiểu (đoạn mã trích nguyên từ patch): 1.4.1 → tắt,
1.5.0 → tắt, 2.0.0 → bật, 2.1.3 → bật. Không kiểm được qua helmfile đầy đủ vì chart OCI có registry placeholder (`helmfile build` cần phân giải chart).

## 4. Diff render so với 1.4.1 và 1.5.0 (`gates/C5/`)

Bộ render 2.0: examples (18 × 1.30.0/1.30.14/1.37.3), 79 fixture, 4 values k8s-deploy, 12 render helmfile (k8s-deploy,
k8s-platform-service, 4 release k8s-cluster-infra × dev/staging), cùng bộ đó trên bản sao consumer đã vá
(`helmfile-patched/`): 161 file. 1.4.1 được render lại bằng cùng bộ (`baseline-1.4.1x`); 107 file trùng với baseline cũ
`.review/chart-1.5/baseline` giống hệt từng byte.

| Nhóm | so với 1.5.0 | so với 1.4.1 | Giải thích |
|---|---|---|---|
| examples 01–08, 10–16, default (× 3 version) | chỉ `helm.sh/chart` | chỉ `helm.sh/chart` | |
| examples 09 (× 3) | chỉ `helm.sh/chart` | + mất `shareProcessNamespace: true` | thay đổi của D63 (allowlist `extraPodSpec`) |
| examples 17 (× 3) | chỉ `helm.sh/chart` | + `demo-thumbnails` `app.kubernetes.io/version: 2.1.0 → 0.9.3` | D63: worker dùng tag riêng |
| fixtures (79), values k8s-deploy (4) | chỉ `helm.sh/chart`; 3 ca âm vẫn fail cùng thông báo | như cột trái | |
| helmfile **chưa vá**: k8s-cluster-infra 8 file, k8s-deploy 2 file | render fail | render fail | **có chủ đích**: release mang object platform cần chế độ hạ tầng |
| helmfile chưa vá: k8s-platform-service 2 file | giống (cùng "no releases") | giống | chưa có service |
| helmfile **đã vá**: k8s-cluster-infra 8 file | **giống từng byte** | giống sau chuẩn hóa nhãn chart (namespaces-infra, platform-rbac, platform-vap, cluster-issuers chỉ có object `extraObjects`, không mang nhãn chart) | |
| helmfile đã vá: k8s-deploy 2 file | chỉ `helm.sh/chart` (app `orders-api`, `grafana`) | như cột trái | |

Số liệu: `vs 1.5`: 10 file khác ngoài nhãn chart = đúng 10 render chưa vá bị fail; `vs 1.4.1`: 16 = 10 + 6 example
(09, 17 × 3). 0 lỗi identity/selector/fileset ở cả hai (`compare-*.log`). Không có khác biệt ngoài dự kiến.

## 5. Lint, validate.sh, kubeconform (trạng thái cuối = `gates/C5`)

| Kiểm tra | Kết quả |
|---|---|
| `helm lint --strict` (defaults + example không cần CRD) | PASS |
| `bash tests/validate.sh` (mặc định mới: 1.30.0, 1.30.14, 1.37.3) | 297 PASS / 0 FAIL (1.5.0 trên cùng ma trận: 264); có `kubernetes below 1.30` |
| kubeconform `-strict`, schema `default` + CRD HTTPRoute/ServiceMonitor local + catalog datreeio @ `49729e49…` (ClusterIssuer, ExternalSecret, SecretStore) | 144 PASS / 0 FAIL / 0 schema bị skip; 17 render lỗi không kiểm (3 ca âm cố ý, 4 "no releases" của k8s-platform-service, 10 render nền tảng chưa vá) |
| version-bump (logic `verify-chart.sh` chạy tay) | PASS 1.5.0 → 2.0.0, 1.4.1 → 2.0.0 |
| Gói (`helm package` vào scratchpad, không publish) | có `CHANGELOG.md`, `docs/upgrade-2.0.md`, `templates/NOTES.txt`; không có `examples/`, `tests/` |
| Ma trận K8s | 1.30.0 = sàn; 1.30.14 = cluster thật cao nhất (`kp-p31-disposable`; mọi env khai báo 1.30.0); 1.37.3 = bản mới nhất có schema kubeconform (1.37.4 và 1.38.0 không có) |

## 6. Lệnh bạn cần tự chạy

```bash
export KUBECONFIG=/dev/null   # render offline; không cần cluster

# 1. Render -e prod (Claude không được chạy). Trên BẢN SAO đã áp patch 01 của từng repo; chart 2.0.0 local:
cd ~/Dylan/kubernetes/k8s-deploy && APP_CHART=../k8s-platform/charts/universal-app helmfile -e prod template --skip-deps > /tmp/kd-prod-2.0.yaml
cd ~/Dylan/kubernetes/k8s-cluster-infra && APP_CHART=../k8s-platform/charts/universal-app helmfile -e prod template --skip-deps > /tmp/ci-prod-2.0.yaml
#    So với chart prod đang ghim (1.3.0; bản sao ở audit/remediation/evidence/chart-1.3.0/universal-app-1.3.0.tgz):
#    APP_CHART=<thư mục giải nén 1.3.0> ... > /tmp/*-prod-1.3.yaml && diff (chuẩn hóa helm.sh/chart). 1.3.0 → 2.0.0 gồm cả thay đổi 1.4.0.
#    k8s-cluster-infra có rbac/prod.yaml: render thêm hai tier bootstrap (chỉ render với selector tường minh):
for sel in tier=bootstrap tier=bootstrap-policy; do
  APP_CHART=../k8s-platform/charts/universal-app helmfile -e prod --selector $sel template --skip-deps > /tmp/ci-prod-2.0-$sel.yaml
done
#    Kỳ vọng: với patch 01, namespaces-infra, platform-rbac, platform-vap (và cluster-issuers nếu prod có) render như chart cũ.

# 2. kubeconform của CI (cần mạng) và version-bump (cần clone git có base ref):
cd ~/Dylan/kubernetes/k8s-platform && RENDER_OUT=.verify/chart/rendered bash charts/universal-app/tests/validate.sh 1.30.0 \
  && VERIFY_NETWORK=1 scripts/verify-chart.sh --only kubeconform
VERIFY_BASE_REF=origin/main scripts/verify-chart.sh --only version-bump

# 3. Cổng đầy đủ của review này (lint, validate, render, kubeconform có CRD, so với 2 baseline):
bash .review/chart-2.0/gate.sh USER-CHECK && bash .review/chart-2.0/verify-chain.sh /tmp/chart-2.0-chain
```

`KUBERNETES_VERSION` của bước kubeconform CI vẫn 1.30.0 (đúng sàn mới), không cần đổi.

## 7. Kiểm chứng patch

`bash verify-chain.sh <scratch>`: chép `backup-1.5.0/` ra thư mục tạm, áp `steps/C1..C5.patch` bằng `patch -p1` theo thứ tự,
áp dòng `new mode` (diff/patch không mang được mode; C4 chỉ có dòng mode cho `tests/validate.sh` 100644 → 100755), rồi so
với cây hiện tại (chart + `docs/CHART.md` + `docs/DECISIONS.md`), cả nội dung lẫn mode:

```
applied C1 … applied C5
CHAIN OK: backup-1.5.0 + C1..C5 == working tree (content and file modes)
```
(`verify-chain.log`). Patch theo bước: C1 (4 file), C2 (4), C3 (10), C4 (1 đổi mode), C5 (4).

## 8. Decision log

| # | Điểm chưa rõ | Chọn | Vì sao |
|---|---|---|---|
| D-01 | Có thêm `platform-rbac`, `platform-vap`, `cluster-issuers` vào bộ render không (baseline cũ chỉ có `namespaces-infra`) | có, render riêng bằng `--selector name=...`; 1.4.1 render lại bằng cùng bộ | B2 yêu cầu; so sánh 1.4.1 trên đủ release |
| D-02 | Khóa của allowlist | kind **+** API group (`ConfigMap`, `NetworkPolicy.networking.k8s.io`...) | kind trùng tên ở group lạ (CRD tên `ConfigMap`) không lọt |
| D-03 | Allowlist app | tập tối thiểu đề xuất + 3 kind consumer dùng (ServiceAccount, ExternalSecret, SecretStore) | §2; không thêm kind không ai dùng |
| D-04 | Allowlist hạ tầng | kind của app + đúng 8 kind B2 thấy | vẫn là allowlist; webhook, CRD, ClusterSecretStore không ai dùng → không thêm |
| D-05 | "namespace của release" | `universal-app.namespace` (`namespaceOverride`, mặc định `-n`) | là namespace chart đặt cho mọi object của nó; ở 3 repo bằng namespace release Helm. Khác biệt còn lại ghi ở G6 |
| D-06 | Kiểm namespace ở chế độ hạ tầng | không | release nền tảng tạo object ở nhiều namespace theo thiết kế |
| D-07 | Secret type `kubernetes.io/service-account-token` | chặn ở cả hai chế độ | cấp token dài hạn cho SA bất kỳ; 0 consumer dùng |
| D-08 | Cờ đặt ở đâu khi repo không có `_platform/enforced` | helmfile của 3 repo platform (lớp platform hiện có), patch ngoài | đúng yêu cầu "lớp platform set" |
| D-09 | Đồng bộ cờ với pin | patch 01 bật cờ theo chart (version ≥ 2 hoặc schema local có khóa) | cờ và pin không lệch nhau được; patch 01 merge sớm vô hại với 1.x; rollback pin tự tắt cờ |
| D-10 | App tự đặt `platform.extraObjects.mode` | patch 01 của k8s-deploy/k8s-platform-service từ chối khóa `platform` trong values app/service (trừ service dùng chart ngoài) | lớp chặn 1; lớp 2 ở G2 |
| D-11 | Patch pin cho prod | không viết | `-e prod` cấm; prod đang 1.3.0, nhảy qua cả 1.4.0; người dùng render prod trước (§6) |
| D-12 | "Phiên bản cluster thật cao nhất" | 1.30.14 (`kp-p31-disposable`); mọi env khai báo 1.30.0 | Docker Desktop 1.36.1 dùng một lần (D58) là cluster laptop, không phải cluster thật của platform |
| D-13 | "Mới nhất có schema kubeconform" | 1.37.3 (thử 1.36.x–1.38.0 với schema mặc định) | 1.37.4, 1.38.0: "could not find schema" |
| D-14 | Nhánh tương thích < 1.30 | gỡ `requireApi` cho `autoscaling/v2`, `policy/v1`, `networking.k8s.io/v1`; giữ cho CRD | các API này GA trước 1.30, check luôn qua; render C3 = C2 từng byte |
| D-15 | Ghi chú "(K8s >= 1.27/1.30)" trong values | bỏ ghi chú ≤ 1.30 (timeZone, preStop sleep); giữ 1.31/1.33 | chỉ còn ghi chú có nghĩa với sàn mới |
| D-16 | Vị trí `docs/upgrade-2.0.md` | `charts/universal-app/docs/upgrade-2.0.md` (được đóng gói) | `docs/` của repo nằm ngoài phạm vi được sửa; README/CHANGELOG link tương đối được trong gói |
| D-17 | D63 có ngoại lệ SemVer | sửa đoạn version của D63 thành ghi chú "ngoại lệ đã bỏ, xem D64", giữ phần còn lại | DECISIONS là lịch sử; vẫn ghi rõ đã thay |
| D-18 | Mode change không vào được `diff -ruN` | thêm dòng git-style `old mode/new mode` vào cuối patch; `verify-chain.sh` áp chúng | không dùng git; `patch(1)` bỏ qua dòng này |
| D-19 | Kiểm cờ theo version không chạy được qua helmfile đầy đủ (OCI placeholder) | kiểm đoạn mã y hệt bằng state helmfile tối thiểu, chart local | offline, đúng logic patch |
| D-20 | Đường 4.x (verify.sh, e2e.sh) | patch verify.sh (03); e2e.sh chỉ followup | file 4.x helmfile cấm sửa; e2e.sh thay đổi lớn |

Sự cố trong phiên (đã xử lý, ghi để minh bạch):
- Một lệnh gộp có `export KUBECONFIG=/dev/null; ...` bị từ chối; các lệnh sau dùng dạng tiền tố `KUBECONFIG=/dev/null <lệnh>`.
- **Một lệnh tôi soạn có `helmfile -e prod build`** (vòng lặp env gồm prod), vi phạm giới hạn A3; bộ phân loại đã từ
  chối trước khi chạy, nên không có gì chạy. Tôi chạy lại chỉ dev/staging.
- Hook `post-edit-validate.py` báo lỗi YAML giả sau mỗi lần sửa template (G4). Template được kiểm bằng `helm lint`/`template`.
- Header patch ngoài lần đầu hỏng (BSD sed không hiểu `\t`); tạo lại bằng `diff --label`, đã áp thử thành công.

## Followups (`followups.md`)

G1 áp patch ngoài theo thứ tự (01 trước, 02 theo env) · G2 lớp chặn thứ hai Kyverno/VAP theo `meta.helm.sh/release-namespace`
· G3 đường 4.x: verify.sh (patch 03), e2e.sh cần nguồn chart 1.x · G4 cấu hình hook bỏ qua `templates/` · G5 cơ hội ≥ 1.30
(native sidecar, preStop sleep, VAP thay Kyverno) · G6 rủi ro còn lại của allowlist app (externalIPs, SecretStore,
`secret.type`, namespace mặc định của extraObjects) · G7 lệnh tự chạy.

## Tệp

`REPORT.md`, `extraobjects-inventory.md`, `followups.md`, `external-patches/` (7 patch), `steps/C1..C5.patch`,
`backup-1.5.0/`, `snapshots/before-C*/`, `baseline-1.5/`, `baseline-1.4.1x/`, `inventory-renders/`, `gates/<bước>/`,
`consumers-patched/` (bản sao consumer đã áp patch 01, dùng cho cổng), `verify-chain.log`; công cụ: `render.sh`, `kc.sh`,
`gate.sh`, `tool.py`, `inventory.py`, `close-step.sh`, `verify-chain.sh`.
