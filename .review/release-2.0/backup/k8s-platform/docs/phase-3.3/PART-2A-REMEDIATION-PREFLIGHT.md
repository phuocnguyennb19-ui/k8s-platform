# Phase 3.3 — Part 2a: Remediation F-2A-1 / F-2A-2 và tách `platform-vap` (preflight)

Phê duyệt (2026-11-25):
- được sửa trong repo; được render dev/staging/prod; được kiểm diff;
- được chạy kyverno regression; được server dry-run trên `kp-p31-disposable`.

Không có: apply Helm, tạo/sửa/xóa RBAC hay VAP thật, commit/push. Bằng chứng: `docs/phase-3.3/evidence/part2a-remediation/`.

Mức kiểm chứng:
- **Local**: render, kyverno CLI.
- **API-server**: server dry-run, không lưu.
- **Runtime security test**: chưa có. VAP chưa tồn tại trên cluster nên không request nào bị VAP thật đánh giá.

## 1. Tóm tắt

| Mục | Kết quả | Mức |
|---|---|---|
| Tách release: `platform-rbac` (35 object RBAC/releaseHome, `tier=bootstrap`) + `platform-vap` (8 object: 4 VAP + 4 binding, `tier=bootstrap-policy`) | xong; 43 = 35 + 8, 35 object RBAC giống hệt trước | Local |
| `--selector tier=bootstrap` không kéo theo VAP | chỉ chọn `platform-rbac` (dev, staging) | Local (helmfile list) |
| F-2A-1 sửa | 11/11 ca kube-system âm bị deny; 6/11 ca trước đây lọt qua | Local |
| F-2A-2 sửa | 10/10 ca namespace âm và 10/10 ca workload âm bị deny; 16/20 ca trước đây lọt qua | Local |
| Không phá cấu hình thật | 2 RoleBinding cert-manager, 15 object `namespaces-infra`, 18 workload hạ tầng (render dev và staging): allow | Local |
| Regression | **76/76 dev, 76/76 staging** | Local |
| API server chấp nhận object mới | 23 + 8 `POST …?dryRun=All` → 201; 0 lệnh ghi không dry-run; không gì được lưu | API-server |
| Release khác | dev/staging: cert-manager, external-dns, external-secrets, ingress-nginx, kube-prometheus-stack, namespaces-infra **giống từng byte** | Local |
| prod | render **BLOCKED** (hook chặn `-e prod`); phân tích tĩnh ở §7 | — |

## 2. Thay đổi trong repo (`30-source.diff`; sao lưu trước khi sửa: `baseline/files/`, sha256 `baseline/files.sha256`)

| File | Thay đổi |
|---|---|
| `k8s-cluster-infra/rbac/platform-vap.yaml.gotmpl` | **mới**: 4 VAP + 4 binding chuyển từ `platform-rbac`; thêm rule F-2A-1/F-2A-2 (§3); kiểm cấu hình lúc render (khóa `kubeSystemBindingSubjects` phải có trong `kubeSystemObjects`) |
| `k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl` | bỏ phần VAP; bỏ biến không dùng (`$infraNs`, `$labelHas`); cập nhật mô tả |
| `k8s-cluster-infra/helmfile.yaml.gotmpl` | thêm release `platform-vap` (kube-system, `labels: {group: bootstrap, tier: bootstrap-policy, app: platform-vap}`) |
| `k8s-cluster-infra/rbac/{dev,staging}.yaml` | thêm `clusterInfra.kubeSystemBindingSubjects` (2 RoleBinding → đúng 1 ServiceAccount mỗi cái) |
| `k8s-platform/scripts/helmfile-deploy.sh` | thêm chế độ `bootstrap-policy` (`SCOPE=tier=bootstrap-policy`); pipeline `SCOPE=tier!=bootstrap,tier!=bootstrap-policy`; chặn cả hai chế độ bootstrap trong CI |
| `k8s-platform/scripts/validate-repo.sh` | bước `infra-allowlist` bỏ qua `platform-vap` (giống `platform-rbac`) |
| `k8s-platform/tests/phase-3.3/bootstrap-vap/` | **mới**: `gen_cases.py`, `README.md`, `policy/` (copy từ render), `cases/` (76), `ctx/`, kết quả |

Không sửa:
- `rbac/prod.yaml`;
- file rollback 4.x (`k8s-platform/helmfile.yaml.gotmpl`, `ci/k8s-deploy.gitlab-ci.yml`: mtime không đổi);
- CI templates; Phase 3.2 drafts; chart.

Kiểm tĩnh:
- `bash -n` và shellcheck (không có cảnh báo mới so với baseline);
- `yamllint -c ci/yamllint.yaml` toàn repo k8s-platform: chỉ còn 1 lỗi có sẵn trong `.gitlab-ci.yml` (không do phase này).
- Render được đặt trong thư mục `rendered/`, thuộc danh sách ignore của config yamllint dùng chung.

## 3. Nội dung sửa VAP `kp-boundary-k8s-cluster-infra` (`vap-diff.{dev,staging}.txt`, hai env giống nhau)

| Rule | Trước | Sau |
|---|---|---|
| Binding subjects (rule 4) | ngoại lệ Group `kp:k8s-cluster-infra:apply` → `kp-infra-writer` ở **mọi** namespace | ngoại lệ chỉ khi namespace là của infra (`variables.owned`); kube-system không áp rule này mà chuyển sang rule mới |
| **Mới** — RoleBinding ở kube-system (F-2A-1) | (chỉ kiểm tên ở rule 1) | tên phải có trong `kubeSystemBindingSubjects`; `roleRef.kind == Role` và `roleRef.name` = tên binding; ≥1 subject; mọi subject là `ServiceAccount` có namespace, thuộc danh sách khai báo |
| **Mới** — Namespace (F-2A-2) | chỉ cần nhãn `part-of=k8s-cluster-infra` | thêm: tên có trong `namespaces/<env>.yaml`; `enforce` = mức khai báo; `audit` = `warn` = `restricted`; `*-version` không đặt hoặc `latest` |
| **Mới** — template workload (F-2A-2) | không có | Pod, ReplicationController, Deployment, StatefulSet, DaemonSet, ReplicaSet, Job, CronJob (đúng API group): cấm hostNetwork/hostPID/hostIPC/hostPath, privileged (containers + init + ephemeral), hostPort, thêm capability khác `NET_BIND_SERVICE`. Ngoại lệ: namespace khai báo `privileged` (`monitoring` cho node-exporter) |
| `kp-boundary-k8s-deploy`, `-platform-service`, `kp-pod-security` | — | chỉ đổi nhãn `app.kubernetes.io/component: platform-vap` |

CREATE/UPDATE/PATCH:
- VAP khớp `CREATE, UPDATE, DELETE`; PATCH đến admission dưới dạng UPDATE.
- Mọi rule mới đọc `object` (trạng thái sau thay đổi), nên UPDATE/PATCH bị kiểm như CREATE.
- Bỏ nhãn owner khi UPDATE bị chặn bởi `ownNamespaceObject` có sẵn, vì rule này kiểm cả `oldObject`.
- `roleRef` của RoleBinding là bất biến ở API (không đổi được bằng UPDATE).
- Kyverno CLI chỉ mô phỏng CREATE → **UPDATE/PATCH: NOT TESTED** ở mọi mức.

## 4. Regression local (`tests/phase-3.3/bootstrap-vap/`; kyverno 1.20.0)

| Nhóm | Số ca | Kỳ vọng | dev | staging | Lọt qua với policy cũ |
|---|---|---|---|---|---|
| P-KS: RoleBinding kube-system cert-manager (render) | 2 | allow | 2/2 | 2/2 | — |
| N-KS: biến thể RoleBinding kube-system (exploit F-2A-1, roleRef ClusterRole, roleRef Role khác, SA sai tên, `kube-system/default`, SA đúng + Group, User, tên ngoài danh sách, không subject, SA của binding kia, SA thiếu namespace) | 11 | deny | 11/11 | 11/11 | **6** (N-KS-01..04, 09, 10) |
| N-RB: Group infra ở `default`/`kube-public`, Group repo khác, `cluster-admin`, CRB tới `kube-system/default`, Group deploy ở kube-system | 6 | deny | 6/6 | 6/6 | 0 |
| P-NS: 5 namespace + 10 RoleBinding deployer của `namespaces-infra` (render) + `enforce-version: latest` | 16 | allow | 16/16 | 16/16 | — |
| N-NS: namespace không khai báo, thiếu/sai `enforce`, hạ `audit`, bỏ `warn`, ghim `enforce-version: v1.0`, bỏ/đổi owner, sai mức (`monitoring`), đổi nhãn kube-system | 10 | deny | 10/10 | 10/10 | **8** |
| P-WL: 18 workload hạ tầng (render) + `NET_BIND_SERVICE` + DaemonSet privileged ở `monitoring` (ngoại lệ có chủ đích) | 20 | allow | 20/20 | 20/20 | — |
| N-WL: DaemonSet privileged, hostNetwork, hostPath, hostPID, initContainer privileged trong CronJob, hostPort, `SYS_ADMIN`, hostIPC trong RC, Deployment ở kube-system, ở namespace không khai báo | 10 | deny | 10/10 | 10/10 | **8** |
| S-ADMIN: admin (không thuộc group infra) | 1 | skip | 1/1 | 1/1 | — |
| **Tổng** | **76** | | **76/76** | **76/76** | **22 ca âm trước đây lọt qua** |

Lý do deny được ghi cho từng ca (`results-baseline-policy.tsv`). Mỗi ca âm bị chặn bởi đúng rule nhắm tới: N-KS bởi rule kube-system
mới; N-NS (trừ ca bỏ/đổi owner) bởi rule namespace mới; N-WL bởi rule workload mới.

## 5. Server dry-run trên `kp-p31-disposable` (03:35Z)

Danh tính trước khi chạy (`20-identity.log`):
- context `kp-p31-disposable`, `https://127.0.0.1:58042` (= `58042->8443`), `v1.30.14`, node `192.168.49.2` Ready;
- CNI kubeconfig 02:08:38Z; 0 release Helm; current-context vẫn `kp-generic-clean`.

| Kiểm | Kết quả |
|---|---|
| `kubectl diff` 23 object cluster-scoped/kube-system của `platform-rbac` | 23 `POST …?dryRun=All` → 201; 23×404 (chưa tồn tại) |
| `kubectl diff` 8 object của `platform-vap` | 8 `POST …?dryRun=All` → 201 → CEL mới compile được trên API server v1.30.14 |
| Lệnh ghi không dry-run | 0 |
| `helmfile diff --selector tier=bootstrap` | 35 added, 0 changed, 0 removed |
| `helmfile diff --selector tier=bootstrap-policy` | 8 added, 0 changed, 0 removed |
| Sau kiểm (`24-post-check.log`) | 0 object `kp-*`, 0 namespace `helmfile-*`, 0 release; namespace test kết nối còn đủ 5 object |
| RAM trước / sau | 1.33 / 1.34 GiB (`kp-p31-disposable`); 3.47 / 3.46 GiB (`kp-generic-clean`) |

Giới hạn:
- dry-run không tính `status.typeChecking`;
- 12 object namespaced trong `helmfile-*` không dry-run được (namespace chưa có);
- dry-run tạo VAP **không** làm VAP có hiệu lực, nên hành vi admission thật vẫn NOT TESTED.

## 6. Quyền được cấp

Không đổi: 35 object RBAC giống hệt bản trước (`same object set`, `non-VAP objects identical`). Bảng quyền ở
`PART-2A-BOOTSTRAP-PREFLIGHT.md` §4 vẫn đúng.

Remediation chỉ thu hẹp những gì VAP cho phép. RBAC vẫn cho group infra:
- `create rolebindings` mọi namespace;
- `create clusterrolebindings`;
- `escalate`.

Hàng rào cho các quyền này là VAP. Vì vậy:
- **apply `platform-rbac` mà không có `platform-vap` = để mở F-2A-1, F-2A-2 và các đường E-RBAC-1** cho bất kỳ ai mang group infra.
  Trên `kp-p31-disposable` hiện không danh tính nào mang group đó.
- Trên cluster thật, hai release phải được áp liền nhau, `platform-vap` ngay sau `platform-rbac`. Nếu không, giữa hai bước có một
  khoảng không có VAP.

## 7. Ảnh hưởng theo môi trường

| Env | Ảnh hưởng |
|---|---|
| dev, staging | như §2–§5 |
| prod | render BLOCKED. Phân tích tĩnh: `rbac/prod.yaml` không có `kubeSystemBindingSubjects` → `platform-vap` của prod deny **mọi** RoleBinding kube-system của infra (fail-closed) → cài/nâng cert-manager trên prod sẽ lỗi ở 2 RoleBinding leader-election cho tới khi thêm khóa này (cùng loại với `tokenRequestRoles`, vẫn chờ duyệt prod). Người dùng tự render: `cd k8s-cluster-infra && APP_CHART=../k8s-platform/charts/universal-app helmfile -e prod --selector tier=bootstrap-policy template` |
| `kp-generic-clean` (có `platform-rbac` rev 7 chứa 4 VAP) | không đụng. Xem §8 nếu sau này nâng cấp |

## 8. Release ownership và migration cho cluster đã có `platform-rbac` cũ

Cluster mới (`kp-p31-disposable`): không cần migration. Thứ tự: `platform-rbac` → `platform-vap`.

Cluster đã có 4 VAP thuộc `platform-rbac` (`kp-generic-clean`, các env thật sau này):
- Nâng `platform-rbac` lên bản mới sẽ khiến Helm **xóa 8 object VAP** (chúng rời manifest). Từ đó tới khi `platform-vap` được cài, cluster không có ranh giới VAP.
- Cài `platform-vap` trước thì Helm báo lỗi ownership, vì object đang có annotation `meta.helm.sh/release-name: platform-rbac`.

Trình tự đề xuất (chưa chạy; cần duyệt và diễn tập trên cluster dùng một lần):
1. `kubectl annotate` 8 object VAP với `helm.sh/resource-policy=keep`.
2. Nâng `platform-rbac`. Helm bỏ qua xóa object có `keep`.
3. Cài `platform-vap` với `--take-ownership` (Helm ≥ 3.17; đang có v3.20.1). Cờ này là cờ của subcommand, phải đặt **sau** `apply`:
   `helmfile -e <env> --kube-context <ctx> --selector tier=bootstrap-policy apply --take-ownership`. Không truyền qua
   `HELMFILE_EXTRA_ARGS` của `helmfile-deploy.sh`, vì script đặt biến này trước subcommand → `unknown flag` (engineering review).
4. Gỡ annotation `keep`.

Giả thuyết cần kiểm khi diễn tập (độ tin trung bình): Helm 3.20 đọc annotation `keep` trên object **live** khi quyết định xóa
lúc upgrade. Nếu sai, cần thêm một bước nâng `platform-rbac` trung gian có `keep` trong manifest.

## 9. Rủi ro và phần còn lại

| Mục | Mức | Ghi chú |
|---|---|---|
| `monitoring` khai báo `privileged` → group infra vẫn tạo được workload privileged ở đó | còn lại, có chủ đích | node-exporter cần; giới hạn thêm theo image/SA là Control B / bản nháp `kp-pod-security-infra` (Phase 3.2) |
| Namespace của consumer: VAP deploy/platform-service không bắt buộc nhãn PSA | thấp | `kp-pod-security` vẫn chặn pod nguy hiểm trong namespace consumer (theo nhãn `part-of`) |
| Selector cũ `tier!=bootstrap` (script bản cũ, lệnh tay) sẽ chọn `platform-vap` | thấp | identity CI không có quyền tạo VAP → lỗi rõ ràng, không âm thầm |
| UPDATE/PATCH, `typeChecking`, hành vi admission thật | NOT TESTED | cần VAP tồn tại trên cluster (apply `platform-vap`, cần duyệt) |
| R1–R5 (Phase 2) | vẫn FAIL | remediation này chỉ đóng F-2A-1/F-2A-2; cấu hình đích (Option C, 9 VAP nháp) chưa áp |
| Khoảng trống khi chỉ áp `platform-rbac` | trung bình (cluster thật) | §6 |

## 10. Phê duyệt cần tiếp theo (chưa xin thực hiện)

1. Review diff (`30-source.diff`) và kết quả §4–§5.
2. Nếu đồng ý, hai bước apply trên `kp-p31-disposable`, có thể duyệt cùng lúc nhưng chạy tuần tự:
   - `cd k8s-cluster-infra && APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev --kube-context kp-p31-disposable --selector tier=bootstrap apply --skip-deps`;
   - cùng lệnh với `--selector tier=bootstrap-policy`, chạy ngay sau đó.
   Thiếu `APP_CHART` thì helmfile dùng `appChart.chart` (OCI placeholder), không phải chart local đã review.
   Sau đó chạy runtime test bằng server dry-run có impersonation (`--as-group kp:k8s-cluster-infra:apply`), dùng lại các ca của §4 kèm UPDATE/PATCH. Các ca này lúc đó mới là bằng chứng mức API-server/runtime.
3. Patch `rbac/prod.yaml` (`kubeSystemBindingSubjects`, `tokenRequestRoles`): quyết định prod riêng.

## 11. Review độc lập (2026-11-25)

### devsecops-engineer: F-2A-1/F-2A-2 đã đóng như mô tả; còn các đường **có sẵn** mức CRITICAL

- Claude đã chạy lại 7 trial của reviewer (`40-review-bypass-trials/`) bằng kyverno local.
- Cả 7 đều **lọt** qua policy mới, và cũng lọt qua policy cũ. Nghĩa là remediation không gây ra chúng, nhưng cũng không đóng chúng.

| ID | Mức | Đường | Lớp đã biết | Control đích (Phase 3.2 draft) |
|---|---|---|---|---|
| X1 | CRITICAL | Deployment trong namespace hạ tầng dùng SA có sẵn quyền đọc Secret toàn cluster (`cert-manager-cainjector`, `external-secrets-controller`…), image tùy ý → đọc Secret kube-system qua `pods/log` | R1 (Phase 2) | `kp-workload-identity` (SA/image theo workload) |
| X2 | CRITICAL | Sửa ClusterRole allowlist (`cert-manager-cainjector`) thêm `aggregationRule` khớp `rbac-defaults` → controller gộp quyền cluster-admin | E-RBAC-1 / R2 | `kp-rbac-content` (cấm `aggregationRule`) |
| X3 | CRITICAL | Sửa ClusterRole allowlist thêm secrets/pods/nodes/daemonsets và update/delete `validatingadmissionpolicies` | E-RBAC-1 / R2 | `kp-rbac-content` |
| X4, X9 | CRITICAL | Sửa MWC/VWC allowlist: rules tùy ý, `clientConfig` trỏ ra ngoài → chèn container vào pod kube-system, nhận nội dung Secret, DoS | R3 | `kp-cabundle-only` |
| X5 | MEDIUM | Role `kube-system/cert-manager:leaderelection` với lease verbs không `resourceNames` → ghi đè lease của controller-manager/scheduler | **mới** | chưa có |
| X6 | MEDIUM | Service `externalIPs` (CVE-2020-8554) trong namespace hạ tầng / 5 Service kube-system | **mới** | chưa có (hoặc plugin `DenyServiceExternalIPs`) |
| X7 | LOW | seccomp/AppArmor Unconfined, sysctl, SELinux, procMount: VAP không kiểm; PSA baseline chặn ở 4 namespace baseline | — | `kp-pod-security-infra` |
| X8 | giả thuyết (high) | CR Prometheus/Alertmanager với host access: operator tạo pod nên không qua rule workload | R1 gián tiếp | `kp-operator-cr-guard` |

Đánh giá:
- Mục tiêu F-2A-1 ("group infra không đọc được Secret kube-system") **chưa đạt toàn phần**. X1–X4 vẫn là đường tới Secret và
  cluster-admin. Đây là các lỗi R1–R3 đã biết của cấu hình "A + hardening".
- Đóng chúng là việc của cấu hình đích (Option C, D62 PENDING), không thuộc phạm vi remediation này.
- Reviewer kiểm và thấy sạch: UPDATE/roleRef/subject trùng/thiếu namespace của RoleBinding kube-system; biến thể nhãn namespace
  (khớp chính xác → fail-closed); lỗi CEL (mọi truy cập đều có guard); capability viết thường hoặc có tiền tố `CAP_` (fail-closed).

### engineering-reviewer: approve-with-conditions (apply trên `kp-p31-disposable`)

Facts reviewer tự kiểm:
- selector AND đúng với helmfile v1.4.2, kể cả khi script nối thêm `,name!=` và `group=namespaces,`;
- k8s-deploy không đổi;
- render pipeline dev giống từng byte (reviewer tự render);
- script đúng cho `bootstrap-policy`;
- prod render sẽ thành công, với `ksBindings = {}`, tức fail-closed như §7.

Đã sửa theo review:
- §8 bước 3 (`--take-ownership` đặt sau `apply`);
- §10 (thêm `APP_CHART`);
- comment cũ trong `helmfile.yaml.gotmpl`, `rbac/{dev,staging}.yaml`;
- `MIGRATION.md` §8 (ghi chú cập nhật);
- `kubernetes/CLAUDE.md`.

Không sửa comment trong `rbac/prod.yaml` (file prod).

Điều kiện còn lại:
1. Hai lệnh apply chạy liền nhau, có `APP_CHART` và `--skip-deps`.
2. Diễn tập hành vi `keep` trên object live trước mọi migration ở env thật.
3. Người dùng chạy `tests/policy-vap/run.sh dev|staging` và `validate-repo.sh` trước khi merge (hook chặn Claude chạy repo script).
4. Không merge/deploy prod khi `rbac/prod.yaml` chưa có `kubeSystemBindingSubjects`.

