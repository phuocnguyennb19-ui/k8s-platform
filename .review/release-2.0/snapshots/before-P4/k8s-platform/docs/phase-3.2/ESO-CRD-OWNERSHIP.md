# Phase 3.2 — Sở hữu CRD của ESO (Option A, bản nháp)

Trạng thái: **bản nháp trong repo, chưa áp; runtime NOT TESTED (BLOCKED)**. File: `k8s-cluster-infra/drafts/eso-crds/`.

## 1. Bản nháp

| File | Nội dung |
|---|---|
| `Chart.yaml` | chart `eso-crds` 2.15.0 |
| `templates/crds.tpl` | render `files/crds.yaml` (`.tpl` để yamllint của validate-repo không parse template) |
| `files/crds.yaml` | 25 CRD từ external-secrets 2.15.0 (`helm template --set installCRDs=true`), + `helm.sh/resource-policy: keep`, nhãn `app.kubernetes.io/part-of: platform-bootstrap` |
| `vendor.sh` | tái tạo `files/crds.yaml` từ chart upstream theo version |
| `release.yaml.draft` | release tier bootstrap `external-secrets-crds` |
| `controller-values.patch.yaml` | thay đổi controller theo **hai bước** |

Kiểm: `helm lint` 0 lỗi; `helm template` → 25 CRD; `spec` của 25 CRD **giống hệt** CRD do chart upstream render (so JSON đã sort);
25/25 có `keep`. kubeconform: CRD bị bỏ qua (không có schema offline) — ghi nhận.

## 2. Phát hiện quan trọng về migration

Chỉ đặt `installCRDs: false` ở release controller trên cluster đang chạy ⇒ Helm upgrade **xóa** các object không còn trong manifest
(25 CRD) ⇒ xóa mọi ExternalSecret/SecretStore ⇒ GC xóa mọi Secret đích có `creationPolicy: Owner`. Vì vậy `keep` (Option B) là **bước đệm
bắt buộc** của Option A trên cluster có sẵn:

1. Snapshot CRD + CR ESO + metadata Secret đích (file 0600, ngoài scratchpad).
2. Controller: `crds.annotations: {helm.sh/resource-policy: keep}` → upgrade.
3. Controller: `installCRDs: false` → upgrade (Helm bỏ qua xóa resource `keep`); kiểm 25 CRD + CR còn.
4. Đổi annotation sở hữu CRD sang `external-secrets-crds` / `external-secrets`, cài release CRD (Helm adopt).
5. Từ đó: nâng version = release CRD trước, controller sau (CI kiểm 2 version khớp).

Cluster mới: cài release CRD (bootstrap) trước, controller với `installCRDs: false` ngay từ đầu.

## 3. So sánh với `keep` đơn thuần

| | A (release CRD riêng) | B (`keep` trên release controller) |
|---|---|---|
| Uninstall controller | không đụng CRD | Helm bỏ qua CRD `keep` (theo tài liệu; chưa test) |
| Reinstall | không cần adopt | adopt khi annotation + nhãn khớp; khác tên release → lỗi |
| Upgrade CRD | thao tác bootstrap riêng | cùng release controller |
| Rollback | độc lập | kéo CRD theo |
| Ownership | bootstrap (khớp Option C, `kp-crd-guard`) | release controller |

## 4. Test trên cluster dùng một lần (thiết kế)

| # | Test | Kỳ vọng |
|---|---|---|
| E1 | Cài `external-secrets-crds` (bootstrap) | 25 CRD, owner = release CRD, có `keep` |
| E2 | Cài controller `installCRDs: false` | Ready; không chạm CRD |
| E3 | Tạo SecretStore (fake provider) + 2 ExternalSecret (`Owner`, `Orphan`) | Secret đích tạo |
| E4 | Uninstall controller | release mất; 25 CRD, CR, Secret còn |
| E5 | Kiểm CRD còn | uid CRD không đổi |
| E6 | Cài lại controller | reconcile, Secret cập nhật |
| E7 | Nâng release CRD lên version kế (hoặc bản sửa annotation) | CR còn, `storedVersions` đúng |
| E8 | CR còn sau mọi bước | đếm CR = trước |
| E9 | Rollback release CRD | CRD về bản trước; CR còn |
| E10 | Migration từ trạng thái hiện tại (5 bước §2) | 25 CRD không bị xóa ở bước 3 |
