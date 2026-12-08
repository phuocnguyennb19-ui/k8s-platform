# Hướng dẫn tự kiểm tra — fix-deploy-2.1 (chart universal-app 2.1.0 đã sửa)

Môi trường test được **để nguyên đang chạy**. Mọi lệnh dưới đây chạy từ
`kubernetes/k8s-platform/.review/fix-deploy-2.1/` và dùng kubeconfig riêng của các cluster kind
(`~/.kube/kp-test-kind.yaml`); `~/.kube/config` của bạn không bị sửa.

```bash
cd ~/Dylan/kubernetes/k8s-platform/.review/fix-deploy-2.1
export KUBECONFIG=~/.kube/kp-test-kind.yaml        # chỉ chứa 2 context kind-kp-test-*
```

## 1. Cluster test

| Cluster | Context | Kubernetes | Node image | kube-system UID | Ingress (host) |
|---|---|---|---|---|---|
| kind kp-test-130 | `kind-kp-test-130` | v1.30.13 | `kindest/node:v1.30.13@sha256:397209b3d947d154f6641f2d0ce8d473732bd91c87d9575ade99049aa33cd648` | `1a3091d9-24d8-4a1b-9598-da9f32837e39` | `http://<app>.localtest.me:18130` |
| kind kp-test-latest | `kind-kp-test-latest` | v1.37.0 | `kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5` | `37be497f-c5be-498d-8a5b-4dae08071dfc` | `http://<app>.localtest.me:18137` |
| kp-p31-disposable (minikube, Calico) | `kp-p31-disposable`, kubeconfig riêng `~/.kube/kp-p31-disposable.yaml` | v1.30.14 | minikube base v0.0.50 | `a8fb5dd3-6db6-4dec-8ab9-dbd01d16b644` | không có ingress controller (A3): dùng port-forward |

Registry OCI local: container `kp-test-registry` (`registry:2.8.3`) tại `127.0.0.1:5001`, chứa
`oci://localhost:5001/charts/universal-app:2.1.0` (gói của chart đã sửa).

Trên mỗi cluster kind chỉ có: ingress-nginx 4.15.1 (namespace `ingress-nginx`, IngressClass `nginx` mặc định, NodePort
30080) và namespace `kp-test` (`pod-security.kubernetes.io/enforce|warn|audit: restricted`). Không Kyverno, không VAP,
không namespace của platform.

Trên kp-p31-disposable có thêm (ngoài minikube trắng). R2 cài namespace `kp-test` và platform-vap; phiên FU (K2,
`FU-REPORT.md` mục 3) cài phần còn lại:
- Namespace `kp-test` (`part-of=k8s-deploy`, PSA restricted v1.30) với 7 release được deploy từ `k3/fixtures/`.
- platform-vap: 5 VAP `kp-*`, binding **`[Deny]`** (bản render dev nguyên văn).
- ingress-nginx 4.15.1 (namespace `ingress-nginx`, values dev + `k2/ingress-nginx-overrides.yaml`), IngressClass `nginx`
  mặc định.
- Kyverno 1.20.0 (chart 3.10.0, namespace `kyverno`), 7 policy `policy/kyverno` (Deny), trong đó `disallow-node-pinning`
  là bản sửa `k3/disallow-node-pinning.admission-fix.yaml`, cùng PolicyException `kyverno/platform-scope-consumer-namespaces`.

Không có platform-rbac. Thử hàng rào bằng
`kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable create --dry-run=server -f k3/negative/<file>`.
Gọi app qua controller:
`kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable -n ingress-nginx port-forward svc/ingress-nginx-controller 18031:80`,
rồi `curl -H 'Host: vanilla-full.localtest.me' http://127.0.0.1:18031/`.
Deploy lại một release trên disposable phải dùng fixture K3:
`cd helmfile && KP_FIXTURES=../k3/fixtures KUBECONFIG=~/.kube/kp-p31-disposable.yaml helmfile -e disposable --kube-context kp-p31-disposable -l name=<app> sync`.

### Đang chạy (namespace `kp-test`)

| Release | Nội dung | kind-kp-test-130 | kind-kp-test-latest | kp-p31-disposable |
|---|---|---|---|---|
| vanilla-min | Deployment, chỉ image podinfo | chạy | chạy | chạy |
| vanilla-full | Deployment (HPA 2–3), Service, Ingress `vanilla-full.localtest.me`, ConfigMap + Secret (asEnv), PVC 64Mi, PDB, NetworkPolicy, spread theo zone | chạy | chạy | chạy |
| sts | StatefulSet 2 pod + PVC `data-sts-0/1` + Service + headless | chạy | chạy | chạy |
| ds | DaemonSet | chạy | chạy | chạy |
| job | Job `job-once` (busybox, đã Complete) | chạy | chạy | chạy |
| cronjob | CronJob `cronjob-tick` (`*/10 * * * *`) | chạy | chạy | chạy |
| worker | Deployment chính + worker `worker-bg` | chạy | chạy | chạy |
| f3-ga | trafficDistribution + resizePolicy + Job successPolicy | **bị chart từ chối** (đúng F3) | chạy | **bị chart từ chối** (đúng F3) |

Trạng thái cuối thực tế (lệnh + output): `REPORT.md` mục 2 và `evidence/final-state.log`.

## 2. Truy cập và kiểm tra nhanh

```bash
# Toàn cảnh
helm --kube-context kind-kp-test-130 -n kp-test list
kubectl --context kind-kp-test-130 -n kp-test get deploy,sts,ds,job,cronjob,pod,pvc,ingress,hpa,pdb,netpol

# App qua Ingress (localtest.me trỏ 127.0.0.1, không cần sửa /etc/hosts)
curl -s http://vanilla-full.localtest.me:18130/           # cluster 1.30
curl -s http://vanilla-full.localtest.me:18137/           # cluster 1.37
curl -s http://vanilla-full.localtest.me:18130/env | jq -r '.[]' | grep -E '^(BIG_NUMBER|PIN|RATIO|CACHE_BYTES)='
#   F1: BIG_NUMBER=10485760, PIN=12345678, CACHE_BYTES=2097152 (không còn dạng 1.048576e+07)

# App không có Ingress: port-forward
kubectl --context kind-kp-test-130 -n kp-test port-forward svc/sts 9898:80        # rồi: curl localhost:9898
kubectl --context kind-kp-test-latest -n kp-test port-forward svc/f3-ga 9899:80

# F3 trên 1.37: field còn trên object live (không bị API server bỏ)
kubectl --context kind-kp-test-latest -n kp-test get svc f3-ga -o jsonpath='{.spec.trafficDistribution}{"\n"}'
kubectl --context kind-kp-test-latest -n kp-test get deploy f3-ga -o jsonpath='{.spec.template.spec.containers[0].resizePolicy}{"\n"}'
kubectl --context kind-kp-test-latest -n kp-test get job f3-ga-indexed -o jsonpath='{.spec.successPolicy}{"\n"}'

# Diff sau sync phải rỗng (exit 0) — qua đúng luồng helmfile
cd helmfile && helmfile -e kind-130 --kube-context kind-kp-test-130 -l name=vanilla-full diff --detailed-exitcode --suppress-secrets; cd ..
```

Deploy/sync một app theo luồng chuẩn (luôn kiểm UID trước khi ghi):

```bash
bash uid-check.sh kind-kp-test-130 && (cd helmfile && helmfile -e kind-130 --kube-context kind-kp-test-130 -l name=<app> sync)
bash uid-check.sh kind-kp-test-latest && (cd helmfile && helmfile -e kind-latest --kube-context kind-kp-test-latest -l name=<app> sync)
```

Chart được lấy từ registry local. Sửa chart rồi muốn deploy bản sửa: `helm package ../../charts/universal-app -d oci &&
helm push oci/universal-app-2.1.0.tgz oci://localhost:5001/charts --plain-http`, rồi xóa cache helmfile nếu cần.

## 3. Kịch bản nên tự thử

Tạo thư mục thử dưới `fixtures/` (helmfile tự sinh release theo tên thư mục) hoặc dùng `helm template` offline.

1. **Đổi giá trị số trong env (F1)**: sửa `fixtures/vanilla-full/values.yaml`, ví dụ `BIG_NUMBER: 99999999` hoặc
   `RATIO: 1234567.5`, rồi sync. Kiểm `curl .../env`. Thử thêm `TOO_BIG: 12345678901234567890` → render fail
   `larger than a values file can carry exactly (2^53); quote it`.
2. **Field F3 trên 1.30**: `bash uid-check.sh kind-kp-test-130 && (cd helmfile && helmfile -e kind-130 --kube-context
   kind-kp-test-130 -l name=f3-ga sync)` → fail `Service f3-ga spec.trafficDistribution: PreferClose needs Kubernetes >=
   1.33.0 ... but the target is v1.30.13`. Offline: `helm template t ../../charts/universal-app --kube-version 1.30.0
   -f fixtures/f3-ga/values.yaml`. Bỏ qua có chủ đích (rủi ro: cluster không bật gate sẽ bỏ field lặng lẽ):
   `--set 'compatibility.allowBeforeGA={trafficDistribution,resizePolicy,successPolicy}'`.
3. **labelSelector trong spread dùng chung (F2)**: thêm vào `fixtures/worker/values.yaml`
   `topologySpreadConstraints[0].labelSelector: {matchLabels: {tier: x}}` → render fail `labelSelector is set in the shared
   topologySpreadConstraints`. Chuyển nó vào `workers.bg.topologySpreadConstraints` → render được, chỉ worker có `tier: x`;
   `kubectl get deploy worker worker-bg -o yaml | grep -A6 topologySpread` cho thấy mỗi workload chọn pod của chính nó.
4. **Uninstall / reinstall**: `bash uid-check.sh kind-kp-test-130 && (cd helmfile && helmfile -e kind-130 --kube-context
   kind-kp-test-130 -l name=sts destroy)` → `kubectl ... get all,pvc -l app.kubernetes.io/instance=sts` chỉ còn
   PVC `data-sts-0/1` (StatefulSet giữ PVC theo mặc định Kubernetes); `vanilla-full` giữ PVC `vanilla-full`
   (`persistence.keep: true`, annotation `helm.sh/resource-policy: keep`). Sync lại: release dùng lại đúng PVC đó.
5. **Values sai để xem thông báo**: `helm template t ../../charts/universal-app` với từng ca:
   `--set-json 'secret={"enabled":true,"data":{"X":123}}' --skip-schema-validation` (secret.data không phải base64);
   `--set deployment.resizePolicy[0].resourceName=cpu --set deployment.resizePolicy[0].restartPolicy=NotRequired
   --kube-version 1.34.0`; `--set 'compatibility.allowBeforeGA[0]=everything'` (schema từ chối id lạ);
   `--set-json 'configMap={"enabled":true,"data":{"A":0.0000001}}'`.

## 4. Dọn dẹp đầy đủ

```bash
kind delete cluster --name kp-test-130 --kubeconfig ~/.kube/kp-test-kind.yaml
kind delete cluster --name kp-test-latest --kubeconfig ~/.kube/kp-test-kind.yaml
rm ~/.kube/kp-test-kind.yaml
docker rm -f kp-test-registry
docker image rm registry:2.8.3 kindest/node:v1.30.13 kindest/node:v1.37.0     # tùy chọn: image đã kéo về
brew uninstall kind                                                              # tùy chọn: phiên này cài kind
rm -rf ~/Library/Caches/helm/repository/*kp-test-oci* 2>/dev/null               # tùy chọn: cache của repo OCI local
```

kp-p31-disposable: gỡ theo thứ tự ngược với lúc cài (policy trước Kyverno, để không còn webhook trỏ vào service đã
mất), hoặc xóa cả cluster (`minikube delete -p kp-p31-disposable`).

```bash
# 1. Policy Kyverno, bản sửa node-pinning và exception (K2/K3)
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete -f ../../policy/kyverno/
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete -f k2/policy-exception-scope.yaml
# 2. Kyverno: release, rồi namespace; kiểm không còn webhook/CRD kyverno
helm --kubeconfig ~/.kube/kp-p31-disposable.yaml --kube-context kp-p31-disposable -n kyverno uninstall kyverno
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete namespace kyverno
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable get validatingwebhookconfigurations,mutatingwebhookconfigurations,crd | grep -i -e kyverno -e wgpolicyk8s
# 3. ingress-nginx: release (gỡ luôn IngressClass nginx, webhook ingress-nginx-admission, ClusterRole), rồi namespace
helm --kubeconfig ~/.kube/kp-p31-disposable.yaml --kube-context kp-p31-disposable -n ingress-nginx uninstall ingress-nginx
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete namespace ingress-nginx
# 4. App test: 7 release + PVC (R2/K3)
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete namespace kp-test
# 5. platform-vap (5 VAP + 5 binding, đang Deny)
kubectl --kubeconfig ~/.kube/kp-p31-disposable.yaml --context kp-p31-disposable delete -f r2/platform-vap-dev.rendered.yaml
# 6. kubeconfig riêng (chứa client cert minikube)
rm ~/.kube/kp-p31-disposable.yaml
```

Chạy các lệnh trên từ thư mục `.review/fix-deploy-2.1/`. Bước 1 dùng các file policy của repo chỉ để xác định tên cần
xóa (`disallow-node-pinning` trên cluster là bản sửa nhưng cùng tên). Repo helm `kyverno` đã có sẵn trong `helm repo list`
trước phiên này, nên không cần gỡ.
