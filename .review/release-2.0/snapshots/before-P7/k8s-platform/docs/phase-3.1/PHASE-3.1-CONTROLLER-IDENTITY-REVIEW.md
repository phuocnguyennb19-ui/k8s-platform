# Phase 3.1 — Review danh tính controller (độc lập với Phase 3)

Nguồn: render `k8s-cluster-infra` dev (AWS, 305 object, chart cert-manager v1.21.3, external-secrets 2.15.0, ingress-nginx 4.15.1,
kube-prometheus-stack 93.2.0) — phân tích **mọi rule có verb ghi hoặc resource `*`** (79 rule), không chỉ resource "nhạy cảm" như
Phase 3. Template nguồn: thư mục chart trong cache helmfile/helm (đường dẫn dưới tương đối với gốc chart). Live cluster chỉ đọc.

**Thiếu sót của Phase 3 được sửa ở đây**: bộ lọc Phase 3 bỏ qua resource workload (`statefulsets`, …) nên **không thấy** đường
prometheus-operator (F-OP-1) — quan trọng nhất trong review này.

## 1. Phát hiện

| ID | Identity | Resource | API group | Verb | resourceNames | Scope | Nguồn | Hệ quả | Remediation |
|---|---|---|---|---|---|---|---|---|---|
| **F-OP-1** | `monitoring/kube-prometheus-stack-operator` | statefulsets | apps | get,list,watch,**create,update,patch,delete** | ALL | cluster (mọi ns; operator không có cờ giới hạn namespace — đã kiểm args live) | kube-prometheus-stack (operator ClusterRole) | Workload **gián tiếp**: ai tạo được CR `Prometheus`/`Alertmanager`/`ThanosRuler`/`PrometheusAgent` sẽ khiến operator tạo StatefulSet. CRD cho phép `serviceAccountName`, `containers`, `initContainers`, `volumes`, `hostNetwork`, `securityContext`, `image` (đã kiểm schema live). `kp-infra-writer` có CRUD `prometheuses`, `alertmanagers` → infra chạy được container tùy ý với SA bất kỳ trong ns hạ tầng, **không qua Control A** (requester là SA operator) | VAP `kp-operator-cr-guard` (map CR → SA + image, cấm `containers`/`initContainers`/`hostNetwork`/`hostPath`); + `prometheusOperator.namespaces` giới hạn operator vào `monitoring`; consumer không có quyền tạo các CR này (kiểm `kp-app-writer`: chỉ `servicemonitors`) |
| F-OP-2 | như trên | configmaps, secrets | core | **create,update,delete** | ALL | cluster | như trên | Secret toàn cluster (bản chất, đã biết) | exception + Control A |
| F-CM-1 | `cert-manager/cert-manager` | pods, services | core | get,list,watch,**create,delete** | ALL | cluster | `templates/rbac.yaml` (ClusterRole `…-controller-challenges`, dòng 183+) | Tạo Pod ở **mọi ns** (HTTP-01 solver) với spec do cert-manager dựng (podTemplate của Issuer cho phép SA của ns đó) | `kp-certmanager-solver-guard` (chỉ Pod nhãn `acme.cert-manager.io/http01-solver`, image `cert-manager-acmesolver`, SA `default`, không hostPath) + `kp-system-namespace-guard` |
| F-CM-2 | `cert-manager/cert-manager-cainjector` | VWC, MWC, apiservices, CRD | admissionregistration, apiregistration, apiextensions | get,list,watch,**update,patch** | ALL | cluster | `templates/cainjector-rbac.yaml:22–31` | Sửa mọi webhook/APIService/CRD (R3/R4). Chỉ 2 object có annotation inject (live). `--help` v1.21.3: inject APIService/CRD "not required if cainjector is only used as cert-manager's internal component" | cờ `--enable-apiservices-injectable=false --enable-customresourcedefinitions-injectable=false` (`cainjector.extraArgs`); `jsonPatches` thu hẹp update/patch về `cert-manager-webhook`; `kp-cabundle-only` |
| F-CM-3 | `cert-manager/cert-manager-webhook` | secrets | core | **create**; get,list,watch,update chỉ `cert-manager-webhook-ca` | ns cert-manager | – | `templates/webhook-rbac.yaml` | phạm vi ns, hợp lý | giữ |
| F-CM-4 | `cert-manager/cert-manager` | signers (`approve`/`sign`), CSR update | cert-manager.io, certificates.k8s.io | approve/sign | `issuers.cert-manager.io/*`, `clusterissuers.cert-manager.io/*` | cluster | `templates/rbac.yaml` | không có signer `kubernetes.io/*` | giữ |
| F-ESO-1 | `external-secrets/external-secrets` | serviceaccounts/token | core | **create** | ALL | cluster | `templates/rbac.yaml:189` | Token cho **mọi SA** trong cluster (gồm SA của `kube-system`) | `kp-system-namespace-guard` (TokenRequest ở `kube-system` + ns hạ tầng + releaseHome) — **không test được bằng kyverno CLI** (subresource); cần runtime |
| F-ESO-2 | như trên | namespaces | core | **update,patch** | ALL | cluster | `templates/rbac.yaml:131–139`, điều kiện `processClusterExternalSecret` (mặc định `true`, `values.yaml:143`) | Đổi nhãn namespace (PSA, owner) | Không dùng ClusterExternalSecret → `processClusterExternalSecret: false` + `crds.createClusterExternalSecret: false` (bỏ hẳn quyền); thêm `kp-namespace-guard` (đã test: NU1 deny) |
| F-ESO-3 | như trên | secrets | core | full | ALL | cluster | `templates/rbac.yaml` | bản chất | exception |
| F-ESO-4 | `external-secrets/external-secrets-cert-controller` | CRD (3 tên), VWC (2 tên), secret (1 tên) | – | update,patch | **có tên** | cluster | `templates/cert-controller-rbac.yaml` | đã hẹp | + `kp-cabundle-only` |
| F-ING-1 | `ingress-nginx/ingress-nginx-admission` (Job hook create/patch) | validatingwebhookconfigurations | admissionregistration | get,**update** (theo render) | ALL | cluster | `templates/admission-webhooks/job-patch/clusterrole.yaml` | Job patch sửa được **mọi** VWC, không chỉ caBundle | `jsonPatches` thu hẹp về `ingress-nginx-admission`; `kp-cabundle-only` |
| F-ING-2 | `ingress-nginx/ingress-nginx` | secrets, configmaps, pods, namespaces | core | list,watch (cluster); get (ns) | ALL | cluster | `templates/clusterrole.yaml` | đọc Secret toàn cluster (TLS) | bản chất; `controller.scope` nếu chỉ phục vụ một số ns |
| F-KPS-1 | `monitoring/kube-prometheus-stack-admission` (Job hook) | VWC, MWC | admissionregistration | get,**update,patch** | ALL | cluster | `templates/prometheus-operator/admission-webhooks/job-patch/clusterrole.yaml:12–20` | như F-ING-1 | `jsonPatches` → `kube-prometheus-stack-admission`; `kp-cabundle-only` |
| F-KPS-2 | `monitoring/kube-prometheus-stack-grafana` | configmaps, secrets | core | get,watch,list | ALL | cluster | grafana subchart | sidecar đọc Secret toàn cluster | `grafana.sidecar.*.searchNamespace` giới hạn |
| F-KPS-3 | node-exporter | – | – | – | – | – | DaemonSet: `hostNetwork`, `hostPID`, hostPath `/`, `/proc`, `/sys` | cần privileged PSA | `monitoring-node` riêng (Control B) |
| F-ENV-1 | `kube-system/default` (minikube) | `*` | `*` | `*` | – | cluster | CRB `minikube-rbac` (minikube tạo, không phải repo) | Pod bất kỳ ở `kube-system` dùng SA `default` = cluster-admin | adapter minikube cảnh báo; `kp-system-namespace-guard` |

Không identity controller nào có: `impersonate`, `escalate`/`bind`, quyền ghi VAP/binding, `nodes/proxy`, `pods/exec`.

## 2. Trả lời câu hỏi bắt buộc

| Câu hỏi | Trả lời (fact) |
|---|---|
| Ai tạo được Pod? | cert-manager controller (mọi ns, trực tiếp); prometheus-operator (StatefulSet mọi ns → Pod); controller hệ thống K8s. CI: không ai trực tiếp; infra qua Deployment/DaemonSet/StatefulSet/Job ở ns hạ tầng; consumer ở ns của mình |
| Ai tạo được token? | ESO controller (mọi SA). Không CI identity nào |
| Ai sửa được webhook? | cainjector (mọi), job admission KPS (mọi), job admission ingress (mọi VWC), ESO cert-controller (2 tên), infra CI (7 tên) |
| Ai sửa được CRD? | cainjector (mọi), ESO cert-controller (3 tên), infra CI (41 tên) |
| ESO lấy được credential của SA không liên quan? | **Có** (F-ESO-1) — cần guard runtime |
| ESO sửa được ranh giới namespace? | **Có** khi `processClusterExternalSecret: true` (mặc định) |
| Job admission chỉ sửa caBundle? | **Không** — RBAC cho update toàn bộ object, mọi tên |
