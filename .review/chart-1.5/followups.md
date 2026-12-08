# Followups ngoài phạm vi chart (review chart 1.5)

Không sửa trong bản này: `policy/`, `clusters/`, `ci/`, `scripts/`, `providers/`, values của app, repo consumer, hook
`~/.claude/hooks/`. Mỗi mục là đề xuất, chờ người dùng quyết định.

## F1. Kyverno: chặn `nodeName` / `schedulerName` (và field cùng nhóm) ở namespace app

Chart 1.5.0 không còn đường nào đặt các field này, nhưng chart chỉ là lớp render: `kubectl apply`, `extraObjects` của
chart khác, hay CRD có pod template vẫn đặt được. `policy/kyverno/disallow-privileged-pods.yaml` hiện chặn
hostNetwork/PID/IPC, hostPath, privileged, allowPrivilegeEscalation, chưa chặn `nodeName`, `schedulerName`, `hostUsers: false`,
`ephemeralContainers`. Đề xuất thêm vào policy đó (cùng `variables.spec`, cùng resourceRules, rollout `[Audit]` trước rồi
`[Deny]`), áp cho namespace app (binding/`matchConditions` theo nhãn `app.kubernetes.io/part-of: k8s-deploy` mà
`namespaces-apps` đặt):

```yaml
    - expression: "!has(variables.spec.nodeName) && !has(variables.spec.schedulerName)"
      messageExpression: "object.kind + '/' + object.metadata.name + ': nodeName/schedulerName không được đặt (bỏ qua scheduler, nodeSelector, taint)'"
    - expression: "variables.spec.?hostUsers.orValue(true)"
      messageExpression: "object.kind + '/' + object.metadata.name + ': hostUsers: false chưa được duyệt cho namespace app'"
```

Lưu ý: DaemonSet controller tự đặt `nodeAffinity` (không phải `nodeName`) nên rule không ảnh hưởng DaemonSet; pod tạo trực
tiếp bởi kubelet (static pod) không đi qua admission. `ephemeralContainers` đi qua subresource `pods/ephemeralcontainers`
(kubectl debug): chặn bằng RBAC (không cấp `pods/ephemeralcontainers` cho group app) thay vì rule trên pod spec.
Cần thêm ca vào `tests/policy-vap/` hoặc bộ test Kyverno tương ứng.

## F2. Salt `checksumSalt` qua SOPS theo env

- Hiện trạng: helmfile của `k8s-deploy` chỉ cho `deploy/<env>/<app>/secrets.yaml` chứa key `secret` và `sops`
  (`helmfile.yaml.gotmpl`, kiểm "chỉ secret.stringData / secret.data"). Không có file values mã hóa theo env.
- Đề xuất: một file `environments/<env>.secrets.yaml` (SOPS, key duy nhất `platform.checksumSalt`) mà helmfile nạp cho
  mọi release universal-app của env, sau `values.yaml` và trước `secrets.yaml` của app; giữ kiểm tra "đã mã hóa" như
  `secrets.yaml`. Áp cho cả `k8s-platform-service` (và `k8s-cluster-infra` nếu `namespaces-infra` bật Secret; hiện không).
- Giá trị: sinh ngẫu nhiên ≥ 32 ký tự cho mỗi env, không dùng chung giữa env; xoay vòng = đổi giá trị.
- **Bật salt gây một lần rollout cho mọi app có `secret.enabled: true`** (annotation `checksum/secret` đổi). Bật ở dev,
  rồi staging, rồi prod; ngoài giờ cao điểm; mỗi lần đổi salt cũng rollout lại.
- Chưa có salt thì `helm install/upgrade` in cảnh báo (NOTES); CI có thể grep cảnh báo này nếu muốn ép buộc.

## F3. Ma trận phiên bản Kubernetes để test

Từ C0.5: mọi env (`environments/*.yaml`, `clusters/*/config.yaml`) là 1.30.0; cluster test `kp-p31-disposable` v1.30.14.
Đề xuất cho `tests/validate.sh` và `scripts/verify-chart.sh`:
- 1.30.0 (sàn thật), 1.31.0 (`trafficDistribution`, `ordinals` GA), 1.33.0 (`resizePolicy`), thêm 1.34.0 khi cluster test lên.
- Giữ 1.25.0 chừng nào `Chart.yaml` còn `kubeVersion: ">=1.25.0-0"`. Nâng sàn lên `>=1.30.0-0` là thay đổi MAJOR
  (`docs/CHART.md`), nên gộp vào 2.0.0.
- `KUBERNETES_VERSION` của bước kubeconform CI hiện 1.30.0: giữ.

## F4. kubeconform có schema CRD trong `tests/validate.sh`

`validate.sh` chạy `kubeconform -ignore-missing-schemas`, nên HTTPRoute và ServiceMonitor chỉ được kiểm ở CI
(`verify-chart.sh --only kubeconform`, cần mạng). Review này đã kiểm bằng bản sao local của 2 schema (datreeio/CRDs-catalog
@ `49729e49…`, cùng commit với CI) trong `.review/chart-1.5/crd-schemas/`. Đề xuất: đưa 2 file đó vào
`charts/universal-app/tests/crd-schemas/` (bị `.helmignore` loại) và bỏ `-ignore-missing-schemas` cho examples, để kiểm
offline luôn đủ.

## F5. HPA: request của sidecar

Kubernetes tính utilization `Resource` trên **mọi** container của pod: sidecar (shared `extraContainers`,
`<workload>.sidecars`) thiếu request cũng làm HPA báo `missing request`. 1.5.0 chỉ kiểm container `app` (đúng phạm vi C2).
Mở rộng sang sidecar là thay đổi chặt hơn nữa: cần chạy lại B5 (hiện examples 09/16/17 có sidecar; cần xem sidecar nào
thiếu request) trước khi làm. Đã thấy: `examples/09` sidecar `metrics-proxy` không có `resources`; `examples/17`
`log-shipper` có request. Chưa quét consumer.

## F6. Label version cho Job/CronJob và workload chính dùng tag riêng

1.5.0 chỉ đổi cho worker (đúng C4). `jobs.<key>.image.tag`, `cronJobs.<key>.image.tag`, `deployment.image.tag` vẫn mang
tag dùng chung. Không có consumer nào dùng (B5); có thể làm cùng cơ chế `universal-app.workerVersion` nếu muốn nhất quán.

## F7. Field pod cần thiết nhưng nay bị chặn

Nếu app thật cần `runtimeClassName` (gVisor/Kata là tăng cường cách ly) hoặc `shareProcessNamespace`, thêm key riêng có
kiểm tra (vd. `runtimeClassName` chỉ nhận giá trị trong danh sách platform duyệt) thay vì mở lại `extraPodSpec`.

## F8. Đường admission còn lại

- CRD có pod template (Argo Rollout, CR của prometheus-operator...) qua `extraObjects`: chart không biết hết các kind này.
  D62 Control A/D đã nêu cho hạ tầng; với namespace app, cần quyết định danh sách CRD được phép (cluster-scoped allowlist
  đã có ở `k8s-deploy/policies/`).
- Container `privileged`/capability trong sidecar raw: chart không chặn, Kyverno `disallow-privileged-pods` + PSA restricted chặn.

## F9. Môi trường làm việc (công cụ của người vận hành)

- Hook `~/.claude/hooks/post-edit-validate.py` parse mọi `*.yaml` bằng `yq`, nên báo lỗi cho **mọi** template Helm (16/16
  template của 1.4.1 cũng fail). Đề xuất: bỏ qua `*/templates/*.yaml` khi thư mục cha có `Chart.yaml` (validate bằng `helm lint`).
- Hook chặn `git init` / `git commit` (kể cả kho riêng với `GIT_DIR` tách biệt), nên commit theo bước không làm được trong
  phiên này; patch theo bước ở `.review/chart-1.5/steps/` (lệnh commit ở REPORT.md §5).
- `tests/validate.sh` không có quyền thực thi; tài liệu đã nói chạy bằng `bash` (đúng).

## F10. Phát hành và đưa lên env

- Chưa publish (đúng yêu cầu). Khi publish: tag `universal-app-v1.5.0` (protected), ECR immutability, Renovate mở MR cho
  `environments/dev.yaml` trước.
- Prod pin 1.3.0: nhảy 1.3.0 → 1.5.0 gộp cả thay đổi của 1.4.0 (README Upgrade notes 1.4.0). Render prod chưa được Claude
  chạy qua helmfile (chính sách); người dùng tự chạy:
  `cd k8s-deploy && APP_CHART=../k8s-platform/charts/universal-app helmfile -e prod template --skip-deps > /tmp/prod-1.5.0.yaml`
  và so với bản render bằng chart 1.3.0.
