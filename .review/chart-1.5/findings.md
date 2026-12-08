# C0. Xác minh trên chart 1.4.1 (chỉ đọc)

Ngày 2026-11-27. Chart đo: bản sao đóng băng `.review/chart-1.5/backup-1.4.1/universal-app` (giống hệt
`charts/universal-app` trước khi sửa). Bằng chứng thô ở `.review/chart-1.5/evidence/`.

## C0.1 Bật HPA có bỏ `spec.replicas` không?

**Có, cho cả 3 trường hợp.** `_helpers.tpl:413` chỉ render `replicas` khi kind ≠ DaemonSet và autoscaling của chính
workload đó tắt; worker dùng `workers.<key>.autoscaling` riêng.

| Workload | autoscaling | `replicas` trong values | `spec.replicas` render |
|---|---|---|---|
| Deployment chính | bật | 5 | không có |
| Deployment chính | tắt | 5 | 5 |
| StatefulSet chính | bật | 5 | không có |
| StatefulSet chính | tắt | 5 | 5 |
| worker `w` | bật (riêng) | 4 | không có |
| worker `v` | tắt | 4 | 4 |

Lệnh (trích `evidence/c0-hpa-selector.txt`):
```bash
helm template d charts/universal-app --set deployment.kind=StatefulSet --set deployment.replicas=5 \
  --set autoscaling.enabled=true --set deployment.resources.requests.cpu=100m | yq 'select(.kind=="StatefulSet") | .spec.replicas'
helm template d charts/universal-app --set 'workers.w.command={x}' --set workers.w.replicas=4 --set workers.w.autoscaling.enabled=true \
  --set workers.w.autoscaling.maxReplicas=5 --set workers.w.resources.requests.cpu=100m --set 'workers.v.command={x}' --set workers.v.replicas=4 \
  | yq 'select(.kind=="Deployment") | {"name": .metadata.name, "replicas": .spec.replicas}'
```

## C0.2 Version (hoặc label đổi theo release) có nằm trong selector không?

**Không.** `universal-app.selectorLabels` (`_helpers.tpl:41`) chỉ có `app.kubernetes.io/name`, `app.kubernetes.io/instance`
và `app.kubernetes.io/component` (không có component cho NetworkPolicy). `app.kubernetes.io/version` và `helm.sh/chart` chỉ
có trong `metadata.labels`.

Quét bằng `tool.selectors()` trên **304 object có selector** của toàn bộ 143 file render baseline (Deployment/StatefulSet/
DaemonSet `spec.selector` và nhãn template tương ứng, Service, PDB, ServiceMonitor, NetworkPolicy `podSelector`, HPA
`scaleTargetRef`): **0** selector chứa `app.kubernetes.io/version` hoặc `helm.sh/chart`. Như vậy C4 được phép đổi label
version của worker.

## C0.3 Render cùng values 2 lần có giống từng byte không?

**Có.** values mặc định + 17 example: 18/18 `cmp` giống nhau (`evidence/c0-idempotency.txt`). Toàn bộ 143 file của
`render.sh` (examples × 3 version K8s, fixtures, consumer, helmfile) chạy lại lần 2: `diff -r` không khác byte nào.
Template sắp key (`sortAlpha`, `toYaml`) và không dùng `randAlphaNum`, `now`, `uuidv4`, `lookup`.

## C0.4 Field nào trong `extraPodSpec` lọt vào manifest (1.4.1)?

`bash .review/chart-1.5/probe-extrapodspec.sh <chart>` đặt từng field qua `extraPodSpec` dùng chung và qua
`deployment.`, `workers.w.`, `jobs.j.`, `cronJobs.c.extraPodSpec`, rồi đọc pod spec đã render. Kết quả trên 1.4.1 giống nhau
ở cả 5 đường (`evidence/c0-extrapodspec-1.4.1.txt`):

| Field | 1.4.1 | Ghi chú |
|---|---|---|
| nodeName | **LỌT** | bỏ qua scheduler, nodeSelector, taint NoSchedule |
| schedulerName | **LỌT** | scheduler khác, cũng bỏ qua ràng buộc lịch |
| hostNetwork | **LỌT** | Kyverno `disallow-privileged-pods` có chặn |
| hostPID | **LỌT** | Kyverno có chặn |
| hostIPC | **LỌT** | Kyverno có chặn |
| hostUsers | **LỌT** | |
| serviceAccountName | bị từ chối | có key riêng `serviceAccountName` / `serviceAccount.*` |
| serviceAccount | **LỌT** | alias đã deprecated của `serviceAccountName`: **lách được** chặn serviceAccountName |
| automountServiceAccountToken | bị từ chối | |
| runtimeClassName | **LỌT** | README 1.4.1 còn lấy làm ví dụ |
| shareProcessNamespace | **LỌT** | `examples/09` dùng |
| priorityClassName | bị từ chối | |
| preemptionPolicy | **LỌT** | |
| volumes | bị từ chối | nhưng `volumes`/`extraVolumes`/`<workload>.volumes` raw vẫn nhận `hostPath` (xem C1) |
| securityContext | bị từ chối | |
| containers | bị từ chối | |
| initContainers | bị từ chối | |
| ephemeralContainers | **LỌT** | |
| overhead | **LỌT** | do RuntimeClass đặt; API server từ chối khi set tay |
| os | **LỌT** | |
| resourceClaims | **LỌT** | |
| schedulingGates | **LỌT** | |
| nodeSelector | bị từ chối | |
| tolerations | bị từ chối | |
| affinity | bị từ chối | |
| topologySpreadConstraints | bị từ chối | |

Tổng: 15/26 field lọt, ở cả 5 đường. Denylist 14 field của 1.4.1 không chặn được field mới của Kubernetes
(`hostUsers`, `resourceClaims`, `schedulingGates` đều là field mới) và bị lách qua alias `serviceAccount`.

Đường khác đặt được field an ninh (ngoài `extraPodSpec`):
- `volumes`, `extraVolumes`, `<workload>.volumes`: raw, nhận `hostPath`. 0 consumer dùng (B5).
- `extraObjects`: render object tùy ý, kể cả Pod/Deployment/DaemonSet/Job có `hostNetwork`. Baseline chỉ dùng
  `extraObjects` cho Namespace (13), RoleBinding (26), ServiceAccount (8), SecretStore (8), ExternalSecret (8), NetworkPolicy (2).
- Schema của `deployment`, `workers.*`, `jobs.*`, `cronJobs.*` đều `additionalProperties: false`, nên `deployment.hostNetwork`
  và tương tự bị schema từ chối.
- `serviceAccountName`, `podSecurityContext`, `securityContext`, `priorityClassName`, `nodeSelector`, `tolerations`, `affinity`:
  có key riêng được chart quản lý (đường hợp lệ, có schema).

## C0.5 Phiên bản Kubernetes nhỏ nhất thực sự cần hỗ trợ

| Nguồn | Giá trị |
|---|---|
| `clusters/{dev,staging,prod}/config.yaml` (layout 4.x) | `kubeVersion: "1.30.0"` |
| `k8s-deploy`, `k8s-cluster-infra` `environments/{dev,staging,prod}.yaml` | `kubeVersion: "1.30.0"` |
| `preflight/requirements.yaml` | không ghi version K8s (chỉ API: metrics.k8s.io, monitoring.coreos.com, external-secrets.io, cert-manager.io, elbv2) |
| Cluster test (CLAUDE.md) | `kp-p31-disposable` v1.30.14; minikube (không ghi version) |
| `Chart.yaml` | `kubeVersion: ">=1.25.0-0"` |
| `tests/validate.sh` | 1.25.0, 1.30.0, 1.33.0 |

Thấp nhất thực sự cần: **1.30**. Đề xuất ma trận (chưa đổi trong bản này, ghi ở followups): 1.30.0 (sàn thật), 1.31.0
(`trafficDistribution`, `ordinals` GA), 1.33.0 (`resizePolicy`), thêm 1.34.0 khi cluster test lên; giữ 1.25.0 chừng nào
`Chart.yaml` còn hứa `>=1.25.0-0`, hoặc nâng `kubeVersion` lên `>=1.30.0-0` trong một bản MAJOR.
