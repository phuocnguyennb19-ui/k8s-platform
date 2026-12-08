# REPORT — fix-deploy-2.1: sửa chart universal-app 2.1.0, kiểm tĩnh, deploy test thật (2026-12-01)

## 1. Tóm tắt

Chart universal-app (vẫn 2.1.0, chưa publish) đã được sửa ba lỗi tìm thấy trong deep audit (F1, F2, F3) và tách tài liệu
yêu cầu (F4). Render của mọi consumer dev/staging **giống hệt từng byte** so với baseline 2.1.0 trước khi sửa. Chart chạy
thật trên **hai cluster kind trắng** (Kubernetes 1.30.13 và 1.37.0, không Kyverno, không VAP, không namespace của
platform). Ở đó 15/15 release cần chạy đã qua toàn bộ vòng đời, và `f3-ga` bị từ chối trên 1.30 đúng như F3 thiết kế.

**R2 và R3 chạy trên kp-p31-disposable** sau khi người dùng tạo lại cluster (v1.30.14, Calico, UID mới; DL-19). Đã cài
thêm namespace `kp-test` theo quy ước platform và platform-vap (5 VAP) ở chế độ Warn/Audit.
- R2: 7/7 release qua toàn bộ vòng đời; `f3-ga` bị từ chối như trên kind 1.30.
- **Không có warning VAP hay PSA nào do chart sinh ra.** Kiểm cả object lẫn pod template; positive control chứng minh
  VAP Warn hoạt động.
- R3: values thật dev/staging không bị bỏ field nào và không có warning. Các lần từ chối đều do placeholder `CHANGEME-*`
  hoặc thiếu CRD.
- Không có Kyverno trên cluster; A3 không cho cài, nên không kiểm được.

| Hạng mục | Trạng thái | Bằng chứng |
|---|---|---|
| B baseline | PASS: lint, `validate.sh` 398/398, kubeconform 125/125 (0 skip), 129 render | `baseline/` |
| F1 số/boolean → chuỗi | PASS (cổng lần 2; lần 1 hỏng do test trỏ sai tên Deployment) | `gates/F1/`, `steps/F1.patch` |
| F2 labelSelector của spread dùng chung | PASS | `gates/F2/`, `steps/F2.patch` |
| F3 field phụ thuộc phiên bản | PASS (tĩnh + thực tế trên 1.30/1.37) | `gates/F3/`, mục 3 |
| F4 tài liệu | PASS | `steps/F4.patch` (README, CHANGELOG, values.yaml, docs/CHART.md) |
| R1 kind trắng 1.30 + latest | PASS: 15/15 release, f3-ga bị từ chối trên 1.30 như mong đợi | mục 2 |
| R2 kp-p31-disposable (platform-vap Warn/Audit, PSA restricted) | PASS: 7/7 release, f3-ga bị từ chối như mong đợi; 0 warning admission (37/37 request dry-run); **Kyverno: NOT TESTED** (không có trên cluster, A3 không cho cài) | mục 2, `evidence/r2-admission-dryrun.txt` |
| R3 dry-run values thật trên kp-p31-disposable | PASS: 23 request được nhận, 0 field bị bỏ, 0 warning; 12 bị từ chối do `CHANGEME-*` hoặc thiếu CRD (không phải lỗi chart) | mục 4, `evidence/r3-disposable/compare.txt` |
| E kiểm tra lại toàn bộ | PASS (cả 3 cluster) | `gates/E-final/`, `evidence/verify-chain-final.log`, `evidence/final-state.log` |

### Thay đổi chart (chỉ `charts/universal-app/` và `docs/CHART.md`)

- **F1** (`_helpers.tpl` helper `universal-app.str`, `configmap.yaml`, `secret.yaml`): giá trị số và boolean trong `env`,
  `configMap.data`, `secret.stringData` được chart tự chuyển sang chuỗi ở dạng thập phân đầy đủ (dạng JSON):
  `10485760` → `"10485760"` (trước đây `"1.048576e+07"`). Chuỗi có sẵn ngoặc và giá trị rỗng giữ nguyên.
  - Fail kèm thông báo khi: số nguyên vượt 2^53 (float64 đã làm tròn trước khi tới chart), số nhỏ hơn 1e-6, hoặc giá
    trị không phải chuỗi trong `secret.data`.
  - `secret.data` giữ nghĩa base64 của Kubernetes; với `stringData`, API server tự mã hóa base64 (DL-04).
- **F2** (`_helpers.tpl`, pod template):
  - Mỗi item spread được deep-copy trước khi `merge`, nên không còn rò selector của workload đầu sang các workload sau.
  - `labelSelector` trong `topologySpreadConstraints` dùng chung → render fail, thông báo chỉ cách đúng.
  - Đặt ở `<workload>.topologySpreadConstraints` vẫn được: chart gắn thêm selector của chính workload đó, như trước.
- **F3**: helper `universal-app.requireGA`, gọi ở các template Service, pod template, jobSpec và `hpa.yaml`.
  - Có key `compatibility.allowBeforeGA` trong values, schema dạng enum.
  - Có 8 field bị chặn (bảng ở mục 3).
- **Test**: thêm 34 ca vào `tests/validate.sh` (F1: 8, F2: 7, F3: 19), nên tổng là 432.

## 2. Kết quả theo cluster × fixture

Mỗi ô là kết quả kiểm tra tự động (`deploy-test.sh`). Log từng bước nằm trong
`evidence/deploy/<cluster>/<release>/`, dữ liệu thô trong `evidence/deploy/results.tsv`.

| Cluster | Release | sync | Ready / PVC Bound / IngressClass / Job | diff sau sync (helm diff + 3-way + drift live) | sync lần 2 | ConfigMap rollout | uninstall → sync lại | Trạng thái cuối |
|---|---|---|---|---|---|---|---|---|
| kind-130 (v1.30.13) | vanilla-min | PASS | PASS | PASS | PASS | N/A (không có ConfigMap) | PASS | PASS |
| kind-130 | vanilla-full | PASS | PASS | PASS | PASS | PASS | PASS (giữ PVC `vanilla-full`, theo thiết kế) | PASS |
| kind-130 | sts | PASS | PASS | PASS | PASS | PASS | PASS (giữ PVC `data-sts-0/1`, theo mặc định StatefulSet) | PASS |
| kind-130 | ds | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| kind-130 | job | PASS | PASS (Complete) | PASS | PASS | N/A (Job không có ConfigMap) | PASS | PASS |
| kind-130 | cronjob | PASS | PASS (CronJob được tạo) | PASS | PASS | PASS (generation của jobTemplate) | PASS | PASS |
| kind-130 | worker | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| kind-130 | f3-ga | **bị từ chối (mong đợi)** | — | — | — | — | — | không cài (đúng F3) |
| kind-latest (v1.37.0) | vanilla-min | PASS | PASS | PASS | PASS | N/A | PASS | PASS |
| kind-latest | vanilla-full | PASS | PASS | PASS | PASS | PASS | PASS (giữ PVC theo thiết kế) | PASS |
| kind-latest | sts | PASS | PASS | PASS | PASS | PASS | PASS (giữ PVC theo mặc định) | PASS |
| kind-latest | ds | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| kind-latest | job | PASS | PASS | PASS | PASS | N/A | PASS | PASS |
| kind-latest | cronjob | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| kind-latest | worker | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| kind-latest | f3-ga | PASS | PASS | PASS (3 field còn nguyên trên object live) | PASS | N/A | PASS | PASS |
| disposable (v1.30.14, VAP Warn) | vanilla-min | PASS | PASS | PASS | PASS | N/A | PASS | PASS |
| disposable | vanilla-full | PASS | PASS (Ingress được nhận, class rỗng: không có IngressClass, DL-23) | PASS | PASS | PASS | PASS (giữ PVC theo thiết kế) | PASS |
| disposable | sts | PASS | PASS | PASS | PASS | PASS | PASS (giữ PVC theo mặc định) | PASS |
| disposable | ds | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| disposable | job | PASS | PASS | PASS | PASS | N/A | PASS | PASS |
| disposable | cronjob | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| disposable | worker | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| disposable | f3-ga | **bị từ chối (mong đợi)**: `trafficDistribution: PreferClose needs Kubernetes >= 1.33.0` | — | — | — | — | — | không cài (đúng F3) |

### Ý nghĩa từng cột

- **Ready**: `kubectl rollout status` cho mọi Deployment, StatefulSet và DaemonSet; mọi pod không thuộc Job phải Running
  và Ready. PVC phải `Bound` với StorageClass mặc định `standard`. Ingress không khai báo class phải nhận `nginx`
  (`checks.log`: 8 lần `class=nginx`, mọi PVC `Bound standard`). Job phải `Complete`; CronJob phải tồn tại.
- **diff sau sync**: cần cả ba điều kiện.
  - `helmfile diff --detailed-exitcode` có rc = 0.
  - Cũng lệnh đó với `--diff-args --three-way-merge` có rc = 0.
  - `drift.py` không thấy khác biệt: mọi field trong manifest phải tồn tại trên object live với cùng giá trị. Giá trị
    Secret được so theo key, không in ra.
- **sync lần 2**: `helm get manifest` của hai revision giống hệt nhau, và `metadata.generation` của workload không đổi.
- **ConfigMap rollout**: helmfile thêm một key ConfigMap qua `KP_CM_PROBE`, tương đương sửa values. Generation phải đổi
  khi thay đổi, đổi tiếp khi trả lại, và **không** đổi ở lần sync thứ ba (không có rollout thừa).
- **uninstall**: `helmfile destroy`, chờ pod bị xóa, rồi kiểm không còn object nào mang label
  `app.kubernetes.io/instance=<release>`. Ngoại lệ là các PVC được giữ có chủ đích:
  - `persistence.keep: true`, chart đặt annotation `helm.sh/resource-policy: keep`.
  - PVC của volumeClaimTemplate, Kubernetes giữ theo mặc định.

  Sau đó `sync` lại phải thành công và Ready, dùng lại đúng các PVC đó.

### Ghi chú về bằng chứng

- **F1 lúc chạy thật**: `curl http://vanilla-full.localtest.me:18130/env` cho ra `BIG_NUMBER=10485760`, `PIN=12345678`,
  `CACHE_BYTES=2097152`, `RATIO=0.25`, `FEATURE_ON=true` (`evidence/f1-live-env-kind-130.txt`).
- **F2 lúc chạy thật**: `worker` spread theo `component=main`, `worker-bg` theo `component=worker-bg`
  (`evidence/f2-live-kind-130.txt`).
- **vanilla-min trên kind-130**: lần chạy đầu (`evidence/deploy/kind-130/vanilla-min.try1/`) cài mới thành công (rev 1).
  Bước uninstall bị báo FAIL vì pod còn Terminating khi kiểm. Script được sửa để chờ pod bị xóa. Lần chạy lại bắt đầu từ
  release đã có, nên dòng trong bảng là upgrade (rev 2→3). Mọi release khác đều là cài mới (rev 1).
- **Trạng thái cuối** (`evidence/final-state.log`): UID kube-system khớp UID đã ghi trên cả hai cluster.
  - kind-130: 7 release; kind-latest: 8 release.
  - Mọi release: `diff rc=0`, `three-way rc=0`, `drift ... 0 problem(s)`.
  - Pod: 17 pod `1/1 Running`, 5 pod Job `Completed`.
  - kp-p31-disposable (chạy lại `final-state.sh` lúc 06:18 UTC): UID khớp; 7 release, mọi release `diff rc=0`,
    `three-way rc=0`, drift 0; 8 pod Running, Job `job-once` Complete, 3 PVC `Bound standard`.
- **Warning admission ở R2** (`evidence/r2-admission-dryrun.txt`, DL-24): helm không nhận warning cho Pod do controller
  tạo, nên mọi object của 7 release cùng 8 pod template (gửi dưới dạng Pod) được `kubectl apply --dry-run=server` vào
  `kp-test`. Kết quả 37/37 được nhận, 0 field bị bỏ, 0 warning PSA/VAP.
  - Positive control (`evidence/r2-positive-control.log`): Service NodePort nhận warning `kp-service-exposure`; Pod
    hostNetwork bị PSA enforce restricted chặn trước.
  - PSA restricted chặn mọi thứ mà `kp-pod-security` cảnh báo, nên pod nào đã chạy được thì không thể vi phạm VAP đó.
  - Log sync chỉ có cảnh báo NOTES của chart (`platform.checksumSalt is not set`, vanilla-full), giống trên kind; đó
    không phải warning admission.

## 3. Kết quả F3

| Field | Id opt-in | GA = ngưỡng | Bằng chứng tĩnh (`validate.sh`) | Thực tế |
|---|---|---|---|---|
| `service.trafficDistribution: PreferClose` | `trafficDistribution` | 1.33 | fail ở 1.30.0, fail cho Service của worker ở 1.32, render ở 1.33, render ở 1.30 khi opt-in | kind 1.30.13: chart từ chối (`but the target is v1.30.13`, lấy từ cluster); kind 1.37.0: deploy được, field còn trên object live |
| `trafficDistribution: PreferSameZone/PreferSameNode` | `trafficDistribution` | 1.35 | fail ở 1.34 | — |
| `<workload>.resizePolicy` | `resizePolicy` | 1.35 | fail ở 1.34, render ở 1.35 | 1.37.0: field còn trên object live |
| `jobs/cronJobs.<key>.successPolicy` | `successPolicy` | 1.33 | fail ở 1.32 (Job) và 1.30 (CronJob), render ở 1.33 | 1.37.0: field còn trên object live, Job Complete |
| `podSecurityContext.seLinuxChangePolicy` | `seLinuxChangePolicy` | 1.36 | fail ở 1.35 | — |
| `podSecurityContext.supplementalGroupsPolicy` | `supplementalGroupsPolicy` | chưa GA (1.37) → luôn cần opt-in | fail ở 1.37.3 | — |
| `lifecycle.stopSignal` | `stopSignal` | chưa GA (chưa đối chiếu) → luôn cần opt-in | fail ở 1.37.3, render khi opt-in | — |
| `lifecycle.*.sleep.seconds: 0` | `sleepZero` | 1.34 | fail ở 1.33 (sleep > 0 vẫn render ở 1.30) | — |
| `autoscaling.behavior.*.tolerance` | `hpaTolerance` | 1.37 | fail ở 1.36, render ở 1.37 | — |

### Nguồn phiên bản

Nguồn là bảng feature gate trên kubernetes.io (`/docs/reference/command-line-tools-reference/feature-gates/`, bản v1.37,
đọc ngày 2026-12-01). Một subagent đọc bảng này; các trang con của từng gate trả về 404. Dữ liệu chưa được đối chiếu với
KEP hay CHANGELOG. `stopSignal` không có trong bảng nên được coi là chưa GA (**không chắc**).

Các field beta và **bật mặc định** từ 1.30 không bị chặn (DL-06). Lý do: consumer dev/staging dùng `preStop.sleep` ở
1.30, và API server mặc định vẫn giữ những field này.

### Thí nghiệm chứng minh rủi ro mà F3 chặn

Thí nghiệm chạy trên kind 1.30.13, bằng chứng trong `evidence/f3-optin-kind-130/`. Release `f3-optin` được cài với
`compatibility.allowBeforeGA={trafficDistribution,resizePolicy,successPolicy}`:

- `helm install` thành công, không có cảnh báo nào.
- `drift.py` báo `DROPPED .spec.trafficDistribution`, `DROPPED ...containers[0].resizePolicy`, `DROPPED .spec.successPolicy`.
- **`helm diff upgrade` và `helm diff --three-way-merge` đều trả về rỗng (rc=0)** dù 3 field đã mất.

Kết luận: tiêu chí "diff sau sync rỗng" **không phát hiện được** field bị API server bỏ lặng lẽ. Chỉ phép so manifest với
object live mới thấy. Release thí nghiệm đã được gỡ (`uninstall rc=0`).

## 4. Kết quả R3

### Trên kp-p31-disposable (`evidence/r3-disposable/`, script `r3-disposable/dryrun.py`)

- Input gồm `r3/*.yaml`: render dev/staging của k8s-deploy bằng chart local, cùng 3 bộ như bên dưới. Trước khi chạy đã
  so với một render mới: 30 object giống hệt, chỉ khác namespace.
- Namespace dry-run là `kp-r3-dryrun`, mang nhãn của namespace app dev/staging (`part-of=k8s-deploy`, PSA restricted
  v1.30), nên PSA và 5 VAP Warn đều áp dụng.
- Mỗi object là một request `kubectl apply --dry-run=server`. Pod template của Deployment/Job cũng được gửi dưới dạng
  Pod, bỏ `serviceAccountName` (DL-25).
- Object trả về được so với object gửi bằng `drift.walk`.

Kết quả `summary: 35 requests, 23 accepted, 12 refused, 0 with dropped/changed fields, 0 with warnings`:

| Nhóm | Object |
|---|---|
| Được nhận, **0 field bị bỏ/đổi, 0 warning** (PSA restricted + VAP Warn) | Deployment, Service, ServiceAccount, ConfigMap, PVC, NetworkPolicy (grafana), Job `orders-api-migrate`, HPA, PDB, cùng 5 Pod dựng từ template (grafana, orders-api dev/staging, Job migrate dev/staging) |
| Bị từ chối vì placeholder `CHANGEME-*` (đã biết, `PLACEHOLDERS.md`) | Ingress host `*.CHANGEME-base-domain` (3), NetworkPolicy `ipBlock.cidr: CHANGEME-orders-*-cidr-*` (orders-api, orders-api-hooks; dev và staging: 4) |
| Không kiểm được: không có CRD trên cluster | ServiceMonitor (1), ExternalSecret (2), SecretStore (2) |

Namespace `kp-r3-dryrun` cần được xóa, nhưng hook chặn `kubectl delete` (DL-26), nên lệnh xóa nằm ở mục 7. Trong
namespace chỉ có `kube-root-ca.crt` và SA `default`.

### Bản thay thế trước đó trên kind (giữ làm lịch sử)

Chạy trên kind-kp-test-130 (1.30.13, namespace `kp-test`, PSA restricted), bằng chứng ở `evidence/r3/`:

- Render values dev và staging của k8s-deploy bằng chart local, gồm `dev/orders-api`, `dev/grafana` và
  `staging/orders-api`. Prod không render.
- Đổi namespace, rồi chạy `kubectl apply --dry-run=server` cho từng object. Không object nào được tạo, và không tạo
  namespace dry-run nào.

Kết quả (`evidence/r3/compare.txt`):

| Nhóm | Object |
|---|---|
| Được nhận, **không field nào bị bỏ hay đổi, không có warning admission** (PSA restricted) | Deployment, Service, ServiceAccount, ConfigMap, PVC, NetworkPolicy (grafana), Job `orders-api-migrate`, HPA, PDB |
| Bị từ chối vì placeholder `CHANGEME-*` trong values thật (đã biết, `PLACEHOLDERS.md`) | Ingress host `*.CHANGEME-base-domain`, NetworkPolicy `ipBlock.cidr: CHANGEME-orders-*-cidr-*` (orders-api, orders-api-hooks; dev và staging) |
| Không kiểm được: kind không có CRD | ServiceMonitor, ExternalSecret, SecretStore |

Bản thay thế này không thay cho R3 thật: không có VAP, không có Kyverno và không có CRD của platform.

## 5. Inventory kp-p31-disposable

Chi tiết ở `disposable-inventory.md`.

- **Đầu phiên**: cluster không tồn tại (`evidence/disposable-probe.log`).
- **Trước R2, sau khi người dùng tạo lại** (`evidence/disposable-inventory-before.log`, 06:11 UTC):
  - Server `https://127.0.0.1:56662`, v1.30.14, UID kube-system `a8fb5dd3-6db6-4dec-8ab9-dbd01d16b644`.
  - Chỉ có 4 namespace hệ thống và 24 CRD của Calico.
  - Không có VAP, webhook, IngressClass hay helm release; có StorageClass `standard` (default).
- **Đã cài thêm** (`evidence/r2-install.log`):

  | Object | Cách dọn |
  |---|---|
  | Namespace `kp-test` (và 7 release trong đó) | `kubectl delete ns kp-test` (gỡ cả release và PVC) |
  | 5 ValidatingAdmissionPolicy và 5 binding `kp-*` (Warn, Audit) | `kubectl delete -f r2/platform-vap-warn-audit.yaml` |
  | Namespace `kp-r3-dryrun` (rỗng, còn lại vì hook chặn delete) | `kubectl delete ns kp-r3-dryrun` |

- **Sau** (`evidence/disposable-inventory-after.log`): đúng các object trên, không đổi gì khác. Không cài platform-rbac,
  Kyverno, ingress controller hay CRD nào.

## 6. Diff render consumer so với baseline

Cổng `gates/E-final/` (giống mọi cổng F1–F4) render 129 file:

- 17 example cộng values mặc định, trên 1.30.0, 1.30.14 và 1.37.3.
- Fixture của `tests/fixtures/` (deploy, e2e, discovery; không có prod).
- Consumer `k8s-deploy` (dev, staging).
- `helmfile template` dev/staging của k8s-deploy, k8s-cluster-infra (namespaces-infra, platform-rbac, platform-vap,
  cluster-issuers) và k8s-platform-service.

Kết quả so sánh:

- **So với baseline 2.1.0: 0 file khác** (`compare-baseline.log`: 0 lỗi identity/selector/fileset; `diff-baseline.patch`
  rỗng). Không có khác biệt cần giải thích: F1–F3 chỉ đổi output khi values dùng số ≥ 1e6, `labelSelector` trong spread
  dùng chung hoặc field F3, và không consumer hiện có nào dùng đến.
- **So với 1.4.1 (selector + tên resource): 4 khác biệt**, giống hệt baseline trước khi sửa
  (`baseline/compare-1.4.1.log`). Đó là VAP và binding `kp-service-exposure` của release `platform-vap` (dev, staging),
  không phải object của app. Không có SELECTOR nào khác.
- Các bộ render có sẵn trong baseline vẫn fail như cũ: 2 fixture âm của discovery (`h-unknown-key`, `p-names/Bad_Name`)
  và `k8s-platform-service` dev/staging (chưa có service nào).
- Render 2 lần giống hệt từng byte. kubeconform `-strict` 125/125, 0 skip, có CRD schema. Fixture deploy 16/16 trên
  1.30.0 và 1.37.3; `f3-ga` trên 1.30 phải bị từ chối.

### Kiểm lại bằng script của deep audit

Chạy `docs/chart-deep-audit/evidence/repro.sh` trên chart đã sửa (`evidence/deep-audit-repro-after-fix.log`):

- 27/32 assertion vẫn tái hiện.
- Đúng 5 assertion của DA-1 và DA-2 **không còn tái hiện**; đây là kết quả mong đợi vì đã sửa.
- DA-3/4/5, FA-1, INFO và các guard không đổi.

### Chuỗi patch

`verify-chain.sh` áp `steps/F1…F4.patch` theo `steps/ORDER` lên `backup/`. Kết quả bằng cây hiện tại từng byte
(`CHAIN OK`).

## 7. Decision log, followups, lệnh cần tự chạy

Decision log: `DECISIONS.md` (DL-01 … DL-26).

### Followups

| ID | Việc | Vì sao |
|---|---|---|
| FU-1 | Thêm bước so manifest với live (như `drift.py`) sau `apply` trong `scripts/helmfile-deploy.sh` | `helm diff`, kể cả three-way, không thấy field bị API server bỏ (mục 3); F3 chỉ che các field chart biết |
| FU-2 | Kiểm chart với Kyverno (`policy/kyverno/`) ở runtime và VAP ở chế độ Deny | R2 đã có VAP Warn/Audit + PSA restricted (0 warning), nhưng chưa có Kyverno và chưa Deny |
| FU-9 | Kiểm Ingress với IngressClass mặc định khi có hàng rào platform | Disposable không có ingress controller (A3); mới kiểm được trên kind |
| FU-3 | Đối chiếu bảng F3 với KEP/CHANGELOG, đặc biệt `stopSignal` | Mới có một nguồn |
| FU-4 | Object truyền thẳng (sidecar, volumes, `extraObjects`) không bị F3 soi | Ví dụ volume `image`, `resizePolicy` của sidecar |
| FU-5 | DA-3, DA-4, DA-5, FA-1 (LOW, deep audit) vẫn mở | Ngoài phạm vi phiên này, không đổi |
| FU-6 | Điền placeholder `CHANGEME-*` (base domain, CIDR DB/egress) của dev/staging trước khi deploy thật | API server từ chối Ingress/NetworkPolicy (mục 4) |
| FU-7 | `scripts/verify-chart.sh --only version-bump` chưa chạy | Nội dung chart đổi mà version vẫn 2.1.0 (theo yêu cầu, chưa publish); bước này có thể đòi bump |
| FU-8 | HPA chưa kiểm khả năng scale | Không cài metrics-server (DL-14) |

### Lệnh bạn cần tự chạy

Xóa namespace dry-run của R3. Yêu cầu bảo xóa, nhưng hook chặn Claude (DL-26):

```bash
! kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete namespace kp-r3-dryrun
```

Dọn môi trường test (3 cluster, registry, kubeconfig riêng): `TESTING-GUIDE.md` mục 4.

### Những gì không làm

Không git, không push, không tag, không publish lên registry thật, không giải mã SOPS, không render prod. Không ghi lên
cluster nào ngoài `kind-kp-test-130`, `kind-kp-test-latest` và `kp-p31-disposable`. Trên disposable không cài
platform-rbac. Mỗi lệnh ghi đều được `uid-check.sh` kiểm trước: 162 lần OK, 0 lần STOP (`evidence/uid-checks.log`).
