# Phase 3 — Remediation R1–R5 và đường cainjector

Trạng thái: **thiết kế, PENDING APPROVAL**. Các manifest dưới đây là bản nháp: **chưa compile CEL trên API server, chưa apply**.
Mọi kết luận "đóng" chỉ có hiệu lực sau khi bộ test `PHASE-3-TEST-PLAN.md` chạy trên môi trường được duyệt.

## 1. Ma trận

| ID | Phát hiện (Phase 2, runtime dry-run) | Nguyên nhân gốc | Control đề xuất | Kết quả mong đợi | Bằng chứng cần |
|---|---|---|---|---|---|
| R1 | Infra thêm `pods/daemonsets create` vào ClusterRole allowlist (R1d); Deployment chạy bằng SA controller (R1b) | `escalate` + VAP denylist; quyền workload không ràng SA | **C (pre-provision)**: bỏ ghi ClusterRole/CRB khỏi infra. **Control A**: VAP `kp-workload-identity` | R1d: RBAC deny; R1b: VAP deny với SA/tên/image ngoài map | T-R1-1…6 |
| R2 | `aggregationRule` / nhãn `aggregate-to-*` vào role allowlist | như trên + VAP không kiểm metadata/aggregation | C (bỏ ghi ClusterRole) + VAP `kp-rbac-content` (cấm `aggregationRule`, nhãn `rbac.authorization.k8s.io/aggregate-to-*`) cho mọi identity trừ bootstrap | RBAC deny (routine); VAP deny (nhóm rbac/bootstrap job) | T-R2-1…4 |
| R3 | Infra đổi rule MWC allowlist; SA cainjector (và SA job admission KPS/ingress) sửa **mọi** webhook | infra có update webhook theo tên; controller có update không giới hạn tên | C (webhook do bootstrap) + **Control D**: thu hẹp RBAC controller theo tên + VAP `kp-cabundle-only` | Infra RBAC deny; controller chỉ đổi được `caBundle` của webhook của chính nó | T-R3-1…5 |
| R4 | Infra trỏ conversion CRD sang Service tùy ý; cainjector cũng làm được | infra update CRD theo tên; cainjector update mọi CRD | VAP `kp-crd-guard` (conversion bất biến với mọi identity trừ bootstrap) + cainjector bỏ CRD write | Deny cả hai | T-R4-1…4 |
| R5 | `monitoring` privileged; DaemonSet hostPID; namespace mới tự đặt PSA privileged | PSA theo namespace, cả namespace privileged vì node-exporter; namespace do pipeline tạo, VAP chỉ kiểm nhãn owner | **Control B** + **Control C**: tách `monitoring-node`; namespace hạ tầng do bootstrap tạo; VAP `kp-namespace-guard`, `kp-pod-security-infra` | Deny; chỉ DaemonSet node-exporter dùng host namespace | T-R5-1…6 |
| R6 (mới) | SA controller có quyền bàn đạp: cert-manager tạo Pod mọi ns; ESO tạo token mọi SA + sửa nhãn namespace | Chart upstream | VAP `kp-system-namespace-guard` (Pod/token ở `kube-system`), `kp-namespace-guard` (nhãn) | Deny | T-R6-1…3 |

## 2. Control A — giới hạn ServiceAccount của workload (bắt buộc)

Phạm vi API: `pods`, `replicationcontrollers` (core), `deployments`, `statefulsets`, `daemonsets`, `replicasets` (apps),
`jobs`, `cronjobs` (batch); CREATE + UPDATE (patch đi qua UPDATE). Pod do controller tạo (ReplicaSet/Job controller) không khớp vì
requester là SA hệ thống — template đã bị kiểm ở tầng workload.

Map được render từ `k8s-cluster-infra/rbac/<env>.yaml` (key mới `workloadIdentities`, nguồn: bảng workload trong RBAC matrix):

```yaml
# k8s-cluster-infra/rbac/<env>.yaml (ĐỀ XUẤT)
workloadIdentities:            # <namespace>/<Kind>/<name>: {sa, images: [repo prefix, digest khuyến nghị]}
  monitoring/Deployment/kube-prometheus-stack-operator: {sa: kube-prometheus-stack-operator, images: [quay.io/prometheus-operator/prometheus-operator]}
  monitoring/Job/kube-prometheus-stack-admission-create: {sa: kube-prometheus-stack-admission, images: [ghcr.io/jkroepke/kube-webhook-certgen]}
  cert-manager/Deployment/cert-manager-cainjector: {sa: cert-manager-cainjector, images: [quay.io/jetstack/cert-manager-cainjector]}
  external-secrets/Deployment/external-secrets: {sa: external-secrets, images: [ghcr.io/external-secrets/external-secrets]}
  monitoring-node/DaemonSet/kube-prometheus-stack-prometheus-node-exporter: {sa: kube-prometheus-stack-prometheus-node-exporter, images: [quay.io/prometheus/node-exporter]}
  # … mỗi workload trong bảng (18 workload hạ tầng dev)
```

```yaml
# Bản nháp VAP (bootstrap-owned, platform-rbac)
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata: {name: kp-workload-identity}
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - {apiGroups: [""], apiVersions: [v1], operations: [CREATE, UPDATE], resources: [pods, replicationcontrollers]}
      - {apiGroups: [apps], apiVersions: [v1], operations: [CREATE, UPDATE], resources: [deployments, statefulsets, daemonsets, replicasets]}
      - {apiGroups: [batch], apiVersions: [v1], operations: [CREATE, UPDATE], resources: [jobs, cronjobs]}
  matchConditions:
    - name: routine-ci       # mọi group CI kp:<repo>:apply (và :rbac nếu có); bootstrap/controller không khớp
      expression: "request.userInfo.groups.exists(g, g.startsWith('kp:') && (g.endsWith(':apply') || g.endsWith(':rbac')))"
  variables:
    - name: tpl
      expression: "object.kind == 'Pod' ? object.spec : (object.kind == 'CronJob' ? object.spec.jobTemplate.spec.template.spec : object.spec.template.spec)"
    - name: sa                # bỏ trống = 'default'
      expression: "has(variables.tpl.serviceAccountName) && variables.tpl.serviceAccountName != '' ? variables.tpl.serviceAccountName : 'default'"
    - name: key
      expression: "request.namespace + '/' + object.kind + '/' + object.metadata.name"
    - name: map               # render từ workloadIdentities
      expression: "{'monitoring/Deployment/kube-prometheus-stack-operator': {'sa': 'kube-prometheus-stack-operator', 'images': ['quay.io/prometheus-operator/prometheus-operator']}}"
    - name: protected         # mọi SA được nhắc trong map (theo namespace) + 'default' của namespace hạ tầng
      expression: "variables.map.map(k, k.split('/')[0] + '/' + variables.map[k].sa)"
    - name: images
      expression: "variables.tpl.containers.map(c, c.image) + (has(variables.tpl.initContainers) ? variables.tpl.initContainers.map(c, c.image) : [])"
  validations:
    - expression: "variables.key in variables.map ? variables.sa == variables.map[variables.key].sa : !((request.namespace + '/' + variables.sa) in variables.protected)"
      messageExpression: "'workload ' + variables.key + ' may not run as ServiceAccount ' + variables.sa"
    - expression: "!(variables.key in variables.map) || variables.images.all(i, variables.map[variables.key].images.exists(p, i.startsWith(p + ':') || i.startsWith(p + '@')))"
      message: "workload image must come from the approved repository for this workload"
    - expression: "variables.key in variables.map || !(request.namespace in ['cert-manager','external-secrets','ingress-nginx','monitoring','monitoring-node','external-dns'])"
      message: "only mapped workloads may be created in infrastructure namespaces"
```

Điểm thiết kế:
- Ràng **tên workload + kind + namespace → SA + image**, không chỉ danh sách SA: Deployment mới tên khác không dùng được SA controller,
  Deployment controller bị sửa image cũng bị chặn.
- `serviceAccountName` bỏ trống → `default`; namespace hạ tầng: `default` cũng bị coi là tên bảo vệ (dòng 3 cấm workload ngoài map).
- Consumer: SA luôn cùng namespace (Kubernetes không cho tham chiếu SA ns khác); namespace consumer không chứa SA controller; dòng 1 vẫn
  chạy cho consumer (map không có key consumer ⇒ chỉ cấm tên bảo vệ).
- Rủi ro còn lại: image hợp lệ nhưng `command`/`args` bị đổi. Giảm: image distroless (ESO, cert-manager, operator không có shell);
  ghim digest trong map; cân nhắc so khớp `command`/`args` với bản render (nặng, để sau).
- Nhạy cảm vận hành: nâng version chart đổi tên workload/image → phải cập nhật map trong cùng PR (CI `validate-repo` kiểm render ⊆ map).

## 3. Control B — Pod Security

| Namespace | Hiện tại | Đích | Lý do | Kiểm tra tương thích (tĩnh, render dev) |
|---|---|---|---|---|
| `monitoring` | privileged | **restricted** | Grafana, KSM, operator, Prometheus, Alertmanager, Job admission: restricted (phân tích tĩnh) | cần runtime |
| `monitoring-node` (mới, chỉ node-exporter) | – | privileged + VAP `kp-pod-security-infra` chỉ cho DaemonSet node-exporter: `hostNetwork`, `hostPID`, hostPath read-only `/proc`, `/sys`, `/` | `prometheus-node-exporter.namespaceOverride` (chart 93.2.0 có); cân nhắc `hostRootFsMount.enabled: false` để bỏ `/` | cần runtime |
| `cert-manager`, `external-secrets`, `external-dns` | baseline | **restricted** | mọi pod restricted (tĩnh) | cần runtime |
| `ingress-nginx` | baseline | **restricted** (nếu runtime xác nhận) — nếu controller cần ghi FS/thêm quyền thì giữ baseline + exception ghi rõ | tĩnh: restricted (`NET_BIND_SERVICE` được phép ở restricted) | cần runtime |
| consumer (dev/staging) | `""` (không nhãn = privileged mặc định) | tối thiểu **baseline** enforce, restricted audit/warn; prod restricted | VAP `kp-pod-security` đã chặn host access nhưng PSA là lớp thứ hai | app hiện tại: restricted (tĩnh) |
| `kube-system`, `default`, `kube-public`, `kube-node-lease` | không nhãn | không đổi nhãn (hệ thống); bảo vệ bằng `kp-system-namespace-guard` | | |
| Mặc định toàn cluster | privileged (không có AdmissionConfiguration) | self-managed: `AdmissionConfiguration` PodSecurity `defaults: enforce=baseline`, exempt `kube-system` (adapter); managed: không cấu hình được → VAP `kp-namespace-guard` bắt buộc nhãn | xem Provider compatibility | |

Nhãn PSA chỉ bootstrap được ghi: VAP `kp-namespace-guard` (mọi identity trừ bootstrap/system) cấm đổi nhãn `pod-security.kubernetes.io/*`
và `app.kubernetes.io/part-of`; namespace consumer mới phải mang `enforce` ∈ {baseline, restricted} theo env.

## 4. Control C — quản trị namespace

| Loại | Ai tạo / sửa / xóa | Tên hợp lệ | Nhãn | Ghi chú |
|---|---|---|---|---|
| releaseHome | bootstrap | 3 tên cố định | `part-of=platform-bootstrap`, restricted | như hiện tại |
| Hạ tầng (`cert-manager`, …, `monitoring-node`) | **bootstrap** (chuyển từ `namespaces-infra`) | danh sách `namespaces/<env>.yaml` | owner + PSA theo bảng §3 | infra CI mất `namespaces create/update` |
| Consumer | CI của repo (create), xóa: chỉ bootstrap/người | VAP: không trùng danh sách hạ tầng/hệ thống/releaseHome (đang chỉ kiểm lúc parse Helmfile) | owner = repo; PSA ∈ {baseline, restricted} | `keep` trên Namespace giữ như cũ |
| Xóa namespace | không pipeline nào (RBAC không có `delete namespaces`) | | | xóa = mất mọi resource; T6, theo runbook |

## 5. Control D — bảo vệ resource cấp cluster

| Resource | Routine CI (đích) | Controller | Bootstrap | VAP |
|---|---|---|---|---|
| ClusterRole / ClusterRoleBinding | đọc | – | ghi | `kp-rbac-content` (áp cả cho nhóm rbac): cấm `*`, escalate/bind/impersonate, `aggregationRule`, nhãn aggregate, quyền nguy hiểm (đã có) |
| VWC / MWC | đọc | caBundle của webhook của chính nó | ghi | `kp-cabundle-only` |
| APIService | đọc | không ai (cainjector bỏ quyền) | ghi | – |
| CRD | create/update theo tên (schema) | ESO cert-controller: caBundle 3 CRD | ghi + conversion | `kp-crd-guard` |
| VAP / binding | không | không | ghi | RBAC (chỉ admin) |

`kp-cabundle-only` (bản nháp, khớp `request.userInfo.username` ∈ SA cainjector / ESO cert-controller / KPS admission / ingress admission):

```yaml
validations:
  - expression: >-
      object.webhooks.size() == oldObject.webhooks.size() &&
      object.webhooks.all(w, oldObject.webhooks.exists(o, o.name == w.name &&
        o.rules == w.rules && o.failurePolicy == w.failurePolicy && o.sideEffects == w.sideEffects &&
        o.matchPolicy == w.matchPolicy && o.namespaceSelector == w.namespaceSelector && o.objectSelector == w.objectSelector &&
        (has(o.clientConfig.service) ? (has(w.clientConfig.service) && o.clientConfig.service == w.clientConfig.service) : !has(w.clientConfig.service)) &&
        !has(w.clientConfig.url) && (has(o.matchConditions) == has(w.matchConditions)) && (!has(o.matchConditions) || o.matchConditions == w.matchConditions)))
    message: "controllers may only change clientConfig.caBundle of their own webhooks"
```

`kp-crd-guard` (mọi identity trừ bootstrap, UPDATE CRD):
`(has(oldObject.spec.conversion) ? oldObject.spec.conversion.strategy : 'None') == (has(object.spec.conversion) ? object.spec.conversion.strategy : 'None') && (!has(object.spec.conversion.webhook) || object.spec.conversion.webhook.clientConfig.service == oldObject.spec.conversion.webhook.clientConfig.service)`
và `oldObject.status.storedVersions.all(v, object.spec.versions.exists(x, x.name == v))`; cho phép ESO cert-controller đổi `caBundle`.

**cainjector** — nhu cầu tối thiểu (fact): chỉ 2 object mang annotation inject (`cert-manager-webhook` VWC/MWC). Đề xuất: cờ
`--enable-apiservices-injectable=false --enable-customresourcedefinitions-injectable=false` (`cainjector.extraArgs`) + `jsonPatches`
ClusterRole `cert-manager-cainjector`: update/patch chỉ `resourceNames: [cert-manager-webhook]` cho 2 kind webhook; bỏ rule APIService/CRD
write (list/watch giữ) + `kp-cabundle-only`. **R3/R4 chỉ được coi là đóng sau T-R3-4, T-R4-3 và T-D1** (webhook cert-manager vẫn chạy).

`kp-system-namespace-guard`: CREATE `pods`, `serviceaccounts/token` (subresource) ở `kube-system` (và namespace hạ tầng cho token) bị từ chối
nếu requester không thuộc `system:serviceaccounts:kube-system`, `system:nodes`, `system:masters`, bootstrap. Phải kiểm DaemonSet hệ thống
(calico, kube-proxy) vẫn tạo được pod (requester = SA controller-manager) — T-R6-1.

## 6. Mỗi khuyến nghị

| # | Hiện trạng | Đề xuất | Repo / file | Tương thích | Test | Rollback | Duyệt |
|---|---|---|---|---|---|---|---|
| 1 | infra ghi ClusterRole/CRB/webhook | chuyển sang bootstrap (Option C) | `k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl` (bỏ rule ghi khỏi `kp-infra-cluster`), release mới `platform-rbac-controllers` (tier bootstrap) chứa RBAC của chart | Chart phải render RBAC tách được (`rbac.create: false` + bootstrap áp bản render) | T-R1, T-R2, toàn bộ release hạ tầng | `helm rollback platform-rbac` | PENDING |
| 2 | không ràng SA | `kp-workload-identity` + `workloadIdentities` | `platform-rbac.yaml.gotmpl`, `rbac/<env>.yaml`, `validate-repo.sh` (render ⊆ map) | nâng chart cần cập nhật map | T-R1 | xóa binding (bootstrap) | PENDING |
| 3 | monitoring privileged | `monitoring-node` + restricted | `namespaces/<env>.yaml`, `kube-prometheus-stack/values.yaml` (`prometheus-node-exporter.namespaceOverride`) | node-exporter đổi namespace (ServiceMonitor đi theo) | T-R5 | đổi lại values | PENDING |
| 4 | namespace do pipeline | bootstrap tạo ns hạ tầng; `kp-namespace-guard` | `helmfile.yaml.gotmpl` (`namespaces-infra` → tier bootstrap), `platform-rbac.yaml.gotmpl` | | T-R5 | | PENDING |
| 5 | controller sửa mọi webhook/CRD | jsonPatches + cờ cainjector + `kp-cabundle-only`, `kp-crd-guard` | `clusters/<env>/infra/{cert-manager,kube-prometheus-stack,ingress-nginx}/release.yaml` (`jsonPatches`), `values.yaml` | đổi render AWS (cần duyệt) | T-R3, T-R4, T-D1..3 | bỏ patch | PENDING |
| 6 | Pod/token ở kube-system | `kp-system-namespace-guard` | `platform-rbac.yaml.gotmpl` | DaemonSet hệ thống | T-R6 | xóa binding | PENDING |
| 7 | minikube `minikube-rbac` | adapter minikube cảnh báo/kiểm khi bootstrap | `k8s-platform/providers/generic/` (kiểm, không xóa) | chỉ minikube | – | – | PENDING |
