# Followups ngoài phạm vi chart (universal-app 2.0.0)

Không sửa trong bản này: `policy/`, `clusters/`, `ci/`, `scripts/`, `providers/`, values của app, các repo consumer, hook.
Patch đã viết sẵn (chưa áp) ở `external-patches/`. Followups cũ của `.review/chart-1.5/followups.md` vẫn còn hiệu lực
(trừ F3 ma trận K8s: đã làm ở 2.0.0).

## G1. Patch ngoài phải áp (bắt buộc trước/khi nâng pin lên 2.0.0)

| Patch | Repo | Nội dung | Kiểm chứng offline |
|---|---|---|---|
| `k8s-cluster-infra--01-extraobjects-infrastructure-mode.patch` | k8s-cluster-infra | bật `platform.extraObjects.mode: infrastructure` cho `namespaces-infra`, `platform-rbac`, `platform-vap` và mọi component `chart: appChart` (hiện `cluster-issuers`), chỉ khi chart ≥ 2 | render dev/staging (4 release) giống baseline 1.5.0 và 1.4.1 từng byte trừ `helm.sh/chart`; với chart 1.5.0 không đổi gì |
| `k8s-deploy--01-extraobjects-infrastructure-mode.patch` | k8s-deploy | như trên cho `namespaces-apps`; từ chối khóa `platform` trong `deploy/<env>/<app>/values.yaml` | như trên (helmfile dev/staging toàn repo) |
| `k8s-platform-service--01-extraobjects-infrastructure-mode.patch` | k8s-platform-service | như trên cho `namespaces-services`; từ chối khóa `platform` trong values của service dùng universal-app | dev/staging chưa có service nào: chỉ kiểm cú pháp (render "no releases" như baseline) |
| `<repo>--02-pin-2.0.0-dev-staging.patch` | 3 repo | `appChart.version` 1.4.1 → 2.0.0 ở dev, staging | áp được (`patch` trên bản sao); nhánh phát hiện theo version kiểm bằng state helmfile tối thiểu: 1.4.1/1.5.0 → tắt, 2.0.0/2.1.3 → bật |
| `k8s-platform--03-verify-sh-4x-layout-keeps-chart-1x.patch` | k8s-platform | `scripts/verify.sh` chỉ dùng chart trong repo cho layout 4.x khi chart là 1.x | `bash -n` OK; chưa chạy verify.sh |

**Thứ tự**: patch 01 trước (an toàn với chart 1.x), rồi patch 02 theo từng env. Nâng pin mà thiếu 01 → release mang object
platform render fail (không apply gì, nhưng pipeline bị chặn). Chi tiết: `charts/universal-app/docs/upgrade-2.0.md`.

## G2. Lớp chặn thứ hai cho cờ hạ tầng (Kyverno/VAP)

Cờ `platform.extraObjects.mode` là values: chart không phân biệt được ai đặt nó. Lớp 1 = helmfile platform (patch 01 từ
chối khóa `platform` trong values app). Lớp 2 đề xuất, đặt ở admission:
- **VAP/Kyverno trên object do Helm quản lý**: object cluster-scoped, RBAC (`roles`, `rolebindings`, `clusterroles`,
  `clusterrolebindings`), admission (`validatingadmissionpolicies`, `...bindings`, webhook configs) có annotation
  `meta.helm.sh/release-namespace` → chỉ cho phép khi giá trị thuộc release home của platform (`helmfile-apps`,
  `helmfile-infra`, `helmfile-platform-services`, `kube-system` cho bootstrap). Release app nằm ở namespace của app, nên
  object RBAC/cluster của nó bị từ chối kể cả khi values lén bật cờ. Ví dụ (CEL, ValidatingPolicy Kyverno như
  `policy/kyverno/disallow-privileged-pods.yaml`):

  ```yaml
  validations:
    - expression: >-
        !has(object.metadata.annotations) ||
        !('meta.helm.sh/release-namespace' in object.metadata.annotations) ||
        object.metadata.annotations['meta.helm.sh/release-namespace'] in
          ['helmfile-apps', 'helmfile-infra', 'helmfile-platform-services', 'kube-system']
      messageExpression: "object.kind + '/' + object.metadata.name + ': chỉ release platform mới tạo object này'"
  ```
  (matchConstraints: các resource trên; rollout `[Audit]` trước rồi `[Deny]`; thêm ca vào `tests/policy-vap/`.)
- Ranh giới thật vẫn là RBAC của danh tính deploy: `kp-app-writer` không có quyền RBAC/cluster-scoped (kiểm lại trong
  `rbac/<env>.yaml` khi áp D62).

## G3. Đường rollback 4.x và script dùng chart local

- `k8s-platform/helmfile.yaml.gotmpl` (cấm sửa) có release `namespaces` render Namespace qua `extraObjects`: với chart 2.0.0
  sẽ fail. `scripts/verify.sh` mặc định dùng `./charts/universal-app` → patch 03. `scripts/e2e.sh` tạo bản sao chart từ
  `charts/universal-app` làm "1.0.0"/"1.1.0" (`CHART_V100`, `CHART_V110`) và chạy layout 4.x: các kịch bản đó sẽ fail với
  source 2.0.0. Đề xuất: e2e.sh lấy source từ một chart 1.x cố định (vd. `audit/remediation/evidence/chart-1.3.0/` hoặc tag
  1.4.1), hoặc bỏ các kịch bản 4.x khi layout 4.x hết hạn (v5.0.0). Chưa viết patch (thay đổi lớn hơn, cần quyết định).

## G4. Cấu hình hook báo lỗi YAML giả trên templates/

`~/.claude/hooks/post-edit-validate.py` parse mọi `*.yaml` bằng `yq`; template Helm không phải YAML nên luôn báo lỗi
(16/16 template của 1.4.1, mọi template sửa trong phiên này). Đề xuất (không sửa hook): thêm điều kiện bỏ qua file nằm
dưới `templates/` khi thư mục cha có `Chart.yaml`, và kiểm bằng `helm lint <chart>` thay thế, vd. trong `validate()`:

```python
if low.endswith((".yml", ".yaml")) and os.path.basename(d) == "templates" and os.path.isfile(os.path.join(os.path.dirname(d), "Chart.yaml")):
    notes.append("Helm template: YAML parse skipped (validate with helm lint)")
    return errors, notes
```

## G5. Cơ hội từ Kubernetes ≥ 1.30 (không làm trong 2.0.0)

- Native sidecar (`initContainers[].restartPolicy: Always`, mặc định bật từ 1.29, GA 1.33): key riêng `nativeSidecars`, áp
  được cho Job (sidecar không giữ Job chạy mãi) — hiện chỉ đi qua `initContainers` raw.
- `lifecycle.preStop.sleep` (beta 1.30): preset drain cho Deployment có Service.
- `trafficDistribution` (beta 1.31), StatefulSet `ordinals` (GA 1.31), Job `successPolicy`/`backoffLimitPerIndex`
  (beta 1.31/1.29): đã pass-through; có thể đưa vào example và test khi sàn lên 1.31+.
- In-place resize (`resizePolicy`, beta 1.33): đã pass-through.
- `ValidatingAdmissionPolicy` GA 1.30: G2 dùng được trực tiếp, không cần Kyverno.

## G6. Rủi ro còn lại trong allowlist chế độ app (chấp nhận có điều kiện)

- `Service`: `externalIPs` (CVE-2020-8554) và `type: LoadBalancer/NodePort` qua `extraObjects` (và qua `service` của chart).
  Đề xuất bật admission plugin `DenyServiceExternalIPs` hoặc rule Kyverno.
- `SecretStore` (namespaced): app tự cấu hình provider auth; nếu ServiceAccount có IRSA rộng, app đọc được secret ngoài phạm
  vi. Đề xuất: platform cấp `ClusterSecretStore` có điều kiện namespace và bỏ `SecretStore` khỏi allowlist ở major sau.
- `ServiceAccount`: chỉ là danh tính, quyền đến từ RBAC (đã chặn trong app mode) và IAM trust (IRSA theo tên SA).
- `secret.type` của chính chart vẫn nhận `kubernetes.io/service-account-token` (chỉ `extraObjects` bị chặn): siết ở major
  sau hoặc chặn bằng admission.
- Object `extraObjects` không đặt `metadata.namespace` được Helm đặt vào namespace của release (`-n`), không phải
  `namespaceOverride`. Ở 3 repo hai giá trị bằng nhau (helmfile đặt namespace release = namespaceOverride hoặc tên thư mục).
  Đề xuất render `metadata.namespace` tường minh cho kind namespaced (đổi output → major sau).

## G7. Lệnh người dùng tự chạy (Claude không được chạy)

Xem `REPORT.md` §6: render `-e prod` của k8s-deploy và k8s-cluster-infra với chart 2.0.0 và cờ hạ tầng; kubeconform và
version-bump của CI.
