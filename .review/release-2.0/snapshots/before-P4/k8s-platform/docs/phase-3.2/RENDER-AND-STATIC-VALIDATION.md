# Phase 3.2 — Render và kiểm tĩnh

Ngày 2026-11-23, máy local, không cluster.

| Kiểm tra | Lệnh | Kết quả |
|---|---|---|
| Render active không đổi (dev, staging) | `helmfile -e <env> template` trong `k8s-cluster-infra`, `cmp` với render đầu phiên | **IDENTICAL** cả hai (305 object) |
| validate-repo k8s-cluster-infra | `validate-repo.sh dev`, `staging` | **rc=0**: 14 PASS, 0 FAIL, 1 WARN (placeholders, đã biết) |
| Hồi quy do bản nháp (đã sửa) | lần đầu: `yamllint` FAIL vì `drafts/eso-crds/templates/crds.yaml` là template Helm | đổi thành `crds.tpl` → PASS |
| yamllint bản nháp | `yamllint -d relaxed` trên `drafts/`, `policy/vap-drafts/`, fixtures CRD | 0 lỗi (cảnh báo độ dài dòng) |
| shellcheck | `run.sh`, `vendor.sh` | PASS |
| Helm lint | `helm lint charts/universal-app`; `helm lint drafts/eso-crds` | 0 chart lỗi |
| Helm template eso-crds | `helm template eso-crds drafts/eso-crds` | 25 CRD; `spec` giống hệt upstream; 25 `keep` |
| kubeconform eso-crds | `kubeconform -strict -ignore-missing-schemas` | 25 **Skipped** (không có schema CRD offline) — không kết luận |
| CEL local + harness | `tests/policy-vap/run.sh dev|staging` | **PASS (local)**: 110/110, không drift, tất định; bản sao sạch PASS; thiếu fixture → exit 2 |
| Map workload nhất quán | `run.sh` so `drafts/workload-identities/<env>.yaml` với render | khớp (20 mục mỗi env) |
| Inventory RBAC | không thay đổi RBAC nào; ma trận ở Phase 3 / 3.1 | không đổi |
| Diff với baseline | so sha256 324 file | **0 file sẵn có bị sửa**, 42 file thêm, 0 xóa |

Tool đều có; không bước nào bị bỏ vì thiếu tool. `k8s-platform-service`/`k8s-deploy`: không thay đổi, không chạy lại.
Artifact phụ: `tests/policy-vap/__pycache__/` (2 file `.pyc` do `py_compile` lúc kiểm cú pháp) — có thể xóa, không ảnh hưởng.
