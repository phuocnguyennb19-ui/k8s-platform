# Phase 3.3 — Kế hoạch test kết nối (NET-01..05)

Trạng thái: Stage A Part 1 được duyệt 2026-11-25; đã chạy SETUP, NET-01..04 BLOCKED do F-NET-1 — xem `CONNECTIVITY-TEST-RESULTS.md`. Manifest đã soạn và kiểm offline
(`kubeconform -strict`: 16/16 hợp lệ, 2026-11-23T08:17Z).

## Phạm vi

| Mục | Giá trị |
|---|---|
| Context | `kp-p31-disposable` (ghi tường minh trong mọi lệnh; không đổi current-context) |
| Kiểm danh tính trước mỗi lô | server `https://127.0.0.1:58042` (cổng map vào 8443 của container `kp-p31-disposable`), `v1.30.14`, node `kp-p31-disposable` / `192.168.49.2` |
| Namespace | `phase-33-connectivity-test` (mới, PSA `enforce: restricted`) |
| Object tạo | 1 Namespace, 3 Pod (`server`, `client-allowed`, `client-other`), 1 Service ClusterIP `server`, 2 NetworkPolicy |
| Nhãn chung | `kp.test/phase=3.3` |
| Image | `busybox:1.36.1` (cả server, chạy `httpd`, và client); digest ghi lại sau khi pull (`.status.containerStatuses[].imageID`) |
| Không đụng | `default`, `kube-system`, mọi namespace khác; Calico; cấu hình cluster |
| Identity | admin `minikube-user` (cluster dùng một lần; `pods/exec` cần cho test) |

Manifest: `k8s-platform/tests/phase-3.3/connectivity/`
- `00-topology.yaml`: namespace, pod, service
- `10-netpol-deny-ingress.yaml`: deny mọi ingress vào `app=server`
- `20-netpol-allow-client.yaml`: chỉ cho `role=allowed-client` → `app=server:8080/TCP`

## Lệnh và kỳ vọng

Viết tắt: `K="kubectl --context kp-p31-disposable"`, `N="-n phase-33-connectivity-test"`.

| ID | Bước | Lệnh | Kỳ vọng |
|---|---|---|---|
| PRE | Danh tính | `$K config view --minify -o jsonpath='{.clusters[0].cluster.server}'`; `$K get nodes -o wide`; `docker ps` (cổng 58042→8443 thuộc `kp-p31-disposable`) | khớp bảng phạm vi; nếu không thì dừng |
| SETUP | Tạo topology | `$K apply -f tests/phase-3.3/connectivity/00-topology.yaml`; `$K $N wait --for=condition=Ready pod --all --timeout=120s` | 3 pod Ready, không cảnh báo PSA |
| NET-01 | Pod→Pod | `$K $N get pods -o wide` (IP thuộc `10.244.0.0/16`); `$K $N exec client-allowed -- wget -qO- -T 3 http://<IP server>:8080/` | in `phase33-ok`, exit 0 |
| NET-02 | Pod→Service | `$K $N get svc server`; `$K $N get endpointslice -l kubernetes.io/service-name=server`; `wget` tới `http://server.phase-33-connectivity-test.svc.cluster.local/` và `http://<ClusterIP>/` | endpoint = IP pod server:8080; cả hai `phase33-ok` |
| NET-03 | DNS | `$K $N exec client-allowed -- cat /etc/resolv.conf`; `nslookup kubernetes.default.svc.cluster.local`; `nslookup server` | nameserver = ClusterIP `kube-dns`; tên phân giải đúng IP |
| NET-04a | Trước policy | `wget` từ `client-allowed` và `client-other` tới Service | cả hai OK |
| NET-04b | Deny | `$K apply -f .../10-netpol-deny-ingress.yaml`; chờ 5s; `wget -T 3` từ cả hai client (Service và IP pod) | cả hai lỗi (timeout, exit ≠ 0) |
| NET-04c | Allow | `$K apply -f .../20-netpol-allow-client.yaml`; chờ 5s; `wget -T 3` | `client-allowed` OK; `client-other` vẫn lỗi |
| NET-04d | DNS vẫn chạy | `nslookup server` từ `client-other` | OK (policy chỉ áp vào `app=server`) |
| POST | Không ảnh hưởng ngoài | `$K get pods -A` (restart không tăng); `$K get networkpolicies -A` (chỉ 2 policy trong ns test) | không đổi ngoài ns test |

Mỗi ca ghi: lệnh, stdout/stderr đã lược, exit code, thời điểm, `$K $N get events` liên quan → `CONNECTIVITY-TEST-RESULTS.md`.
PASS chỉ khi traffic quan sát được khớp kỳ vọng; tạo được object NetworkPolicy không tính là PASS.

## Giới hạn đã biết

- Cluster 1 node: Pod→Pod chỉ đi qua cùng node, **không** kiểm IP-in-IP giữa các node. Kết quả NET-01 không được báo là bằng chứng cho
  đường tunnel; thêm node là thay đổi profile (ngoài quyền của Claude).
- Chỉ kiểm ingress NetworkPolicy; egress không nằm trong phạm vi.

## Rủi ro và rollback

- Rủi ro thấp: object chỉ trong một namespace mới; không có quyền RBAC, CRD hay webhook mới.
- Pull image từ Docker Hub (giới hạn tần suất có thể làm `ImagePullBackOff` → BLOCKED, không phải FAIL).
- Rollback = cleanup (NET-05).

## NET-05 — Cleanup (cần duyệt riêng, không tự chạy)

Sau khi người dùng xem kết quả:

```bash
kubectl --context kp-p31-disposable get all,networkpolicy -n phase-33-connectivity-test -l kp.test/phase=3.3   # liệt kê trước
kubectl --context kp-p31-disposable delete namespace phase-33-connectivity-test                                  # cần duyệt
```

Lưu ý: hook hiện chặn Claude chạy `delete` (kể cả dry-run); nếu vẫn chặn, người dùng tự chạy lệnh trên.
