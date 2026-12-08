# Phase 3 — RBAC matrix (hiện trạng + đích Option C)

Trạng thái: **thiết kế, PENDING APPROVAL**. Không thay đổi cluster/repo nào ngoài tài liệu này.

Nguồn bằng chứng (2026-11-23):
- CI identity: `kubectl auth can-i --list` với impersonation trên `kp-generic-clean` (Phase 2, 162 dòng; tóm tắt dưới).
- Controller: render `helmfile -e dev template` của `k8s-cluster-infra` (AWS dev, 305 object) + `k8s-deploy` dev, phân tích tĩnh
  (rule có resource nhạy cảm; **in đậm** = có verb ghi). Cột Source = nhãn `helm.sh/chart` của Role.
- Cluster (chỉ đọc): ClusterRole theo owner — builtin 65, cert-manager 13, platform-rbac 7, external-secrets 5, kube-prometheus-stack 4,
  ingress-nginx 1, unmanaged 5 (calico ×4, `kubeadm:get-nodes`). ClusterRoleBinding — builtin 46, platform-rbac 11, cert-manager 10,
  kube-prometheus-stack 4, external-secrets 2, ingress-nginx 1, unmanaged 14 (calico ×4, kubeadm ×6, `minikube-rbac`,
  `storage-provisioner`, `kp-test-vault-auth-delegator`). Không có APIService trỏ tới Service.

## 1. CI identities — hiện trạng (Option A + hardening) và đích (Option C)

| Identity | Resource | API group | Scope | Verbs hiện tại | Rủi ro | Đích Option C | Lý do / tác động khi bỏ |
|---|---|---|---|---|---|---|---|
| `kp:k8s-cluster-infra:apply` (ci-infra) | clusterroles | rbac | cluster | create, **escalate** (mọi tên); update/patch/delete/bind 26 tên | **Critical** (R1d, R2) | get/list/watch | Chart không tự sửa RBAC; job bootstrap áp ClusterRole đã review |
| | clusterrolebindings | rbac | cluster | create; update/patch/delete 20 tên | High | get/list/watch | như trên |
| | customresourcedefinitions | apiextensions | cluster | create; update/patch 41 tên | High (R4) | create/update theo tên + VAP `kp-crd-guard` (conversion bất biến, giữ storedVersions) | CRD schema đổi theo chart; conversion chỉ bootstrap |
| | mutating/validatingwebhookconfigurations | admissionregistration | cluster | create; update/patch/delete 2+5 tên | **Critical** (R3) | get/list/watch | Webhook do bootstrap; caBundle do controller (Control D) |
| | namespaces | core | cluster | create/update/patch | High (R5f) | không (namespace hạ tầng do bootstrap tạo) | Nhãn PSA/owner chỉ bootstrap |
| | rolebindings | rbac | mọi ns (VAP giới hạn) | full | Medium | chỉ trong namespace hạ tầng (RoleBinding do bootstrap) | |
| | deployments, statefulsets, daemonsets, jobs, cronjobs | apps, batch | ns hạ tầng | full | **Critical** (R1b, tương đương controller) | giữ, + VAP `kp-workload-identity` (SA/image theo map) | Cần để deploy controller |
| | roles | rbac | ns hạ tầng; kube-system 2 tên | create + **escalate/bind** | High | get/list/watch (Role của chart do bootstrap) | |
| | secrets, configmaps, services, serviceaccounts, PVC | core | ns hạ tầng | full | Medium | giữ; SA chỉ tên trong map | |
| | pods, pods/*, serviceaccounts/token, impersonate, VAP | – | – | **không có** | – | không có | |
| `kp:k8s-cluster-infra:plan` | mọi thứ đọc (trừ Secret ngoài ns hạ tầng + releaseHome) | – | – | get/list/watch | Low | như cũ + get VAP/binding (preflight R7) | |
| `kp:k8s-deploy:apply` (ci-deploy) | deployments/sts/ds/jobs, secrets, SA, roles (không escalate/bind), rolebindings, secretstores | apps, batch, core, rbac, external-secrets.io | ns của repo | full | Medium | giữ + VAP `kp-workload-identity` (SA cùng ns, không tên bảo vệ) | |
| | namespaces | core | cluster | create/update/patch (VAP: nhãn của repo) | Medium (PSA label) | create với nhãn PSA theo env (VAP `kp-namespace-guard`) | |
| | clusterroles | rbac | cluster | bind 2 tên (`kp-app-writer`, `kp-app-reader`) | Low | giữ | RoleBinding deployer trong ns của repo |
| `kp:k8s-deploy:plan` | đọc ns của repo + releaseHome | – | – | get/list/watch | Low | giữ | |
| `kp:k8s-platform-service:apply`/`plan` | giống `k8s-deploy` (render: 0 service ở dev/staging) | – | ns của repo | như deploy | Medium | **không thêm quyền nào** cho tới khi có service thật cần | Không có bằng chứng cần quyền cluster |
| **bootstrap** (admin cluster) | mọi thứ | – | cluster | `cluster-admin` (system:masters / provider admin) | Tier-0 | Group `kp:platform:bootstrap` = `cluster-admin`, không dùng trong pipeline thường | §3 |

## 2. Controller ServiceAccounts (render dev, rule có resource nhạy cảm)

Rủi ro chính (bổ sung so với Phase 2):
- `cert-manager/cert-manager-cainjector`: update/patch **mọi** webhook, APIService, CRD — chỉ cần 2 object (`cert-manager-webhook` VWC+MWC,
  annotation `inject-ca-from-secret`; đã kiểm live). Binary có `--enable-apiservices-injectable=false`, `--enable-customresourcedefinitions-injectable=false`.
- `monitoring/kube-prometheus-stack-admission` (Job hook) và `ingress-nginx/ingress-nginx-admission` (Job hook): get/update **mọi**
  VWC/MWC — chỉ cần webhook của chính chart.
- `cert-manager/cert-manager`: pods create/delete **mọi namespace** (HTTP-01 solver) + Secret toàn cluster.
- `external-secrets/external-secrets`: Secret toàn cluster, `serviceaccounts/token` create **mọi SA**, namespaces update/patch.
- `monitoring/kube-prometheus-stack-operator`: Secret/ConfigMap toàn cluster.

| ServiceAccount | Binding | Role | Scope | API group | Resource | Verbs | resourceNames | Source |
|---|---|---|---|---|---|---|---|---|
| monitoring/kube-prometheus-stack-grafana | kube-prometheus-stack-grafana-clusterrolebinding | kube-prometheus-stack-grafana-clusterrole | cluster | core | configmaps,secrets | get,watch,list | ALL | grafana-14.4.1 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | certificates.k8s.io | certificatesigningrequests | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | core | configmaps | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | coordination.k8s.io | leases | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | admissionregistration.k8s.io | mutatingwebhookconfigurations | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | core | namespaces | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | core | pods | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | core | secrets | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | cluster | admissionregistration.k8s.io | validatingwebhookconfigurations | list,watch | ALL | kube-state-metrics-9.0.0 |
| monitoring/kube-prometheus-stack-operator | kube-prometheus-stack-operator | kube-prometheus-stack-operator | cluster | core | configmaps,secrets | **get,list,watch,create,update,delete** | ALL | kube-prometheus-stack |
| monitoring/kube-prometheus-stack-operator | kube-prometheus-stack-operator | kube-prometheus-stack-operator | cluster | core | pods | list | ALL | kube-prometheus-stack |
| monitoring/kube-prometheus-stack-operator | kube-prometheus-stack-operator | kube-prometheus-stack-operator | cluster | core | namespaces | get,list,watch | ALL | kube-prometheus-stack |
| monitoring/kube-prometheus-stack-prometheus | kube-prometheus-stack-prometheus | kube-prometheus-stack-prometheus | cluster | core | pods | get,list,watch | ALL | kube-prometheus-stack |
| monitoring/kube-prometheus-stack-admission | kube-prometheus-stack-admission | kube-prometheus-stack-admission | cluster | admissionregistration.k8s.io | validatingwebhookconfigurations,mutatingwebhookconfigurations | **get,update,patch** | ALL | kube-prometheus-stack |
| monitoring/kube-prometheus-stack-admission | kube-prometheus-stack-admission | kube-prometheus-stack-admission | ns:monitoring | core | secrets | **get,create** | ALL | kube-prometheus-stack |
| monitoring/kube-prometheus-stack-admission | kube-prometheus-stack-admission | kube-prometheus-stack-admission | ns:monitoring | core | secrets | **delete** | kube-prometheus-stack-admission | kube-prometheus-stack |
| cert-manager/cert-manager-cainjector | cert-manager-cainjector | cert-manager-cainjector | cluster | core | secrets | get,list,watch | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager-cainjector | cert-manager-cainjector | cert-manager-cainjector | cluster | admissionregistration.k8s.io | validatingwebhookconfigurations,mutatingwebhookconfigurations | **get,list,watch,update,patch** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager-cainjector | cert-manager-cainjector | cert-manager-cainjector | cluster | apiregistration.k8s.io | apiservices | **get,list,watch,update,patch** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager-cainjector | cert-manager-cainjector | cert-manager-cainjector | cluster | apiextensions.k8s.io | customresourcedefinitions | **get,list,watch,update,patch** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-issuers | cert-manager-controller-issuers | cluster | core | secrets | **get,list,watch,create,update,delete** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-clusterissuers | cert-manager-controller-clusterissuers | cluster | core | secrets | **get,list,watch,create,update,delete** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-certificates | cert-manager-controller-certificates | cluster | core | secrets | **get,list,watch,create,update,delete,patch** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-orders | cert-manager-controller-orders | cluster | core | secrets | get,list,watch | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-challenges | cert-manager-controller-challenges | cluster | core | secrets | get,list,watch | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-challenges | cert-manager-controller-challenges | cluster | core | pods | **get,list,watch,create,delete** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-challenges | cert-manager-controller-challenges | cluster | core | secrets | get,list,watch | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-approve:cert-manager-io | cert-manager-controller-approve:cert-manager-io | cluster | cert-manager.io | signers | **approve** | issuers.cert-manager.io/*,clusterissuers.cert-manager.io/* | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-certificatesigningrequests | cert-manager-controller-certificatesigningrequests | cluster | certificates.k8s.io | certificatesigningrequests | **get,list,watch,update** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-certificatesigningrequests | cert-manager-controller-certificatesigningrequests | cluster | certificates.k8s.io | certificatesigningrequests/status | **update,patch** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-certificatesigningrequests | cert-manager-controller-certificatesigningrequests | cluster | certificates.k8s.io | signers | **sign** | issuers.cert-manager.io/*,clusterissuers.cert-manager.io/* | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager-controller-certificatesigningrequests | cert-manager-controller-certificatesigningrequests | cluster | authorization.k8s.io | subjectaccessreviews | **create** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager-webhook | cert-manager-webhook:subjectaccessreviews | cert-manager-webhook:subjectaccessreviews | cluster | authorization.k8s.io | subjectaccessreviews | **create** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager-cainjector | cert-manager-cainjector:leaderelection | cert-manager-cainjector:leaderelection | ns:kube-system | coordination.k8s.io | leases | **get,update,patch** | cert-manager-cainjector-leader-election,cert-manager-cainjector-leader-election-core | cert-manager-v1.21.3 |
| cert-manager/cert-manager-cainjector | cert-manager-cainjector:leaderelection | cert-manager-cainjector:leaderelection | ns:kube-system | coordination.k8s.io | leases | **create** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager:leaderelection | cert-manager:leaderelection | ns:kube-system | coordination.k8s.io | leases | **get,update,patch** | cert-manager-controller | cert-manager-v1.21.3 |
| cert-manager/cert-manager | cert-manager:leaderelection | cert-manager:leaderelection | ns:kube-system | coordination.k8s.io | leases | **create** | ALL | cert-manager-v1.21.3 |
| cert-manager/cert-manager-webhook | cert-manager-webhook:dynamic-serving | cert-manager-webhook:dynamic-serving | ns:cert-manager | core | secrets | **get,list,watch,update** | cert-manager-webhook-ca | cert-manager-v1.21.3 |
| cert-manager/cert-manager-webhook | cert-manager-webhook:dynamic-serving | cert-manager-webhook:dynamic-serving | ns:cert-manager | core | secrets | **create** | ALL | cert-manager-v1.21.3 |
| external-dns/external-dns | external-dns-viewer | external-dns | cluster | core | pods | get,watch,list | ALL | external-dns-1.23.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | apiextensions.k8s.io | customresourcedefinitions | get,list,watch | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | apiextensions.k8s.io | customresourcedefinitions | **update,patch** | externalsecrets.external-secrets.io,secretstores.external-secrets.io,clustersecretstores.external-secrets.io | external-secrets-2.15.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | admissionregistration.k8s.io | validatingwebhookconfigurations | list,watch,get | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | admissionregistration.k8s.io | validatingwebhookconfigurations | **update,patch** | secretstore-validate,externalsecret-validate | external-secrets-2.15.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | core | secrets | get,list,watch | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | core | secrets | **update,patch** | external-secrets-webhook | external-secrets-2.15.0 |
| external-secrets/external-secrets-cert-controller | external-secrets-cert-controller | external-secrets-cert-controller | cluster | coordination.k8s.io | leases | **get,create,update,patch** | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-controller | external-secrets-controller | cluster | core | namespaces | get,list,watch | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-controller | external-secrets-controller | cluster | core | namespaces | **update,patch** | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-controller | external-secrets-controller | cluster | core | configmaps | get,list,watch | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-controller | external-secrets-controller | cluster | core | secrets | **get,list,watch,create,update,delete,patch** | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-controller | external-secrets-controller | cluster | core | serviceaccounts/token | **create** | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-leaderelection | external-secrets-leaderelection | ns:external-secrets | core | configmaps | **get,update,patch** | external-secrets-controller | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-leaderelection | external-secrets-leaderelection | ns:external-secrets | core | configmaps | **create** | ALL | external-secrets-2.15.0 |
| external-secrets/external-secrets | external-secrets-leaderelection | external-secrets-leaderelection | ns:external-secrets | coordination.k8s.io | leases | **get,create,update,patch** | ALL | external-secrets-2.15.0 |
| ingress-nginx/ingress-nginx | ingress-nginx | ingress-nginx | cluster | core | configmaps,pods,secrets,namespaces | list,watch | ALL | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx | ingress-nginx | ingress-nginx | cluster | coordination.k8s.io | leases | list,watch | ALL | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx | ingress-nginx | ingress-nginx | ns:ingress-nginx | core | namespaces | get | ALL | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx | ingress-nginx | ingress-nginx | ns:ingress-nginx | core | configmaps,pods,secrets | get,list,watch | ALL | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx | ingress-nginx | ingress-nginx | ns:ingress-nginx | coordination.k8s.io | leases | **get,update** | ingress-nginx-leader | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx | ingress-nginx | ingress-nginx | ns:ingress-nginx | coordination.k8s.io | leases | **create** | ALL | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx-admission | ingress-nginx-admission | ingress-nginx-admission | cluster | admissionregistration.k8s.io | validatingwebhookconfigurations | **get,update** | ALL | ingress-nginx-4.15.1 |
| ingress-nginx/ingress-nginx-admission | ingress-nginx-admission | ingress-nginx-admission | ns:ingress-nginx | core | secrets | **get,create** | ALL | ingress-nginx-4.15.1 |


### Workload → ServiceAccount → image (dùng làm map cho Control A; PSA level = phân loại tĩnh)

| Namespace | Kind/Name | ServiceAccount | Image(s) | PSA satisfied | Violations vs next level | Source |
|---|---|---|---|---|---|---|
| monitoring | DaemonSet/kube-prometheus-stack-prometheus-node-exporter | kube-prometheus-stack-prometheus-node-exporter | quay.io/prometheus/node-exporter:v1.12.1-distroless | privileged | hostNetwork, hostPID, hostPath:/, hostPath:/proc, hostPath:/sys | prometheus-node-exporter-5.1.0 |
| monitoring | Deployment/kube-prometheus-stack-grafana | kube-prometheus-stack-grafana | docker.io/grafana/grafana:13.3.1-distroless<br>quay.io/kiwigrid/k8s-sidecar:2.14.3 | restricted |  | grafana-14.4.1 |
| monitoring | Deployment/kube-prometheus-stack-kube-state-metrics | kube-prometheus-stack-kube-state-metrics | registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.20.0 | restricted |  | kube-state-metrics-9.0.0 |
| monitoring | Deployment/kube-prometheus-stack-operator | kube-prometheus-stack-operator | quay.io/prometheus-operator/prometheus-operator:v0.95.2 | restricted |  | kube-prometheus-stack |
| monitoring | Pod/kube-prometheus-stack-grafana-test | kube-prometheus-stack-grafana-test | docker.io/bats/bats:1.14.0 | restricted |  | grafana-14.4.1 |
| monitoring | Job/kube-prometheus-stack-admission-create | kube-prometheus-stack-admission | ghcr.io/jkroepke/kube-webhook-certgen:1.11.1 | restricted |  | kube-prometheus-stack |
| monitoring | Job/kube-prometheus-stack-admission-patch | kube-prometheus-stack-admission | ghcr.io/jkroepke/kube-webhook-certgen:1.11.1 | restricted |  | kube-prometheus-stack |
| cert-manager | Deployment/cert-manager-cainjector | cert-manager-cainjector | quay.io/jetstack/cert-manager-cainjector:v1.21.3 | restricted |  | cert-manager-v1.21.3 |
| cert-manager | Deployment/cert-manager | cert-manager | quay.io/jetstack/cert-manager-controller:v1.21.3 | restricted |  | cert-manager-v1.21.3 |
| cert-manager | Deployment/cert-manager-webhook | cert-manager-webhook | quay.io/jetstack/cert-manager-webhook:v1.21.3 | restricted |  | cert-manager-v1.21.3 |
| cert-manager | Job/cert-manager-startupapicheck | cert-manager-startupapicheck | quay.io/jetstack/cert-manager-startupapicheck:v1.21.3 | restricted |  | cert-manager-v1.21.3 |
| external-dns | Deployment/external-dns | external-dns | registry.k8s.io/external-dns/external-dns:v0.23.0 | restricted |  | external-dns-1.23.0 |
| external-secrets | Deployment/external-secrets-cert-controller | external-secrets-cert-controller | ghcr.io/external-secrets/external-secrets:v2.15.0 | restricted |  | external-secrets-2.15.0 |
| external-secrets | Deployment/external-secrets | external-secrets | ghcr.io/external-secrets/external-secrets:v2.15.0 | restricted |  | external-secrets-2.15.0 |
| external-secrets | Deployment/external-secrets-webhook | external-secrets-webhook | ghcr.io/external-secrets/external-secrets:v2.15.0 | restricted |  | external-secrets-2.15.0 |
| ingress-nginx | Deployment/ingress-nginx-controller | ingress-nginx | registry.k8s.io/ingress-nginx/controller:v1.15.1 | restricted |  | ingress-nginx-4.15.1 |
| ingress-nginx | Job/ingress-nginx-admission-create | ingress-nginx-admission | registry.k8s.io/ingress-nginx/kube-webhook-certgen:v1.6.9 | restricted |  | ingress-nginx-4.15.1 |
| ingress-nginx | Job/ingress-nginx-admission-patch | ingress-nginx-admission | registry.k8s.io/ingress-nginx/kube-webhook-certgen:v1.6.9 | restricted |  | ingress-nginx-4.15.1 |
| grafana | Deployment/grafana | grafana | docker.io/grafana/grafana:12.0.0 | restricted |  | universal-app-1.3.0 |
| orders | Deployment/orders-api | orders-api | CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com/team-orders/orders-api:1.4.2 | restricted |  | universal-app-1.3.0 |
| orders | Job/orders-api-migrate | default | CHANGEME-aws-account-id.dkr.ecr.ap-southeast-1.amazonaws.com/team-orders/orders-api:1.4.2 | restricted |  | universal-app-1.3.0 |

## 3. Bootstrap identity — bảo vệ và giới hạn

Tách danh tính thôi chưa đủ; bootstrap có quyền cao nhất nên cần:

| Kiểm soát | Thiết kế |
|---|---|
| Danh tính | Group `kp:platform:bootstrap` ánh xạ qua provider (EKS access entry, AKS Entra group, GKE Google group, kubeadm client cert offline). Không có token dài hạn trong CI |
| Khi dùng | Chỉ: cài cluster, đổi RBAC/VAP/PSA/webhook/CRD-conversion, khôi phục. Job CI riêng `bootstrap:<env>` (protected environment, 2 người duyệt) hoặc chạy tay có biên bản |
| Phiên | Credential ngắn hạn (OIDC ≤ 1h), MFA với người |
| Audit | API audit log bật mức `RequestResponse` cho group bootstrap và cho mọi ghi vào RBAC/admissionregistration/apiextensions; giữ ngoài cluster |
| Khôi phục độc lập | Bootstrap không bị VAP `kp-*` khớp (matchConditions chỉ khớp group CI) → luôn sửa được policy hỏng. Break-glass: admin của provider (không phải group trong repo) |
| Giới hạn | Không có binding bootstrap trong repo ngoài group; không impersonate trong pipeline thường; mọi thay đổi bootstrap đi qua PR + render + diff |

## 4. Ma trận đích cho controller (đề xuất, PENDING)

| SA | Quyền giữ | Thu hẹp | Cơ chế | Tác động / test cần |
|---|---|---|---|---|
| cert-manager-cainjector | get/list/watch webhook | update/patch chỉ `cert-manager-webhook` (VWC, MWC); bỏ APIService + CRD write; cờ `--enable-apiservices-injectable=false`, `--enable-customresourcedefinitions-injectable=false` | `release.yaml` `jsonPatches` (ClusterRole) + `values: cainjector.extraArgs` | Webhook cert-manager vẫn nhận caBundle (T-D1) |
| kube-prometheus-stack-admission | get/update | chỉ `kube-prometheus-stack-admission` | `jsonPatches` | Job patch caBundle vẫn chạy (T-D2) |
| ingress-nginx-admission | get/update | chỉ `ingress-nginx-admission` | `jsonPatches` | Job patch vẫn chạy (T-D3) |
| external-secrets-cert-controller | đã giới hạn tên | + VAP caBundle-only | VAP | |
| external-secrets | Secret toàn cluster (bản chất) | token: VAP cấm TokenRequest ở `kube-system` + namespace hạ tầng; namespaces update: VAP `kp-namespace-guard` cấm đổi nhãn PSA/owner | VAP | ESO sync bình thường (Test A) |
| cert-manager | Secret toàn cluster (bản chất) | pods create: VAP `kp-system-namespace-guard` cấm tạo Pod ở `kube-system` (trừ SA hệ thống) | VAP | Issuer HTTP-01 ở ns app vẫn chạy |
| kube-prometheus-stack-operator | Secret/ConfigMap toàn cluster (bản chất) | – | chấp nhận, ghi exception | |
