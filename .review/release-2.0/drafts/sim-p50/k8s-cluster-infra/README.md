# k8s-cluster-infra

Hạ tầng dùng chung của từng cluster: cert-manager, external-dns, external-secrets, ingress-nginx, kube-prometheus-stack, và
các namespace hạ tầng (release `namespaces-infra`). Mỗi env tương ứng một cluster. Nguồn: `k8s-platform/clusters/<env>/`
(migrate 2026-11-20, bước 1; render giống từng byte, xem `k8s-platform/docs/MIGRATION.md`).

**Deploy repo này TRƯỚC** `k8s-deploy` và `k8s-platform-service`. Hai repo đó cần CRD (ServiceMonitor...) và ingress
controller do repo này cài, và sẽ fail trước khi ghi nếu thiếu.

```text
k8s-cluster-infra/
├── helmfile.yaml.gotmpl            # namespaces-infra + một release cho mỗi clusters/<env>/infra/<component>/release.yaml
├── environments/<env>.yaml         # kubeContext, clusterName, domain, awsRegion, kubeVersion, appChart (chỉ cho namespaces-infra)
├── schemas/environment.yaml
├── namespaces/<env>.yaml           # namespace hạ tầng repo này SỞ HỮU + mức Pod Security enforce
├── clusters/<env>/infra/
│   ├── _shared/repositories.yaml   # Helm repo HTTP
│   └── <component>/release.yaml    # chart, chartVersion (pin), namespace, needs (+ values.yaml[.gotmpl], <env>.yaml,
│                                   #   secrets.<env>.enc.yaml)
├── policies/
│   ├── namespaces.yaml             # namespace hệ thống (không sở hữu), releaseHome
│   └── cluster-scoped-allowlist.yaml  # repo này được tạo object cấp cluster (controller, CRD)
├── .sops.yaml, .gitlab-ci.yml, renovate.json, CODEOWNERS
```

## Ranh giới

| Thuộc repo này | Không thuộc |
|---|---|
| Controller, CRD, monitoring stack; object cấp cluster | App nghiệp vụ (`k8s-deploy`) |
| Namespace trong `namespaces/<env>.yaml` | Shared service (`k8s-platform-service`) |
| Đích cluster (`environments/<env>.yaml`) | Mã nguồn chart `universal-app` (`k8s-platform`) |

Release trong `clusters/<env>/infra/` chỉ được deploy vào namespace có trong `namespaces/<env>.yaml`, không thì Helmfile
fail. Thêm hoặc bớt namespace hạ tầng thì phải cập nhật luôn `policies/namespaces.yaml` (mục `forbidden.k8s-cluster-infra`)
của `k8s-deploy` và `k8s-platform-service`.

## Lệnh

```bash
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev list          # APP_CHART: chart chưa phát hành (local)
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev template
APP_CHART=../k8s-platform/charts/universal-app ../k8s-platform/scripts/validate-repo.sh dev staging
../k8s-platform/scripts/helmfile-deploy.sh <env> diff|apply                   # đích từ environments/<env>.yaml
```

Thêm thành phần: tạo `clusters/<env>/infra/<name>/release.yaml` (`chart`, `chartVersion` pin, `namespace` có trong
`namespaces/<env>.yaml`) và `values.yaml`, làm cho từng cluster cần. Secret: `secrets.<env>.enc.yaml` (SOPS, mã hóa dưới
`data`/`stringData`).

## Rủi ro đã biết

- ingress-nginx đã ngừng bảo trì (11/2025, hết vá từ 3/2026). Thay bằng Gateway API hoặc controller khác theo kế hoạch riêng (H8).
- Scan IaC/image trong CI để `allow_failure`, vì manifest đến từ chart upstream; cần triage findings trước khi bật chặn.
- RBAC/IAM riêng cho repo (bước 6b) chưa làm. Role đặt tên `gitlab-k8s-cluster-infra-{plan,apply}-<env>` trong `.gitlab-ci.yml`.
