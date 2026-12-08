# Phase 3.1 — Gói phê duyệt Stage 0–4 (CHƯA THỰC HIỆN)

Mỗi stage cần duyệt riêng. Không stage nào dùng `kp-generic-clean` làm môi trường thử thay đổi.

| Stage | Mục tiêu | Repo / file | Điều kiện trước | Quyền cần | Hành động đề xuất | Read-only / mutating | Tác động | Bảo mật | Rollback | Bằng chứng | Duyệt |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 0 | Bảo toàn bằng chứng | `k8s-platform/docs/phase-*/evidence/` (mới) | – | admin đọc cluster test | Chép log Phase 1–3.1 từ scratchpad (không secret); `kubectl --context kp-generic-clean get crd,externalsecret,secretstore,clusterrole,clusterrolebinding,validatingadmissionpolicy,validatingadmissionpolicybinding -o yaml` (bỏ Secret) ra file 0600 | read-only cluster; ghi file repo | không | file không chứa Secret (gitleaks) | xóa file | danh sách file + hash | **cần** |
| 1 | Inventory | đã có: Phase 3 RBAC matrix + Phase 3.1 controller review | 0 | – | Không thêm | read-only | – | – | – | tài liệu | xong (tài liệu) |
| 2 | Map workload ↔ SA ↔ image ↔ PSA | `k8s-cluster-infra/rbac/{dev,staging}.yaml` (`workloadIdentities`, danh sách webhook/CRD/namespace bảo vệ); `k8s-platform/scripts/validate-repo.sh` (bước kiểm render ⊆ map) | 1 | – | Viết dữ liệu từ `drafts/policies/workload-map.yaml`; validate-repo dev/staging | mutating file (repo), không cluster | render AWS **không đổi** (dữ liệu chưa dùng ở template) | không | revert file | validate-repo + cmp render | **cần** |
| 3 | Release bootstrap ở Warn/Audit | `k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl` (thêm 9 VAP nháp, binding `validationActions: [Warn, Audit]`), `helmfile.yaml.gotmpl` (tier) | 2 | – | render + kubeconform; KHÔNG apply | mutating file | render `platform-rbac` đổi (chỉ thêm VAP/binding ở Warn/Audit) | không cưỡng chế | revert | render diff | **cần** |
| 4 | Kiểm trên cluster dùng một lần | – | 3 | người dùng tạo cluster (Claude bị classifier chặn `minikube start`) | `minikube start -p kp-p31-disposable --kubernetes-version=v1.30.14 --cni=calico --keep-context`; kubeconfig riêng; bootstrap; deploy hạ tầng + consumer; đọc `status.typeChecking` từng VAP; chạy toàn bộ test matrix (authz + admission); chuyển binding sang Deny, chạy lại; diễn tập khôi phục | **mutating (chỉ cluster dùng một lần)** | không đụng cluster khác | – | `minikube delete -p kp-p31-disposable` (chỉ sau khi lưu bằng chứng) | log test, typeChecking, audit annotation | **cần** |

## Định nghĩa "cluster dùng một lần" (Stage 4)

- Profile/cluster **mới**, tên riêng (`kp-p31-disposable`), không phải `kp-generic-clean`, `kp-generic-test`, `k8s-mig-dev`.
- Không credential production, không Secret production; Secret test tạo tại chỗ, không dùng lại.
- Không phụ thuộc hạ tầng dùng chung (không registry/vault/DNS dùng chung; image kéo từ registry công khai).
- Dựng và hủy tái lập được bằng lệnh ở bảng trên; kube-context hiện tại giữ nguyên (`--keep-context`), mọi lệnh ghi `--context kp-p31-disposable`.
- Kiểm trước mỗi ghi: `kubectl config view --minify --context kp-p31-disposable` trỏ đúng server của profile mới.
- Tài nguyên: ≥ 6 GiB RAM cho minikube (bài học Phase 1: 4.49 GiB làm apiserver bị OOM).
