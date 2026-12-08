# Patch 10: prod 1.3.0 → 1.4.1 (release riêng, trước mọi bước 2.0.0)

Patch: `10-prod-1.4.1.k8s-deploy.patch`, `10-prod-1.4.1.k8s-cluster-infra.patch`, `10-prod-1.4.1.k8s-platform-service.patch`
(mỗi file: `environments/prod.yaml`, `appChart.version` 1.3.0 → 1.4.1). Chưa áp. Áp bằng `patch -p1` trong repo tương ứng.

## Thay đổi giữa 1.3.0 và 1.4.1 (nguồn)

| Version | Thay đổi | Nguồn |
|---|---|---|
| 1.4.0 | `env`, `podSecurityContext`, `securityContext` của workload phủ lên phần dùng chung **từng khóa** (F3/F4). Output đổi chỉ khi workload đặt một phần securityContext (nay giữ các khóa restricted còn lại) hoặc đặt giá trị env dạng map đè lên map dùng chung | README chart, "Upgrade notes: 1.4.0" |
| 1.4.0 | workload có `image.tag`/`image.repository` riêng và không có `image.digest` thì không thừa hưởng digest dùng chung (F2) | như trên |
| 1.4.0 | khóa mới `inheritExtraContainers` (mặc định `true`, không đổi output) | như trên |
| 1.4.0 | render fail khi hai container trong một pod trùng tên, hoặc init container/sidecar không có tên (trước đó API server từ chối) | như trên |
| 1.4.0 | `networkPolicy.enabled` + Job hook `pre-install`/`pre-upgrade` → thêm NetworkPolicy hook `<fullname>-hooks` (cùng rule, weight = weight thấp nhất − 1, xóa sau khi hook thành công) (F1/AUD-05) | như trên |
| 1.4.1 | R-01: `env: {A: null}` dùng chung, và `null` cho khóa dùng chung không tồn tại trong env của workload → render fail (trước đó ra `"<nil>"` hoặc im lặng bỏ qua). Values hợp lệ cho 1.4.0 render giống từng byte | `audit/remediation/wave-2/01-universal-chart-changes.md` |

## Render diff trên fixture prod (không phải values prod thật, không `-e prod`)

`helm template orders-api <chart> -n orders --kube-version 1.30.0 --api-versions monitoring.coreos.com/v1 -f
tests/fixtures/deploy/prod/orders-api/values.yaml` với chart 1.3.0 (`audit/remediation/evidence/chart-1.3.0/universal-app-1.3.0.tgz`)
và 1.4.1 (`.review/chart-1.5/backup-1.4.1/`). Diff đầy đủ: `p6-proof/prod-orders-api-1.3.0-to-1.4.1.diff`.

| Khác biệt | Giải thích |
|---|---|
| Thêm `NetworkPolicy/orders-api-hooks` (hook `pre-install,pre-upgrade`, weight `-6`, cùng rule ingress/egress như NetworkPolicy chính) | 1.4.0 F1/AUD-05: fixture prod có `networkPolicy.enabled` và Job hook `migrate` → Job chạy trước NetworkPolicy chính lúc cài lần đầu trong namespace default-deny; policy hook mở đúng các rule đó cho Job |
| `helm.sh/chart: universal-app-1.3.0 → 1.4.1` trên 8 object | bump version |

Không có khác biệt nào khác (selector, tên resource, spec workload giữ nguyên).

## Trước khi áp (người làm, vì Claude không chạy `-e prod`)

```bash
export KUBECONFIG=/dev/null
mkdir -p /tmp/c130 && tar -xzf ~/Dylan/kubernetes/audit/remediation/evidence/chart-1.3.0/universal-app-1.3.0.tgz -C /tmp/c130
for repo in k8s-deploy k8s-cluster-infra k8s-platform-service; do
  cd ~/Dylan/kubernetes/$repo
  APP_CHART=/tmp/c130/universal-app helmfile -e prod template --skip-deps > /tmp/$repo-prod-1.3.0.yaml
  APP_CHART=../k8s-platform/.review/chart-1.5/backup-1.4.1/universal-app helmfile -e prod template --skip-deps > /tmp/$repo-prod-1.4.1.yaml
  diff /tmp/$repo-prod-1.3.0.yaml /tmp/$repo-prod-1.4.1.yaml   # kỳ vọng: helm.sh/chart, và NetworkPolicy <app>-hooks cho app có networkPolicy + Job hook pre-*
done
# k8s-cluster-infra: thêm --selector tier=bootstrap và --selector tier=bootstrap-policy (rbac/prod.yaml có)
```

Dấu hiệu cần dừng: bất kỳ khác biệt nào ngoài hai loại trên; render 1.4.1 fail (R-01: `env.<KEY> is null`, hoặc trùng tên container).
Rollback: Git revert patch 10 (pin 1.3.0).
