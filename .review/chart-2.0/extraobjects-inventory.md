# Kiểm kê extraObjects của mọi consumer (B2) và cách k8s-cluster-infra dùng chart (B3)

Ngày 2026-11-27. Chart đo: 1.5.0 (`backup-1.5.0/`). Mọi lệnh chạy với `KUBECONFIG=/dev/null`, `--skip-deps`, offline.

## Cách đo

- Release dùng universal-app (lệnh `APP_CHART=<1.5.0> helmfile -e <env> list --skip-deps` trong từng repo):
  - k8s-deploy: dev `grafana`, `namespaces-apps`, `orders-api`; staging `namespaces-apps`, `orders-api`.
  - k8s-cluster-infra: dev/staging `cluster-issuers`, `namespaces-infra`, `platform-rbac` (tier bootstrap),
    `platform-vap` (tier bootstrap-policy).
  - k8s-platform-service: dev/staging **không có release** (`services/<env>/` rỗng, nên `namespaces-services` không được tạo).
  - prod: không chạy (`-e prod` cấm). Prod pin chart 1.3.0.
- Render từng release: `helmfile -e <env> --selector name=<release> template --skip-deps` → `inventory-renders/`.
- Thêm: render values của 4 app k8s-deploy, 79 fixture (`tests/fixtures/{deploy,e2e,discovery}`) và 18 example.
- Chỉ lấy object có `# Source: universal-app/templates/extra-objects.yaml`: `python3 -I inventory.py <renders>`.
- Scope: theo Kubernetes API reference (built-in) và `spec.scope` của CRD upstream (cert-manager, external-secrets).

## Kết quả theo release (dev; staging giống, khác số lượng ghi chú)

| Repo / release | Kind | apiVersion | Scope | metadata.namespace | Số lượng (dev / staging) |
|---|---|---|---|---|---|
| k8s-deploy / `orders-api` (app) | ExternalSecret | external-secrets.io/v1 | namespaced | không đặt | 1 / 1 |
| | SecretStore | external-secrets.io/v1 | namespaced | không đặt | 1 / 1 |
| | ServiceAccount | v1 | namespaced | không đặt | 1 / 1 |
| k8s-deploy / `grafana` (app, chỉ dev) | — | — | — | — | 0 |
| k8s-deploy / `namespaces-apps` (platform, release home `helmfile-apps`) | Namespace | v1 | **cluster** | — | 2 / 1 |
| | RoleBinding | rbac.authorization.k8s.io/v1 | namespaced | `grafana`, `orders` (≠ release ns) | 4 / 2 |
| | NetworkPolicy | networking.k8s.io/v1 | namespaced | `orders` (≠ release ns) | 0 / 2 |
| k8s-cluster-infra / `namespaces-infra` (`helmfile-infra`) | Namespace | v1 | **cluster** | — | 5 / 5 |
| | RoleBinding | rbac.authorization.k8s.io/v1 | namespaced | cert-manager, external-dns, external-secrets, ingress-nginx, monitoring | 10 / 10 |
| k8s-cluster-infra / `platform-rbac` (`kube-system`, tier bootstrap) | ClusterRole | rbac.authorization.k8s.io/v1 | **cluster** | — | 7 / 7 |
| | ClusterRoleBinding | rbac.authorization.k8s.io/v1 | **cluster** | — | 11 / 11 |
| | Namespace | v1 | **cluster** | — | 3 / 3 |
| | Role | rbac.authorization.k8s.io/v1 | namespaced | helmfile-apps, helmfile-infra, helmfile-platform-services, kube-system | 4 / 4 |
| | RoleBinding | rbac.authorization.k8s.io/v1 | namespaced | như trên | 7 / 7 |
| | NetworkPolicy | networking.k8s.io/v1 | namespaced | helmfile-apps, helmfile-infra, helmfile-platform-services | 3 / 3 |
| k8s-cluster-infra / `platform-vap` (`kube-system`, tier bootstrap-policy) | ValidatingAdmissionPolicy | admissionregistration.k8s.io/v1 | **cluster** | — | 4 / 4 |
| | ValidatingAdmissionPolicyBinding | admissionregistration.k8s.io/v1 | **cluster** | — | 4 / 4 |
| k8s-cluster-infra / `cluster-issuers` (`cert-manager`) | ClusterIssuer | cert-manager.io/v1 | **cluster** | — | 1 / 1 |

Fixtures và values của app (79 fixture, 4 values k8s-deploy, 3 env của `orders-api`): chỉ `ExternalSecret`, `SecretStore`,
`ServiceAccount`, không đặt `metadata.namespace`. 18 example: không dùng `extraObjects`.

Kết luận:
- **App** (release `deploy/<env>/<app>`) chỉ cần 3 kind namespaced, không đặt namespace: không bị chế độ app chặn.
- **Release nền tảng** dùng universal-app như một "object carrier": `namespaces-apps` (k8s-deploy),
  `namespaces-services` (k8s-platform-service, khi có service), `namespaces-infra`, `platform-rbac`, `platform-vap`,
  `cluster-issuers` (k8s-cluster-infra). Tất cả cần kind cluster-scoped và/hoặc RBAC và/hoặc namespace khác release:
  **cả 6 phải bật chế độ hạ tầng** khi lên 2.0.0.
- Ngoài 3 repo: helmfile 4.x của k8s-platform (`helmfile.yaml.gotmpl`, chỉ để rollback, cấm sửa) có release `namespaces`
  render Namespace qua `extraObjects`. `scripts/verify.sh` mặc định dùng chart local, nên bước discovery của verify.sh
  sẽ fail với 2.0.0 (followups F-4x).

## B3. k8s-cluster-infra truyền values và pin chart thế nào (chỉ đọc)

- **Pin**: `environments/<env>.yaml` → `appChart.chart` (oci://…, placeholder `CHANGEME-`) + `appChart.version` (dev 1.4.1,
  staging 1.4.1, prod 1.3.0). Helmfile kiểm `chart` có `oci://` và `version` là SemVer cố định. Một version cho mọi release
  dùng chart trong env đó. `APP_CHART=<path>` (chỉ test/local) thay chart và bỏ version; script CI từ chối biến này.
- **Values**:
  - `namespaces-infra`: inline trong `helmfile.yaml.gotmpl`: `deployment: {enabled: false}`, `serviceAccount: {create: false}`,
    `extraObjects` dựng từ `namespaces/<env>.yaml` (Namespace + nhãn PSA) và `rbac/<env>.yaml` (RoleBinding danh tính infra).
  - `platform-rbac`, `platform-vap`: file values `rbac/platform-rbac.yaml.gotmpl`, `rbac/platform-vap.yaml.gotmpl`
    (cùng khung: deployment tắt, serviceAccount tắt, `extraObjects`). Chỉ render khi `rbac/<env>.yaml` có (dev, staging).
  - Component hạ tầng có `chart: appChart` trong `clusters/<env>/infra/<c>/release.yaml` (hiện chỉ `cluster-issuers`):
    `values.yaml` (+ `provider-<p>.yaml`, `<env>.yaml`, `secrets.<env>.enc.yaml` nếu có) của component; version lấy từ
    `appChart`, không được đặt `chartVersion`.
- Không có `_platform/enforced` hay lớp values "enforced" nào trong 3 repo (grep). Lớp platform hiện tại chính là
  `helmfile.yaml.gotmpl` của mỗi repo: cờ hạ tầng được đặt ở đó (external-patches).
