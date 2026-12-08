# REPORT — FU-15 (khóa nhãn namespace) và test admission cho policy (2026-12-01)

Giới hạn giữ nguyên:
- chỉ ghi lên cluster kind do phiên này tạo (`kind-kp-test-pa1..3`), mỗi lệnh ghi có kiểm UID;
- không đụng dev/staging/prod, không render `-e prod`, không SOPS, không publish/push/git;
- backup + patch theo bước;
- kubeconfig chỉ nằm ngoài repo.

## 1. Tóm tắt

| Phần | Kết quả |
|---|---|
| S0 Môi trường | Docker: 10 CPU, 7,7 GiB, 0 container lúc đầu. Kyverno chạy ở chế độ test (1 admission controller, tắt background/cleanup/reports controller), cài mất **19–20 giây** (trước là hơn 10 phút rồi hết hạn). Không còn quá tải |
| S1 FU-15 | RBAC: bỏ `update` namespaces (giữ `create`/`patch`, cần cho `namespaces-<repo>`). VAP `kp-boundary-<repo>`: nhãn `part-of` và `pod-security.kubernetes.io/*` chỉ được giữ nguyên hoặc đúng profile platform (mặc định restricted) |
| S2 Test admission | **77/77 PASS, hai lần liên tiếp** (run 2: 148 giây, run 3: 168 giây), mỗi lần trên cluster kind mới, tự xóa sau khi chạy |
| S3 Kiểm lại | `validate.sh` 495/495 (gồm 51 kiểm Kyverno offline); `tests/policy-vap` dev và staging 110/110; `tests/phase-3.3/bootstrap-vap` 76/76; render RBAC/VAP chỉ khác đúng phần có chủ đích; `tests/second-layer` **87 OK, 2 MISMATCH có chủ đích** (đề xuất sửa test cho 91/91); chuỗi patch OK |
| S4 Secret | Không có khóa hay kubeconfig thật nào trong 3 repo. 181 phát hiện `generic-api-key` của gitleaks đều nằm trong `.review/` và đều không phải secret (mục 6) |

## 2. S0 — môi trường và chế độ "test"

- Trước khi tạo cluster: `docker info`: CPUs=10, Mem 7,75 GiB, 0 container, 0 image (Docker vừa được reset). Lần quá tải
  trước có 4 cluster cùng chạy, khoảng 850% CPU. Lần này mỗi run chỉ có 1 cluster.
- `tests/policy-admission/kyverno-test-values.yaml` (`MODE=test`, mặc định của `run.sh`). Đã kiểm từng policy trước khi
  tắt: cả 7 đều là `ValidatingPolicy`, chỉ `Deny`, không generate/mutate/cleanup/verify image.

  | Thành phần | Dùng cho | Test |
  |---|---|---|
  | admission controller | thực thi policy | **1 replica**, requests 100m/128Mi, limit 384Mi |
  | background controller | generate, mutate-existing | tắt (không policy nào dùng) |
  | cleanup controller | CleanupPolicy, TTL | tắt |
  | reports controller | PolicyReport | tắt (không cần để chặn) |
  | webhooksCleanup | hook pre-delete khi gỡ | tắt (test xóa cả cluster) |

- **Preload image**: kéo về Docker của máy rồi `docker save --platform linux/<arch>` + `kind load image-archive`. Cách
  `kind load docker-image` lỗi với image store containerd của Docker trên image đa nền tảng (thấy ở run 1).
- Tài nguyên node đo sau mỗi phase (`evidence/run{2,3}/timing.tsv`):

  | Phase | run 2 | run 3 | CPU / RAM của node sau phase |
  |---|---|---|---|
  | tạo cluster | 49 giây | 40 giây | 17–170% / 0,44–0,56 GiB |
  | preload | 7 giây | 11 giây | 10–19% / 0,60 GiB |
  | Kyverno (test) | 20 giây | 19 giây | 14–15% / 1,0 GiB |
  | policy + webhook | 2 giây | 2 giây | 21–26% / 1,0 GiB |
  | offline, ca âm, ca phạm vi | 9 giây | 8 giây | 12–21% / 1,05 GiB |
  | ca dương (gồm chờ CronJob) | 53 giây | 80 giây | 24–36% / 1,2 GiB |
  | FU-15 | 7 giây | 7 giây | 15–24% / 1,2 GiB |
  | **tổng** | **148 giây** | **168 giây** | đỉnh khoảng 36% của 10 CPU, 1,24 GiB |

## 3. S1 — FU-15

### Quyền của danh tính deploy app trên `namespaces`

Danh tính là `kp:<repo>:apply`, đọc từ `rbac/platform-rbac.yaml.gotmpl` và render dev/staging.

| Nguồn | Phạm vi | Verb |
|---|---|---|
| ClusterRole `kp-read` (CRB `kp-<repo>-read`) | toàn cluster | get, list, watch |
| ClusterRole `kp-namespace-writer` (CRB `kp-<repo>-namespaces`) | toàn cluster | get, list, watch, create, ~~update~~, patch |
| `kp-app-writer` (RoleBinding trong namespace của repo) | — | không có `namespaces` |

**Vì sao cần ghi**: release `namespaces-apps`/`namespaces-services` chạy bằng chính danh tính này (pipeline,
`group=namespaces`) để tạo Namespace của repo và nâng nhãn khi upgrade (Helm PATCH 3-way). `createNamespace: false` ở mọi
env (`k8s-deploy`, `k8s-platform-service`), nên Helm không tạo namespace theo đường nào khác.

**Không có lý do cho `update` (PUT)**: Helm chỉ PUT khi `--force`, và `helmfile-deploy.sh` cùng `deploy-helmfile.yml`
không dùng `--force`. Vì vậy **đã gỡ `update`**, giữ `create` và `patch`, và dựa vào VAP cho phần nhãn. Thay đổi nằm ở
template chung, áp cho mọi env kể cả prod, theo hướng gỡ quyền thừa giống dev/staging. `rbac/prod.yaml` không đổi.

### VAP `kp-boundary-<repo>` (mọi repo consumer)

Rule mới, áp cho mọi CREATE/UPDATE Namespace bởi danh tính apply của repo:
- nhãn `app.kubernetes.io/part-of` và mọi `pod-security.kubernetes.io/*` **giữ nguyên** so với `oldObject`; **hoặc**
- **đúng profile platform**: `enforce`/`audit`/`warn` bằng mức ở `consumers.<repo>.podSecurity` của `rbac/<env>.yaml`
  (vắng = `restricted`, khớp mọi env hiện nay); không khóa `pod-security.*` lạ; `*-version` là `latest` hoặc ≥ v1.30.

Rule cũ (giữ nguyên) buộc `part-of` = repo trên `object` **và** `oldObject`. Vì thế gỡ hay đổi `part-of`, hoặc gắn
`part-of` vào namespace không thuộc repo, đều bị chặn. `namespaces-apps` chỉ gắn đúng 5 nhãn đó (part-of, enforce,
enforce-version, audit, warn), nên không có nhãn platform nào khác cần khóa. Admin (bootstrap) không thuộc group nên
không bị áp.

Render so với baseline (`new-render/<env>/*.diff`), dev và staging giống nhau:
- `platform-rbac`: 1 dòng (`- update`);
- `platform-vap`: thêm đúng 1 validation ở `kp-boundary-k8s-deploy` và 1 ở `kp-boundary-k8s-platform-service`;
- không đổi gì khác, VAP infra giữ nguyên.

## 4. S2 — test admission (`tests/policy-admission/run.sh`)

### Các lần chạy

| Run | Cluster | Kết quả | Ghi chú |
|---|---|---|---|
| 1 | `kp-test-pa1` (mới) | dừng giữa chừng: 37/37 offline, âm, phạm vi PASS; 3 ca dương FAIL | Lỗi ở **overlay của test**, không phải policy: image podinfo không có ENTRYPOINT, `args: ["--port=8080"]` thay cả lệnh (`exec: "--port=8080": executable file not found`). Thêm `command: ["./podinfo"]`. Preload lỗi (đã sửa, xem S0). Dừng sớm để tiết kiệm thời gian; cluster tự xóa |
| 2 | `kp-test-pa2` (mới) | **77/77 PASS**, 148 giây | `evidence/run2/` |
| 3 | `kp-test-pa3` (mới) | **77/77 PASS**, 168 giây | `evidence/run3/` |

### Bảng ca test × kết quả

Số liệu từ run 2 và run 3, giống hệt nhau.

| Nhóm | Ca | Kỳ vọng | run 2 | run 3 |
|---|---|---|---|---|
| setup | 7 ValidatingPolicy, webhook cấu hình xong | — | PASS | PASS |
| offline (CI) | 16 ca âm + 1 ca CI-only, qua `kyverno apply` | policy ghi trong annotation fail | 17/17 | 17/17 |
| denied (admission, ns `pa-app` có `part-of`) | privileged, hostPath, hostNetwork → `disallow-privileged-pods`; nodeName (Deployment và Pod), schedulerName lạ → `disallow-node-pinning`; `latest`, `LATEST`, không tag (cổng registry) → `require-pinned-images`; Deployment thiếu resources, thiếu readinessProbe, DaemonSet thiếu readinessProbe, CronJob thiếu resources → `require-resources-and-probes`; externalIPs → `disallow-service-externalips`; RoleBinding `admin`, ClusterRoleBinding `cluster-admin` → `disallow-admin-bindings` | bị từ chối bởi **đúng** policy đó. Điều này chứng minh phạm vi `inScope` chọn namespace, policy không im lặng | 16/16 | 16/16 |
| scope (ns `pa-other` không nhãn) | Deployment vi phạm mọi rule; RoleBinding `admin`; Service externalIPs | được nhận | 3/3 | 3/3 |
| scope | ClusterRole (`disallow-cluster-scoped` chỉ chạy ở CI) | được nhận ở admission | 1/1 | 1/1 |
| positive | Deployment (`examples/01`), StatefulSet (`12`, PVC Bound), DaemonSet (`13`) | Ready | 3/3 | 3/3 |
| positive | Job (`07`): hook pre-install `migrate` + post-install `seed` Complete và bị xóa, `reindex` Complete, **0 Pod còn finalizer**; uninstall không còn Job/Pod | đạt | 2/2 | 2/2 |
| positive | CronJob (`06`): `report` kích hoạt, Job Complete, finalizer đã gỡ | đạt | 1/1 | 1/1 |
| positive | rolling update qua `helm upgrade` (ReplicaSet mới); scale 1 → 3 Ready → 1; UPDATE một Pod đã lên lịch | đạt | 3/3 | 3/3 |
| fu15 | VAP platform compile, 0 type warning | — | PASS | PASS |
| fu15 (danh tính app, impersonate `kp:k8s-deploy:apply`) | gỡ `part-of`; đổi `part-of`; `enforce=privileged`; gỡ `enforce`; `audit=baseline`; `enforce-version=v1.22`; khóa PSA lạ; gắn `part-of` cho ns khác; tạo ns privileged; tạo ns không PSA | **từ chối** | 10/10 | 10/10 |
| fu15 (admin = danh tính platform) | đúng 10 thao tác trên | **được phép** | 10/10 | 10/10 |
| fu15 (danh tính app, việc của `namespaces-apps`) | tạo ns đúng profile; gắn lại nhãn như cũ; `enforce-version=v1.31`; nhãn khác (`team`) | được phép | 4/4 | 4/4 |
| fu15 RBAC | `can-i` namespaces: get/create/patch = yes; update/delete = no | đúng | 5/5 | 5/5 |
| **Tổng** | | | **77/77** | **77/77** |

Mọi request trong ca âm và ca FU-15 là dry-run phía server: admission đầy đủ (RBAC, VAP, webhook Kyverno, PSA) mà
không tạo gì.

### Thay đổi `run.sh`

- **Kubeconfig** nằm trong một thư mục tạm riêng, **không bao giờ** trong `OUT_DIR`. Script dừng (BLOCKED) nếu thư mục
  đó nằm trong git work tree, và xóa nó cùng cluster. Ba run đều để lại 0 thư mục kubeconfig và 0 cluster.
- `MODE=test` mặc định; `MODE=full` dùng mặc định của chart.
- Preload `docker save --platform` + `kind load image-archive`.
- Ghi thời gian và tài nguyên theo phase.
- Mục 5 FU-15 (cần `helmfile` và k8s-cluster-infra; `SKIP_FU15=1` để bỏ).
- REUSE: release Kyverno ở trạng thái khác `deployed` thì BLOCKED, không tự gỡ.

## 5. S3 — kiểm lại

| Kiểm | Kết quả | Bằng chứng |
|---|---|---|
| `charts/universal-app/tests/validate.sh` (chart không đổi trong phiên) | 495 PASS, 0 FAIL; 51 kiểm Kyverno offline | `evidence/validate.log` |
| `tests/policy-vap/run.sh dev` và `staging` | TOTAL 110, MISMATCH 0 (mỗi env) | `evidence/policy-vap-*.log` |
| `tests/phase-3.3/bootstrap-vap` (quy trình README, chạy trên bản sao, render dev mới) | 76/76 OK, bằng `results.tsv` cũ (76 OK) | `evidence/phase-3.3-bootstrap-vap-results.tsv` |
| `tests/second-layer/run.sh dev staging` | **87 OK, 2 MISMATCH**, cả hai là `V-P-NS-OWN` (dev, staging). Ca này kỳ vọng Namespace chỉ có `part-of` mà **không PSA** được phép; giờ bị chặn (fail-closed), đúng mục tiêu FU-15. Thư mục test ngoài phạm vi sửa nên **không sửa**. Patch đề xuất `proposals/second-layer-fu15.patch` (ca dương có profile PSA, thêm ca âm "part-of không PSA"), đã chạy trên bản sao: **91 OK, 0 MISMATCH** | `evidence/second-layer.log` |
| Render RBAC/VAP dev/staging so với baseline | chỉ khác như mục 3 | `new-render/`, `baseline-render/` |
| Chuỗi patch | `backup` + `S1` + `S2` = cây hiện tại | `steps/ORDER`, `steps/*.patch` |

## 6. S4 — quét secret

`gitleaks dir --redact` (8.30.1) trên toàn bộ ba repo, gồm `docs/`, `docs/*/evidence` và `.review/`. Quét đầu phiên và
cuối phiên cho cùng kết quả:

| Repo | Phát hiện | Nằm ngoài `.review/` |
|---|---|---|
| k8s-platform | 181, đều `generic-api-key` | 0 |
| k8s-deploy | 0 | 0 |
| k8s-cluster-infra | 0 | 0 |

Phân loại 181 phát hiện (chỉ xem tên khóa, giá trị đã che):
- **178**: annotation `checksum/secret`/`checksum/config` (sha256) trong render và evidence cũ của `.review/`. Không phải
  secret. Hash không salt của giá trị Secret là phát hiện đã biết (`platform.checksumSalt`, NOTES của chart cảnh báo).
- **3**: `API_PIN` trong Secret trả về từ dry-run fixture `vanilla-full` (`.review/fix-deploy-2.1/evidence/*dryrun*/`). Đây
  là giá trị test do phiên fix-deploy-2.1 viết, không phải secret thật. **Không xóa** (đúng yêu cầu).

Quét riêng khóa và kubeconfig:
- 0 file tên `kubeconfig*`, `*.pem`, `*.key`;
- 0 file có `client-key-data` kèm giá trị;
- 0 file có vật liệu khóa sau header PEM.

50 file chứa chuỗi header PEM đều là **văn bản mô tả**: CRD của External Secrets trong snapshot `.review/release-2.0/`,
dạng `-----BEGIN PRIVATE KEY-----\n<private-key>\n...`. Một file là `AUDIT-FINAL.md` nhắc tên trường `client-key-data`.
Bốn kubeconfig của phiên trước đã được chuyển ra scratchpad (AUDIT-FINAL). **Không có gì phải chuyển ra trong phiên này.**

### Đề xuất `.gitignore`

Áp ở repo ngoài `~/Dylan`. Hiện `.review/` không bị ignore; chưa áp vì ngoài phạm vi.

```gitignore
# Bằng chứng review/test: giữ báo cáo, bỏ log thô, render và bản sao repo
**/.review/**/gates/
**/.review/**/render*/
**/.review/**/snapshots*/
**/.review/**/backup*/
**/.review/**/baseline*/
**/.review/**/evidence/**/*.json
**/.review/**/evidence/**/*.log
**/.review/**/evidence/**/*.tsv
**/.review/**/sim/
!**/.review/**/*.md
# Không bao giờ commit thông tin truy cập cluster
**/kubeconfig
**/*.kubeconfig
**/*kubeconfig*.yaml
*.pem
*.key
```

Nếu muốn đơn giản hơn: ignore cả `**/.review/` và chỉ giữ các báo cáo `.md` cần lưu bằng một thư mục `docs/reviews/`.

## 7. Thay đổi đã làm (patch theo bước, `steps/ORDER`)

| Patch | File |
|---|---|
| `S1-k8s-cluster-infra-rbac-vap.patch` | `k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl` (bỏ `update`), `rbac/platform-vap.yaml.gotmpl` (rule nhãn namespace) |
| `S2-k8s-platform-tests-docs.patch` | `tests/policy-admission/{run.sh, README.md, kyverno-test-values.yaml (mới), runnable/01,07,12}`, `docs/DECISIONS.md` (D68, cập nhật trạng thái test trong D67) |

`policy/kyverno/` không đổi trong phiên này. Rollback: `backup/` + `steps/*.patch` theo thứ tự ngược.

## 8. Còn chặn deploy / việc mở

| # | Việc | Loại |
|---|---|---|
| 1 | **platform-rbac + platform-vap mới phải được admin áp** (bootstrap rồi bootstrap-policy) ở từng env. Pipeline không áp được. Áp VAP mới **trước khi** pipeline chạy `namespaces-<repo>` với RBAC mới | thao tác admin |
| 2 | `tests/second-layer`: áp `proposals/second-layer-fu15.patch` (ngoài phạm vi phiên); nếu không, test đó báo 2 MISMATCH | sửa test |
| 3 | Placeholder `CHANGEME-*` dev/staging (base domain, account AWS, CIDR, tên secret); chart chưa publish; tag `v4.2.0` chưa đẩy | như AUDIT-FINAL |
| 4 | Danh tính app vẫn **tạo được Namespace tên bất kỳ** có `part-of` của mình (danh sách hợp lệ nằm ở repo consumer). Đề xuất `consumers.<repo>.namespaces` trong `rbac/<env>.yaml` và VAP kiểm tên khi CREATE | rủi ro Medium, followup |
| 5 | `rbac/prod.yaml` thiếu `tokenRequestRoles`, `kubeSystemBindingSubjects` (MIGRATION §9.11, chờ duyệt) | quyết định prod |
| 6 | Job CI `policy-admission` (đề xuất trong README của test); cần runner có Docker, khoảng 3 phút mỗi lần | CI |
| 7 | FU-12 IngressClass mặc định; kế hoạch thay ingress-nginx | quyết định |
| 8 | `.gitignore` cho `.review/` và evidence thô (mục 6) | vệ sinh repo |
