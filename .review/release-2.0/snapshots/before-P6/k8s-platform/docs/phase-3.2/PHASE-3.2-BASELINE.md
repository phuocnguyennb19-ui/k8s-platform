# Phase 3.2 — Baseline (thu thập trước mọi thay đổi, 2026-11-23)

Không file nào bị sửa trong lúc thu thập baseline.

## Repo

| Repo | Đường dẫn | Git | Hash cây (sha256 của danh sách sha256 file, đường dẫn tương đối, bỏ `.validate/`, `.DS_Store`) |
|---|---|---|---|
| k8s-cluster-infra | `/Users/dylansmartbit.one/Dylan/kubernetes/k8s-cluster-infra` | untracked trong `~/Dylan` | `d108fb2086e971f8` (= Phase 3/3.1) |
| k8s-deploy | `…/kubernetes/k8s-deploy` | untracked | `2e12bd2f41559872` (= Phase 3/3.1) |
| k8s-platform-service | `…/kubernetes/k8s-platform-service` | untracked | `011b5b2632caac67` (= Phase 3/3.1) |
| k8s-platform | `…/kubernetes/k8s-platform` | untracked | `7e163ea8e997b017` (gồm docs Phase 3/3.1) |

Outer repo `~/Dylan`: HEAD `d47ff8a`, nhánh `feat/devops-agent`; 4 repo là thư mục untracked (`?? ./`). Danh sách sha256 từng file (324 file)
được lưu trong scratchpad phiên để so sánh cuối phase (không đưa vào repo).

## Xác nhận lại báo cáo Phase 3.1

| Claim 3.1 | Kiểm lại | Kết quả |
|---|---|---|
| Harness 69/69 | chạy lại `docs/phase-3.1/drafts/harness/harness.py` + policies trong repo | **VERIFIED**: 69/69, bảng giống hệt bản đã ghi |
| Fixture old-object chỉ ở scratchpad | đúng: `res/old-vwc.json`, `res/old-crd.json` không có trong repo | VERIFIED (sửa ở Step 2) |
| Operator 0.95.2, CR cho phép containers/image/SA/volumes/hostNetwork/securityContext | đọc CRD chart + annotation version live | VERIFIED (thêm: `thanos.*image*`, `baseImage/sha/tag`, `mode` của PrometheusAgent, `sysctls`, `seLinuxOptions`) |
| Operator không có quyền DaemonSet/Deployment | render ClusterRole operator | VERIFIED (chỉ `statefulsets`; `pods: list`) |
| `namespaceOverride` của node-exporter | render cục bộ (Phase 3.1) | VERIFIED (không chạy lại) |
| Không mutation cluster ở 3.1 | – | NOT VERIFIED độc lập (không có audit log); theo transcript phiên |

## Môi trường

| Mục | Trạng thái |
|---|---|
| `kp-p31-disposable` | **không tồn tại** (minikube profile list) → mọi bước runtime BLOCKED |
| `kp-generic-clean` | Running, context hiện tại; **không dùng** cho test thay đổi |
| `k8s-mig-dev`, `kp-generic-test` | profile còn nhưng container Docker **không còn** ("No such container") — không do phiên này |
| Tool | helmfile, helm 3.20.1, yq v4.53.6, kyverno 1.20.0, kubeconform, yamllint, shellcheck, python3 có; không PyYAML |

## Chart / release liên quan

kube-prometheus-stack 93.2.0 (operator v0.95.2), cert-manager v1.21.3, external-secrets 2.15.0, ingress-nginx 4.15.1, external-dns (AWS
only). Đường active: helmfile hạ tầng đọc `clusters/<env>/infra/*/release.yaml`; validate-repo đọc `k8s-platform/policy/kyverno/`.
Mọi bản nháp Phase 3.2 nằm ngoài hai đường này.
