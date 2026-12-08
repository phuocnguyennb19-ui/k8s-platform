# Phase 3.2 — Hồi quy bảo mật cuối (cấu hình đích đã render)

Mức: Static / Local (kyverno, `tests/policy-vap`) / Runtime (API server). **Không ca nào có Runtime ở phase này** — Local PASS không
được tính là Runtime PASS. Chi tiết từng ca Local: `tests/policy-vap/expected-results.{dev,staging}.md`.

| Test ID | Control | Identity | Operation | Kỳ vọng | Thực tế | Evidence | Mức | Status | Ghi chú |
|---|---|---|---|---|---|---|---|---|---|
| A1–A15, A19 | R1 / Control A | `kp:k8s-cluster-infra:apply`, `kp:k8s-deploy:apply` | create pods/deployments/statefulsets/daemonsets/replicasets/jobs/cronjobs/replicationcontrollers | Deny | Deny | expected-results | Local | PASS (local) / NOT TESTED (runtime) | UPDATE chưa thử |
| A16–A18, POS-* (18 workload) | Control A | infra, deploy | create workload hợp lệ | Allow | Allow | expected-results | Local | PASS (local) | |
| O1–O7, O10–O14, O16–O21, O23 | R1 gián tiếp | infra, deploy | create monitoring.coreos.com CR | Deny | Deny | expected-results | Local | PASS (local) / NOT TESTED | |
| O8, O9, O15, POS-CR | Operator hợp lệ | infra | create CR | Allow | Allow | expected-results | Local | PASS (local) | |
| O22, A20 | Reconcile controller | SA operator | CR / StatefulSet | không khớp | không khớp | expected-results | Local | PASS (local) | StatefulSet thật do operator tạo: NOT TESTED |
| R1–R4 (rbac-content) | R2 | infra, bootstrap | create clusterroles | Deny / không khớp | như kỳ vọng | expected-results | Local | PASS (local) | RBAC routine (Option C): NOT TESTED |
| C1–C15 | R3 / Control D | SA cainjector, infra | update VWC | Allow chỉ caBundle | như kỳ vọng | expected-results | Local | PASS (local) / NOT TESTED | PATCH kiểu khác: runtime |
| D1–D4 | R4 / Control D | SA cainjector, infra, bootstrap | update CRD | Deny conversion/storedVersions | như kỳ vọng | expected-results | Local | PASS (local) / NOT TESTED | |
| N1–N6, NU1–NU3 | R5 / Control C | infra, deploy, SA ESO, bootstrap | create/update namespaces | Deny / Allow | như kỳ vọng | expected-results | Local | PASS (local) / NOT TESTED | |
| P1–P5 | R5 / Control B | controller hệ thống | create pods (ns hạ tầng) | chỉ node-exporter host access | như kỳ vọng | expected-results | Local | PASS (local) / NOT TESTED | |
| S1–S6 | R6 | infra, SA cert-manager/ESO, SA hệ thống | create pods/deployments ở kube-system | Deny / không khớp | như kỳ vọng | expected-results | Local | PASS (local) / NOT TESTED | |
| M1–M4 | R6 | SA cert-manager | create pods | chỉ solver | như kỳ vọng | expected-results | Local | PASS (local) | |
| T-API-TOK-1 | R6 | SA ESO | create serviceaccounts/token (kube-system) | Deny | – | – | – | NOT TESTED | kyverno không mô phỏng subresource |
| T-API-CA-ROT | Control D | cert-manager | xoay CA sau thu hẹp RBAC | Allow | – | – | – | NOT TESTED | |
| T-API-REC-* | Bootstrap | bootstrap / break-glass | khôi phục 8 kịch bản | khôi phục | – | – | – | NOT TESTED | |
| E1–E10 | ESO CRD | bootstrap | install/uninstall/reinstall/upgrade | CRD + CR giữ | – | helm lint/template | Static | NOT TESTED (runtime) | migration cần `keep` làm bước đệm |
| T-API-PSA-* | Control B | – | workload chạy restricted | Running | – | analyzer tĩnh | Static | NOT TESTED (runtime) | |
| Hồi quy cũ (19 test + 37 ca VAP) | A + hardening | – | – | – | PASS (Phase 2, cấu hình hiện tại) | Phase 2 | Runtime (dry-run) | PASS trên cấu hình **hiện tại** | chạy lại trên cấu hình đích: NOT TESTED |

Kết luận: **không có bằng chứng runtime cho cấu hình đích**; cấu hình hiện tại vẫn FAIL R1–R6 (Phase 2).
