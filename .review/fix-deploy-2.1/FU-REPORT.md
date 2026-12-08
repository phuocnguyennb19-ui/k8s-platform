# FU-REPORT — đóng FU-2 và FU-9 cho chart universal-app 2.1.0 (2026-12-01)

Chart **không bị sửa**. Mọi lệnh ghi chỉ nhắm `kp-p31-disposable` (UID `a8fb5dd3-6db6-4dec-8ab9-dbd01d16b644`), mỗi lệnh
đều qua `uid-check.sh` trước. Không dùng git, không publish, không giải mã SOPS, không render `-e prod`, không apply
platform-rbac. Decision log: `DECISIONS.md` DL-27 … DL-36.

## 1. Tóm tắt

| Hạng mục | Kết quả |
|---|---|
| K1 Kyverno offline (kyverno CLI 1.20.0, 7 policy của `policy/kyverno/`) | 45 file. **0 vi phạm do chart.** 52 fail, tất cả từ `require-resources-and-probes`, tất cả do values: example của chart (22 × 2 phiên bản) và fixture R2 (7). Values thật dev/staging của k8s-deploy: 0 fail |
| K2 cài thêm trên disposable | Kyverno 1.20.0 (chart chính thức 3.10.0) cùng 7 policy giữ nguyên (Deny) và 1 PolicyException giới hạn phạm vi; 5 VAP chuyển sang Deny; ingress-nginx 4.15.1 theo values dev, có IngressClass `nginx` mặc định |
| K3 vòng đời 7 release với hàng rào đầy đủ | PASS 7/7. `f3-ga` bị chart từ chối như mong đợi. Phải dùng **bản sửa trên cluster** của `disallow-node-pinning`, xem phát hiện P-1 |
| K3 dry-run mọi object và pod template | 37/37 được nhận, 0 field bị bỏ, 0 warning. Values thật dev/staging: không bị Kyverno hay VAP từ chối (12 từ chối chỉ do `CHANGEME-*` hoặc thiếu CRD, giống R3) |
| K3 Ingress | Class `nginx` được gán tự động, controller cấp địa chỉ `192.168.49.2`; curl qua controller với Host header → HTTP 200 (podinfo), Host lạ → 404 |
| K3 ca âm | Cả 4 bị từ chối: pod privileged (PSA), Deployment privileged (Kyverno), image `latest` (Kyverno), Service NodePort (VAP Deny) |
| **FU-2** | **Đóng cho chart**: chart chạy được sau Kyverno và VAP Deny. Mở FU mới cho **policy của platform** (P-1, P-2) |
| **FU-9** | **Đóng cho chart**: Ingress không khai báo class nhận class mặc định và đi được qua controller. Còn một quyết định cấu hình dev: P-3 |

**Phát hiện quan trọng nhất (P-1):** policy `disallow-node-pinning` của repo, nếu chạy ở admission trên cluster, **chặn mọi
workload của app**, kể cả object hoàn toàn hợp lệ. Lý do có hai:
- API server tự điền `schedulerName: default-scheduler` trước khi gọi webhook.
- Pod đã được lên lịch luôn có `nodeName`, nên mọi Pod UPDATE bị chặn; Job vì thế không bao giờ Complete.

Ở CI policy này vẫn đúng, vì manifest render offline chưa qua bước defaulting.

## 2. K1 — Kyverno offline

### Cách chạy

- `kyverno` 1.20.0 (Homebrew), đáp ứng yêu cầu ≥ 1.20 trong `ci/templates/validate.yml`.
- Lệnh, giống step `policy:<env>` của `scripts/validate-repo.sh`:
  `kyverno apply policy/kyverno --resource <file> -p --output-format json`, mỗi file một lần
  (script `k1/run.py`, report JSON ở `k1/out/`). Kết quả đầy đủ ở `evidence/k1/results.txt`.
- k8s-deploy không có ngoại lệ nào (`policies/cluster-scoped-allowlist.yaml`: `allow: []`), nên không có `--exception`.

Input (`k1/render/`) gồm 45 file:

| Nhóm | Số file | Render |
|---|---|---|
| Example của chart (`examples/*.yaml`) | 17 × 2 | `--kube-version 1.30.0` và `1.37.3`; 14/16 thêm `--api-versions` của Gateway API và monitoring như `tests/validate.sh` |
| Fixture `.review/fix-deploy-2.1/fixtures/` | 8 | 1.30.0 (`f3-ga`: 1.37.0, vì 1.30 bị chart từ chối) |
| k8s-deploy dev và staging (`helmfile -e dev/staging -l group=apps template`, chart local) | 2 | kubeVersion của env |
| Negative control (`k1/negative-control.yaml`) | 1 | Mỗi object vi phạm đúng một policy |

### Kết quả

| Nhóm | pass | fail |
|---|---|---|
| example 1.30.0 | 174 | 22 |
| example 1.37.3 | 174 | 22 |
| fixture | 69 | 7 |
| k8s-deploy dev + staging | 53 | **0** |
| negative control | 22 | 8, đúng mỗi policy ít nhất một fail (latest và thiếu tag cùng bị `require-pinned-images` bắt) |

Mọi fail trên render chart đều là `require-resources-and-probes`. Tôi kiểm từng container của từng object
(`evidence/k1/results.txt` và bảng container trong log phiên):

| Object | Thiếu | Nguồn |
|---|---|---|
| example 03, 07, 08, 09 (`app`, sidecar `metrics-proxy`), 10, 11, 12, 14, 15, 17 (`demo`) | `resources` | values của example |
| example 01, 04, 05 (`billing`, `email`), 17 (`thumbnails`) | `readinessProbe` của container `app` (Deployment) | values của example |
| example 06 (2 CronJob), 07 (3 Job), 16, 17 (Job `migrate`) | `resources` của Job/CronJob | values của example: Job/CronJob **không kế thừa** `deployment.resources` |
| fixture vanilla-min, sts, job, cronjob, worker (+ `worker-bg`), f3-ga (Job) | `resources`, có chỗ thiếu thêm `readinessProbe` | values fixture R2 (do tôi viết) |

**Không có vi phạm nào do chart sinh ra.** Chart không tự thêm container nào thiếu resources. `resources` và
`readinessProbe` là key riêng của từng workload (`definitions.worker/job/cronJob` trong schema). Chúng cố ý không nằm
trong danh sách kế thừa ở đầu `values.yaml`, nên mỗi worker, job và cronJob phải tự khai báo.

### `require-pinned-images`: policy đòi gì

Policy chấp nhận image khi **có digest** (`@`) **hoặc** đoạn cuối của đường dẫn có tag **và** tag khác `latest`. Policy
**không** bắt buộc digest. Hệ quả cho cách viết values của app:

- `image.tag` là bắt buộc nếu không có digest. Chart cũng tự fail: `image registry.k8s.io/pause needs a tag or a digest`.
- `image.tag: latest` không bị chart chặn (chart render `…:latest`), nhưng bị policy chặn: ở CI (K1) và ở admission (K3, ca âm 2).
- Tag thay đổi được như `stable` hay `1` vẫn lọt qua policy. Chỉ digest mới cố định được image.
- **Digest chỉ bắt buộc ở prod**, và lớp bắt buộc là helmfile của k8s-deploy, không phải Kyverno:
  `environments/prod.yaml images.requireDigest: true` (đọc file, không render prod). Khi đó:
  - mọi app phải có `image.digest`;
  - worker/job/cronJob nào tự đổi `image.repository` hay `image.tag` phải có digest riêng;
  - mọi `extraContainers`, `extraInitContainers`, sidecar và initContainer phải viết `<repo>@sha256:…`.

  Dev và staging không bắt buộc digest.
- Có cả tag lẫn digest thì chart render `repo@sha256:…` (bỏ tag), vẫn hợp lệ với policy.
- Giới hạn nhỏ của policy: chỉ so `endsWith(':latest')`, nên tag `LATEST` (chữ hoa, hợp lệ với OCI) lọt qua.

### Rule phụ thuộc thông tin admission, không kiểm offline được (đã kiểm ở K3)

| # | Vấn đề | Policy | Kết quả K3 |
|---|---|---|---|
| A-1 | Defaulting của API server (`schedulerName: default-scheduler`) chỉ có ở admission | `disallow-node-pinning` | **Lỗi P-1**: mọi workload bị chặn |
| A-2 | Pod UPDATE (controller gỡ finalizer, đổi label): Pod đã lên lịch có `nodeName` | `disallow-node-pinning` | **Lỗi P-1**: Job treo, helm timeout |
| A-3 | Pod và ReplicaSet do controller tạo không có trong manifest render | 4 policy match `pods`/`replicasets` | PASS: rollout, sts, ds, job, cronjob đều tạo Pod được |
| A-4 | Đường UPDATE (helm upgrade: sync lần 2, đổi ConfigMap) | cả 7 | PASS |
| A-5 | Phạm vi: policy không có `namespaceSelector`, nên trên cluster áp cho mọi namespace, kể cả hạ tầng | cả 7 | ingress-nginx dev fail 9 check (P-2), cần PolicyException |
| A-6 | Object cấp cluster: trên cluster không biết object đó đến từ release nào | `disallow-cluster-scoped`, `disallow-admin-bindings` | Không thay được bằng admission; ranh giới thật ở cluster là RBAC + VAP `kp-boundary-*` (ADR, `docs/DECISIONS.md`) |
| A-7 | Background scan của Kyverno đánh giá lại object đang chạy | `disallow-node-pinning` | Sinh event `PolicyViolation` cho mọi Pod đã lên lịch (P-1) |
| A-8 | `namespaceObject` (nhãn namespace) chỉ có ở admission | PolicyException phạm vi (K2) | Offline mọi thứ bị skip (39 skip); live: đúng phạm vi (K3 scope check) |

## 3. K2 — đã cài gì trên kp-p31-disposable

Trạng thái trước K2: `evidence/k2/inventory-before-k2.log`. Sau K2: `evidence/k2/inventory-after-k2.log`. Mọi lệnh và
output: `evidence/k2/install.log`.

| # | Object | Nguồn / cấu hình | Ghi chú |
|---|---|---|---|
| 1 | Namespace `ingress-nginx` (`part-of=k8s-cluster-infra`, PSA enforce baseline, warn/audit restricted, annotation keep) | `k2/namespace-ingress-nginx.yaml`, đúng nhãn namespaces-infra dev sinh ra | |
| 2 | Release `ingress-nginx` (chart `ingress-nginx/ingress-nginx` **4.15.1**, ns `ingress-nginx`, rev 2) | `k8s-cluster-infra/clusters/dev/infra/ingress-nginx/values.yaml` + `k2/ingress-nginx-overrides.yaml` | Lệch dev, DL-29: `ingressClassResource.default: true`, `serviceMonitor.enabled: false`, `publishService.enabled: false`, không nạp `provider-aws.yaml`. Rev 1 `failed` vì `--wait` chờ EXTERNAL-IP của Service LoadBalancer (minikube không có LB); rev 2 cùng values, không `--wait` |
| 3 | Do release 2 tạo: IngressClass `nginx` (default), ValidatingWebhookConfiguration `ingress-nginx-admission`, ClusterRole/Binding, Service LoadBalancer (`<pending>`) | | gỡ cùng release |
| 4 | Release `kyverno` (chart `kyverno/kyverno` **3.10.0**, app v1.20.0, ns `kyverno`, tạo namespace) | `k2/kyverno-values.yaml`: mặc định của chart, chỉ bật `features.policyExceptions` (namespace `kyverno`) | k8s-cluster-infra không cài Kyverno nên dùng chart chính thức. Tạo 20 CRD `*.kyverno.io` + 2 CRD `wgpolicyk8s.io`, 7 ValidatingWebhookConfiguration và 3 MutatingWebhookConfiguration `kyverno-*` |
| 5 | 7 ValidatingPolicy từ `k8s-platform/policy/kyverno/*.yaml` | **không sửa**, `validationActions: [Deny]`: đúng chế độ repo quy định (`docs/DECISIONS.md`: policy Kyverno không có bản Audit theo env) | Riêng `disallow-node-pinning` sau đó bị **thay bằng bản sửa** `k3/disallow-node-pinning.admission-fix.yaml` (P-1, DL-33) |
| 6 | PolicyException `kyverno/platform-scope-consumer-namespaces` | `k2/policy-exception-scope.yaml` | Miễn mọi object **không** nằm trong namespace consumer (`part-of` ∈ {k8s-deploy, k8s-platform-service}), để phạm vi trên cluster bằng phạm vi CI (DL-30) |
| 7 | 5 VAP binding chuyển `[Warn, Audit]` → `[Deny]` | apply nguyên bản render dev `r2/platform-vap-dev.rendered.yaml` | generation của policy không đổi, typeChecking 0 warning |

Không cài: platform-rbac, CRD của Prometheus, Gateway API hay ESO, cert-manager. **Bộ VAP staging không cài thêm**, vì
render staging giống hệt dev (mục 6).

Hai policy (`disallow-admin-bindings`, `disallow-cluster-scoped`) báo `RBACPermissionsGranted=False`: reports controller
không có quyền list rolebindings hoặc `*/*`. Điều này chỉ ảnh hưởng background report, không ảnh hưởng admission
(`WebhookConfigured=True`). Tôi không cấp thêm RBAC wildcard.

## 4. K3 — kiểm lại trên disposable với hàng rào đầy đủ

### 4.1 Với policy nguyên bản của repo: mọi workload bị chặn

- **Scope check** (`k3/scope-check*.yaml`, dry-run, `evidence/k3/scope-check-split.log`):
  - Cùng một Deployment không có resources: ở `kp-test` bị từ chối, ở `ingress-nginx` được nhận. Phạm vi của
    exception đúng.
  - Ở `kp-test`, `disallow-node-pinning` cũng fail, dù object không đặt `nodeName` hay `schedulerName`. Object trả về
    cho thấy API server đã thêm `schedulerName=default-scheduler`.
- **Dry-run object đang chạy của R2** với policy nguyên bản (`evidence/k3/dryrun-r2-manifests-original-policy.txt`):
  - 16/16 request workload/pod bị từ chối, **tất cả** có `disallow-node-pinning`, kể cả vanilla-full và ds vốn hợp lệ.
  - 5 fixture có thêm `require-resources-and-probes`, đúng như K1 dự đoán.

### 4.2 Vòng đời 7 release (bản sửa node-pinning trên cluster, fixture hợp lệ)

- Fixture K3 (`k3/fixtures/`) là bản sao của fixture R2, chỉ thêm `resources` cho mọi container và `readinessProbe` cho
  vanilla-min và `worker-bg` (`diff -r fixtures k3/fixtures`). Offline: 8/8 file 0 fail
  (`evidence/k3/fixtures-kyverno-offline.txt`).
- `fixtures/` giữ nguyên, nên 2 cluster kind không lệch so với values của chúng. Helmfile chọn thư mục qua
  `KP_FIXTURES` (DL-32).
- Trước K3, 7 release R2 được `helmfile destroy` để bắt đầu sạch (`evidence/k3/destroy-r2-releases.log`). Lý do: Ingress
  vanilla-full tạo ở R2 vẫn `class=''` sau khi đã có IngressClass mặc định, vì admission chỉ gán class lúc **tạo**
  (`evidence/k3/vanilla-full-ingress-before-k3.txt`).

| Release | sync | Ready / PVC / IngressClass / Job | diff sau sync + drift | sync lần 2 | ConfigMap rollout | uninstall → sync lại | cuối |
|---|---|---|---|---|---|---|---|
| vanilla-min | PASS | PASS | PASS | PASS | N/A | PASS | PASS |
| vanilla-full | PASS | PASS (class `nginx` cả 4 lần kiểm) | PASS | PASS | PASS | PASS (giữ PVC theo thiết kế) | PASS |
| sts | PASS | PASS | PASS | PASS | PASS | PASS (giữ PVC) | PASS |
| ds | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| job | PASS (lần 2) | PASS (Complete) | PASS | PASS | N/A | PASS | PASS |
| cronjob | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| worker | PASS | PASS | PASS | PASS | PASS | PASS | PASS |
| f3-ga | **bị chart từ chối (mong đợi)**: `trafficDistribution: PreferClose needs Kubernetes >= 1.33.0` | — | — | — | — | — | không cài |

Log: `evidence/deploy/disposable-k3/<release>/`; dòng thô có tiền tố `disposable-k3` trong `evidence/deploy/results.tsv`.

**job lần 1 FAIL** (`evidence/deploy/disposable-k3/job.try1/`): helm báo `context deadline exceeded`, rồi atomic gỡ
release. Pod chạy xong trong 3 giây, nhưng kube-controller-manager không gỡ được finalizer theo dõi Job
(`evidence/k3/job-finalizer-denied.log`):

```
E1201 06:47:29 job_controller.go:1336] removing tracking finalizer: admission webhook "vpol.validate.kyverno.svc-fail"
denied the request: Policy disallow-node-pinning failed: Pod/job-once-6b8p9: nodeName/schedulerName không được đặt ...
```

Bản sửa trên cluster vì vậy giới hạn rule cho Pod ở `CREATE`. Chạy lại: job PASS mọi bước.

### 4.3 Dry-run admission với hàng rào đầy đủ

| Input | Kết quả | Bằng chứng |
|---|---|---|
| 7 release K3: mọi object và 8 pod template (gửi dưới dạng Pod) vào `kp-test` | 37/37 được nhận, 0 field bị bỏ, 0 warning | `evidence/k3/admission-dryrun.txt` |
| Values thật k8s-deploy dev/staging vào `kp-test` | 23 được nhận (gồm 5 pod template, Job hook `orders-api-migrate`), 0 warning. 12 bị từ chối chỉ do `CHANGEME-*` (Ingress host, CIDR NetworkPolicy) và thiếu CRD (ServiceMonitor, ExternalSecret, SecretStore) | `evidence/k3/real-values-dryrun.txt` |

### 4.4 Ingress của vanilla-full (FU-9)

Bằng chứng: `evidence/k3/ingress-curl.log` và `checks.log`.

- `spec.ingressClassName: nginx`, do admission gán từ IngressClass mặc định; values không khai báo class.
- `status.loadBalancer.ingress[0].ip: 192.168.49.2`, là IP node, vì `publishService` tắt (DL-29). Service
  LoadBalancer vẫn `<pending>`.
- Gọi qua controller bằng port-forward tới `svc/ingress-nginx-controller`:
  - `curl -H 'Host: vanilla-full.localtest.me' http://127.0.0.1:18031/` → **HTTP 200**, podinfo 6.9.2.
  - `/env` cho `BIG_NUMBER=10485760`, `CACHE_BYTES=2097152`, `PIN=12345678`, `RATIO=0.25`, `FEATURE_ON=true` (F1 đúng
    qua controller).
  - Host lạ → HTTP 404 (default backend).
- Request đi qua NetworkPolicy của vanilla-full, chỉ cho ingress từ namespace `ingress-nginx` port 9898. Calico thực thi
  NetworkPolicy, nên đây cũng là kiểm chứng NetworkPolicy của chart.

### 4.5 Ca âm (dry-run phía server, `evidence/k3/negative-cases.log`)

| Ca | File | Bị chặn bởi | Thông báo |
|---|---|---|---|
| 1a Pod privileged | `k3/negative/1a-pod-privileged.yaml` | PSA enforce restricted (chạy trước webhook) | `violates PodSecurity "restricted:v1.30": privileged (container "app" must not set securityContext.privileged=true), ...` |
| 1b Deployment privileged (hợp lệ ở mọi điểm khác) | `1b-deployment-privileged.yaml` | Kyverno `disallow-privileged-pods` (PSA chỉ cảnh báo trên template) | `Policy disallow-privileged-pods failed: Deployment/neg-privileged-deploy: container privileged hoặc allowPrivilegeEscalation` |
| 2 Image `busybox:latest` (hợp lệ ở mọi điểm khác) | `2-deployment-latest.yaml` | Kyverno `require-pinned-images` | `image phải có tag cụ thể (không latest) hoặc digest` |
| 3 Service NodePort | `3-service-nodeport.yaml` | VAP `kp-service-exposure` (Deny) | `Service kp-test/neg-nodeport has type NodePort; application namespaces allow only ClusterIP ...` |

Policy không đòi digest, nên ca "không digest" không áp dụng (mục 2).

## 5. Phát hiện

### 5.1 Do chart: không có vi phạm. Ghi lại để cân nhắc (không sửa)

| # | Phát hiện | Đề xuất |
|---|---|---|
| C-1 | Example của chart không đạt policy platform: 22 object mỗi phiên bản thiếu `resources` hoặc `readinessProbe`. Người viết values thường bắt đầu bằng cách chép example | Thêm `resources` và `readinessProbe` vào example (03–17, Job/CronJob/worker riêng), và thêm vào `tests/validate.sh` một bước `kyverno apply policy/kyverno` trên example |
| C-2 | Chart render `image.tag: latest` không báo lỗi, dù comment trong `values.yaml` ghi "Never `latest` in production"; chỉ Kyverno chặn | Tùy chọn: chart fail khi tag là `latest` (không phân biệt hoa thường), đồng nhất với policy |
| C-3 | `resources` không kế thừa sang `workers`, `jobs` và `cronJobs`, nên mỗi workload phải khai báo lại; dễ quên với Job hook như `migrate` (example 16, 17) | Ghi rõ trong README/`values.yaml` ở chỗ nói về kế thừa, hoặc cân nhắc cho kế thừa `resources` |

### 5.2 Do values (không phải lỗi chart)

- Fixture R2 (do tôi viết): 5 release thiếu `resources` hoặc `readinessProbe`. Đã sửa trong bản sao `k3/fixtures/`.
- Values thật dev/staging: 0 vi phạm Kyverno hay VAP. Vẫn còn placeholder `CHANGEME-*` (FU-6 cũ).

### 5.3 Do policy và cấu hình platform (ngoài chart)

| # | Mức | Phát hiện | Bằng chứng | Đề xuất |
|---|---|---|---|---|
| P-1 | **Cao, nếu đưa policy lên cluster** | `disallow-node-pinning` sai ở admission. (a) API server điền `schedulerName: default-scheduler`, nên mọi Deployment/StatefulSet/DaemonSet/Job/CronJob/Pod bị chặn. (b) Rule match Pod `UPDATE`, mà Pod đã lên lịch có `nodeName`, nên controller không gỡ được finalizer và Job treo. (c) Background scan báo `PolicyViolation` cho mọi Pod đang chạy. Ở CI không lộ ra vì manifest chưa qua defaulting | `evidence/k3/scope-check-split.log`, `dryrun-r2-manifests-original-policy.txt`, `job-finalizer-denied.log`, event `PolicyViolation` | Sửa `policy/kyverno/disallow-node-pinning.yaml` như `k3/disallow-node-pinning.admission-fix.yaml`: cho phép `schedulerName == 'default-scheduler'` (hoặc vắng); Pod chỉ kiểm ở `CREATE`; cân nhắc `spec.evaluation.background.enabled: false` cho policy này. Bản sửa vẫn bắt `nodeName` (negative control K1) |
| P-2 | Trung bình | 7 policy không có phạm vi namespace. Cài lên cluster nguyên trạng thì chặn cả hạ tầng: ingress-nginx dev fail 9 check (ClusterRole, IngressClass, webhook, resources của controller và Job hook), cert-manager và monitoring nhiều khả năng tương tự (giả thuyết, chưa kiểm) | `evidence/k2/ingress-nginx-kyverno-offline.txt` | Nếu định chạy Kyverno ở admission: thêm `matchConstraints.namespaceSelector` (part-of consumer) vào policy, hoặc ship PolicyException như `k2/policy-exception-scope.yaml`. Nếu chỉ dùng ở CI: ghi rõ "CI-only, không cài lên cluster" trong `policy/kyverno` |
| P-3 | Quyết định | Dev đặt `ingressClassResource.default: false`. Ingress không khai báo `className` sẽ **không có class** và controller bỏ qua. Ngoài ra Ingress tạo trước khi có class mặc định không được gán lại | `clusters/dev/infra/ingress-nginx/values.yaml`, `evidence/k3/vanilla-full-ingress-before-k3.txt` | Chọn một: bật class mặc định ở dev/staging/prod, hoặc bắt buộc `ingress.className` trong values app (schema/helmfile). orders-api hiện có khai báo `className` |
| P-4 | Thấp | `helm install --wait` của ingress-nginx treo trên cluster không có LB provider (rev 1 `failed`) | `evidence/k2/install.log` | Chỉ ảnh hưởng cluster test, không ảnh hưởng EKS (có NLB). Ghi vào hướng dẫn cluster test |
| P-5 | Thấp | `require-pinned-images` chỉ chặn đúng chuỗi `:latest`; `:LATEST` lọt qua | đọc policy | So không phân biệt hoa thường |

## 6. Khác biệt VAP giữa các env

| So sánh | Cách làm | Kết quả |
|---|---|---|
| dev ↔ staging | `helmfile -e dev/staging --selector tier=bootstrap-policy template` (k8s-cluster-infra, chart local); so JSON chuẩn hóa | **Giống hệt** (5 VAP và 5 binding), nên không cài thêm bộ staging. File: `r2/platform-vap-dev.rendered.yaml`, `k2/platform-vap-staging.rendered.yaml` |
| dev/staging ↔ prod | **Không render prod.** Template dùng chung (`rbac/platform-vap.yaml.gotmpl`); so input của nó: `diff rbac/dev.yaml rbac/prod.yaml`, `diff namespaces/dev.yaml namespaces/prod.yaml` | `namespaces/*` giống nhau. `rbac/prod.yaml` khác ở hai khóa: (1) thiếu `clusterInfra.tokenRequestRoles`, nên VAP `kp-boundary-k8s-cluster-infra` prod chặn ClusterRole `external-secrets-controller` có `serviceaccounts/token`, và cài/nâng ESO prod sẽ fail; (2) thiếu `clusterInfra.kubeSystemBindingSubjects`, nên mọi RoleBinding kube-system của infra bị chặn và cert-manager prod fail ở 2 RoleBinding leader-election. Khác biệt khác chỉ là comment (header prod còn ghi VAP nằm trong platform-rbac, đã cũ) |

Cả hai khóa đã được ghi là **đang chờ duyệt** trong `docs/MIGRATION.md` §9.11, `docs/AUDIT-2026-11-25.md` và
`docs/phase-3.3/PART-2A-REMEDIATION-PREFLIGHT.md`, với patch đề xuất ở
`audit/remediation/wave-2/prod-proposals/prod-preexisting-rbac-9.11.patch`. Phần VAP áp cho app (`kp-pod-security`,
`kp-service-exposure`, `kp-boundary-k8s-deploy`) có cùng input ở cả ba env (`consumers`, `externalServices` giống nhau),
nên cùng nội dung. Việc này chưa được kiểm bằng render prod, vì render prod do người dùng tự chạy.

## 7. Trạng thái FU

| FU | Trạng thái | Lý do |
|---|---|---|
| FU-2 (Kyverno runtime + VAP Deny) | **ĐÓNG cho chart** | Với Kyverno 1.20 cùng 7 policy, PSA restricted và 5 VAP Deny, 7 release chạy hết vòng đời và 37/37 request admission được nhận. Hàng rào chặn đúng 4 ca âm. Điều kiện: dùng bản sửa `disallow-node-pinning` (P-1). Phần còn lại là việc của platform: **FU-10** (sửa P-1) và **FU-11** (quyết định phạm vi khi chạy policy trên cluster, P-2) |
| FU-9 (Ingress + IngressClass mặc định) | **ĐÓNG cho chart** | Class được gán, controller cấp địa chỉ, request qua controller trả 200 |
| FU-12 mới | MỞ | Quyết định P-3 cho dev/staging/prod |
| FU-13 mới | MỞ | Đề xuất C-1 … C-3 cho chart (cần phiên sửa chart riêng; phiên này không sửa chart) |

## 8. Kiểm chứng cuối

- `final-state.sh` (`evidence/final-state.log`): UID khớp trên cả 3 cluster. Mọi release (kind-130: 7, kind-latest: 8,
  disposable: 7) có `diff rc=0`, `three-way rc=0`, drift 0.
- `evidence/uid-checks.log`: 228 lần OK, 0 lần STOP.
- Chart, `docs/CHART.md` và `policy/` của k8s-platform không có file nào mới hơn cổng E-final; `verify-chain.sh` → `CHAIN OK`.
- Inventory sau phiên: `evidence/k3/inventory-after-fu.log`.
- CronJob chạy thật dưới hàng rào (bản sửa node-pinning): Job `cronjob-tick-29935140` lúc 07:00:03 **Complete 1/1** sau
  5 giây (`evidence/k3/cronjob-tick.log`). Job do controller tạo cũng gỡ được finalizer.

## 9. Lệnh bạn cần tự chạy

Không có lệnh bắt buộc. Dọn môi trường: `TESTING-GUIDE.md` mục 4 (đã cập nhật với mọi thứ K2 cài).
