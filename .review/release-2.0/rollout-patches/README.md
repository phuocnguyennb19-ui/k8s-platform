# Patch rollout universal-app 2.0.0 (chuẩn bị, KHÔNG áp)

Thứ tự và điều kiện: `k8s-platform/docs/rollout-2.0.md`. Áp từ thư mục gốc của repo đích: `patch -p1 < <file>`.
Bằng chứng (dev/staging trên bản sao; prod chỉ trên fixture, không `-e prod`): `../p6-proof/results.tsv`, `bash ../p6-verify.sh <out>`.

| Patch | Repo | Nội dung | Kiểm (p6-proof) |
|---|---|---|---|
| `10-prod-1.4.1.<repo>.patch` | k8s-deploy, k8s-cluster-infra, k8s-platform-service | `environments/prod.yaml` 1.3.0 → 1.4.1 (release riêng). Thay đổi 1.3.0 → 1.4.1 và render diff trên fixture prod: `10-prod-1.4.1.md` | áp được; fixture prod: thêm `NetworkPolicy orders-api-hooks` + nhãn chart |
| `20-dev-2.0.0.<repo>.patch` | 3 repo | `environments/dev.yaml` 1.4.1 → 2.0.0 | áp được; `helmfile -e dev list` = 2.0.0; render (APP_CHART 2.0.0) giống tham chiếu |
| `30-staging-2.0.0.<repo>.patch` | 3 repo | `environments/staging.yaml` 1.4.1 → 2.0.0 | như trên cho staging |
| `40-prod-2.0.0.<repo>.patch` | 3 repo | `environments/prod.yaml` 1.4.1 → 2.0.0, **chỉ áp sau patch 10** | 10 rồi 40 áp được; không render prod |
| `50-remove-version-gate.<repo>.patch` | 3 repo (trên patch 01) | bỏ nhánh bật cờ theo version: helmfile luôn đặt chế độ hạ tầng cho release mang object platform. Chỉ khi mọi env đã ở 2.x | chart 2.0.0: render giống hệt; chart 1.4.1: 12/12 render fail (dự kiến) |
| `60-checksum-salt.<repo>.patch` | k8s-deploy, k8s-platform-service (trên patch 50) | helmfile nạp `environments/secrets/<env>.yaml` (SOPS, chỉ `platform.checksumSalt`) vào `secrets:` của release universal-app; kiểm đã mã hóa và khóa; `environments/secrets/checksum-salt.template.yaml` (placeholder, không phải secret). Đặt salt = mọi app có Secret rollout một lần | không có file salt: render giống hệt; file chưa mã hóa: helmfile từ chối trước khi giải mã; thư mục con không thành env |

Patch `02-pin-2.0.0-dev-staging` của `.review/chart-2.0/external-patches/` được thay bằng 20 + 30 (tách theo env); không dùng 02.
