# tests/policy-admission — kiểm `policy/kyverno` trên API server thật

`kyverno apply` offline (CI, `scripts/validate-repo.sh` step `policy`) chỉ thấy manifest đã render. Nó không thấy ba thứ chỉ
có ở admission:

- field do API server điền mặc định (ví dụ `schedulerName: default-scheduler`);
- object do controller tạo hoặc sửa: ReplicaSet, Pod đã lên lịch (có `nodeName`), UPDATE gỡ finalizer của Job;
- phạm vi theo nhãn namespace (`namespaceObject`).

Lỗi P-1 của `disallow-node-pinning` (FU-REPORT 2026-12-01) qua được offline nhưng chặn mọi workload ở admission. Test
này dựng cluster kind, cài Kyverno đúng version platform yêu cầu, áp `policy/kyverno/` nguyên văn rồi chạy các ca bên
dưới.

```bash
bash tests/policy-admission/run.sh                 # tạo kind kp-policy-admission, chạy, xóa cluster
KEEP=1 bash tests/policy-admission/run.sh          # giữ cluster để xem (in KUBECONFIG ở cuối)
REUSE=1 KEEP=1 bash tests/policy-admission/run.sh  # chạy lại trên cluster đã có
CLUSTER=<tên> NODE_IMAGE=<image> KYVERNO_CHART_VERSION=<v> OUT_DIR=<dir> ...
```

Exit 0 = mọi ca PASS, 1 = có ca FAIL, 2 = BLOCKED (thiếu tool, cluster không phải local, UID kube-system đổi, release
Kyverno có sẵn ở trạng thái khác `deployed`).

**Trạng thái (2026-12-01): chưa chạy đạt lần nào.** Bốn lần chạy trên laptop đều BLOCKED trước bước kiểm: cài Kyverno
hết hạn khi Docker Desktop quá tải CPU (bốn cluster cùng chạy), kèm hai lỗi script đã sửa. Lần chạy đầu tiên nên dùng
máy hoặc runner rảnh tài nguyên, trên cluster mới tinh (không `REUSE`).

Cần: `kind`, `docker`, `kubectl`, `helm`, `kyverno` (CLI ≥ 1.20), `yq`, `jq`, và mạng tới
`kyverno.github.io`, `ghcr.io`, Docker Hub (image `podinfo`, `busybox`). Script chỉ ghi lên cluster kind do chính nó tạo
(hoặc `REUSE`), với kubeconfig riêng trong `OUT_DIR`. Trước mỗi lệnh ghi, nó kiểm UID của `kube-system`.

## Ca kiểm

| Nhóm | Nội dung | Đạt khi |
|---|---|---|
| `offline` | 16 ca âm và 1 ca CI-only, qua `kyverno apply` | policy ghi trong annotation `policy-admission.kp/expect` fail |
| `denied` | 16 ca âm (`cases/negative/`), `create --dry-run=server` vào `pa-app` (nhãn `part-of=k8s-deploy`, PSA restricted). Mỗi ca hợp lệ ở mọi điểm khác, chỉ vi phạm đúng một policy: privileged, hostPath, hostNetwork, nodeName (template và Pod), schedulerName lạ, image `latest`/`LATEST`/không tag, thiếu resources, thiếu readinessProbe (Deployment, DaemonSet), CronJob thiếu resources, Service `externalIPs`, RoleBinding `admin`, ClusterRoleBinding `cluster-admin` | bị từ chối bởi đúng policy đó |
| `scope` | `cases/scope/` vào `pa-other` (không có nhãn `part-of`): object vi phạm nhiều policy; `cases/ci-only/`: ClusterRole | được nhận. Policy app chỉ áp cho namespace app; `disallow-cluster-scoped` chỉ chạy ở CI |
| `positive` | render thật của chart từ `examples/` (01 Deployment, 12 StatefulSet, 13 DaemonSet, 07 Job gồm hook pre/post-install, 06 CronJob) với overlay `runnable/` (chỉ đổi image công khai, lệnh và đường probe để chạy được); rolling update qua `helm upgrade`; scale 1 → 3 → 1; UPDATE một Pod đã lên lịch | Ready; Job/hook Complete, hook bị xóa theo `hook-delete-policy`, không Pod nào còn finalizer, uninstall không để lại Job/Pod; CronJob chạy ít nhất một lần và Complete; rollout xong; label lên Pod được nhận |

Kết quả: `OUT_DIR/results.tsv`, mỗi dòng gồm nhóm, ca, PASS/FAIL và chi tiết. Log cài và log helm nằm cùng thư mục.

## Thêm ca

- **Ca âm**: thêm một object vào `cases/negative/`. Object phải hợp lệ ở mọi điểm khác (PSA restricted, các policy
  còn lại), kèm annotation `policy-admission.kp/expect: <tên policy>`.
- **Policy mới**: thêm ít nhất một ca âm. Nếu policy có lý do chạy ở admission, thêm ca dương có controller thật
  (Job, CronJob, rollout).

## Đề xuất CI (chưa nối, `ci/` ngoài phạm vi)

Job `policy-admission` trong `ci/templates/validate.yml` (hoặc `verify-chart`):
- chạy khi đổi `policy/kyverno/**`, `charts/universal-app/**` hoặc `tests/policy-admission/**`;
- runner có Docker (kind), image pin digest có `kind`, `kubectl`, `helm`, `kyverno` ≥ 1.20, `yq`, `jq`;
- lệnh `bash tests/policy-admission/run.sh`, artifact `OUT_DIR`.

Chi tiết ở FINAL-REPORT (`.review/fix-deploy-2.1/FINAL-REPORT.md`, followups).
