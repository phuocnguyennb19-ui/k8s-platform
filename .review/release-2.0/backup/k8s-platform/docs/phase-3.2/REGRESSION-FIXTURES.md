# Phase 3.2 — Fixture và harness tái lập được

Mục tiêu: kết quả không phụ thuộc trạng thái ẩn trong scratchpad. Chạy từ checkout sạch:

```bash
cd k8s-platform
bash tests/policy-vap/run.sh dev        # hoặc staging; exit 0 PASS, 1 FAIL, 2 BLOCKED (thiếu tool/fixture)
bash tests/policy-vap/run.sh --update dev   # sau khi review: ghi lại policy/vap-drafts, workload-identities, expected-results
```

## Thành phần

| File | Vai trò |
|---|---|
| `tests/policy-vap/run.sh` | render `k8s-cluster-infra` (helmfile template, không cluster) → sinh policy → so drift với `policy/vap-drafts/` → harness → so với `expected-results.<env>.md` |
| `tests/policy-vap/gen_policies.py` | sinh 13 policy (9 deployable + 4 harness-only) và map workload từ render |
| `tests/policy-vap/harness.py` | 90 ca tĩnh + 1 ca positive cho mỗi workload/CR hạ tầng trong render (dev/staging: 20) |
| `tests/policy-vap/expected-results.{dev,staging}.md` | kết quả tham chiếu (110 ca, 0 mismatch) |
| `policy/vap-drafts/*.yaml` | bản nháp sinh ra (header DRAFT); **không** nằm trong `policy/kyverno/` (validate-repo) hay helmfile |
| `k8s-cluster-infra/drafts/workload-identities/{dev,staging}.yaml` | map workload ↔ SA ↔ image (DRAFT, chưa template nào đọc) |
| `tests/policy-vap/fixtures/` | fixture (bảng dưới) |

## Fixture

| File | Nguồn | Làm sạch | Lý do tồn tại | Làm mới |
|---|---|---|---|---|
| `old-vwc-cert-manager-webhook.json` | `kubectl --context kp-generic-clean get validatingwebhookconfiguration cert-manager-webhook -o json` (chỉ đọc, 2026-11-23) | bỏ managedFields/uid/resourceVersion/annotation Helm; `caBundle` thay bằng placeholder base64 `PLACEHOLDER-CA-BUNDLE` (caBundle là chứng chỉ public, vẫn thay để không lưu dữ liệu cluster) | object cũ cho `kp-cabundle-only` (C1–C9) | lệnh trên + jq trong mục này |
| `old-crd-certificates.cert-manager.io.json` | `kubectl … get crd certificates.cert-manager.io -o json` (chỉ đọc) | rút gọn: chỉ `group`, `names`, `scope`, `conversion`, tên/served/storage version, `status.storedVersions`; schema thay bằng `x-kubernetes-preserve-unknown-fields` | object cũ cho `kp-crd-guard` (D1–D4) | như trên |
| `crds/{prometheuses,alertmanagers,thanosrulers,prometheusagents}.yaml` | CRD trong chart kube-prometheus-stack 93.2.0 (`charts/crds/crds/`) | chỉ giữ names/versions, schema preserve-unknown | kyverno CLI cần CRD để map GVK | `yq` trên CRD của chart |

Không fixture nào chứa Secret, token hay khóa. Harness **dừng với exit 2** nếu thiếu bất kỳ fixture nào (đã kiểm: xóa 1 fixture trong
bản sao sạch → `rc=2`).

## Giới hạn của kyverno CLI và cách harness xử lý

| Giới hạn | Xử lý | Ảnh hưởng tới kết luận |
|---|---|---|
| Chỉ CREATE, không `oldObject` | policy `*-harness`: object cũ nhúng thành literal CEL (`dyn()`), cho phép CREATE | logic như bản deployable; UPDATE thật cần API server |
| `params` không nạp được cho kind VWC/CRD | literal thay params | như trên |
| Không có object Namespace (namespaceSelector) | `kp-pod-security-infra-harness` dùng matchCondition theo tên namespace | tương đương ngữ nghĩa với nhãn `kubernetes.io/metadata.name` |
| Một CRD mỗi lần chạy | mỗi ca truyền đúng 1 CRD | không |
| Không kiểm kiểu OpenAPI | – | **API server typeChecking: NOT TESTED** |
| Không mô phỏng subresource (TokenRequest) | – | **NOT TESTED** |

## Bằng chứng tất định

- `run.sh --update dev|staging` rồi `run.sh dev` và `run.sh staging`: `PASS (local)`, 110/110, không drift (lần chạy cuối, sau khi thêm C10–C15).
- Bản sao sạch (tar của 2 repo vào thư mục mới, không scratchpad): `run.sh dev` → PASS; thiếu fixture → exit 2.
