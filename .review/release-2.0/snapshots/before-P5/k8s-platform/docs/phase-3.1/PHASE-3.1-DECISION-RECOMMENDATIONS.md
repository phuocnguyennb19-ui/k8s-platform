# Phase 3.1 — Khuyến nghị cho các quyết định mở (chưa phải quyết định)

## 1. D62 — Option C

| Tiêu chí | Đánh giá | Bằng chứng |
|---|---|---|
| Lợi ích bảo mật | Đóng R1d/R2/R3a/R4a/R5f ở lớp RBAC; còn đường qua SA controller → phải kèm Control A (+ `kp-operator-cr-guard`) và D | Phase 2 runtime; review controller §1 |
| Overhead job bootstrap | Chỉ khi: cài cluster, nâng chart đổi RBAC/webhook/CRD-conversion/namespace, đổi map workload | So với hiện tại: mọi nâng chart có đổi allowlist vốn đã cần bootstrap (`infra-allowlist`) |
| Độ phức tạp | Tăng: map workload theo PR, release RBAC của chart do bootstrap | |
| Khôi phục | Độc lập admission (Bootstrap §2), còn 1 giả thuyết cần kiểm | |
| Provider | Core portable; danh tính bootstrap qua adapter | Provider compatibility (Phase 3) |

Khuyến nghị: duyệt D62 **kèm** Control A mở rộng (CR operator) và Control D (đã có bản nháp kiểm cục bộ 69/69). D62 vẫn **PENDING**.

## 2. Vòng đời CRD của ESO

| Khía cạnh | A. Release CRD riêng (tier bootstrap) | B. `crds.annotations: helm.sh/resource-policy: keep` |
|---|---|---|
| Cách làm | Chart nội bộ `eso-crds` (template CRD sinh từ đúng version chart ESO), `installCRDs: false` ở release controller | 1 dòng values (chart hỗ trợ ở cả 25 template — đã kiểm Phase 2) |
| Upgrade | 2 bước có thứ tự: CRD trước, controller sau; phải khớp version (CI kiểm) | cùng release |
| Uninstall controller | Không đụng CRD (khác release) | Helm bỏ qua CRD có `keep` (theo tài liệu Helm; **chưa test**) |
| Reinstall / adopt | không cần | Helm adopt khi annotation `meta.helm.sh/release-{name,namespace}` + nhãn `managed-by=Helm` khớp (**chưa test**); khác tên release → lỗi ownership |
| Ownership | rõ: release CRD, bootstrap | CRD vẫn mang owner là release controller sau khi đã bị "bỏ" |
| Rollback | CRD rollback độc lập (cẩn thận hạ schema) | rollback controller kéo theo CRD |
| CRD version migration | quy trình riêng (bootstrap): storage migration rồi sửa `status.storedVersions` | như A nhưng gắn với release controller |
| Giữ CR | có | có (nếu `keep` đúng như tài liệu) |
| Secret đích (`creationPolicy: Owner`) | còn khi CR còn | như A |
| Khớp Option C | có (CRD do bootstrap) | một phần |

Khuyến nghị: **A** làm đích (khớp Option C, `kp-crd-guard` + bootstrap sở hữu CRD); **B** chỉ là biện pháp tạm cho dev nếu cần trước khi A sẵn
sàng. Không phương án nào được coi là đã chứng minh trước Test B.

Kế hoạch kiểm (Test B, trên cluster dùng một lần):
1. Snapshot 25 CRD + mọi CR ESO + danh sách Secret đích (metadata) ra file 0600 ngoài scratchpad.
2. Tạo fixture: 1 SecretStore (fake provider), 2 ExternalSecret (`Owner`, `Orphan`).
3. A: cài `eso-crds` + controller `installCRDs: false`; uninstall controller → kiểm 25 CRD, CR, Secret còn; reinstall → reconcile.
   B: cài với `keep`; uninstall → kiểm như trên; reinstall cùng tên → `helm history`, adopt, reconcile; reinstall khác tên → ghi nhận lỗi.
4. Upgrade chart (version kế) → CR còn, `storedVersions` đúng.
5. Rollback: apply lại snapshot nếu CRD mất.

## 3. PSA cho consumer dev/staging

Bằng chứng (phân tích tĩnh pod spec đã render): `orders-api`, `orders-api-migrate`, `grafana` (dev, staging) và **cả 16 example của
`universal-app`** đều đạt **restricted**. Chart đã đặt `runAsNonRoot`, `seccompProfile`, drop ALL, `allowPrivilegeEscalation: false`
→ image chạy bằng root đã lỗi ngay cả khi không có PSA, nên enforce restricted không thêm điều kiện runtime mới cho workload của chart.

| | baseline | restricted |
|---|---|---|
| Tương thích workload hiện có | có | có (tĩnh) |
| Bảo vệ thêm | host namespaces, privileged, hostPath | + non-root, seccomp, capabilities |
| Rủi ro | thấp | thấp; app không dùng chart (raw `extraObjects`) có thể lỗi |

Khuyến nghị: **restricted** cho mọi env, triển khai `audit`/`warn` restricted trước 1 chu kỳ (đã là cấu hình hiện tại), rồi `enforce`.
Cần runtime: deploy dev với enforce restricted (Stage 4).

## 4. Adapter AKS / GKE

Khuyến nghị: **milestone sau**. Lý do: không có môi trường để test; core (RBAC, VAP, PSA) không phụ thuộc provider; chỉ phần danh tính
CI/bootstrap và giám sát node (Autopilot/Fargate) cần adapter. Hệ quả cho core: giữ mọi giả định cloud ra khỏi template; map
`workloadIdentities` và PSA phải cho phép tắt node-exporter theo provider (`providers: [...]`).
