# Baseline C1 (trạng thái trước phiên, 2026-11-27): FAIL có sẵn và hiệu chỉnh bộ kiểm tra

Chạy: `bash run-e.sh baseline` (KUBECONFIG=/dev/null). Kết quả thô: `results.tsv`. baseline-2.0 = `../baseline-2.0/` (bản sao
`baseline/render`: examples, fixtures, consumers, helmfile của repo thật, helmfile-patched = bản sao consumer + patch 01).

| Hạng mục | Baseline | Nguyên nhân | Do phiên này? |
|---|---|---|---|
| E2 helmfile (repo thật) với chart 2.0.0 | 10 render ok→fail | consumer chưa có patch 01: release mang object platform cần chế độ hạ tầng | không (2.0.0 + consumer chưa vá); hết sau P5 |
| E3 idempotency | FAIL 1/161 | bộ kiểm tra: thông báo lỗi helmfile chứa tên thư mục tạm và kích thước file tạm `(116/117 bytes)`; chuẩn hóa thêm `(N bytes)` → 0/161 (`E3-idempotency-recomputed.txt`) | không (nhiễu của bộ kiểm tra, đã sửa) |
| E4 policy-vap dev/staging | FAIL | `tests/policy-vap/run.sh` render k8s-cluster-infra bằng chart 2.0.0 local, consumer chưa vá | không; hết sau P5 |
| E4 fence chart-1.4.1 | 74/76 (N-ID-01 lệch ở mỗi env) | lỗi bộ chạy `policy-tests.sh`: luôn dùng policy `kp-boundary-k8s-cluster-infra`, bỏ qua cột policy (N-ID-01 dùng `kp-boundary-k8s-deploy`). Sửa → 76/76, bảng giống `results.<env>.tsv` (`E4-fence-1.4.1-v2.log`) | không (bộ chạy, đã sửa) |
| E4 fence / bootstrap-vap chart-2.0 | FAIL render | như E2 | không; hết sau P5 |
| E5 validate-repo k8s-deploy, k8s-cluster-infra @2.0 | FAIL | như E2 (template fail) | không; hết sau P5 |
| E5 verify.sh (cả chart local 2.0 lẫn APP_CHART=1.4.1) | 3 FAIL: `chart`, `assert:dev`, `assert:staging` | `chart`: verify.sh offline đặt proxy về cổng chết nên kubeconform trong validate.sh không tải được schema (54 check); `assert:<env>`: kiểm tra của layout 4.x trên `tests/fixtures/deploy` (`yq-error inline values`) — có sẵn, giống nhau với chart 1.4.1 | không |
| E5 shellcheck | 1 finding | `scripts/helmfile-deploy.sh:373` SC1091 (info: không theo `providers/generic/provider.sh` khi không có `-x`) | không |
| E6 e2e offline | NOT-RUN | `--offline-only` render cả prod, chưa có `--envs` | — (P3) |
| E6 e2e kind | SKIP | không có kind/k3d (docker 29.8.2 có) | — |
| E7 sops roundtrip | NOT-RUN | CLAUDE.md: chỉ người dùng chạy | — |
