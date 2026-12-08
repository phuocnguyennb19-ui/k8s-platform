# Followups (release universal-app 2.0.0, 2026-11-27)

Không làm trong phiên này. Mỗi mục là đề xuất, chờ quyết định. Đánh số tiếp theo followups của `.review/chart-2.0/` (G1–G7)
khi có liên quan.

| # | Việc | Ai | Ghi chú |
|---|---|---|---|
| 1 | Commit + MR các thay đổi local: k8s-platform (chart 2.0.0, `policy/kyverno` 2 file mới, `tests/second-layer/`, `scripts/e2e.sh`, `scripts/verify.sh` patch 03, `docs/`), k8s-deploy / k8s-cluster-infra / k8s-platform-service (patch 01) | người | `steps/*.patch` theo bước; không có git trong phiên |
| 2 | Tag platform mới (VERSION của k8s-platform, ví dụ 4.2.0) để consumer nhận policy Kyverno mới qua `ref:` của CI | người | VERSION nằm ngoài phạm vi được sửa; runbook bước 2 |
| 3 | VAP admission cho `nodeName`/`schedulerName` và Service `externalIPs` ở namespace app (k8s-cluster-infra `rbac/platform-vap.yaml.gotmpl`, cạnh `kp-pod-security`), Warn/Audit ở dev/staging trước, Deny ở prod theo MIGRATION §VAP rollout | người duyệt + bootstrap | Rule pod chỉ được kiểm khi `request.operation == 'CREATE'` (scheduler đặt `nodeName` qua `pods/binding`, các UPDATE sau đó sẽ mang `nodeName`); hoặc bật admission plugin `DenyServiceExternalIPs` trên API server |
| 4 | VAP `kp-boundary-<consumer>` không kiểm nhãn PSA của namespace consumer (chỉ namespace infra, F-2A-2): danh tính deploy app có `kp-namespace-writer` (create/update/patch) nên có thể tạo/sửa namespace `part-of=k8s-deploy` không có hoặc hạ nhãn `pod-security.kubernetes.io/enforce`. `kp-pod-security` vẫn chặn host access/privileged | người duyệt | có từ trước phiên (không do 2.0.0); thêm kiểm nhãn PSA như F-2A-2 |
| 5 | e2e trên kind (cluster tạm): kind/k3d không có trên máy này | người | `brew install kind` rồi `bash scripts/e2e.sh --envs dev,staging` (a–l, gồm idempotency e, rollback j) và `E2E_SRC_CHART=<chart 1.4.1> bash scripts/e2e.sh --envs dev,staging` |
| 6 | Dữ liệu thật của k8s-deploy làm `render:dev/staging` của e2e fail: image `CHANGEME-aws-account-id.dkr.ecr...` (registry đặt thẳng trong values, overlay e2e `global.imageRegistry` không thay được) | người | có từ trước; với `DEPLOY_DIR=tests/fixtures/deploy` e2e xanh |
| 7 | `scripts/verify.sh` offline: bước `chart` fail vì proxy chặn làm kubeconform trong validate.sh không tải được schema; `assert:<env>` của layout 4.x fail (`yq-error inline values`) | người | có từ trước; nên cho validate.sh bỏ kubeconform khi proxy offline, và xem lại assert của layout 4.x (sẽ hết hạn ở v5.0.0) |
| 8 | shellcheck SC1091 (info) ở `scripts/helmfile-deploy.sh:373` | người | có từ trước; `# shellcheck source=/dev/null` hoặc chạy với `-x` |
| **9** | **Platform cấp SecretStore và workload identity**: ClusterSecretStore (hoặc SecretStore theo namespace app do `namespaces-apps` tạo) và ServiceAccount + IRSA/Workload Identity theo env, do platform quản lý; app chỉ khai báo `ExternalSecret` (và tham chiếu SA có sẵn). Sau đó bản major tiếp theo của chart bỏ `SecretStore` khỏi allowlist chế độ app và từ chối annotation identity trong `extraObjects` | platform team | 2.0.0 đã có cảnh báo NOTES; `orders-api` (k8s-deploy, mọi env) là consumer duy nhất bị ảnh hưởng |
| 10 | `.sops.yaml` của k8s-deploy/k8s-platform-service: thêm creation rule cho `environments/secrets/*.yaml` trước patch 60; `validate-repo.sh` bước `sops` nên quét cả đường dẫn này | người | runbook bước 8 |
| 11 | Cấu hình hook `post-edit-validate.py` bỏ qua `templates/*.yaml` của chart Helm (báo lỗi YAML giả sau mỗi lần sửa template) | người | như G4 của chart-2.0 |
| 12 | `tests/sops-age-roundtrip.sh` (khóa test tạo tạm, không phải khóa env) | người | CLAUDE.md: chỉ người dùng chạy |
| 13 | CI cần mạng: `VERIFY_NETWORK=1 scripts/verify-chart.sh --only kubeconform`, `VERIFY_BASE_REF=origin/main scripts/verify-chart.sh --only version-bump`, `VERIFY_NETWORK=1 scripts/verify.sh --only infra:dev,infra:staging` | người / CI | phiên này offline |
