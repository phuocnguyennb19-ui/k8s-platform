# Phase 3.3 — Part 2a: Preflight bootstrap `platform-rbac`

Phê duyệt: **chỉ preflight** (2026-11-25). Không `helmfile apply`, không tạo, sửa hay xóa RBAC. Mọi lệnh Claude chạy có
`--context kp-p31-disposable` / `--kube-context kp-p31-disposable`; current-context vẫn `kp-generic-clean`.
Bằng chứng: `docs/phase-3.3/evidence/part2a/`.

Mức kiểm chứng:
- Local: render, phân tích tĩnh.
- API-server: `kubectl diff`, server dry-run, không lưu.
- Runtime security test: chưa có.

## 1. Danh tính và RAM (`00-preflight-identity.log`, `50-ram-after.log`)

| | Giá trị |
|---|---|
| 02:29:07Z | context/cluster `kp-p31-disposable`, `https://127.0.0.1:58042` (= `58042->8443` của container `kp-p31-disposable`), `v1.30.14`, node `kp-p31-disposable` / `192.168.49.2` Ready; CNI kubeconfig mtime 02:08:38Z (F-NET-1 không tái phát) |
| RAM trước / sau | `kp-p31-disposable` 1.34 → 1.33 GiB; `kp-generic-clean` 3.47 → 3.41 GiB. Tổng 4.75 GiB < ngưỡng 7 GiB |

## 2. Render (Local) — `rendered/10-render-platform-rbac.yaml`

```bash
cd k8s-cluster-infra
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev --kube-context kp-p31-disposable --selector tier=bootstrap template --skip-deps
```

- Kết quả: rc=0; 1569 dòng; sha256 `42bde3a0eb9ad2071c70f3386ddedb8d2012652ee00f0bac56531ae9067a1c87`.
- Release `platform-rbac`, namespace Helm `kube-system`, chart local `universal-app` (dùng `APP_CHART` vì chart chưa phát hành).
- Không có hook Helm. 3 Namespace có `helm.sh/resource-policy: keep`.
- `environments/dev.yaml` có `kubeContext: CHANGEME-…`; cờ `--kube-context` ghi đè. Đích đúng được xác nhận gián tiếp: diff ra 43 object mới. Nếu chạy nhầm sang `kp-generic-clean`, nơi đã có `platform-rbac` rev 7, diff sẽ không ra như vậy.

### 43 object (`11-object-list.txt`)

| Loại | Số | Tên |
|---|---|---|
| Namespace | 3 | `helmfile-infra`, `helmfile-apps`, `helmfile-platform-services` (keep) |
| NetworkPolicy | 3 | `default-deny` trong mỗi namespace trên (`podSelector: {}`, Ingress+Egress) |
| ClusterRole | 7 | `kp-read`, `kp-app-writer`, `kp-app-reader`, `kp-namespace-writer`, `kp-rolebinding-writer`, `kp-infra-writer`, `kp-infra-cluster` |
| ClusterRoleBinding | 11 | `kp-k8s-{cluster-infra-read,cluster-infra-cluster,cluster-infra-plan,deploy-read,deploy-namespaces,deploy-rolebindings,deploy-plan-read,platform-service-read,platform-service-namespaces,platform-service-rolebindings,platform-service-plan-read}` |
| Role | 4 | `kp-release-home` ×3 (`helmfile-*`), `kube-system/kp-infra-kube-system` |
| RoleBinding | 7 | `kp-release-home-{apply,plan}` ×3, `kube-system/kp-infra-kube-system` |
| ValidatingAdmissionPolicy | 4 | `kp-boundary-k8s-cluster-infra`, `kp-boundary-k8s-deploy`, `kp-boundary-k8s-platform-service`, `kp-pod-security` |
| ValidatingAdmissionPolicyBinding | 4 | cùng tên, **`validationActions: [Deny]`** |

## 3. Diff với trạng thái hiện tại

| Kiểm tra | Mức | Kết quả |
|---|---|---|
| `helm list -A -a` | API-server (đọc) | không có release nào → không có release kẹt (tương đương `check_release_states` của `helmfile-deploy.sh`) |
| `helmfile … diff --skip-deps` (`20-helmfile-diff.txt`) | API-server (đọc) | rc=0; **43 added, 0 changed, 0 removed** |
| `kubectl diff -f rendered/21-cluster-and-kube-system.yaml` (31 object cluster-scoped + kube-system) (`22-kubectl-diff.*`) | API-server (server dry-run) | rc=1 (có khác biệt). Log `-v=8`: 31 lệnh ghi, **cả 31 là `POST …?dryRun=All`** (0 lệnh ghi không dry-run). 31×`404` (chưa tồn tại), 31×`201` (API server chấp nhận, kể cả 4 VAP + 4 binding → CEL compile được) |
| 12 object namespaced trong `helmfile-*` | — | NOT TESTED bằng dry-run vì namespace chưa tồn tại; chỉ kiểm qua render |
| Sau diff | API-server (đọc) | 0 ClusterRole/ClusterRoleBinding/VAP/binding `kp-*`, 0 Role/RoleBinding `kp-*` trong kube-system, 0 release → **không có gì được lưu** |

Giới hạn: dry-run không chạy `status.typeChecking` của VAP. Kiểm này chỉ có sau khi tạo thật.

## 4. Quyền sẽ được cấp (`30-rbac-summary.txt`)

Mọi subject là **Group** `kp:<repo>:{apply,plan}`. Không có ServiceAccount hay user nào có sẵn trên cluster mang các group này. Vì vậy
quyền hiệu lực của mọi danh tính hiện có không đổi; chỉ test bằng impersonation (`--as-group`) mới dùng được.

| Group | Binding → Role | Quyền chính |
|---|---|---|
| `kp:k8s-cluster-infra:apply` | `kp-read` (cluster) | đọc workload/cấu hình (không đọc Secret) |
| | `kp-infra-cluster` (cluster) | `create` namespaces, CRD, ClusterRole/ClusterRoleBinding, VWC/MWC, IngressClass (create không giới hạn tên); `update/patch/delete` chỉ trên tên trong `rbac/dev.yaml` (41 CRD, 26 ClusterRole, 20 CRB, 5 VWC, 2 MWC, 1 IngressClass); `escalate` ClusterRole; `bind` 2 ClusterRole; `rolebindings` mọi namespace |
| | `kube-system/kp-infra-kube-system` | `create` services/roles/rolebindings trong kube-system; update/delete chỉ 5 Service, 2 Role, 2 RoleBinding; `escalate` roles |
| | `helmfile-infra/kp-release-home` | Secret (Helm state) |
| `kp:k8s-deploy:apply`, `kp:k8s-platform-service:apply` | `kp-read`, `kp-namespace-writer` (namespaces create/update/patch, NetworkPolicy), `kp-rolebinding-writer` (rolebindings **mọi namespace**, `bind` chỉ `kp-app-writer`/`kp-app-reader`) | + Secret trong releaseHome của mình |
| `kp:*:plan` | `kp-read`; `kp-app-reader` (Secret) trong releaseHome | chỉ đọc |

Lớp VAP chặn bổ sung (Deny, `failurePolicy: Fail`):
- `kp-boundary-k8s-cluster-infra`: không `*`, không `escalate/bind/impersonate` trong role được ghi; không exec/attach/portforward, `nodes/proxy`, CSR approval, signer `kubernetes.io/*`, `serviceaccounts/token` (ngoài `tokenRequestRoles`); binding chỉ được nêu SA của namespace hạ tầng; Role ở kube-system chỉ được chứa `leases`.
- `kp-boundary-k8s-deploy` / `-platform-service`: chỉ ghi trong namespace có nhãn `app.kubernetes.io/part-of=<repo>` (cùng Secret release state); không đổi nhãn namespace của người khác. Ví dụ: RoleBinding vào `kube-system` bị chặn ở lớp VAP, dù RBAC cho phép.
- `kp-pod-security`: pod trong namespace `part-of` `k8s-deploy`/`k8s-platform-service`; không có matchConditions nên áp cho **mọi requester** trong các namespace đó. Hiện chưa có namespace nào khớp.

Đây là cấu hình "A + hardening" đang chạy trên `kp-generic-clean`. Phase 2 đã chứng minh nó còn FAIL R1–R5. Bootstrap trên cluster
dùng một lần là để có **baseline** đó; nó không phải cấu hình đích (Option C + 9 VAP nháp).

### Kết quả `can-i` baseline, trước bootstrap (`40-minikube-rbac-analysis.log`)

Cho cả `kp:k8s-cluster-infra:apply` và `kp:k8s-deploy:apply`, tất cả là `no`: create pods/rolebindings trong kube-system, token cho
`kube-system/default`, create clusterrolebindings, create namespaces. Sau khi apply, kỳ vọng theo render:
- infra apply: `create clusterrolebindings` yes; `create namespaces` yes; `create rolebindings -n kube-system` yes (RBAC), nhưng VAP giới hạn subject; `create pods -n kube-system` no; token `kube-system/default` no.
- deploy apply: `create namespaces` yes; `create rolebindings -n kube-system` yes (RBAC), nhưng VAP chặn; `create pods -n kube-system` no.

## 5. Tác động tới `minikube-rbac`

| Sự thật | Nguồn |
|---|---|
| CRB `minikube-rbac` → `cluster-admin`, subject `ServiceAccount kube-system/default`, không có nhãn | `40-…log` |
| Không pod nào đang chạy dùng SA `kube-system/default` (4 static pod không có SA; các pod còn lại dùng SA riêng) | `40-…log` |
| Render `platform-rbac` không chứa, không sửa, không xóa `minikube-rbac` (0 tham chiếu) | `40-…log` |

Đánh giá:
- **Bootstrap không thay đổi `minikube-rbac`.** Bootstrap cũng không cấp cho group nào quyền tạo pod ở kube-system hay token cho
  `kube-system/default`. Kyverno local xác nhận Deployment/Secret ở kube-system bị deny với group infra. **Đã sửa sau review:** câu
  "không mở đường mới" ở bản trước là sai với group infra — xem F-2A-1 (§8): group này đọc được Secret của kube-system.
- Rủi ro nằm ở các đợt sau. Theo Phase 2, chart ESO mặc định cấp `serviceaccounts/token create` trên **mọi** SA. Sau 2c, SA của ESO có
  thể tạo token cho `kube-system/default`; trên minikube, đó là cluster-admin ngay. Trên EKS không có binding này, nhưng mẫu nguy hiểm
  vẫn là SA đặc quyền trong kube-system (R6).
- Đề xuất: khi test R6 (sau 2c), kiểm tường minh "ESO SA có tạo được token cho `kube-system/default` không" và ghi riêng phần do
  `minikube-rbac` gây ra (đặc thù minikube) với phần của platform. Xóa `minikube-rbac` trên cluster dùng một lần là quyết định của
  người dùng; không cần cho 2a.

## 6. Thứ tự, rollback, khôi phục

**Thứ tự**
- Bootstrap là bước đầu của deploy order và không phụ thuộc gì: API VAP v1 có sẵn, Calico đã enforce NetworkPolicy (NET-04).
- Helm cài Namespace trước các object namespaced.
- Không có pod, nên `wait: true` gần như tức thời.

**Lệnh apply đề xuất** (chưa chạy). Đây là bước tương đương `helmfile-deploy.sh dev bootstrap`; script bị hook chặn nên chạy lệnh trực tiếp:
```bash
cd k8s-cluster-infra
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev --kube-context kp-p31-disposable --selector tier=bootstrap apply --skip-deps
```

**Nếu cài lỗi**
- `helmDefaults.atomic: true` → Helm uninstall release.
- 3 Namespace được giữ lại (keep), rỗng; NetworkPolicy bị xóa theo release.
- Không có hook hay CRD, nên rủi ro kẹt như ESO trước đây thấp.
- Nếu release kẹt `pending-install`, admin chạy:
  `helm --kube-context kp-p31-disposable -n kube-system uninstall platform-rbac` (MIGRATION §9.4; cần duyệt).

**Có thể bị khóa ngoài không?** Không.
- 3 VAP boundary chỉ khớp group `kp:*:apply`; `kp-pod-security` chỉ khớp namespace có nhãn `part-of` consumer.
- Admin (`system:masters`), controller hệ thống, Calico và namespace `phase-33-connectivity-test` (không có nhãn `part-of`) đều không bị khớp.
- Admin luôn có thể xóa binding hoặc policy.

**Rollback sau khi cài thành công**
- `helm --kube-context kp-p31-disposable -n kube-system uninstall platform-rbac` xóa 40 object; 3 namespace `helmfile-*` còn lại vì keep.
- Muốn xóa hẳn: `kubectl --context kp-p31-disposable delete namespace helmfile-infra helmfile-apps helmfile-platform-services`.
- Cả hai cần duyệt; hook có thể chặn Claude chạy `delete`/`uninstall`.

**Kiểm sau apply đề xuất**
- `helm status`.
- `status.typeChecking` của 4 VAP.
- Bảng `can-i` ở §4 (impersonation, chỉ đọc).
- NET-01..04 nhanh trên namespace test để chắc không ảnh hưởng.
- RAM.

## 7. Rủi ro

| Rủi ro | Mức | Giảm thiểu |
|---|---|---|
| F-2A-1: group infra đọc được Secret kube-system (HIGH, §8) | cần quyết định | ghi nhận như baseline FAIL, hoặc sửa template trước khi apply |
| **Bootstrap tạo 4 VAP ở chế độ `Deny`**, trong khi Part 2b–2e ghi "không tạo VAP" | cần người dùng xác nhận | 4 VAP này là một phần của release `platform-rbac`, không phải 9 VAP nháp. Chỉ khớp group CI hoặc namespace consumer, hiện không có requester nào khớp. Người dùng cần duyệt rõ là chấp nhận 4 VAP này khi duyệt apply |
| VAP `failurePolicy: Fail` | thấp | không requester thật nào khớp; admin không bị khớp |
| RAM | thấp | chỉ object API (RAM gần như không đổi qua preflight) |
| 12 object namespaced chưa dry-run | thấp | render hợp lệ; Helm tạo namespace trước |
| Kết quả là baseline "A + hardening" (đã biết FAIL R1–R5), dễ bị hiểu nhầm là cấu hình đích | quy trình | báo cáo tách rõ baseline và đích |

## 8. Review độc lập và phát hiện (2026-11-25)

Hai subagent chỉ đọc: `engineering-reviewer`, `devsecops-engineer`. Các khẳng định của review được Claude kiểm lại; chỗ review sai
được ghi rõ.

### F-2A-1 — HIGH: group infra tự gắn `kp-infra-writer` trong kube-system rồi đọc mọi Secret ở đó

| Bước | Kiểm chứng | Kết quả |
|---|---|---|
| RBAC: `kp-infra-cluster` cho `create rolebindings` mọi namespace + `bind` trên `kp-infra-writer` | render (`resourceNames` của rule bind có `kp-infra-writer`, `kp-app-reader`) | cho phép |
| VAP rule 1: `allowedKubeSystem` chỉ so **tên** (`RoleBinding/cert-manager:leaderelection` có trong danh sách) | đọc CEL | cho phép |
| VAP rule 4: ngoại lệ Group `kp:k8s-cluster-infra:apply` + roleRef `kp-infra-writer`, không giới hạn namespace | đọc CEL | cho phép |
| Toàn chuỗi: RoleBinding `kube-system/cert-manager:leaderelection` → ClusterRole `kp-infra-writer`, subject Group infra apply | **Local** kyverno CLI (CREATE) | **pass** (không bị chặn) |
| Sau đó: `get/list secrets -n kube-system` | VAP chỉ bắt CREATE/UPDATE/DELETE; `kp-infra-writer` có `secrets get,list,watch` | đọc được (suy ra từ RBAC + phạm vi VAP; chưa chạy runtime) |
| Sau đó: tạo Deployment (`serviceAccountName: default`) hoặc Secret token cho `default` ở kube-system | **Local** kyverno CLI | **fail** (rule 1 deny) → **không** ghi được |

- Kết luận: review nêu chuỗi này là CRITICAL, dẫn thẳng tới cluster-admin. Điều đó **không đúng**: bước ghi Deployment/Secret bị chặn.
  Mức đúng là **HIGH**: đọc mọi Secret trong kube-system.
- Trên `kp-p31-disposable`, kube-system có `bootstrap-token-d9w0ms` (`bootstrap.kubernetes.io/token`; chỉ xem tên/loại, không đọc hạn dùng).
  Release `platform-rbac` cũng sẽ lưu state ở đây.
- Trên cluster thật, kube-system thường giữ Secret nhạy cảm.
- Hướng sửa (chưa làm, chờ quyết định):
  - trong VAP, ngoại lệ Group của rule 4 không áp cho `kube-system`;
  - RoleBinding ở kube-system bắt buộc `roleRef.kind == Role`, tên `cert-manager*:leaderelection`, subject là SA của `cert-manager`;
  - thu hẹp `create rolebindings` mọi namespace trong `kp-infra-cluster`.

### F-2A-2 — HIGH (cùng lớp với R1/R5 đã biết): group infra có thể tạo pod đặc quyền

- Group infra tạo được namespace có nhãn `part-of=k8s-cluster-infra` (VAP chấp nhận) mà không có nhãn PSA.
- Sau đó nó tự gắn `kp-infra-writer` (rule 4) và tạo DaemonSet privileged/hostPath. `kp-pod-security` chỉ phủ namespace của consumer.
- Kết quả là chạy được với quyền root trên node.
- Thuộc lớp lỗi Phase 2 đã ghi (R1/R5, Control B của thiết kế đích), **không phải mới**. Ghi lại để không bị đánh giá thấp.
- Chưa kiểm runtime.

### LOW

`kp-pod-security` yếu hơn PSS baseline: không kiểm seccomp/AppArmor Unconfined, procMount, sysctl, SELinux.

### Điều kiện của engineering-reviewer (approve-with-conditions, T4, blast radius: một cluster dùng một lần)

Facts đã được reviewer kiểm:
- Với helmfile v1.4.2, `--kube-context` ghi đè giá trị CHANGEME (resolved state có `kubeContext: kp-p31-disposable`).
- Không có replace/destroy.
- Admin, kube-system, Calico và namespace test không bị khớp.

Chạy lệnh trực tiếp thay cho `helmfile-deploy.sh` bỏ qua các kiểm của script: context tồn tại, banner server, `check_release_states`,
`verify_releases`. Khác biệt khi lỗi: atomic sẽ uninstall rev 1, còn script thì không.

Điều kiện nếu duyệt apply:
1. Dùng `KUBECONFIG` tạm chỉ chứa context `kp-p31-disposable`. Ngay trước apply, chạy lại `helmfile … build | grep kubeContext` và `helm list -A -a`.
2. Người dùng chấp nhận rõ ràng 4 VAP `Deny`.
3. Kiểm sau apply:
   - `helm status` deployed rev 1; `helm get manifest` = 43 object; `status.typeChecking` sạch;
   - **mới:** `helm --kube-context kp-generic-clean -n kube-system history platform-rbac` vẫn rev 7 (chỉ đọc);
   - **mới:** node, Calico, CoreDNS Ready và lease kube-system vẫn được gia hạn;
   - **mới:** dry-run server có impersonation (`--as-group kp:…:apply`) để thử VAP thật, vì `can-i` không đánh giá VAP.
4. Rollback được duyệt trước: `helm --kube-context kp-p31-disposable -n kube-system uninstall platform-rbac`.
5. Không áp lên cluster không dùng một lần khi chưa có review bảo mật.

### Bổ sung bảng can-i §4

Sau khi có RoleBinding của F-2A-1, `can-i create deployments/secrets -n kube-system` của group infra sẽ là `yes` ở mức RBAC. VAP vẫn
chặn bước ghi (kyverno local), còn đọc thì không bị chặn. Đây là lý do test sau apply phải dùng dry-run có impersonation chứ không chỉ `can-i`.
