# Phase 3.2 — Kế hoạch kiểm chứng trên API server (cluster dùng một lần)

Trạng thái: **kế hoạch; BLOCKED** cho tới khi `kp-p31-disposable` tồn tại và người dùng duyệt chạy. Một policy chỉ PASS khi API server
đã **chấp nhận** nó (tạo được, `status.typeChecking` không cảnh báo) **và** các request mong đợi đã được thử.

Bốn mức, ghi riêng trong mọi báo cáo: (1) Static (render/analyzer), (2) Local CEL (kyverno, `tests/policy-vap`), (3) API-server
acceptance (tạo policy + typeChecking), (4) Runtime admission (request thật bằng impersonation, `--dry-run=server` hoặc persist trên
cluster dùng một lần).

## Điều kiện trước (mỗi lần chạy)

```bash
kubectl config view --minify --context kp-p31-disposable -o jsonpath='{.clusters[0].cluster.server}'   # đúng server của profile mới
kubectl --context kp-p31-disposable get nodes -o wide                                                  # v1.30.14, Ready
kubectl --context kp-p31-disposable version -o json | jq -r .serverVersion.gitVersion
```
Dừng nếu context/server không khớp; mọi lệnh ghi đều có `--context kp-p31-disposable`; không bao giờ dùng context hiện tại ngầm định.

## Bộ test

| ID | Mục tiêu | Cách | Kỳ vọng |
|---|---|---|---|
| T-API-ACC-1 | 9 VAP deployable được chấp nhận | bootstrap tạo policy từ `policy/vap-drafts/` (trừ `*-harness`) với binding `[Warn, Audit]` | tạo được; `status.typeChecking.expressionWarnings` rỗng |
| T-API-ACC-2 | Chuyển `[Deny]` | sửa binding | không lỗi |
| T-API-WL-* | Control A | các ca A1–A19 làm request thật (create rồi update) với `--as`/`--as-group` | như harness; UPDATE đổi SA/image bị chặn |
| T-API-OP-* | Guard operator | O1–O23 (create + update CR có sẵn) | như harness; StatefulSet operator vẫn được tạo cho CR hợp lệ |
| T-API-NS-* | Namespace | N1–N6, NU1–NU3 (UPDATE thật: SA ESO patch nhãn) | như harness |
| T-API-WH-* | caBundle-only | cainjector/ESO cert-controller: patch JSON, merge, strategic, PUT trên VWC/MWC | chỉ caBundle qua |
| T-API-CA-ROT | Xoay CA sau khi thu hẹp RBAC controller | xóa Secret `cert-manager-webhook-ca` (trên cluster dùng một lần), chờ cert-manager tạo lại, kiểm `caBundle` webhook đổi, tạo Certificate | webhook hoạt động |
| T-API-CRD-* | Conversion + storedVersions | D1–D4 bằng request thật; thêm patch status `storedVersions` (subresource) bởi CI | deny; bootstrap allow |
| T-API-TOK-1 | TokenRequest | `kubectl create token default -n kube-system --as system:serviceaccount:external-secrets:external-secrets --as-group system:serviceaccounts:external-secrets` | deny (VAP); ns ứng dụng: allow |
| T-API-SYS-* | R6 | S1–S6 + DaemonSet hệ thống tạo pod (calico) | CI/SA hạ tầng deny; hệ thống không bị khớp |
| T-API-PSA-* | Restricted thật | deploy consumer + example chart vào ns restricted; node-exporter ở `monitoring-node` | Running |
| T-API-REC-1..8 | Khôi phục | kịch bản 1, 2, 3, 6, 7, 8 trong BOOTSTRAP-RECOVERY-VALIDATION.md | khôi phục không cần VAP |
| T-API-MC | matchCondition lỗi | policy thử nghiệm có matchCondition gây lỗi cho mọi request khớp; thử bootstrap xóa binding | ghi nhận hành vi (giả thuyết §3) |
| T-API-OLD | `oldObject` null khi CREATE | ca CREATE của policy dùng `oldObject` | không lỗi |
| T-API-RESTART | apiserver restart (self-managed) | dời static manifest 30s | VAP còn hiệu lực sau restart |

Bằng chứng ghi cho mỗi ca: request (lệnh), response (đã lược, không secret), audit annotation (`validation.policy.admission.k8s.io/*`),
trạng thái object sau test.
