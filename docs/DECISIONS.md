# DECISIONS — Quyết định quan trọng và lý do

Định dạng ADR rút gọn. Thứ tự ưu tiên khi xung đột: an toàn production → đơn giản cho người mới → linh hoạt cho người có kinh nghiệm.

> Mục cũ là lịch sử: đường dẫn `docs/audit/…`, `scripts/audit/…`, `charts/app-common`, `services/…`, các báo cáo
> (`REPORT.md`, `AUDIT.md`, `SECURITY-REVIEW.md`, `REQUIREMENTS*.md`) và service demo cũ không còn trong repo từ D57.
> Mã AUDIT F-xx / SEC-xx trong comment là ID phát hiện của các đợt rà soát đó.

## D1. Hai repo: chart và values tách riêng
- **Bối cảnh**: chart dùng chung cho mọi service; values thay đổi hằng ngày.
- **Quyết định**: `helm-charts` (platform team, SemVer, OCI) và `k8s-deploy` (helmfile + values). Deploy repo chỉ tham chiếu chart theo version.
- **Hệ quả**: thay đổi chart cần release trước khi dùng; dev local dùng `APP_COMMON_CHART` để thử chart chưa release.

## D2. Phân phối chart qua OCI
- **So sánh**:
  | Cách | Ưu | Nhược |
  |---|---|---|
  | OCI (ECR/Harbor/GHCR) | Native Helm ≥3.8, auth chung registry image, immutable tag, OIDC dễ | Không có `helm search`; cần `helm registry login` |
  | Helm repo HTTP (index.yaml) | Quen thuộc, `helm search` | Phải duy trì index.yaml, race khi publish, auth riêng |
  | Git (helm-git / go-getter) | Không cần registry | Chậm, phụ thuộc plugin, dễ trỏ branch (không bất biến), khó cache |
- **Quyết định**: OCI. Git chỉ dùng cho remote **values**, luôn pin `?ref=<tag>`.

## D3. Mỗi môi trường một cluster; namespace mặc định = tên service
- Cô lập blast radius; `kubeContext` khai báo theo env trong `environments/<env>/env.yaml`, không dựa vào context đang chọn.

## D4. Auto-discovery thay vì block release thủ công
- Thêm service = thêm thư mục. Metadata Helmfile tách vào `release.yaml` để không lẫn với chart values (schema chart chặn key lạ).
- **Hệ quả**: xóa thư mục không gỡ release → quy trình `installed: false` → apply → xóa thư mục.

## D5. `extra*` đè cấp 1 bằng `set` thay vì `mergeOverwrite`
- `mergeOverwrite` bỏ qua giá trị rỗng/false/0 (mergo) → không tắt được field. Dựng dict + `set` giữ đúng giá trị và loại bỏ key trùng.

## D6. Secure-by-default
- non-root, readOnlyRootFilesystem (kèm emptyDir `/tmp` mặc định), drop ALL, seccomp RuntimeDefault, không mount SA token. Service cần token phải bật rõ ràng.

## D7. Secret: SOPS ở tầng Helmfile, ESO ở runtime
- SOPS cho giá trị cần lúc render (ít); ESO cho secret ứng dụng (khuyến nghị), tạo qua `extraObjects`. Không plaintext trong Git.

## D8. CI: GitLab CI + Renovate; prod apply cần manual approval (protected environment)
- Workspace hiện dùng GitLab; OIDC tới AWS, không lưu access key.

(Các agent bổ sung quyết định bên dưới, ghi rõ tác giả.)

## D9. Discovery viết bằng template Helmfile thuần (readDirEntries/isFile/readFile/fromYaml) (Helmfile agent)
- **Bối cảnh**: cần auto-discovery mà không thêm script/plugin ngoài.
- **Quyết định**: logic nằm trong `helmfile.yaml.gotmpl`; key lạ trong release.yaml, ref remote không phải tag, trùng tên local/remote, chart không pin version → `fail` ngay lúc render. Kiểm chứng trên Helmfile v1.4.2.
- **Hệ quả**: lỗi cấu hình hiện ra ở `helmfile list` (trước khi đụng cluster). Template Helmfile chạy `missingkey=error` và `get` bị Helmfile thay bằng bản theo path → dùng `index`/`dig`/`merge` mặc định; `enabled`/`installed` xử lý bằng `hasKey` (merge coi `false` là rỗng).

## D10. Không inject inline values; giá trị theo env vào chart qua file `*.yaml.gotmpl` (Helmfile agent)
- **So sánh**: inline `global.env/domain` (cần chart schema cho phép, ẩn trong helmfile) vs file .gotmpl khai báo trong release.yaml (tường minh, đọc được).
- **Quyết định**: file .gotmpl (vd `services/orders-api/ingress.yaml.gotmpl`). Thứ tự values giữ đúng §3 và nhìn thấy được trong `helmfile build`.

## D11. Hạ tầng chung là helmfile con `infra/helmfile.yaml.gotmpl`; chart OCI khi upstream có (Helmfile agent)
- **Bối cảnh**: app cần CRD (ServiceMonitor, ExternalSecret, Certificate) có trước. `needs` không vượt qua ranh giới helmfile con.
- **Quyết định**: Helmfile xử lý `helmfiles:` trước release của file gốc → infra trước app. Chỉ ingress-nginx và external-dns dùng repo HTTP (không có OCI chính thức); còn lại OCI → ít `repo add`.
- **Hệ quả**: Helmfile v1.4.2 `repo add` MỌI repo khai báo dù selector không chọn release nào (đã thử) → offline phải `--skip-refresh`/`--skip-deps`. ClusterIssuer/ClusterSecretStore không đặt trong chart cài CRD (lỗi "no matches for kind" lần cài đầu) → release riêng (việc tiếp theo).

## D12. ESO 2.x + `external-secrets.io/v1`; ExternalSecret của orders-api là hook `creationPolicy: Orphan` (Helmfile agent)
- **Bối cảnh**: ESO 2.15.0 chỉ phục vụ v1 (v1beta1 sau cờ `unsafeServeV1Beta1`). Job migrate là hook pre-install nên Secret phải có trước mọi resource thường.
- **Quyết định**: ExternalSecret là hook weight -10 (trước migrate -5), `before-hook-creation`, `Orphan` để Secret không bị GC khi hook được tạo lại.
- **Hệ quả**: gỡ release không xóa Secret `orders-api-db` (dọn tay). Pod hook chờ (CreateContainerConfigError, kubelet tự thử lại) tới khi ESO sync xong.

## D13. Remote values chỉ nhận `?ref=v<semver>` hoặc SHA 40 ký tự (Helmfile agent)
- **Lý do**: branch thay đổi ngầm → cùng commit deploy repo cho kết quả khác, không rollback được. Regex: `^git::https://[^?@]+@[^?]+\?(.*&)?ref=(v[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?|[0-9a-f]{40})(&.*)?$`.
- **Hệ quả**: tag Git vẫn có thể bị di chuyển; bảo vệ tag (protected tags) ở repo service là trách nhiệm của team service.

## D14. Hook job `pre-*` không kế thừa tham chiếu tới object do chart quản lý (Chart agent)
- **Bối cảnh**: hook `pre-install`/`pre-upgrade` chạy trước khi ConfigMap/Secret/PVC/ServiceAccount của release được tạo (install) hoặc cập nhật (upgrade). Kế thừa `envFrom` tự động → pod hook kẹt `CreateContainerConfigError` / SA not found, `helm upgrade --install` timeout.
- **Quyết định**: với `jobs.<k>.hook` chứa `pre-`, chart bỏ khỏi phần kế thừa: envFrom tự động (`asEnv`) và mount (`mountPath`) của `configMaps`/`secrets`; mục `env`/`envFrom` có `configMapKeyRef`/`secretKeyRef`/`configMapRef`/`secretRef` trỏ tên ConfigMap/Secret của chart; `persistence` type `pvc` và type `configMap`/`secret` trỏ tên của chart; SA dùng `default` khi `serviceAccount.create: true`. Giữ tham chiếu tới object ngoài release (ESO, D12) và mọi thứ khai trực tiếp ở `jobs.<k>.*`. Hook `post-*` kế thừa đầy đủ. emptyDir (vd `tmp`) luôn được mount cho job vì rootfs read-only.
- **Hệ quả**: migration cần secret phải trỏ Secret tạo trước (ESO hook weight thấp hơn, hoặc SOPS ngoài release); cần IRSA thì `extraPodSpec.serviceAccountName` với SA có sẵn.

## D15. Image: `image.registry` thắng `global.imageRegistry`; mặc định image demo chạy được (Chart agent)
- **Bối cảnh**: `helm lint`/`helm template` với values mặc định phải chạy được (CI, `ct`), mà `repository: ""` buộc phải `fail`.
- **Quyết định**: mặc định `image.repository: nginxinc/nginx-unprivileged`, `appVersion: "1.27-alpine"` (chạy non-root, ghi vào `/tmp` emptyDir, port 8080). `global.imageRegistry` là registry **mặc định**; `image.registry` khai rõ thì thắng (khai rõ thắng ngầm định, dễ hiểu cho người mới). Có `digest` → pull theo digest (`repo:tag@digest` nếu có tag). Nhãn `app.kubernetes.io/version` = tag hiệu lực, bỏ khi chỉ có digest. `app.kubernetes.io/name` mặc định = tên release (không phải `app-common`) để dashboard có nghĩa.
- **Hệ quả**: service quên đặt `image.repository` sẽ chạy nginx demo thay vì fail → review values bắt buộc; CI repo deploy nên kiểm tra `image.repository` khác mặc định.

## D16. Schema chặt cả object do chart định nghĩa; nhãn nội bộ `app-common/service` (Chart agent)
- **Quyết định**: `additionalProperties: false` ở cấp cao nhất **và** trong `workload`, `image`, `serviceAccount`, `hpa`, `pdb`, `rbac`, `networkPolicy`, `serviceMonitor`, `podAntiAffinityPreset` và item của `services`/`ingresses`/`httpRoutes`/`configMaps`/`secrets`/`persistence`/`jobs` → bắt lỗi gõ sai (`workload.replica`). Object k8s raw (`resources`, probes, `extra*`, `strategy`...) để mở. Service có nhãn `app-common/service: <key>` (headless: `headless`) để ServiceMonitor chỉ chọn Service `main` (tránh scrape trùng qua headless/Service phụ).
- **Hệ quả**: thêm field mới cho các object trên phải sửa schema cùng lúc (test `schema_test.yaml`).

## D17. HPA/PDB bỏ qua im lặng với workload không phải deployment/statefulset; PDB có guard rail (Chart agent)
- **Bối cảnh**: `environments/prod/values.yaml` áp cho mọi service; bật `pdb.enabled` chung không được làm vỡ service CronJob/DaemonSet.
- **Quyết định**: HPA/PDB chỉ render cho deployment/statefulset, loại khác bỏ qua không lỗi. PDB `fail` khi `minAvailable` (số) ≥ replicas (hoặc `hpa.minReplicas`) hoặc `maxUnavailable: 0` — cả hai chặn mọi lần drain node.

## D18. MR chỉ diff dev; staging/prod chỉ `helmfile build` ở MR, diff thật chạy trên main (Platform agent)
- **Bối cảnh**: branch MR không protected; ai push branch đều sửa được `.gitlab-ci.yml`. IAM chỉ điều kiện được trên `sub`/`aud` (không thấy `ref_protected`/`environment_protected`).
- **Quyết định**: role plan dev tin mọi branch của project; role plan/apply staging/prod chỉ tin `ref:main`. MR staging/prod chạy `helmfile build` bằng role chỉ pull ECR (Helmfile v1 vẫn tải chart OCI khi build). Trên main: `lint+diff` mỗi env chạy tự động ngay trước nút apply.
- **Hệ quả**: reviewer MR không thấy diff staging/prod trước khi merge, chỉ thấy sau merge (trước khi bấm apply). Đổi lại, secret staging/prod không thể bị giải mã từ branch chưa review.

## D19. Deploy: image helmfile chính thức pin digest + aws-cli từ repo Alpine; logic trong script (Platform agent)
- **So sánh**: tự build image toolbox (nhanh, tái lập được, nhưng thêm repo/pipeline phải bảo trì) và image `ghcr.io/helmfile/helmfile:v1.8.3` (đã có helm 4.3.1, helm-diff, helm-secrets, sops, age, kubectl, kustomize; thiếu aws-cli).
- **Quyết định**: dùng image chính thức pin digest; `apk add aws-cli` lúc chạy (đã kiểm chứng ra 2.27.25). Mọi lệnh đi qua `scripts/ci-helmfile.sh` (target tường minh, kubeconfig tạm, kiểm tra account, cấm `APP_COMMON_CHART` trong CI).
- **Hệ quả**: phiên bản aws-cli trôi theo bản vá Alpine 3.22. Muốn cố định hoàn toàn → image toolbox riêng (việc của docker-engineer).

## D20. Promote theo env bằng `rules:changes` + `needs: optional`; staging manual mặc định (Platform agent)
- **Quyết định**: chỉ env có file đổi mới chạy; thứ tự dev → staging → prod qua `needs` (optional khi env trước không bị ảnh hưởng). `apply:staging` manual trừ khi `STAGING_AUTO_APPLY=true`; `apply:prod` manual + protected environment `production`; `resource_group` mỗi env.
- **Hệ quả**: file values thêm qua `release.yaml values:` phải tên `*.gotmpl`/`<env>.yaml` để được phát hiện.

## D21. Renovate: một MR mỗi env; dev tự merge minor/patch, staging/prod/defaults cần duyệt trên Dependency Dashboard (Platform agent)
- **Quyết định**: chỉ bật `custom.regex` (không để manager mặc định đoán sai registry cho image không ghi registry). `dependencyDashboardApproval` cho staging/prod thay vì `minimumReleaseAge` (ECR có thể không trả timestamp, làm MR treo vô thời hạn).
- **Hệ quả**: người phải chủ động promote staging/prod sau khi dev ổn, đúng ý đồ.

## D22. SOPS: KMS mỗi env + age chỉ cho dev; `encrypted_regex` theo key (Platform agent)
- **Quyết định**: rule theo path, file không khớp rule → sops từ chối. Mã hóa toàn cây `data`/`stringData` + key có tên giống secret; các key cấu trúc vẫn đọc được để review.
- **Hệ quả**: giá trị secret đặt sai chỗ (không thuộc `stringData`, tên không giống secret) sẽ **không** được mã hóa → quy ước bắt buộc đặt dưới `secrets.<name>.stringData`; gitleaks là lưới an toàn.

## D23. Trạng thái commit pin mọi env vào chart đã phát hành (1.0.0); env cho values lấy từ Helmfile (Helmfile agent)
- **Bối cảnh**: review M5 — dev pin 1.1.0 chưa tồn tại → mọi apply dev lỗi. Key ESO dựa vào `commonLabels.environment` (file tùy chọn).
- **Quyết định**: dev/staging/prod = 1.0.0; cơ chế "dev chạy bản mới" giữ dạng comment trong `environments/dev/env.yaml` + ví dụ trong README, chỉ bật khi version đã có trên registry. Giá trị theo env trong chart values lấy từ `.Environment.Name`/`.Values` trong `services/<svc>/*.yaml.gotmpl` (orders-api: `env.yaml.gotmpl`, đổi tên từ `ingress.yaml.gotmpl`), không dựa vào chart value tùy chọn.

## D24. Tên dẫn xuất: `fail` khi vượt giới hạn, không cắt; StatefulSet/CronJob ≤ 52 (Chart agent)
- **Bối cảnh** (review H1/H2): `trunc 63` khiến `<fullname>-metrics` và `<fullname>-metrics-v2`, hoặc job `migrate-database-one`/`-two`, trùng tên âm thầm → object này ghi đè object kia. Kubernetes thêm hậu tố cho nhãn `controller-revision-hash` (StatefulSet) và tên Job (CronJob) nên tên quá 52 ký tự làm pod/Job không tạo được.
- **Quyết định**: helper `app-common.checkName` `fail` và nêu key + độ dài. Giới hạn: 63 cho `<fullname>-<key>` (mọi map), `<fullname>-headless`, Job phụ, nhãn `job-<key>`, volume `cm-/secret-<key>`; 52 cho StatefulSet/CronJob chính và CronJob phụ; 253 cho ClusterRole `<ns>-<fullname>`. Không băm (hash) vì tên khó đoán khi debug. `fullname` gốc vẫn `trunc 63` (Helm giới hạn tên release 53).
- **Hệ quả**: release đang có tên bị cắt sẽ fail khi upgrade lên chart mới → phải rút ngắn key/`fullnameOverride` (đổi tên = object mới).

## D25. Selector label luôn thắng `commonLabels`/`podLabels`/`labels` (Chart agent)
- **Bối cảnh** (M1): đặt `podLabels: {app.kubernetes.io/component: x}` làm pod không khớp selector → Deployment bị API từ chối hoặc Service mất endpoint.
- **Quyết định**: selector label (`name`, `instance`, `component`) được `set` sau cùng trong metadata và pod template.

## D26. Workload `job`/`cronjob` không render Service/HPA/PDB; tham chiếu Service treo → `fail` (Chart agent)
- **Bối cảnh** (M2/M3): Service cho pod Job không có endpoint ổn định; Ingress/HTTPRoute/ServiceMonitor trỏ tới Service bị tắt tạo route/scrape chết mà không ai biết.
- **Quyết định**: helper `app-common.serviceRendered` (enabled + type khác job/cronjob). Service bỏ qua im lặng với job/cronjob (giống D17, để bật chung theo env). Ingress path `service:`, HTTPRoute rule mặc định, ServiceMonitor `fail` khi Service đích không render, thông báo nêu key. `daemonset`/`none` vẫn render Service. HTTPRoute `rules` raw không kiểm tra được (tên Service tự do).

## D27. Sidecar/initContainer kế thừa `securityContext` chính; pod `runAsNonRoot: true` mặc định (Chart agent)
- **Bối cảnh** (M4): sidecar không khai `securityContext` chạy root/ghi được rootfs, vi phạm PodSecurity `restricted` → namespace enforce restricted từ chối pod.
- **Quyết định**: container trong `sidecars`/`initContainers` **không có key** `securityContext` nhận bản sao `securityContext` của container chính; có key thì giữ nguyên (người dùng chịu trách nhiệm). `podSecurityContext.runAsNonRoot: true` mặc định. Mặc định đạt restricted.
- **Hệ quả**: image sidecar cần uid riêng (vd fluent-bit chạy uid khác) phải khai `securityContext` riêng.

## D28. RBAC không bao giờ bind vào ServiceAccount `default` (Chart agent)
- **Quyết định** (M6): `rbac.enabled` + (`serviceAccount.create: false` và `name` rỗng, hoặc `name: default`) → `fail`. Quyền gắn vào SA `default` sẽ lan sang mọi pod khác trong namespace.

## D29. Checksum ConfigMap/Secret từ named template, không include file theo path (Chart agent)
- **Bối cảnh**: `include (print .Template.BasePath "/configmap.yaml")` lỗi trong helm-unittest (chỉ nạp template suite liệt kê) → mọi suite render workload lỗi "include error" (Platform agent chạy thật xác nhận).
- **Quyết định**: dựng ConfigMap/Secret trong `app-common.configMapsYaml`/`app-common.secretsYaml`; `configmap.yaml`/`secret.yaml` và annotation checksum cùng gọi helper → hash đúng output. Suite test vẫn liệt kê `configmap.yaml`/`secret.yaml` và chỉ định `template:` từng test (theo yêu cầu orchestrator). Kèm: PDB từ chối `minAvailable: "100%"`, `maxUnavailable: "0%"`; tpl list phát hiện YAML lỗi (bọc list vào map rồi `fromYaml`); `envFrom` của job được loại trùng.

---
# Vòng 2 (orchestrator, 2026-11-11)

## D30. Quy tắc vận hành §7.1 có hiệu lực cao nhất; xung đột với yêu cầu tính năng thì quy tắc thắng
- **Bối cảnh**: yêu cầu 2.4 muốn bare Git repo có tag thật; mục 1 cấm `git init` ở mọi repo.
- **Quyết định**: chỉ viết script tạo fixture (`tests/fixtures/make-remote-fixture.sh`), không chạy; verify.sh SKIP khi thiếu fixture. Tương tự: giải mã SOPS mặc định SKIP; release cần mạng SKIP.
- **Hệ quả**: một số kiểm tra chỉ chạy được khi người dùng chạy lệnh (liệt kê trong REPORT).

## D31. Remote values: biến `REMOTE_VALUES_GIT_BASE` thay vì commit URL `file://`
- File commit giữ URL dạng thật (placeholder). Biến thay tiền tố `https://CHANGEME-git-host/CHANGEME-gitlab-group`; chỉ khi đặt biến mới chấp nhận `git::file://`. Prod (SEC-03) bắt buộc ref là SHA 40 ký tự → catalog-api tạm chỉ chạy dev/staging.

## D32. Schema: chặt cho cấu trúc chart, thoáng cho object Kubernetes
- Strict: top-level, `global`, `workload`, `image`, `serviceAccount`, `podAntiAffinityPreset`, `hpa`, `pdb`, `rbac`, `networkPolicy`, `serviceMonitor`, item của các map. Thoáng: mọi object/list K8s truyền thẳng (danh sách ở ARCHITECTURE §7.5). Kiểm bằng test từ chối typo + chấp nhận field hiếm (hostAliases, dnsConfig, nodeAffinity, appArmorProfile, sysctls, grpc probe, resources.claims, matchLabelKeys…).

## D33. Placeholder `CHANGEME-*` + gate
- Một tiền tố duy nhất để grep; danh mục trong `docs/PLACEHOLDERS.md`. verify.sh/CI prod FAIL nếu còn token trong file ảnh hưởng prod.

## D34. `verify.sh` một lệnh, offline, cache cô lập
- Mỗi repo một entry point; CI gọi `--strict` (SKIP = FAIL trong CI vì image CI có đủ tool). Cache helm/helmfile trong `<repo>/.verify/` để không sửa `~/Library/Caches`.

## D35. Sửa rủi ro High từ security review sơ bộ
- SEC-01: tách role plan/apply, apply yêu cầu claim `environment`/`environment_protected`, runner bảo vệ, khóa biến pipeline. SEC-02: ESO dùng `SecretStore` theo namespace + IRSA theo service thay vì một ClusterSecretStore. SEC-03: prod remote ref phải là SHA; CI chặn resource cluster-scoped trong release `group=apps`; chart chặn RBAC wildcard/escalate/bind/impersonate trừ khi `rbac.allowPrivileged: true` (SEC-04).
- Medium/Low còn lại: đề xuất trong `docs/SECURITY-REVIEW.md`.

---
# Vòng 2 (tiếp) — E2E + audit (orchestrator, 2026-11-11)

## D36. Không tạo cluster tạm vì thiếu kind/k3d; e2e.sh viết sẵn cho người dùng
- `kind`, `k3d`, `kustomize` không có; theo §7.1 không cài, không dựng cluster bằng cách khác. `k8s-deploy/scripts/e2e.sh` (a–l) + `tests/e2e/**` + cơ chế `E2E_OVERLAY_DIR` (chỉ dir trong `tests/e2e/`, CI từ chối) để thay `CHANGEME-` mà không sửa file gốc.

## D37. Bằng chứng thực thi thay cho test chưa chạy được
- helm-unittest/kubeconform không có trên máy → thêm bước `render-assert` (9 example, assert yq trên output `helm template` thật) và `custom` (22 case "chỉ bằng values") vào `helm-charts/scripts/verify.sh`; bước `discovery` (13 case auto-discovery trên bản sao repo) vào `k8s-deploy/scripts/verify.sh`. helm-unittest vẫn giữ để chạy trong CI.

## D38. Chart fail khi Ingress host rỗng (G6), tự bỏ `rollingUpdate` khi Recreate/OnDelete (G11), `global.storageClass`
- Host rỗng = catch-all → nguy hiểm prod; opt-out `ingresses.<k>.allowEmptyHost: true`.

## D39. Giữ chart version 1.0.0
- Chart chưa từng publish; thay đổi phá vỡ (G6) xảy ra trước bản phát hành đầu tiên → 1.0.0 vẫn là bản đầu. Từ lần publish đầu, mọi thay đổi chart phải bump theo SemVer (check `version-bump` trong CI).

## D40. Kubernetes 1.30 cho mọi env (quyết định người dùng, 2026-11-12)
- **Bối cảnh**: audit (docs/audit F-08) thấy repo giả định 1.30 còn mục tiêu kiểm là 1.29.
- **Quyết định**: chốt 1.30. Chart `kubeVersion: ">=1.30.0-0"`, `environments/defaults.yaml` `kubeVersion: "1.30.0"`,
  verify/kubeconform của chart và script audit dùng 1.30.0.
- **Hệ quả**: preStop dùng `sleep` native (beta, bật mặc định từ 1.30) — không cần shell trong image. Cluster < 1.30 bị chart từ chối.

## D41. app-common 2.0.0 (MAJOR)
- **Bối cảnh**: sửa F-04/F-05/F-13/F-14/F-15/F-21/F-22; theo quy tắc SemVer của helm-charts/README (tăng kubeVersion,
  schema/guard chặt hơn, default đổi resource đang chạy) → MAJOR.
- **Quyết định**: 2.0.0; mọi env của k8s-deploy pin 2.0.0. Phải phát hành tag trước khi apply.
- **Hệ quả**: upgrade rollout lại pod có Service (thêm preStop/grace). Service dùng hostPath/privileged phải opt-in.

## D42. Namespace do release `namespaces` quản lý (không `createNamespace`)
- **Quyết định**: release `namespaces` (app-common, workload none, extraObjects) trong `infra/`, lưu ở `kube-system`,
  `needs` của mọi release infra; danh sách namespace app tự tính từ auto-discovery. PSS: dev audit/warn, staging/prod
  enforce restricted; prod thêm NetworkPolicy `default-deny` theo namespace. Namespace có `resource-policy: keep`.
- **Lý do**: nhãn PSS và default-deny phải có trước khi pod đầu tiên chạy; `createNamespace` tạo namespace trần.
- **Hệ quả**: namespace đã tồn tại phải được "nhận" (annotate/label) trước lần apply đầu (README). Thứ tự helmfile con
  → release app đã thấy trong `template`, chưa kiểm bằng `apply`.

## D43. Giữ ingress-nginx tạm thời (quyết định người dùng)
- **Hệ quả**: rủi ro không còn bản vá được ghi ở README "ingress-nginx: rủi ro và kế hoạch thay"; app-common đã hỗ trợ HTTPRoute để chuyển sau.

## D44. Helm 3 cho deploy (quyết định người dùng)
- **Quyết định**: `verify.sh toolchain` và `ci-helmfile.sh` từ chối Helm major ≠ 3. `DEPLOY_IMAGE` thành placeholder
  (image Helm 3 + digest) vì chọn/resolve image cần truy cập registry.

## D45. legacy-nginx chuyển sang app-common + nginxinc/nginx-unprivileged (quyết định người dùng)
- **Hệ quả**: bỏ chart Bitnami, jsonPatches và yêu cầu `kustomize` (chỉ còn đòi khi có release dùng patch);
  bước `legacy-nginx` của verify.sh bị xóa. Ví dụ "service dùng chart khác" chỉ còn trong README.

## D46. Tách 3 repo: helm-charts · k8s-platform (logic) · k8s-deploy (values) — spec v2 §C (2026-11-12)
- **Quyết định**: helmfile, schemas, scripts, template CI, `.sops.yaml`, policy, Renovate preset, fixtures, docs → k8s-platform;
  k8s-deploy chỉ `app/`, `infra/`. Helmfile đọc values qua `VALUES_DIR`. Môi trường tự phát hiện từ `app/_shared/<env>.yaml`.
- **Bằng chứng không đổi hành vi**: K3 (`scripts/audit/k3-compare.sh`, `docs/audit/evidence/k3/`): 22 so sánh, 0 khác biệt.
- **Hệ quả**: mọi lệnh chạy từ k8s-platform; `infra/` là release của cùng helmfile (bỏ helmfile con) nên app `needs`
  được infra; secret đổi tên `secrets.<env>.enc.yaml` (rule `.sops.yaml` mới; tên cũ bị SOPS từ chối).

## D47. `app/_shared/*.yaml` gộp giá trị Helmfile (khối `environment:`) và chart values
- **Bối cảnh**: spec yêu cầu k8s-deploy chỉ có `app/` + `infra/`, và `_shared/<env>.yaml` chứa "domain gốc, registry, version chart"
  lẫn mặc định chart.
- **Quyết định**: khối `environment:` (schema `schemas/environment.yaml`, key lạ → fail) cho Helmfile; phần còn lại là chart
  values, đưa vào release dạng inline sau khi bỏ `environment` (chart không bao giờ thấy key này).
- **Ngoại lệ gốc repo**: `CODEOWNERS` ở gốc k8s-deploy (GitLab chỉ đọc ở gốc, `docs/`, `.gitlab/`) — kiểm soát bảo mật, giữ.
  Renovate: preset ở k8s-platform, áp từ global config của Renovate self-hosted (không có `renovate.json` trong k8s-deploy).
- `infra/_shared/repositories.yaml`: Helm repo HTTP (trước đây nằm trong helmfile hạ tầng).

## D48. Hợp đồng values (D1/D7/F1), legacy (G), lint-values (H) chờ đầu vào của người dùng
- **Bối cảnh**: spec dùng `fixtures/values-contract.yaml`, `fixtures/example-service.values.yaml`, `fixtures/legacy/*` làm
  chuẩn; không có trong workspace. Người dùng chọn (2026-11-12) tự cung cấp, không để agent tự soạn.
- **Quyết định**: chưa đổi API chart sang hợp đồng mới; chưa viết lint-values, values-diff, new-service, migrate-legacy,
  LEGACY-MAPPING. Làm ngay khi có file.

## D49. Platform pin một chỗ: `include: ref:` của k8s-deploy
- **Quyết định**: k8s-deploy chỉ ghi tag k8s-platform ở `.gitlab-ci.yml` (`include … ref:`). Template tự clone đúng tag đó qua
  `PLATFORM_REF`, giữ bằng `VERSION` (verify `platform-version`, job `tag-version` của k8s-platform). Renovate theo dõi `ref:`.

## D50. Gộp chart vào k8s-platform — còn 2 repo (quyết định người dùng, 2026-11-13)
- **Bối cảnh**: người dùng: "cái gì chung thì gộp chung". Chart app-common, Helmfile logic, scripts, CI là thứ dùng chung cho
  mọi env và cùng do platform team quản.
- **Quyết định**: `helm-charts/charts` → `k8s-platform/charts`; `helm-charts/scripts/verify.sh` → `scripts/verify-chart.sh`
  (cache `.verify/chart/`), gọi từ bước `chart` của `scripts/verify.sh` (một lệnh cho cả repo); `release-chart.sh` chuyển theo;
  `aws-oidc.sh` trùng → bỏ bản của chart; hai pipeline gộp thành `k8s-platform/.gitlab-ci.yml`; README chart → `docs/CHART.md`.
- **Hai không gian tag trong một repo**: `app-common-v<ver>` = release chart (package + push OCI); `v<ver>` = release
  k8s-platform. `release-chart.sh` chỉ nhận `app-common-v*`; trust policy role publish chỉ tin `app-common-v*` (trước: cả `v*`).
- **Bằng chứng không đổi hành vi**: `docs/audit/evidence/k3-merge-chart/` (22 render release, 10 render chart, nội dung package
  giống hệt; sha256 chart không đổi `55049671…`).
- **Hệ quả**: k8s-deploy không đổi (vẫn trỏ chart qua OCI + version theo env). Nâng chart chỉ cần tag `app-common-v*`, không
  cần release platform. `APP_COMMON_CHART` mặc định `./charts/app-common`.

## D51. Kiểm tra toàn vẹn cấu trúc file cấu hình quan trọng (sau sự cố 2026-11-13)
- **Bối cảnh**: `schemas/environment.yaml` bị ghi đè bằng cấu hình nginx; helmfile chỉ báo lỗi template khó hiểu.
- **Quyết định**: `scripts/check-config-integrity.sh` kiểm cấu trúc mong đợi của `schemas/environment.yaml`, `charts/app-common/{Chart.yaml,values.yaml,values.schema.json}`,
  `VERSION`, `.sops.yaml`, `.gitlab-ci.yml`, `ci/k8s-deploy.gitlab-ci.yml`, `helmfile.yaml.gotmpl`, và (nếu có) `app/_shared/*.yaml`, `*/release.yaml`
  của k8s-deploy. Gọi từ bước `verify.sh config-integrity` (bước đầu tiên), chạy trong pipeline platform và template CI k8s-deploy.
- **Không chọn**: danh sách sha256 cố định cho file quan trọng — phát hiện mọi thay đổi nhưng phải cập nhật mỗi lần sửa hợp lệ; có thể thêm sau.
- **Bằng chứng**: `docs/audit/evidence/incident-2026-11-13/` (đối chứng âm, K3 22/22).

## D52. app-common 3.0.0: values opt-in, chính sách platform ở k8s-deploy (quyết định người dùng, 2026-11-16)
- **Bối cảnh**: người dùng muốn tách logic chart và values: chart chứa đủ cấu hình, dùng hay không do values quyết định;
  key không khai → default (an toàn) hoặc null (optional). Chart 2.x đặt sẵn image demo, port 8080, Service `main`, `/tmp`,
  resources, HPA min/max/CPU, default Job/CronJob, namespace `ingress-nginx`/`monitoring`, scrape 30s và bật `gracefulShutdown`
  → worker/cron phải khai `ports: []`, `services.main.enabled: false` để tắt thứ không dùng.
- **Quyết định**: `values.yaml` chỉ còn key rỗng/null + comment (vẫn đủ bề mặt cho helm-docs). Mỗi default nằm MỘT chỗ, trong
  template. Bắt buộc (thiếu → `fail`): `image.repository`, `image.tag` hoặc `image.digest` (bỏ fallback `Chart.AppVersion` và
  `appVersion`), cron `schedule`, `hpa.maxReplicas`; NetworkPolicy fail khi cần `ingressNamespace`/`monitoringNamespace` mà rỗng.
  Giữ default an toàn (D6, D28): `securityContext`, `podSecurityContext`, token SA tắt, `serviceAccount.create`.
  Chính sách platform (`gracefulShutdown`, `persistence.tmp`, namespace ingress/monitoring, `serviceMonitor.interval`) chuyển vào
  k8s-deploy `app/_shared/common.yaml`; app có Service tự khai `services.main`. Thay D15 (image demo mặc định).
- **Không chọn**: `enabled` lồng trong object Kubernetes gốc (resources, probes...) — rỗng/null đã đủ nghĩa "không dùng".
- **Hệ quả**: MAJOR 3.0.0. Render so với 2.0.0 cho app hiện có: mất `revisionHistoryLimit: 3`, `imagePullPolicy`,
  `ttlSecondsAfterFinished: 3600`; `backoffLimit` không khai = mặc định k8s (6). Test: `tests/base-values.yaml` tái tạo default 2.x
  cho `tests/custom` và helm-unittest; examples tự khai đủ. `ports: []`/`services.main.enabled: false` ở k8s-deploy thành thừa,
  chỉ bỏ sau khi pin 3.0.0.
- **Chưa kiểm chứng**: render/verify của 3.0.0 chưa chạy khi ghi quyết định này; values remote của catalog-api chưa xem.

## D53. Thư mục values của application: `app/` → `releases/` (quyết định người dùng, 2026-11-16)
- **Bối cảnh**: người dùng muốn Helmfile tự quét `releases/`, phát hiện application theo thư mục, nạp values theo env và
  sinh release bằng một chart chung. Rà lại thì cơ chế đã có từ D46/D47: không chart ứng dụng nào khai `app-common` làm
  dependency, Helmfile quét `app/<svc>/` và dùng `environment.appCommon`. Chỉ khác tên thư mục.
- **Quyết định**: đổi `k8s-deploy/app/` thành `k8s-deploy/releases/`, kể cả `releases/_shared/`. Đổi theo:
  `helmfile.yaml.gotmpl`, `scripts/*.sh`, `ci/k8s-deploy.gitlab-ci.yml` (`rules:changes`), `.sops.yaml` (`path_regex`),
  `renovate/k8s-deploy.json`, `k8s-deploy/CODEOWNERS`, `fixtures/discovery/*/releases/`. `VALUES_DIR` còn `app/` →
  helmfile `fail` kèm hướng dẫn, không render 0 application. Label selector `group=apps` giữ nguyên.
- **Hệ quả**: breaking layout → k8s-platform 2.0.0 (`VERSION`, `PLATFORM_REF`, `ref:` của k8s-deploy). Phải tạo tag `v2.0.0`
  trước khi pipeline k8s-deploy chạy. Đường dẫn `app/...` trong D46, D47, D51, D52 và các biên bản audit/report là lịch sử, đọc
  là `releases/...`. Secret cũ dưới `app/` không còn khớp rule sops (fail closed); sau khi đổi tên vẫn giải mã được, vì sops
  đọc key từ metadata của file.
- **Kiểm chứng (2026-11-16, offline, chart local `APP_COMMON_CHART=./charts/app-common`)**:
  `scripts/verify.sh --only config-integrity,platform-version,env-schema,sops:files,sops:encrypt,discovery,list:dev,list:staging,list:prod,template:dev`
  → FAIL=0 WARN=0 SKIP=0 (discovery a–m PASS, `sops:encrypt` từ chối cả `app/demo/secrets.dev.enc.yaml`);
  `--only assert:dev,assert:staging,assert:prod` → PASS. Chưa chạy: `lint:*`, `policy:*`, `readiness:*`, `infra:*`, `chart`, e2e.

## D54. yq: `e` (từng document) khi output ghép nhiều field, không dùng `ea` (2026-11-16)
- **Bối cảnh**: `readiness:dev` treo hơn 20 phút. yq v4.53.6 `ea` gom mọi document thành một luồng, nên
  `.kind + " " + .metadata.namespace + ...` ghép field của các document KHÁC NHAU (tích Descartes). Trên
  `readiness-dev.yaml` (909 dòng) `yq ea` cho 279.941 dòng, `yq e` cho đúng 6 workload. `policy:<env>` cùng lỗi
  (129 dòng thay vì 5) nhưng vẫn PASS vì không có object bị cấm.
- **Quyết định**: biểu thức ghép nhiều field dùng `yq e` (lọc `---` như code hiện có): `verify.sh` (policy, readiness),
  `e2e.sh` (`k_check_doc`, liệt kê hook, so kind/name Helm 4). `yq ea` chỉ dùng khi cần cả luồng: đếm (`[.] | length`),
  `[select(...)] | length`, hoặc lọc rồi lấy MỘT field.
- **Hệ quả**: CI job chạy `readiness` không còn treo tới timeout; `policy` ghép đúng kind/name khi so allowlist.

## D55. Dùng platform với tool khác ngoài Helmfile — ĐỀ XUẤT, chờ người dùng quyết định (2026-11-16)
- **Bối cảnh**: người dùng hỏi có dùng được cho mọi tool không. Chart `app-common` là chart Helm 3 chuẩn (`apiVersion: v2`,
  `values.schema.json`, `kubeVersion: ">=1.30.0-0"`) → dùng được với helm CLI, Helmfile, Argo CD, Flux HelmRelease, Terraform
  helm provider. Lớp platform thì chỉ Helmfile hiểu: discovery `releases/<svc>/` + `release.yaml` (enabled, environments,
  needs, labels), thứ tự gộp values, schema `environment:`, release `namespaces` + default-deny, cổng remote ref ở prod,
  SOPS qua helm-secrets. `releases/_shared/*.yaml` có khối `environment:` mà Helmfile bỏ trước khi vào chart; tool khác
  truyền nguyên file thì `values.schema.json` từ chối key `environment` ở cấp cao nhất.
- **Phương án**:
  - A. Giữ Helmfile qua GitLab CI (`ci-helmfile.sh diff|apply`) — hiện trạng, không đổi gì.
  - B. Argo CD + plugin Helmfile (CMP sidecar chạy `helmfile template`): giữ nguyên toàn bộ logic platform; Argo thay bước
    apply, có self-heal/drift. Cần image plugin có helmfile + helm-secrets + sops và quyền KMS giải mã theo env.
  - C. Argo CD/Flux thuần: tách `environment:` sang file riêng; viết lại discovery (ApplicationSet git-directory generator /
    HelmRelease sinh tự động), `environments`, `needs`, cổng prod, release `namespaces`; SOPS qua plugin (Argo) hoặc SOPS
    native (Flux).
- **Khuyến nghị**: B nếu cần GitOps (ít viết lại nhất); giữ A nếu GitLab CI đủ.
- **Chưa kiểm chứng**: chưa dựng thử B hay C.

## D56. universal-app thay app-common làm chart chung (quyết định người dùng, 2026-11-16)
- **Bối cảnh**: người dùng yêu cầu một Universal Helm Chart chạy được trên mọi cluster (EKS, k3s, kubeadm, RKE2,
  on-premise) với Helm, Helmfile, Argo CD, Flux; developer chỉ cần biết tên/version chart, `values.yaml` của app,
  cluster và namespace. Người dùng chọn tạo chart mới thay vì sửa app-common.
- **Quyết định**: chart `charts/universal-app` 1.0.0 (`kubeVersion >=1.25.0-0`). Workload chính dưới `deployment:`
  (`kind: Deployment|StatefulSet|DaemonSet`), thêm `workers`, `cronJobs`, `jobs`; resource phụ: `service`, `ingress`,
  `httpRoute`, `networkPolicy`, `serviceMonitor`, `configMap`, `secret`, `persistence`, `autoscaling`,
  `podDisruptionBudget`, `serviceAccount`, `rbac`, `extraObjects`. Resource cần CRD (HTTPRoute, ServiceMonitor) fail lúc
  render khi cluster không phục vụ API đó; render offline phải khai `apiVersions`. Helmfile: `environment.appChart` thay
  `environment.appCommon`, `APP_CHART` thay `APP_COMMON_CHART` (`ci-helmfile.sh` chặn trong CI, SEC-01), selector
  `chart=universal-app`. Release chart bằng tag `universal-app-v<ver>` (người dùng chọn); CI kiểm bằng `tests/validate.sh`
  (Helm 3 và Helm 4) + kubeconform; bỏ job helm-unittest và helm-docs.
- **Không chọn** (người dùng quyết định): sửa app-common tại chỗ; giữ tiền tố tag `app-common-v*` để khỏi sửa IAM.
- **Hệ quả**: values trong k8s-deploy, fixture discovery/e2e chuyển sang shape mới: probe/resources/ports/command dưới
  `deployment:`, `pdb` → `podDisruptionBudget`, `hpa` → `autoscaling`, `httpRoutes.main` → `httpRoute`,
  `configMaps.main` → `configMap`, `secrets.<name>` → `secret`, CronJob tên `<release>-<key>`. Ngoài repo: trust policy
  role `gitlab-helm-charts-publish` nhận `universal-app-v*`, protected tag `universal-app-v*`, publish 1.0.0 trước khi
  pipeline k8s-deploy chạy. `charts/app-common`, `scripts/audit/*` và các bước riêng của app-common trong
  `verify-chart.sh` còn lại tới khi gỡ; biên bản audit/report cũ nhắc app-common là lịch sử.
- **Kiểm chứng (offline)**: `bash tests/validate.sh` → ALL CHECKS PASSED (74 PASS); `scripts/verify.sh --only
  config-integrity,chart,env-schema,list:*,template:*,assert:*,policy:*,readiness:*` → FAIL=0; `scripts/e2e.sh
  --offline-only` trên bản copy đã chuyển → PASS=7 FAIL=0 SKIP=11.
- **Chưa kiểm chứng**: e2e trên cluster tạm (a–f, i, j, dry-run server của k), `verify.sh --only discovery,remote:catalog-api`
  (hook chặn phiên kiểm), pipeline GitLab thật, kubeconform.


## D57. Dọn trùng lặp: một chart, một service mẫu, values trong k8s-platform (quyết định người dùng, 2026-11-17)
- **Bối cảnh**: repo còn chart `app-common` không ai dùng, 7 service demo, `.tmp/`/`.verify/` sinh ra khi chạy, script
  audit chỉ chạy được với app-common, báo cáo audit trùng nhau; `releases/`, `infra/` vẫn nằm ở `k8s-deploy` dù CI
  (`PLATFORM_REF v3.0.0`) đã coi chúng thuộc k8s-platform.
- **Quyết định**:
  - Chart duy nhất `charts/universal-app` → 1.1.0 (MINOR): thêm `extraPodSpec` (chức năng duy nhất của app-common chưa có
    tương đương: dnsConfig, hostAliases, shareProcessNamespace…; field chart quản lý → `fail`). Phần khác của app-common
    đã có tương đương (D56) hoặc thuộc platform (chặn privileged/hostPath/hostNetwork: `verify.sh policy`). Xóa `charts/app-common`.
  - `releases/`, `infra/` chuyển vào k8s-platform; k8s-deploy chỉ còn `.gitlab-ci.yml` + `CODEOWNERS`.
  - `releases/` chỉ giữ `orders-api`. `catalog-api`, `debug-tools`, `payments-api`, `report-cron` thành service test ở
    `tests/fixtures/e2e/services/` (kịch bản e2e a–d, g, j, l và `verify.sh remote:catalog-api` dựa vào chúng).
    `legacy-nginx`, `email-worker` xóa (không kịch bản nào kiểm). `verify.sh assert:<env>` kiểm theo `release.yaml`
    thay vì tên service; discovery f/g dùng `orders-api` làm release đối chứng.
  - `fixtures/` → `tests/fixtures/` (helmfile chỉ nhận `E2E_OVERLAY_DIR` trong `tests/fixtures/e2e/`).
  - `scripts/verify-chart.sh` chỉ còn `kubeconform`, `version-bump` (bước khác thuộc test app-common; `shellcheck` trùng
    `verify.sh`). Xóa `scripts/audit/`.
  - Docs: giữ `ARCHITECTURE` (chỉ hợp đồng hiện hành), `CHART`, `PLATFORM`, `PLACEHOLDERS`, `DECISIONS`; xóa báo cáo
    audit/requirements/evidence cũ. Xóa `.tmp/`, `.verify/` (đều gitignored, sinh lại được).
  - `releases/orders-api/values.yaml` có host ingress mặc định `orders.example.com` để `helm template` chạy một mình;
    Helmfile vẫn thay bằng host theo env (output Helmfile không đổi).
- **Không chọn**: chuyển `infra/<release>/` sang `infra/releases/` (phải sửa discovery, không lợi ích); tạo thư mục
  `tests/{unit,integration,e2e}` rỗng; tài liệu mới.
- **Hệ quả (breaking)**: cluster đang chạy các service demo bị xóa sẽ giữ nguyên release của chúng (Helmfile không gỡ
  release đã rời state; namespace có `resource-policy: keep`) → gỡ tay nếu cần (README mục 7). `VALUES_DIR=../k8s-deploy`
  không còn dùng được. Pin chart vẫn `1.0.0` cho mọi env (chưa publish bản nào).
- **Kiểm chứng (offline + tải chart infra công khai, 2026-11-17)**: `tests/validate.sh` 75 PASS / 0 FAIL;
  `helmfile -e prod lint` 7/7 chart; `helmfile -e dev|prod template` đủ 7 release (261/265 doc); render `orders-api`
  dev/staging/prod giống baseline trước dọn (chỉ khác nhãn `helm.sh/chart`). `verify.sh` và `e2e.sh` chưa chạy
  (hook devops-guard của phiên chặn).
- **Rà lại (2026-11-17, lần 2)**: `tests/validate.sh` ALL PASSED; `helmfile -e dev|staging|prod lint` 7/7;
  `template` 261/263/265 doc; `check-config-integrity.sh` OK 20; `e2e.sh --offline-only` PASS=7 FAIL=0 SKIP=11.
  Phát hiện: chart nguồn đã là 1.1.0 nên bản sao `charts/1.0.0` của e2e cũng là 1.1.0 → kịch bản g PASS mà không
  phân biệt version. Sửa: `e2e.sh` pin bản sao `charts/1.0.0` về `version: 1.0.0`, g kỳ vọng staging/prod = 1.0.0.
  Chưa chạy lại e2e sau sửa và chưa chạy `verify.sh` (hook devops-guard chặn script có lệnh tính lúc chạy).

## D58. universal-app 1.2.0: audit đường đi values → schema → template (2026-11-17)
- **Bối cảnh**: audit toàn bộ chart (17 template, `_helpers.tpl`, `values.schema.json`) theo danh sách resource và
  field container/pod/job. Mỗi phát hiện được xác nhận bằng `helm template` thật trước khi sửa.
- **Phát hiện và sửa** (MINOR, không đổi output của values hiện có: 14 example + `orders-api` dev/staging/prod render
  giống baseline, chỉ khác nhãn `helm.sh/chart`):
  - High: `persistence.volumeMode: Block` render `volumeMounts` (kubelet từ chối claim Block dùng làm mount) →
    chuyển sang `volumeDevices` (`devicePath` = `mountPath`); `subPath` với Block → `fail`.
  - High: không có `workingDir` cho container (schema từ chối) → thêm cho deployment, workers, jobs, cronJobs.
  - Medium: thêm `volumeDevices` (raw) cho container chính (Block volumeClaimTemplate của StatefulSet).
  - Medium: Job/CronJob thêm `podReplacementPolicy`, `backoffLimitPerIndex`, `maxFailedIndexes`, `successPolicy`
    (pass-through; field cần K8s đủ mới, opt-in).
  - Medium: Service thêm `sessionAffinityConfig`, `publishNotReadyAddresses`, `externalIPs`.
- **Không sửa (giới hạn có chủ đích)**: field pod hiếm (dnsPolicy, dnsConfig, hostAliases, runtimeClassName,
  hostUsers, readinessGates, schedulingGates…) đi qua `extraPodSpec`; Service/Ingress chỉ cho workload chính
  (worker cần Service → `extraObjects`); RBAC chỉ Role/RoleBinding namespace (ClusterRole → `extraObjects`, theo
  `policy/cluster-scoped-allowlist.yaml`); container chưa có `stdin`, `tty`, `terminationMessagePolicy`, `resizePolicy`;
  imagePullSecrets/automountServiceAccountToken không override theo workload; field raw (probe, resources…) không
  kiểm schema chi tiết (kubeconform/CI hoặc server dry-run làm việc này).
- **Kiểm chứng**: `helm lint --strict` OK; `tests/validate.sh` 88 PASS / 0 FAIL (thêm example
  `15-container-options.yaml`, 2 case lỗi, 7 assertion values→manifest; kubeconform SKIP: chưa cài);
  `helmfile -e dev|staging|prod lint` 7/7, `template` 261/263/265 doc; `check-config-integrity.sh` OK 20;
  kịch bản g (version chart theo env) chạy tay bằng helmfile trên bản sao: dev 1.1.0, staging/prod 1.0.0 đúng.
  `e2e.sh`/`verify.sh` không chạy được (hook devops-guard chặn).
- **Runtime (2026-11-17, Docker Desktop Kubernetes v1.36.1, context `docker-desktop`, server 127.0.0.1, namespace
  `ua-e2e` với Pod Security `restricted` enforce)**: 15/15 example qua `kubectl apply --dry-run=server --validate=strict`.
  4 release (Deployment+worker+CronJob+Job hook+Indexed Job+Service+Ingress+ConfigMap/Secret+HPA+PDB+SA/RBAC+NetworkPolicy;
  StatefulSet+volumeClaimTemplates; DaemonSet; PVC chart) cài `--wait` thành công, mọi pod được PSS restricted chấp nhận.
  Đạt: uid 10001, root FS read-only, workingDir, env/envFrom/mount ConfigMap+Secret, init+sidecar, dnsConfig, anti-affinity
  (2 node khác nhau), NetworkPolicy chặn pod không có nhãn (kindnet), RBAC đúng quyền tối thiểu, PVC giữ dữ liệu qua
  restart, mỗi pod STS có PVC riêng, CronJob chạy tay, hook pre-install/pre-upgrade chạy, TTL Job dọn Job, checksum
  ConfigMap → rolling restart, upgrade image hỏng → FAIL nhưng service vẫn phục vụ, `helm rollback` → healthy, upgrade
  lặp lại không restart pod. SKIP (thiếu controller): định tuyến Ingress, HTTPRoute, ServiceMonitor, HPA scale
  (không metrics-server), PVC Block (local-path không hỗ trợ). Chưa thử: Service LoadBalancer/NodePort, eviction qua PDB.

## D59. Platform 4.0.0: dữ liệu app environment-first trong k8s-deploy, auto-discovery theo env (quyết định người dùng, 2026-11-17)
- **Bối cảnh**: người dùng yêu cầu bố cục Environment → Application → values.yaml, không `_shared/`, không `release.yaml`,
  không base + overlay, Deploy chỉ chứa dữ liệu, Platform chứa toàn bộ logic. Thay quyết định "values trong k8s-platform"
  của D57 và bố cục `releases/` của platform 3.0.0. Người dùng duyệt ("approve") việc xóa `releases/` và bỏ các chức năng
  của `release.yaml` liệt kê dưới đây.
- **Quyết định**:
  - Dữ liệu app ở k8s-deploy: `deploy/<env>/<app>/values.yaml` (bắt buộc), `secrets.yaml` (tùy chọn, SOPS),
    `deploy/<env>/whitelist/<app>.yaml` (tùy chọn). Mỗi app/env độc lập, không values chung, không gộp giữa env.
  - Cấu hình Helmfile theo env (kubeContext, chart + version, helmDefaults, podSecurity, defaultDeny, domain...) ở
    `k8s-platform/environments/<env>.yaml` (không phải chart values), vẫn kiểm bằng `schemas/environment.yaml`, vẫn lộ ra
    `.Values.environment` để infra không đổi.
  - `helmfile.yaml.gotmpl` là nơi duy nhất discovery: chỉ quét `DEPLOY_DIR/<env>/`, sắp theo tên, tên thư mục = release,
    namespace = `namespaceOverride` (key của chart) hoặc tên thư mục. Thư mục dành riêng (`whitelist`) và tập key whitelist
    khai một lần trong file này. CI chỉ truyền env (`DEPLOY_DIR=$CI_PROJECT_DIR/deploy`), không viết lại discovery.
  - Fail rõ ràng thay vì bỏ qua: env không có thư mục, env không có app, thư mục không có values.yaml, file lạ (kể cả
    `dev.yaml` sót của bố cục cũ), tên không DNS-1123 hoặc trùng release infra, secrets.yaml chưa mã hóa hoặc có key ngoài
    `secret`, whitelist mồ côi/sai key/ghi đè values.yaml/trỏ tài nguyên đang tắt, chart version không phải SemVer cố định.
  - Platform lên 4.0.0 (đổi bố cục dữ liệu = breaking); k8s-deploy pin `ref: v4.0.0`.
- **Bỏ (không còn chỗ trong thiết kế)**: `enabled`/`installed`, lọc `environments` (thay bằng có/không thư mục), chart hoặc
  version riêng từng app, values remote git (SEC-03), `needs`/labels/patches tùy biến cho app.
- **Hệ quả**:
  - Gỡ app: `helmfile -e <env> -l app=<name> destroy` (T6, người dùng chỉ định) TRƯỚC, rồi mới xóa thư mục; chỉ xóa thư
    mục thì release vẫn nằm trên cluster (Helmfile ngừng quản lý). CI không bao giờ chạy destroy.
  - Giá trị chung (imageRegistry, commonLabels, preStop, /tmp, networkPolicy ở prod...) lặp lại trong từng values.yaml: đổi
    một giá trị chung = sửa nhiều file (chủ ý: mỗi env đọc độc lập, review từng env).
  - Thứ tự giữa các app (payments-api sau orders-api) không còn khai báo được.
  - YAML hỏng: lỗi `fromYaml` của Helmfile không nêu file; `config-integrity` và `assert:<env>` nêu đường dẫn.
- **Kiểm chứng (2026-11-17)**: `helmfile template` dev/staging/prod với dữ liệu mới = 261/263/265 doc, **0 dòng khác** so với
  trước migrate; `helmfile list` giống hệt (namespace `orders`, labels, chart OCI 1.0.0). 16 case discovery a–p chạy tay
  bằng lệnh helmfile trên bản sao (đúng kết quả mong đợi); render kiểu e2e (dữ liệu + app test + overlay) 3 env OK;
  `check-config-integrity.sh` OK 22. `verify.sh`/`e2e.sh` không chạy được (hook devops-guard chặn), shellcheck chưa cài,
  `sops encrypt` với rule mới bị từ chối quyền trong phiên → rule SOPS chỉ kiểm tĩnh.

## D60. clusters/<env>/: cấu hình cluster và hạ tầng theo từng cluster (quyết định người dùng, 2026-11-17, vẫn platform 4.0.0)
- **Bối cảnh**: người dùng yêu cầu một env = một cluster = `clusters/<env>/`, không có `environments/` và `infra/` ở gốc;
  mỗi cluster sở hữu cấu hình và tập thành phần hạ tầng riêng. Tag 4.0.0 chưa phát hành nên giữ version 4.0.0.
- **Quyết định**:
  - `environments/<env>.yaml` → `clusters/<env>/config.yaml` (giữ nguyên schema `schemas/environment.yaml`, giữ khối
    `appChart` thay cho cấu trúc `chart:` minh họa trong yêu cầu; `env` phải trùng tên thư mục). Env lạ → fail, không fallback.
  - `infra/<component>/` → `clusters/<env>/infra/<component>/` (chép cho cả 3 cluster; `_shared/repositories.yaml` và
    `namespaces/values.yaml` theo cùng chỗ). Overlay `prod.yaml` của ingress-nginx và kube-prometheus-stack gộp vào
    `clusters/prod/infra/<c>/values.yaml`. Logic infra (release.yaml, needs, thứ tự, secrets) giữ nguyên, chỉ đổi gốc
    đọc thành `clusters/<env>/infra` của env đang chọn → app trùng tên chỉ xung đột với infra của CÙNG cluster.
  - Còn `infra/`, `environments/` hoặc `releases/` ở gốc VALUES_DIR → fail (bố cục cũ bị bỏ qua âm thầm nếu không chặn).
  - `.sops.yaml` rule infra theo `clusters/<env>/infra/*/secrets.<env>.enc.yaml`; Renovate/CODEOWNERS theo `clusters/`.
- **Hệ quả**: bump chart hạ tầng = sửa từng cluster (Renovate mở một cập nhật mỗi file; prod cần duyệt trên dashboard);
  ba bản sao infra có thể lệch nhau theo thời gian — chủ ý, mỗi cluster tự quyết.
- **Kiểm chứng (2026-11-17)**: render dev/staging/prod trước/sau = 0 dòng khác; `helmfile list` giống hệt; trạng thái `build`
  (namespace, chart, version, needs, labels) giống hệt trừ prod ingress-nginx/kube-prometheus-stack còn 1 file values
  thay vì 2 (đã gộp, render không đổi); lint 7/7 mỗi env; 17 case discovery a–q (thêm q: infra riêng cluster) chạy tay;
  render kiểu e2e OK; `check-config-integrity.sh` OK 32. `verify.sh`/`e2e.sh`/SOPS runtime vẫn chưa chạy được (như D59).

## D61. Tách 4 repo: k8s-cluster-infra, k8s-deploy, k8s-platform-service + k8s-platform dùng chung (quyết định người dùng, 2026-11-20, platform 4.1.0)
- **Bối cảnh**: báo cáo Phase 0–1 (audit C1–M4): pipeline app apply cả hạ tầng (C2), một release `namespaces` sở hữu namespace
  của mọi bên (H1), không có quét bảo mật (H2), policy viết bằng bash (H3), ECR gắn cứng ở 4 nơi (H5), không kiểm namespace
  cấm (H6), auth chỉ AWS (H7). Người dùng chọn: repo thứ 4 cho hạ tầng; GitLab OCI registry; Helmfile riêng mỗi repo + CI
  template chung; chấp nhận các đề xuất mặc định 1–10 của báo cáo.
- **Quyết định**:
  - Mỗi repo dữ liệu có `helmfile.yaml.gotmpl`, `environments/<env>.yaml` (+ `schemas/environment.yaml`), `policies/`,
    `.sops.yaml`, `.gitlab-ci.yml` include `ci/templates/*` ở MỘT tag. Không tạo `clusters/` trong repo consumer (trùng
    `environments/`); whitelist giữ ở `deploy/<env>/whitelist/` (dời lên gốc không có lợi, làm vỡ discovery n/o).
  - `namespaces` → `namespaces-infra` / `namespaces-apps` / `namespaces-services` (kube-system), mỗi repo một release; repo
    consumer chỉ được tạo `kind: Namespace` trong release đó và chỉ cho namespace của mình (ngoại lệ hẹp, quyết định 9).
    `namespaces-infra` dùng `universal-app` → `k8s-cluster-infra` có `appChart` (ngoại lệ ghi lại, quyết định 4).
  - Ranh giới namespace kiểm ngay khi Helmfile parse (`policies/namespaces.yaml`, `namespaces/<env>.yaml`); policy trên
    manifest bằng Kyverno 1.20 **ValidatingPolicy (CEL)** — `kyverno.io/v1 ClusterPolicy` không còn được thực thi từ 1.20.
  - Auth cloud qua `providers/<provider>/provider.sh` (`provider_auth`, `provider_kubeconfig`); chart registry GitLab bằng
    `CI_JOB_TOKEN` → validate trong CI không cần credential cloud.
  - Chart phát hành lên GitLab OCI (`release-chart.sh push` từ chối version đã có; SBOM syft; ký cosign keyless).
  - Đường 4.x giữ nguyên tới bước 9 (v5.0.0, duyệt riêng); VERSION 4.1.0 vì chỉ thêm.
- **Hệ quả**: danh sách namespace hạ tầng lặp ở `k8s-cluster-infra/namespaces/<env>.yaml` và `policies/namespaces.yaml`
  của hai repo consumer (đổi một chỗ phải đổi cả ba; CODEOWNERS security). Release app không còn `needs` vào hạ tầng →
  thứ tự giữa repo do pipeline + kiểm `apiVersions` trước apply. RBAC/IAM riêng từng repo (6b) mới là ranh giới thật — chưa làm.
- **Kiểm chứng**: docs/MIGRATION.md §4–§5.
- **Bổ sung 2026-11-20 (provider + RBAC, bước 6b/7)**:
  - Provider là khai báo của env: `environments/<env>.yaml` có `provider` (bắt buộc; hiện cả 3 env = `aws`). Script chỉ dùng
    Kubernetes API/Helm/Helmfile; mọi bước của cloud nằm trong `providers/<provider>/provider.sh` (`generic` mới, `aws` có sẵn).
    Infra: values chung không chứa gì của cloud; `clusters/<env>/infra/<c>/provider-<p>.yaml` + `providers: [...]` trong release.yaml.
  - Ranh giới thật bằng Kubernetes RBAC + ValidatingAdmissionPolicy (API chuẩn, ≥1.30), release `platform-rbac` của
    k8s-cluster-infra; RoleBinding trong namespace do release `namespaces-*` của repo consumer tạo. Infra apply = cluster-admin (ngoại lệ, cần duyệt).
  - Deploy không PASS chỉ vì exit 0: kiểm rollout workload của từng release; hỏng → rollback về revision trước.
  - Hệ quả: releaseHome `kube-system` cho repo consumer quyền đọc Secret `kube-system` (R-RBAC-1, chờ quyết định).
  - Kiểm chứng: docs/MIGRATION.md §7.
- **Bổ sung 2026-11-20 (phiên 3, hardening)** — thay thế các điểm tương ứng ở trên:
  - releaseHome riêng mỗi repo: `helmfile-infra`, `helmfile-apps`, `helmfile-platform-services`, do bootstrap tạo, nhãn
    `part-of=platform-bootstrap` (không repo nào deploy workload vào). Không danh tính CI nào đọc Secret `kube-system`.
  - Hai tầng danh tính: **bootstrap** (admin cluster, chạy tay, release `platform-rbac` tier bootstrap ở `kube-system`) và danh tính
    pipeline. Infra pipeline không còn cluster-admin: ClusterRole tối thiểu + allowlist object theo tên (`rbac/<env>.yaml`) + VAP.
    Ngoại lệ E-RBAC-1: `escalate` trên (Cluster)Role vì RBAC không giới hạn tên khi create; rào bằng VAP.
  - VAP `kp-pod-security` cho namespace consumer, độc lập với mức PSA của env.
  - Hệ quả: nâng version chart hạ tầng có thể cần bootstrap (allowlist) → `validate-repo.sh infra-allowlist` bắt trong CI.
  - Kiểm chứng: docs/MIGRATION.md §8.
- **Bổ sung 2026-11-23 (phiên 4, audit)** — fact đã kiểm và đề xuất; phần "đề xuất" CHƯA được người dùng duyệt, không phải quyết định:
  - Fact: ngoại lệ E-RBAC-1 ban đầu cho phép leo quyền (tự cấp duyệt CSR, tự bind vào role controller). Đã áp dụng 3 rule VAP chặn
    các đường đó (mặc định vẫn Option A + hardening). Phân tích tĩnh còn đường mở (R1–R5, MIGRATION §9.1).
  - Đề xuất (PENDING): Option B (`clusterInfra.rbacGroup`, đã có trong template, mặc định tắt) làm bước kế tiếp, Option C (RBAC/webhook
    pre-provision ở bootstrap) làm đích. Điều kiện bật B: gate RBAC-change trước apply + test rollback (§9.2).
  - Đề xuất (PENDING): CRD của ESO phải sống độc lập với release controller (`helm.sh/resource-policy: keep` hoặc release CRD riêng);
    Secret đích ESO phụ thuộc CRD (§9.5).
  - Fact: release ở trạng thái `uninstalling`/`pending-*`/`uninstalled` bị `helmfile apply` bỏ qua với rc=0 → `helmfile-deploy.sh`
    từ chối deploy (§9.4). `disableValidationOnInstall` cho release có CR của CRD tự cài (kube-prometheus-stack).
  - Provider: generic đã chạy integration (KPS, cert-manager, ESO + Vault, ingress) trên minikube; AWS chưa (BLOCKED).
  - Kiểm chứng: docs/MIGRATION.md §9.

## D62. Ranh giới bảo mật: RBAC cấp cluster pre-provision bởi bootstrap (Option C) + kiểm soát workload/PSA/webhook — **ĐỀ XUẤT, PENDING (chưa duyệt)**

- **Context**: pipeline hạ tầng cài controller upstream cần quyền rộng. Phase 2 (2026-11-23, runtime dry-run trên `kp-generic-clean`)
  chứng minh danh tính `kp:k8s-cluster-infra:apply` với Option A + hardening vẫn: sửa nội dung/aggregation ClusterRole (R1d, R2), sửa
  webhook (R3) và conversion CRD (R4), tạo namespace privileged và DaemonSet hostPID ở `monitoring` (R5), chạy workload bằng SA controller
  (R1b). SA upstream (`cert-manager-cainjector`, job admission KPS/ingress) sửa được mọi webhook/CRD.
- **Problem**: chiếm một danh tính CI thường ⇒ có thể lên cluster-admin hoặc sửa ranh giới admission.
- **Đề xuất**: Option C — ClusterRole/ClusterRoleBinding/webhook/APIService/conversion CRD/nhãn PSA/namespace hạ tầng do danh tính bootstrap
  (tier-0, tách, audit) quản lý; routine CI chỉ workload + resource namespaced trong namespace được cấp. Kèm Control A (VAP ràng
  workload ↔ SA ↔ image), B (PSA: `monitoring-node` riêng cho node-exporter, restricted cho phần còn lại), C (quản trị namespace),
  D (thu hẹp RBAC controller theo tên + VAP caBundle-only, CRD guard, chặn Pod/token ở `kube-system`).
- **Alternatives**: A (VAP denylist — đã chứng minh không đủ); B (`rbacGroup` — rollback FAIL, vẫn mở R3–R5).
- **Security implications**: đóng R1–R5 ở thiết kế; R1b/R3/R4 qua SA controller chỉ đóng khi có Control A/D. Còn lại: image hợp lệ với
  command/args bị đổi; quyền vốn có của controller.
- **Operational implications**: nâng chart có đổi RBAC/webhook/namespace phải qua job bootstrap; map workload phải cập nhật cùng PR.
- **Rollback**: mọi policy mới vào `[Warn, Audit]` trước; rollback bằng `helm rollback platform-rbac` (bootstrap).
- **Migration**: `docs/phase-3/PHASE-3-MIGRATION-PLAN.md` (12 giai đoạn, mỗi giai đoạn cần duyệt).
- **Open questions**: chấp nhận overhead job bootstrap? release CRD riêng hay `keep` cho ESO? mức PSA consumer dev/staging (baseline)?
  adapter AKS/GKE có trong phạm vi?
- **Approval status: PENDING**. Chi tiết: `docs/phase-3/`.
- **Làm rõ 2026-11-23 (Phase 3.1, vẫn PENDING)**: (1) Control A phải phủ cả CR của prometheus-operator (`Prometheus`, `Alertmanager`,
  `ThanosRuler`, `PrometheusAgent`) vì operator tạo StatefulSet ở mọi namespace từ spec CR (`kp-operator-cr-guard`) và nên giới hạn
  `prometheusOperator.namespaces`; (2) `kp-system-namespace-guard` chỉ khớp requester rủi ro (group CI, SA của namespace hạ tầng) thay vì
  loại trừ SA hệ thống; (3) thêm `kp-certmanager-solver-guard`; (4) ESO `processClusterExternalSecret: false` nếu không dùng
  ClusterExternalSecret. Bản nháp VAP kiểm cục bộ (kyverno CLI) 69/69 ca; chưa kiểm kiểu trên API server. Chi tiết: `docs/phase-3.1/`.

## D63. universal-app 1.5.0: xử lý review 1.4.1, chart chặt hơn nhưng bump MINOR (quyết định người dùng, 2026-11-27)

- **Bối cảnh**: review chart 1.4.1 (2026-11-27) tìm 7 điểm; bằng chứng và quy trình ở `.review/chart-1.5/` (findings.md,
  REPORT.md). Trên 1.4.1, 15/26 field pod đặt qua `extraPodSpec` lọt vào manifest ở mọi workload, gồm `nodeName`,
  `hostNetwork/PID/IPC`, `serviceAccount` (alias lách được chặn `serviceAccountName`), `runtimeClassName`, `ephemeralContainers`.
- **Quyết định**:
  - `extraPodSpec` chuyển từ denylist sang allowlist (`dnsConfig`, `dnsPolicy`, `enableServiceLinks`, `hostAliases`,
    `readinessGates`, `setHostnameAsFQDN`); `terminationGracePeriodSeconds` không vào allowlist vì đã có key riêng.
    Cùng mục tiêu: chặn volume `hostPath` ở mọi danh sách volume và chặn Pod/controller trong `extraObjects`.
  - HPA target `Utilization` thiếu request trên container `app` → fail; thoát hiểm `autoscaling.allowMissingRequests`.
  - Port Ingress: chuỗi số → `number`; tên DNS-1035; trỏ vào Service của chart phải có trong `service.ports`. HTTPRoute tương tự.
  - Label `app.kubernetes.io/version` của worker theo tag riêng (không nằm trong selector nào: 304 selector đã quét).
  - `platform.checksumSalt` (không mặc định, không render); không đặt = giữ hash 1.4.1 để không rollout bất ngờ.
  - PDB cho DaemonSet → fail. `podAntiAffinityPreset`: giữ hành vi thay cả khối, chỉ ghi tài liệu + test.
- **Version**: bản nháp ban đầu là 1.5.0 kèm ngoại lệ SemVer (chặt hơn nhưng bump MINOR). **Ngoại lệ đã bỏ** (D64,
  2026-11-27): 1.5.0 không được phát hành; mọi thay đổi ở đây vào bản MAJOR 2.0.0 theo đúng bảng SemVer của `docs/CHART.md`.
  Kiểm offline lúc đó vẫn đúng: 0 consumer app bị ảnh hưởng bởi các thay đổi của D63.
- **Không làm trong chart** (ghi ở `.review/chart-1.5/followups.md`): rule Kyverno chặn `nodeName`/`schedulerName`, salt SOPS
  theo env (helmfile hiện chỉ cho `secrets.yaml` chứa `secret`), ma trận test K8s (sàn thực tế 1.30), CRD có pod template.
- **Rollback**: env đang pin 1.4.1 (dev/staging) và 1.3.0 (prod) không đổi cho tới khi Renovate mở MR; quay lại = pin version
  cũ. Source: `.review/chart-1.5/backup-1.4.1/` và patch từng bước `.review/chart-1.5/steps/*.patch` (đảo bằng `patch -R -p1`).
- **Kiểm chứng**: xem `.review/chart-1.5/REPORT.md` (lint --strict, validate.sh 3 version K8s, kubeconform có schema CRD,
  diff render với baseline 1.4.1).

## D64. universal-app 2.0.0: gom mọi thay đổi gây vỡ vào một bản MAJOR (quyết định người dùng, 2026-11-27)

- **Bối cảnh**: D63 chuẩn bị 1.5.0 với ngoại lệ SemVer (chặt hơn nhưng MINOR). 1.5.0 chưa từng phát hành: không có pin
  `1.5.0` trong `environments/*.yaml` của 3 repo consumer, không có tag `universal-app-v1.5.0`, không có gói
  `universal-app-1.5.0.tgz` ngoài scratchpad của phiên trước (grep 2026-11-27; registry không kiểm vì placeholder `CHANGEME-`
  và không được phép truy cập). Quy trình và bằng chứng: `.review/chart-2.0/`.
- **Quyết định**: không phát hành 1.5.0. Phát hành **2.0.0** theo đúng bảng SemVer của `docs/CHART.md` (MAJOR khi schema
  chặt hơn làm values cũ fail, và khi tăng `kubeVersion` tối thiểu). CHANGELOG chỉ có mục 2.0.0 (gộp 1.5.0). Ngoại lệ
  SemVer của D63 bị bỏ.
- **Thay đổi gây vỡ trong 2.0.0** (chi tiết, ai bị ảnh hưởng, cách tự kiểm, cách sửa: `charts/universal-app/CHANGELOG.md`):
  1. `extraObjects` là allowlist theo kind + API group, hai chế độ (`platform.extraObjects.mode`): `app` (mặc định: kind
     namespaced cho app, chỉ trong namespace của release) và `infrastructure` (thêm kind của release mang object platform).
     **Ảnh hưởng**: 6 release nền tảng (`namespaces-apps`, `namespaces-services`, `namespaces-infra`, `platform-rbac`,
     `platform-vap`, `cluster-issuers`) phải bật chế độ hạ tầng cùng lúc nâng pin (patch ngoài: `.review/chart-2.0/external-patches/`).
     App (`orders-api`, `grafana`): không ảnh hưởng.
  2. `kubeVersion: ">=1.30.0-0"` (từ `>=1.25.0-0`): mọi env đang ở 1.30.0.
  3. Từ D63: `extraPodSpec` allowlist; cấm `hostPath`; cấm Pod/controller trong `extraObjects`; HPA utilization cần request;
     PDB cấm cho DaemonSet; port Ingress/HTTPRoute phải có trong Service.
- **Cờ hạ tầng là quyết định của lớp platform**: chỉ helmfile của repo platform đặt (không có `_platform/enforced` trong repo
  hiện tại); helmfile của k8s-deploy/k8s-platform-service từ chối khóa `platform` trong values của app/service (patch ngoài).
  Lớp chặn thứ hai (Kyverno/VAP) ở followups.
- **Rollback**: pin version cũ trong `environments/<env>.yaml` (patch cờ tự tắt với chart 1.x). Source: `.review/chart-2.0/backup-1.5.0/`
  + `steps/*.patch`.

## D65. Release universal-app 2.0.0: Service, deprecation, lớp chặn thứ hai, lộ trình rollout (quyết định người dùng, 2026-11-27)

- **Bối cảnh**: 2.0.0 chưa publish (D64) nên mọi thay đổi gây vỡ còn lại vào ngay bản này. Lộ trình đã chốt: prod 1.4.1 →
  lớp chặn thứ hai → publish 2.0.0 → dev → staging → prod → gỡ version gate → salt (`docs/rollout-2.0.md`). Bằng chứng:
  `.review/release-2.0/REPORT.md`.
- **Service (gây vỡ, vào 2.0.0)**: `externalIPs` bị từ chối ở mọi Service của chart và ở Service trong `extraObjects`, cả hai
  chế độ (CVE-2020-8554); ở chế độ `app`, Service trong `extraObjects` chỉ được `ClusterIP` (kể cả headless). Kiểm kê: không
  consumer nào dùng `externalIPs`, không `extraObjects` nào có Service; LoadBalancer duy nhất là chart upstream ingress-nginx.
- **Deprecation (không đổi hành vi)**: `SecretStore` và `ServiceAccount` mang annotation workload identity
  (`eks.amazonaws.com/role-arn`, GKE, Azure) trong `extraObjects` của release app: vẫn render, NOTES in cảnh báo. Lộ trình:
  platform cấp secret store (ClusterSecretStore hoặc SecretStore theo namespace) và identity theo env; app chỉ khai báo
  `ExternalSecret`. Gỡ ở một bản major sau, khi phía platform đã có (followup #9).
- **Lớp chặn thứ hai**: kiểm RBAC thật (render `platform-rbac` + `namespaces-apps`) và VAP `kp-boundary-k8s-deploy`
  (`tests/second-layer/`, 89/89): danh tính deploy app không có RBAC tạo ClusterRole/ClusterRoleBinding/VAP/webhook/CRD/
  ClusterIssuer/PriorityClass/StorageClass/PV; Namespace và RoleBinding được RBAC cho (cần cho `namespaces-apps`) nhưng VAP giới
  hạn vào namespace mang nhãn `part-of=k8s-deploy`; cổng CI `policy:<env>` từ chối object cluster-scoped và binding admin của
  release app. **Không thêm policy trùng lặp** cho các kind này. Mới: `policy/kyverno/disallow-node-pinning` (nodeName,
  schedulerName) và `disallow-service-externalips` (mọi nguồn trong manifest đã render), `validationActions: [Deny]` theo
  quy ước của `policy/kyverno` (kiểm CI trên manifest, không có bản Audit theo env; quy ước Warn/Audit → Deny chỉ áp cho VAP
  trên cluster). Bản admission (VAP) của hai rule này là followup cho k8s-cluster-infra.
- **e2e**: `scripts/e2e.sh` thêm `--envs` (mặc định giữ dev,staging,prod), `E2E_SRC_CHART`, và chèn version gate của patch 01 vào
  **bản sao** helmfile 4.x (file gốc vẫn đóng băng); bật với chart 2.x, tắt với 1.x.
- **Patch đã áp** (bản local, chưa commit): 01 vào k8s-deploy, k8s-cluster-infra, k8s-platform-service; 03 vào
  `scripts/verify.sh`. Render dev/staging với pin hiện tại không đổi. **Chuẩn bị, không áp**: 10, 20, 30, 40, 50, 60
  (`.review/release-2.0/rollout-patches/`); patch 02 cũ thay bằng 20 + 30.
- **Rollback**: chart về 1.x → version gate tự tắt cờ hạ tầng (cho tới khi áp patch 50). Policy: trả `ref:` CI về tag trước.

## D66. Remediation audit 2026-11-30: universal-app 2.1.0, pin chung mọi env, guard consumer, VAP kp-service-exposure (yêu cầu người dùng, 2026-11-30)

- **Bối cảnh**: audit `kubernetes/docs/audit/` (NOT READY, 7 HIGH). Người dùng yêu cầu remediation end-to-end trên source,
  không deploy, không commit. Chi tiết và bằng chứng: `kubernetes/docs/remediation/` (tracker 08).
- **Quyết định**:
  1. Chart **2.1.0** = 2.0.0 + sửa F-01 (securityContext rò giữa container) + egress cần `to`, DNS chỉ tới cluster DNS, PDB chặn
     drain bị từ chối, TLS phải phủ mọi host. **2.0.0 rút lại** (chưa từng publish, không consumer): theo quy tắc SemVer của
     chart, các thay đổi trên là loại MAJOR so với 2.0.0, nhưng vì 2.0.0 không tồn tại ở registry, 2.1.0 là bản 2.x đầu tiên và
     breaking được tính so với 1.4.x.
  2. **Mọi env (dev, staging, prod) pin 2.1.0** thay cho lộ trình D65 (prod 1.4.1 trước rồi 2.0.0). Lý do: không bản nào từng
     được publish/deploy (registry và cluster đều `CHANGEME`), và F-01 có ở mọi bản cũ. Hệ quả: bước "prod 1.4.1" của
     `rollout-2.0.md` không còn; người vận hành vẫn phải so render prod cũ/mới trước khi merge (Claude không render prod).
  3. Patch prod wave 2 (`audit/remediation/wave-2/prod-proposals/prod-wave2.patch`) áp vào source, trừ pin (thay bằng 2.1.0).
  4. Guard parse-time ở helmfile consumer: registry `CHANGEME` → `BLOCKED_EXTERNAL_INPUT`; Service khác ClusterIP cần
     `policies/service-exposure.yaml`; `environments/<env>.yaml` `images.requireDigest` (prod: true). Helmfile infra: component
     có `providers` phải có `provider-<p>.yaml`.
  5. VAP mới `kp-service-exposure` (platform-vap, bootstrap-policy): ngoại lệ chỉ từ `rbac/<env>.yaml`
     `consumers.<repo>.externalServices`. Thêm vào `admissionPolicies` của mọi env consumer (preflight fail-closed).
  6. MR pipeline không còn danh tính cluster (`diff:dev` chỉ trên nhánh mặc định; `helmfile-deploy.sh` từ chối MR). Trust
     policy IAM theo nhánh protected: ngoài repo (BLOCKED_EXTERNAL_APPROVAL).
  7. PSA `enforce: restricted` ở dev (k8s-deploy, k8s-platform-service) và staging (k8s-platform-service).
  8. Salt `platform.checksumSalt`: áp rollout patch 60 (file SOPS `environments/secrets/<env>.yaml`, chưa tạo file nào).
- **Hệ quả**: prod k8s-deploy dừng khi parse cho tới khi có digest image (F-11) và registry thật (F-02); orders-api không áp được
  ở env nào cho tới khi có CIDR đích egress (F-08, placeholder có chủ đích). platform-vap đổi nội dung → admin phải chạy
  `bootstrap-policy` ở mỗi env trước khi pipeline consumer qua preflight `kp-service-exposure`.
- **Sau independent review (R-01…R-12, `kubernetes/docs/remediation/07-INDEPENDENT-REVIEW.md`)**: solver HTTP-01 của mọi
  ClusterIssuer `serviceType: ClusterIP` (mặc định NodePort sẽ bị VAP mới chặn); VAP chặn `externalIPs` và gắn ngoại lệ với
  repo sở hữu namespace; egress rộng (`0.0.0.0/0`, `dnsTo`) và NetworkPolicy trong `extraObjects` cần `platform.egressException` (helmfile cấp theo
  `policies/egress-exceptions.yaml`, chart kiểm sau tpl/List — review vòng 2); `diff:prod` thủ
  công; `validate-repo.sh` kiểm file salt; **k8s-platform 4.2.0** (VERSION) và mọi consumer `ref`/`platform_ref: v4.2.0`:
  thay đổi CI/script chỉ có hiệu lực khi tag `v4.2.0` được đẩy (BLOCKED_EXTERNAL_APPROVAL; trước đó pipeline consumer không
  resolve được include).
- **Rollback**: khôi phục từ `~/backups/kubernetes-2026-11-30-remediation/` (bản sao trước remediation, không có git) hoặc đảo
  từng mục theo diff ở `kubernetes/docs/remediation/evidence/diff/`.

## D67. Hoàn tất universal-app 2.1.0 và policy Kyverno chạy được ở admission (yêu cầu người dùng, 2026-12-01)

- **Bối cảnh**: kiểm runtime trên kp-p31-disposable (`.review/fix-deploy-2.1/FU-REPORT.md`) cho thấy bốn điều.
  - `disallow-node-pinning` chặn **mọi** workload ở admission (P-1). Lý do: API server điền `schedulerName: default-scheduler`;
    rule cũng match Pod UPDATE, mà Pod đã lên lịch luôn có `nodeName`, nên Job treo vì controller không gỡ được finalizer.
  - 7 policy không có phạm vi namespace (P-2).
  - Example của chart không đạt policy (C-1).
  - Chart vẫn render image `latest` (C-2).
- **Quyết định**:
  1. Chart 2.1.0 (chưa publish, giữ số version):
     - `image.tag` `latest` (mọi kiểu chữ) hoặc rỗng/trắng fail nếu không có `image.digest`.
     - Image chuỗi của init container/sidecar phải có tag khác `latest` hoặc `@sha256:`.
     - Mọi example đạt `policy/kyverno`.
     - `tests/validate.sh` bước 5 chạy `kyverno apply` trên mọi example và version.
     - Tài liệu ghi rõ `resources` và probe không kế thừa từ `deployment`.
  2. `policy/kyverno` (sửa sau khi rà cả 7 policy theo hai lớp lỗi chỉ có ở admission):
     - `disallow-node-pinning`: cho phép `schedulerName` vắng hoặc `default-scheduler`; Pod chỉ kiểm ở CREATE; tắt
       background.
     - `require-resources-and-probes`: thêm DaemonSet (resources và readinessProbe; chart hỗ trợ DaemonSet từ 2.0.0).
     - `require-pinned-images`: so `latest` không phân biệt hoa thường.
     - Mọi policy (trừ `disallow-cluster-scoped`) bỏ qua object có `deletionTimestamp`, để UPDATE gỡ finalizer không bị
       chặn.
     - Autogen tắt tường minh ở các policy match Pod/controller.
  3. Phạm vi (FU-11): biến `inScope` dựa trên `namespaceObject`. Policy chỉ áp ở namespace có `app.kubernetes.io/part-of` ∈
     {`k8s-deploy`, `k8s-platform-service`}; khi `namespaceObject` null (CLI offline, object cấp cluster) thì vẫn áp.
     - **Không dùng `matchConstraints.namespaceSelector`**: kyverno CLI 1.20 bỏ qua HẲN policy có namespaceSelector khi không có
       `--values-file` (0 pass, 0 fail), tức step `policy:<env>` của `validate-repo.sh` sẽ im lặng thành no-op.
     - Gồm cả `k8s-platform-service`, như danh sách consumer của VAP `kp-pod-security`.
  4. `disallow-cluster-scoped` là **chỉ-CI** (`evaluation.admission/background.enabled: false`). Ở admission không gắn được
     object cấp cluster với release, nên policy sẽ chặn hạ tầng và bootstrap. Ranh giới trên cluster là RBAC + VAP
     `kp-boundary-<repo>`.
  5. `disallow-admin-bindings` áp ClusterRoleBinding **toàn cluster** (cố ý): không danh tính nào của platform cần bind
     `cluster-admin`/`admin`/`edit` bằng ClusterRoleBinding.
  6. Test admission thật `tests/policy-admission/` (kind, Kyverno chart 3.10.0 = v1.20.0) gồm ca âm, ca phạm vi và ca dương
     với controller thật (Job/finalizer, CronJob, rollout, scale, Pod UPDATE). **Cập nhật cùng ngày (D68)**: đạt 77/77 ca, hai lần liên tiếp trên cluster mới, gồm cả ca FU-15 (`.review/fu15-admission/REPORT.md`). Bốn lần chạy đầu BLOCKED (máy quá tải, lỗi script); đã sửa.
- **Hệ quả**:
  - Values có DaemonSet thiếu resources/readinessProbe, hoặc image `latest`/không tag, giờ fail (DaemonSet: lúc CI/admission;
    image: lúc render). Consumer hiện có không bị ảnh hưởng (render dev/staging giống hệt baseline).
  - CI offline vẫn đánh giá mọi object như trước.
  - Cluster muốn chạy policy ở admission cần Kyverno ≥ 1.20 và namespace app có nhãn `part-of`. Nhãn này chỉ được VAP
    `kp-boundary-<repo>` bảo vệ; nhãn PSA thì chưa được bảo vệ (followup).
- **Rollback**: `.review/fix-deploy-2.1/backup-p/` và `steps/P*.patch` (theo `steps/ORDER-P`).

## D68. FU-15: khóa nhãn platform của namespace app trước danh tính deploy app (yêu cầu người dùng, 2026-12-01)

- **Bối cảnh**: danh tính apply của repo consumer (`kp:<repo>:apply`) có ClusterRole `kp-namespace-writer` với
  `namespaces get/list/watch/create/update/patch` toàn cluster. VAP `kp-boundary-<repo>` đã buộc `part-of` = repo trên cả
  `object` và `oldObject`, nhưng **không** khóa nhãn `pod-security.kubernetes.io/*`. Vì vậy app tự hạ được PSA của
  namespace mình (ví dụ `enforce=privileged`); rule `kp-namespace-guard` trong RBAC matrix vẫn chỉ là bản nháp.
- **Lý do quyền tồn tại**: release `namespaces-<repo>` chạy bằng chính danh tính đó (pipeline, `group=namespaces`) để
  tạo Namespace của repo và nâng nhãn khi upgrade. `createNamespace: false` ở mọi env, nên Helm không tạo namespace theo
  đường nào khác.
- **Quyết định**:
  1. RBAC (`k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl`, mọi env vì dùng chung template): bỏ `update` khỏi
     `kp-namespace-writer`, giữ `create` và `patch`. Helm chỉ dùng PUT khi `--force`, và `helmfile-deploy.sh` cùng CI không
     dùng `--force`. Đây là bỏ quyền thừa, không thêm quyền; `rbac/prod.yaml` không đổi.
  2. VAP (`rbac/platform-vap.yaml.gotmpl`, `kp-boundary-<repo>` của mọi repo consumer): mỗi CREATE/UPDATE Namespace của
     danh tính repo phải thỏa một trong hai điều kiện.
     - Nhãn `app.kubernetes.io/part-of` và mọi `pod-security.kubernetes.io/*` **giữ nguyên** so với `oldObject`.
     - Hoặc **đúng profile platform**: `enforce`/`audit`/`warn` bằng mức ở `consumers.<repo>.podSecurity` của
       `rbac/<env>.yaml` (vắng = `restricted`, chặt nhất, khớp mọi env hiện nay); không khóa `pod-security.*` lạ;
       `*-version` là `latest` hoặc ≥ v1.30.

     `namespaces-apps` vẫn tạo namespace và nâng `enforce-version` khi lên Kubernetes mới được. Không gỡ, đổi hay hạ
     được PSA, và không gắn `part-of` cho namespace không thuộc repo (rule cũ). Admin (bootstrap) không thuộc group nên
     không bị áp.
- **Hệ quả**:
  - Đổi mức PSA của namespace app giờ là việc của admin (`rbac/<env>.yaml` + `bootstrap-policy`); `environments/<env>.yaml
    podSecurity` của repo consumer phải khớp, nếu không `namespaces-<repo>` bị từ chối.
  - `tests/second-layer` ca `V-P-NS-OWN` (namespace chỉ có `part-of`, không PSA) đổi kết quả thành deny. Đề xuất sửa test
    ở `.review/fu15-admission/proposals/second-layer-fu15.patch` (ngoài phạm vi sửa của phiên).
  - Kiểm chứng: `tests/policy-admission/run.sh` mục 5 (danh tính app được impersonate, danh tính admin).
- **Còn mở**: danh tính app vẫn tạo được Namespace **tên bất kỳ** có `part-of` của mình, vì danh sách namespace hợp lệ
  nằm ở repo consumer (`policies/namespaces.yaml`). Đề xuất: danh sách do admin giữ ở `rbac/<env>.yaml`
  (`consumers.<repo>.namespaces`) và VAP kiểm tên khi CREATE.
- **Rollback**: `.review/fu15-admission/backup/` và `steps/*.patch`.
