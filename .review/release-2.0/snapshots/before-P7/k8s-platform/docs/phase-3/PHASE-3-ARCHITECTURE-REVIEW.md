# Phase 3 — Architecture review: ranh giới bảo mật của platform

Trạng thái: **review + thiết kế, PENDING APPROVAL**. Không thay đổi cluster, không commit. Tài liệu đi kèm:
`PHASE-3-RBAC-MATRIX.md`, `PHASE-3-R1-R5-REMEDIATION.md`, `PHASE-3-PROVIDER-COMPATIBILITY.md`, `PHASE-3-TEST-PLAN.md`,
`PHASE-3-MIGRATION-PLAN.md`; ADR đề xuất: `DECISIONS.md` D62.

## 1. Baseline phân tích (2026-11-23 03:26Z)

4 repo là thư mục **untracked** (`?? ./`) trong outer repo `~/Dylan` (HEAD `d47ff8a`, nhánh `feat/devops-agent`); không có commit riêng nên
baseline là hash cây làm việc (sha256 của danh sách sha256 từng file, bỏ `.validate/`, `.DS_Store`):

| Repo | File | Tree hash |
|---|---|---|
| k8s-cluster-infra | 56 | `d108fb2086e971f8` |
| k8s-deploy | 17 | `2e12bd2f41559872` |
| k8s-platform-service | 16 | `011b5b2632caac67` |
| k8s-platform | 206 | `4219e29cf4795c64` (trước khi thêm `docs/phase-3/`) |

Cluster tham chiếu: `kp-generic-clean`, v1.30.14, cấu hình Option A + hardening (Phase 2: helmfile diff rỗng cho 4 release hạ tầng).

## 2. Trách nhiệm repo và khoảng trống

| Repo | Trách nhiệm | File liên quan bảo mật | Khoảng trống |
|---|---|---|---|
| k8s-platform | chart `universal-app`, `scripts/{helmfile-deploy,validate-repo}.sh`, `ci/templates/*`, `providers/{generic,aws}` | `helmfile-deploy.sh` (tier bootstrap, release state), `validate-repo.sh` (allowlist), `providers/*/provider.sh` | chưa có preflight VAP; chưa có adapter AKS/GKE; chưa kiểm render ⊆ map workload |
| k8s-cluster-infra | hạ tầng + **platform-rbac** (RBAC, 4 VAP, releaseHome), `namespaces-infra` | `rbac/platform-rbac.yaml.gotmpl`, `rbac/<env>.yaml`, `namespaces/<env>.yaml`, `clusters/<env>/infra/*` | infra ghi RBAC/webhook/CRD/namespace (R1–R5); không ràng SA workload; `monitoring` privileged; controller upstream quyền rộng |
| k8s-deploy | app, `namespaces-apps` | `policies/namespaces.yaml`, `environments/<env>.yaml` (`podSecurity`) | dev/staging PSA `""`; ownership namespace chỉ kiểm lúc parse Helmfile |
| k8s-platform-service | service, `namespaces-services` | như k8s-deploy | 0 service ở dev/staging; không cần thêm quyền |

## 3. Đánh giá

Ranh giới hiện tại **không đủ**: chiếm danh tính infra CI ⇒ đường tới cluster-admin (R1d + R1b, và `minikube-rbac` trên minikube), sửa
webhook/CRD (R3/R4), namespace privileged (R5). Ngoài ra quyền upstream của controller (cainjector, job admission, cert-manager, ESO) là
đường thứ hai, độc lập với Option A/B/C, nên **Option C một mình không đóng R3/R4/R1b** — cần Control A và D.

Rủi ro lớn nhất còn lại sau thiết kế đích: (1) workload hợp lệ chạy image hợp lệ với `command/args` bị đổi; (2) quyền vốn có của controller
(ESO/cert-manager/operator đọc-ghi Secret toàn cluster) — chấp nhận có điều kiện, bảo vệ bằng Control A; (3) danh tính bootstrap — tier-0.

## 4. So sánh A / B / C

| Tiêu chí | A (hiện tại + hardening) | B (`rbacGroup`) | C (pre-provision, đề xuất đích) |
|---|---|---|---|
| Ranh giới | VAP denylist trên quyền `escalate` | RBAC routine không escalate; nhóm rbac vẫn escalate | RBAC routine không ghi RBAC/webhook/namespace; bootstrap tách |
| Quyền routine CI | ClusterRole/CRB/webhook/CRD/namespace | CRD/webhook/namespace | workload + namespaced trong ns hạ tầng; CRD schema có guard |
| Lộ SA controller | mở | mở | mở → **cần Control A** (mọi phương án) |
| Rollback | ổn | **FAIL** (Phase 2 B2) tới khi có gate | ổn cho workload; RBAC qua bootstrap |
| Độ phức tạp vận hành | thấp | trung bình | cao (map workload, release RBAC riêng, job bootstrap) |
| Portability | core | core | core; bootstrap identity qua adapter |
| Khôi phục | bootstrap | bootstrap | bootstrap (không bị VAP khớp) |
| Audit | trộn | tách một phần | tách: mọi ghi cấp cluster = bootstrap |
| Công migration | – | thấp | cao (12 giai đoạn) |

Khuyến nghị: **C + Control A–D** làm đích; B không cần như bước trung gian nếu đi thẳng C theo `PHASE-3-MIGRATION-PLAN.md` (bước 3–6
đã gồm gate và rollout `[Warn,Audit]`→`[Deny]`). Quyết định thuộc người dùng (D62 PENDING).

## 5. Vận hành (thiết kế, không áp dụng)

| Chủ đề | Đề xuất | Bằng chứng / test cần |
|---|---|---|
| ESO CRD | Ưu tiên release CRD riêng (`installCRDs: false` ở release controller, release `external-secrets-crds` tier bootstrap, `keep`); tối thiểu `crds.annotations: {helm.sh/resource-policy: keep}`. Hành vi `keep`/adopt **chưa chứng minh** | Test B |
| ESO Secret | Secret đích `Owner` bị xóa theo ExternalSecret và theo CRD; app quan trọng cân nhắc `creationPolicy: Orphan` + alert | Test B |
| ESO probes/HA | `livenessProbe.enabled`, `readinessProbe.enabled`, `leaderElect: true`, `replicaCount: 2`, webhook 2 replica + `webhook.podDisruptionBudget.enabled`, requests | Test C |
| ESO webhook `failurePolicy: Fail` | giữ Fail (an toàn) nhưng bắt buộc HA webhook; alert khi endpoint webhook rỗng | |
| Vault | backend dev mất trạng thái khi restart (đã thấy) — chỉ test; production: Vault HA + auth Kubernetes theo role/namespace | Test A |
| cert-manager | Không suy đoán nguyên nhân 45 restart. Thu thập: log `--previous` mỗi lần restart (Loki/promtail), `leader_election_master_status`, số lần đổi lease, sửa scrape cadvisor (đang timeout), requests/limits; alert `increase(kube_pod_container_status_restarts_total[1h]) > 2` và đổi lease > N/h | Khi có log |
| Grafana / drift | Job định kỳ `helmfile diff --diff-args '--three-way-merge'` + lọc trường server mặc định (đã thấy ~340 dòng nhiễu); kiểm riêng replicas vs values/HPA, image digest, PVC Bound, Deployment Available. Không khôi phục Grafana trong Phase 3 | Test E |

## 6. Production readiness (cập nhật)

| Khu vực | Status | Blocker | Bằng chứng cần |
|---|---|---|---|
| R1–R5, R6 | **FAIL** (runtime Phase 2) | thiết kế đích chưa triển khai | T-R* trên cấu hình đích |
| Kiến trúc đích (C + A–D) | PENDING APPROVAL | D62 | duyệt |
| Option B rollback | FAIL | – (không cần nếu đi thẳng C) | – |
| ESO CRD lifecycle | FAIL | không retention | Test B |
| ESO recovery / HA | NOT TESTED (apiserver) | – | Test C |
| cert-manager ổn định | FAIL | 45 restart, chưa rõ | log + metric |
| Provider khác minikube | NOT TESTED | không có môi trường | runtime mỗi provider |
| SOPS local / GitLab CI | PASS / BLOCKED | GitLab | pipeline |
| Rollback 4.x | BLOCKED | không có baseline | bản sao lưu gốc |
| Backup/restore, RWX | NOT TESTED | – | drill |
| GitLab CI/CD, AWS | BLOCKED | môi trường | pipeline, EKS |

Kết luận: **NOT READY**.

## 7. Quality gates Phase 3

| Gate | Status | Ghi chú |
|---|---|---|
| Kiểm tra 4 repo | PASS | §1–2 (đọc, render) |
| Inventory mọi ClusterRole/CRB liên quan | PASS (inventory) | RBAC matrix §0–2: render 305 object + cluster theo owner |
| Kiểm SA controller và quyền | PASS (inventory, tĩnh) | RBAC matrix §2 |
| R1–R5 có remediation cụ thể | PASS (thiết kế) | Remediation §1–5; **chưa test** |
| Đường cainjector có remediation | PASS (thiết kế) | cờ + jsonPatches + VAP; **chưa test** |
| Control A phủ mọi workload API | PASS (thiết kế) | 8 resource; CEL **chưa compile** |
| Quản trị namespace + PSA | PASS (thiết kế) | §3–4 Remediation |
| Tương thích provider | PASS (đánh giá) / NOT TESTED (runtime) | |
| RBAC matrix có nguồn | PASS | render (nhãn chart) + can-i Phase 2 |
| Test tách authz / admission | PASS (thiết kế) | Test plan |
| Migration + rollback | PASS (tài liệu) | Migration plan |
| Không mutation cluster | PASS | Phase 3 chỉ đọc cluster + `docker run --help` cainjector cục bộ |
| Test bảo mật trên cấu hình đích | **NOT TESTED** | cần duyệt + môi trường |
