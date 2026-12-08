# Consumer của universal-app dùng cho review chart 1.5 (B2)

Ngày: 2026-11-27. Nguồn liệt kê: `tests/fixtures/{deploy,e2e,discovery}/**` và `renovate/consumers.json`.

`renovate/consumers.json` là preset Renovate cho 3 repo của layout 4-repo: `k8s-cluster-infra`, `k8s-deploy`,
`k8s-platform-service`. URL trong file là placeholder (`CHANGEME-gitlab-group`), nên tôi dùng bản sao local ở
`~/Dylan/kubernetes/<repo>` (đều truy cập được). Không có consumer nào ngoài 3 repo này.

Mọi render đều chạy offline bằng `.review/chart-1.5/render.sh` (Kubernetes 1.30.0, đúng `kubeVersion` của mọi
`environments/<env>.yaml` và `clusters/<env>/config.yaml`, kèm `--api-versions` gateway.networking.k8s.io/v1 và
monitoring.coreos.com/v1). Release = tên thư mục, namespace = `namespaceOverride` hoặc tên thư mục, giống
helmfile auto-discovery.

## 1. Fixtures của platform (`tests/fixtures/`)

| Nhóm | Số file values | Biến thể render | Ghi chú |
|---|---|---|---|
| `deploy/{dev,staging,prod}/orders-api` | 3 | values | |
| `e2e/deploy/<env>/<app>` (debug-tools, e2e-ds, e2e-sts, payments-api, report-cron) | 9 | values; values + `overlays/deploy/common.yaml` + `overlays/deploy/<app>.yaml`; values + `overlays/dry-run/common.yaml` | thứ tự giống `scripts/e2e.sh` (overlay nạp cuối) |
| `e2e/h-new-app/<env>/e2e-hello` | 3 | values | |
| `discovery/<case>/deploy/<env>/<app>` | 40 | values; values + `whitelist/<app>.yaml` nếu có | 3 ca âm cố ý render lỗi ở cả 1.4.1: `h-unknown-key/typo-svc` (schema), `p-names/Bad_Name` (tên release), `p-names/broken-svc` (YAML hỏng) |

Không render: `secrets.yaml` (stub SOPS giả, không giải mã được), `e2e/state-values*.yaml`, `kind-config.yaml`,
`ingress-nginx-values.yaml` (không phải values của universal-app), file rác cố ý của ca `j-stray-file`.

## 2. Consumer thật (repo anh em)

| Repo | Cách render | Đối tượng |
|---|---|---|
| `k8s-deploy` | `helm template` từng `deploy/<env>/<app>/values.yaml` (+ whitelist) | dev: grafana, orders-api; staging: orders-api; prod: orders-api (chỉ render offline, prod đang ghim chart 1.3.0) |
| `k8s-deploy` | `APP_CHART=<chart> helmfile -e {dev,staging} template --skip-deps` | mọi release (namespaces-apps + app) |
| `k8s-cluster-infra` | `APP_CHART=<chart> helmfile -e {dev,staging} --selector name=namespaces-infra template --skip-deps` | release duy nhất dùng universal-app (`namespaces-infra`) |
| `k8s-platform-service` | như trên | `services/<env>/` đang rỗng: helmfile báo "no releases found" ở cả 1.4.1 (giữ làm ca so sánh) |

Không chạy `helmfile -e prod` (chính sách: Claude không chạy prod, kể cả template).

## 3. Kết quả quét B5 (trên values và trên render 1.4.1)

Lệnh: `python3 -I .review/chart-1.5/tool.py b5 .review/chart-1.5/baseline/render` và grep/yq trên 96 file values
(danh sách ở trên + `examples/*.yaml`).

| Kiểm tra | Kết quả |
|---|---|
| `extraPodSpec` (shared hoặc trong workload) | Không consumer nào dùng. Chỉ `examples/09-init-sidecars.yaml` dùng: `dnsConfig`, `hostAliases` (shared), `shareProcessNamespace` (worker) |
| `nodeName`, `schedulerName`, `hostNetwork/PID/IPC`, `hostUsers`, `hostPath`, `runtimeClassName`, `ephemeralContainers` | 0 kết quả |
| HPA có target utilization mà container `app` thiếu request tương ứng | 0 (8 file render có HPA) |
| PDB chọn DaemonSet | 0 (15 file có PDB, 4 có DaemonSet) |
| Port Ingress là chuỗi số / tên không phải port của Service | 0 (20 file có Ingress). Mọi `ingress.hosts[].paths[].port` trong values là `http` và khớp port của Service |
| HTTPRoute backendRef port dạng chuỗi | 0 (1 file có HTTPRoute) |

**Không consumer nào bị ảnh hưởng.** Example bị ảnh hưởng duy nhất là `examples/09` (`shareProcessNamespace`), xem
decision log D-05.
