# Phase 3 — Kế hoạch migration Option A → Option C

Trạng thái: **kế hoạch, PENDING APPROVAL, chưa thực hiện bước nào**. Mỗi giai đoạn cần duyệt riêng; dev/test trước, staging sau,
prod chỉ khi người dùng duyệt và có bằng chứng các giai đoạn trước.

| # | Giai đoạn | Điều kiện trước | Thay đổi | Phụ thuộc | Rủi ro | Kiểm chứng | Rollback | Duyệt |
|---|---|---|---|---|---|---|---|---|
| 0 | Bảo toàn bằng chứng | – | Chép log Phase 1–3 từ scratchpad vào `docs/` (không chứa secret); snapshot CRD/CR/RBAC cluster test ra file 0600 ngoài scratchpad | – | Thấp | file tồn tại | – | cần |
| 1 | Inventory | 0 | Đã có: RBAC matrix (render + cluster) | – | – | `PHASE-3-RBAC-MATRIX.md` | – | xong (tài liệu) |
| 2 | Danh sách resource bảo vệ + map workload | 1 | `rbac/<env>.yaml`: `workloadIdentities`, danh sách webhook/CRD/namespace bảo vệ; `validate-repo` kiểm render ⊆ map | – | Thấp (chỉ dữ liệu) | validate-repo dev/staging | revert file | cần |
| 3 | Thiết kế release bootstrap | 2 | `platform-rbac` thêm VAP mới với binding **`[Warn, Audit]`** (chưa Deny); release `platform-rbac-controllers` (RBAC + webhook của chart, render từ chart, review) | 2 | Trung bình | render, diff, kubeconform | – | cần |
| 4 | Thử trên môi trường cô lập | 3 | Cluster test dùng một lần; bootstrap; chạy toàn bộ release hạ tầng + consumer; đọc audit annotation của VAP (Warn/Audit) | 3 | Trung bình | T-OPS-1, không có cảnh báo VAP ngoài dự kiến | xóa cluster test | cần |
| 5 | Provision RBAC cluster bằng bootstrap | 4 | Chart hạ tầng `rbac.create: false` (hoặc tương đương) + `platform-rbac-controllers` áp ClusterRole/CRB/webhook | 4 | **Cao**: thiếu quyền → controller lỗi | controller Ready, T-D1..3 | `helm rollback` 2 release | cần |
| 6 | Bỏ quyền cluster khỏi routine CI | 5 | `kp-infra-cluster`: bỏ ghi ClusterRole/CRB/webhook/namespace, bỏ `escalate`/`bind`; `kp-infra-writer` bỏ escalate/bind roles | 5 | Cao: chart upgrade cần job bootstrap | T-R1-1, T-R2-1/2, T-R3-1, T-R5-1 | `helm rollback platform-rbac` | cần |
| 7 | Control A | 6 | Binding `kp-workload-identity` → `[Deny]` | 2, 4 | Cao: map thiếu → deploy bị chặn | T-R1-2..5 | binding về `[Warn,Audit]` (bootstrap) | cần |
| 8 | PSA + namespace | 6 | Namespace hạ tầng do bootstrap; `monitoring-node`; nhãn PSA đích; `kp-namespace-guard`, `kp-pod-security-infra` → Deny | 4 | Cao: pod bị PSA chặn | T-R5-*, mọi workload Ready | trả nhãn cũ (bootstrap) | cần |
| 9 | Webhook + CRD | 5 | cainjector cờ + jsonPatches; KPS/ingress admission jsonPatches; `kp-cabundle-only`, `kp-crd-guard`, `kp-system-namespace-guard` → Deny | 5, 8 | Trung bình: caBundle không cập nhật → webhook TLS lỗi | T-R3-*, T-R4-*, T-R6-*, T-D1..3 | bỏ patch, binding Audit | cần |
| 10 | Hồi quy R1–R6 | 6–9 | Chạy toàn bộ `PHASE-3-TEST-PLAN.md` + 19 test + 37 ca VAP | – | – | 100% khớp kỳ vọng | – | – |
| 11 | Xác nhận release + app | 10 | `helmfile apply` mọi repo; health check; rollback 1 app | – | – | T-OPS-1 | – | – |
| 12 | Bằng chứng rollback/khôi phục | 11 | Diễn tập: bootstrap rollback `platform-rbac`; khôi phục khi binding VAP mất (preflight từ chối deploy) | – | Trung bình | log | – | cần |

Quy tắc rollout policy: mọi VAP mới vào `[Warn, Audit]` trước, chạy server dry-run toàn bộ object hiện có bằng danh tính CI, sạch mới chuyển
`[Deny]` (tránh lặp lỗi rollback Option B ở §9.2). Rollback policy chỉ bằng bootstrap.

Ảnh hưởng tới quy trình hiện có: routine pipeline giữ nguyên lệnh (`helmfile-deploy.sh <env> apply`); thay đổi duy nhất người dùng thấy là
nâng chart có đổi RBAC/webhook/namespace phải đi qua job bootstrap (gate sẽ báo trước khi ghi).
