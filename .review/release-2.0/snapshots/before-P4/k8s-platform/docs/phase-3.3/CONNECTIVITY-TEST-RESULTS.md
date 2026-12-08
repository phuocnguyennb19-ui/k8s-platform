# Phase 3.3 — Kết quả test kết nối (Stage A Part 1)

Mọi lệnh do Claude chạy, có `--context kp-p31-disposable` tường minh; current-context toàn cục vẫn là `kp-generic-clean` (kiểm lại
02:09:55Z). Log thô: `docs/phase-3.3/evidence/`. Không cleanup.

| Lần | Phê duyệt | Kết quả |
|---|---|---|
| 1 — 2026-11-25 01:54Z | Stage A Part 1 | SETUP tạo object; pod kẹt vì F-NET-1 → NET-01..04 BLOCKED |
| 2 — 2026-11-25 02:08Z | Khắc phục F-NET-1 (restart `calico-node`) + chạy lại NET-01..04 | F-NET-1 đã khắc phục; NET-01..04 **PASS** |

## Kết quả cuối (lần 2)

Cấu hình: `server` `10.244.222.4:8080` (busybox httpd trả `phase33-ok`), Service ClusterIP `10.106.15.240:80`, `client-allowed`
`10.244.222.3`, `client-other` `10.244.222.5`, image `busybox@sha256:73aaf090f3d85aa34ee199857f03fa3a95c8ede2ffd4cc2cdb5b94e566b11662`,
kube-dns `10.96.0.10`. Tất cả trên một node.

| ID | Lệnh (rút gọn, `kubectl --context kp-p31-disposable -n phase-33-connectivity-test exec <client> -- …`) | Kỳ vọng | Thực tế | Status | Log |
|---|---|---|---|---|---|
| NET-01 | `wget -qO- -T 3 http://10.244.222.4:8080/` từ cả hai client | `phase33-ok` | `phase33-ok`, rc=0 ×2 | **PASS** (cùng node) | `net-01-04a-baseline.log` |
| NET-02 | EndpointSlice; `wget` tới FQDN, ClusterIP, tên ngắn `server` | endpoint = pod server; 3× `phase33-ok` | endpoint `10.244.222.4:8080`; 3× `phase33-ok`, rc=0 | **PASS** | `net-01-04a-baseline.log` |
| NET-03 | `cat /etc/resolv.conf`; `nslookup kubernetes.default.svc.cluster.local`; `nslookup server.phase-33-connectivity-test.svc.cluster.local` | nameserver = kube-dns; IP đúng | `nameserver 10.96.0.10`, search đúng ns, `ndots:5`; `10.96.0.1`; `10.106.15.240`; rc=0 | **PASS** | `net-01-04a-baseline.log` |
| NET-04a | không có NetworkPolicy; `wget` ClusterIP từ cả hai client | cả hai OK | cả hai `phase33-ok` | **PASS** | `net-01-04a-baseline.log` |
| NET-04b | apply `10-netpol-deny-ingress.yaml` (02:09:20Z), chờ 5s; `wget` ClusterIP + IP pod từ cả hai client | cả bốn bị chặn | 4× `wget: download timed out`, rc=1 | **PASS** | `net-04-netpol.log` |
| NET-04c | apply `20-netpol-allow-client.yaml` (02:09:39Z), chờ 5s; như trên | `client-allowed` OK, `client-other` bị chặn | `client-allowed` 2× `phase33-ok` rc=0; `client-other` 2× timeout rc=1 | **PASS** | `net-04-netpol.log` |
| NET-04d | `nslookup` từ `client-other` sau policy | OK (policy chỉ áp vào `app=server`) | `10.106.15.240`, rc=0 | **PASS** | `net-04-netpol.log` |
| POST | `get networkpolicies -A`; `get pods -A` | chỉ 2 policy trong ns test; không restart mới | đúng; mọi pod 0 restart (`calico-node-mqg9n` là pod mới sau restart đã duyệt) | **PASS** | `net-04-netpol.log` |
| NET-05 | Cleanup | — | chưa chạy; danh sách tài nguyên bên dưới | **PENDING APPROVAL** | `net-05-inventory.log` |

PSA: 3 pod được API server chấp nhận trong namespace `enforce: restricted` và chạy được với uid 65534, rootfs chỉ đọc, không capability.

## F-NET-1 — Calico CNI dùng token ServiceAccount hết hạn (đã khắc phục)

### Triệu chứng (lần 1, `net-00-setup.log`, `net-00-blocked-diagnosis.log`)

- Event `FailedCreatePodSandBox`: `plugin type="calico" failed (add): error getting ClusterInformation: connection is unauthorized: Unauthorized`.
- kube-apiserver: 105 lần `service account token has expired`, từ `2026-11-23 13:48:18` đến `2026-11-25 01:58:41`.
- `/etc/cni/net.d/calico-kubeconfig` có mtime `2026-11-23 08:11:13Z`; log `token_watch` chỉ có một lần ghi lúc khởi động.
- `calico-node` vẫn `1/1 Running`: readiness không phản ánh lỗi.

### Kiểm tra chỉ đọc trước restart (`fnet1-step1-readonly.log`, 02:08:08Z)

| Kiểm tra | Kết quả |
|---|---|
| Danh tính | context `kp-p31-disposable`, `127.0.0.1:58042` (= `58042->8443`), `v1.30.14`, node `192.168.49.2` |
| SA của DaemonSet | `calico-node`; CNI plugin dùng SA `calico-cni-plugin` (cả hai tồn tại, không có Secret token cũ) |
| Binding | CRB `calico-node` → ClusterRole `calico-node`; CRB `calico-cni-plugin` → ClusterRole `calico-cni-plugin` |
| Quyền TokenRequest | ClusterRole `calico-node`: `create serviceaccounts/token` với `resourceNames: [calico-cni-plugin]`. `auth can-i … serviceaccounts/calico-cni-plugin --subresource=token`: **yes**; cho `calico-node`/`default`: no (đặc quyền tối thiểu, đúng thiết kế) |
| Quyền CNI plugin | SA `calico-cni-plugin` `get clusterinformations`: yes |
| Log | `install-cni` lần đầu không lỗi; `token_watch` không có dòng ERROR/WARNING nào — chỉ không chạy lại |

Kết luận: RBAC đủ; nguyên nhân khớp token CNI hết hạn, không phải quyền. Không sửa RBAC.

### Khắc phục (`fnet1-step2-restart.log`, `fnet1-step2-pods.log`)

| Bước | Kết quả |
|---|---|
| 02:08:28Z | `kubectl --context kp-p31-disposable -n kube-system rollout restart daemonset/calico-node` rc=0; rollout xong 02:08:49Z (~20s) |
| Init container pod mới `calico-node-mqg9n` | `upgrade-ipam`, `install-cni`, `ebpf-bootstrap`: Completed, exit 0 |
| CNI kubeconfig | mtime `2026-11-25 02:08:38Z`; log: `Wrote updated CNI kubeconfig file` |
| Unauthorized | 0 dòng trong log `calico-node` và `install-cni` mới; 0 lỗi `token has expired` ở kube-apiserver sau 02:08:40Z |
| Pod test | tự Ready lúc 02:08:56Z (kubelet thử lại sandbox), không cần tạo lại |

### Nguyên nhân gốc

- Sự thật: token trong CNI kubeconfig không được làm mới trong ~42 giờ. Restart làm mới nó và lỗi biến mất.
- Giả thuyết (trung bình, chưa kiểm): Docker Desktop VM bị treo khi máy ngủ (`uptime` VM 11:18 so với container `Up 42 hours`).
  Bộ hẹn giờ của `token_watch` không chạy trong lúc treo, trong khi token hết hạn theo giờ thực.
- Lệnh phân biệt: sau một lần máy ngủ, so `stat` mtime của `/etc/cni/net.d/calico-kubeconfig` với log `token_watch`.

### Hệ quả

- Cluster minikube trên laptop có thể tái phát lỗi sau khi máy ngủ lâu; cách khắc phục là restart `calico-node` như trên.
- Với mọi cluster Calico: node báo Ready vẫn có thể không cấp mạng cho pod mới. Cần cảnh báo `FailedCreatePodSandBox` và lỗi
  `token has expired` của apiserver (ghi vào backlog monitoring, chưa làm).

## Tài nguyên hiện có (NET-05, `net-05-inventory.log`, 02:09:55Z) — không xóa

| Object | Namespace | Tạo lúc | Trạng thái |
|---|---|---|---|
| Namespace `phase-33-connectivity-test` (nhãn `kp.test/phase=3.3`, PSA enforce restricted v1.30) | — | 01:54:54Z | Active |
| Pod `server`, `client-allowed`, `client-other` | `phase-33-connectivity-test` | 01:54:54Z | Running, 0 restart |
| Service `server` (+ EndpointSlice `server-f6wpr`, do controller tạo) | `phase-33-connectivity-test` | 01:54:54Z | 1 endpoint |
| NetworkPolicy `server-deny-ingress` | `phase-33-connectivity-test` | 02:09:20Z | đang áp |
| NetworkPolicy `server-allow-allowed-client` | `phase-33-connectivity-test` | 02:09:39Z | đang áp |

Thay đổi ngoài namespace test: chỉ restart `daemonset/calico-node` đã duyệt (thêm annotation `kubectl.kubernetes.io/restartedAt` vào
pod template; pod `calico-node-4wwx5` được thay bằng `calico-node-mqg9n`).

Lưu ý: client chạy `sleep 3600` nên container sẽ thoát và được kubelet khởi động lại sau khoảng 1 giờ (restart count tăng; đây là thiết kế, không phải lỗi).

Kế hoạch cleanup (cần duyệt riêng):
```bash
kubectl --context kp-p31-disposable delete namespace phase-33-connectivity-test
```
Hook có thể chặn Claude chạy `delete`; khi đó người dùng tự chạy.

## RAM (`docker stats --no-stream`)

| Thời điểm | `kp-p31-disposable` | `kp-generic-clean` |
|---|---|---|
| 01:58:44Z (trước khắc phục) | 1.22 GiB / 6 GiB | 3.49 GiB / 4.49 GiB |
| 02:09:55Z (sau test) | 1.33 GiB / 6 GiB | 3.40 GiB / 4.49 GiB |

Docker VM có 7.75 GiB; còn trống khoảng 3 GiB.

## Giới hạn

- Cluster 1 node: chỉ kiểm Pod→Pod cùng node; đường IPIP giữa các node chưa được kiểm.
- Chỉ kiểm ingress NetworkPolicy, TCP; egress và UDP ngoài phạm vi.
- Mỗi ca chỉ chạy một lần, timeout 3s; không đo độ trễ áp policy (chờ cố định 5s).
