# SOPS fixture (chỉ dữ liệu giả)

Kiểm tra `.sops.yaml` (path rule + `encrypted_regex`) mà **không cần AWS KMS** và không đụng secret thật.

| File | Vai trò |
|---|---|
| `secrets.template.yaml` | file plaintext mẫu, mọi giá trị là `FAKE-...` |
| `expectations.yaml` | field nào phải `ENC[...]`, field nào giữ nguyên, path nào sops phải từ chối/chấp nhận |

## Chạy

```bash
scripts/verify.sh --only sops:encrypt                          # mặc định
VERIFY_SOPS_DECRYPT=1 scripts/verify.sh --only sops:encrypt,sops:decrypt   # có giải mã (người dùng tự chạy)
```

verify.sh làm gì (`sops:encrypt`):
1. `age-keygen` sinh khóa test vào `.verify/sops/key.txt` (thư mục gitignored, xóa/tạo lại mỗi lần).
2. Sinh `.verify/sops/.sops.yaml` từ `.sops.yaml` thật: giữ `path_regex` và `encrypted_regex`,
   bỏ `kms`, thay `age` bằng public key test.
3. Mã hóa bản sao của template ở mọi `accepted_paths`, kiểm tra `expectations.yaml`; kiểm tra
   mọi `rejected_paths` bị sops từ chối.

`sops:decrypt` chỉ chạy khi `VERIFY_SOPS_DECRYPT=1`: giải mã vào file tạm trong `.verify/`, so sánh
với template (không in giá trị), rồi xóa file tạm. Mặc định SKIP vì hook devops-guard yêu cầu xác
nhận trước mọi lệnh `sops decrypt`.

Không bao giờ đặt giá trị thật vào thư mục này, và không commit `.verify/`.
