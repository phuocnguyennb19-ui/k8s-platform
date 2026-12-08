# k8s-deploy

Dữ liệu deploy của **app nghiệp vụ** theo môi trường, cùng Helmfile riêng của repo này: app (universal-app) và release
`namespaces-apps`. Hạ tầng cluster ở `k8s-cluster-infra`, shared service ở `k8s-platform-service`. Chart, CI template, script
và policy ở `k8s-platform`, pin một tag trong `.gitlab-ci.yml` (`v4.1.0`). Bố cục 4 repo: `k8s-platform/docs/MIGRATION.md`.

```text
k8s-deploy/
├── .gitlab-ci.yml          # include ci/templates/{validate,security-scan,deploy-helmfile}.yml của k8s-platform ở MỘT tag
├── helmfile.yaml.gotmpl    # discovery deploy/<env>/<app>/ + whitelist + namespaces-apps
├── environments/<env>.yaml # đích (kubeContext), version universal-app, Pod Security, default-deny
├── schemas/environment.yaml
├── policies/
│   ├── namespaces.yaml               # namespace hệ thống + namespace của repo khác (cấm)
│   └── cluster-scoped-allowlist.yaml # ngoại lệ Kyverno (mặc định rỗng)
├── .sops.yaml              # rule SOPS cho deploy/<env>/<app>/secrets.yaml
├── renovate.json, CODEOWNERS
└── deploy/<env>/
    ├── <app>/values.yaml   # bắt buộc: chart values universal-app, đầy đủ cho env này
    ├── <app>/secrets.yaml  # tùy chọn: SOPS, chỉ secret.stringData / secret.data
    └── whitelist/<app>.yaml
```

## Quy tắc

- **Environment-first**: `deploy/<env>/<app>/`. Mỗi env có danh sách app riêng.
- **Tên thư mục = tên Helm release** (DNS-1123). Namespace = `namespaceOverride`, không có thì bằng tên thư mục. Không được
  là namespace hệ thống, namespace hạ tầng hay namespace của k8s-platform-service (`policies/namespaces.yaml`) → Helmfile fail.
  Tên `namespaces*` dành riêng.
- **Không values chung**: thư mục app chỉ chứa `values.yaml` và `secrets.yaml`.
- **Chart**: universal-app, chart OCI + version trong `environments/<env>.yaml` (`appChart`, GitLab OCI registry).
- App không được tạo object cấp cluster, bind `cluster-admin/admin/edit`, chạy pod privileged/hostPath/host namespace hay dùng
  image `latest` (Kyverno, `k8s-platform/policy/kyverno/`). Ngoại lệ: `policies/cluster-scoped-allowlist.yaml` + review security.

## Thêm application

1. Tạo `deploy/<env>/<app>/values.yaml` ở mỗi env cần chạy (ví dụ: `k8s-platform/charts/universal-app/examples/`).
2. Secret: `deploy/<env>/<app>/secrets.yaml` chỉ có `secret.stringData.<KEY>`, mã hóa trước khi commit:
   `sops encrypt --in-place deploy/<env>/<app>/secrets.yaml` (đọc `.sops.yaml` của repo này).
3. Mở MR. Không sửa Helmfile hay CI.

## Whitelist (tùy chọn)

`deploy/<env>/whitelist/<app>.yaml` chỉ được đặt: `networkPolicy.ingress`, `networkPolicy.egress`, `ingress.annotations`,
`service.loadBalancerSourceRanges`. Chỉ **thêm** (fail nếu values.yaml đã đặt cùng key, nếu tài nguyên đang tắt, nếu không có
app cùng tên).

## Kiểm tra và deploy

Chạy từ thư mục repo này. Chart chưa phát hành → render local với `APP_CHART` (chỉ local; CI từ chối):

```bash
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev list
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev template
APP_CHART=../k8s-platform/charts/universal-app ../k8s-platform/scripts/validate-repo.sh dev staging
```

- **CI**: MR → validate dev/staging/prod + scan + diff dev; nhánh mặc định → apply dev (tự động) → staging (manual) →
  `placeholders:prod` + diff prod → apply prod (manual, protected environment, runner `prod-deployer`).
- `diff`/`apply` vào cluster: `../k8s-platform/scripts/helmfile-deploy.sh <env> diff|apply` (đích từ `environments/<env>.yaml`).
  Apply fail trước khi ghi nếu cluster thiếu API trong `apiVersions` → deploy `k8s-cluster-infra` trước.

## Kiểm tra sau deploy

`helmfile-deploy.sh … apply` kiểm mọi release của repo này ở trạng thái `deployed`. Thủ công:
`helm --kube-context <ctx> -n <namespace> status <app>`, `kubectl --context <ctx> -n <namespace> rollout status deploy/<app>`.

## Gỡ application

Có phê duyệt (thao tác phá hủy): 1) `helmfile -e <env> --kube-context <ctx> -l app=<app> destroy` (người vận hành, nêu đích
danh); 2) xóa `deploy/<env>/<app>/` (và whitelist) trong MR. Chỉ xóa thư mục thì release **vẫn chạy**. Namespace có
`helm.sh/resource-policy: keep` nên không bị xóa theo.

## Rollback về pipeline 4.x

Khôi phục `.gitlab-ci.yml` include `ref: v4.0.0`, `file: ci/k8s-deploy.gitlab-ci.yml` (chi tiết: `k8s-platform/docs/MIGRATION.md` §6).
