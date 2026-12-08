# Phase 3.3 — Kiểm tra điều kiện runtime

Thời điểm: 2026-11-23T07:11Z. Chỉ đọc; không lệnh nào thay đổi cluster.

| Kiểm tra | Lệnh | Kết quả |
|---|---|---|
| Context hiện tại | `kubectl config current-context` | `kp-generic-clean` (**ngoài phạm vi**, không dùng) |
| Context `kp-p31-disposable` | `kubectl config get-contexts -o name` | **không có** (có: docker-desktop, k8s-mig-dev, kp-generic-clean, mini-dev, minikube, platform-local) |
| Profile minikube | `minikube profile list` | **không có** `kp-p31-disposable` (có: k8s-mig-dev, kp-generic-clean [OK], kp-generic-test, mini-dev, minikube, platform-local) |
| Container | `docker ps -a` | chỉ `kp-generic-clean` (Up) |
| API | `kubectl --context kp-p31-disposable get nodes` | `context was not found for specified context: kp-p31-disposable` |

Kết luận: **BLOCKED**. Không tạo cluster, không dùng cluster khác, không có lệnh mutating nào được chạy. Các bước 1–11 của Phase 3.3
chưa bắt đầu; mọi kết quả runtime: NOT TESTED.

Điều kiện người dùng cần cung cấp:
1. Tạo cluster (tham khảo, Claude không chạy):
   `minikube start -p kp-p31-disposable --kubernetes-version=v1.30.14 --cni=calico --memory=6144 --cpus=4 --keep-context`
   (Docker Desktop VM ~7.7 GiB, `kp-generic-clean` đang chạy — có thể cần dừng nó hoặc tăng RAM Docker; người dùng quyết.)
2. Xác nhận cluster đã tồn tại **và** phê duyệt rõ ràng việc chạy các thao tác mutating của Phase 3.3 **chỉ** trên `kp-p31-disposable`.
3. Lưu ý: yêu cầu §3 nói "current context is exactly `kp-p31-disposable`". Với `--keep-context`, context hiện tại vẫn là `kp-generic-clean`;
   Claude sẽ không đổi context mà dùng `--context kp-p31-disposable` tường minh cho mọi lệnh, kèm kiểm endpoint/node. Nếu người dùng
   muốn context hiện tại cũng là `kp-p31-disposable`, người dùng tự chạy `kubectl config use-context kp-p31-disposable`.

---

## Lần kiểm 2 — 2026-11-23T08:15Z (sau khi người dùng tạo cluster)

Phần trên (07:11Z) giữ nguyên làm lịch sử. Phần này gồm hai nguồn tách bạch.

### A. Người dùng cung cấp (output terminal dán vào yêu cầu, Claude không chạy)

Minikube v1.38.1; node `kp-p31-disposable` Ready, control-plane, `192.168.49.2`, Debian 12, arm64, Docker 29.2.1, PodCIDR
`10.244.0.0/24`; 9 pod hệ thống Running 0 restart; Calico v3.31.3 (DS 1/1, init containers Completed, cảnh báo BIRD lúc khởi động rồi
Ready); IPPool `default-ipv4-ippool`; ComponentStatus Healthy (API đã deprecated, không dùng làm kiểm tra chính).

### B. Claude chạy (chỉ đọc, `--context kp-p31-disposable` tường minh)

| Kiểm tra | Lệnh | Kết quả | Status |
|---|---|---|---|
| Context | `kubectl --context kp-p31-disposable config view --minify -o jsonpath=…` (không in credential) | context/cluster/user = `kp-p31-disposable`, server `https://127.0.0.1:58042` | PASS |
| Endpoint thuộc cluster dùng một lần | `docker ps` | container `kp-p31-disposable` Up 5 phút, `127.0.0.1:58042->8443/tcp`; `kp-generic-clean` dùng `56154->8443` (khác) | PASS |
| Phiên bản | `kubectl … version` | Server `v1.30.14` (client 1.35: lệch >1 minor, chỉ cảnh báo) | PASS |
| Node | `get nodes -o wide` | `kp-p31-disposable` Ready, control-plane, 5m44s, `192.168.49.2`, Debian 12, kernel `7.0.14-linuxkit`, `docker://29.2.1` | PASS |
| Pod hệ thống | `get pods -A -o wide` | 9/9 Running, 0 restart; chỉ namespace `kube-system` | PASS |
| Calico DS | `get ds calico-node -n kube-system` | 1/1/1/1/1 | PASS |
| IPPool | `get ippools.crd.projectcalico.org` | `cidr 10.244.0.0/16`, `blockSize 26`, `ipipMode Always`, `vxlanMode Never`, `natOutgoing true`, `nodeSelector all()`, `assignmentMode Automatic`, `allowedUses [Workload, Tunnel]`: khớp baseline người dùng | PASS |
| NetworkPolicy | `get networkpolicies -A` | không có | ghi nhận |
| DNS endpoint | `get endpointslice -n kube-system` | `kube-dns` → `10.244.222.2` (53, 53, 9153) | ghi nhận |
| Namespace | `get ns` | chỉ 4 namespace mặc định | ghi nhận (cluster sạch) |
| API admission | `api-resources --api-group=admissionregistration.k8s.io` | `validatingadmissionpolicies`, `…bindings` v1 có sẵn; chưa có VAP/webhook nào | ghi nhận |
| Identity | `auth whoami` | `minikube-user`, nhóm `system:masters` | ghi nhận |
| Artifact minikube | `get clusterrolebinding minikube-rbac` | `kube-system/default` → `cluster-admin` (giống `kp-generic-clean`) | ghi nhận: phải tính tới khi test R6 |

Node PodCIDR `/24` và IPPool `/16` là hai phạm vi cấu hình khác nhau (Calico IPAM cấp theo block `/26` từ pool), không mâu thuẫn.

### C. Tài nguyên (chỉ đọc, `docker info` / `docker stats --no-stream`)

| | Giá trị |
|---|---|
| Docker VM | 7.75 GiB RAM, 10 CPU |
| `kp-p31-disposable` | 1.0 GiB / giới hạn 6 GiB |
| `kp-generic-clean` | **đang chạy** (Up 6 giờ), 3.2 GiB / 4.49 GiB |

Tổng giới hạn (10.5 GiB) vượt RAM VM. Test kết nối nhẹ thì đủ; cài stack hạ tầng đầy đủ (kube-prometheus-stack…) có nguy cơ OOM
(đã từng OOM kube-apiserver trên `kp-generic-clean`). Dừng `kp-generic-clean` là quyết định của người dùng; Claude không dừng profile nào.

Kết luận: danh tính và sức khỏe cơ bản của `kp-p31-disposable` **đã xác minh** (chỉ đọc). Runtime test: chưa chạy, chờ duyệt Stage A.
