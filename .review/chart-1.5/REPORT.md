# Báo cáo: universal-app 1.4.1 → 1.5.0 (review chart, 2026-11-27)

## 1. Tóm tắt

- **Version mới: 1.5.0** (`charts/universal-app/Chart.yaml`). Chưa push, chưa publish, không thao tác ghi lên cluster nào.
- Mọi điểm của bản review 1.4.1 đã xử lý (C1–C7), mỗi bước qua đủ cổng kiểm tra: `helm lint --strict`, `tests/validate.sh`
  (1.25/1.30/1.33 + expect_fail), kubeconform `-strict` có nạp schema CRD HTTPRoute/ServiceMonitor (0 schema bị skip),
  diff render với baseline 1.4.1.
- **Không consumer nào bị ảnh hưởng.** 4 render values của k8s-deploy, 79 render fixture, 6 render helmfile: giống
  baseline 1.4.1 từng byte, chỉ khác nhãn `helm.sh/chart: universal-app-1.4.1 → 1.5.0`. Selector labels và tên resource:
  0 khác biệt (`tool.py compare`, 143 file).
- Thay đổi cố ý trên examples: `09` bỏ `shareProcessNamespace` (field nay bị chặn); `17` worker `thumbnails` đổi label
  version 2.1.0 → 0.9.3 (C4).
- **Không làm được commit theo bước**: hook chặn `git init`/`git commit` (cả kho riêng có `GIT_DIR` tách). `kubernetes/`
  vốn không thuộc git repo nào (outer repo `~/Dylan` có 0 file dưới đó, CLAUDE.md cấm commit từ root). Thay thế: patch
  theo bước `steps/C1..C8.patch` + snapshot trước mỗi bước + backup 1.4.1; đã kiểm chuỗi `backup + C1..C8 = cây hiện tại`.
  Lệnh để bạn tự commit ở §5.
- **Lệch quy tắc repo cần bạn biết**: `docs/CHART.md` xếp "schema chặt hơn làm values cũ fail" vào MAJOR (2.0.0). Tôi theo
  chỉ định 1.5.0 và ghi ngoại lệ ở D63 + `docs/CHART.md` (mục SemVer).

| Bước | Trạng thái | Cổng (lần chạy) | validate.sh | Khác biệt render so với bước trước |
|---|---|---|---|---|
| B1 baseline | xong, thay commit bằng backup (D-01) | — | — | — |
| B2 consumers | xong: `consumers.md` | — | — | — |
| B3 render 1.4.1 | xong: `baseline/render/` (143 file) | — | — | — |
| B4 validate 1.4.1 | PASS | `gates/B4-baseline` | 181 PASS / 0 FAIL | 0 |
| B5 quét consumer | 0 consumer bị ảnh hưởng | — | — | — |
| C0 xác minh | xong: `findings.md` | — | — | — |
| C1 extraPodSpec allowlist + hostPath + extraObjects | PASS | lần 1 | 214 / 0 | examples 09 (×3 version K8s) |
| C2 HPA thiếu requests | PASS | lần 2 (lần 1: lỗi trong test, không phải chart) | 229 / 0 | không |
| C3 port Ingress/HTTPRoute | PASS | lần 1 | 246 / 0 | không |
| C4 label version worker | PASS | lần 1 | 253 / 0 | examples 17 (×3) |
| C5 checksumSalt | PASS | lần 1 | 260 / 0 | không |
| C6 PDB + DaemonSet | PASS | lần 1 | 261 / 0 | không |
| C7 preset anti-affinity (tài liệu + test) | PASS | lần 2 (thêm test sau lần 1 cũng PASS) | 264 / 0 | không |
| C8 phát hành 1.5.0 | PASS, version-bump PASS 1.4.1 → 1.5.0 | lần 1 | 264 / 0 | nhãn `helm.sh/chart` ở mọi render có nhãn |

Không bước nào bị revert. Lần 1 của C2 có 1 check FAIL (`HPA allowMissingRequests (worker)`: test thiếu
`workers.w.autoscaling.maxReplicas`, chart đúng), log `gates/C2/validate.log`.

## 2. Kết quả C0 (chi tiết + lệnh: `findings.md`, bằng chứng thô: `evidence/`)

- **HPA và `replicas`**: bật HPA thì `spec.replicas` bị bỏ cho Deployment, StatefulSet và từng worker có HPA riêng;
  worker không HPA giữ `replicas`.
- **Selector**: 304 object có selector trong 143 file render: 0 chứa `app.kubernetes.io/version` hoặc `helm.sh/chart`.
  Selector chỉ gồm `name`, `instance`, `component`.
- **Idempotency**: 18/18 render (default + 17 example) giống byte khi render 2 lần; cả bộ 143 file render lại: `diff -r` rỗng.
- **Phiên bản K8s**: mọi env 1.30.0; sàn thực tế 1.30. Ma trận đề xuất ở followups F3, chưa đổi.
- **Field `extraPodSpec`** (5 đường: shared, deployment, worker, job, cronjob; `probe-extrapodspec.sh`):

| Field | 1.4.1 | 1.5.0 |
|---|---|---|
| nodeName, schedulerName, hostNetwork, hostPID, hostIPC, hostUsers | LỌT | từ chối ("not allowed") |
| serviceAccount (alias) | **LỌT** (lách chặn serviceAccountName) | từ chối, chỉ `serviceAccount.name` / `<workload>.serviceAccountName` |
| runtimeClassName, shareProcessNamespace, preemptionPolicy, ephemeralContainers | LỌT | từ chối |
| overhead, os, resourceClaims, schedulingGates | LỌT | từ chối |
| serviceAccountName, automountServiceAccountToken, priorityClassName, volumes, securityContext, containers, initContainers, nodeSelector, tolerations, affinity, topologySpreadConstraints | từ chối | từ chối, thông báo nêu key thay thế |
| dnsConfig, dnsPolicy, enableServiceLinks, hostAliases, readinessGates, setHostnameAsFQDN | lọt | **cho phép** (allowlist), có test đến manifest |

  1.4.1: 15/26 field lọt ở cả 5 đường. 1.5.0: 26/26 bị từ chối ở cả 5 đường (`evidence/c8-extrapodspec-final.txt`),
  kể cả với `deployment.kind` StatefulSet/DaemonSet và `--skip-schema-validation`.
- **Đường khác đặt field an ninh** (C1 yêu cầu đóng): `hostPath` trong `volumes`/`extraVolumes`/`<workload>.volumes` → nay
  fail; `extraObjects` render Pod/controller có `hostNetwork` → nay fail (Pod, PodTemplate, ReplicationController,
  ReplicaSet, Deployment, StatefulSet, DaemonSet, Job, CronJob, kể cả trong `List` và sau `tpl`). Schema của `deployment`,
  `workers.*`, `jobs.*`, `cronJobs.*` đã là `additionalProperties: false` từ trước. `serviceAccountName`, `podSecurityContext`,
  `priorityClassName`… chỉ còn đường key riêng của chart.

## 3. Consumer bị ảnh hưởng (B5)

**Không có.** Quét 96 file values (fixtures deploy/e2e/discovery, k8s-deploy cả 3 env, examples) và 143 render 1.4.1:

| Kiểm tra | Kết quả |
|---|---|
| field bị chặn ở C1 (`extraPodSpec` ngoài allowlist, nodeName, schedulerName, hostNetwork/PID/IPC, hostPath, Pod trong extraObjects) | 0 consumer. Chỉ `examples/09` dùng `shareProcessNamespace` → đã bỏ khỏi example |
| HPA utilization thiếu request | 0 (8 file có HPA, tất cả có request) |
| PDB với DaemonSet | 0 |
| port Ingress chuỗi số / tên không có trong Service | 0 (mọi port trong values là `http`, khớp Service) |
| `extraObjects` kind chứa pod | 0 (baseline chỉ có Namespace, RoleBinding, ServiceAccount, SecretStore, ExternalSecret, NetworkPolicy) |

Không cần sửa values của consumer nào. Consumer ngoài platform (qua OCI) nếu có: CHANGELOG mục Breaking/Stricter ghi
thông báo lỗi và cách sửa cho từng ràng buộc.

## 4. Diff render với baseline 1.4.1 (`gates/C8/`)

Nguồn: `gates/C8/diff.txt` (diff thô), `gates/C8/diff-normalized-chart-label.txt` (sau khi đổi `universal-app-1.5.0`
về `1.4.1` trong nhãn `helm.sh/chart`), `gates/C8/compare.log` (identity + selector).

| Nhóm | File | Khác biệt | Giải thích |
|---|---|---|---|
| consumers: `k8s-deploy` dev/grafana, dev/orders-api, staging/orders-api, prod/orders-api | 4 | chỉ `helm.sh/chart` | bump version |
| helmfile `k8s-deploy` dev, staging | 2 | chỉ `helm.sh/chart` | bump version |
| helmfile `k8s-cluster-infra` dev, staging (`namespaces-infra`) | 2 | không đổi | release chỉ có `extraObjects` (Namespace, RoleBinding…), không mang nhãn chart; check `extraObjects` mới không chặn kind nào ở đây |
| helmfile `k8s-platform-service` dev, staging | 2 | không đổi (cùng lỗi "no releases found") | `services/<env>/` rỗng ở cả hai version |
| fixtures deploy/e2e/discovery (+ whitelist, overlay e2e) | 76 | chỉ `helm.sh/chart` | bump version |
| fixtures discovery âm: `h-unknown-key`, `p-names/Bad_Name`, `p-names/broken-svc` | 3 | không đổi (cùng thông báo lỗi) | ca lỗi cố ý |
| examples `default`, 01–08, 10–16 × 1.25/1.30/1.33 | 48 | chỉ `helm.sh/chart` | bump version |
| `examples/09-init-sidecars` × 3 | 3 | `helm.sh/chart` + mất `shareProcessNamespace: true` ở Deployment | values của example đổi (D-05) |
| `examples/17-workload-isolation` × 3 | 3 | `helm.sh/chart` + Deployment `demo-thumbnails` `app.kubernetes.io/version: 2.1.0 → 0.9.3` | C4: worker dùng tag riêng `0.9.3` |

Tổng 143 file: 136 khác thô, 7 giống hệt. Sau khi chuẩn hóa nhãn chart chỉ còn 6 file (09 và 17 × 3 version), đúng như
bảng. `compare`: 0 lỗi identity/selector/fileset. Không có khác biệt ngoài dự kiến.

## 5. Kết quả kiểm tra và lệnh bạn tự chạy

| Kiểm tra | Lệnh | Kết quả (C8 = trạng thái cuối) |
|---|---|---|
| lint | `helm lint --strict charts/universal-app` (+ từng example không cần CRD) | PASS (`gates/C8/lint.log`) |
| validate | `cd charts/universal-app && bash tests/validate.sh` | 264 PASS / 0 FAIL, `ALL CHECKS PASSED` (1.4.1: 181) |
| kubeconform + CRD | `bash .review/chart-1.5/kc.sh <render-dir>` (schema `default` + bản sao local HTTPRoute/ServiceMonitor @ `49729e49…` + catalog cùng commit cho CRD khác, không `-ignore-missing-schemas`) | 138 PASS / 0 FAIL / 0 file có schema bị skip; 5 render lỗi cố ý không kiểm |
| version-bump | logic `verify-chart.sh step_version_bump` chạy tay (không có git base ref) | PASS 1.4.1 → 1.5.0; file đóng gói đổi: 13 |
| gói chart | `helm package` vào scratchpad (không publish) | có `CHANGELOG.md`, `templates/NOTES.txt`; không có `examples/`, `tests/` |
| NOTES | render qua bản sao chart tạm (`evidence/c5-notes.txt`) | cảnh báo khi có Secret mà không salt; rỗng khi có salt |

Hook **không** chặn `bash tests/validate.sh` (file chỉ thiếu bit thực thi). Thứ bị chặn và lệnh tương đương để bạn chạy:

```bash
# 1. Cổng kiểm tra đầy đủ của review (lint --strict, validate.sh, render, kubeconform có CRD, compare với baseline):
! cd ~/Dylan/kubernetes/k8s-platform && bash .review/chart-1.5/gate.sh USER-CHECK

# 2. kubeconform của CI (cần mạng) và version-bump (cần repo git có base ref):
! cd ~/Dylan/kubernetes/k8s-platform && RENDER_OUT=.verify/chart/rendered bash charts/universal-app/tests/validate.sh 1.30.0 \
    && VERIFY_NETWORK=1 scripts/verify-chart.sh --only kubeconform
#    VERIFY_BASE_REF=origin/main scripts/verify-chart.sh --only version-bump      # trong clone git của k8s-platform

# 3. Commit theo bước (hook chặn tôi). Trong clone git thật của k8s-platform, từ trạng thái 1.4.1:
git checkout -b chart-1.5/2026-11-27
for s in C1 C2 C3 C4 C5 C6 C7 C8; do
  patch -p1 < ~/Dylan/kubernetes/k8s-platform/.review/chart-1.5/steps/$s.patch && git add -A charts/universal-app docs/CHART.md docs/DECISIONS.md \
    && git commit -m "$s: <tiêu đề ở §8>"
done
#    (bản local ~/Dylan/kubernetes/k8s-platform đã ở trạng thái sau C8: đừng áp patch lên nó lần nữa)

# 4. Render prod qua helmfile (Claude không chạy -e prod, kể cả template):
! cd ~/Dylan/kubernetes/k8s-deploy && APP_CHART=../k8s-platform/charts/universal-app helmfile -e prod template --skip-deps
```

Ghi chú vận hành trong phiên:
- Hook `post-edit-validate.py` báo "YAML parse error" sau mỗi lần sửa template Helm. Đây là báo nhầm (16/16 template của
  1.4.1 cũng fail khi parse bằng `yq`); template được kiểm bằng `helm lint`/`helm template` trong cổng. Followups F9.
- Một lần thử `helm install --dry-run=client` để xem NOTES đã gọi GET `/version` tới context kube mặc định
  (127.0.0.1:56154, connection refused). Không có thao tác ghi, không thử lại; NOTES được kiểm offline bằng cách khác.

## 6. Decision log

| # | Điểm chưa rõ | Chọn | Vì sao (an toàn, tương thích, dễ đảo ngược) |
|---|---|---|---|
| D-01 | B1 yêu cầu commit/branch; hook chặn `git init/commit`, `kubernetes/` không thuộc repo nào, CLAUDE.md cấm commit từ root `~/Dylan` | backup `backup-1.4.1/` + snapshot trước mỗi bước + `steps/<bước>.patch`; không lách hook | không đụng git index của outer repo (đang có ~78 file staged `AD`); patch đảo được bằng `patch -R -p1`; chuỗi patch đã kiểm |
| D-02 | Chỗ đặt `.review/` | `k8s-platform/.review/chart-1.5/` (gốc repo) | ngoài thư mục chart nên không vào gói OCI; không cần sửa `.helmignore` |
| D-03 | Consumer trong `renovate/consumers.json` có URL placeholder | dùng bản local `../k8s-deploy`, `../k8s-cluster-infra`, `../k8s-platform-service`; prod chỉ render offline từng values, không `helmfile -e prod` | chính sách CLAUDE.md |
| D-04 | Tiêu chuẩn kubeconform có CRD | tải 2 schema CRD từ datreeio/CRDs-catalog, đúng commit CI ghim (`CRDS_CATALOG_REF`), lưu local; CRD khác của consumer lấy từ catalog cùng commit | khớp CI, kiểm lặp lại được |
| D-05 | `examples/09` dùng `shareProcessNamespace` (ngoài allowlist đề xuất); không phải consumer | chặn field, bỏ khỏi example | field có ý nghĩa an ninh (container thấy process và `/proc/<pid>/root` của nhau); 0 consumer dùng; muốn mở lại thì làm key riêng (F7) |
| D-06 | `terminationGracePeriodSeconds` có trong allowlist đề xuất nhưng đã có key riêng | không cho vào allowlist; thông báo chỉ `<workload>.terminationGracePeriodSeconds` | đúng yêu cầu "không hai đường set một giá trị" |
| D-07 | `runtimeClassName` (README 1.4.1 còn lấy làm ví dụ) | chặn | yêu cầu liệt kê là field an ninh; 0 consumer; đường mở lại có kiểm soát ở F7 |
| D-08 | "không đặt được qua đường nào khác": `hostPath` trong volume raw, `extraObjects` chứa workload | chặn cả hai | 0 consumer dùng; Kyverno đã chặn hostPath nên chỉ đưa lỗi sớm hơn |
| D-09 | Allowlist kiểm ở đâu | trong template (chạy cả khi `--skip-schema-validation`), schema giữ `type: object` + mô tả | lỗi schema không nêu được key thay thế như yêu cầu |
| D-10 | C2: HPA không có metric nào | coi như 80% CPU (mặc định của `autoscaling/v2`) → cũng cần request CPU | đúng hành vi Kubernetes |
| D-11 | C2: chỉ container `app` hay cả sidecar | chỉ `app` (đúng phạm vi C2) | mở rộng sang sidecar là chặt hơn nữa, cần B5 riêng (F5) |
| D-12 | C3: port Ingress trỏ Service khác | chỉ kiểm định dạng; khớp `service.ports` chỉ khi backend là Service của chart | không biết port của Service ngoài release |
| D-13 | C3: số không có trong Service | cũng fail (không chỉ tên) | backend tới port không tồn tại là lỗi cùng loại; 0 consumer bị ảnh hưởng |
| D-14 | C3: giới hạn tên port | DNS-1035 + tối đa 15 ký tự | yêu cầu ghi DNS-1035; 15 là giới hạn tên port của Kubernetes và của `service.ports[].name` |
| D-15 | C4: phạm vi label version | chỉ worker (Deployment + Service/HPA/PDB của worker); Job/CronJob/main giữ tag chung | đúng yêu cầu; phần còn lại ở F6 |
| D-16 | C5: tên và ràng buộc khóa | `platform.checksumSalt`, string, `minLength: 16`, không mặc định, `values.yaml` có `platform: {}` | khóa mới nên `minLength` không phá ai; salt quá ngắn không có tác dụng |
| D-17 | C5: áp salt cho `checksum/config` | không | ConfigMap không bí mật; giữ hash cũ để không rollout |
| D-18 | CHANGELOG chưa có | tạo `charts/universal-app/CHANGELOG.md` (được đóng gói) | người dùng chart qua OCI đọc được |
| D-19 | 1.5.0 trái quy tắc SemVer MAJOR của `docs/CHART.md` | theo chỉ định 1.5.0, ghi D63 + ngoại lệ trong `docs/CHART.md` | quyết định của người dùng; bằng chứng 0 consumer bị ảnh hưởng |
| D-20 | Có sửa `docs/CHART.md` phần lỗi thời (1.3.0, 14 example) không | sửa các dòng đó cho đúng hiện trạng (đã kiểm `environments/*.yaml`) | đang ở trong file được phép sửa |

## 7. Followups ngoài phạm vi chart (`followups.md`)

- F1 Kyverno chặn `nodeName`/`schedulerName`/`hostUsers: false` ở namespace app (có snippet CEL theo đúng policy hiện có);
  `ephemeralContainers` chặn bằng RBAC.
- F2 salt SOPS theo env: helmfile hiện chỉ cho `secrets.yaml` chứa `secret`; đề xuất `environments/<env>.secrets.yaml`.
  **Bật salt = một lần rollout cho mọi app có `secret.enabled`.**
- F3 ma trận K8s: 1.30/1.31/1.33 (+1.34), giữ 1.25 tới khi nâng `kubeVersion` (MAJOR).
- F4 schema CRD offline trong `validate.sh`. F5 request của sidecar cho HPA. F6 label version cho Job/CronJob/main.
- F7 key riêng nếu thật cần `runtimeClassName`/`shareProcessNamespace`. F8 CRD có pod template, privileged trong sidecar.
- F9 hook báo nhầm template Helm; hook chặn commit. F10 publish + Renovate; prod 1.3.0 → 1.5.0 gộp cả 1.4.0.

## 8. Thứ tự đọc thay đổi để review

| Thứ tự | Patch | Tiêu đề commit đề xuất | File |
|---|---|---|---|
| 1 | `steps/C1.patch` | `C1: make extraPodSpec an allowlist, refuse hostPath volumes and pod-bearing extraObjects` | `_helpers.tpl` (`checkExtraPodSpec`, check hostPath), `extra-objects.yaml`, `values.yaml`, schema (mô tả), `examples/09`, `tests/validate.sh` |
| 2 | `steps/C2.patch` | `C2: fail an HPA utilization target without the matching request; add allowMissingRequests` | `hpa.yaml`, `_helpers.tpl` (`deploymentTargets`), schema, `values.yaml`, test (sửa toggle HPA cũ) |
| 3 | `steps/C3.patch` | `C3: render digit-string ports as numbers and check Ingress/HTTPRoute ports against the Service` | `ingress.yaml`, `httproute.yaml`, schema, test |
| 4 | `steps/C4.patch` | `C4: label a worker with its own image tag as app.kubernetes.io/version` | `_helpers.tpl`, `service.yaml`, `hpa.yaml`, `pdb.yaml`, test |
| 5 | `steps/C5.patch` | `C5: add platform.checksumSalt for checksum/secret and a NOTES warning` | `_helpers.tpl`, `NOTES.txt` (mới), schema, `values.yaml`, test |
| 6 | `steps/C6.patch` | `C6: fail a PodDisruptionBudget on a DaemonSet` | `pdb.yaml`, `values.yaml`, test |
| 7 | `steps/C7.patch` | `C7: document and test the podAntiAffinityPreset whole-block rule` | `README.md`, `values.yaml`, test |
| 8 | `steps/C8.patch` | `C8: release universal-app 1.5.0` | `Chart.yaml`, `CHANGELOG.md` (mới), `README.md`, `docs/CHART.md`, `docs/DECISIONS.md` (D63) |

Nên đọc kỹ nhất: C1 (`_helpers.tpl` + `extra-objects.yaml`, thay đổi an ninh) và C2 (`hpa.yaml`). C8 chủ yếu là tài liệu.

## Tệp trong `.review/chart-1.5/`

`REPORT.md` (file này), `findings.md` (C0), `consumers.md` (B2/B5), `followups.md`, `steps/` (patch), `snapshots/before-C*/`,
`backup-1.4.1/` (chart + docs gốc), `baseline/` (render + validate + kubeconform 1.4.1), `gates/<bước>/` (log từng cổng),
`evidence/` (C0, probe, NOTES), `crd-schemas/`, công cụ: `render.sh`, `kc.sh`, `gate.sh`, `tool.py`, `probe-extrapodspec.sh`.
