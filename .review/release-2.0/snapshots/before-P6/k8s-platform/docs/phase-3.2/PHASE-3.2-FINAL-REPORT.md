# Phase 3.2 — Báo cáo cuối

Ngày 2026-11-23. Không commit/push. Không mutation cluster nào (chỉ đọc `kp-generic-clean` ở Phase 3.1 để lấy fixture; Phase 3.2 không
gọi API cluster ngoài `minikube profile list`/`kubectl config`). Runtime: **không chạy** — `kp-p31-disposable` không tồn tại.

## 1. Tóm tắt

Phần trong repo đã xong: guard operator (đóng đường gián tiếp ở mức thiết kế + local), bộ test tái lập được (110/110 local, dev và
staging, tất định, chạy từ bản sao sạch), map workload, bản nháp release CRD riêng cho ESO, kế hoạch API-server và khôi phục.
Phần runtime: BLOCKED. Production: **NOT READY**.

## 2. Thay đổi repo (42 file mới, 0 file sẵn có bị sửa, 0 xóa)

| Đường dẫn | Lý do |
|---|---|
| `k8s-platform/tests/policy-vap/{run.sh,gen_policies.py,harness.py,expected-results.{dev,staging}.md}` | Bộ test tái lập được |
| `k8s-platform/tests/policy-vap/fixtures/` (2 JSON + 4 CRD) | Fixture đã làm sạch, có nguồn gốc |
| `k8s-platform/policy/vap-drafts/*.yaml` (13 policy + `workload-map.yaml`) | Bản nháp sinh ra; ngoài `policy/kyverno/` và helmfile |
| `k8s-cluster-infra/drafts/workload-identities/{dev,staging}.yaml` | Map workload ↔ SA ↔ image (DRAFT) |
| `k8s-cluster-infra/drafts/eso-crds/` (Chart, `templates/crds.tpl`, `files/crds.yaml`, `vendor.sh`, `release.yaml.draft`, `controller-values.patch.yaml`, README) | Option A cho CRD ESO |
| `k8s-platform/docs/phase-3.2/*.md` (11 file) | Tài liệu phase |
| `k8s-platform/tests/policy-vap/__pycache__/` (2 `.pyc`) | artifact phụ của `py_compile`, có thể xóa |

Render active dev/staging **giống từng byte** trước/sau; validate-repo rc=0. Phase 3 / 3.1 docs không bị sửa.

## 3. Vấn đề Phase 3.1 đã giải quyết

| Vấn đề | Giải quyết |
|---|---|
| Fixture chỉ ở scratchpad | `tests/policy-vap/fixtures/`, harness exit 2 nếu thiếu |
| Policy harness tạo tay bằng yq | generator sinh cả bản harness |
| Guard operator chỉ phủ một phần trường | phủ theo schema 0.95.2: thanos image, baseImage/sha/tag, securityContext, priorityClass, mode DaemonSet, cả 4 kind |
| Thiếu ca webhook cho objectSelector/matchConditions/admissionReviewVersions/sideEffects/matchPolicy/bớt webhook | C10–C15 |
| Map workload chỉ trong scratch | `drafts/workload-identities/<env>.yaml`, kiểm khớp render |

## 4–6. Guard operator, RBAC controller, Control A–D + R6

Xem `PROMETHEUS-OPERATOR-GUARD.md`, `CONTROL-VALIDATION.md`. Không có phát hiện RBAC controller mới so với 3.1 (bổ sung: SA Prometheus,
Grafana chỉ đọc; Alertmanager, node-exporter không binding).

## 7. Khôi phục bootstrap

8 kịch bản có phát hiện/danh tính/bước/audit (`BOOTSTRAP-RECOVERY-VALIDATION.md`); **chưa diễn tập** → NOT TESTED. Giả thuyết còn mở:
hành vi khi matchCondition lỗi.

## 8. CRD của ESO

Bản nháp Option A hợp lệ (lint, 25 CRD giống upstream, có `keep`). **Phát hiện**: migration trên cluster có sẵn bắt buộc đi qua `keep`
trước khi tắt `installCRDs`, nếu không Helm sẽ xóa 25 CRD. Runtime NOT TESTED.

## 9. CEL / API server

Local PASS 110/110. API-server acceptance + typeChecking: **NOT TESTED** (BLOCKED).

## 10. Runtime cluster dùng một lần

BLOCKED (`DISPOSABLE-RUNTIME-RESULTS.md`).

## 11. Ma trận hồi quy

`FINAL-SECURITY-REGRESSION.md` — mọi ca cấu hình đích: PASS (local) / NOT TESTED (runtime).

## 12. Blocker còn lại (ưu tiên)

1. Không có `kp-p31-disposable` → không có bằng chứng API-server/runtime cho mọi control (P0).
2. Cấu hình hiện tại vẫn FAIL R1–R6 (P0) — bản nháp chưa được duyệt/áp.
3. CRD ESO chưa có retention trên cluster hiện tại (P0).
4. Backup/restore, RWX: NOT TESTED (P0/P1).
5. GitLab CI (OIDC, SOPS trong CI), AWS: BLOCKED.
6. cert-manager restart chưa rõ nguyên nhân; ESO HA chưa cấu hình (P1).
7. Rollback 4.x: không có baseline (BLOCKED).

## 13. Giới hạn rollback/khôi phục

Mọi bản nháp chưa áp → rollback hiện tại = xóa file nháp. Khi áp: rollback policy chỉ qua bootstrap (`helm rollback platform-rbac`);
migration CRD ESO có điểm không quay lại an toàn nếu bỏ bước `keep`.

## 14. Provider

Không đổi so với `docs/phase-3/PHASE-3-PROVIDER-COMPATIBILITY.md`; logic policy không chứa giả định cloud. Map workload là **dữ liệu theo env**, sinh từ
render thật của env đó (dev/staging hiện là `provider: aws` nên map có `external-dns`; env `generic` sẽ không có vì release đó chỉ
render với `providers: [aws]`).

## 15. Production readiness: **NOT READY**

Không tiêu chí nào trong §15 của yêu cầu được đáp ứng ở mức runtime.

## 16. Phê duyệt cần tiếp theo

1. **Người dùng tạo** `kp-p31-disposable` (lệnh trong `DISPOSABLE-RUNTIME-RESULTS.md`) và **duyệt** cho Claude chạy `API-SERVER-VALIDATION-PLAN.md`
   + `ESO-CRD-OWNERSHIP.md` §4 **chỉ** trên context đó (gồm tạo VAP Warn/Audit→Deny, cài chart hạ tầng, uninstall/reinstall ESO trên cluster đó).
2. Quyết định D62 (vẫn PENDING) và việc đưa bản nháp vào đường active (Stage 2–3) — sau khi có kết quả 1.
3. Có giữ `tests/policy-vap/__pycache__/` không (xóa an toàn).
