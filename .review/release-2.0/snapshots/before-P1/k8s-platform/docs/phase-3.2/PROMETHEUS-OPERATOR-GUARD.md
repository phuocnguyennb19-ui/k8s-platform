# Phase 3.2 — Guard cho tạo workload gián tiếp qua prometheus-operator

Trạng thái: **bản nháp, kiểm cục bộ (kyverno CLI) PASS; API server NOT TESTED (BLOCKED: chưa có `kp-p31-disposable`)**.
Policy: `k8s-platform/policy/vap-drafts/kp-operator-cr-guard.yaml` (sinh bởi `tests/policy-vap/gen_policies.py`).

## 1. Đường tấn công (fact)

- `kube-prometheus-stack-operator` (v0.95.2) có `statefulsets: create/update/patch/delete` toàn cluster và không bị giới hạn namespace
  (không có cờ `--namespaces` trong args live). Không có quyền `daemonsets`/`deployments`.
- `kp-infra-writer` cho danh tính infra CRUD `prometheuses`, `alertmanagers` trong namespace hạ tầng; consumer (`kp-app-writer`) chỉ
  `servicemonitors`.
- Requester của StatefulSet là SA operator → `kp-workload-identity` (khớp group CI) không thấy.

## 2. Trường ảnh hưởng Pod (schema CRD 0.95.2, phiên bản lưu trữ)

| Trường | Prometheus | Alertmanager | ThanosRuler | PrometheusAgent | Xử lý |
|---|---|---|---|---|---|
| `serviceAccountName` | ✓ | ✓ | ✓ | ✓ | phải đúng SA trong map (theo `<ns>/<Kind>/<name>`) |
| `containers`, `initContainers` (strategic merge vào container của operator) | ✓ | ✓ | ✓ | ✓ | cấm từ CI |
| `image` | ✓ | ✓ | ✓ | ✓ | repo trong map |
| `baseImage`, `sha`, `tag` (deprecated) | ✓ | ✓ | – | – | cấm |
| `version` | ✓ | ✓ | ✓ | ✓ | cho phép (image mặc định do cờ của operator quyết) |
| `thanos.image/baseImage/sha/tag` | ✓ | – | – | – | image phải thuộc `quay.io/thanos/thanos`; baseImage/sha/tag cấm |
| `hostNetwork` | ✓ | ✓ | – | ✓ | cấm `true` |
| `volumes[].hostPath` | ✓ | ✓ | ✓ | ✓ | cấm |
| `securityContext` (PodSecurityContext) | ✓ | ✓ | ✓ | ✓ | cấm runAsUser 0 / runAsNonRoot false / `sysctls` / `seLinuxOptions` / `windowsOptions.hostProcess` / seccomp hoặc AppArmor `Unconfined` |
| `priorityClassName` | ✓ | ✓ | ✓ | ✓ | cấm `system-*` |
| `mode` (DaemonSet, alpha) | – | – | – | ✓ | chỉ `StatefulSet` |
| `additionalArgs`, `hostAliases`, `dnsConfig`, `podMetadata`, `affinity`, `tolerations`, `volumeMounts`, `secrets`, `configMaps` | ✓ | ✓ | ✓ | ✓ | cho phép — rủi ro thấp/không leo quyền; ghi nhận (vd `additionalArgs` có thể bật API admin của Prometheus) |

Reconcile của operator (cập nhật status/finalizers, tạo StatefulSet) không bị chặn: policy chỉ khớp group CI (`kp:*:apply|rbac`).
Giảm thêm (đề xuất, chưa áp): `prometheusOperator.namespaces` giới hạn operator vào `monitoring`.

## 3. Kết quả cục bộ (`tests/policy-vap/expected-results.dev.md`)

| Ca | Kết quả |
|---|---|
| O1 CR không map; O2/O12 SA operator (Prometheus/Alertmanager); O20 ThanosRuler; O21 PrometheusAgent DaemonSet | deny |
| O3/O10 containers (privileged); O7 initContainers; O4/O11 hostNetwork; O5 hostPath | deny |
| O6 image lạ; O13 baseImage/tag; O14 thanos image lạ | deny |
| O16 root; O17 sysctls; O18 seccomp Unconfined; O19 `system-node-critical` | deny |
| O23 consumer tạo CR | deny (RBAC cũng từ chối) |
| O8/O9 CR đã render; O15 thanos image hợp lệ; POS-Prometheus, POS-Alertmanager từ render | allow |
| O22 operator tự reconcile | không khớp (đúng thiết kế) |

UPDATE: các rule chỉ đọc object mới, nên "sửa CR có sẵn sang SA khác / image khác" có cùng kết quả với ca CREATE tương ứng; kyverno CLI
không giả lập UPDATE → **xác nhận trên API server** (T-API-OP-*).
