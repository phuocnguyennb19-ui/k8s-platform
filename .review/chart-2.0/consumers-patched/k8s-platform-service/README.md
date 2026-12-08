# k8s-platform-service

Shared service chạy trên Kubernetes theo môi trường (Redis/Valkey, Kafka, RabbitMQ, PostgreSQL, MySQL, MongoDB, MinIO...),
với Helmfile riêng: release `namespaces-services` cộng một release cho mỗi service. Repo được tạo ở bước 5 của migration
(2026-11-20) và **chưa có service nào**. Env rỗng là hợp lệ: không render release nào và apply trả rc=0.

```text
k8s-platform-service/
├── helmfile.yaml.gotmpl
├── environments/<env>.yaml   # đích (cùng cluster với k8s-deploy), version universal-app, Pod Security
├── schemas/environment.yaml
├── policies/
│   ├── namespaces.yaml               # owned: namespace repo này sở hữu; system/forbidden: cấm
│   └── cluster-scoped-allowlist.yaml
├── services/<env>/<service>/
│   ├── values.yaml           # bắt buộc
│   ├── release.yaml          # tùy chọn: chart (oci://... hoặc <repo>/<chart> trong repositories.yaml), chartVersion, namespace
│   └── secrets.yaml          # tùy chọn: SOPS, mã hóa TOÀN BỘ giá trị
├── repositories.yaml         # tùy chọn: Helm repo HTTP cho chart không có bản OCI
├── .sops.yaml, .gitlab-ci.yml, renovate.json, CODEOWNERS
```

## Ranh giới

| Thuộc repo này | Không thuộc |
|---|---|
| Service dùng chung giữa nhiều app, có namespace, owner và vòng đời riêng | App nghiệp vụ và dependency riêng của một app (`k8s-deploy`) |
| Chart ngoài pin version (stateful: chart chuyên dụng hoặc Operator) | Hạ tầng cluster, CRD/Operator cấp cluster (`k8s-cluster-infra`) |
| Namespace có trong `policies/namespaces.yaml` (`owned`) | Mã nguồn chart (`k8s-platform`); không copy chart ngoài vào repo |

## Thêm service

1. Khai namespace vào `policies/namespaces.yaml` (`owned`), **và** vào `k8s-deploy/policies/namespaces.yaml`
   (`forbidden.k8s-platform-service`). Cả hai thay đổi đều cần review của security (CODEOWNERS).
2. Tạo `services/<env>/<service>/values.yaml`.
   - Service stateless có thể dùng universal-app, không cần `release.yaml`.
   - Service stateful dùng chart ngoài: tạo `release.yaml` với `chart: oci://...`, `chartVersion` pin cụ thể, `namespace`.
3. Secret: `services/<env>/<service>/secrets.yaml`, mã hóa bằng `sops encrypt --in-place …`. Rule ở đây mã hóa mọi giá trị.
4. Nếu Operator cần CRD, CRD đó cài ở `k8s-cluster-infra` và khai API trong `environments/<env>.yaml` (`apiVersions`).

Helmfile fail nếu:
- namespace chưa nằm trong `owned`, hoặc thuộc hệ thống/repo khác;
- `release.yaml` có key lạ hoặc thiếu `chartVersion`;
- dùng chart local;
- `secrets.yaml` chưa mã hóa.

## Lệnh

```bash
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev --allow-no-matching-release list
APP_CHART=../k8s-platform/charts/universal-app ../k8s-platform/scripts/validate-repo.sh dev staging
../k8s-platform/scripts/helmfile-deploy.sh <env> diff|apply
```

## Rủi ro đã biết

- Danh sách namespace sở hữu phải đồng bộ tay với `k8s-deploy`.
- RBAC/IAM riêng cho repo (bước 6b) chưa làm.
