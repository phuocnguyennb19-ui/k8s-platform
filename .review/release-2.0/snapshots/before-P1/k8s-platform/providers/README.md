# Provider adapters

`scripts/helmfile-deploy.sh` chỉ dùng Kubernetes API, Helm và Helmfile. Mọi bước riêng của nền tảng nằm ở
`providers/<provider>/provider.sh`, chọn theo `provider` trong `environments/<env>.yaml` của repo dữ liệu (biến/input `PROVIDER`
chỉ được xác nhận, không đổi được). File đó phải định nghĩa hai hàm:

| Hàm | Việc |
|---|---|
| `provider_auth <diff\|apply> <env>` | Lấy danh tính deploy cho env. CI: credential ngắn hạn, kiểm tra danh tính. Local: dùng credential sẵn có |
| `provider_kubeconfig <context> <cluster>` | Làm cho `context` dùng được (CI có thể tạo kubeconfig tạm) và kiểm tra nó tồn tại. `cluster` = `clusterName` (có thể rỗng) |

Chart registry (GitLab OCI) không phụ thuộc provider. Mode `bootstrap` của `helmfile-deploy.sh` (release tier bootstrap:
releaseHome, RBAC, VAP) chỉ chạy tay với kubeconfig admin; CI từ chối, dù provider nào. Kubernetes RBAC (k8s-cluster-infra `rbac/<env>.yaml`) là ranh giới thật; provider
chỉ ánh xạ danh tính CI → group `kp:<repo>:{plan,apply}`.

Phần hạ tầng riêng của provider (LoadBalancer annotation, DNS backend, StorageClass, workload identity) không nằm ở đây mà ở dữ liệu:
`k8s-cluster-infra/clusters/<env>/infra/<component>/provider-<provider>.yaml`, `providers: [...]` trong release.yaml, và values của app
theo env (vd annotation IRSA chỉ có trong env aws).

## Ma trận provider

| Provider | Thư mục | Trạng thái | Bằng chứng |
|---|---|---|---|
| Generic (kubeadm, on-prem, bare metal, k3s, RKE2, minikube, kind, cluster managed dùng kubeconfig thường) | `generic/` | **Integration tested** (local) | 2026-11-20: minikube v1.30.14 + Calico, deploy bằng danh tính least-privilege, NetworkPolicy/PVC/PSA/rollback (§7.3); hạ tầng KPS, cert-manager, ESO + Vault, ingress-nginx (NodePort) (§9.3). Chưa chạy trong GitLab CI; HA/backup chưa test |
| AWS EKS | `aws/` | Designed but not validated | Chưa chạy trên GitLab/AWS thật. Cần: IAM role OIDC `gitlab-<repo>-{plan,apply}-<env>` + EKS access entry → group `kp:<repo>:{plan,apply}` |
| GKE, AKS | – | Not supported | Có thể dùng `generic` với kubeconfig/OIDC; hoặc thêm `providers/<name>/provider.sh` với hai hàm trên |

Thêm provider mới: một file `provider.sh` + (nếu cần) `provider-<name>.yaml` cạnh component hạ tầng. Không phải sửa chart `universal-app`.
