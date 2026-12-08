# Phase 3 — Tương thích provider của thiết kế bảo mật

Trạng thái: **đánh giá thiết kế**. Chỉ minikube (provider `generic`, Kubernetes 1.30.14) có bằng chứng runtime (Phase 1–2); mọi provider
khác là **NOT TESTED** ở mức runtime. Phân loại dưới là khả năng hỗ trợ của thiết kế, dựa trên tính năng Kubernetes upstream và giới
hạn đã biết của từng nền tảng — cần kiểm lại tài liệu provider ở thời điểm triển khai.

Yêu cầu chung của core (không phụ thuộc provider): Kubernetes ≥ 1.30 (`admissionregistration.k8s.io/v1` ValidatingAdmissionPolicy GA),
Pod Security Admission (GA 1.25), RBAC, TokenRequest. Không dùng webhook ngoài, không dùng CRD policy engine bắt buộc.

| Năng lực | EKS | AKS | GKE Standard | GKE Autopilot | kubeadm / self-managed | minikube | kind | k3s | RKE2 |
|---|---|---|---|---|---|---|---|---|---|
| VAP v1 (≥1.30) | SUPPORTED | SUPPORTED | SUPPORTED | SUPPORTED (kiểm giới hạn admission Autopilot) | SUPPORTED | **SUPPORTED (tested)** | SUPPORTED | SUPPORTED | SUPPORTED |
| PSA theo namespace | SUPPORTED | SUPPORTED | SUPPORTED | SUPPORTED (Autopilot có policy riêng chồng lên) | SUPPORTED | **SUPPORTED (tested)** | SUPPORTED | SUPPORTED | SUPPORTED |
| PSA mặc định toàn cluster (`AdmissionConfiguration`) | không cấu hình được → VAP `kp-namespace-guard` | không → VAP | không → VAP | không → VAP | SUPPORTED WITH ADAPTER (cờ apiserver) | SUPPORTED WITH ADAPTER (`--extra-config`) | SUPPORTED WITH ADAPTER (kubeadm patch) | SUPPORTED WITH ADAPTER (`kube-apiserver-arg`) | SUPPORTED WITH ADAPTER (RKE2 có PSA config) |
| node-exporter (hostPID/hostNetwork/hostPath) | SUPPORTED (EC2 node); **UNSUPPORTED trên Fargate** | SUPPORTED | SUPPORTED | **UNSUPPORTED** (host namespaces bị chặn) → adapter: Managed Prometheus của provider | SUPPORTED | SUPPORTED | SUPPORTED | SUPPORTED | SUPPORTED |
| Danh tính bootstrap | SUPPORTED WITH ADAPTER (access entry → group) | SUPPORTED WITH ADAPTER (Entra group) | SUPPORTED WITH ADAPTER (Google group / IAM) | như GKE | SUPPORTED (client cert offline / OIDC) | SUPPORTED (admin cert) | SUPPORTED | SUPPORTED | SUPPORTED |
| Danh tính CI `kp:<repo>:{plan,apply}` | SUPPORTED WITH ADAPTER (`providers/aws`, OIDC → IAM → access entry) | SUPPORTED WITH ADAPTER (cần adapter mới: workload identity federation) | SUPPORTED WITH ADAPTER (cần adapter mới) | như GKE | SUPPORTED (`providers/generic`, OIDC/kubeconfig) | SUPPORTED (impersonation trong test) | SUPPORTED | SUPPORTED | SUPPORTED |
| Audit log API (bootstrap, RBAC, admission) | SUPPORTED WITH ADAPTER (CloudWatch control plane logs) | SUPPORTED WITH ADAPTER (diagnostic settings) | SUPPORTED WITH ADAPTER (Cloud Audit Logs) | như GKE | SUPPORTED WITH ADAPTER (audit policy file) | SUPPORTED WITH ADAPTER | SUPPORTED WITH ADAPTER | SUPPORTED WITH ADAPTER | SUPPORTED WITH ADAPTER |
| Test restart apiserver (Test C) | không truy cập control plane → NOT TESTABLE | NOT TESTABLE | NOT TESTABLE | NOT TESTABLE | SUPPORTED | SUPPORTED | SUPPORTED | SUPPORTED | SUPPORTED |
| NetworkPolicy enforcement | cần VPC CNI network policy hoặc Calico | cần Azure NPM/Cilium/Calico | Dataplane V2 / Calico | SUPPORTED | phụ thuộc CNI | **Calico (tested)** | kindnet **không** enforce → cần Calico | flannel không enforce mặc định (k3s có netpol controller) | Canal/Calico |
| ClusterRoleBinding có sẵn nguy hiểm | – | – | – | – | – | **`minikube-rbac`: `kube-system/default` → cluster-admin (đã thấy)** | kiểm | kiểm | kiểm |
| Trạng thái runtime toàn thiết kế | NOT TESTED | NOT TESTED | NOT TESTED | NOT TESTED | NOT TESTED | một phần (Phase 1–2) | NOT TESTED | NOT TESTED | NOT TESTED |

## Quy tắc tách core / adapter

- **Core** (`k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl`, chart, scripts): RBAC, mọi VAP, nhãn PSA, map `workloadIdentities`,
  preflight VAP — không chứa giả định cloud.
- **Adapter** (`k8s-platform/providers/<p>/`): ánh xạ danh tính (OIDC/IAM → group `kp:*`, bootstrap group), bật audit log, cấu hình PSA
  mặc định nếu control plane cho phép, kiểm binding nguy hiểm của distro (vd `minikube-rbac`) lúc bootstrap và **dừng với cảnh báo**
  (không tự xóa).
- **Dữ liệu theo provider** (`clusters/<env>/infra/<c>/provider-<p>.yaml`, `providers: [...]`): node-exporter tắt trên Fargate/Autopilot và
  thay bằng giám sát của provider; StorageClass; LoadBalancer.
- Provider mới cần adapter (AKS, GKE) chưa có trong repo: `providers/aks`, `providers/gke` — **chưa viết, chưa test**.
