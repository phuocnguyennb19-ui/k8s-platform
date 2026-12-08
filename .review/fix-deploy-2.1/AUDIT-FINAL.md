# AUDIT-FINAL — chart universal-app 2.1.0 + values, kiểm tĩnh trước khi push (2026-12-01)

Theo yêu cầu: **chỉ render và so sánh, không deploy**. Không đụng cluster nào, không render `-e prod`, không giải mã
SOPS, không dùng git.

## Kết luận

**Chart và values dev/staging: đạt để push.** Không có thay đổi resource nào ngoài chủ đích:
- render của mọi consumer giống hệt baseline từng byte;
- selector và tên resource giống 1.4.1;
- CI policy cho cùng kết quả với policy cũ và mới.

Có hai điều kiện, nằm ở mục 4 và 5: test admission `tests/policy-admission` **chưa chạy đạt lần nào**, và values còn
placeholder `CHANGEME-*`.

## 1. Kết quả kiểm (cổng `gates/FINAL/`, `audit/`)

| Kiểm | Kết quả | Bằng chứng |
|---|---|---|
| `helm lint --strict` (mặc định + 17 example) | PASS | `gates/FINAL/lint.log` |
| `tests/validate.sh` (lint, render 1.30.0/1.30.14/1.37.3, ca lỗi, kyverno trên mọi example) | **495 PASS, 0 FAIL** | `gates/FINAL/validate.log` |
| Render hai lần | giống hệt từng byte (129 file) | `gates/FINAL/determinism.diff` (rỗng) |
| kubeconform `-strict` có schema CRD | 125 PASS, 0 FAIL, 0 skip | `gates/FINAL/kubeconform.log` |
| Fixture deploy trên 1.30.0 và 1.37.3 | 16 PASS (`f3-ga` bị từ chối đúng trên 1.30) | `gates/FINAL/fixtures.log` |
| **Diff so với baseline 2.1.0** | 0 lỗi identity/selector/tập file. 48 file khác, **tất cả là render example** (chỉ thêm `resources`/`readinessProbe`, không dòng nào bị xóa); **0 file consumer khác** | `gates/FINAL/compare-baseline.log`, `diff-baseline.patch` |
| Selector + tên so với 1.4.1 | 4 khác biệt, giống hệt E-final (VAP/binding `kp-service-exposure`, không phải object của app) | `gates/FINAL/compare-1.4.1.log` |
| **CI step `policy:<env>` phát lại** (`helmfile template` đủ release, policy cũ và mới) | 19 release × 2 bộ policy: **kết quả giống hệt, tất cả rc=0, 0 fail** (k8s-deploy: 7 policy; k8s-cluster-infra: chỉ `require-pinned-images`, vì `allowAllClusterScoped: true`) | `audit/ci-policy.txt` |
| Chuỗi patch vòng P: `backup-p` + `P1` + `P2` | bằng cây hiện tại | `CHAIN-P OK` (log phiên) |

## 2. Resource sẽ được deploy (dev/staging, k8s-deploy)

Đây là danh sách object thực tế từ `helmfile template`, không đổi so với baseline (`audit/inventory.txt`):

| Env | Release | Object |
|---|---|---|
| dev | namespaces-apps | Namespace `grafana`, `orders`; RoleBinding `kp-deployer-apply/plan` ở cả hai |
| dev | grafana | Deployment, Service, Ingress, ConfigMap, PVC, NetworkPolicy, ServiceAccount, ServiceMonitor (ns `grafana`) |
| dev | orders-api | Deployment, Service, Ingress, Job `orders-api-migrate` (hook), NetworkPolicy ×2, ServiceAccount ×2, SecretStore, ExternalSecret (ns `orders`) |
| staging | namespaces-apps | Namespace `orders`; NetworkPolicy `default-deny`, `allow-acme-http01-solver`; RoleBinding ×2 |
| staging | orders-api | như dev, thêm HorizontalPodAutoscaler và PodDisruptionBudget |

Image: `docker.io/grafana/grafana:12.0.0`; `CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com/team-orders/orders-api:1.4.2`.
k8s-platform-service: chưa có service nào (`no releases found`, giống baseline).

## 3. Thay đổi của vòng này (sẽ được push)

| Phần | Nội dung | Patch |
|---|---|---|
| Chart | Từ chối `image.tag` `latest` (mọi kiểu chữ) hoặc tag trắng khi không có digest. Image chuỗi của init container/sidecar phải có tag khác `latest` hoặc digest. Mọi example đạt `policy/kyverno`. `validate.sh` bước 5 chạy kyverno. Tài liệu: `resources`/probe không kế thừa | `steps/P1.patch` |
| Policy | Rà lỗi chỉ lộ ở admission trên cả 7 policy; sửa `disallow-node-pinning` (P-1); thêm DaemonSet vào `require-resources-and-probes`; so `latest` không phân biệt hoa thường; bỏ qua object đang bị xóa; phạm vi theo nhãn namespace (`inScope`); `disallow-cluster-scoped` chỉ chạy ở CI; ADR D67 | `steps/P2.patch` |
| Test | `tests/policy-admission/` (kind + Kyverno 1.20, 16 ca âm, 4 ca phạm vi, 8 ca dương) | `steps/P2.patch` |

Values app chịu thêm ràng buộc so với trước: image `latest`/không tag giờ fail **lúc render**, và DaemonSet giờ cần
`resources` và `readinessProbe`. Không consumer hiện có nào bị ảnh hưởng (mục 1).

## 4. Chưa kiểm chứng: biết trước khi deploy

- **Policy mới chưa được kiểm ở admission.** `tests/policy-admission/run.sh` BLOCKED cả 4 lần trước bước kiểm: Kyverno
  cài hết hạn khi Docker Desktop quá tải CPU (khoảng 850% trên 10 CPU, bốn cluster cùng chạy), kèm hai lỗi script đã
  sửa. Bằng chứng hiện có:
  - offline (CLI);
  - bản sửa tương đương của `disallow-node-pinning`, đã chạy đúng trên kp-p31-disposable (FU-REPORT).

  Riêng biến `inScope` (dựa trên `namespaceObject`) **chưa chạy trên API server nào**. Chạy lần đầu trên máy hoặc runner
  rảnh: `bash tests/policy-admission/run.sh`. Đây là việc nên làm trước khi cài policy lên cluster thật. CI hiện chỉ
  chạy policy offline, nên phần CI không bị ảnh hưởng.
- **Prod không render** (giới hạn phiên). `rbac/prod.yaml` vẫn thiếu `tokenRequestRoles` và `kubeSystemBindingSubjects`
  (MIGRATION §9.11, đang chờ duyệt).
- **Môi trường test đã mất**: Docker không còn container nào (kind-130, kind-latest, kp-test-policy, kp-p31-disposable,
  registry `kp-test-registry`). Phiên này không chạy lệnh xóa nào; nhiều khả năng Docker Desktop đã được reset hoặc
  khởi động lại.

- **Bí mật**: 4 file `evidence/p4/run*/kubeconfig` (client key của cluster kind `kp-test-policy`, nay đã mất) đã được
  chuyển ra khỏi repo vào scratchpad của phiên, vì `.review/` không nằm trong `.gitignore` của repo ngoài (`~/Dylan`).
  Đã kiểm: không còn `client-key-data` nào trong `.review/fix-deploy-2.1/`. Hai kubeconfig ngoài repo,
  `~/.kube/kp-test-kind.yaml` và `~/.kube/kp-p31-disposable.yaml`, trỏ tới cluster không còn tồn tại; xóa được.

## 5. Trước khi deploy thật

1. Điền placeholder dev/staging (đã biết, `docs/PLACEHOLDERS.md`): `CHANGEME-aws-account-id` (6), `CHANGEME-base-domain`
   (7), `CHANGEME-orders-{db,https-egress}-cidr-{dev,staging}` (8), `CHANGEME-orders-api-secrets-{dev,staging}` (2). Còn
   placeholder thì API server từ chối Ingress và NetworkPolicy (đã thấy ở R3).
2. Publish chart, hoặc deploy bằng `APP_CHART=../k8s-platform/charts/universal-app`; đẩy tag `v4.2.0` để CI consumer
   resolve được include.
3. App mới dùng Docker Hub: tag cụ thể (prod: `image.digest`); image chạy được với uid 10001, không root; `resources` và
   `readinessProbe` cho mọi workload chạy lâu; `ingress.className` ghi rõ (dev không có IngressClass mặc định, FU-12);
   repo private thì cần `imagePullSecrets`.
4. Muốn chạy Kyverno ở admission: chạy `tests/policy-admission/run.sh` đạt trước; namespace app phải có nhãn `part-of`.

## 6. Followup còn mở (không làm trong vòng này)

| ID | Việc |
|---|---|
| FU-12 | IngressClass mặc định ở dev/staging/prod, hoặc bắt buộc `ingress.className` trong values |
| FU-14 | Chạy `tests/policy-admission/run.sh` đạt lần đầu; thêm job CI `policy-admission` (đề xuất ở README của test; `ci/` ngoài phạm vi) |
| FU-15 | **Rủi ro High**: danh tính deploy app (`kp-namespace-writer`) có `namespaces update/patch` toàn cluster. Nhãn `part-of` được VAP `kp-boundary-k8s-deploy` bảo vệ (`object` và `oldObject` đều phải mang nhãn), **chỉ khi platform-vap đã cài**. Nhãn PSA (`pod-security.kubernetes.io/*`) **không** được bảo vệ: app tự hạ PSA được (rule `kp-namespace-guard` trong RBAC matrix vẫn là bản nháp). Đề xuất: thêm vào `kp-boundary-k8s-deploy` (k8s-cluster-infra) điều kiện UPDATE Namespace giữ nguyên `part-of` và mọi nhãn `pod-security.kubernetes.io/*` so với `oldObject` |
| FU-16 | `rbac/prod.yaml`: `tokenRequestRoles`, `kubeSystemBindingSubjects` (MIGRATION §9.11) |
| FU-17 | Kế hoạch thay ingress-nginx (upstream ngừng phát triển; `k8s-platform/README.md` mục rủi ro) |
| FU-18 | `disallow-privileged-pods` không kiểm `ephemeralContainers` (`kubectl debug`); PSA restricted vẫn chặn trong namespace app |
| FU-19 | Nếu muốn dùng `namespaceSelector` thật: `validate-repo.sh` phải truyền `--values-file` chứa nhãn namespace cho kyverno CLI |
