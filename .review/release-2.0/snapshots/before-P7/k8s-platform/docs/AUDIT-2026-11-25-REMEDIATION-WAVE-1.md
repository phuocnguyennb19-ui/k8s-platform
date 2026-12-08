# Audit 2026-11-25 — Remediation Wave 1

> Baseline: [`AUDIT-2026-11-25.md`](AUDIT-2026-11-25.md) (42 phát hiện: 7 High, 19 Medium, 16 Low).
> Evidence: [`evidence/audit-2026-11-25/`](evidence/audit-2026-11-25/). Ngày thực hiện: 2026-11-25.
> Cập nhật 2026-11-26 theo review độc lập (chỉ sửa tài liệu này; không đổi code, cấu hình hay evidence).
> Trạng thái: **READY WITH CONDITIONS** (chỉ thay đổi file local; chưa commit, chưa chạy trên GitLab hay cluster).

**Chú giải trạng thái:** **PASS** = có evidence local/static phù hợp · **PARTIAL** = source đã đổi nhưng còn lỗ hổng
đã biết hoặc thiếu kiểm chứng · **PENDING** = phụ thuộc thông tin/phê duyệt bên ngoài · **NOT TESTED** = chưa có kiểm
chứng · **NOT IN SCOPE** = ngoài phạm vi được duyệt của Wave 1. Không mục nào ở đây là kết quả runtime.

## A. Executive summary

- **Kết luận: READY WITH CONDITIONS.** Wave 1 không sửa vùng production hay vùng nhạy cảm bảo mật bị cấm (production
  values, `rbac/prod.yaml`, VAP/RBAC, `deploy-helmfile.yml`, chart). CI-01 đạt ở mức source, CI-02 đạt ở mức local.
  **CI-08 và N8 chỉ hoàn thành một phần.** Báo cáo này **không** khẳng định cả bốn finding đã được khắc phục xong.
- **Audit baseline:** báo cáo audit chỉ-đọc 2026-11-25, lưu nguyên vẹn ở `AUDIT-2026-11-25.md` (16 sơ đồ Mermaid,
  42 phát hiện, kiểm tự động khớp từng finding ID và từng sơ đồ với bản HTML gốc).
- **Đã làm (Wave 1, đúng phạm vi được duyệt):** CI-01, CI-02, CI-08, N8. Mỗi thay đổi có diff, kiểm tĩnh/local và
  evidence. Backup đầy đủ trước khi sửa.
- **Review độc lập (2026-11-26):** một reviewer chỉ-đọc không tham gia viết thay đổi đã đối chiếu diff, backup và evidence
  (kết quả ở mục [H](#h-review-độc-lập-2026-11-26)). Review xác nhận phạm vi và tính toàn vẹn của diff, nhưng tìm thêm
  các trường hợp fail-open ở CI-08 và một hạn chế về cơ chế approval ở N8.
- **Không runtime:** chưa chạy GitLab pipeline, chưa chạm cluster; mọi trạng thái runtime là NOT TESTED.
- **Chưa được phép, không làm:** sửa `deploy-helmfile.yml`, CI-03/CI-04, VAP/RBAC, chart (F1/F2), cấu hình production
  (kể cả `CHANGEME` trong `deploy/prod/orders-api/values.yaml`), `rbac/prod.yaml`, apply cluster, GitLab pipeline,
  commit/push, Wave 2.
- **Không có phê duyệt mới:** bản cập nhật này **không** cho phép thêm remediation nào, kể cả sửa lại CI-08/N8, và
  **không** bắt đầu Wave 2. Mọi đề xuất bên dưới chỉ là đề xuất, cần phê duyệt riêng.

## B. Change summary

| Finding | File | Change | Validation | Status |
|---|---|---|---|---|
| CI-01 | `k8s-platform/scripts/verify.sh` | Dòng 965 `-------- driver` (chạy như lệnh dưới `set -euo pipefail`) → `# ---------------------------------------------------------------- driver`; dòng 626 bỏ đoạn header 56 dấu `-` bị dán nhầm, giờ cùng định dạng với các header khác. Chỉ đổi comment, control flow không đổi | `bash -n` PASS; SC2215 0; không còn dòng top-level bắt đầu bằng `-`; `ci-01-diff.patch` khớp source (review độc lập xác nhận) | **PASS (SOURCE) — RUNTIME NOT TESTED** · GitLab pipeline chưa chạy; đường rollback 4.x **chưa** được kiểm chứng |
| CI-02 | `k8s-platform/.shellcheckrc` (mới), `scripts/verify.sh`, `ci-helmfile.sh`, `verify-chart.sh`, `e2e.sh` | `.shellcheckrc`: chỉ `source-path=SCRIPTDIR`, không suppression toàn cục. Sửa thật: SC1091 (directive), SC2038 (bỏ `xargs` trên output `find`), SC2097/2098 (`local kube_version`), SC2086 (mảng `zones`). Suppress có lý do: SC2016 ×9 theo từng lệnh; SC2329 suppress cả file ở `verify.sh`, `e2e.sh` (dispatch động; lý do đã được review xác nhận, nhưng có thể che hàm chết thêm vào sau này) | Lệnh CI trên baseline: **81** finding, exit 1 → sau Wave 1: **0**, exit 0; 0 cả với `-S style`, khi chạy từ repo root và từ `/`; `bash -n` 11 file PASS. Thay đổi logic: tương đương với dữ liệu hợp lệ đã test; SC2038 xử lý đúng tên thư mục có dấu cách (bản cũ sai) | **PASS (LOCAL) — RUNTIME NOT TESTED** · job GitLab chưa chạy; môi trường runner thật chưa kiểm |
| CI-08 | `k8s-platform/scripts/validate-repo.sh` | `placeholders:<env>` quét `environments/<env>.yaml`, `deploy/<env>/`, `services/<env>/`, `clusters/<env>/`, `rbac/<env>.yaml` (chỉ path tồn tại), bỏ qua file tên `secrets.yaml` / `secrets.*.enc.yaml` (theo tên, không kiểm đã mã hóa), in file:line (không in nội dung). Mức độ giữ nguyên (FAIL prod, WARN env khác) | 9 test case trên 7 fixture (t1–t7): 4 case negative FAIL đúng (bản cũ PASS sót 3), 1 case grep lỗi trên file không đọc được → FAIL, 2 case positive PASS, 2 case non-prod WARN; bản sao k8s-deploy thật → FAIL 7 dòng gồm `orders-api` 12, 85, 92, 147. Review độc lập tái hiện 6 trường hợp fail-open khác (mục [B.1](#b1-ci-08--chi-tiết-review)) | **PARTIAL — ADDITIONAL FAIL-OPEN CASES IDENTIFIED** · placeholder prod thật **chưa sửa** (cần quyết định riêng) |
| N8 | `k8s-cluster-infra/CODEOWNERS`, `k8s-deploy/CODEOWNERS`, `k8s-platform-service/CODEOWNERS` | infra: `/rbac/` → platform + security; `/rbac/prod.yaml` → + prod-approvers. Consumer: `/environments/` → platform + security; `/environments/prod.yaml` thêm security | Cú pháp 0 dòng lỗi; mô phỏng last-match-wins trước/sau đúng **danh sách owner** cho file đích, path không liên quan giữ nguyên. Chưa kiểm **cơ chế approval** của GitLab (mục [B.2](#b2-n8--chi-tiết-review)) | **PARTIAL / PENDING** · tên nhóm GitLab thật PENDING; “Require approval from code owners” chưa kiểm; security approval chưa được bắt buộc thực sự |

Diff đầy đủ: [`evidence/audit-2026-11-25/wave1-source.diff`](evidence/audit-2026-11-25/wave1-source.diff).

### B.1 CI-08 — chi tiết review

**Đã xác nhận:** gate quét đúng 5 nhóm path dự kiến; chỉ quét path tồn tại (thư mục vắng mặt không gây lỗi); không in
nội dung dòng khớp; FAIL/WARN nhất quán với cách `main` tính exit code trong các case đã test.

**Không được mô tả là “fail closed”.** Review độc lập tái hiện các trường hợp gate báo PASS khi lẽ ra phải FAIL:

| # | Trường hợp | Kết quả quan sát (review) |
|---|---|---|
| 1 | File có byte NUL và chứa `CHANGEME` | GNU grep in “binary file matches” ra stderr, exit 0, `hits` rỗng → PASS (BSD grep trên macOS FAIL đúng) |
| 2 | Byte UTF-8 không hợp lệ trên dòng `CHANGEME` | PASS trên cả macOS và GNU (locale UTF-8) |
| 3 | Symlink (file `values.yaml` hoặc cả `deploy/prod`) | Bị bỏ qua vì `find -type f`; Helmfile thì đi theo symlink → PASS |
| 4 | Thư mục con không đọc được | `find: Permission denied` ra stderr, exit status của process substitution bị mất → PASS (file không đọc được thì vẫn FAIL đúng, grep rc=2) |
| 5 | `secrets.yaml` thực ra **chưa** mã hóa, có `CHANGEME` | Bị bỏ qua theo tên → PASS. Job prod chạy `--only placeholders` nên bước `sops` không chạy ở đó |
| 6 | `namespaces/<env>.yaml` (k8s-cluster-infra, release `namespaces-infra`) | Không nằm trong danh sách quét (hiện file prod không có `CHANGEME`) |

**Phát hiện thêm:**
- Với mawk (thấy trong container của reviewer), chuỗi `where` có thể ra `file:,1,2`; không tái hiện với BSD awk trên macOS.
  Image CI thật chưa biết (GNU/BusyBox grep, mawk/gawk).
- Câu WARN “(blocks deploy, not render)” **sai** với các path mới: `helmfile-deploy.sh:252` chỉ chặn `kubeContext` /
  `clusterName` có `CHANGEME-`.
- Evidence gồm **9 test case trên 7 fixture**, không phải 9 fixture. Trong raw runs có thêm một lần chạy
  (`t2 dev (rbac/dev.yaml only)`) trả exit 2. Mã exit này trùng với guard usage có sẵn của script (thiếu
  `environments/<env>.yaml` → exit 2), nhưng evidence không ghi lại trạng thái fixture lúc đó, nên **chưa được giải thích
  đầy đủ** bằng evidence.

**Đề xuất remediation (chỉ đề xuất, chưa được duyệt, chưa làm):** xử lý hoặc chặn rõ symlink; truyền lỗi của `find`
thay vì nuốt; dùng `LC_ALL=C grep -a` khi phù hợp; coi grep exit 1 là “không khớp”, mọi exit khác là lỗi; quét cả
`secrets*.yaml` nhưng chỉ in tên file và số dòng; thêm `namespaces/<env>.yaml`; sửa awk ghép số dòng; sửa câu WARN;
thêm fixture cho từng trường hợp trên; xác minh grep/awk thật của image CI.

### B.2 N8 — chi tiết review

**Đã xác nhận:** thứ tự ưu tiên đúng cho `/rbac/prod.yaml` và `/environments/prod.yaml` (đứng sau rule thư mục); path
không liên quan giữ owner cũ.

**Hạn chế:**
- File CODEOWNERS không có section, nên GitLab có thể chấp nhận **một** approval từ **bất kỳ** nhóm nào trên dòng khớp:
  một thành viên platform có thể tự duyệt. Câu comment “security reviews every env” trong CODEOWNERS **không được
  chứng minh** và phải được hiểu là “security có trong danh sách owner”, không phải “security bắt buộc duyệt”. Hạn chế
  này đã có trước Wave 1 với `prod-approvers`.
- Thiếu phủ: `k8s-cluster-infra/helmfile.yaml.gotmpl` (dòng 162–171) gắn nhãn `tier: bootstrap` cho `platform-rbac`.
  Đổi nhãn này có thể khiến pipeline (chạy `tier!=bootstrap`) apply RBAC; file này hiện không cần security review.
- Mô phỏng chỉ kiểm danh sách owner, không kiểm hành vi approval thật của GitLab.
- Tên nhóm GitLab vẫn là placeholder (`docs/PLACEHOLDERS.md`); cài đặt “Require approval from code owners” chưa kiểm.

**Đề xuất remediation (chỉ đề xuất, chưa được duyệt, không sửa CODEOWNERS trong bản cập nhật này):** thêm section
`[Security]` và `[Prod]`; phủ `k8s-cluster-infra/helmfile.yaml.gotmpl`; cân nhắc thêm security cho
`k8s-cluster-infra/environments/prod.yaml`; xác nhận tên nhóm GitLab thật; bật và kiểm “Require approval from code owners”.

## C. Test evidence

| # | Command (rút gọn) | Exit | Kết quả | Ghi chú / giới hạn |
|---|---|---|---|---|
| 1 | `cp -Rp kubernetes ~/backups/kubernetes-2026-11-25-wave1` + so sánh sha256 1874 file | 0 | PASS: giống hệt | [`backup-manifest.txt`](evidence/audit-2026-11-25/backup-manifest.txt) |
| 2 | `python3 -I check_audit_md.py AUDIT-2026-11-25.md <html>` | 0 | PASS 12/12: 16 khối mermaid khớp HTML, 42 ID khớp, 7/19/16, fence cân, link nội bộ | Cú pháp Mermaid **chưa kiểm bằng công cụ** (không có `mmdc`, không được cài thêm) |
| 3 | `bash -n scripts/verify.sh` | 0 | PASS | CI-01 |
| 4 | `cd scripts && shellcheck -x -s bash ./*.sh ../providers/*/provider.sh` (baseline từ backup) | 1 | 81 finding (80 sau riêng CI-01: SC2215 đã hết) | ShellCheck 0.11.0 |
| 5 | Lệnh như #4, sau Wave 1 | 0 | PASS: 0 finding | cũng 0 với `-S style`, từ repo root và từ `/` |
| 6 | `bash -n` 11 script | 0 | PASS | |
| 7 | Snippet cũ/mới trên fixture (SC2038, SC2086, SC2097) | 0 | Tương đương với dữ liệu hợp lệ đã test (×3) | Fixture không có tên chứa dấu cách hay input rỗng. Với tên thư mục có dấu cách, SC2038 mới cho kết quả đúng còn bản cũ sai (review độc lập) — là cải thiện, không phải tương đương tuyệt đối. Không chạy script repo cho mục này |
| 8 | `cd <fixture> && validate-repo.sh --only placeholders prod` (t1–t7, bản mới và bản cũ) | 1 / 0 | 9 test case trên 7 fixture, như bảng trong [`ci-08-placeholder-tests.txt`](evidence/audit-2026-11-25/ci-08-placeholder-tests.txt) | Không phủ các trường hợp fail-open ở [B.1](#b1-ci-08--chi-tiết-review); một lần chạy exit 2 chưa được giải thích đầy đủ. Fixture trong scratchpad; repo thật không bị đụng |
| 9 | `codeowners_sim.py` trước/sau cho 3 repo | 0 | PASS: 0 dòng lỗi, precedence đúng | Evaluator tối giản cho danh sách owner; **không** mô phỏng luật approval của GitLab |
| 10 | `diff -rq <backup> kubernetes` | 1 | 12 mục khác, đều dự kiến (chi tiết ở [H](#h-review-độc-lập-2026-11-26)) | [`final-git-status.txt`](evidence/audit-2026-11-25/final-git-status.txt) |

Không chạy (đúng quy tắc): helm install/upgrade/uninstall, kubectl, helmfile diff/apply, `-e prod`, deploy/rollback
script, `verify.sh`, `e2e.sh`, GitLab pipeline, giải mã SOPS. Không có markdownlint trên máy (không cài thêm).

## D. Remaining findings

Trạng thái sau Wave 1 và review độc lập. Không finding nào được đánh dấu CLOSED; không trạng thái nào là runtime.

| ID | Mức | Lớp | Vấn đề | Trạng thái sau Wave 1 |
|---|---|---|---|---|
| CI-01 | High | CI/CD | `verify.sh` thoát với mã 127 trước khi chạy `main` | PASS (SOURCE) — RUNTIME NOT TESTED |
| N2 | High | Bảo mật | Secret `service-account-token` tạo token vĩnh viễn cho SA controller | OPEN — PENDING SEPARATE APPROVAL |
| N1 | High | Bảo mật | Nhánh MR bất kỳ lấy được plan identity dev và đọc mọi Secret ở namespace hạ tầng | OPEN — PENDING SEPARATE APPROVAL |
| CI-03 | High | CI/CD | Mọi job deploy nhận token OIDC cùng `aud` | OPEN — PENDING SEPARATE APPROVAL |
| CI-04 | High | CI/CD | Role plan prod và staging chạy trên shared runner | OPEN — PENDING SEPARATE APPROVAL |
| F1 | High | Chart + Helmfile | Hook migrate pre-install bị default-deny chặn ở lần cài prod đầu tiên | OPEN — PENDING SEPARATE APPROVAL |
| F2 | High | Chart + Helmfile | `image.digest` dùng chung ghi đè tag của worker/job/cronjob | OPEN — PENDING SEPARATE APPROVAL |
| F3 | Medium | Chart + Helmfile | Merge sâu `env` sinh EnvVar không hợp lệ | OPEN |
| F4 | Medium | Chart + Helmfile | Ghi đè một phần `securityContext` làm mất các trường restricted | OPEN |
| F5 | Medium | Chart + Helmfile | Kiểm ownership namespace lúc parse bị vượt | OPEN |
| F6 | Medium | Chart + Helmfile | Staging không giống prod ở các kiểm soát quan trọng | OPEN |
| CI-02 | Medium | CI/CD | Gate shellcheck vẫn fail sau khi sửa CI-01 | PASS (LOCAL) — RUNTIME NOT TESTED |
| CI-05 | Medium | CI/CD | Diff có thể báo “không thay đổi” khi kubectl lỗi | OPEN |
| CI-06 | Medium | CI/CD | Health check và kiểm trạng thái release lỗi thì vẫn báo qua | OPEN |
| CI-07 | Medium | CI/CD | Apply hỏng giữa chừng để lại env nửa cũ nửa mới | OPEN |
| CI-08 | Medium | CI/CD | Gate placeholder prod bỏ sót values của app | PARTIAL — ADDITIONAL FAIL-OPEN CASES IDENTIFIED (prod placeholders themselves still open) |
| CI-09 | Medium | CI/CD | Quét bảo mật chỉ chạy trên render dev | OPEN |
| CI-10 | Medium | CI/CD | Provider `generic` không tách được credential plan và apply | OPEN |
| CI-11 | Medium | CI/CD | Không có job validate khi env có secret SOPS | OPEN |
| CI-12 | Medium | CI/CD | Ref platform pin theo tag; ref include và ref clone không được đối chiếu | OPEN |
| N3 | Medium | Bảo mật | Không giới hạn subject của RoleBinding trong namespace consumer | OPEN |
| N4 | Medium | Bảo mật | Consumer đặt được `externalIPs` (CVE-2020-8554) | OPEN |
| N5 | Medium | Bảo mật | Không ràng buộc hostname, bản ghi DNS, LoadBalancer của consumer | OPEN |
| N6 | Medium | Bảo mật | Không có NetworkPolicy ở 5 namespace hạ tầng | OPEN |
| N7 | Medium | Bảo mật | Chiếm trước tên namespace của repo khác | OPEN |
| N8 | Medium | Bảo mật | CODEOWNERS không bắt buộc review bảo mật cho file hàng rào | PARTIAL / PENDING — rules added; approval not enforced (no sections); real GitLab group names PENDING |
| F7 | Low | Chart + Helmfile | Không chặn cấu hình PDB/HPA vô lý | OPEN |
| F8 | Low | Chart + Helmfile | Meta key `installed` trong `release.yaml` đi thẳng vào Helmfile | OPEN |
| F9 | Low | Chart + Helmfile | Tài liệu lệch code | OPEN |
| CI-13 | Low | CI/CD | Không verify chữ ký chart | OPEN |
| CI-14 | Low | CI/CD | Pipeline phát hành thiếu bước | OPEN |
| CI-15 | Low | CI/CD | Pin công cụ và image chưa đủ | OPEN |
| CI-16 | Low | CI/CD | Duyệt prod dựa trên log; staging không protected | OPEN |
| CI-17 | Low | CI/CD | Deploy giữa các repo vào cùng cluster không tuần tự | OPEN |
| CI-18 | Low | CI/CD | Vệ sinh bash | OPEN |
| CI-19 | Low | CI/CD | `PLATFORM.md` còn mô tả thiết kế 4.x | OPEN |
| N9 | Low | Bảo mật | Tài liệu provider `generic` gợi ý ServiceAccount, khiến VAP không khớp | OPEN |
| N10 | Low | Bảo mật | VAP `resources: ["*"]` không gồm subresource | OPEN |
| N11 | Low | Bảo mật | Kiểm pod consumer hẹp hơn PSA baseline | OPEN |
| N12 | Low | Bảo mật | kube-prometheus-stack sinh token SA vĩnh viễn | OPEN |
| N13 | Low | Bảo mật | Kiểm role không gắn với repo | OPEN |
| N14 | Low | Bảo mật | Rule SOPS hạ tầng chỉ mã hóa `data\|stringData` | OPEN |

### Security critical / High — PENDING SEPARATE APPROVAL

Không sửa trong Wave 1. Bằng chứng và đề xuất gốc giữ nguyên trong [`AUDIT-2026-11-25.md` §5](AUDIT-2026-11-25.md#5-phát-hiện);
dưới đây chỉ thêm file có khả năng bị ảnh hưởng và lưu ý kỹ thuật.

| ID | Tóm tắt | Repo / file bị ảnh hưởng | Lưu ý kỹ thuật |
|---|---|---|---|
| N1 | Plan role từ nhánh MR đọc được Secret ở namespace hạ tầng | `k8s-platform/ci/templates/deploy-helmfile.yml` (`diff:dev` rules), `k8s-cluster-infra/rbac/platform-rbac.yaml.gotmpl` (`kp-app-reader` cho group plan), trust policy IAM `gitlab-<repo>-plan-dev` (ngoài repo) | Không đóng được chỉ vì không có binding `cluster-admin`: quyền đọc Secret đã đủ. Cần cả đổi CI (MR job không chạm cluster) lẫn RBAC |
| N2 | Secret `service-account-token` tạo token lâu dài cho SA của ESO | `k8s-cluster-infra/rbac/platform-vap.yaml.gotmpl`, `policy/vap-drafts/kp-system-namespace-guard.yaml`, `kp-workload-identity.yaml` | Chặn bằng VAP theo `type` và annotation `kubernetes.io/service-account.name`; cần test Kyverno case i1 chuyển từ pass → fail. Thay đổi bootstrap-policy tier: admin apply, duyệt riêng |
| CI-03 | `aud` OIDC dùng chung cho mọi job deploy | `deploy-helmfile.yml` (`.kp-deploy` `id_tokens`), trust policy IAM apply-prod (ngoài repo) | Chưa có remediation chừng nào chưa kiểm trust IAM thật (IAM chưa tồn tại). Đổi `aud` phải đi cùng đổi trust policy |
| CI-04 | `diff:staging/prod` (role plan-prod có `kms:Decrypt`) trên shared runner | `deploy-helmfile.yml` (`tags` của `diff:staging`, `diff:prod`) | Cần runner protected sẵn có; thay đổi template ảnh hưởng cả 3 repo consumer |
| F1 | Job migrate pre-install bị default-deny chặn ở lần cài prod đầu | `k8s-platform/charts/universal-app/templates/networkpolicy.yaml`, `job.yaml`; `k8s-deploy/environments/{staging,prod}.yaml`; `k8s-deploy/helmfile.yaml.gotmpl:166-168` | Chỉ lộ ở prod vì staging tắt defaultDeny (F6); sửa chart = bump version + test case |
| F2 | `image.digest` chung ghi đè tag của worker/job/cronjob | `k8s-platform/charts/universal-app/templates/_helpers.tpl:103-104,142` | Thay đổi hành vi chart: bump version, thêm example/test trong `tests/validate.sh` |
| CI-01 | (đã sửa source) | `scripts/verify.sh` | **Không** đồng nghĩa đường rollback 4.x đã được xác nhận hoạt động: `verify.sh` và pipeline 4.x chưa chạy |

### Residual risks

| Finding | Trạng thái | Bối cảnh kỹ thuật / việc còn lại |
|---|---|---|
| N1 | Not fixed | Đổi CI để MR job không chạm cluster; RBAC `kp-app-reader` cho group plan; trust IAM `plan-dev` |
| N2 | Not fixed | VAP chặn Secret `service-account-token`; Kyverno case i1 phải chuyển từ pass sang fail |
| CI-03 | Not fixed | Trust IAM `apply-prod`; IAM role chưa tồn tại nên chưa kiểm chứng được |
| CI-04 | Not fixed | Runner protected; review IAM role `plan-prod` |
| F1 | Not fixed | Chart/NetworkPolicy; cluster có thực thi NetworkPolicy hay không chưa kiểm |
| F2 | Not fixed | Sửa chart, bump version, thêm test |
| N8 | Partial / Pending | Xem [B.2](#b2-n8--chi-tiết-review) |
| CI-08 | Partial | Xem [B.1](#b1-ci-08--chi-tiết-review) |

Do CI-08 và N8 còn hạn chế như trên, mức bảo vệ thực tế **thấp hơn** mức mà bản report trước (2026-11-25) mô tả.

## E. Git status

`kubernetes/` không được git theo dõi (outer repo `~/Dylan`, branch `feat/devops-agent`, `git status` = `?? kubernetes/`
trước và sau). Vì vậy không có “modified/staged” theo git; thay đổi được đo bằng so sánh với backup.

- **Sửa (8):** `k8s-platform/scripts/{verify.sh,ci-helmfile.sh,verify-chart.sh,e2e.sh,validate-repo.sh}`,
  `k8s-cluster-infra/CODEOWNERS`, `k8s-deploy/CODEOWNERS`, `k8s-platform-service/CODEOWNERS`.
- **Thêm:** `k8s-platform/.shellcheckrc`, `k8s-platform/docs/AUDIT-2026-11-25.md`,
  `k8s-platform/docs/AUDIT-2026-11-25-REMEDIATION-WAVE-1.md`, `k8s-platform/docs/evidence/audit-2026-11-25/*`.
- **Thay đổi có sẵn của người dùng:** không có thay đổi nào khác trong `kubernetes/` (diff với backup chỉ gồm các file
  trên). Index/worktree của outer repo không bị đụng.
- **Backup:** `/Users/dylansmartbit.one/backups/kubernetes-2026-11-25-wave1` (ngoài git, ngoài scratchpad, không xóa).

## F. Cluster / production status

Có evidence (lệnh đã chạy được liệt kê đầy đủ ở mục C; không lệnh nào nhắm cluster):

- Không Helm apply/install/upgrade/uninstall, không helmfile diff/apply/sync.
- Không lệnh `kubectl` nào; không thay đổi cluster.
- Không thay đổi cấu hình production (`deploy/prod/`, `environments/prod.yaml`, `clusters/prod/`, `rbac/prod.yaml`
  giống backup).
- Không commit, không push, không GitLab pipeline.

## G. Recommendation

**READY WITH CONDITIONS.** Wave 1 dừng ở đây; không tự chuyển sang Wave 2. CI-01 (source) và CI-02 (local) có thể chấp
nhận; CI-08 và N8 là PARTIAL và cần một vòng sửa riêng, đã được duyệt, trước khi coi là xong.

### Dependencies và approval gates

Cần thông tin/quyền bên ngoài:
1. Tên nhóm GitLab thật cho `platform`, `security`, `prod-approvers` (`docs/PLACEHOLDERS.md`).
2. Bật và kiểm “Require approval from code owners” trên `main` của cả 4 repo.
3. Chạy GitLab pipeline để kiểm runtime CI-01/CI-02 (`shellcheck`, `platform:verify`) và `placeholders:prod`.
4. Review trust IAM cho CI-03, CI-04 và N1.
5. Kiểm F1, N2 và giả thuyết H3–H6 trên cluster thật.

Cần phê duyệt riêng trước khi làm:
- Remediation CI-08 (đề xuất ở [B.1](#b1-ci-08--chi-tiết-review)).
- Thay đổi CODEOWNERS cho N8 (đề xuất ở [B.2](#b2-n8--chi-tiết-review)).
- Sửa tài liệu ngoài report này, gồm lệch tài liệu đã biết: `docs/PLACEHOLDERS.md` (đoạn ngay sau dòng 45) và
  `validation-summary.md` / `ci-02-shellcheck-before-after.txt` (còn câu “EQUAL ×3” và mô tả CI-08 chưa cập nhật).
- Sửa comment `ci/templates/deploy-helmfile.yml:177` (ngoài phạm vi được duyệt; file này không được đổi).
- Giá trị thật cho `CHANGEME` trong `deploy/prod/orders-api/values.yaml` (gate CI-08 sẽ chặn prod tới khi xong).

## H. Review độc lập (2026-11-26)

Review chỉ-đọc: một reviewer không tham gia viết thay đổi đọc diff, backup và code trước, rồi mới đối chiếu với report
và evidence. Không file nào trong repo hay backup bị tạo/sửa; fixture và diff của reviewer nằm trong scratchpad.

### Diff integrity và phạm vi

- `diff -rq <backup> kubernetes`: **12 mục khác** = 8 file sửa (5 script + 3 CODEOWNERS), `.shellcheckrc` mới,
  `AUDIT-2026-11-25.md`, `AUDIT-2026-11-25-REMEDIATION-WAVE-1.md`, thư mục `evidence/`.
- `wave1-source.diff` đầy đủ và chính xác: áp diff (`patch -p1`) lên bản sao baseline cho ra đúng cây hiện tại.
- Quyền file giữ nguyên (script vẫn `-rwxr-xr-x`).
- Không có path ngoài phạm vi. Thay đổi source của Wave 1 không gồm production values, `rbac/prod.yaml`, VAP/RBAC,
  `deploy-helmfile.yml` hay chart.
- gitleaks: “no leaks found” trên evidence, hai báo cáo và `.shellcheckrc`.

### Documentation integrity

- `AUDIT-2026-11-25.md`: 42 finding (7 High, 19 Medium, 16 Low), 16 sơ đồ Mermaid; finding ID và sơ đồ khớp HTML gốc;
  12/12 kiểm tra tài liệu PASS.
- Cú pháp Mermaid **chưa kiểm độc lập** (không có `mmdc`).
- Mục 2.8 tách rõ phần đã kiểm bằng Kyverno và phần giả định; không khẳng định đã chạy trên cluster thật.
- 8 giả thuyết vẫn ở trạng thái chưa xác minh.

### Các điểm đã sửa trong report này

| # | Trước | Sau |
|---|---|---|
| 1 | Bảng B: “80 → 0” trong khi mục C và evidence ghi 81 | 81 → 0 (80 là số đếm sau riêng CI-01) |
| 2 | “9 test fixture” | 9 test case trên 7 fixture |
| 3 | “Chỉ 10 path dự kiến khác” | 12 mục khác, kèm phân loại |
| 4 | “EQUAL ×3” / “chứng minh tương đương” | Tương đương với dữ liệu hợp lệ đã test; SC2038 là cải thiện với tên có dấu cách |
| 5 | CI-08 “fail-closed khi grep lỗi”, status FIXED | Chỉ đúng với file không đọc được; có 6 trường hợp fail-open; status PARTIAL |
| 6 | N8 ngụ ý security luôn duyệt | Security chỉ có trong danh sách owner; approval chưa bắt buộc; status PARTIAL / PENDING |
| 7 | Trạng thái chung READY FOR REVIEW | READY WITH CONDITIONS |

### Baseline và trạng thái repository (đã kiểm độc lập)

- HEAD `d47ff8a`, branch `feat/devops-agent`, `git status` = `?? kubernetes/`, 0 file staged.
- Backup gốc: `/Users/dylansmartbit.one/backups/kubernetes-2026-11-25-wave1`; checksum 1.874 file khớp bản ghi lúc tạo
  backup; không có thay đổi nào sau khi tạo.
- Đường dẫn sai năm `kubernetes-2025-11-25-wave1` **không tồn tại**.
- Review không tạo file nào trong repo hay backup.
