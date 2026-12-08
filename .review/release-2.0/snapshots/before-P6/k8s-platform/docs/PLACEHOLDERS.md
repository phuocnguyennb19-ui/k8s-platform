# PLACEHOLDERS — Giá trị giả cần thay trước khi dùng thật

Mọi giá trị giả có tiền tố `CHANGEME-` + mô tả kebab-case. Bảng dưới lấy từ lệnh quét (2026-11-17, sau refactor
platform 4.0.0), chạy từ thư mục chứa hai repo:

```bash
grep -rhoE 'CHANGEME-[A-Za-z0-9-]*[A-Za-z0-9]' k8s-platform k8s-deploy --exclude-dir=docs --exclude-dir=tests --exclude-dir=.verify | sort | uniq -c
```

`scripts/verify.sh` **FAIL ở bước `placeholders:prod`** khi còn token trong file ảnh hưởng prod; dev/staging chỉ WARN.
Job CI `diff:prod`/`apply:prod` chạy cùng kiểm tra. Chữ hoa trong token làm host/tên DNS không hợp lệ — cố ý, để không
apply nhầm. Đường dẫn dưới đây tương đối với `k8s-platform/` trừ khi ghi `k8s-deploy/`.

| Token | File | Ý nghĩa | Ai cung cấp |
|---|---|---|---|
| `CHANGEME-aws-account-id` | `clusters/<env>/config.yaml` (`appChart.chart`), `k8s-deploy/deploy/<env>/orders-api/values.yaml` (`global.imageRegistry`, IRSA ARN `arn:aws:iam::CHANGEME-aws-account-id:role/...`), `.gitlab-ci.yml`, `ci/k8s-deploy.gitlab-ci.yml` (`CHART_REGISTRY`, role chart-pull), `renovate/k8s-deploy.json`, `README.md` | Account AWS "tooling" chứa ECR (chart + image) | Cloud/Platform team |
| `CHANGEME-aws-account-id-<env>` | `.sops.yaml`, `ci/k8s-deploy.gitlab-ci.yml` | Account AWS của từng env (KMS, role OIDC, EKS) | Cloud/Platform team |
| `CHANGEME-kms-key-id-<env>` | `.sops.yaml` | KMS key SOPS theo env | Security / Cloud team |
| `CHANGEME-age-recipient-team` | `.sops.yaml` | Public key age cho SOPS local (dev) | Platform team (mỗi thành viên) |
| `CHANGEME-kube-context-<env>` | `clusters/<env>/config.yaml` (`kubeContext`) | Tên kube-context Helmfile dùng | Platform team |
| `CHANGEME-eks-cluster-<env>` | `clusters/<env>/config.yaml` (`clusterName`; dùng làm `txtOwnerId` trong `clusters/<env>/infra/external-dns/values.yaml.gotmpl`) | Tên cluster EKS | Platform team |
| `CHANGEME-base-domain` | `clusters/<env>/config.yaml` (`domain` = `<env>.CHANGEME-base-domain`), `k8s-deploy/deploy/<env>/orders-api/values.yaml` (host Ingress `orders.<env>.CHANGEME-base-domain`) | Domain gốc cho Ingress/external-dns | DNS owner / Platform |
| `CHANGEME-git-host` | `.gitlab-ci.yml`, `ci/k8s-deploy.gitlab-ci.yml` (OIDC `aud`) | Host GitLab | DevOps lead |
| `CHANGEME-gitlab-group` | `ci/k8s-deploy.gitlab-ci.yml` (`PLATFORM_PROJECT`), `CODEOWNERS`, `renovate/k8s-deploy.json`, `policy/cluster-scoped-allowlist.yaml`; `k8s-deploy/.gitlab-ci.yml` (include project), `k8s-deploy/CODEOWNERS` | Group/project GitLab (OIDC `sub`, CODEOWNERS, include) | DevOps lead |
| `CHANGEME-orders-api-secrets-<env>` | `k8s-deploy/deploy/<env>/orders-api/values.yaml` (`extraObjects`, annotation `eks.amazonaws.com/role-arn`) | IAM role IRSA cho SecretStore của orders-api (quyền `secret:<env>/orders-api/*`) | Cloud/Security team |
| `CHANGEME-helmfile-helm3-image`, `CHANGEME-digest` | `.gitlab-ci.yml`, `ci/k8s-deploy.gitlab-ci.yml` (`DEPLOY_IMAGE`) | Image CI có Helm 3 + helmfile v1 + sops/age/kubectl/yq/helm-diff/helm-secrets/aws-cli, pin digest | Platform team |

Mỗi `deploy/<env>/<app>/values.yaml` độc lập (không values chung), nên token của app phải thay trong **từng** file env.

Token trong `tests/fixtures/` (vd `tests/fixtures/deploy/` = bản sao của `k8s-deploy/deploy/`) là dữ liệu test, không
thay. `charts/universal-app` không chứa `CHANGEME-`. `docs/PLATFORM.md` dùng cùng token trong ví dụ trust policy/IAM —
thay khi tạo IAM thật (Terraform, ngoài repo này).

## Không phải placeholder (giả định của dự án)
`ap-southeast-1` (region), `letsencrypt` (ClusterIssuer), tên role `gitlab-k8s-deploy-{plan,apply}-<env>` (quy ước đặt
tên), version chart upstream ở `clusters/<env>/infra/`.

## Bố cục 4 repo (platform 4.1.0, migrate 2026-11-20)

Quét lại cho bố cục mới, chạy từ thư mục chứa các repo:

```bash
grep -rhoE 'CHANGEME-[A-Za-z0-9-]*[A-Za-z0-9]' k8s-cluster-infra k8s-deploy k8s-platform-service \
  k8s-platform/ci/templates k8s-platform/providers k8s-platform/renovate/consumers.json --exclude-dir=.validate | sort | uniq -c
```

Gate placeholder của prod: `scripts/validate-repo.sh --only placeholders prod` (job `placeholders:prod` và `apply:prod` trong
`ci/templates/deploy-helmfile.yml`) FAIL khi `environments/prod.yaml` còn `CHANGEME-`. `helmfile-deploy.sh` từ chối
mọi target `CHANGEME-*`.

| Token | File | Ý nghĩa | Ai cung cấp |
|---|---|---|---|
| `CHANGEME-gitlab-registry-host` | `environments/<env>.yaml` (`appChart.chart`) của cả 3 repo, `renovate/consumers.json` | Host GitLab container registry (`$CI_REGISTRY`) chứa `<group>/k8s-platform/charts/universal-app` | DevOps lead |
| `CHANGEME-gitlab-group` | `.gitlab-ci.yml` (include project), `CODEOWNERS`, `environments/<env>.yaml`, `renovate.json` của 3 repo; `ci/templates/*.yml` (input `platform_project`) | Group GitLab | DevOps lead |
| `CHANGEME-aws-account-id-<env>` | `.gitlab-ci.yml` (inputs `<env>_account_id`, role ARN), `.sops.yaml` của 3 repo | Account AWS từng env | Cloud/Platform team |
| `CHANGEME-kms-key-id-<env>`, `CHANGEME-age-recipient-team` | `.sops.yaml` của 3 repo | KMS key SOPS theo env, age public key dev | Security / Platform team |
| `CHANGEME-kube-context-<env>`, `CHANGEME-eks-cluster-<env>` | `environments/<env>.yaml` của 3 repo | Đích deploy | Platform team |
| `CHANGEME-base-domain` | `k8s-cluster-infra/environments/<env>.yaml` (`domain`) | Domain gốc cho external-dns | DNS owner |
| `CHANGEME-git-host` | `ci/templates/deploy-helmfile.yml` (input `id_token_aud`), `ci/templates/chart-release.yml` (lệnh verify cosign) | Host GitLab | DevOps lead |
| `CHANGEME-helmfile-helm3-image`, `CHANGEME-digest` | `ci/templates/{validate,deploy-helmfile}.yml` (input `deploy_image`) | Image CI: Helm 3, helmfile v1, yq, kubectl, kubeconform, kyverno ≥ 1.20, yamllint, helm-diff, helm-secrets, sops, aws-cli; pin digest | Platform team |

Bổ sung 2026-11-20 (provider + RBAC): không thêm token `CHANGEME-` mới. Giá trị theo quy ước (không phải placeholder, đổi được):
`provider` trong `environments/<env>.yaml` (hiện `aws`), group Kubernetes `kp:<repo>:{plan,apply}` (`k8s-cluster-infra/rbac/<env>.yaml`
và `rbac.*` trong `environments/<env>.yaml` của repo consumer — phải khớp nhau). Provider `generic` trong CI cần input
`<env>_k8s_username_{plan,apply}` (username thật mà `kubectl auth whoami` trả về) và KUBECONFIG từ GitLab agent hoặc File variable
theo environment — do Platform team cung cấp khi có cluster.

Bổ sung phiên 3 (2026-11-20): không thêm token `CHANGEME-`. Quy ước mới (đổi được, phải khớp giữa các repo): releaseHome
`helmfile-infra` / `helmfile-apps` / `helmfile-platform-services` (`policies/namespaces.yaml` mỗi repo ↔ `k8s-cluster-infra/rbac/<env>.yaml`).
Danh tính **bootstrap** không phải placeholder trong repo: là kubeconfig admin của cluster do Platform team giữ, chỉ dùng cho
`helmfile-deploy.sh <env> bootstrap`.

Bổ sung phiên 4 (2026-11-23): không thêm token `CHANGEME-`. Theo env:

| | Dev | Staging | Prod |
|---|---|---|---|
| Token `CHANGEME-` trong `environments/<env>.yaml` (3 repo) | 4 dòng (WARN, chặn deploy) | 4 dòng | còn → gate `placeholders:prod` FAIL (đúng thiết kế) |
| `.sops.yaml` | KMS dev + age team | KMS staging | KMS prod |

Yêu cầu ngoài repo (không phải placeholder, nhưng thiếu thì BLOCKED):

| Nhóm | Cần | Dùng ở |
|---|---|---|
| Provider generic | kubeconfig/OIDC thật cho từng group `kp:<repo>:{plan,apply}` (+ `kp:k8s-cluster-infra:rbac` nếu bật Option B); input CI `<env>_k8s_username_{plan,apply}`; StorageClass mặc định; LoadBalancer (MetalLB...) hoặc NodePort cho ingress; backend secret cho ESO (Vault: auth Kubernetes, role theo namespace + SA); age key cho SOPS (hoặc Vault Transit) | `providers/generic`, MIGRATION §9.3, §9.7 |
| Provider AWS | account mỗi env, IAM role OIDC `gitlab-<repo>-{plan,apply}-<env>`, EKS access entry → group `kp:*`, IRSA/Pod Identity cho ESO/external-dns, KMS SOPS, ECR, Route53 | `providers/aws`, PLATFORM.md |
| GitLab | instance + group, container registry (OCI chart), runner, protected environments, image CI pin digest | `ci/templates/*.yml` |
| Bootstrap trước pipeline | kubeconfig admin (danh tính bootstrap); Secret `grafana-admin` trong `monitoring` trước kube-prometheus-stack | MIGRATION §8.3 |
| Phụ thuộc app | DB, Kafka, external API thật (chưa có → connectivity BLOCKED) | MIGRATION §9.3 |

Role IAM theo quy ước `gitlab-<repo>-{plan,apply}-<env>` (mỗi repo một bộ role, bước 6b) — tên do repo định, ARN thật cần
tạo (Terraform, ngoài các repo này) và phải được duyệt.
