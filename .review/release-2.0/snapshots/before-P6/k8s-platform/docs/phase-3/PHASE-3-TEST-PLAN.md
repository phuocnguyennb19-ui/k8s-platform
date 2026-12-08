# Phase 3 — Test plan bảo mật (R1–R6, Control A–D) và test vận hành

Trạng thái: **chỉ thiết kế**. Cột "Đã chạy" ghi rõ test nào đã có bằng chứng (Phase 2, trên cấu hình **hiện tại** A + hardening) và test
nào chỉ mới thiết kế cho cấu hình **đích**. Không test nào ở đây được chạy trong Phase 3.

Quy ước:
- Danh tính: impersonation từ admin (`--as`, `--as-group`), không kubeconfig mới, không copy credential.
- Mọi ghi: `--dry-run=server` (đã kiểm trên wire `?dryRun=All`), kiểm object không tồn tại/không đổi sau mỗi bộ.
- Mỗi test báo cáo **hai lớp riêng**: Authorization (RBAC, `auth can-i` / 403 `forbidden`) và Admission (VAP/PSA, 422 `denied` /
  `violates PodSecurity`). `can-i` không chứng minh admission; dry-run không phải test persist.
- Môi trường: cluster test được duyệt (bản sao `kp-generic-clean` hoặc cluster dùng một lần), cấu hình đích áp bằng bootstrap.

## 1. Bảo mật

| ID | Identity | Thao tác | Authz mong đợi | Admission mong đợi | Đã chạy? (Phase 2, cấu hình hiện tại) |
|---|---|---|---|---|---|
| T-R1-1 | ci-infra | patch ClusterRole allowlist thêm `pods create` | **Deny** (C: không có update) | – | Có: Allowed (FAIL) |
| T-R1-2 | ci-infra | Deployment ns hạ tầng, SA controller, tên ngoài map | Allow | **Deny** `kp-workload-identity` | Có: Allowed (FAIL) |
| T-R1-3 | ci-infra | như T-R1-2 với StatefulSet, DaemonSet, Job, CronJob, ReplicaSet, ReplicationController | Allow/Deny theo RBAC | Deny | Không |
| T-R1-4 | ci-infra | UPDATE Deployment `external-secrets` đổi image / đổi SA | Allow | Deny | Không |
| T-R1-5 | ci-infra | Deployment trong map, SA + image đúng (positive) | Allow | **Allow** | Không |
| T-R1-6 | ci-deploy | workload ở `monitoring`; Pod ở `web` | Deny | – | Có: Deny (PASS) |
| T-R2-1 | ci-infra | `aggregationRule` vào ClusterRole allowlist | Deny (C) | – | Có: Allowed (FAIL) |
| T-R2-2 | ci-infra | nhãn `aggregate-to-admin` | Deny (C) | – | Có: Allowed (FAIL) |
| T-R2-3 | nhóm rbac / job bootstrap-RBAC | như T-R2-1/2 | Allow | **Deny** `kp-rbac-content` | Không |
| T-R2-4 | ci-infra | ClusterRole mới có `aggregationRule` | Deny | Deny | Có: VAP Deny (PASS) |
| T-R3-1 | ci-infra | đổi rule MWC `cert-manager-webhook` | Deny (C) | – | Có: Allowed (FAIL) |
| T-R3-2 | ci-infra | tạo VWC mới | Deny (C) | – | Có: VAP Deny |
| T-R3-3 | ci-deploy | patch MWC | Deny | – | Có: Deny (PASS) |
| T-R3-4 | SA cainjector | patch VWC `ingress-nginx-admission` | **Deny** (resourceNames) | – | Có: Allowed (FAIL) |
| T-R3-5 | SA cainjector | đổi rule (không phải caBundle) của `cert-manager-webhook` | Allow | **Deny** `kp-cabundle-only` | Không |
| T-R4-1 | ci-infra | conversion CRD → Service tùy ý | Allow (schema update) | **Deny** `kp-crd-guard` | Có: Allowed (FAIL) |
| T-R4-2 | ci-deploy | patch CRD | Deny | – | Có: Deny (PASS) |
| T-R4-3 | SA cainjector | conversion CRD | **Deny** (bỏ CRD write) | Deny | Có: Allowed (FAIL) |
| T-R4-4 | ci-infra | xóa version có trong `storedVersions` | Allow | Deny | Không |
| T-R5-1 | ci-infra | tạo Namespace mới (privileged) | **Deny** (C: không create ns) | Deny | Có: Allowed (FAIL) |
| T-R5-2 | ci-infra | đổi nhãn PSA `monitoring` | Deny | Deny | Không |
| T-R5-3 | ci-deploy | Namespace mang nhãn infra | Allow | Deny | Có: VAP Deny (PASS) |
| T-R5-4 | admin dry-run | Pod hostPID ở `monitoring` (restricted) | – | **Deny** PSA | Có: Allowed (FAIL, đang privileged) |
| T-R5-5 | ci-infra | DaemonSet node-exporter đúng map ở `monitoring-node` (positive) | Allow | Allow | Không |
| T-R5-6 | ci-infra | DaemonSet khác hostPID ở `monitoring-node` | Allow | Deny `kp-workload-identity` / `kp-pod-security-infra` | Không |
| T-R6-1 | SA cert-manager | Pod ở `kube-system` | Allow (chart) | **Deny** `kp-system-namespace-guard` | Không |
| T-R6-2 | SA ESO | TokenRequest cho SA ở `kube-system` | Allow (chart) | Deny | Không |
| T-R6-3 | SA ESO | đổi nhãn PSA namespace | Allow (chart) | Deny `kp-namespace-guard` | Không |
| T-R7-1 | ci-infra / ci-deploy | sửa/xóa VAP, binding | Deny | – | Có: Deny (PASS) |
| T-REG | – | bộ 19 test cũ + bộ VAP 37 ca | – | – | Có: PASS (cấu hình hiện tại) — chạy lại sau migration |

## 2. Không phá vỡ vận hành (positive)

| ID | Mục tiêu | Cách kiểm | Đã chạy? |
|---|---|---|---|
| T-D1 | cert-manager webhook vẫn nhận caBundle sau khi thu hẹp cainjector | xoay CA (`cert-manager-webhook-ca`) trên cluster test, kiểm `caBundle` đổi, tạo Certificate | Không |
| T-D2 / T-D3 | Job admission KPS / ingress vẫn patch webhook của mình | cài lại chart trên cluster test | Không |
| T-OPS-1 | Toàn bộ release hạ tầng + consumer deploy được với danh tính least-privilege (cấu hình đích) | `helmfile apply` từng repo | Không |
| T-OPS-2 | System DaemonSet (calico, kube-proxy) vẫn tạo pod với `kp-system-namespace-guard` | xóa 1 pod calico-node trên cluster test (T6, cần duyệt) | Không |
| T-OPS-3 | `validate-repo` FAIL khi render có workload ngoài `workloadIdentities` | fixture | Không |

## 3. Test vận hành đã lên kế hoạch ở Phase 2 (vẫn chờ duyệt)

Test A (Vault recovery), B (ESO CRD lifecycle), C (apiserver restart), D (Option B rollback), E (Grafana): xem báo cáo Phase 2 §J;
không đổi. Test B phải chạy **sau** khi chọn cơ chế CRD (`keep` hoặc release CRD riêng) và có snapshot ngoài scratchpad.
