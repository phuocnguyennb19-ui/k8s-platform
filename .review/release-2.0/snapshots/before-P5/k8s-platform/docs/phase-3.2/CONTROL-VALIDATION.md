# Phase 3.2 — Kiểm chứng Control A–D và R6

Mức bằng chứng: **L** = kyverno CLI cục bộ (`tests/policy-vap/run.sh`, 110/110, dev và staging); **S** = phân tích tĩnh render;
**R** = API server (BLOCKED: chưa có `kp-p31-disposable`). Không có kết quả R nào ở phase này.

## Control A — workload identity

| Yêu cầu | Ca | Mức | Kết quả |
|---|---|---|---|
| Pod, Deployment, StatefulSet, DaemonSet, Job, CronJob, ReplicationController (+ ReplicaSet) | A14, A1, A8, A9, A10, A11, A12, A13 | L | deny khi ngoài map |
| SA bỏ trống / rỗng / `default` / SA khác | A2, A3, A6, A7, A1 | L | deny |
| Image container / initContainer / sidecar (sidecar = initContainer `restartPolicy: Always` hoặc container thêm) | A4, A5 | L | deny |
| ephemeralContainers trong template | A15 | L | deny; subresource `pods/ephemeralcontainers` không có RBAC cho CI (S) |
| CREATE và UPDATE | rule không đọc `oldObject` → cùng kết quả; UPDATE thật | R | NOT TESTED |
| Workload gián tiếp qua operator | O1–O23 | L | deny (xem PROMETHEUS-OPERATOR-GUARD.md) |
| Không chặn workload hợp lệ | 18 workload hạ tầng render + 2 CR, 3 consumer (Phase 3.1) | L | allow |
| Không chặn reconcile của controller | A20, O22 (requester SA controller không khớp) | L | không khớp |

## Control B — PSA

| Yêu cầu | Bằng chứng | Mức | Kết quả |
|---|---|---|---|
| node-exporter tách `monitoring-node` (DaemonSet, Service, SA, ServiceMonitor) | render KPS với `prometheus-node-exporter.namespaceOverride` (Phase 3.1) | S | đúng; PrometheusRule ở `monitoring` |
| Chỉ node-exporter cần privileged | analyzer 21 workload hạ tầng | S | đúng |
| Consumer + 16 example chart đạt restricted | analyzer pod spec render | S | restricted |
| Ngoại lệ chỉ cho node-exporter | P1–P5 (`kp-pod-security-infra`) | L | đúng; dựa `ownerReferences` + Control A (chỉ DaemonSet controller tạo pod ở ns này) |
| Chạy thật dưới restricted | – | R | NOT TESTED |

## Control C — namespace

| Yêu cầu | Ca | Mức | Kết quả |
|---|---|---|---|
| Tên dành riêng (hạ tầng, hệ thống, releaseHome) | N1, N5 | L | deny |
| Bắt buộc nhãn PSA baseline/restricted | N2, N3, N4 | L | đúng |
| Nhãn PSA/owner bất biến (so như tập, không phụ thuộc thứ tự duyệt map) | NU1–NU3 | L | đúng |
| SA ESO không đổi được nhãn | NU1 | L | deny |
| Bootstrap không bị khớp | N6 | L | đúng |
| Nhãn owner bắt buộc khi tạo | – | – | **Chưa có rule** (VAP `kp-boundary-*` hiện có kiểm owner theo repo) — giữ |

## Control D — webhook / CRD

| Yêu cầu | Ca | Mức | Kết quả |
|---|---|---|---|
| Chỉ đổi `caBundle` | C1 | L | allow |
| rules / clientConfig.service / url / failurePolicy / namespaceSelector / timeoutSeconds / thêm webhook | C2–C8 | L | deny |
| objectSelector, matchConditions, admissionReviewVersions, sideEffects, matchPolicy | C10–C14 | L | deny (reinvocationPolicy: chỉ có trong biểu thức) |
| Bớt webhook | C15 | L | deny |
| UPDATE vs PATCH | API server áp patch trước admission | R | NOT TESTED |
| CRD conversion bất biến; storedVersions | D1, D2 | L | deny |
| CRD positive | D3 | L | allow |
| Danh tính sửa webhook: cainjector, job admission KPS, job admission ingress, ESO cert-controller | RBAC thu hẹp (jsonPatches, đề xuất) + `kp-cabundle-only` | S / L | jsonPatches chưa viết vào release (giữ ngoài đường active) |

## R6 — kube-system

| Yêu cầu | Ca | Mức | Kết quả |
|---|---|---|---|
| CI / SA hạ tầng tạo Pod, workload ở `kube-system` | S1–S3 | L | deny |
| Controller hệ thống không bị khớp (không ngoại lệ rộng `system:masters`/mọi SA hệ thống) | S4 | L | không khớp |
| TokenRequest (`serviceaccounts/token`) | – | R | NOT TESTED |
| Nhãn PSA namespace | NU1 | L | deny |
| Pod của cert-manager phải là solver | M1–M4 | L | đúng |

## Danh tính controller (rà lại)

Không đổi so với `docs/phase-3.1/PHASE-3.1-CONTROLLER-IDENTITY-REVIEW.md`; bổ sung: SA Prometheus (`pods/services/endpoints/nodes`
get/list/watch) và Grafana (configmaps/secrets get/list/watch toàn cluster) chỉ đọc; Alertmanager và node-exporter **không có binding**.
Không SA nào trong bốn SA này có verb ghi.
