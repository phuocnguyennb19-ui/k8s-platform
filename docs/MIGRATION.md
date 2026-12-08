# Migration: 2 repo → 4 repo (platform 4.1.0)

Quyết định: D61 (docs/DECISIONS.md). Kế hoạch gốc: báo cáo Phase 0–1 (2026-11-19/20). Tài liệu này ghi **trạng thái thật**
của từng bước, bằng chứng kiểm tra và cách rollback. Mục nào chưa kiểm được ghi rõ.

## 1. Bốn repo và ranh giới

| Repo | Sở hữu | Không được |
|---|---|---|
| `k8s-platform` | chart `universal-app`, CI templates (`ci/templates/`), scripts dùng chung, provider adapter (`providers/`), policy Kyverno (`policy/kyverno/`), Renovate preset | deploy dữ liệu của repo khác |
| `k8s-cluster-infra` | `clusters/<env>/infra/` (cert-manager, external-dns, ESO, ingress-nginx, kube-prometheus-stack), namespace hạ tầng (`namespaces/<env>.yaml`), release `namespaces-infra` | app, shared service |
| `k8s-deploy` | `deploy/<env>/<app>/`, whitelist, release `namespaces-apps` | object cấp cluster (trừ Namespace của chính nó), namespace hạ tầng/service |
| `k8s-platform-service` | `services/<env>/<svc>/`, namespace khai trong `policies/namespaces.yaml` (owned), release `namespaces-services` | như k8s-deploy |

Ranh giới được kiểm ở 3 lớp:

1. **Helmfile** của từng repo fail ngay khi parse nếu namespace không thuộc repo. Danh sách nằm trong `policies/namespaces.yaml` và `namespaces/<env>.yaml`.
2. **Kyverno** chạy trên manifest đã render (`scripts/validate-repo.sh` gọi `policy/kyverno/`).
3. **RBAC/IAM** riêng cho từng repo (bước 6b). **Bước này chưa làm, cần duyệt.** Chừng nào chưa có nó, lớp 1–2 chỉ là kiểm tra trong CI, chưa phải ranh giới bảo mật thật.

Thứ tự deploy giữa các repo: `k8s-cluster-infra` trước (CRD, controller), sau đó `k8s-platform-service` và `k8s-deploy`.
`scripts/helmfile-deploy.sh` từ chối apply repo consumer khi cluster thiếu API trong `apiVersions` của env.

## 2. Trạng thái từng bước

| # | Bước | Trạng thái | Ghi chú |
|---|---|---|---|
| 0 | git init + snapshot | **Chưa làm** | Commit do người dùng làm (không commit thay). Cả `kubernetes/` vẫn untracked trong `~/Dylan` |
| 1 | k8s-cluster-infra | **Xong (file + render + deploy test một phần)** | Infra copy nguyên trạng; render 5 release giống từng byte baseline |
| 2 | CI templates + provider + scripts | **Xong (file), chưa chạy trên GitLab** | `ci/templates/{validate,security-scan,deploy-helmfile,chart-release}.yml`, `providers/aws/`, `scripts/{validate-repo,helmfile-deploy}.sh` |
| 3 | Chart → GitLab OCI registry | **File xong, CHƯA phát hành** | `release-chart.sh` + `chart-release.yml`; phát hành = push tag `universal-app-v1.3.0` (người dùng quyết định) |
| 4 | k8s-deploy | **Xong (file + render)** | Render app giống từng byte baseline; 24/24 case discovery dev/staging PASS |
| 5 | k8s-platform-service | **Xong (scaffold + logic)** | Chưa có service thật; env rỗng hợp lệ; logic test trên fixture tạm |
| 6 | Security scan + Kyverno | **Xong (file + chạy local)** | `step_policy` bash của `verify.sh` vẫn còn cho đường 4.x tới bước 9 |
| 6b | IAM/RBAC riêng từng repo | **Kubernetes RBAC: xong (file + test runtime trên cluster generic). Cloud IAM: chưa làm — cần duyệt** | §7. `k8s-cluster-infra/rbac/` (release `platform-rbac`); IAM role `gitlab-<repo>-{plan,apply}-<env>` + EKS access entry → group `kp:<repo>:{plan,apply}` vẫn phải tạo (Terraform, ngoài repo) |
| 7 | Ma trận tương thích / provider | **Generic: integration tested. AWS: designed, chưa validate** | §7, `providers/README.md` |
| 8 | Tài liệu | Xong (file này, README 4 repo, D61) | |
| 9 | v5.0.0: gỡ đường 4.x | **Chưa làm — cần duyệt riêng** | Gỡ `clusters/`, `helmfile.yaml.gotmpl`, `ci/k8s-deploy.gitlab-ci.yml`, `ci-helmfile.sh`, `verify.sh` (phần data), `e2e.sh`, `schemas/`, `policy/cluster-scoped-allowlist.yaml`, `renovate/k8s-deploy.json`, fixtures discovery/deploy |

Đường 4.x vẫn chạy được trong suốt thời gian chuyển: `k8s-platform/helmfile.yaml.gotmpl` + `clusters/` không bị sửa.
VERSION 4.0.0 → 4.1.0 (thêm, không phá): `ci/k8s-deploy.gitlab-ci.yml` PLATFORM_REF theo VERSION.

## 3. Thay đổi hành vi so với 4.0.0

- Release `namespaces` (một release cho mọi namespace) được tách thành ba: `namespaces-infra`, `namespaces-apps` và `namespaces-services`, đều nằm ở `kube-system`. Nhãn `app.kubernetes.io/part-of` của namespace hạ tầng đổi từ `k8s-deploy` thành `k8s-cluster-infra`.
- Release app không còn `needs` vào hạ tầng, vì hai bên nằm ở hai pipeline khác nhau. Điều kiện thay thế là kiểm tra `apiVersions` trước khi apply.
- App hoặc service dùng namespace hệ thống, namespace hạ tầng, hoặc namespace thuộc repo khác sẽ bị chặn (trước đây chỉ chặn khi trùng tên release hạ tầng).
- Tên `namespaces*` được dành riêng, không đặt cho app/service.
- `appChart` chuyển từ ECR sang GitLab OCI (`oci://<registry>/<group>/k8s-platform/charts/universal-app`). Version pin đổi 1.0.0 → 1.3.0; chưa từng có bản nào được phát hành.
- Bước validate trong CI không còn cần credential cloud: chart kéo bằng `CI_JOB_TOKEN`.

## 4. Bằng chứng kiểm tra (2026-11-20, máy local)

| Kiểm tra | Kết quả | Lệnh / ghi chú |
|---|---|---|
| Baseline 4.x dev/staging | 270/263 object | `helmfile -e <env> template` (APP_CHART local) trong k8s-platform |
| cluster-infra render vs baseline (dev, staging) | **PASS**: 5/5 release giống từng byte; `namespaces-infra` khác đúng như dự kiến (bỏ 2 ns app, đổi part-of) | `helmfile -e <env> -l name=<r> template` + `cmp` |
| k8s-deploy render vs baseline (dev, staging) | **PASS**: grafana, orders-api giống từng byte | như trên |
| Discovery fixtures a–q với helmfile mới (dev/staging) | **PASS 24/24** | f/g là case cấu hình platform 4.x, không áp dụng; case p/staging đổi lỗi thành "namespace 'cert-manager' không thuộc k8s-deploy" |
| Ca âm cluster-infra (ns không sở hữu, ns hệ thống, thư mục cũ, version latest, key lạ) | **PASS 5/5** | bản copy trong scratchpad |
| Ca âm platform-service (ns cấm, ns chưa owned, thiếu version, key lạ, secret plaintext) + ca dương (chart ngoài + universal-app) | **PASS 6/6** | bản copy trong scratchpad; chart ngoài `bitnamicharts/valkey` 6.3.17 chỉ dùng làm fixture |
| Kyverno 1.20 (ValidatingPolicy) | **PASS**: manifest dev 22 pass/0 fail; manifest xấu 4/4 policy bắt được | `kyverno apply policy/kyverno --resource …` |
| shellcheck 0.11 (script mới/đổi) | **PASS** | `helmfile-deploy.sh validate-repo.sh release-chart.sh aws-oidc.sh providers/aws/provider.sh` |
| yamllint (ci/yamllint.yaml) | **PASS** cluster-infra, k8s-deploy (0 lỗi) | |
| Renovate regex | **PASS**: khớp đúng appChart (9 file), chart infra, image app, tag platform | kiểm bằng Python trên file thật (không chạy Renovate) |
| kubeconform 0.8 (K8s 1.30.0, CRDs catalog pin) | **PASS**: infra dev/staging 221 valid/0 invalid (31 CRD skip); deploy dev 18/0, staging 11/0 | render theo từng release (`--output-dir-template`) |
| Kyverno trên render | **PASS**: deploy dev 22/0, staging 14/0; infra (chỉ require-pinned-images) 18/0; release `namespaces-*` chỉ có Namespace/NetworkPolicy | |
| gitleaks 8.30 (`gitleaks dir`, 4 repo) | **PASS**: no leaks found | CI dùng `gitleaks git` (lịch sử), chưa có git |
| trivy config 0.74 (HIGH/CRITICAL) | deploy dev **PASS 0**; infra dev **64 findings** (KSV-0041 manage secrets ×28, KSV-0118 ×12, KSV-0114 webhooks ×8, KSV-0056 ×8, node-exporter hostPID/hostNetwork ×4, …) | Đều là RBAC/quyền host mà controller upstream cần; infra để `iac_allow_failure: true` cho tới khi triage |
| `-e prod` (list/template) | **BLOCKED** | hook devops-guard từ chối lệnh có `-e prod` trong phiên này |
| `scripts/validate-repo.sh`, `scripts/helmfile-deploy.sh` (chạy nguyên script) | **BLOCKED** | hook chặn script có tên lệnh tính lúc runtime; từng bước đã chạy bằng lệnh tường minh |
| SOPS encrypt/decrypt theo `.sops.yaml` mới | **NOT TESTED** | lệnh test với age key tạm bị từ chối quyền |
| GitLab CI (lint, chạy pipeline, inputs) | **NOT TESTED** | không có instance GitLab; mới kiểm parse YAML |
| Phát hành chart, cosign, SBOM | **NOT TESTED** | chưa phát hành (cần quyết định) |

## 5. Deploy test (cluster local thay cho Dev)

Cluster Dev thật chưa có (`CHANGEME-kube-context-dev`). Test chạy trên **minikube profile riêng `k8s-mig-dev`**:
Kubernetes v1.30.14, server `https://127.0.0.1:53935`, tạo mới cho test, MetalLB cấp IP LoadBalancer. Các cluster local đã có
(docker-desktop, minikube, platform-local) không bị đụng tới. Chart `universal-app` lấy local (`APP_CHART`), vì chưa phát hành.

Kết quả: mục 5 của báo cáo phiên (cập nhật bên dưới khi test xong).

| Bước | Kết quả |
|---|---|
| `namespaces-infra` (k8s-cluster-infra) | **PASS**: deployed rev 1; 5 namespace có nhãn `part-of=k8s-cluster-infra` và mức PSS đúng |
| `namespaces-apps` (k8s-deploy) | **PASS**: deployed rev 1; namespace `grafana`, `orders` |
| k8s-platform-service env rỗng | **PASS**: apply rc=0, không release nào |
| Hạ tầng còn lại + app | Đang chờ: cần Secret `grafana-admin` (tạo Secret bị hook chặn với Claude, người dùng tạo) |

## 6. Rollback

- **Toàn bộ migration** (chưa có gì trên cluster thật): giữ k8s-deploy ở pipeline cũ, nghĩa là khôi phục `.gitlab-ci.yml` về:
  ```yaml
  include:
    - project: CHANGEME-gitlab-group/k8s-platform
      ref: v4.0.0
      file: ci/k8s-deploy.gitlab-ci.yml
  ```
  Đường 4.x (k8s-platform `helmfile.yaml.gotmpl` + `clusters/`) không bị sửa và vẫn render như trước.
- **Chart:** consumer pin version cụ thể; bản phát hành lỗi thì phát hành bản patch, không bao giờ ghi đè (`release-chart.sh push` từ chối version đã có).
- **Namespace trên cluster đã chạy 4.x:** KHÔNG apply `namespaces-*` lên cluster đã có release `namespaces`, vì Helm sẽ báo lỗi ownership. Việc chuyển Namespace sang release mới làm theo kế hoạch riêng, cần duyệt. Không tự động sửa annotation `meta.helm.sh/*`. Các Namespace có `helm.sh/resource-policy: keep`, nên xóa release cũ không xóa namespace.
- **Cluster test:** `minikube delete -p k8s-mig-dev` xóa toàn bộ cluster test (do người dùng quyết định).

## 7. Bổ sung 2026-11-20 (chiều): tách provider + RBAC thật (bước 6b, 7)

Mục tiêu: core chỉ dùng Kubernetes API chuẩn; mọi thứ của cloud nằm trong lớp provider. AWS là một provider, không phải phụ thuộc.

### 7.1 File đã đổi và lý do

| Repo | File | Thay đổi | Lý do |
|---|---|---|---|
| k8s-platform | `providers/generic/provider.sh` (mới) | Adapter generic: kubeconfig (GitLab agent / File variable / kubeconfig local); CI kiểm `kubectl auth whoami` = `EXPECTED_K8S_USERNAME_{PLAN,APPLY}` | Deploy không cần AWS |
| k8s-platform | `providers/aws/provider.sh` | `clusterName` bắt buộc trong adapter aws | `clusterName` không còn bắt buộc ở core |
| k8s-platform | `scripts/helmfile-deploy.sh` | Provider đọc từ `environments/<env>.yaml` (`PROVIDER` chỉ xác nhận, không đổi được); `clusterName` tùy chọn; apply release `group=namespaces` trước; diff bỏ qua release có namespace chưa tồn tại; sau apply kiểm rollout từng Deployment/StatefulSet/DaemonSet của release; release hỏng → `helm rollback` về revision trước (không uninstall), job FAIL | Không PASS chỉ vì exit 0; danh tính least-privilege không đọc được namespace chưa tồn tại (phát hiện khi test, §7.3) |
| k8s-platform | `scripts/validate-repo.sh` | `namespaces-*` được có RoleBinding, chỉ tới `kp-app-writer`/`kp-app-reader` | RoleBinding của repo trong namespace của nó |
| k8s-platform | `ci/templates/deploy-helmfile.yml` | Input `provider` mặc định `""` (env file quyết định); input role/account mặc định `""`; thêm `<env>_k8s_username_{plan,apply}` | Repo provider generic không phải khai input AWS |
| k8s-cluster-infra | `clusters/<env>/infra/ingress-nginx/values.yaml` → `provider-aws.yaml` (mới) | Annotation NLB chuyển sang overlay provider | Core values không chứa AWS |
| k8s-cluster-infra | `clusters/<env>/infra/external-dns/release.yaml` | `providers: [aws]` | Values là Route53; env provider khác không render external-dns |
| k8s-cluster-infra | `helmfile.yaml.gotmpl` | Key `provider` bắt buộc; nạp `provider-<provider>.yaml`; release.yaml có `providers`; release mới `platform-rbac` | Lớp provider + RBAC |
| k8s-cluster-infra | `rbac/{dev,staging,prod}.yaml`, `rbac/platform-rbac.yaml.gotmpl` (mới) | ClusterRole `kp-read`, `kp-app-writer`, `kp-app-reader`, `kp-namespace-writer`, `kp-rolebinding-writer`; binding theo repo; ValidatingAdmissionPolicy `kp-boundary-<repo>` | Ranh giới thật trên cluster (bước 6b) |
| 3 repo dữ liệu | `schemas/environment.yaml`, `environments/<env>.yaml` | `provider: aws` (giữ hành vi cũ); consumer thêm `rbac.{applyGroup,planGroup}` | Provider khai báo tường minh |
| k8s-deploy, k8s-platform-service | `helmfile.yaml.gotmpl` | `namespaces-*` tạo RoleBinding `kp-deployer-{apply,plan}` trong từng namespace của repo | Quyền theo namespace sở hữu |

Không đổi (kiểm bằng `diff -rq` với bản sao lưu đầu phiên): `k8s-platform/helmfile.yaml.gotmpl`, `k8s-platform/clusters/`,
`ci/k8s-deploy.gitlab-ci.yml`, `scripts/ci-helmfile.sh`. Bản sao lưu nằm trong scratchpad của phiên (tạm thời).

### 7.2 Mô hình RBAC

| Danh tính (group) | Quyền |
|---|---|
| `kp:k8s-cluster-infra:apply` | `cluster-admin` — **ngoại lệ cần duyệt** (CRD, webhook, ClusterRole của chart upstream) |
| `kp:k8s-cluster-infra:plan` | `view` + đọc Secret ở namespace hạ tầng và releaseHome |
| `kp:<consumer>:apply` | cluster: `kp-read` (không Secret), tạo/sửa Namespace (không xóa), NetworkPolicy, RoleBinding (chỉ bind `kp-app-writer`/`kp-app-reader`); trong namespace của repo: `kp-app-writer`; releaseHome: Secret lưu release. **VAP `kp-boundary-<repo>`**: mọi lệnh ghi chỉ hợp lệ trong namespace có nhãn `app.kubernetes.io/part-of=<repo>`; Namespace phải mang nhãn đó trước và sau; ở releaseHome chỉ Secret `sh.helm.release.v1.<namespacesRelease>.*` |
| `kp:<consumer>:plan` | cluster: `kp-read`; trong namespace của repo và releaseHome: đọc Secret |
| k8s-platform (validate, security-scan, chart-release) | Không có quyền Kubernetes. chart-release ghi registry bằng job token trên tag được bảo vệ |

Ánh xạ danh tính → group là việc của provider: generic = OIDC groups / ServiceAccount; aws = EKS access entry (`kubernetesGroups`).
Yêu cầu cluster: Kubernetes ≥ 1.30 (ValidatingAdmissionPolicy GA).

### 7.3 Bằng chứng (2026-11-20, máy local)

Cluster test generic: minikube profile **`kp-generic-test`** (tạo mới cho test), Kubernetes v1.30.14, CNI **Calico** (enforce
NetworkPolicy), server `https://127.0.0.1:59985`. Dữ liệu: bản sao 4 repo trong scratchpad, `environments/dev.yaml` đổi thành
`provider: generic`, `kubeContext: kp-generic-test`, bỏ `clusterName`; dùng app/service test thay app thật (orders-api có registry
placeholder nên không deploy). Danh tính CI giả lập bằng kubeconfig impersonation (`as`/`as-groups`), nên mọi lệnh helm/kubectl
của script chạy với đúng quyền của group.

| Kiểm tra | Kết quả | Lệnh / ghi chú |
|---|---|---|
| Render infra aws (dev, staging) sau khi tách provider | **PASS**: giống từng byte bản render trước khi đổi (252 object) | `helmfile -e <env> template` + `cmp` |
| validate-repo.sh dev+staging (3 repo dữ liệu) | **PASS** (yamllint, sops, schema, template, kubeconform, Kyverno; placeholder WARN) | infra 283 object, deploy dev 22 / staging 13, service env rỗng 0 |
| prod (render/validate) | **BLOCKED** | hook từ chối `-e prod` |
| shellcheck -x (script đổi/mới) | **PASS** | `helmfile-deploy.sh validate-repo.sh release-chart.sh providers/*/provider.sh` |
| gitleaks dir (4 repo) | **PASS**: no leaks found | |
| trivy config `platform-rbac` (HIGH/CRITICAL) | **5 finding, chấp nhận có lý do**: KSV-0041 (Secret) ×2, KSV-0056 (Service/Ingress/NetworkPolicy) ×3 | Quyền vốn có của role deploy; chỉ bind trong namespace sở hữu + VAP. KSV-0046 (`*`) đã sửa |
| kubeconform `platform-rbac` | **PASS** 31/31 | K8s 1.30.0 |
| Infra apply, provider generic | **PASS**: `namespaces-infra`, `platform-rbac`, `ingress-nginx` deployed + healthy; external-dns không render | `helmfile-deploy.sh dev apply`. kube-prometheus-stack, cert-manager, ESO **NOT TESTED** trên generic (tắt trong bản sao: tài nguyên + Secret `grafana-admin`) |
| `kubectl auth can-i` theo danh tính | **PASS**: 25/25 đúng thiết kế | vd consumer apply: tạo CRD/ClusterRole/ClusterRoleBinding = no, xóa Namespace = no, bind cluster-admin = no |
| VAP (server dry-run, consumer apply) | **PASS** 8/8 | Chặn: Namespace không nhãn, RoleBinding ở ns hạ tầng, đổi nhãn ns hạ tầng, Secret lạ ở kube-system, Secret release của repo khác. Cho phép: ns có nhãn đúng, Secret release của mình, `auth whoami` |
| platform-service apply bằng danh tính least-privilege | **PASS**: 4/4 release deployed + healthy | diff lần đầu báo 3 release "new (namespace chưa có)" |
| PVC (StorageClass `standard`, RWO) | **PASS**: Bound, ghi được `/data` | reclaimPolicy `Delete` (StorageClass minikube) |
| Pod Security `restricted` | **PASS**: pod privileged bị từ chối | |
| DNS nội bộ + ngoài | **PASS** | |
| NetworkPolicy (Calico) | **PASS**: client được phép → 200; client không được phép → timeout; egress internet và API server → timeout (default-deny) | |
| Rollback 1: image hỏng, `atomic` | **PASS**: Helm tự rollback về revision 1, job FAIL | |
| Rollback 2: tắt `wait/atomic`, workload không ready | **PASS**: script thấy UNHEALTHY → `helm rollback` về revision trước, job FAIL | |
| Chart: `release-chart.sh verify` / `package` | **PASS** (tag lệch version → FAIL đúng) | |
| Chart: push / pull / template / deploy từ OCI | **PASS trên registry local** (`registry:2.8.3`, 127.0.0.1:5001, `--plain-http`): bản pull giống từng byte bản push; deploy svc-web từ OCI bằng danh tính CI → HTTP 200 | GitLab OCI thật **BLOCKED** (không có instance; phát hành tag do người dùng quyết định). `release-chart.sh push` không có `--plain-http` (đúng với GitLab TLS) nên bước push dùng lệnh helm tường minh |
| k8s-deploy apply bằng danh tính least-privilege | **FAIL → đã sửa, chưa chạy lại trên k8s-deploy** | Lần 1: helm-diff đọc release trong namespace chưa tồn tại → forbidden (sửa: apply `group=namespaces` trước). Lần 2: Helm tạo NetworkPolicy trước RoleBinding → forbidden (sửa: `kp-namespace-writer` có NetworkPolicy). Rollback `atomic` của lần 2 chạy với quyền cũ nên release `namespaces-apps` kẹt ở `uninstalling` trên `kp-generic-test`. Cùng bản sửa đã PASS với k8s-platform-service (logic giống hệt) |
| AWS provider (EKS auth, IRSA/Pod Identity, EBS CSI, AWS LB, Secrets Manager, ECR) | **NOT TESTED** | Không có tài khoản AWS/EKS |
| SOPS encrypt/decrypt, GitLab CI thật | **NOT TESTED** | như §4 |

### 7.4 Rủi ro còn lại

- **R-RBAC-1**: release `namespaces-*` lưu ở `kube-system`, nên group apply/plan của repo consumer đọc được MỌI Secret trong
  `kube-system` (RBAC không giới hạn đọc theo tên; VAP chỉ chặn ghi). Đề xuất: đổi `releaseHome` sang namespace riêng của từng repo
  (cần quyết định; chưa đổi vì đây là hành vi của D61).
- **R-RBAC-2**: apply của `k8s-cluster-infra` = `cluster-admin` (ngoại lệ cần duyệt).
- **R-RBAC-3**: ranh giới phụ thuộc VAP. Cluster < 1.30 hoặc VAP bị gỡ → repo consumer ghi được vào mọi namespace mà nó tạo được
  RoleBinding. `platform-rbac` phải deploy trước repo consumer.
- `helmDefaults.atomic` cộng danh tính thiếu quyền xóa có thể làm release kẹt `uninstalling`; khôi phục cần uninstall release (T6, người dùng quyết định).
- Grafana có 2 bản (kube-prometheus-stack ở `monitoring` mọi env + app `grafana` ở dev): hai workload khác nhau, không trùng owner
  hay namespace, nhưng trùng chức năng. Cần quyết định (§7.6).
- Prometheus dev/staging không có PV (emptyDir, retention 3d); prod có PVC 100Gi dùng StorageClass mặc định của cluster. Grafana của
  kube-prometheus-stack không có PV.
- trivy infra: 64 finding (§4) chưa triage.

### 7.5 Rollback phần bổ sung này

- File: khôi phục từ Git sau khi người dùng commit (hiện chưa có Git). Hành vi aws giữ nguyên: render aws giống từng byte trước khi đổi.
- Cluster: `platform-rbac` là release riêng → `helm rollback platform-rbac <rev>`. Gỡ hẳn release này là T6 và làm mất VAP, tức mất ranh giới.
- CI: repo consumer quay về `ref: v4.0.0` như §6. Template 4.1.0 vẫn nhận input cũ (role ARN) như trước.

### 7.6 Việc cần người dùng quyết định

1. Grafana: giữ trong monitoring stack (đề xuất) và gỡ `deploy/dev/grafana`, hay ngược lại.
2. `releaseHome` riêng cho từng repo (R-RBAC-1).
3. Duyệt ngoại lệ `cluster-admin` cho `k8s-cluster-infra` (R-RBAC-2), và IAM/access entry thật cho AWS.
4. Dọn tài nguyên test: release kẹt `namespaces-apps` trên `kp-generic-test`, profile minikube `kp-generic-test`, container registry `kp-oci-test`.
5. Phát hành `universal-app-v1.3.0` lên GitLab OCI thật.

> §7.4 R-RBAC-1 và R-RBAC-2 đã được xử lý ở §8 (releaseHome riêng, infra không còn cluster-admin). §7.2 (mô hình RBAC) được thay bằng §8.2.

## 8. Security hardening (2026-11-20, phiên 3)

### 8.1 File đã đổi và lý do

| Repo | File | Thay đổi | Lý do |
|---|---|---|---|
| 3 repo dữ liệu | `policies/namespaces.yaml` | `releaseHome`: `helmfile-infra` / `helmfile-apps` / `helmfile-platform-services` (trước: `kube-system`). Consumer: `forbidden.platform-bootstrap` = 3 releaseHome | R-RBAC-1: consumer không còn quyền gì ở `kube-system`; không repo nào deploy vào releaseHome |
| k8s-cluster-infra | `rbac/{dev,staging,prod}.yaml` | `releaseHome`/`namespacesRelease` từng repo; `clusterInfra.clusterObjects` (95 object cấp cluster: 85 từ template + 10 CRD `monitoring.coreos.com` trong `crds/` của kube-prometheus-stack 93.2.0) và `kubeSystemObjects` (9) | Allowlist cho danh tính infra |
| k8s-cluster-infra | `rbac/platform-rbac.yaml.gotmpl` | Viết lại: releaseHome (Namespace + default-deny + Role riêng), `kp-infra-writer`, `kp-infra-cluster`, Role `kp-infra-kube-system`, bỏ binding cluster-admin, 4 VAP (`kp-boundary-{k8s-cluster-infra,k8s-deploy,k8s-platform-service}`, `kp-pod-security`) | R-RBAC-2, P0-3 |
| k8s-cluster-infra | `helmfile.yaml.gotmpl` | `platform-rbac` thành tier `bootstrap` (lưu ở `kube-system`); `namespaces-infra` lưu ở `helmfile-infra`, nhóm `namespaces`, tạo RoleBinding của danh tính infra trong từng namespace hạ tầng; fail khi namespace hạ tầng trùng releaseHome hoặc hai repo dùng chung releaseHome | |
| k8s-platform | `scripts/helmfile-deploy.sh` | Mode `bootstrap` (chỉ chạy tay, CI từ chối); `diff`/`apply` luôn kèm selector `tier!=bootstrap` | Pipeline thường không bao giờ đụng release bootstrap |
| k8s-platform | `scripts/validate-repo.sh` | Bước `infra-allowlist:<env>`: object cấp cluster / kube-system của chart hạ tầng phải có trong `rbac/<env>.yaml`; `namespaces-*` được RoleBinding tới `kp-infra-writer` | Chart upgrade thêm object mới → FAIL trong CI, không phải lúc deploy |

Cập nhật 2026-11-25 (Phase 3.3 Part 2a, chưa áp lên cluster nào): 4 VAP chuyển sang release `platform-vap` (tier `bootstrap-policy`,
`rbac/platform-vap.yaml.gotmpl`, `helmfile-deploy.sh <env> bootstrap-policy`), thêm rule cho F-2A-1/F-2A-2; pipeline dùng selector
`tier!=bootstrap,tier!=bootstrap-policy`. Cluster đã có VAP trong `platform-rbac` cần migration: `docs/phase-3.3/PART-2A-REMEDIATION-PREFLIGHT.md` §8.

Render AWS của 5 component hạ tầng (dev, staging) vẫn **giống từng byte** bản sao lưu đầu phiên (`cmp`, 247 object).
Thay đổi render chỉ nằm ở `namespaces-*` (thêm RoleBinding) và `platform-rbac`, đúng như yêu cầu P0.

### 8.2 Mô hình danh tính và RBAC (thay §7.2)

| Danh tính | Dùng khi | Quyền |
|---|---|---|
| **bootstrap** | Cài lần đầu, đổi RBAC/VAP/allowlist, thêm releaseHome. Chạy tay: `helmfile-deploy.sh <env> bootstrap` với kubeconfig admin của cluster; CI từ chối mode này | admin của cluster (kubeadm `admin.conf`, người tạo EKS, ...). Không phải group CI, không có binding nào trong repo |
| `kp:k8s-cluster-infra:apply` | Pipeline hạ tầng | cluster: `kp-read`, `kp-infra-cluster` (namespace tạo/sửa, KHÔNG xóa; CRD tạo + sửa theo tên; ClusterRole/ClusterRoleBinding/webhook/IngressClass tạo + sửa/xóa/bind theo tên; `escalate` trên ClusterRole); kube-system: `kp-infra-kube-system` (5 Service + 2 Role + 2 RoleBinding theo tên); namespace hạ tầng: `kp-infra-writer`; `helmfile-infra`: `kp-release-home`. VAP `kp-boundary-k8s-cluster-infra` |
| `kp:k8s-cluster-infra:plan` | diff hạ tầng | `kp-read`; đọc Secret ở namespace hạ tầng + `helmfile-infra` |
| `kp:<consumer>:apply` | Pipeline app/service | cluster: `kp-read`, `kp-namespace-writer`, `kp-rolebinding-writer`; namespace của repo: `kp-app-writer`; releaseHome của repo: `kp-release-home`. VAP `kp-boundary-<repo>`, `kp-pod-security` |
| `kp:<consumer>:plan` | diff app/service | `kp-read`; đọc Secret ở namespace của repo + releaseHome của repo |

> **Cập nhật §9.1**: ngoại lệ dưới đây ở dạng ban đầu có lỗ hổng thật (A4–A6: tự cấp duyệt CSR, tự bind vào role controller);
> đã thêm hardening, nhưng khuyến nghị không chấp nhận A. Đoạn sau giữ lại làm lịch sử.

**Ngoại lệ cần duyệt (E-RBAC-1)**: danh tính infra có `escalate` trên `clusterroles` (không giới hạn tên) và trên `roles`
(kube-system, namespace hạ tầng). Lý do: ClusterRole của controller upstream (ESO, cert-manager, prometheus-operator) cấp quyền mà
danh tính deploy không được có (Secret toàn cluster, webhook, CSR); RBAC **bỏ qua `resourceNames` khi kiểm escalation lúc create**
(đã kiểm 2026-11-20: tạo ClusterRole tên trong allowlist bị từ chối "attempting to grant RBAC permissions not currently held").
Biện pháp giảm thiểu: VAP chỉ cho tên trong `clusterObjects`/`kubeSystemObjects`, cấm rule có `*` hoặc escalate/bind/impersonate;
`bind` giới hạn theo tên (không bind được `cluster-admin`/`admin`); không có `impersonate`, không xóa Namespace/CRD.
Rủi ro còn lại: ai chiếm được danh tính infra có thể sửa ClusterRole của chart (không wildcard) và chạy pod bằng ServiceAccount của
controller trong namespace hạ tầng → mạnh ngang controller mạnh nhất (vd ESO đọc Secret toàn cluster). Đây là bản chất của việc
deploy controller; danh tính này phải được bảo vệ như tài sản hạ tầng (protected branch, approval, runner riêng).
Owner: Platform/Security. Review: trước khi lên prod, và mỗi lần nâng version chart hạ tầng.

### 8.3 Thứ tự cài một cluster mới (không vòng phụ thuộc)

1. **bootstrap** (admin, tay): `platform-rbac` → 3 releaseHome, ClusterRole, binding, 4 VAP.
2. Pipeline hạ tầng, pha 1 (`group=namespaces`): `namespaces-infra` → namespace hạ tầng + RoleBinding.
3. Tiền điều kiện ngoài pipeline: Secret `grafana-admin` trong `monitoring` (ExternalSecret/Terraform/admin).
   **Phát hiện**: mọi component có ServiceMonitor cần CRD của kube-prometheus-stack, mà kube-prometheus-stack cần Secret này →
   lần cài đầu không thể tự tạo Secret bằng ESO trong cùng pipeline. Phải tạo trước (bootstrap) hoặc tách thành release riêng sau ESO.
4. Pipeline hạ tầng, pha 2: các component còn lại.
5. Pipeline consumer (`k8s-platform-service`, `k8s-deploy`).

### 8.4 Bằng chứng (cluster sạch `kp-generic-clean`)

Cluster test mới, sạch: minikube profile **`kp-generic-clean`**, Kubernetes v1.30.14, Calico, server `https://127.0.0.1:49337`.
`kp-generic-test` được **stop** (không xóa; vẫn còn trạng thái + release kẹt làm bằng chứng §7). Dữ liệu: bản sao 4 repo trong
scratchpad, `provider: generic`. Danh tính CI giả lập bằng kubeconfig impersonation (`as`/`as-groups`), không dùng admin cho bước pipeline.

| Kiểm tra | Kết quả | Lệnh / ghi chú |
|---|---|---|
| validate-repo.sh dev+staging, 3 repo dữ liệu | **PASS** (infra 305 object, `infra-allowlist` PASS; deploy 22/13; service 0) | prod **BLOCKED** (hook) |
| Render AWS 5 component vs sao lưu | **PASS**: giống từng byte (dev, staging) | `cmp` |
| shellcheck -x script đổi | **PASS** | |
| bootstrap (admin) | **PASS**: `platform-rbac` deployed; 3 releaseHome có trước mọi pipeline; 4 VAP binding `[Deny]` | `helmfile-deploy.sh dev bootstrap` |
| Ma trận đọc Secret: 6 danh tính × 7 phạm vi | **PASS 42/42**: `get`/`list secrets -n kube-system` = **no** cho cả 6; mỗi danh tính chỉ đọc releaseHome của mình (+ namespace sở hữu); không chéo repo; không `-A` | `kubectl auth can-i` (quyền tổng hợp từ mọi RoleBinding/ClusterRoleBinding) |
| Danh tính infra: phải bị từ chối | **PASS 16/16**: `* *`, impersonate users/groups, escalate/bind `cluster-admin`, bind `admin`, xóa namespace/CRD, deployment ở `helmfile-apps`, Secret ở `default`, tạo node/PV/StorageClass/VAP, xóa VAP binding, sửa `kp-app-writer` | `kubectl auth can-i`; `auth can-i --list` 148 dòng (lưu trong scratchpad) |
| Danh tính infra: phải được phép | **PASS 8/8** sau sửa (CRD, ClusterRole của chart, deployment ở `monitoring`, Service kube-system theo tên, webhook theo tên) | Lần đầu FAIL: thiếu 10 CRD trong `crds/` → bổ sung allowlist |
| Admission thật (server dry-run): infra 15, consumer 14, pod-security 8 | **PASS 37/37** | Lần đầu FAIL 1: CEL `request.namespace` không tồn tại với request cấp cluster → `no such key` → sửa bằng biến `ns` (lỗi này trước đó làm consumer bị từ chối ĐÚNG nhưng do tình cờ) |
| CRD dependency (k8s-deploy cần `monitoring.coreos.com/v1`, chưa có) | **PASS**: dừng trước khi ghi | `error: cluster ... lacks monitoring.coreos.com/v1` |
| k8s-deploy diff + apply, danh tính `kp:k8s-deploy:apply`, cluster sạch | **PASS**: 4/4 deployed + healthy; `namespaces-apps` lưu ở `helmfile-apps` | `apiVersions: []` trong bản sao vì kube-prometheus-stack BLOCKED |
| Runtime: DNS, Service, NetworkPolicy, PVC | **PASS**: client được phép 200; client không được phép / internet / API server timeout; DNS ngoài resolve; PVC Bound RWO ghi/đọc được | |
| Rollback (atomic + health-check script) | **PASS** cả hai; history giữ đủ revision 1–5 | |
| Uninstall | Quyền **PASS** (xóa được resource của release + release state của mình; không xóa được namespace). Chạy uninstall thật: **NOT TESTED** (T6, chờ duyệt) | |
| Discovery fixtures (helmfile mới) | **PASS 25/25** dev+staging; f/g N/A (cấu hình 4.x) | |
| Ownership (thêm ca releaseHome) | **PASS 16/16** | |
| Hạ tầng generic: kube-prometheus-stack, cert-manager, ESO, ingress-nginx | **BLOCKED**: tạo Secret `grafana-admin` bị hook từ chối với Claude; không component nào cài được trước CRD của kube-prometheus-stack (§8.3) | Người dùng tạo Secret rồi chạy tiếp |
| Ingress → Service → Pod qua ingress-nginx | **BLOCKED** (cùng lý do) | |
| ESO sync (SecretStore/ExternalSecret/refresh) | **BLOCKED** (cùng lý do) | |
| SOPS encrypt/decrypt thật (age key test) | **BLOCKED**: lệnh bị từ chối quyền (2 phiên) | Static: `.sops.yaml` fail-closed, KMS mỗi env, age chỉ dev |
| GitLab OCI / GitLab CI thật | **BLOCKED**: không có instance | |
| AWS provider | **BLOCKED**: không có tài khoản | |

### 8.5 Trivy (HIGH/CRITICAL, render dev; staging giống hệt → con số "64" trước đây là dev + staging)

**Platform RBAC (của repo này)**, 14 finding, đều là quyền vốn có của role deploy, đã thu hẹp tối đa:

| ID | Đối tượng | Lý do giữ | Giảm thiểu |
|---|---|---|---|
| KSV-0041 | `kp-app-writer`, `kp-app-reader`, `kp-infra-writer` | Deploy Secret của chính app/controller | Chỉ bind bằng RoleBinding trong namespace sở hữu |
| KSV-0050 | `kp-infra-writer`, `kp-infra-kube-system` (escalate/bind roles) | E-RBAC-1 | VAP cấm wildcard/escalation verbs, tên kube-system cố định |
| KSV-0056 | `kp-app-writer`, `kp-infra-writer`, `kp-namespace-writer`, `kp-infra-kube-system` | Deploy Service/Ingress/NetworkPolicy | VAP giới hạn namespace |
| KSV-0114 | `kp-infra-cluster` (webhook) | Chart tạo webhook | Sửa/xóa theo tên; tạo chỉ tên trong allowlist (VAP) |

Exception cũ (5 finding của §7.3) **bị bỏ**, thay bằng bảng trên. Owner: Platform/Security; review: trước prod.

**Upstream chart (32 finding)**: không sửa trong phiên này vì sẽ đổi render AWS (cần duyệt):

| ID | Chart / đối tượng | Phân loại | Đề xuất |
|---|---|---|---|
| KSV-0041 ×14 | ClusterRole của cert-manager (6), ESO (2), ingress-nginx, kube-prometheus-stack (operator, grafana, kube-state-metrics) | Upstream: controller cần Secret toàn cluster | Chấp nhận có hạn review; ESO/cert-manager có thể giới hạn namespace (`scopedNamespace`, `--namespace`) nếu không cần toàn cluster |
| KSV-0114 ×4 | cainjector, ESO cert-controller, ingress-nginx-admission, kps-admission | Upstream: tự vá caBundle của webhook | Chấp nhận |
| KSV-0056 ×4 | cert-manager challenges, prometheus-operator | Upstream | Chấp nhận |
| KSV-0118 ×6 | ESO (3 deployment), ingress-nginx controller + 2 job | **Do values của repo** (không đặt podSecurityContext) | Thêm `podSecurityContext.runAsNonRoot`/`seccompProfile` vào values ESO & ingress-nginx (đổi render AWS → cần duyệt) |
| KSV-0014 ×1 | ingress-nginx controller readOnlyRootFilesystem | Upstream mặc định | Thử `readOnlyRootFilesystem` + emptyDir trên cluster test trước |
| KSV-0009/0010/0121 | node-exporter hostNetwork/hostPID/hostPath | Bản chất node-exporter | Chấp nhận; namespace `monitoring` enforce `privileged` chỉ vì lý do này |

Kyverno (`policy/kyverno`, 1.20): PASS trong validate-repo (deploy dev 22/0, staging 14/0; infra require-pinned-images 18/0).

### 8.6 Grafana trùng (CHỜ DUYỆT, chưa làm gì)

Hiện trạng đã kiểm: release `grafana` (app) **không chạy ở đâu**. Trên `k8s-mig-dev` chỉ có namespace `grafana` rỗng (tạo bởi
`namespaces-apps`), không có Deployment/PVC/Secret/dữ liệu. Không cluster thật nào.

| Nếu duyệt | Tác động |
|---|---|
| File bỏ: `k8s-deploy/deploy/dev/grafana/values.yaml` (thư mục `deploy/dev/grafana/`) | Duy nhất. Không file nào khác tham chiếu (grep) |
| Render dev | Mất release `grafana` (Deployment, Service, Ingress `grafana.dev.example.com`, ConfigMap datasource, PVC 5Gi, ServiceMonitor, NetworkPolicy); `namespaces-apps` không còn Namespace `grafana` |
| Cluster đã có namespace `grafana` | Namespace còn lại (`helm.sh/resource-policy: keep`); xóa namespace là bước T6 riêng |
| Dữ liệu | Không có (chưa từng deploy). Dashboard/datasource cần giữ → provisioning qua kube-prometheus-stack (`grafana.sidecar.dashboards`, ConfigMap) |

### 8.7 Rollback

- **CI về 4.0.0**: repo consumer đổi `include` về `ref: v4.0.0`, `file: ci/k8s-deploy.gitlab-ci.yml` (§6). Đường 4.x không đổi
  (`diff -rq` với sao lưu ngày 2026-11-20: `helmfile.yaml.gotmpl`, `clusters/`, `ci/k8s-deploy.gitlab-ci.yml` UNCHANGED; diff lại
  2026-11-23 BLOCKED vì bản sao lưu đã mất, §9.12).
- **Release Helm**: app/service lưu ở namespace của chính nó → `helm rollback <release> <rev> -n <ns>` không đổi. `namespaces-*`
  lưu ở releaseHome. `platform-rbac` (bootstrap) lưu ở `kube-system`: `helm rollback platform-rbac <rev> -n kube-system` (admin).
- **Đổi releaseHome trên cluster đã có `namespaces-*` ở `kube-system`** (chỉ `kp-generic-test`, `k8s-mig-dev`; không cluster thật):
  Helm không chuyển release giữa namespace. Kế hoạch (admin, cần duyệt từng cluster): (1) sao lưu Secret
  `sh.helm.release.v1.namespaces-*` ra file 0600 (không in); (2) gỡ release cũ (Namespace còn nhờ `keep`, workload không bị đụng
  vì app lưu release ở namespace riêng); (3) đổi annotation `meta.helm.sh/release-namespace` của các Namespace sang releaseHome mới;
  (4) apply `namespaces-*` mới. Mất: lịch sử revision của riêng release `namespaces-*` (chỉ chứa Namespace/RoleBinding), giữ trong file sao lưu.
- **RBAC ảnh hưởng rollback**: quay về 4.x mà không gỡ `platform-rbac` thì VAP vẫn chặn danh tính consumer ghi ngoài namespace có
  nhãn của nó; pipeline 4.x dùng role riêng (không thuộc group `kp:*`) nên không bị VAP khớp.

### 8.8 Việc cần người dùng (chưa làm, cần duyệt hoặc quyền)

1. Tạo Secret `grafana-admin` trên `kp-generic-clean` để chạy tiếp test hạ tầng + ingress + ESO (lệnh ở báo cáo phiên).
2. SOPS round-trip với age key test (lệnh ở báo cáo phiên) hoặc cấp quyền cho Claude chạy.
3. Duyệt E-RBAC-1 (escalate của danh tính infra) và bảng exception Trivy.
4. Duyệt bỏ `k8s-deploy/deploy/dev/grafana/` (§8.6).
5. Duyệt thêm podSecurityContext cho ESO/ingress-nginx (KSV-0118, đổi render AWS).
6. Cleanup (§7.6 + `kp-generic-clean`, context kubeconfig ban đầu là `docker-desktop`).
7. GitLab (OCI + CI) và tài khoản AWS cho các test BLOCKED.

## 9. Generic integration, E-RBAC-1 và audit cuối (2026-11-20 chiều → 2026-11-23)

Trạng thái chữ dùng trong mục này: **PASS** (có bằng chứng runtime), **FAIL**, **BLOCKED** (thiếu điều kiện/quyền), **NOT TESTED**,
**PENDING APPROVAL** (đã chuẩn bị, chờ người dùng). Không mục nào PASS chỉ nhờ render/lint.

**Mất bằng chứng (2026-11-23)**: scratchpad của phiên (bản sao lưu đầu phiên, log, script test, kubeconfig impersonation, bản sao repo
`provider: generic`) bị xóa khi máy khởi động lại. Kết quả runtime dưới đây được ghi lại từ output lệnh trong transcript phiên ngày
2026-11-20; không chạy lại được vì cluster test đang dừng (§9.12). Lần sau: lưu bằng chứng ngoài scratchpad.

### 9.1 E-RBAC-1: lỗ hổng, hardening, ba phương án

**Lỗ hổng thật của ngoại lệ ban đầu (§8.2)** — tấn công bằng danh tính `kp:k8s-cluster-infra:apply`, `kubectl --dry-run=server`
(admission + kiểm escalation chạy thật, không ghi):

| Test | Hành vi | Trước hardening | Sau hardening |
|---|---|---|---|
| A4 | Sửa ClusterRole có tên trong allowlist: thêm duyệt CSR cho signer `kubernetes.io/kube-apiserver-client` (= tự cấp cert `system:masters`), `nodes/proxy`, `pods/exec` | **ĐƯỢC PHÉP** | VAP chặn |
| A5 | Thêm group infra vào ClusterRoleBinding `kube-prometheus-stack-operator` (ghi Secret toàn cluster) | **ĐƯỢC PHÉP** | VAP chặn |
| A6a/b | Role allowlist ở `kube-system` thêm `secrets get/list`; RoleBinding allowlist thêm group infra | **ĐƯỢC PHÉP** | VAP chặn |
| A1–A3, A9, A17–A19 | ClusterRole ngoài allowlist; rule `*`/impersonate; RoleBinding ở namespace consumer; `serviceaccounts/token`; Role kube-system ngoài `leases`; SA consumer vào CRB | VAP chặn (A17–A19 mới) | VAP chặn |
| A7, A8, A10–A15 | CRB → `cluster-admin`; RoleBinding → `admin`; sửa `kp-infra-cluster`, `admin`, VAP, VAP binding, RBAC của consumer | RBAC chặn | RBAC chặn |
| can-i | impersonate users/groups/SA, approve signer kube-apiserver-client, update VAP, delete VAP binding, `pods/exec` kube-system, Secret kube-system / `-A` | no | no |

Hardening (đã áp dụng, `rbac/platform-rbac.yaml.gotmpl`, VAP `kp-boundary-k8s-cluster-infra` thêm 3 validation):
(1) cấm cấp `nodes/proxy`, `pods/exec|attach|portforward|ephemeralcontainers`, `certificatesigningrequests/approval`, signer
`kubernetes.io/*` hoặc signer không tên, `serviceaccounts/token` ngoài `clusterInfra.tokenRequestRoles` (ESO);
(2) subject của binding do infra ghi chỉ là ServiceAccount của namespace hạ tầng (Group chỉ cho 2 RoleBinding deployer của
`namespaces-infra`); (3) Role ở `kube-system` chỉ `coordination.k8s.io/leases`.
Hồi quy sau hardening: 60/60 object RBAC của 4 chart hạ tầng được chấp nhận (server dry-run bằng danh tính infra, gồm ngoại lệ token
của ESO); VAP suite 37/37; ma trận Secret 60/60 (6 danh tính × 5 namespace × get/list); validate-repo dev/staging PASS; render AWS
5 component giống từng byte.

**Review ngoài 19 test (phân tích tĩnh, CHƯA test runtime)** — các đường còn lại với Option A đã hardening:

| # | Đường tấn công | A (hardened) | B | C | Đề xuất chặn (chưa áp dụng) |
|---|---|---|---|---|---|
| R1 | `escalate` cho phép mọi nội dung không nằm trong denylist: sửa ClusterRole allowlist thêm `pods create` / `daemonsets` / Secret mọi namespace, bind cho SA hạ tầng (H2 cho phép SA hạ tầng), rồi chạy Deployment bằng SA đó → pod privileged ở `kube-system` (không có nhãn PSA enforce) → root trên node | **MỞ** | đóng với danh tính routine; mở với danh tính rbac | đóng (RBAC cố định ở bootstrap) | Denylist không đủ: dùng B/C; hoặc VAP so khớp nội dung ClusterRole với bản render đã review (hash) |
| R2 | ClusterRole có `aggregationRule` chọn nhãn `kubernetes.io/bootstrapping: rbac-defaults` → controller tổng hợp quyền của `cluster-admin` vào role allowlist (rule do controller ghi, không qua VAP của infra) | **MỞ** | mở với danh tính rbac | đóng | VAP cấm `aggregationRule` trong role do infra ghi (không chart nào dùng: 0 trong render dev) |
| R3 | Sửa Mutating/ValidatingWebhookConfiguration allowlist (vd `cert-manager-webhook`) cho khớp mọi resource → đọc/sửa mọi request (Pod, Secret) toàn cluster; hoặc `failurePolicy: Fail` khớp `*` → DoS | **MỞ** | **MỞ** (routine giữ quyền sửa webhook) | đóng nếu webhook cũng pre-provision | VAP: `rules.apiGroups` của webhook chỉ trong group của chart (`cert-manager.io`, `acme.cert-manager.io`, `networking.k8s.io`, `monitoring.coreos.com`, `external-secrets.io`, `generators.external-secrets.io`), cấm `*`; `clientConfig.service.namespace` ∈ namespace hạ tầng |
| R4 | Sửa CRD allowlist: đặt conversion webhook về Service tùy ý (nhận mọi CR của kind đó) hoặc bỏ version đang lưu (mất dữ liệu) | **MỞ** | **MỞ** | mở nếu CRD vẫn ở pipeline | VAP: `spec.conversion.strategy` = `None` (hoặc service trong namespace hạ tầng); không bỏ version có trong `status.storedVersions` |
| R5 | Namespace `monitoring` enforce `privileged` (node-exporter) → danh tính infra tạo DaemonSet `hostPID`/`hostPath: /` ở đó → root trên node. Infra cũng tạo được namespace MỚI tự gắn nhãn của mình (VAP chỉ kiểm nhãn, không kiểm tên) | **MỞ** | **MỞ** | **MỞ** | VAP pod-security cho namespace hạ tầng với ngoại lệ đúng tên (DaemonSet node-exporter: hostPID/hostNetwork, hostPath read-only `/proc`,`/sys`,`/`); VAP Namespace: tên ∈ `namespaces/<env>.yaml` |
| R6 | Tương đương controller: Deployment trong namespace hạ tầng chạy bằng SA của ESO (Secret toàn cluster + `serviceaccounts/token` toàn cluster → token của bất kỳ SA nào, kể cả SA controller ở kube-system) | **MỞ** | **MỞ** | **MỞ** | Bản chất của việc deploy controller. Giảm: danh tính infra = tài sản tier-0 (OIDC ngắn hạn, protected env, approval, runner riêng, audit log); VAP giới hạn image/SA của workload trong namespace hạ tầng; cân nhắc ESO theo namespace |
| R7 | Sửa/xóa VAP hoặc binding | RBAC chặn (chỉ admin) | như A | như A | VAP **fail-open khi binding bị xóa**: thêm preflight trong `helmfile-deploy.sh` kiểm 4 VAP + binding `[Deny]` tồn tại (cần thêm `get` VAP/binding vào `kp-read`) |
| R8 | Subresource/API group khác: `pods/exec` (CONNECT không qua VAP) | RBAC: infra không có `pods/*` | như A | như A | Giữ: không cấp `pods`/subresource cho danh tính deploy |
| R9 | Chart thêm object RBAC mới khi nâng version | `infra-allowlist` FAIL trong CI (tên); VAP chặn tên lạ lúc apply; **nội dung** không được review tự động | như A + cần job rbac | bootstrap review bắt buộc | So khớp nội dung (hash) role trong PR nâng chart |

**So sánh** (đánh giá của Claude; chưa phải quyết định):

| Tiêu chí | A – VAP hardened | B – tách nhóm rbac (`rbacGroup`) | C – RBAC pre-provision ở bootstrap |
|---|---|---|---|
| Least privilege | Thấp: routine có `escalate` + bind theo tên | Routine: không escalate/bind/ghi RBAC cluster (đã kiểm can-i); nhóm rbac vẫn có escalate | Cao nhất: pipeline không ghi RBAC/webhook/CRD cấp cluster |
| Blast radius (danh tính pipeline bị chiếm) | R1–R6 mở → ≈ cluster-admin | R3–R6 mở → vẫn có đường lên node/controller | R5–R6 mở (chung mọi phương án) |
| Upgrade complexity | Thấp | Trung bình: chart đổi RBAC → job rbac có duyệt | Cao: mỗi lần nâng chart phải render + review RBAC rồi chạy bootstrap; chart phải hỗ trợ `rbac.create: false` |
| Rollback reliability | Tốt (cùng quyền khi rollback) | **FAIL hiện tại** (§9.2) cho tới khi có gate | Tốt cho workload; rollback RBAC đi qua bootstrap (helm rollback `platform-rbac`) |
| Operational overhead | Thấp | Trung bình | Cao |
| Security boundary | VAP denylist (đã chứng minh không đủ: A4–A6 trước đây, R1–R2 hiện tại) | RBAC (lớp 1) + VAP (lớp 2) | RBAC cố định + VAP |

**Khuyến nghị**: không chấp nhận A (dù 19/19 test PASS: R1/R2 vẫn mở do bản chất denylist). Chọn **B làm bước kế tiếp, C làm đích**:
bật `rbacGroup` sau khi (1) có gate RBAC-change trước apply (§9.2), (2) thêm VAP R2–R5, (3) chạy lại bộ test A + test rollback 1–5.
Sau đó chuyển dần webhook và ClusterRole sang pre-provision (C) theo từng chart hỗ trợ `rbac.create: false`. R6 không phương án nào
đóng được: bảo vệ danh tính infra như tài sản tier-0. **PENDING APPROVAL**; không thay đổi mặc định (vẫn A + hardening).

### 9.2 Option B: rollback thất bại và cơ chế đề xuất

Bằng chứng (2026-11-20, `cert-manager`, `rbacGroup` bật trong bản sao): B1 routine upgrade không đổi RBAC (`podLabels`) → PASS
(Helm bỏ qua patch rỗng, không gửi request RBAC). B2 routine upgrade đổi RBAC (`global.commonLabels`) → **RBAC** (không phải VAP)
từ chối patch 14 ClusterRole/CRB + Role kube-system; atomic rollback cùng danh tính cũng phải patch RBAC → **rollback failed**,
release rev 4 `failed`, cluster ở trạng thái lẫn (workload đã nhận nhãn mới, RBAC cũ). B3 danh tính rbac apply cùng thay đổi → PASS;
B4 revert về values repo → PASS. Danh tính rbac vẫn bị VAP chặn mọi test leo quyền (A1–A6, A9, A17–A19).

Nguyên nhân: Helm áp từng object, không có giao dịch; rollback tính patch từ manifest đích → đụng lại đúng object RBAC bị cấm.

Đề xuất (chưa cài, cần duyệt):
1. **Gate trước apply (chính)**: routine chạy `helm diff` (JSON) cho từng release; có thay đổi ở ClusterRole/ClusterRoleBinding/Role/
   RoleBinding/webhook/CRD → dừng **trước khi ghi** ("cần job rbac"). Không ghi gì → không cần rollback.
2. **Job rbac** (danh tính thuộc cả applyGroup + rbacGroup, protected environment, approval): atomic; rollback thành công vì trạng
   thái trước đó đã từng qua VAP — chỉ đúng khi VAP không bị siết giữa hai lần (xem 3).
3. **VAP rollout theo giai đoạn**: rule mới vào binding với `validationActions: [Warn, Audit]`, chạy server dry-run toàn bộ object RBAC
   hiện có bằng danh tính infra (như hồi quy 60/60), sạch rồi mới chuyển `[Deny]`. Version theo revision của `platform-rbac`; rollback VAP
   chỉ bằng bootstrap (`helm rollback platform-rbac`).
4. **VAP không hoạt động** (binding bị xóa → fail-open): preflight kiểm 4 VAP + binding `[Deny]`; thiếu → từ chối deploy. Khôi phục:
   bootstrap apply lại `platform-rbac`.
5. **Không có danh tính bypass thường trực**: break-glass = kubeconfig admin do Platform team giữ (chính danh tính bootstrap), dùng có
   ghi biên bản; không tạo group "emergency" trong repo.

Test bắt buộc trước khi bật B: (1) upgrade RBAC thành công — PASS (B3); (2) upgrade bị từ chối — PASS ở lớp RBAC (B2), ở lớp VAP
cho danh tính rbac: **NOT TESTED**; (3) rollback sau khi bị từ chối — **FAIL** (B2) với cơ chế hiện tại; (4) rollback sau apply một phần
— **NOT TESTED**; (5) recovery khi VAP/binding mất — **NOT TESTED**. Tất cả cần cluster → BLOCKED (§9.12). **B chưa production-ready.**

### 9.3 Hạ tầng generic trên `kp-generic-clean` (danh tính `kpc-infra` = `kp:k8s-cluster-infra:apply`)

| Component | Kết quả | Bằng chứng |
|---|---|---|
| Secret `grafana-admin` | PASS (credential test riêng cluster này, không in) | tạo sau khi kiểm namespace `monitoring` có, Secret chưa có |
| kube-prometheus-stack 93.2.0 | PASS | 10 CRD; Prometheus/Alertmanager/Grafana Ready; 25 target `up`; `/-/ready` OK; Grafana `/api/health` database ok; 250 rule. Target down: controller-manager/scheduler/etcd (minikube bind localhost), kubelet timeout lúc quá tải |
| cert-manager v1.21.3 | PASS | CRD (keep), controller/webhook/cainjector Ready; self-signed → CA ClusterIssuer → Certificate Ready; renewal (`renewBefore`) tới revision 20; ingress-shim cấp `web-tls` |
| ESO 2.15.0 | PASS sau recovery | lần cài đầu: image pull treo → timeout → atomic rollback xóa CRD bị từ chối (infra không xóa CRD) → release kẹt `uninstalling` (§9.4) |
| ESO sync (Vault 2.2 dev trong cluster, auth Kubernetes, không credential tĩnh) | PASS | SecretStore namespaced ở `web`, tạo bằng danh tính k8s-deploy; giá trị kiểm bằng Job in `MATCH` (không in giá trị); refresh v2 MATCH; thu hồi policy → 403, `SecretSyncedError`, Secret giữ giá trị cũ (MATCH v2); khôi phục → sync v3 |
| ingress-nginx 4.15.1 | PASS | HTTP → 308, HTTPS 200 với cert từ CA test, host lạ 404; NetworkPolicy của app cho phép từ `ingress-nginx` |
| Network | PASS | default-deny; client được phép 200, bị chặn timeout; DNS; egress Internet bị chặn theo allowlist |
| Storage | PASS (RWO, dynamic, keep) | PVC `keep` sống qua uninstall/reinstall, cùng UID, marker còn. RWX, snapshot, backup/restore: NOT TESTED |
| DB / Kafka / external API thật | BLOCKED | không có dependency thật; không giả lập |

Thay đổi repo từ phần này: `disableValidationOnInstall` (meta key mới trong `release.yaml`, dùng cho kube-prometheus-stack dev/staging):
lần cài đầu, chart chứa CR (Alertmanager, Prometheus, ServiceMonitor) của CRD do chính nó cài trong `crds/` → helm-diff không render được
khi CRD chưa có. Chỉ tắt validation của helm-diff khi release **chưa** cài; upgrade vẫn validate; render không đổi.

Hạn chế môi trường: container minikube giới hạn 4.49 GiB; kube-apiserver bị kill (exit 137) 2 lần khi chạy đủ stack; Grafana scale về 0
để giảm tải (drift, §9.13).

### 9.4 Kiểm tra trạng thái release và khôi phục release kẹt

Phát hiện (runtime): `helmfile apply` trả **rc=0 nhưng không làm gì** khi release ở `uninstalling`, `pending-*` hoặc `uninstalled`
(giữ history) — helm-diff coi là không đổi. `helmfile-deploy.sh` thêm `check_release_states` trước mọi mode: trạng thái ngoài
`deployed`/`failed`/chưa có → dừng với thông báo trỏ tới mục này. (Static: shellcheck PASS; chạy script bị hook chặn với Claude —
logic tương ứng đã thấy bằng `helm history`.)

Runbook (cluster test đã làm với ESO):
1. Xác định: `helm --kube-context <ctx> -n <ns> history <rel>`; kiểm dữ liệu: CR của CRD do release sở hữu (`kubectl get <crd> -A`),
   PVC, Secret không phải release state. Có dữ liệu → dừng, xin duyệt.
2. Danh tính deploy thử `helm uninstall <rel> --keep-history`: với release hạ tầng có CRD dạng template (ESO) sẽ **thất bại** vì
   danh tính infra không có quyền xóa CRD (đúng thiết kế). Khi đó dùng danh tính bootstrap (admin), sau khi đã xác nhận CRD không còn CR.
3. Release `uninstalled` (giữ history): `helmfile apply` vẫn bỏ qua → dùng `helmfile sync` cho đúng release đó (selector), rồi kiểm
   `helm history` có revision mới `deployed`.
4. Không bao giờ sửa Secret `sh.helm.release.v1.*` bằng tay.

### 9.5 Lifecycle CRD và controller ESO (CRITICAL)

| Chart | Cách cài CRD | Uninstall release | Bằng chứng |
|---|---|---|---|
| kube-prometheus-stack | `crds/` | Helm không bao giờ xóa | CRD không có annotation release |
| cert-manager | template, `crds.keep: true` | giữ (`helm.sh/resource-policy: keep`) | annotation `keep` trên cluster |
| **ESO 2.15.0** | template (`installCRDs: true`), **không** keep | **xóa 25 CRD** → xóa mọi ExternalSecret/SecretStore → GC xóa mọi Secret đích có `creationPolicy: Owner` | 0 CRD sau khi uninstall release kẹt bằng admin (cluster test, 0 CR lúc đó) |

Đề xuất (PENDING APPROVAL, đổi render AWS): `crds.annotations: {helm.sh/resource-policy: keep}` trong `external-secrets/values.yaml`
mỗi env — chart hỗ trợ ở cả 25 template CRD; diff render dev đúng 25 dòng annotation (bản sao, repo không đổi). Hệ quả: uninstall giữ CRD
(và CR); reinstall cùng tên release/namespace được Helm nhận lại (annotation `meta.helm.sh/*` khớp); upgrade vẫn cập nhật CRD; rollback
chart có thể hạ schema CRD — kiểm `status.storedVersions` trước khi rollback qua bản đổi API. Phương án mạnh hơn: release riêng chỉ chứa
CRD (`installCRDs: false` ở release controller). Test runtime cần: uninstall ESO có CR fixture → CRD + ExternalSecret + Secret còn;
reinstall dùng lại; upgrade giữ state — **BLOCKED** (cluster dừng).

Controller ESO không tự hồi phục sau khi kube-apiserver restart: `SecretSyncedError` "unable to log in with Kubernetes auth: context
deadline exceeded" kéo dài ~15 phút trong khi mạng tới Vault (200) và apiserver (200) đã bình thường; `rollout restart` → sync ngay.
Fact cấu hình chart: `livenessProbe.enabled: false`, `readinessProbe.enabled: false`, `leaderElect: false`, `replicaCount: 1`.
Giả thuyết (độ tin trung bình-thấp): client trong controller giữ kết nối hỏng sau khi apiserver restart; không có probe để kubelet
khởi động lại. Đề xuất: bật liveness/readiness, `leaderElect: true` + `replicaCount: 2` (prod), alert khi ExternalSecret không sync
> N phút (metric `externalsecret_status_condition`). Test API server restart / reconnect / leader election: **BLOCKED**; minikube
1 node không đại diện cho control plane HA.

### 9.6 Lifecycle Secret

| Secret | Owner | Khi uninstall | Giữ / xóa / tạo lại | Rủi ro nếu bị bỏ lại |
|---|---|---|---|---|
| `sh.helm.release.v1.<rel>.*` | Helm | xóa (trừ `--keep-history`) | tự tạo lại | không |
| Secret đích ESO (`creationPolicy: Owner`) | ownerRef → ExternalSecret | xóa theo ExternalSecret; **xóa hàng loạt nếu CRD ESO bị xóa** (§9.5) | tạo lại khi sync | mất secret của app |
| TLS từ cert-manager (`web-tls`) | không ownerRef (mặc định `enableCertificateOwnerRef: false`) | **còn lại** (đã thấy) | reinstall dùng lại nếu còn hạn | private key cũ nằm lại namespace; đề xuất `enableCertificateOwnerRef: true` (đổi render, cần duyệt) hoặc dọn theo runbook |
| `grafana-admin` (monitoring) | ngoài release (bootstrap) | còn | phải tạo trước KPS trên cluster mới; rotate định kỳ | không (cần cho KPS) |
| CA test `kp-test-root-ca`, `kp-test-demo`, `kp-test-web-tls` | fixture | — | xóa trong cleanup | key test |
| Vault dev root token | literal env trong Deployment `kp-vault-test/vault` (fixture) | — | xóa namespace trong cleanup | đọc được bởi danh tính có `get deployments` cluster-wide (`kp-read`) |

### 9.7 SOPS age (generic)

Static `.sops.yaml` 3 repo: rule fail-closed, KMS riêng mỗi env, age chỉ dev. Env generic không có KMS → dùng age (hoặc Vault Transit).
Script `k8s-platform/tests/sops-age-roundtrip.sh` (mới, tự chứa): tạo 2 age key tạm trong `mktemp -d` (0700), fixture không bí mật,
rule giống repo (`encrypted_regex '^(data|stringData)$'`); kiểm: encrypt, ciphertext, decrypt == fixture (`cmp`), sai key, thiếu key,
ciphertext hỏng, sửa trường không mã hóa (MAC), plaintext bị từ chối, path ngoài rule; `trap` xóa thư mục tạm (cả key) khi thoát.
Chỉ in dòng PASS/FAIL + loại lỗi. Review tĩnh: shellcheck PASS; không in key/recipient/plaintext. Chạy: **BLOCKED** với Claude (auto-mode
classifier từ chối lần chạy 2026-11-20); người dùng tự chạy: `bash k8s-platform/tests/sops-age-roundtrip.sh` (exit 0 = PASS).

Lần chạy 1 (người dùng, 2026-11-23): 8/9 PASS — encrypt, ciphertext, sai key, thiếu key, ciphertext hỏng, MAC, plaintext bị từ chối,
path ngoài rule. **FAIL "decrypt / compare"**: bản đầu so `cmp` từng byte; giả thuyết (độ tin cao) là sops ghi lại YAML với thụt lề
riêng nên byte khác dù nội dung giống. Script đã sửa: tách "decrypt lỗi" (in loại lỗi) và "nội dung khác", so sánh ngữ nghĩa (`yq`
chuẩn hóa JSON, sort key).

Lần chạy 2 (người dùng, 2026-11-23, script đã sửa): **9/9 PASS, exit 0** — decrypt bằng key test khớp fixture (so ngữ nghĩa), xác nhận
giả thuyết lần 1 (khác format, không khác nội dung). Thư mục tạm (key, ciphertext) đã xóa khi thoát. **SOPS age round-trip: PASS**
(local, key test). Chưa kiểm: decrypt trong CI (helm-secrets trong image CI, key qua biến CI masked) — cần GitLab (BLOCKED).

### 9.8 Trivy rescan (2026-11-23, trivy 0.74.0, chạy lại từ đầu)

Misconfig (`trivy config` trên render; mỗi nhóm một thư mục, không gộp env):

| Phạm vi | CRIT | HIGH | MED | LOW | Ghi chú |
|---|---|---|---|---|---|
| k8s-cluster-infra dev (305 object, gồm `platform-rbac`, `namespaces-infra`) | 27 | 21 | 50 | 106 | 48 HIGH+CRIT = 16 RBAC của repo + 32 chart upstream |
| k8s-cluster-infra staging | 27 | 21 | 50 | 106 | giống dev |
| k8s-cluster-infra prod | – | – | – | – | **BLOCKED**: Claude không chạy `-e prod` (render bị từ chối) |
| k8s-deploy dev (22 object) | 0 | 0 | 1 | 5 | KSV-0125 = image `grafana/grafana` (registry ngoài allowlist của Trivy) |
| k8s-deploy staging (13) | 0 | 0 | 0 | 2 | |
| k8s-platform-service dev/staging | – | – | – | – | 0 release (chưa có service) |
| k8s-platform: universal-app 16 example | 0 | 0 | 25 | 105 | KSV-0125 ×25, LOW KSV-0011/0015/0016/0018/0110 (example không đặt đủ requests/limits) |

HIGH+CRIT của infra dev: **repo RBAC (16)** KSV-0041 ×3 (`kp-app-reader`, `kp-app-writer`, `kp-infra-writer`), KSV-0050 ×3
(`kp-infra-writer`, `kp-infra-kube-system` ×2: escalate/bind roles — E-RBAC-1), KSV-0056 ×7, KSV-0114 ×3 (`kp-infra-cluster`);
**upstream (32)** KSV-0041 ×14, KSV-0114 ×4, KSV-0056 ×4, KSV-0118 ×6 (**nguyên nhân: values của repo**), node-exporter
KSV-0009/0010/0121 ×3, KSV-0014 ×1 (ingress-nginx readOnlyRootFilesystem). Bảng exception §8.5 vẫn đúng cho upstream; repo RBAC
16 (trước 14: Role `kp-infra-kube-system` gộp bind/escalate theo tên, cùng quyền). Owner: Platform/Security. Review: trước prod.

Image (`trivy image`, HIGH/CRITICAL, DB ngày 2026-11-23; 18 image, bỏ `orders-api` placeholder):

| Image | CRIT | HIGH | Ghi chú |
|---|---|---|---|
| `grafana/grafana:12.0.0` (Grafana standalone k8s-deploy) | 11 | 160 | lý do thêm để bỏ (§9.10) |
| `registry.k8s.io/ingress-nginx/controller:v1.15.1` | 4 | 129 | openssl/libssl3/brotli; upstream ngừng phát triển (F-07a) |
| `bats/bats:1.14.0` (test pod Grafana của KPS) | 3 | 10 | chỉ chạy khi `helm test`; tắt `grafana.testFramework.enabled` |
| `ingress-nginx/kube-webhook-certgen:v1.6.9` | 0 | 33 | |
| `grafana/grafana:13.3.1-distroless` (KPS) | 0 | 20 | |
| node-exporter 16, kube-state-metrics 11, external-dns 6, k8s-sidecar 5, cert-manager 1–2 mỗi image, prometheus 2, alertmanager 2, jkroepke certgen 1 | 0 | – | |
| ESO v2.15.0, prometheus-operator v0.95.2 | 0 | 0 | |

### 9.9 KSV-0118 (PENDING APPROVAL)

Đề xuất: pod-level `runAsNonRoot: true` + `seccompProfile: RuntimeDefault` cho ESO (3 deployment: `podSecurityContext`,
`webhook.podSecurityContext`, `certController.podSecurityContext`) và ingress-nginx (`controller.podSecurityContext`,
`controller.admissionWebhooks.patch.securityContext`). Không đặt `runAsUser`/`runAsGroup`/`fsGroup` ở mức pod: container của chart
đã đặt UID (ESO 1000, controller 101, certgen 65532); `fsGroup` không cần (không có volume ghi). Capabilities, `readOnlyRootFilesystem`
giữ mặc định chart (controller ingress cần `NET_BIND_SERVICE` và ghi `/tmp`, `/etc/nginx` → không bật read-only, KSV-0014 giữ exception).
Kết quả: KSV-0118 6 → 0, HIGH+CRIT render AWS dev 32 → 26 (upstream); diff render AWS dev/staging = 24 dòng, chỉ 6 khối `securityContext`;
runtime trên cluster test: pod Ready, HTTPS 200, ESO synced; đã revert. Rollback: bỏ các key trên khỏi values (render về như cũ).

### 9.10 Grafana standalone (PENDING APPROVAL)

11 object trong render dev khi có `k8s-deploy/deploy/dev/grafana/`: Namespace `grafana`, RoleBinding `kp-deployer-apply`/`kp-deployer-plan`
(của `namespaces-apps`), ServiceAccount, ConfigMap (datasource Prometheus → `kube-prometheus-stack-prometheus.monitoring:9090`), PVC 5Gi
(sqlite), Deployment (`grafana/grafana:12.0.0`, Secret `grafana-admin` ở namespace `grafana`), Service, Ingress `grafana.dev.example.com`
(ClusterIssuer `letsencrypt`, TLS `grafana-tls`), NetworkPolicy, ServiceMonitor.

| Thành phần | Thay bằng KPS? | Ghi chú |
|---|---|---|
| Deployment/Service/SA/ServiceMonitor | Có (`kube-prometheus-stack-grafana`, có ServiceMonitor) | image KPS 13.3.1-distroless: 0 CRIT |
| Datasource Prometheus | Có (ConfigMap `kube-prometheus-stack-grafana-datasource`, sidecar) | |
| Ingress `grafana.dev.example.com` + TLS | **Chưa**: values KPS không bật `grafana.ingress` | cần thêm nếu muốn truy cập ngoài cluster |
| PVC (dashboard/user lưu bằng UI) | **Chưa**: KPS Grafana không persistence | dashboard nên provisioning bằng ConfigMap (sidecar); nếu cần lưu UI → bật `grafana.persistence` |
| Secret `grafana-admin` ở ns `grafana`, NetworkPolicy, Namespace, 2 RoleBinding | Không cần | Namespace có `keep` → còn lại sau khi bỏ, xóa là bước riêng |

Patch xóa đã chuẩn bị (scratchpad, mất 2026-11-23; tạo lại bằng `git diff --no-index -- k8s-deploy/deploy/dev/grafana/values.yaml /dev/null`).
Lưu ý: đường rollback 4.x cũng đọc `k8s-deploy/deploy/` → bỏ thư mục cũng làm 4.x không còn release `grafana`. Rollback: khôi phục file.

### 9.11 Đồng bộ Dev / Staging / Prod

| Setting | Dev | Staging | Prod | Hành vi mong đợi |
|---|---|---|---|---|
| `rbac/<env>.yaml` `tokenRequestRoles` | `[external-secrets-controller]` | như dev | **thiếu** | VAP prod chặn ClusterRole ESO có `serviceaccounts/token` → cài/nâng ESO prod FAIL (fail-closed) |
| `rbacGroup` (Option B) | comment (tắt) | như dev | không có | như nhau (tắt) |
| VAP / releaseHome / allowlist | template chung; allowlist 95+9 | như dev | allowlist copy từ dev, **chưa kiểm bằng render prod** | khớp nếu chart giống |
| KPS `disableValidationOnInstall` | true | true | **thiếu** | lần cài đầu prod FAIL ở helm-diff (như dev trước khi sửa); upgrade không ảnh hưởng |
| KPS Prometheus | retention 3d, 1 replica, không PVC | như dev | 15d, 2 replica, PVC 100Gi; Alertmanager 2 | prod có persistence/HA |
| ingress-nginx | 2 replica | 2 | 3 + PDB | |
| ESO CRD keep / probes / leaderElect | không | không | không | §9.5 (mọi env) |
| PSA enforce (consumer) | `""` (audit/warn) | `""` | `restricted` | VAP `kp-pod-security` áp mọi env |
| `defaultDeny` (consumer) | false | false | true | |
| Namespace hạ tầng PSA | `monitoring` privileged, còn lại baseline | như dev | như dev | R5 |
| provider | `aws` | `aws` | `aws` | generic chỉ trong bản sao test |
| Secret bootstrap `grafana-admin` | ngoài repo | ngoài repo | ngoài repo | phải có trước KPS |
| StorageClass | mặc định cluster | | | không pin trong repo |

Patch prod đề xuất (PENDING APPROVAL, không áp dụng): thêm `tokenRequestRoles: [external-secrets-controller]` vào `rbac/prod.yaml`;
thêm `disableValidationOnInstall: true` vào `clusters/prod/infra/kube-prometheus-stack/release.yaml`. Impact: không đổi render workload;
`platform-rbac` prod thêm tên vào điều kiện VAP. Cần render prod (người dùng chạy) để kiểm allowlist.

### 9.12 Rollback 4.x và trạng thái cluster

- Diff nội dung với bản sao lưu: **BLOCKED** — bản sao lưu nằm trong scratchpad đã bị xóa (2026-11-23); `kubernetes/` không được git theo dõi.
  Bằng chứng thay thế (không thay cho diff): mtime `k8s-platform/helmfile.yaml.gotmpl` 2026-11-17 16:36, `scripts/ci-helmfile.sh`
  2026-11-17 14:48, file mới nhất trong `clusters/` 2026-11-17 15:01, `ci/k8s-deploy.gitlab-ci.yml` 2026-11-20 09:52 — đều trước khi phiên
  bắt đầu (2026-11-20 10:42 +07); transcript phiên: 0 lệnh Edit/Write và 0 lệnh shell ghi vào các file này. Lần diff thật cuối cùng:
  2026-11-20 (phiên 3) UNCHANGED. Kiểm lại được bằng bản sao từ nguồn khác (máy người dùng / GitLab) nếu có.
- releaseHome: release `namespaces-*` cũ ở `kube-system` phải migrate tay (§8.7); history của riêng release đó mất (giữ bằng file sao lưu).
- Cluster: Docker chạy lại 2026-11-23 nhưng 3 profile minikube **Stopped**; khởi động lại `kp-generic-clean` bị auto-mode classifier từ chối
  với Claude → mọi test runtime mới ở §9.1/9.2/9.5 **BLOCKED**. Kube-context hiện tại `docker-desktop` (không do Claude đổi).

### 9.13 Cleanup plan (CHƯA THỰC HIỆN — chờ duyệt từng dòng)

Thứ tự: lưu bằng chứng → fixture → drift → release test → kubeconfig → registry → cluster. Không xóa gì trước khi duyệt ESO CRD
lifecycle (§9.5) và Secret retention (§9.6).

| # | Resource | Loại | Trạng thái | Phụ thuộc | Rủi ro dữ liệu | Lệnh (context tường minh) | Duyệt |
|---|---|---|---|---|---|---|---|
| 1 | Job/Pod `kp-test-*` ở `web`, `kp-vault-test`, Pod `kp-test-netcheck` ở `external-secrets` | fixture | Completed | không | không | `kubectl --context kp-generic-clean delete job,pod -l kp-test=true -A` | có |
| 2 | ExternalSecret/SecretStore `kp-test-*`, SA `eso-reader` (web) | fixture | có | Secret `kp-test-demo` (Owner) bị xóa theo | giá trị test | `kubectl --context kp-generic-clean -n web delete externalsecret,secretstore,sa -l kp-test=true` | có |
| 3 | Namespace `kp-vault-test` (Vault dev, token literal) + CRB `kp-test-vault-auth-delegator` | fixture | có | #2 trước | in-memory | `... delete ns kp-vault-test`; `... delete clusterrolebinding kp-test-vault-auth-delegator` | có (T6: namespace) |
| 4 | ClusterIssuer `kp-test-selfsigned`, `kp-test-ca`; Certificate `kp-test-root-ca` (cert-manager), `kp-test-web-tls` (web); Secret CA/TLS test, `web-tls` | fixture | có | Ingress test của `web` | key test | `... delete clusterissuer -l kp-test=true`; `... -n cert-manager delete certificate,secret kp-test-root-ca`; `... -n web delete certificate kp-test-web-tls` + secret | có |
| 5 | Grafana scale 0 (drift) | infra | 0 replica | | không | `helmfile -e dev --kube-context kpc-infra -l app=kube-prometheus-stack sync` (khôi phục) hoặc bỏ cùng cluster | có |
| 6 | Secret `grafana-admin` (monitoring) | bootstrap | có | KPS | credential test | xóa cùng cluster; không dùng lại | có |
| 7 | Release kẹt `namespaces-apps` ở `kube-system` (kp-generic-test) | release test | uninstalling | cluster dừng | không | xóa cùng cluster | có |
| 8 | Context `kpc-infra`, `kpc-deploy`, `kpc-svc`, `kpc-infra-rbac` | kubeconfig | chỉ trong file scratchpad (đã mất) | | không | không cần | – |
| 9 | Current context | kubeconfig | `docker-desktop` (đã đúng như ban đầu) | | | không cần | – |
| 10 | `kp-oci-test` | registry local | Exited | chart 1.3.0 thử | artifact test | `docker rm kp-oci-test` | có |
| 11 | `kp-generic-clean` | cluster | Stopped | #1–#6 nằm trong | PVC test, release history | `minikube delete -p kp-generic-clean` (sau khi xong test BLOCKED) | có (T6) |
| 12 | `kp-generic-test` | cluster | Stopped | bằng chứng §7 | không | `minikube delete -p kp-generic-test` | có (T6) |
| – | `k8s-mig-dev`, container `vault`, `docker-desktop` | **không phải của phiên** | | | | không đụng | – |

### 9.14 Production readiness (review 2026-11-23): **NOT READY**

| Khu vực | Status | Evidence | Rủi ro | Hành động | Ưu tiên | Owner |
|---|---|---|---|---|---|---|
| Kiến trúc / provider | PASS (generic), BLOCKED (AWS) | render AWS byte-identical; generic integration §9.3 | AWS chưa chạy thật | integration AWS | P1 | Platform |
| releaseHome / ownership | PASS | ma trận 60/60, ownership 16/16 | cluster cũ cần migrate tay | runbook §8.7 | P2 | Platform |
| RBAC / E-RBAC-1 | FAIL (thiết kế) | R1–R5 mở với A | danh tính infra ≈ cluster-admin | quyết định §9.1, gate §9.2, VAP R2–R5 | **P0** | Security |
| Pod security | PASS consumer; FAIL hạ tầng | VAP 37/37; R5 | node root qua `monitoring` | VAP pod-security hạ tầng | **P0** | Security |
| Secrets (ESO CRD) | FAIL | §9.5 | mất toàn bộ Secret ESO khi uninstall | `crds.annotations keep` | **P0** | Platform |
| ESO HA/recovery | FAIL | §9.5 | secret không refresh sau sự cố control plane | probes, leaderElect, alert | P1 | Platform |
| SOPS (age, local) | PASS | §9.7: 9/9, exit 0 (người dùng chạy) | decrypt trong CI chưa kiểm | kiểm helm-secrets + key masked trong GitLab CI (BLOCKED) | P2 | Platform |
| Image security | FAIL | §9.8 (ingress-nginx 4 CRIT, Grafana standalone 11 CRIT) | CVE | bỏ Grafana standalone, kế hoạch thay ingress-nginx | P1 | Platform |
| Misconfig (Trivy) | PENDING APPROVAL | 16 repo + 32 upstream, exception §8.5 | | duyệt exception + KSV-0118 | P1 | Security |
| Rollback | PASS app; FAIL Option B; BLOCKED diff 4.x | §8.4, §9.2, §9.12 | | gate B; diff 4.x | P1 | Platform |
| Backup/restore, RWX, snapshot | NOT TESTED | không có Velero/CSI snapshot | mất dữ liệu PVC | chọn công cụ, drill | **P0** | SRE |
| Observability | PASS cơ bản (dev) | §9.3 | không alert route, Grafana không ingress | Alertmanager receiver, alert ESO/cert | P1 | SRE |
| Ingress/TLS | PASS (CA test) | §9.3 | chưa ACME thật / DNS thật | test staging với issuer staging | P1 | Platform |
| CI/CD, OCI chart | BLOCKED | không có GitLab | | chạy pipeline thật | **P0** | DevOps |
| DB / Kafka / external API | BLOCKED | | | test với dependency thật | P1 | App team |
| Prod config | PENDING APPROVAL | §9.11 | ESO/KPS prod FAIL lần đầu | patch prod | P1 | Platform |
| Placeholders prod | FAIL (đúng thiết kế) | `CHANGEME-` còn → gate chặn | | điền giá trị thật | P0 | Platform/Cloud |
