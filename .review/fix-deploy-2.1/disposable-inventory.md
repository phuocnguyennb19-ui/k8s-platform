# Inventory kp-p31-disposable (B, read-only) — 2026-12-01

**Đầu phiên cluster không tồn tại (phần dưới). Người dùng tạo lại lúc 06:08 UTC, sau đó R2/R3 chạy trên cluster mới: xem
mục "Sau khi tạo lại" ở cuối.**

## Đầu phiên

Bằng chứng (lệnh + output đầy đủ: `evidence/disposable-probe.log`):

| Kiểm tra | Lệnh | Kết quả |
|---|---|---|
| Context trong kubeconfig | `kubectl config view --context kp-p31-disposable --minify -o jsonpath=...` | còn entry: cluster `kp-p31-disposable`, server `https://127.0.0.1:58042` |
| API server | `kubectl --context kp-p31-disposable --request-timeout=5s get ns kube-system` | `dial tcp 127.0.0.1:58042: connect: connection refused` |
| Container minikube (driver docker) | `docker ps -a --filter name=kp-p31-disposable` | không có container |
| Volume minikube | `docker volume ls --filter name=kp-p31` | không có volume |
| minikube | `minikube status -p kp-p31-disposable` | `Error response from daemon: No such container: kp-p31-disposable` |

Docker Desktop lúc kiểm tra không chạy container nào (`docker ps -a` rỗng) và không còn volume của minikube nào; các profile
minikube khác (`k8s-mig-dev`, `kp-generic-clean`) cũng báo `No such container`.

Vì vậy không có: phiên bản Kubernetes, feature gate, CRD, Kyverno, VAP/binding, namespace, IngressClass, StorageClass.
UID kube-system: không đọc được → không có thao tác ghi nào trên context này (quy tắc A1).

Không tạo lại cluster: `minikube start -p kp-p31-disposable` sẽ tạo một cluster MỚI (UID khác, không phải cluster "đã có
sẵn" mà A3 bảo vệ), và hook của workspace chặn `minikube start` (CLAUDE.md). Decision log: DL-01.

## Sau khi tạo lại (2026-12-01 06:11 UTC, trước mọi lệnh ghi)

Người dùng chạy `! minikube start -p kp-p31-disposable --kubernetes-version=v1.30.14 --cni=calico --memory=6g`. minikube
báo `docker "kp-p31-disposable" container is missing, will recreate`, tức đây là cluster MỚI. Bằng chứng:
`evidence/disposable-inventory-before.log`.

| Hạng mục | Giá trị |
|---|---|
| Server | `https://127.0.0.1:56662` (kubeconfig riêng `~/.kube/kp-p31-disposable.yaml`, DL-20) |
| Phiên bản | v1.30.14, linux/arm64, 1 node, runtime docker 29.2.1 |
| UID kube-system | `a8fb5dd3-6db6-4dec-8ab9-dbd01d16b644` (`evidence/uid-kp-p31-disposable.txt`) |
| Namespace | `default`, `kube-node-lease`, `kube-public`, `kube-system` |
| CRD | 24, toàn bộ của Calico (`*.crd.projectcalico.org`) và `(baseline)adminnetworkpolicies` |
| VAP / binding, webhook | không có |
| Kyverno | không có |
| IngressClass | không có |
| StorageClass | `standard` (default, `k8s.io/minikube-hostpath`) |
| Helm release | không có |

## Đã cài (theo A3) và cách dọn

| Object | Nguồn | Dọn |
|---|---|---|
| Namespace `kp-test`, nhãn namespaces-apps dev (`part-of=k8s-deploy`, PSA restricted v1.30, annotation keep) | `r2/namespace-kp-test.yaml` (DL-22) | `kubectl ... delete namespace kp-test` (gỡ luôn 7 release và 3 PVC của R2) |
| 5 VAP `kp-boundary-k8s-cluster-infra`, `kp-boundary-k8s-deploy`, `kp-boundary-k8s-platform-service`, `kp-pod-security`, `kp-service-exposure` và 5 binding cùng tên, `validationActions: [Warn, Audit]` | `r2/platform-vap-warn-audit.yaml`, render dev của k8s-cluster-infra, chỉ đổi actions (DL-21) | `kubectl ... delete -f r2/platform-vap-warn-audit.yaml` |
| Namespace `kp-r3-dryrun` (chỉ nhận request dry-run; còn `kube-root-ca.crt` và SA `default`) | `r3-disposable/namespace-kp-r3-dryrun.yaml` | `kubectl ... delete namespace kp-r3-dryrun`: **hook chặn Claude, người dùng chạy** (DL-26) |

Không cài platform-rbac (E-RBAC-1), Kyverno, ingress controller hay CRD. Không sửa hay gỡ gì có sẵn.

## Sau phiên

Bằng chứng: `evidence/disposable-inventory-after.log`, 06:18 UTC.

- Namespace: 4 namespace hệ thống, cùng `kp-test` và `kp-r3-dryrun`.
- Binding: 5 binding `[Warn Audit]`.
- `kp-test`: 7 release `deployed` (vanilla-min, vanilla-full, sts, ds, job, cronjob, worker), 8 pod Running, Job
  Complete, 3 PVC `Bound standard`.
- CRD vẫn 24; IngressClass vẫn không có.

Mỗi lệnh ghi đều qua `uid-check.sh kp-p31-disposable` (`evidence/uid-checks.log`: 0 STOP).
