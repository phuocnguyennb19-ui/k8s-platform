# Phase 3.2 — Kiểm chứng khôi phục bootstrap (thiết kế)

Trạng thái: **thiết kế; không kịch bản nào được diễn tập** (BLOCKED: chưa có `kp-p31-disposable`). Không tuyên bố "đã chứng minh".
Thiết kế gốc: `docs/phase-3.1/PHASE-3.1-BOOTSTRAP-SECURITY.md` (group `kp:platform:bootstrap`, OIDC ≤ 1h, job manual protected,
2 approver, `resource_group`, audit `RequestResponse`, CI không impersonate được — đã kiểm can-i Phase 2).

| # | Kịch bản | Phát hiện | Danh tính khôi phục | Bước | Quyền provider | Bằng chứng audit | Rủi ro | Phụ thuộc VAP? |
|---|---|---|---|---|---|---|---|---|
| 1 | VAP chặn release bootstrap | Helm lỗi `denied by ValidatingAdmissionPolicy` trong job bootstrap | bootstrap | sửa policy trong PR → bootstrap apply; nếu chính binding chặn: `kubectl delete validatingadmissionpolicybinding <x>` rồi apply | không | audit `delete` binding | thiết kế cấm điều này (matchConditions loại bootstrap) | Không (theo thiết kế) |
| 2 | Binding VAP mất | preflight `helmfile-deploy.sh` (đề xuất: `kubectl get validatingadmissionpolicybinding` từng tên, `validationActions` có `Deny`) | bootstrap | apply lại `platform-rbac` | không | audit tạo binding | fail-open trong khoảng mất binding | Không |
| 3 | matchCondition lỗi | request bị từ chối với lỗi đánh giá CEL | bootstrap; nếu bị chặn: break-glass | xóa binding; nếu API server từ chối cả bootstrap → **giả thuyết cần kiểm**: request lên object VAP/binding có bị VAP khớp không (policy `kp-*` không khớp kind này) | break-glass (dưới) | audit | matchCondition phải toàn phần: harness 104 ca không có `error` (L) | Có thể |
| 4 | API server không sẵn sàng | health endpoint | admin control plane | self-managed: static manifests, etcd; managed: provider | quyền node/provider | log control plane | ngoài phạm vi admission | Không |
| 5 | Credential bootstrap hết hạn / IdP lỗi | xác thực thất bại | break-glass | kubeadm `admin.conf` offline (két); EKS access entry IAM break-glass role; AKS break-glass Entra group; GKE owner | provider admin | log provider + audit | lạm dụng break-glass | Không |
| 6 | RBAC bootstrap bị gỡ một phần | `kubectl auth can-i --list --as … --as-group kp:platform:bootstrap` | break-glass | apply lại CRB bootstrap | provider admin | audit | – | Không |
| 7 | Cập nhật policy bị từ chối | Helm lỗi validation khi tạo VAP (CEL không compile) | bootstrap | rollback `helm rollback platform-rbac` (bản trước đã được API server chấp nhận) | không | audit | – | Không |
| 8 | Controller không reconcile sau khi thu hẹp RBAC | event `forbidden` của controller, webhook caBundle cũ (TLS lỗi) | bootstrap | rollback `platform-rbac-controllers` / bỏ jsonPatches | không | audit + log controller | webhook `failurePolicy: Fail` → chặn API nhóm đó | Không |

Bằng chứng cần trước khi coi là PASS: diễn tập 1, 2, 3, 6, 7, 8 trên `kp-p31-disposable` (T-API-REC-*); 4 và 5 chỉ diễn tập được với self-managed
và theo quy trình provider (managed: NOT TESTABLE trong phạm vi này).
