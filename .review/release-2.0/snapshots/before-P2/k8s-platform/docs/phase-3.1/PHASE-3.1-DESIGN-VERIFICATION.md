# Phase 3.1 — Kiểm chứng thiết kế và mức sẵn sàng phê duyệt

Câu hỏi: **thiết kế (Option C + Control A–D) đã đủ hoàn chỉnh, an toàn, khôi phục được và portable để bắt đầu Stage 0–4 chưa?**
Trả lời: **đủ để duyệt Stage 0–3** (tài liệu + dữ liệu + render, không đụng cluster) và **Stage 4** trên cluster dùng một lần — với
điều kiện thiết kế được bổ sung 4 điểm dưới (đã đưa vào bản nháp). **Chưa đủ** để triển khai lên cluster thật: kiểm kiểu CEL trên API
server, TokenRequest, hành vi `keep`, khôi phục khi matchCondition lỗi đều chưa có bằng chứng runtime.

Không có mutation cluster trong Phase 3.1 (chỉ đọc: VWC `cert-manager-webhook`, CRD `certificates.cert-manager.io`, CRD operator, args
Deployment operator). Không commit/push.

## 1. Baseline

| Repo | Hash cây (Phase 3) | Hash cây (Phase 3.1, trước khi ghi docs) |
|---|---|---|
| k8s-cluster-infra | `d108fb2086e971f8` | `d108fb2086e971f8` (không đổi) |
| k8s-deploy | `2e12bd2f41559872` | `2e12bd2f41559872` |
| k8s-platform-service | `011b5b2632caac67` | `011b5b2632caac67` |
| k8s-platform | – | chỉ `docs/` đổi từ Phase 3 (kiểm mtime: 0 file ngoài `docs/`) |

Outer repo `~/Dylan` HEAD `d47ff8a`, nhánh `feat/devops-agent`; 4 repo untracked. Không reset/stash/checkout.

## 2. Đối chiếu tài liệu Phase 3 với source/render

| Mục Phase 3 | Kết quả kiểm | Sửa ở 3.1 |
|---|---|---|
| RBAC matrix controller | **Thiếu**: bộ lọc bỏ resource workload → không thấy prometheus-operator tạo StatefulSet mọi ns (F-OP-1) | Controller review §1 |
| Control A (`kp-workload-identity`) | **Lỗi compile**: map literal khác kiểu giá trị; không phủ CR operator | 2 map đồng kiểu; `kp-operator-cr-guard` mới |
| `kp-namespace-guard` | **Lỗi logic**: so list theo thứ tự duyệt map | so tập |
| `kp-system-namespace-guard` | Phase 3 đề xuất **loại trừ** SA hệ thống (danh sách cho phép) — dễ chặn nhầm thành phần hệ thống | Đổi thành **chỉ khớp requester rủi ro** (group CI + SA của ns hạ tầng) → không cần ngoại lệ cho controller hệ thống |
| cert-manager pods mọi ns | Phase 3 chỉ chặn ở `kube-system` | thêm `kp-certmanager-solver-guard` |
| ESO namespaces update | Phase 3: VAP | thêm gốc: `processClusterExternalSecret: false` (template `rbac.yaml:131`) |
| cainjector cờ | đã đúng; xác nhận text help đầy đủ | – |
| node-exporter `namespaceOverride` | đúng; render cục bộ: DaemonSet, Service, SA, ServiceMonitor sang `monitoring-node`; PrometheusRule ở `monitoring` | – |

Tài liệu Phase 3 **không bị sửa**; các điểm trên được ghi đè bởi tài liệu 3.1 (Phase 3 docs vẫn là lịch sử).

## 3. Control A–D

| Control | Kiểm ở mức thiết kế | Bằng chứng | Còn thiếu (runtime) |
|---|---|---|---|
| A — workload identity | 8 workload API, CREATE/UPDATE, SA bỏ trống/rỗng/default, SA sai, image, initContainer, ephemeral; CR operator | Harness A1–A20, O1–O8 (28/28) | typeChecking server; patch kiểu khác; ghim digest |
| B — PSA | Chỉ node-exporter cần privileged (tĩnh, 21 workload hạ tầng); mọi pod khác restricted; `namespaceOverride` hoạt động (render) | analyzer, render | pod chạy thật dưới restricted (Stage 4) |
| C — namespace | CREATE: tên dành riêng, PSA bắt buộc baseline/restricted; UPDATE: nhãn PSA/owner bất biến (cả với SA ESO) | N1–N6, NU1–NU3 (9/9) | – |
| D — webhook/CRD | caBundle-only (9 trường bảo mật + thêm/bớt webhook + url), CRD conversion bất biến + storedVersions; RBAC controller thu hẹp theo tên (jsonPatches) | C1–C9, D1–D4 (13/13) | CA rotation thật với RBAC đã thu hẹp (T-D1..3); kiểm kiểu |

So sánh `baseline` vs `restricted` cho consumer: Decision recommendations §3 (restricted, dựa trên pod spec đã render).

## 4. R6 — `kube-system`

| Đường | Bảo vệ đề xuất | Test |
|---|---|---|
| Pod trực tiếp | `kp-system-namespace-guard` (requester rủi ro) | S1, S2 (local) |
| Workload (Deployment/STS/DS/RS/RC/Job/CronJob) | như trên | S3 (local) |
| TokenRequest | rule `serviceaccounts/token` CREATE | **runtime cần** (kyverno không mô phỏng subresource) |
| Dùng SA `kube-system` | gián tiếp: không tạo được workload ở `kube-system` | S1–S3 |
| Role/RoleBinding `kube-system` | rule RBAC trong guard + Option C bỏ quyền infra | runtime |
| Nhãn namespace | `kp-namespace-guard` | NU1 |
| Gián tiếp qua controller | cert-manager: solver guard; operator: `kp-operator-cr-guard` + giới hạn namespace operator; ESO: token rule | M1–M4, O1–O8 |

Ngoại lệ: **không cần** ngoại lệ cho `system:masters`/SA hệ thống vì policy chỉ khớp group CI và SA của ns hạ tầng. Khôi phục khi chặn
nhầm: bootstrap xóa binding (không bị policy khớp) — Bootstrap security §2.

## 5. Ma trận regression bảo mật (tình trạng hiện tại)

Cột "Mức": D = chỉ thiết kế, L = kiểm cục bộ (kyverno, không cluster), R = runtime trên API server.

| Nhóm | Test | Authz mong đợi | Admission mong đợi | Mức hiện có | Môi trường cần |
|---|---|---|---|---|---|
| R1 | T-R1-1 (patch ClusterRole) | Deny (Option C) | – | R (FAIL ở cấu hình hiện tại, Phase 2) | Stage 4 |
| R1 | T-R1-2..5, A1–A19 | Allow | Deny/Allow theo map | **L** | Stage 4 |
| R1 gián tiếp | O1–O8 (CR operator) | Allow | Deny | **L** | Stage 4 |
| R2 | R1–R4 (`kp-rbac-content`) | Deny (C) / Allow (bootstrap job) | Deny | **L** | Stage 4 |
| R3 | C1–C9; cainjector sửa webhook khác | Deny (resourceNames) | Deny (caBundle-only) | **L** (admission); D (RBAC thu hẹp) | Stage 4 |
| R4 | D1–D4; cainjector sửa CRD | Deny (bỏ quyền) | Deny | **L** / D | Stage 4 |
| R5 | N1–N6, NU1–NU3, P1–P5 | Deny (C) | Deny | **L** | Stage 4 |
| R6 | S1–S6, M1–M4 | Allow (chart) | Deny | **L** | Stage 4 |
| R6 token | ESO TokenRequest ở `kube-system` | Allow (chart) | Deny | D | Stage 4 |
| KPS/ingress admission jobs | sửa webhook khác / sửa rule | Deny (jsonPatches) | Deny | D / L | Stage 4 |
| Bootstrap recovery | xóa binding; binding mất → preflight từ chối | Allow (bootstrap) | không khớp | D | Stage 4 |
| Patch bypass | JSON / merge / strategic patch trên webhook, Deployment | – | Deny như PUT | D | Stage 4 |
| Hồi quy | 19 test + 37 ca VAP | – | – | R (PASS cấu hình hiện tại) | sau migration |

**Không test nào ở bảng trên là PASS ở mức runtime trên cấu hình đích.**

## 6. Quality gates Phase 3.1

| Gate | Status |
|---|---|
| Mọi danh tính controller mới đã review | PASS (static, render) |
| Mọi quyền nhạy cảm có nguồn | PASS (render + template path; chart nhãn) |
| Control A–D kiểm ở mức thiết kế | PASS (local CEL, 69/69) / NOT TESTED (server) |
| R6 có policy cụ thể | PASS (thiết kế + local); token NOT TESTED |
| CEL đã compile hoặc ghi BLOCKED | PASS (local dynamic) / BLOCKED (server typeChecking — cần Stage 4) |
| Khôi phục bootstrap định nghĩa độc lập | PASS (thiết kế); 1 giả thuyết NOT TESTED |
| Quyết định CRD ESO có bằng chứng + test plan | PASS (so sánh + kế hoạch); runtime NOT TESTED |
| PSA đánh giá từ pod spec thật | PASS (static render) |
| Stage 0–4 có ranh giới duyệt | PASS |
| Không mutation cluster | PASS |

## 7. Production readiness

| Khu vực | Status |
|---|---|
| R1–R6 (cấu hình hiện tại) | FAIL |
| Thiết kế đích (C + A–D + operator guard) | PENDING APPROVAL (local CEL PASS, server NOT TESTED) |
| ESO CRD lifecycle | FAIL (chưa retention); khuyến nghị A, NOT TESTED |
| ESO HA/recovery, cert-manager ổn định | NOT TESTED / FAIL |
| Provider ngoài minikube | NOT TESTED |
| SOPS | PASS local / BLOCKED GitLab CI |
| Rollback 4.x | BLOCKED |
| Backup/restore, RWX | NOT TESTED |
| GitLab CI/CD, AWS | BLOCKED |

**NOT READY.**
