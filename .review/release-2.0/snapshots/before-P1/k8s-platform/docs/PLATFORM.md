# PLATFORM — Secret, CI/CD và quy trình nâng version

> Dành cho cả người mới với Kubernetes. Mỗi phần có giải thích cơ bản trước, rồi ghi chú
> **Nâng cao** cho người đã quen. Hợp đồng chart/Helmfile: `ARCHITECTURE.md`. Quyết định: `DECISIONS.md`.
> Mã SEC-xx bên dưới là ID phát hiện của đợt rà soát bảo mật 2026-11 (lý do từng quyết định: `docs/DECISIONS.md`).

Mục lục: [0. Placeholder](#0-placeholder) · [1. Tổng quan](#1-tổng-quan) · [2. Secret](#2-secret) ·
[3. OIDC và quyền AWS](#3-oidc-và-quyền-aws) · [4. verify.sh](#4-kiểm-tra-scriptsverifysh) ·
[5. CI/CD repo chart](#5-cicd-repo-helm-charts) · [6. CI/CD repo deploy](#6-cicd-repo-k8s-deploy) ·
[7. Nâng version chart](#7-quy-trình-nâng-version-chart) · [8. Rollback](#8-rollback) ·
[9. Cấu hình GitLab bắt buộc](#9-cấu-hình-gitlab-bắt-buộc) · [10. Chưa kiểm chứng](#10-chưa-kiểm-chứng)

---

## 0. Placeholder

Danh sách token `CHANGEME-*`, file chứa và ai cung cấp: `docs/PLACEHOLDERS.md`. `scripts/verify.sh --only
placeholders:prod` **FAIL** khi còn token trong file ảnh hưởng prod; job `diff:prod` và `apply:prod` chạy kiểm tra này
trước tiên.

---

## 1. Tổng quan

```
 repo k8s-platform (chart)                 ECR (OCI)                       k8s-platform (cluster)
 ┌──────────────────────┐ tag universal-app-v1.2.0┌──────────────┐  Renovate MR   ┌───────────────────────────┐
 │ MR: tests/validate.sh│ ──────────────────────▶ │ helm-charts/ │ ─────────────▶ │ clusters/<env>/config.yaml│
 │  + kubeconform,      │  helm push (role chỉ    │ universal-app│  bump version  │ appChart.version          │
 │  version-bump, ...   │  push, tag protected)   │ :1.2.0       │  dev→stg→prod  └──────────┬────────────────┘
 └──────────────────────┘                         └──────┬───────┘                           │ tag v<platform>
                                                         │ helm pull (OIDC)                  ▼
 repo k8s-deploy (dữ liệu): deploy/<env>/<app>/ ──MR──▶ main ◀── bump include ref: v<platform>
                                    ┌────────────────────┴─────────────────────────────────────────────────┐
                                    │ dev:     verify + diff (plan) → apply (apply, tự động)               │
                                    │ staging: verify + diff (plan) → apply (manual / STAGING_AUTO_APPLY) │
                                    │ prod:    placeholder gate + verify + diff (plan, env prepare)        │
                                    │          → apply (manual, protected env, runner prod-deployer)      │
                                    └──────────────────────────────────────────────────────────────────────┘
```

Nguyên tắc: **chart release một lần, các env dùng cùng version theo thứ tự**. Logic, cấu hình cluster (`clusters/<env>/config.yaml`, gồm chart
version) và hạ tầng của cluster (`clusters/<env>/infra/`) đến từ tag k8s-platform; dữ liệu app (`deploy/<env>/<app>/`) đến từ k8s-deploy. Không ai `helm upgrade`
từ máy cá nhân vào staging/prod; mọi thay đổi đi qua Git → MR → pipeline.

---

## 2. Secret

### 2.1 Nguyên tắc

- **Không bao giờ có giá trị secret dạng plaintext trong Git**, kể cả ở branch tạm hay commit đã xóa.

| Cách | Giá trị nằm ở đâu | Dùng khi | Ai đọc được |
|---|---|---|---|
| **ESO** (khuyến nghị) | AWS Secrets Manager | secret ứng dụng (DB, API key); đổi giá trị không cần MR | ESO, qua IRSA role **riêng của app** |
| **helm-secrets + SOPS** | `deploy/<env>/<app>/secrets.yaml` mã hóa trong repo k8s-deploy | giá trị cần lúc render, ít đổi, muốn review qua MR | ai có `kms:Decrypt` key của env |

### 2.2 helm-secrets + SOPS trong Helmfile

**Cơ bản.** SOPS mã hóa *giá trị* trong YAML, giữ nguyên *tên key*, nên MR vẫn thấy "đổi
`DB_PASSWORD` ở prod" mà không lộ giá trị. Mỗi env một KMS key ở account của env đó; dev có thêm
khóa `age` để làm việc trên máy không cần AWS.

**Helmfile tự nhặt file.** Nếu có `deploy/<env>/<app>/secrets.yaml` (k8s-deploy), Helmfile thêm nó vào `secrets:`
của release (ARCHITECTURE §3.2); helm-secrets giải mã lúc `lint/diff/apply` và truyền như values file
**cuối cùng**. Đây là chart values bình thường. Giải mã lỗi → release lỗi. Helmfile `fail` trước đó nếu file chưa mã
hóa (không có `sops.mac`) hoặc có key cấp cao nhất khác `secret`/`sops`. CI `diff`/`apply` chạy `--suppress-secrets`.

**Quy ước bắt buộc (SEC-07):** secret chỉ đặt dưới `secret.stringData` (hoặc `secret.data`, base64) — key `secret` của universal-app.
`.sops.yaml` dùng `encrypted_regex: '^(data|stringData)$'`: **mọi** giá trị dưới hai key đó được mã hóa,
bất kể tên bên trong viết hoa hay thường (`DB_PASSWORD`, `API_TOKEN`). Giá trị đặt chỗ khác **không**
được mã hóa; `verify.sh --only sops:files` (chạy trong CI) FAIL nếu file secrets đã commit còn
plaintext dưới `data/stringData` hoặc không phải file SOPS.

Rule nằm trong `.sops.yaml` của **k8s-platform** (k8s-deploy không có `.sops.yaml` riêng; mọi lệnh truyền `--config`):

| Đường dẫn | Khóa |
|---|---|
| `deploy/dev/<app>/secrets.yaml`, `clusters/dev/infra/*/secrets.dev.enc.yaml` | KMS dev + age của team |
| `deploy/staging/<app>/secrets.yaml`, `clusters/staging/infra/*/secrets.staging.enc.yaml` | KMS staging |
| `deploy/prod/<app>/secrets.yaml`, `clusters/prod/infra/*/secrets.prod.enc.yaml` | KMS prod |
| file khác (kể cả `clusters/dev/infra/*/secrets.prod.enc.yaml`: env thư mục ≠ env tên file) | **không có rule → sops từ chối** (fail closed) |

**Tạo / sửa** (đứng ở **gốc k8s-deploy**; `<k8s-platform>` = đường dẫn tới bản clone k8s-platform):

```bash
sops encrypt --config <k8s-platform>/.sops.yaml --in-place deploy/dev/orders-api/secrets.yaml   # file mới, viết xong mã hóa ngay
sops edit    --config <k8s-platform>/.sops.yaml deploy/dev/orders-api/secrets.yaml              # editor mở bản giải mã; lưu = mã hóa lại
#   secret:
#     enabled: true
#     stringData:
#       DB_PASSWORD: <giá trị>
```

Kiểm (đứng trong `k8s-platform/`): `DEPLOY_DIR=../k8s-deploy/deploy scripts/verify.sh --only sops:files` — mọi giá trị
dưới `stringData` phải là `ENC[...]`.

- **Quyền KMS (SEC-08):** *tạo* file mới cần `kms:GenerateDataKey`/`kms:Encrypt`; **sửa** file có sẵn
  (`sops edit`, `sops updatekeys`) phải giải mã data key nên cần **`kms:Decrypt`**. Vì vậy người được
  sửa secret prod cũng đọc được secret prod: giữ nhóm này nhỏ, tách khỏi người review.
- Không dùng `sops decrypt > file` rồi sửa (file plaintext dễ bị commit). Xem tên key: `sops decrypt <file> | yq '.secret.stringData | keys'`.
- Thêm/bớt người được giải mã: sửa `.sops.yaml` rồi `sops updatekeys <file>`.

> **Nâng cao**
> - **Encryption context (khuyến nghị SEC-08, chưa áp dụng):** dùng `key_groups` với
>   `kms: [{arn: <arn-prod>, context: {env: prod, repo: k8s-deploy}}]` trong rule prod, và key policy
>   `"Condition": {"StringEquals": {"kms:EncryptionContext:env": "prod"}}` cho role CI và nhóm sửa
>   secret. Context gắn vào ciphertext: dùng key prod cho dữ liệu không mang `env=prod` sẽ bị từ chối,
>   và CloudTrail ghi rõ env. Cần mã hóa lại mọi file sau khi đổi; thử ở dev trước.
> - Key policy: admin key ≠ người dùng key; không `kms:*` cho principal ứng dụng.
> - Đổi `encrypted_regex` không mã hóa lại file cũ: `sops edit`/mã hóa lại từng file.
> - Không bật `mac_only_encrypted`.

### 2.3 External Secrets Operator (ESO): SecretStore theo namespace (SEC-02)

**Cơ bản.** Giá trị nằm ở AWS Secrets Manager; ESO đọc và tạo `Secret` Kubernetes. Repo chỉ chứa
tên key. Mỗi app có **SecretStore riêng trong namespace của nó**, xác thực bằng **IRSA role riêng**
chỉ đọc được `<env>/<app>/*`. Một app không thể đọc secret của app khác, kể cả khi MR values
cố ý trỏ sang key khác.

Không dùng một `ClusterSecretStore` chung: role của nó đọc được `<env>/*`, nên bất kỳ namespace nào tạo
`ExternalSecret` cũng lấy được secret của mọi app.

```yaml
# k8s-deploy: deploy/prod/my-api/values.yaml — SA + SecretStore + ExternalSecret qua extraObjects (API external-secrets.io/v1, D12)
envFrom:
  - secretRef: { name: my-api-db }
extraObjects:
  - apiVersion: v1
    kind: ServiceAccount                      # chỉ ESO dùng, pod ứng dụng không dùng SA này
    metadata:
      name: my-api-secrets
      annotations:
        eks.amazonaws.com/role-arn: "arn:aws:iam::CHANGEME-aws-account-id-prod:role/eso-prod-my-api"
  - apiVersion: external-secrets.io/v1
    kind: SecretStore
    metadata:
      name: my-api-secrets                    # quy ước: <svc>-secrets
    spec:
      provider:
        aws:
          service: SecretsManager
          region: ap-southeast-1
          auth:
            jwt:
              serviceAccountRef: { name: my-api-secrets }
  - apiVersion: external-secrets.io/v1
    kind: ExternalSecret
    metadata:
      name: my-api-db
    spec:
      refreshInterval: 1h
      secretStoreRef: { kind: SecretStore, name: my-api-secrets }
      target: { name: my-api-db, creationPolicy: Owner }
      dataFrom:
        - extract:
            key: prod/my-api/db       # file này chỉ thuộc env prod: viết thẳng env, không cần template
```

IRSA role của service (do IaC tạo), quyền tối thiểu:

```json
{ "Version": "2012-10-17", "Statement": [{
    "Effect": "Allow",
    "Action": ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"],
    "Resource": "arn:aws:secretsmanager:ap-southeast-1:CHANGEME-aws-account-id-prod:secret:prod/my-api/*" }] }
```

Trust của role: OIDC provider của cluster, `sub` = `system:serviceaccount:<namespace>:my-api-secrets`,
`aud` = `sts.amazonaws.com` (đây là `aud` của token ServiceAccount EKS, khác `aud` của GitLab ở §3).

Ví dụ đang chạy: `deploy/<env>/orders-api/values.yaml` của k8s-deploy → `extraObjects` (SecretStore
`orders-api-secrets`; ExternalSecret là hook `pre-install,pre-upgrade` với `creationPolicy: Orphan`, D12; key
`dev/orders-api/db` ở dev).

> **Nâng cao: Kyverno (khuyến nghị, chưa kiểm thử trên cluster)** chặn ExternalSecret dùng key ngoài
> prefix của namespace và chặn tham chiếu ClusterSecretStore từ namespace ứng dụng:
>
> ```yaml
> apiVersion: kyverno.io/v1
> kind: ClusterPolicy
> metadata: { name: externalsecret-key-prefix }
> spec:
>   validationFailureAction: Enforce
>   rules:
>     - name: namespace-prefix
>       match: { any: [ { resources: { kinds: [ExternalSecret] } } ] }
>       validate:
>         message: "key phải có dạng <env>/{{request.object.metadata.namespace}}/... và store là SecretStore"
>         pattern:
>           spec:
>             secretStoreRef: { kind: SecretStore }
>             =(dataFrom):
>               - =(extract): { key: "?*/{{request.object.metadata.namespace}}/?*" }
>             =(data):
>               - remoteRef: { key: "?*/{{request.object.metadata.namespace}}/?*" }
> ```
>
> Namespace mặc định = tên thư mục app (D3); app đặt `namespaceOverride` (vd orders-api → `orders`) thì prefix theo
> namespace khác prefix theo tên app — chọn quy ước key Secrets Manager theo namespace trước khi bật policy này.

### 2.4 Lộ secret: xử lý thế nào

Thứ tự **bắt buộc**: **xoay (rotate) trước, dọn lịch sử sau.** Giá trị đã lên Git (kể cả branch đã
xóa, MR đóng, fork, cache CI) phải coi là đã bị đọc.

1. **Xoay ngay:** tạo giá trị mới ở nguồn, cập nhật Secrets Manager hoặc `sops edit`, deploy qua pipeline; thu hồi giá trị cũ.
2. **Đánh giá:** lộ ở đâu, từ lúc nào; CloudTrail, audit log của DB.
3. **Dọn lịch sử** (sau khi đã xoay): `git filter-repo` trên bản clone + force-push là thao tác phá hủy,
   **cần maintainer phê duyệt**; xóa pipeline/artifact cũ có giá trị; mọi người clone lại.
4. **Ngăn tái diễn:** GitLab Secret Detection và/hoặc pre-commit `gitleaks`.

Báo cáo sự cố chỉ ghi **vị trí và loại** secret, không ghi giá trị.

---

## 3. OIDC và quyền AWS

**Cơ bản.** CI không giữ access key. Job xin GitLab một **ID token** (`id_tokens:` với
`aud: https://CHANGEME-git-host`), đổi lấy credential tạm của một IAM role qua
`sts:AssumeRoleWithWebIdentity`. `scripts/aws-oidc.sh` ghi token vào file tạm 0600 (xóa khi thoát),
không in token.

**Một giá trị `aud` duy nhất (SEC-19):** `https://CHANGEME-git-host` được dùng ở `id_tokens.aud` của
**cả hai** `.gitlab-ci.yml`, ở client ID (audience) của IAM OIDC provider `https://CHANGEME-git-host`
trong mọi account, và ở condition `CHANGEME-git-host:aud` của mọi trust policy.

### 3.1 Bảng role

Tên role theo quy ước `<prefix>-plan-<env>` / `<prefix>-apply-<env>`; script kiểm tra **tên role thật
sau khi assume** (không tin biến): `diff` → `*-plan-<env>`, `apply` → `*-apply-<env>`, `verify.sh` chỉ
nhận `*-plan-<env>` hoặc `*-chart-pull`, publish chart → `*-publish`.

| Role | Account | `sub` được tin | Quyền |
|---|---|---|---|
| `gitlab-helm-charts-publish` | tooling | `project_path:CHANGEME-gitlab-group/k8s-platform:ref_type:tag:ref:universal-app-v*` (**không** `ref:v*`: tag `v*` là release k8s-platform từ D50; tag cũ `app-common-v*` bỏ từ D56) | ECR push `helm-charts/universal-app` |
| `gitlab-k8s-deploy-chart-pull` | tooling | `project_path:CHANGEME-gitlab-group/k8s-deploy:ref_type:branch:ref:*` | ECR pull `helm-charts/*` |
| `gitlab-k8s-deploy-plan-dev` | dev | `...k8s-deploy:ref_type:branch:ref:*` | `eks:DescribeCluster`, `kms:Decrypt` key dev, ECR pull; access entry **chỉ đọc** |
| `gitlab-k8s-deploy-plan-<staging/prod>` | env | `...k8s-deploy:ref_type:branch:ref:main` | như trên cho env; **không ghi** |
| `gitlab-k8s-deploy-apply-<env>` | env | `...k8s-deploy:ref_type:branch:ref:main` + cổng apply (§3.2) | như plan + access entry ghi |

MR không diff staging/prod: branch MR không protected; nếu role staging/prod tin branch bất kỳ thì ai
push branch cũng giải mã được secret prod. MR staging/prod chỉ chạy `verify.sh list/assert/policy` bằng
role chart-pull; diff thật chạy trên `main` trước nút apply.

### 3.2 Trust policy: tách plan và apply (SEC-01)

**Plan (đọc)** — chỉ `aud` + `sub`:

```json
{ "Version": "2012-10-17", "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::CHANGEME-aws-account-id-prod:oidc-provider/CHANGEME-git-host" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": { "StringEquals": {
        "CHANGEME-git-host:aud": "https://CHANGEME-git-host",
        "CHANGEME-git-host:sub": "project_path:CHANGEME-gitlab-group/k8s-deploy:ref_type:branch:ref:main" } } }] }
```

Role plan không được có quyền ghi (access entry chỉ đọc, chỉ `kms:Decrypt`) và **không** dùng điều kiện
`environment`.

**Apply** — yêu cầu thêm claim của GitLab ID token: `environment` = `production` và
`environment_protected` = `true` (token của job có `environment: production` trên protected environment):

```json
"Condition": { "StringEquals": {
    "CHANGEME-git-host:aud": "https://CHANGEME-git-host",
    "CHANGEME-git-host:sub": "project_path:CHANGEME-gitlab-group/k8s-deploy:ref_type:branch:ref:main",
    "CHANGEME-git-host:environment": "production",
    "CHANGEME-git-host:environment_protected": "true" } }
```

> **Quan trọng (giả thuyết, cần kiểm chứng trước khi dựa vào):** theo hiểu biết hiện tại, IAM chỉ đánh
> giá các claim chuẩn (`aud`, `sub`, ...) cho OIDC provider tùy biến; điều kiện trên claim tùy ý như
> `environment` có thể **không** được AWS hỗ trợ. Nếu vậy, đặt yêu cầu này ở một broker đổi token hỗ trợ
> bound claims (ví dụ Vault JWT auth: `bound_claims = {environment = "production",
> environment_protected = "true", ref_protected = "true"}` cấp credential AWS cho role apply), hoặc tách
> apply sang project deployer riêng để `sub` khác. Trong mọi trường hợp vẫn giữ các lớp GitLab bên dưới.

Các lớp đang có trong repo:
1. `apply:prod`: `when: manual` + protected environment `production` (approval) + runner protected tag `prod-deployer`.
2. `diff:prod`: role **plan**, `environment: {name: production, action: prepare}` (không tạo deployment).
3. `ci-helmfile.sh` (CI): từ chối `HELMFILE_EXTRA_ARGS`, `EKS_ACCESS_ROLE_ARN`, `APP_CHART`, `E2E_OVERLAY_DIR`; `AWS_ROLE_ARN`
   phải bằng role job định nghĩa cho mode; tên role thật phải khớp mode; account phải khớp `EXPECTED_AWS_ACCOUNT_ID`.
4. GitLab: "Minimum role to use pipeline variables = No one allowed" (§9), để không ai đè biến YAML khi chạy pipeline.

### 3.3 Permission policy mẫu (plan prod)

```json
{ "Version": "2012-10-17", "Statement": [
    { "Sid": "EksDescribe", "Effect": "Allow", "Action": "eks:DescribeCluster",
      "Resource": "arn:aws:eks:ap-southeast-1:CHANGEME-aws-account-id-prod:cluster/CHANGEME-eks-cluster-prod" },
    { "Sid": "SopsDecrypt", "Effect": "Allow", "Action": "kms:Decrypt",
      "Resource": "arn:aws:kms:ap-southeast-1:CHANGEME-aws-account-id-prod:key/CHANGEME-kms-key-id-prod" },
    { "Sid": "EcrAuth", "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
    { "Sid": "ChartPull", "Effect": "Allow",
      "Action": ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"],
      "Resource": "arn:aws:ecr:ap-southeast-1:CHANGEME-aws-account-id:repository/helm-charts/*" } ] }
```

- `ecr:GetAuthorizationToken` buộc `Resource: "*"` (giới hạn của AWS).
- Pull chéo account: repository policy của ECR ở tooling phải cho các role env pull.
- Publish: `InitiateLayerUpload`, `UploadLayerPart`, `CompleteLayerUpload`, `PutImage`,
  `BatchCheckLayerAvailability`, `BatchGetImage` chỉ trên `repository/helm-charts/universal-app`; không quyền xóa.
- Quyền trong cluster qua **EKS access entry**: plan = chỉ đọc; apply = ghi, giới hạn namespace khi có thể.

---

## 4. Kiểm tra: `scripts/verify.sh`

Một lệnh kiểm tra cho cả platform (ARCHITECTURE §7.3); CI gọi đúng lệnh này với `--strict`. Dữ liệu app:
`DEPLOY_DIR`, mặc định `tests/fixtures/deploy/` (bản sao orders-api, để pipeline k8s-platform render được mọi env);
CI của k8s-deploy đặt `DEPLOY_DIR="$CI_PROJECT_DIR/deploy"`.

```bash
scripts/verify.sh                     # mọi bước, offline, trên bản mẫu
DEPLOY_DIR=../k8s-deploy/deploy scripts/verify.sh --only lint:dev,policy:prod   # trên dữ liệu thật
scripts/verify.sh --list              # liệt kê bước
scripts/verify.sh --strict            # SKIP tính là FAIL (CI)
```

- In bảng `PASS | FAIL | WARN | SKIP (lý do + lệnh tự chạy)`. Exit `0` = không FAIL (SKIP được phép
  trừ khi `--strict`), `1` = có FAIL, `2` = sai tham số.
- **Offline mặc định:** `HTTP(S)_PROXY` trỏ cổng local đóng nên mọi tải xuống ngoài ý muốn đều lỗi;
  helmfile chạy `--skip-deps --skip-refresh`. `VERIFY_NETWORK=1` mở mạng (CI bật).
- **Cache cô lập** trong `<repo>/.verify/` (gitignored): `HELM_CACHE_HOME`, `HELM_CONFIG_HOME`,
  `HELM_REPOSITORY_CONFIG`, `HELM_REGISTRY_CONFIG`, `HELMFILE_CACHE_HOME`. `HELM_PLUGINS` giữ mặc định.
- Thiếu tool → SKIP kèm link cài; `helm`, `helmfile`, `yq` ghi "REQUIRED".

| Nhóm | Bước |
|---|---|
| chart | `chart`: `bash charts/universal-app/tests/validate.sh` (lint, render K8s 1.25/1.30/1.33, ca lỗi; kubeconform khi có). `kubeconform` strict và `version-bump`: `scripts/verify-chart.sh` (`docs/CHART.md`) |
| mỗi env | `list`, `lint`, `template` (selector `source=local,chart=universal-app`, chart local `./charts/universal-app`), `assert` (app Helmfile liệt kê == thư mục `DEPLOY_DIR/<env>/*/` có `values.yaml`; mọi file values/secrets của app đến từ `DEPLOY_DIR/<env>/`; không inline values chung; mọi YAML của env parse được), `policy` (SEC-03), `readiness`, `placeholders`, `infra` (cần mạng) |
| chung | `config-integrity` (`clusters/*/config.yaml`, `clusters/*/infra/*/release.yaml`, `DEPLOY_DIR` khi có), `platform-version`, `env-schema` (`clusters/*/config.yaml`), `infra-secrets` (kube-prometheus-stack của mọi cluster), `discovery` (fixture `tests/fixtures/discovery/` a–q), `sops:files` (`deploy/*/*/secrets.yaml` + `clusters/*/infra/`), `sops:encrypt`, `sops:decrypt`, `shellcheck` |

**`policy:<env>` (SEC-03):** render release `group=apps` (offline: chỉ release dùng chart chung local, báo
WARN) và FAIL nếu có `ClusterRole`, `ClusterRoleBinding`, `CustomResourceDefinition`,
`Mutating/ValidatingWebhookConfiguration`, `PriorityClass`, `Namespace`, `StorageClass`,
`PersistentVolume`, `ClusterSecretStore`, hoặc `RoleBinding/ClusterRoleBinding` tới
`cluster-admin`/`admin`/`edit`. Ngoại lệ: `policy/cluster-scoped-allowlist.yaml` (rỗng mặc định, cần review security).

**SOPS:** `sops:encrypt` sinh khóa age tạm vào `.verify/sops/`, dựng `.sops.yaml` tạm từ rule thật (bỏ
KMS, thay age), mã hóa fixture `tests/fixtures/sops/secrets.template.yaml` ở mọi path hợp lệ và kiểm
`expectations.yaml` (ENC/plaintext, path bị từ chối). `sops:decrypt` chỉ chạy khi
`VERIFY_SOPS_DECRYPT=1` (mặc định SKIP: hook devops-guard yêu cầu xác nhận); CI bật để chạy round-trip.

Remote values (git) đã bị bỏ ở 4.0.0 cùng bước `remote:catalog-api` và `tests/fixtures/make-remote-fixture.sh`.

---

## 5. CI/CD chart (trong k8s-platform từ 2026-11-13, D50)

Chi tiết và SemVer: `docs/CHART.md`. `lint:helm3`/`lint:helm4` chạy `bash charts/universal-app/tests/validate.sh` với Helm 3
và Helm 4; các job khác chạy **một** bước `scripts/verify-chart.sh --strict --only <bước>` trong image có sẵn tool của bước đó:

| Pipeline | Job |
|---|---|
| MR | `lint:helm3`, `lint:helm4`, `kubeconform` (trên render 1.30.0 của `lint:helm3`), `shellcheck` (`verify.sh --only shellcheck`), `version-bump`, `platform:verify` |
| main | như MR trừ `version-bump` |
| tag `universal-app-v<ver>` | như trên → `package` (tag == Chart.yaml version) → `publish` (role publish, kiểm tên role, ECR, `helm push`, đọc lại) |
| tag `v<ver>` | release k8s-platform (`platform:tag-version`), không phát hành chart |

---

## 6. CI/CD deploy (template `ci/k8s-deploy.gitlab-ci.yml`, include từ repo k8s-deploy)

```
MR ─┬─ mr:verify:dev  (list/lint/template/assert/policy/readiness/placeholders/sops/discovery) ─ mr:diff:dev [plan-dev]
    ├─ mr:verify:staging (env-schema/list/assert/policy/readiness/placeholders)          [chart-pull]
    └─ mr:verify:prod    (env-schema/list/assert/policy/readiness)                       [chart-pull]

main ─ diff:dev → apply:dev ─▶ diff:staging → apply:staging ─▶ diff:prod ──────────▶ apply:prod
       [plan]     [apply]       [plan]        [apply, manual*]   [plan, env prepare,    [apply, manual,
                                                                  placeholder gate]      protected env,
                                                                                         runner prod-deployer]
       * STAGING_AUTO_APPLY=true → tự động
```

| Job | Env GitLab | Manual | resource_group | Runner |
|---|---|---|---|---|
| `apply:dev` | `dev` | không | `k8s-dev` | shared |
| `apply:staging` | `staging` | có (mặc định) | `k8s-staging` | shared |
| `diff:prod` | `production` (`action: prepare`) | không | – | shared |
| `apply:prod` | `production` (protected, approval) | có | `k8s-prod` | tag `prod-deployer` (protected) |

- **Kích hoạt:** mọi job chạy khi MR/commit của k8s-deploy đổi `.gitlab-ci.yml` (tag platform) hoặc `deploy/**/*`
  (values, secrets mã hóa, whitelist). Mỗi env vẫn chỉ deploy `deploy/<env>/`; thay đổi ở env khác cho diff rỗng.
- **Nguồn:** mỗi job clone k8s-platform ở `PLATFORM_REF` (= tag include, `v4.0.0`), đặt `VALUES_DIR` = bản clone đó
  (chứa `clusters/`) và `DEPLOY_DIR="$CI_PROJECT_DIR/deploy"` (dữ liệu app). Job chỉ truyền tên env; discovery nằm trong
  `helmfile.yaml.gotmpl`. Pipeline của k8s-platform (`platform:verify`) kiểm logic trên bản mẫu `tests/fixtures/deploy/`
  trước khi cắt tag; dữ liệu thật được kiểm ở từng MR của k8s-deploy.
- `scripts/ci-helmfile.sh <env> diff|apply`: đòi `VALUES_DIR/clusters/`, đọc `kubeContext` và `clusterName` từ
  `clusters/<env>/config.yaml` của k8s-platform (không override), chỉ đòi `kustomize` khi
  `clusters/<env>/infra/*/release.yaml` có patch, đòi `DEPLOY_DIR/<env>/` tồn tại, trong CI từ chối `DEPLOY_DIR` khác
  `$CI_PROJECT_DIR/deploy` (SEC-01), từ chối giá trị `CHANGEME-`, `aws eks update-kubeconfig --alias <kubeContext>` vào
  kubeconfig tạm của job, luôn `--kube-context` tường minh, `helm registry login` ECR qua OIDC trước khi kéo chart,
  `--suppress-secrets`, sau `apply` kiểm tra không còn release `failed`/`pending`. Không bao giờ chạy `destroy`.
- Image: `DEPLOY_IMAGE` (Helm 3 + helmfile v1 + helm-diff, helm-secrets, sops, age, kubectl, yq), pin digest —
  còn placeholder (`docs/PLACEHOLDERS.md`); aws-cli cài từ repo Alpine (chưa pin version, SEC-09).

**Chạy trên máy:** `DEPLOY_DIR=../k8s-deploy/deploy scripts/verify.sh` (offline, chart local).
`DEPLOY_DIR=../k8s-deploy/deploy scripts/ci-helmfile.sh <env> diff` chỉ dùng khi bạn cố ý diff một cluster có quyền:
nó dùng kubeconfig/AWS profile của bạn và không sửa kubeconfig.

**Gỡ một app** không đi qua CI: người có quyền apply env đó chạy
`helmfile -e <env> --kube-context <kubeContext> -l app=<app> destroy` (T6, cần yêu cầu đích danh + phê duyệt), rồi mới MR
xóa `deploy/<env>/<app>/`. Chỉ xóa thư mục thì release vẫn chạy (README mục 7).

> **Nâng cao**
> - Bật "Prevent outdated deployment jobs"; `resource_group` process mode `oldest_first`.
> - Schedule `diff` hằng ngày để phát hiện drift.
> - `helmDefaults.atomic` tự rollback release lỗi; job vẫn fail để người trực xử lý.

---

## 7. Quy trình nâng version chart

1. **Release chart:** MR có bump `version` → merge → tag `universal-app-v1.2.0` (protected) → pipeline push OCI.
2. **dev:** Renovate mở MR `clusters/dev/config.yaml` (`appChart.version`) ở k8s-platform; minor/patch **tự merge** khi pipeline MR xanh; major phải review.
3. Tag platform mới → bump `ref:` trong `.gitlab-ci.yml` của k8s-deploy (Renovate theo dõi include ref) → merge →
   `apply:dev` tự chạy; kiểm tra app ở dev.
4. **staging:** tick MR `clusters/staging/config.yaml` trên Dependency Dashboard → review → merge → tag → bump `ref:` →
   `diff:staging` → bấm `apply:staging`.
5. **prod:** tương tự với `clusters/prod/config.yaml` → merge → tag → bump `ref:` → xem `diff:prod` → approver duyệt
   `production` → `apply:prod`.

Không có file version chung cho mọi env: mỗi env một file, nên không có rule Renovate "common/defaults".

Renovate (preset `renovate/k8s-deploy.json` của k8s-platform) cũng theo dõi chart hạ tầng trong `clusters/<env>/infra/*/release.yaml` (mỗi cluster một bản → một cập nhật cho mỗi
cluster; luôn cần review, major chờ duyệt trên Dependency Dashboard, **mọi** cập nhật `clusters/prod/infra/**` chờ duyệt
trên Dashboard; promote dev → staging → prod),
image app trong `deploy/<env>/<app>/values.yaml` của k8s-deploy (khối `image:` với `repository` + `tag`; không có
`registry` → ECR `CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com`; luôn cần review, mỗi file env một MR),
image CI (tag + digest) và tag k8s-platform trong `include: ref:` của k8s-deploy.

---

## 8. Rollback

| Tình huống | Cách | Ghi chú |
|---|---|---|
| **Mặc định** | `git revert <commit>` trong k8s-deploy (dữ liệu app hoặc bump `ref:`) → MR → merge → pipeline apply (prod vẫn cần approval) | Git và cluster luôn khớp; có audit |
| Upgrade lỗi giữa chừng | `atomic: true` tự rollback | job fail, đọc log |
| **Break-glass** | `helm rollback <release> <revision> --kube-context <prod-ctx> -n <ns>` bởi người có quyền, sau khi xác minh context | Ngay sau đó revert trong Git |

Rollback version chart = đưa `ref:` của k8s-deploy về tag platform trước (hoặc revert `appChart.version` trong
`clusters/<env>/config.yaml` rồi cắt tag mới); không ghi đè version chart đã publish. Khôi phục app đã gỡ = revert MR
xóa thư mục `deploy/<env>/<app>/`; pipeline apply của commit revert cài lại release như cài mới (dữ liệu đã dọn tay
không quay lại).

---

## 9. Cấu hình GitLab bắt buộc

| Cài đặt | Repo | Mục đích |
|---|---|---|
| **Minimum role to use pipeline variables = No one allowed** | **cả hai** | không ai đè `AWS_ROLE_ARN`, `STAGING_AUTO_APPLY`, ... khi chạy pipeline (SEC-01) |
| Protected branch `main`, merge cần approval, **Require approval from code owners** | cả hai | role AWS tin `ref:main` |
| `CODEOWNERS` (đã có trong mỗi repo; nhóm placeholder `@CHANGEME-gitlab-group/platform`, `.../security`, `.../prod-approvers`) | cả hai | k8s-platform: `/clusters/` (platform + prod-approvers), `/clusters/prod/` (thêm security), pipeline, scripts, `.sops.yaml`, `policy/`; k8s-deploy: `/deploy/prod/`, `secrets.yaml`, `whitelist/` — cần đúng người (SEC-21) |
| Protected tags `v*` (platform), `universal-app-v*` (chart) (Maintainer) | k8s-platform | role publish chỉ tin `universal-app-v*` |
| Protected environment `production` (approval ≥ 1, deployer = nhóm on-call) | k8s-deploy | cổng prod |
| Runner riêng tag `prod-deployer`, "Protected" (chỉ chạy ref protected), không nhận job untagged | k8s-deploy | chỉ `apply:prod` chạy ở đó |
| Prevent outdated deployment jobs | k8s-deploy | không deploy pipeline cũ |
| Không cho fork MR chạy pipeline có credential | cả hai | token fork có `project_path` khác |
| ECR tag immutability | AWS | version chart bất biến |
| Secret Detection / gitleaks pre-commit | cả hai | chặn plaintext |

Không bật `CI_DEBUG_TRACE`, không `set -x` trong job có credential.

---

## 10. Chưa kiểm chứng

- Chưa pipeline nào chạy trên GitLab thật; chưa role/KMS/ECR thật (toàn placeholder).
- Điều kiện IAM trên claim `environment`/`environment_protected` (§3.2): có thể AWS không hỗ trợ; cần kiểm chứng.
- `environment.action: prepare` trên protected environment cần GitLab/runner đủ mới.
- `renovate/k8s-deploy.json` chưa qua `renovate-config-validator`.
- `sops:decrypt` chưa chạy trong phiên agent (hook); CI chạy với `VERIFY_SOPS_DECRYPT=1`.
- Sau refactor 4.0.0 (bố cục `deploy/<env>/<app>/`): `scripts/verify.sh` và `scripts/e2e.sh` **chưa chạy** (hook local
  chặn); các case discovery được tái hiện bằng lệnh `helmfile` trực tiếp. Render dev/staging/prod trước và sau khi chuyển
  orders-api giống hệt (261/263/265 document, 0 dòng diff) — theo báo cáo của người thực hiện refactor. Bước chuyển
  `environments/` + `infra/` → `clusters/<env>/`: `template`/`list` giống hệt, `build` chỉ khác ở prod (ingress-nginx,
  kube-prometheus-stack còn 1 file values thay vì 2, render như cũ), `lint` 7/7 mỗi env, `check-config-integrity` OK
  32 checks, discovery a–q tái hiện bằng lệnh `helmfile` trực tiếp — cũng theo báo cáo đó, chưa chạy lại khi viết tài liệu.
- Chưa có `secrets.yaml` hay `whitelist/` nào trong k8s-deploy: đường đi SOPS/whitelist của app chỉ được kiểm qua fixture.
