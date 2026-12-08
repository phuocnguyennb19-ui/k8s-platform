# Phase 3.3 — Báo cáo cuối

Cập nhật 2026-11-25T02:12Z. Lịch sử: lần 1 (2026-11-23 07:11Z) BLOCKED ở Step 0 (chưa có cluster). Lần 2 (08:15Z): danh tính/sức khỏe
xác minh chỉ đọc. Lần 3 (2026-11-25 01:54Z, Stage A Part 1): pod không lên vì F-NET-1. Lần 4 (02:08Z, duyệt khắc phục F-NET-1):
restart `calico-node`, NET-01..04 PASS. Lần 5 (02:29Z): Part 2a **chỉ preflight** (render + diff + server dry-run, không lưu gì):
`PART-2A-BOOTSTRAP-PREFLIGHT.md`. NET-05 cleanup: người dùng quyết **giữ** namespace test làm regression kết nối.

## 1. Tóm tắt

Stage A Part 1 hoàn tất trừ cleanup: NET-01..04 **PASS** bằng traffic quan sát được; F-NET-1 (token CNI Calico hết hạn) đã khắc phục bằng
restart `calico-node` đã duyệt. Policy/R1–R6/ESO/bootstrap: NOT TESTED. Production: **NOT READY**.

## 2. Danh tính và sức khỏe cluster

Chi tiết: `RUNTIME-PREREQUISITE-CHECK.md`. Kiểm lại 2026-11-25T01:54Z trước khi apply: khớp (context, server `127.0.0.1:58042`,
`v1.30.14`, node `192.168.49.2`). Pod hệ thống 9/9 Running, 0 restart — nhưng xem F-NET-1: Ready không phản ánh CNI.

## 3. Calico / IPPool

IPPool: PASS (không đổi). CNI: FAIL lúc 01:54Z (F-NET-1) → khắc phục 02:08Z, pod mới được cấp IP từ `10.244.222.0/26`. IPIP giữa node:
NOT TESTED (1 node).

## 4. Kết nối (`CONNECTIVITY-TEST-RESULTS.md`)

| ID | Status |
|---|---|
| NET-01 Pod→Pod | PASS (cùng node) |
| NET-02 Pod→Service (FQDN, ClusterIP, tên ngắn) | PASS |
| NET-03 DNS | PASS |
| NET-04 NetworkPolicy (baseline → deny chặn cả hai client → allow chỉ `client-allowed`; DNS không bị ảnh hưởng) | PASS |
| NET-05 Cleanup | Không duyệt — giữ lại làm regression kết nối trước mỗi đợt Part 2 |
| F-NET-1 | Đã khắc phục; nguyên nhân gốc (VM treo khi máy ngủ) vẫn là giả thuyết |

## 5. Policy bảo mật (runtime)

Part 2a preflight (`PART-2A-BOOTSTRAP-PREFLIGHT.md`): 4 VAP + binding của `platform-rbac` được API server chấp nhận ở **server dry-run**
(201, `dryRun=All`) — mức API-server, chưa có `typeChecking`, chưa có test admission. 9 VAP nháp: NOT TESTED. Local 110/110 không phải
bằng chứng runtime.

## 6. R1–R6

Cấu hình hiện tại trên `kp-generic-clean`: R1–R5 FAIL (Phase 2, runtime dry-run), không đổi. Cấu hình đích trên cluster dùng một lần:
R1–R6 NOT TESTED.

## 7. ESO lifecycle

NOT TESTED (Stage B). Rủi ro đã biết giữ nguyên: thiếu `keep` trên CRD; migration phải qua bước `keep` (Phase 3.2 §8).

## 8. Bootstrap / khôi phục

NOT TESTED (Stage B).

## 9. Blocker còn lại

0. **Part 2a remediation (repo, chưa apply)**: F-2A-1/F-2A-2 đã sửa, VAP tách sang release `platform-vap`; regression local 76/76 dev
   và staging; server dry-run 31/31 được chấp nhận (`PART-2A-REMEDIATION-PREFLIGHT.md`). Review bảo mật xác nhận vẫn còn đường **có sẵn**
   mức CRITICAL (X1–X4: SA/image workload, nội dung ClusterRole/aggregationRule, webhook) thuộc R1–R3 → cần cấu hình đích. Mới: X5
   (lease kube-system), X6 (`externalIPs`), cả hai MEDIUM.
1. RAM: còn trống ~3 GiB (`kp-generic-clean` 3.40 GiB vẫn chạy) → Part 2 phải chia đợt, có ngưỡng dừng.
2. F-NET-1 có thể tái phát sau khi máy ngủ lâu → kiểm mtime CNI kubeconfig trước mỗi đợt test.
3. Chạy repo script (`tests/policy-vap/run.sh`) bị hook chặn → người dùng chạy `bash tests/policy-vap/run.sh dev` để kiểm drift.
4. `minikube-rbac` (`kube-system/default` → `cluster-admin`) có sẵn; phải tính tới khi test R6.
5. Audit log kube-apiserver chưa kiểm (minikube mặc định không bật) → bằng chứng mức Audit có thể BLOCKED.
6. Cluster 1 node: không kiểm được IPIP giữa các node.
7. Blocker Phase 3.2 §12 (backup/restore, RWX, CI/OIDC, rollback 4.x, cert-manager restart, ESO HA) không đổi.

## 10. Bằng chứng

- `docs/phase-3.3/RUNTIME-PREREQUISITE-CHECK.md`, `CONNECTIVITY-TEST-PLAN.md`, `CONNECTIVITY-TEST-RESULTS.md`
- `docs/phase-3.3/evidence/`: `net-00-dryrun.log`, `net-00-setup.log`, `net-00-blocked-diagnosis.log`, `fnet1-step1-readonly.log`,
  `fnet1-step2-restart.log`, `fnet1-step2-pods.log`, `net-01-04a-baseline.log`, `net-04-netpol.log`, `net-05-inventory.log`
  (không chứa token hay nội dung credential)

## 11. Thay đổi

Cluster `kp-p31-disposable` (đều đã duyệt):
- 01:54:54Z: namespace `phase-33-connectivity-test`, 3 pod, 1 Service.
- 02:08:28Z: `rollout restart daemonset/calico-node` (pod `calico-node-4wwx5` → `calico-node-mqg9n`; CNI kubeconfig được ghi lại).
- 02:09:20Z / 02:09:39Z: NetworkPolicy `server-deny-ingress`, `server-allow-allowed-client`.

Part 2a preflight: chỉ đọc + server dry-run (31 POST `dryRun=All`), không lưu object nào. Không bootstrap, không cài infra, không tạo VAP, không sửa RBAC, không cleanup. `kp-generic-clean` và current-context: không đụng.

Repo (không commit/push): `docs/phase-3.3/*.md` (thêm `PART-2A-BOOTSTRAP-PREFLIGHT.md`), `docs/phase-3.3/evidence/*.log`, `docs/phase-3.3/evidence/part2a/`, `tests/phase-3.3/connectivity/*.yaml`,
`tests/phase-3.3/vap-warn-audit/bindings-warn-audit.yaml`. Không sửa Helmfile/chart/CI/policy active.

## 12. Phê duyệt cần cho bước tiếp theo

**Part 2a apply** (duyệt riêng): người dùng không duyệt template cũ (F-2A-1/F-2A-2). Template đã sửa và tách release: lệnh,
điều kiện review, migration trong `PART-2A-REMEDIATION-PREFLIGHT.md` §8, §10, §11.

**Part 2 — đề xuất chia đợt** (chưa duyệt; mỗi đợt duyệt riêng, sau khi Part 1 có kết quả). Ngưỡng chung trước và sau mỗi đợt: kiểm mtime CNI kubeconfig (F-NET-1);
`docker stats`; dừng nếu `kp-p31-disposable` > 4.5 GiB hoặc tổng của hai cluster > 7 GiB; kiểm danh tính trước mỗi lô.

| Đợt | Nội dung | RAM ước tính | Thay đổi trên cluster | Bằng chứng |
|---|---|---|---|---|
| 2a | Bootstrap: `helmfile -e dev --kube-context kp-p31-disposable --selector tier=bootstrap apply` (`k8s-cluster-infra`) | thấp (chỉ object API) | release `platform-rbac`: release homes, RBAC, 4 VAP hiện tại | `helm list`, `auth can-i` của identity pipeline |
| 2b | 9 VAP nháp + binding `[Warn, Audit]`; API-server acceptance (`status.typeChecking`); admission test dương/âm bằng impersonation (CREATE, rồi UPDATE/PATCH trên object test) trong namespace test riêng | thấp | 9 VAP, 9 binding, object test | warning trả về client, typeChecking |
| 2c | cert-manager rồi ESO (không có `keep` trên CRD ESO — cluster dùng một lần, không có dữ liệu) bằng identity pipeline; `auth can-i` cho SA controller; Control D chỉ ở mức đọc/Warn | ~0.3–0.5 GiB | 2 release + CRD | pod Ready, can-i, warning VAP |
| 2d | Guard operator: chỉ prometheus-operator (override disposable ngoài đường active: tắt Prometheus/Alertmanager/Grafana/node-exporter mặc định); CR thử cho 4 kind | ~0.2–0.4 GiB + CR test nhỏ | 1 release + CR test | warning VAP; StatefulSet operator tạo cho CR hợp lệ |
| 2e | Namespace governance + PSA (tạo/sửa namespace test) | thấp | namespace test | warning/deny PSA |

Không đề xuất: full kube-prometheus-stack, ingress-nginx (không cần cho R1–R6) cho tới khi có thêm RAM.
Stage B (Deny, ESO lifecycle, bootstrap recovery, xoay CA): chưa xin.
