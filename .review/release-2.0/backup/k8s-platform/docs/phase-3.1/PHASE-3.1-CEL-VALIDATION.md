# Phase 3.1 — Kiểm chứng CEL cục bộ của các VAP nháp

Ngày: 2026-11-23. Công cụ: **kyverno CLI 1.20.0** (`kyverno apply`) đánh giá `ValidatingAdmissionPolicy` cục bộ, **không dùng cluster**.
Bản nháp + generator + harness + kết quả: `drafts/policies/*.yaml`, `drafts/harness/{gen_policies.py,harness.py,harness-result-2026-11-23.md}`.
Generator dựng map workload từ render dev (`helmfile -e dev template`) — 18 workload hạ tầng + 2 CR operator.

## 1. Mức kiểm chứng đạt được — và không đạt được

| Mức | Trạng thái | Ghi chú |
|---|---|---|
| Cú pháp CEL + đánh giá động trên object thật | **PASS (local)** | 69/69 ca khớp kỳ vọng; không ca nào `error` |
| Kiểm kiểu theo OpenAPI schema (như API server, `status.typeChecking`) | **NOT TESTED** | kyverno đánh giá động: truy cập trường không có báo `error` lúc chạy (đã thử) chứ không báo khi compile. Cần tạo policy trên cluster dùng một lần (Stage 4) và đọc `status.typeChecking` |
| `oldObject` (UPDATE) | **PASS (local, harness)** | kyverno không có `oldObject` → bản `*-harness` thay `oldObject` bằng literal CEL của object cũ (lấy read-only từ cluster: VWC `cert-manager-webhook`, CRD `certificates.cert-manager.io`). Biểu thức giống hệt ngoài tên biến |
| `namespaceSelector` | harness thay bằng matchCondition tên namespace tương đương | kyverno không có object Namespace |
| Subresource (`serviceaccounts/token`), `request.subResource` | **NOT TESTABLE locally** | cần runtime (Stage 4) |
| Hành vi patch (JSON / merge / strategic) | thiết kế: không có bypass | API server áp patch rồi mới gọi admission với **object hoàn chỉnh** + `oldObject`; VAP không thấy patch. Cần xác nhận runtime với 3 kiểu patch (T-CEL-P1..3) |

## 2. Lỗi thiết kế tìm được nhờ compile (đã sửa trong bản nháp)

| # | Policy | Lỗi | Sửa |
|---|---|---|---|
| 1 | `kp-workload-identity`, `kp-operator-cr-guard` | Map literal `{'sa': '…', 'images': [...]}` khác kiểu giá trị → CEL lỗi (Phase 3 doc dùng đúng dạng này) | Hai map đồng kiểu `saMap` (string) và `imageMap` (list) |
| 2 | `kp-namespace-guard` | So nhãn bằng `filter(...).map(...)` rồi `==` list — thứ tự duyệt map không xác định | So như tập: mọi nhãn bảo vệ hai chiều tồn tại và bằng nhau |
| 3 | `kp-operator-cr-guard` | Cấm `spec.image` chặn cả CR hợp lệ (KPS đặt image) | Cho phép image thuộc repo trong map |
| 4 | `kp-operator-cr-guard` | `spec.containers: null` trong render | Trên API server null của trường không-nullable bị bỏ (structural schema) → harness chuẩn hóa như vậy; cần xác nhận runtime |

## 3. Bao phủ Control A (kết quả harness)

| Điều kiện | Ca | Kết quả |
|---|---|---|
| Deployment / StatefulSet / DaemonSet / ReplicaSet / Job / CronJob / ReplicationController / Pod | A1, A8–A14 | deny |
| `serviceAccountName` bỏ trống / chuỗi rỗng / `default` tường minh | A2, A3, A6 | deny |
| Tên đã map nhưng SA của controller khác | A7 | deny |
| Image / initContainer image ngoài repo | A4, A5 | deny |
| ephemeralContainers trong template | A15 | deny (ghi chú: `pods/ephemeralcontainers` là subresource riêng — CI không có RBAC; thêm rule nếu cấp) |
| Positive: 18 workload hạ tầng đã render + 3 workload consumer | positive sets | pass |
| Consumer: SA trùng tên SA controller nhưng ở ns của mình | A18 | pass (đúng: SA khác) |
| Requester = SA operator (đường gián tiếp) | A20 | skip — đóng bằng `kp-operator-cr-guard` (O1–O8) |
| Sidecar | – | sidecar = container trong `containers`/`initContainers` (`restartPolicy: Always`) → đã kiểm qua A4/A5 |
| Namespace mismatch | – | SA luôn cùng ns với workload (Kubernetes); khóa map gồm ns |

Giới hạn còn lại: không ràng `command`/`args`; image theo prefix repo (khuyến nghị ghim digest trong map khi chart hỗ trợ digest).

## 4. Các policy khác

| Policy | Ca | Kết quả |
|---|---|---|
| `kp-operator-cr-guard` | O1–O8 (CR không map, SA operator, containers, initContainers, hostNetwork, hostPath, image lạ, positive) | 8/8 |
| `kp-namespace-guard` | N1–N6 (CREATE), NU1–NU3 (UPDATE: ESO đổi PSA, không đổi, xóa nhãn) | 9/9 |
| `kp-cabundle-only` | C1–C9 (chỉ caBundle; rules; service; url; failurePolicy; thêm webhook; namespaceSelector; timeout; infra không khớp) | 9/9 |
| `kp-crd-guard` | D1–D4 (conversion None→Webhook; bỏ storedVersion; positive; bootstrap) | 4/4 |
| `kp-system-namespace-guard` | S1–S6 (CI/cert-manager/ESO ở kube-system deny; controller hệ thống không khớp; positive) | 6/6 |
| `kp-certmanager-solver-guard` | M1–M4 | 4/4 |
| `kp-rbac-content` | R1–R4 | 4/4 |
| `kp-pod-security-infra` | P1–P5 (node-exporter ở `monitoring-node` pass; host access ở `monitoring`, thiếu owner, hostPath `/etc`, privileged: deny) | 5/5 |

Lưu ý `kp-pod-security-infra` dựa `ownerReferences` (DaemonSet node-exporter): `ownerReferences` do requester đặt được → kết hợp
với Control A (DaemonSet node-exporter đã map, Pod trực tiếp từ CI bị cấm) mới đủ. Ở ns `monitoring-node` chỉ DaemonSet controller tạo Pod.
