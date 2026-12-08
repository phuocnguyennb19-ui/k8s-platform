# Runbook: đưa universal-app 2.0.0 lên các môi trường

> **Cập nhật 2026-11-30 (D66):** 2.0.0 bị rút lại (chưa publish); bản đích là **2.1.0**, và source đã pin 2.1.0 cho MỌI env
> (kể cả prod), nên bước 1 "prod 1.4.1" và các patch 10/20/30/40 trong `.review/release-2.0/rollout-patches/` không còn dùng.
> Patch 60 (salt) đã áp. Các bước kiểm tra (render cũ/mới, bootstrap-policy rồi pipeline) vẫn giữ, thay 2.0.0 bằng 2.1.0.
> Bổ sung: admin phải áp `platform-vap` mới (VAP `kp-service-exposure`) trước pipeline consumer. Chi tiết:
> `kubernetes/docs/remediation/03-PRODUCTION.md`, `05-CHART-RELEASE.md`.

Ngày lập: 2026-11-27. Quyết định: D64 (2.0.0), D65 (lớp chặn thứ hai, deprecation, rollout). Thay đổi của chart:
`charts/universal-app/CHANGELOG.md`; nâng cấp cho người viết values: `charts/universal-app/docs/upgrade-2.0.md`.
Patch chuẩn bị sẵn (chưa áp): `.review/release-2.0/rollout-patches/`; bằng chứng: `.review/release-2.0/REPORT.md`.

Thứ tự đã chốt: **prod 1.4.1 → lớp chặn thứ hai → publish 2.0.0 → dev → staging → prod → gỡ version gate → salt**.
Mọi lệnh kiểm tra dưới đây chạy offline với `KUBECONFIG=/dev/null`, trừ khi ghi "cluster". Lệnh ghi lên cluster chỉ chạy qua
pipeline (hoặc `helmfile-deploy.sh` cho tier bootstrap) với danh tính và phê duyệt của môi trường đó.

## Ai làm gì

| Việc | Agent (đã chuẩn bị, 2026-11-27) | Chỉ người làm |
|---|---|---|
| Patch 01 (cờ hạ tầng theo version + chặn khóa `platform` trong values app) | đã áp vào bản local của k8s-deploy, k8s-cluster-infra, k8s-platform-service | review, commit, MR, merge |
| Patch 03 (`scripts/verify.sh`: layout 4.x giữ chart 1.x) | đã áp vào k8s-platform | review, commit, merge |
| Policy Kyverno mới, test lớp chặn thứ hai, e2e `--envs`, chart 2.0.0 | đã sửa trong k8s-platform, test offline PASS | review, commit, tag platform, tag chart |
| Patch 10, 20, 30, 40, 50, 60 | đã viết + kiểm trên bản sao (dev/staging) | áp, MR, merge từng bước |
| Render `-e prod` trước mỗi bước liên quan prod | — (agent không được chạy) | chạy và so sánh (lệnh ở từng bước) |
| Publish chart, apply lên cluster, tier bootstrap (`platform-rbac`, `platform-vap`) | — | maintainer / cluster admin |
| Tạo salt thật (SOPS) | — (chỉ có template placeholder) | platform team, từng env |

## Bước 1. prod: 1.3.0 → 1.4.1 (release riêng)

- **Điều kiện**: chart 1.4.1 đã có trong registry (dev/staging đang dùng); render prod bằng 1.4.1 sạch (lệnh dưới).
- **Áp dụng**: trong từng repo k8s-cluster-infra, k8s-platform-service, k8s-deploy:
  `patch -p1 < <k8s-platform>/.review/release-2.0/rollout-patches/10-prod-1.4.1.<repo>.patch` → MR → merge → pipeline
  `diff:production` rồi `apply:production` (cổng `placeholders:prod`). k8s-cluster-infra: admin chạy
  `scripts/helmfile-deploy.sh prod bootstrap` rồi `bootstrap-policy` nếu tier bootstrap có thay đổi (chỉ nhãn chart).
- **Kiểm tra trước** (người làm, bắt buộc): chi tiết trong `rollout-patches/10-prod-1.4.1.md`. Kỳ vọng: chỉ `helm.sh/chart` đổi,
  cộng `NetworkPolicy <app>-hooks` cho app có `networkPolicy.enabled` + Job hook `pre-install/pre-upgrade` (thay đổi 1.4.0).
- **Kiểm tra sau** (cluster, chỉ đọc): `helm --kube-context <prod> -n <ns> history <release>`, rollout các Deployment Ready,
  `kubectl --context <prod> -n <ns> get networkpolicy <app>-hooks` không còn sau khi hook xong (hook-delete-policy).
- **Thất bại**: render 1.4.1 fail (`env.<KEY> is null`, container trùng tên); diff prod có khác biệt ngoài hai loại trên; Job hook
  treo vì NetworkPolicy.
- **Rollback**: Git revert patch 10 (pin 1.3.0), pipeline apply lại; hoặc `helm rollback` từng release.

## Bước 2. Lớp chặn thứ hai

Kết luận (REPORT §3, D65): với ClusterRole/ClusterRoleBinding, VAP/binding, webhook, CRD, ClusterIssuer, **RBAC** của danh tính deploy
app đã không cho phép, và **VAP `kp-boundary-<repo>`** (release `platform-vap`) chặn mọi ghi cluster-scoped của nó; Namespace và
RoleBinding được RBAC cho phép (release `namespaces-*` cần) nhưng VAP giới hạn vào namespace mang nhãn `part-of=<repo>`. Cổng CI
(`validate-repo.sh` bước `policy:<env>`) chặn object cluster-scoped và binding admin trong release app. Mới ở bước này: hai policy
Kyverno `disallow-node-pinning` và `disallow-service-externalips`.

- **Điều kiện**: bước 1 xong. `platform-vap` đang `[Deny]` ở env đích (`kubectl --context <ctx> get validatingadmissionpolicybinding
  kp-boundary-k8s-deploy kp-pod-security -o yaml`, chỉ đọc); patch 01 và 03 đã merge.
- **Áp dụng**: merge thay đổi `policy/kyverno`, `tests/second-layer`, `scripts/e2e.sh` của k8s-platform; tạo tag platform mới
  (VERSION của repo, ví dụ 4.2.0) và nâng `ref:` trong `.gitlab-ci.yml` của từng repo consumer theo quy trình hiện có. Policy
  Kyverno là kiểm tra CI trên manifest đã render (`validationActions: [Deny]` như 4 policy có sẵn); không có gì áp lên cluster.
- **Kiểm tra**: `bash tests/second-layer/run.sh dev staging` (k8s-platform) → `# 89 OK, 0 MISMATCH` (2026-11-27, chart 2.0.0);
  `<repo>$ APP_CHART=../k8s-platform/charts/universal-app ../k8s-platform/scripts/validate-repo.sh --only policy:dev,policy:staging dev staging`.
- **Thất bại**: `policy:<env>` FAIL với `disallow-node-pinning`/`disallow-service-externalips` ở một release (một chart bên thứ
  ba dùng nodeName/externalIPs): sửa values hoặc thêm vào `policies/cluster-scoped-allowlist.yaml`/PolicyException có review.
- **Rollback**: trả `ref:` của consumer về tag platform trước.

## Bước 3. Publish 2.0.0

- **Điều kiện**: bước 2 xong; `bash charts/universal-app/tests/validate.sh` PASS; CI của k8s-platform xanh (`kubeconform`,
  `version-bump`). 2.0.0 chưa từng publish (D64).
- **Áp dụng**: maintainer tag `universal-app-v2.0.0` (protected tag) trên commit đã merge → job `package`, `publish`.
- **Kiểm tra**: `helm show chart oci://<registry>/universal-app --version 2.0.0` (version 2.0.0, kubeVersion `>=1.30.0-0`);
  `helm pull` rồi `tar -tzf` có `CHANGELOG.md`, `docs/upgrade-2.0.md`.
- **Rollback**: không xóa version đã publish (ECR immutable); nếu lỗi, ra 2.0.1.

## Bước 4. dev → 2.0.0 (patch 20)

- **Điều kiện**: bước 3 xong; patch 01 đã merge ở cả 3 repo (bắt buộc: nâng pin không có patch 01 → release mang object platform
  render fail); `environments/dev.yaml` `kubeVersion` ≥ 1.30.
- **Kiểm tra trước** (offline, từng repo, chart 2.0.0 local):
  ```bash
  export KUBECONFIG=/dev/null
  APP_CHART=<chart-1.4.1> helmfile -e dev template --skip-deps > /tmp/old.yaml
  APP_CHART=<chart-2.0.0> helmfile -e dev template --skip-deps > /tmp/new.yaml
  diff <(sed 's/universal-app-[0-9.]*/X/' /tmp/old.yaml) <(sed 's/universal-app-[0-9.]*/X/' /tmp/new.yaml)   # kỳ vọng rỗng
  # k8s-cluster-infra: thêm --selector tier=bootstrap và --selector tier=bootstrap-policy
  ```
- **Áp dụng** (thứ tự): k8s-cluster-infra (admin: `helmfile-deploy.sh dev bootstrap`, rồi `bootstrap-policy`; pipeline:
  `namespaces-infra`, `cluster-issuers`, còn lại) → k8s-platform-service → k8s-deploy. Mỗi repo: patch 20 → MR → merge → pipeline.
- **Kiểm tra sau** (cluster, chỉ đọc): `helmfile -e dev diff` lần 2 rỗng; `helm history` có revision mới với chart 2.0.0;
  pods Ready; `helm get notes orders-api -n orders` có 2 dòng DEPRECATED (SecretStore, IRSA) — dự kiến, không lỗi.
- **Thất bại**: `extraObjects[0] renders a Namespace (v1), a cluster-scoped kind` (thiếu patch 01); `kubeVersion` (cluster < 1.30);
  bất kỳ diff nào ngoài `helm.sh/chart`.
- **Rollback**: Git revert patch 20 (pin 1.4.1). Patch 01 tự tắt cờ hạ tầng với chart 1.x (version gate), không cần sửa gì
  khác. Object render bởi hai version giống nhau trừ nhãn chart → rollback không đổi resource nào.

## Bước 5. staging → 2.0.0 (patch 30)

Như bước 4 với `staging` và patch 30. Điều kiện thêm: dev chạy ổn ít nhất một chu kỳ release.

## Bước 6. prod → 2.0.0 (patch 40)

- **Điều kiện**: bước 1 (prod ở 1.4.1) và bước 5 xong; patch 40 áp **sau** patch 10.
- **Kiểm tra trước** (người làm; agent không chạy `-e prod`):
  ```bash
  export KUBECONFIG=/dev/null
  for repo in k8s-deploy k8s-cluster-infra k8s-platform-service; do
    cd ~/Dylan/kubernetes/$repo
    APP_CHART=<chart-1.4.1> helmfile -e prod template --skip-deps > /tmp/$repo-prod-1.4.1.yaml
    APP_CHART=<chart-2.0.0> helmfile -e prod template --skip-deps > /tmp/$repo-prod-2.0.0.yaml
    diff <(sed 's/universal-app-[0-9.]*/X/' /tmp/$repo-prod-1.4.1.yaml) <(sed 's/universal-app-[0-9.]*/X/' /tmp/$repo-prod-2.0.0.yaml)
  done
  # k8s-cluster-infra (rbac/prod.yaml có): lặp lại với --selector tier=bootstrap và --selector tier=bootstrap-policy
  ```
  Kỳ vọng: diff rỗng (với patch 01 đã merge, chế độ hạ tầng tự bật cho release mang object platform).
- **Áp dụng**, **kiểm tra sau**, **thất bại**, **rollback**: như bước 4 với `prod` và patch 40 (rollback: revert patch 40 → 1.4.1).

## Bước 7. Gỡ version gate (patch 50)

- **Điều kiện**: mọi env đã ở 2.x và ổn định; không còn kế hoạch quay về 1.x.
- **Áp dụng**: patch 50 ở 3 repo (helmfile luôn đặt chế độ hạ tầng cho release mang object platform).
- **Kiểm tra**: render dev/staging (chart 2.0.0) giống trước patch (đã kiểm trên bản sao: giống hệt); với chart 1.x render fail
  (dự kiến). Prod: người làm render như bước 6.
- **Rollback**: Git revert patch 50. **Lưu ý**: sau patch 50, muốn quay chart về 1.x phải revert patch 50 trước (hoặc cùng lúc).

## Bước 8. checksumSalt (patch 60)

- **Điều kiện**: bước 7 xong (patch 60 dựng trên patch 50); có quy tắc SOPS cho `environments/secrets/*.yaml` trong `.sops.yaml`
  của repo.
- **Áp dụng**: patch 60 ở k8s-deploy và k8s-platform-service; với từng env: copy `environments/secrets/checksum-salt.template.yaml`
  thành `environments/secrets/<env>.yaml`, thay placeholder bằng giá trị ngẫu nhiên ≥ 32 ký tự riêng cho env đó, `sops encrypt
  --in-place`, commit. Làm dev → staging → prod.
- **Kiểm tra**: helmfile từ chối file chưa mã hóa hoặc có khóa lạ (đã kiểm trên bản sao); sau apply, NOTES không còn cảnh báo
  salt; annotation `checksum/secret` đổi một lần.
- **Thất bại**: rollout đồng loạt ngoài giờ dự kiến; pod không Ready sau restart.
- **Ảnh hưởng**: **mọi app có `secret.enabled` rollout một lần** khi salt được đặt hoặc đổi.
- **Rollback**: xóa file salt của env (checksum quay về hash 1.4.1 → thêm một lần rollout), hoặc revert patch 60.

## Lệnh `-e prod` người làm phải tự chạy

| Trước bước | Lệnh | So với |
|---|---|---|
| 1 | `APP_CHART=<1.3.0> / <1.4.1> helmfile -e prod template --skip-deps` ở 3 repo (+ 2 selector tier ở k8s-cluster-infra) | nhau: chỉ nhãn chart + `NetworkPolicy <app>-hooks` |
| 6 | `APP_CHART=<1.4.1> / <2.0.0> helmfile -e prod template --skip-deps` ở 3 repo (+ 2 selector tier) | nhau: rỗng sau chuẩn hóa nhãn chart |
| 7 | `APP_CHART=<2.0.0> helmfile -e prod template --skip-deps` trước/sau patch 50 | nhau: rỗng |
| 8 | `helmfile -e prod list --skip-deps` sau khi thêm `environments/secrets/prod.yaml` (đã mã hóa) | không lỗi |
