# Phase 3.2 — Kết quả runtime trên cluster dùng một lần

**BLOCKED — chưa chạy test runtime nào.**

- 2026-11-23: `minikube profile list` không có `kp-p31-disposable`; `kubectl config get-contexts` không có context này.
- Tạo cluster cần người dùng (yêu cầu của phase; trước đó auto-mode classifier đã từ chối `minikube start` từ Claude).
- Không dùng `kp-generic-clean` hay context hiện tại thay thế.

Mọi dòng của ma trận runtime (bảng §12 của yêu cầu) có trạng thái **NOT TESTED**. Kế hoạch chạy: `API-SERVER-VALIDATION-PLAN.md`
và `ESO-CRD-OWNERSHIP.md` §4.

Lệnh người dùng có thể chạy để tạo cluster (giữ context hiện tại, ≥ 6 GiB):

```bash
minikube start -p kp-p31-disposable --kubernetes-version=v1.30.14 --cni=calico --memory=6144 --cpus=4 --keep-context
```

Lưu ý tài nguyên: Docker Desktop VM khoảng 7.7 GiB; `kp-generic-clean` đang chạy chiếm khoảng 3.5–4.5 GiB → nên dừng `kp-generic-clean`
(người dùng quyết) hoặc tăng RAM Docker trước khi tạo.
