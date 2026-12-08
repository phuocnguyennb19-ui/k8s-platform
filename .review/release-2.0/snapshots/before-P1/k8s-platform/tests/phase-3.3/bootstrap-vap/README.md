# Regression F-2A-1 / F-2A-2 (Phase 3.3 Part 2a) — kyverno CLI, local

Kiểm VAP `kp-boundary-k8s-cluster-infra` (và `kp-boundary-k8s-deploy` cho một ca) của release `platform-vap` **đã render**.
Mức kiểm chứng: Local. Không phải bằng chứng API-server hay runtime.

```bash
cd k8s-cluster-infra
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev template --skip-deps \
  --output-dir /tmp/r/dev --output-dir-template '{{ .OutputDir }}/{{ .Release.Name }}'
cd ../k8s-platform/tests/phase-3.3/bootstrap-vap
python3 -I gen_cases.py /tmp/r/dev        # ghi policy/ (copy từ render), cases/, cases.tsv
```

Sau đó, với mỗi dòng trong `cases.tsv` (`id policy user expected why`), chạy:

```bash
kyverno apply policy/<policy>.yaml --resource cases/<id>.yaml --userinfo ctx/user-<infra|deploy|admin>.yaml --values-file ctx/values.yaml
```

Cách đọc kết quả:
- `fail` > 0 → deny;
- `pass` > 0 → allow;
- cả hai = 0 → skip (matchCondition không khớp).

`ctx/values.yaml` chứa các namespace hạ tầng lấy từ render `namespaces-infra`, cộng với `default`, `kube-system` và `kube-public`; đây là nguồn
cho `namespaceObject`.

Các file kết quả:
- `results.tsv`: dev, kỳ vọng so với thực tế.
- `results-baseline-policy.tsv`: cùng các ca, chạy với policy **trước khi sửa**; cho biết ca âm nào trước đây lọt qua.
- `results-staging-summary.txt`: kết quả cho staging.

Giới hạn:
- kyverno CLI chỉ mô phỏng CREATE.
- Các rule chỉ đọc `object`, nên UPDATE và PATCH đi cùng một nhánh. Điều này đúng theo cách viết rule nhưng chưa được chứng minh ở đây.
- Kiểm `oldObject` (bỏ nhãn owner khi UPDATE) dùng logic sẵn có, chưa được test.
