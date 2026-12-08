# Phase 3.1 — Bảo mật và khôi phục của danh tính bootstrap

Trạng thái: **thiết kế, PENDING APPROVAL**. Không tạo hay cấp credential nào.

## 1. Thiết kế

| Khía cạnh | Thiết kế |
|---|---|
| Danh tính | Group Kubernetes `kp:platform:bootstrap`, bind `cluster-admin` bằng 1 ClusterRoleBinding do chính bootstrap tạo lần đầu (lúc đó dùng admin của provider/kubeadm). Không có người dùng/SA cố định trong repo |
| Cấp credential | CI: OIDC token của job → provider (EKS access entry / AKS Entra group / GKE IAM / kubeadm OIDC) → group, hết hạn ≤ 1h. Người: SSO + MFA, phiên ≤ 1h |
| Quyền tối thiểu | Cần `cluster-admin` thực tế: tạo ClusterRole với quyền mà chính nó phải có (RBAC escalation check), VAP/binding, CRD, namespace. Không thu hẹp được mà vẫn làm đủ việc → bù bằng hiếm dùng + approval + audit |
| Ai gọi job | Job `bootstrap:<env>` trong `k8s-cluster-infra`, `when: manual`, GitLab protected environment `bootstrap-<env>` với **2 approver**, chỉ từ nhánh protected/tag |
| CI thường impersonate bootstrap? | Không: không danh tính CI nào có `impersonate` (đã kiểm can-i Phase 2); VAP `kp-rbac-content` + RBAC routine không ghi ClusterRoleBinding |
| Audit | Audit policy: `RequestResponse` cho group `kp:platform:bootstrap` và mọi ghi `rbac`, `admissionregistration`, `apiextensions`; log ra ngoài cluster (provider log / SIEM) |
| Concurrency | GitLab `resource_group: bootstrap-<env>`; Helm khóa release (trạng thái `pending-*`) + `check_release_states` từ chối deploy khi release kẹt |
| Lỗi | Atomic + rollback về revision trước; dừng pipeline routine khi bootstrap đang chạy (cùng resource_group cho job apply hạ tầng) |

## 2. Khôi phục không phụ thuộc admission policy

Quy tắc thiết kế (đã áp vào bản nháp):
1. Mọi VAP `kp-*` có matchConditions loại trừ `kp:platform:bootstrap` (các guard cấp cluster) hoặc chỉ khớp group CI / SA controller
   cụ thể. Không VAP nào khớp `admissionregistration.k8s.io` ValidatingAdmissionPolicy/Binding.
2. matchConditions phải **toàn phần** (không lỗi với mọi request): lỗi trong matchCondition + `failurePolicy: Fail` sẽ chặn cả bootstrap.
   Bằng chứng local: 69 ca harness không có `error`. Cần kiểm trên API server với request đa dạng (Stage 4).

| Sự cố | Khôi phục | Phụ thuộc VAP? |
|---|---|---|
| VAP chặn release bootstrap | Không xảy ra theo quy tắc 1; nếu cấu hình sai: bootstrap xóa/sửa binding (`kubectl delete validatingadmissionpolicybinding <x>`) — request trên chính binding không bị các VAP `kp-*` khớp | Không |
| Binding VAP bị mất | Fail-open → preflight của `helmfile-deploy.sh` (đề xuất) kiểm binding `[Deny]` tồn tại, từ chối deploy routine; bootstrap apply lại `platform-rbac` | Không |
| matchCondition lỗi chặn mọi request khớp resource | bootstrap xóa binding; nếu cả bootstrap bị chặn: **giả thuyết** cần kiểm (Stage 4) — API server có loại trừ request lên đối tượng VAP/binding khỏi VAP hay không; nếu không: break-glass control plane (dưới) | Có thể |
| API server không sẵn sàng | Ngoài phạm vi admission: self-managed → static manifests / etcd backup; managed → support provider | Không |
| Credential bootstrap hết hạn / IdP lỗi | Break-glass ngoài repo: kubeadm `admin.conf` offline (két), EKS cluster creator / access entry IAM break-glass role, AKS break-glass Entra group, GKE project owner. Dùng có biên bản, xoay sau dùng | Không |

## 3. So sánh phương án credential

| Phương án | Ưu | Nhược | Dùng cho |
|---|---|---|---|
| Token Kubernetes ngắn hạn (TokenRequest cho SA bootstrap) | không phụ thuộc cloud | cần một SA có quyền cao tồn tại trong cluster (bị ESO F-ESO-1 nhắm tới) | **không khuyến nghị** |
| Workload identity của provider (EKS/AKS/GKE) | không secret dài hạn, audit của provider | mỗi provider một adapter | managed cluster |
| Federation OIDC ngoài (GitLab OIDC → apiserver `--oidc-*` / structured authn) | portable, ngắn hạn | self-managed cần cấu hình apiserver | kubeadm/k3s/RKE2 |
| Break-glass thủ công | luôn khả dụng | rủi ro cao, cần quy trình | khôi phục |
