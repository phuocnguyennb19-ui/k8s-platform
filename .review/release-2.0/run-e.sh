#!/usr/bin/env bash
# Full check suite of section E (release 2.0). Usage: bash run-e.sh <out-dir> [baseline-2.0-render-dir]
# KUBECONFIG=/dev/null for everything (e2e on kind is a separate, explicit step). Never renders/builds/templates -e prod,
# never decrypts SOPS. Results: <out>/results.tsv (id, status, note) + one log per check.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
OUT="$1"; BASE20="${2:-}"
[[ ! -e "$OUT" ]] || { echo "$OUT exists" >&2; exit 2; }
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
P="$KROOT/k8s-platform"; CH="$P/charts/universal-app"
C141="$P/.review/chart-1.5/backup-1.4.1/universal-app"
R2="$P/.review/chart-2.0"
B141="$R2/baseline-1.4.1x/render"
MATRIX=(1.30.0 1.30.14 1.37.3)
res() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$OUT/results.tsv"; printf '%-28s %-8s %s\n' "$1" "$2" "$3"; }
: >"$OUT/results.tsv"

# ------------------------------------------------------------------ E1 chart
lint_rc=0
{ helm lint --strict "$CH" || lint_rc=1
  for f in "$CH"/examples/*.yaml; do
    if ! o="$(helm lint --strict "$CH" -f "$f" 2>&1)"; then
      grep -q 'which the target cluster does not serve' <<<"$o" && echo "$(basename "$f"): needs CRD API" || { echo "$o"; lint_rc=1; }
    else echo "$(basename "$f"): OK"; fi
  done; } >"$OUT/E1-lint.log" 2>&1
res E1.lint "$([[ $lint_rc == 0 ]] && echo PASS || echo FAIL)" "helm lint --strict chart + examples"
(cd "$CH" && bash tests/validate.sh "${MATRIX[@]}") >"$OUT/E1-validate.log" 2>&1; rc=$?
res E1.validate "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "$(grep -c '^PASS' "$OUT/E1-validate.log") PASS / $(grep -c '^FAIL ' "$OUT/E1-validate.log") FAIL (${MATRIX[*]})"
cv() { awk '/^version:/ { v = $2; gsub(/["\047]/, "", v); print v; exit }' "$1"; }
old="$(cv "$C141/Chart.yaml")"; new="$(cv "$CH/Chart.yaml")"; hi="$(printf '%s\n%s\n' "$old" "$new" | sort -V | tail -1)"
res E1.version-bump "$([[ "$old" != "$new" && "$hi" == "$new" ]] && echo PASS || echo FAIL)" "$old -> $new (logic of verify-chart.sh step_version_bump; no git base ref here)"

# ------------------------------------------------------------------ E2 render (+ consumers with patch 01 simulated)
SIM="$OUT/sim"; mkdir -p "$SIM"
for r in k8s-deploy k8s-cluster-infra k8s-platform-service; do
  rsync -a "${RSYNC_EX[@]}" "$KROOT/$r/" "$SIM/$r/"
  if ! grep -q 'carrierMode' "$SIM/$r/helmfile.yaml.gotmpl"; then
    (cd "$SIM/$r" && patch -s -p1 <"$R3/external-patches/$r--01-extraobjects-infrastructure-mode.patch") || echo "patch 01 failed on sim/$r" >>"$OUT/E2-render.log"
  fi
done
PATCHED_ROOT="$SIM" bash "$R2/render.sh" "$CH" "$OUT/render" >>"$OUT/E2-render.log" 2>&1
K8S_VERSIONS="1.30.0" bash "$R2/render.sh" "$C141" "$OUT/render-pin141" >"$OUT/E2-render-pin141.log" 2>&1
bash "$R2/kc.sh" "$OUT/render" >"$OUT/E1-kubeconform.log" 2>&1; rc=$?
sk="$(grep -o 'Skipped: [1-9][0-9]*' "$OUT/E1-kubeconform.log" | wc -l | tr -d ' ')"
res E1.kubeconform "$([[ $rc == 0 && $sk == 0 ]] && echo PASS || echo FAIL)" "$(grep -c '^PASS' "$OUT/E1-kubeconform.log") PASS, $(grep -c '^FAIL' "$OUT/E1-kubeconform.log") FAIL, skipped schemas $sk, failed renders not validated $(grep -c '^SKIP-FAILED-RENDER' "$OUT/E1-kubeconform.log")"
norm() { sed -E 's#helm.sh/chart: universal-app-[0-9][^ ]*#helm.sh/chart: universal-app-X#; s#/var/folders/[^ ]*/T/helmfile[0-9]+#<tmp>#g; s#\([0-9]+ bytes\)#(N bytes)#g; s#chart=[^ ]*universal-app#chart=<chart>#g' "$1"; }
cmpset() { # label base new -> errors(identity/selector) + list of files differing beyond the chart label
  local label=$1 base=$2 new=$3
  python3 -I "$R2/tool.py" compare "$base" "$new" >"$OUT/E2-compare-$label.log" 2>&1
  { for f in $(cd "$base" && find . -name '*.yaml' | sort); do
      [[ -f "$new/$f" ]] || { echo "ONLY-IN-BASE ${f#./}"; continue; }
      cmp -s <(norm "$base/$f") <(norm "$new/$f") || echo "DIFF ${f#./}"
    done; } >"$OUT/E2-normdiff-$label.txt"
  printf 'identity/selector errors %s, ok->failed %s, failed->ok %s, files differing beyond helm.sh/chart %s' \
    "$(grep -c '^IDENTITY\|^SELECTOR' "$OUT/E2-compare-$label.log")" "$(grep -c 'base=ok new=FAILED' "$OUT/E2-compare-$label.log")" \
    "$(grep -c 'base=FAILED new=ok' "$OUT/E2-compare-$label.log")" "$(wc -l <"$OUT/E2-normdiff-$label.txt" | tr -d ' ')"
}
for sub in examples fixtures consumers; do res "E2.$sub-vs-1.4.1" INFO "$(cmpset "$sub-141" "$B141/$sub" "$OUT/render/$sub")"; done
res E2.helmfile-vs-1.4.1 INFO "$(cmpset helmfile-141 "$B141/helmfile" "$OUT/render/helmfile")"
res E2.patched-vs-1.4.1 INFO "$(cmpset patched-141 "$B141/helmfile" "$OUT/render/helmfile-patched")"
res E2.pin141-vs-1.4.1 INFO "$(cmpset pin141 "$B141/helmfile" "$OUT/render-pin141/helmfile")"
if [[ -n "$BASE20" ]]; then
  for sub in examples fixtures consumers helmfile helmfile-patched; do res "E2.$sub-vs-2.0" INFO "$(cmpset "$sub-20" "$BASE20/$sub" "$OUT/render/$sub")"; done
  res E2.helmfile-vs-2.0patched INFO "$(cmpset helmfile-20p "$BASE20/helmfile-patched" "$OUT/render/helmfile")"
fi

# ------------------------------------------------------------------ E3 idempotency (second render of the same set)
PATCHED_ROOT="$SIM" bash "$R2/render.sh" "$CH" "$OUT/render2" >"$OUT/E3-render2.log" 2>&1
n=0; d=0
while IFS= read -r f; do n=$((n+1)); cmp -s <(norm "$OUT/render/$f") <(norm "$OUT/render2/$f") || { d=$((d+1)); echo "DIFF $f" >>"$OUT/E3-idempotency.txt"; }; done < <(cd "$OUT/render" && find . -name '*.yaml' | sort)
res E3.idempotency "$([[ $d == 0 ]] && echo PASS || echo FAIL)" "$n files rendered twice, $d differ (helmfile temp dir names in error text normalized)"

# ------------------------------------------------------------------ E4 policy
for env in dev staging; do
  (cd "$P" && bash tests/policy-vap/run.sh "$env") >"$OUT/E4-policy-vap-$env.log" 2>&1; rc=$?
  res "E4.policy-vap:$env" "$([[ $rc == 0 ]] && echo PASS || ([[ $rc == 2 ]] && echo BLOCKED || echo FAIL))" "tests/policy-vap/run.sh $env exit $rc; $(grep -E 'PASS|FAIL|OK|mismatch' "$OUT/E4-policy-vap-$env.log" | tail -1 | cut -c1-120)"
done
bash "$R3/policy-tests.sh" fence "$CH" "$OUT/E4-fence-2.0" >"$OUT/E4-fence-2.0.log" 2>&1; res E4.fence:chart-2.0 "$(tail -1 "$OUT/E4-fence-2.0.log" | cut -f1)" "$(tail -1 "$OUT/E4-fence-2.0.log" | cut -f2)"
bash "$R3/policy-tests.sh" fence "$C141" "$OUT/E4-fence-1.4.1" >"$OUT/E4-fence-1.4.1.log" 2>&1; res E4.fence:chart-1.4.1 "$(tail -1 "$OUT/E4-fence-1.4.1.log" | cut -f1)" "$(tail -1 "$OUT/E4-fence-1.4.1.log" | cut -f2)"
bash "$R3/policy-tests.sh" bootstrap "$CH" "$OUT/E4-bootstrap-2.0" >"$OUT/E4-bootstrap-2.0.log" 2>&1; res E4.bootstrap-vap:chart-2.0 "$(tail -1 "$OUT/E4-bootstrap-2.0.log" | cut -f1)" "$(tail -1 "$OUT/E4-bootstrap-2.0.log" | cut -f2)"
bash "$R3/policy-tests.sh" bootstrap "$C141" "$OUT/E4-bootstrap-1.4.1" >"$OUT/E4-bootstrap-1.4.1.log" 2>&1; res E4.bootstrap-vap:chart-1.4.1 "$(tail -1 "$OUT/E4-bootstrap-1.4.1.log" | cut -f1)" "$(tail -1 "$OUT/E4-bootstrap-1.4.1.log" | cut -f2)"
if [[ -f "$P/tests/second-layer/run.sh" ]]; then
  (cd "$P" && bash tests/second-layer/run.sh dev staging) >"$OUT/E4-second-layer.log" 2>&1; rc=$?
  res E4.second-layer "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "$(tail -1 "$OUT/E4-second-layer.log" | cut -c1-150)"
else
  res E4.second-layer N/A "tests/second-layer does not exist yet"
fi

# ------------------------------------------------------------------ E5 scripts (offline parts)
for r in k8s-deploy k8s-cluster-infra k8s-platform-service; do
  for chart in 2.0:"$CH" 1.4.1:"$C141"; do
    lbl="${chart%%:*}"; c="${chart#*:}"
    (cd "$KROOT/$r" && APP_CHART="$c" bash "$P/scripts/validate-repo.sh" dev staging) >"$OUT/E5-validate-repo-$r-$lbl.log" 2>&1; rc=$?
    sum="$(grep -cE '^ *PASS|\bPASS\b' "$OUT/E5-validate-repo-$r-$lbl.log") PASS-lines, $(grep -cE '^ *FAIL|\bFAIL\b' "$OUT/E5-validate-repo-$r-$lbl.log") FAIL-lines, $(grep -cE '\bSKIP\b' "$OUT/E5-validate-repo-$r-$lbl.log") SKIP-lines"
    res "E5.validate-repo:$r@$lbl" "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "exit $rc; $sum"
  done
done
VSTEPS="config-integrity,chart,toolchain,platform-version,env-schema,infra-secrets,sops:files,shellcheck"
for e in dev staging; do VSTEPS+=",list:$e,lint:$e,template:$e,assert:$e,policy:$e,readiness:$e,placeholders:$e,infra:$e"; done
(cd "$P" && bash scripts/verify.sh --only "$VSTEPS") >"$OUT/E5-verify-default.log" 2>&1; rc=$?
res E5.verify.sh:default-chart "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "exit $rc; $(grep -c '^PASS\| PASS ' "$OUT/E5-verify-default.log") PASS, $(grep -c '^FAIL\| FAIL ' "$OUT/E5-verify-default.log") FAIL, $(grep -c '^SKIP\| SKIP ' "$OUT/E5-verify-default.log") SKIP (dev/staging + offline global steps; discovery, sops:encrypt/decrypt, *:prod not run)"
(cd "$P" && APP_CHART="$C141" bash scripts/verify.sh --only "$VSTEPS") >"$OUT/E5-verify-1.4.1.log" 2>&1; rc=$?
res E5.verify.sh:APP_CHART=1.4.1 "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "exit $rc; $(grep -c '^PASS\| PASS ' "$OUT/E5-verify-1.4.1.log") PASS, $(grep -c '^FAIL\| FAIL ' "$OUT/E5-verify-1.4.1.log") FAIL, $(grep -c '^SKIP\| SKIP ' "$OUT/E5-verify-1.4.1.log") SKIP"
(cd "$P" && bash scripts/verify-chart.sh) >"$OUT/E5-verify-chart.log" 2>&1; rc=$?
res E5.verify-chart.sh "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "exit $rc (offline: $(grep -oE '(PASS|SKIP|FAIL) +[a-z-]+' "$OUT/E5-verify-chart.log" | tr '\n' ' '))"
(cd "$P" && bash scripts/check-config-integrity.sh "$P" "$P" "$KROOT/k8s-deploy/deploy") >"$OUT/E5-config-integrity.log" 2>&1; rc=$?
res E5.check-config-integrity "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "$(tail -1 "$OUT/E5-config-integrity.log")"
SH=(); while IFS= read -r l; do SH+=("$l"); done < <(cd "$P" && ls scripts/*.sh tests/policy-vap/run.sh tests/sops-age-roundtrip.sh charts/universal-app/tests/validate.sh tests/second-layer/run.sh 2>/dev/null)
(cd "$P" && shellcheck "${SH[@]}") >"$OUT/E5-shellcheck.log" 2>&1; rc=$?
res E5.shellcheck "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "${#SH[@]} scripts; $(grep -c '^In ' "$OUT/E5-shellcheck.log") finding(s)"

# ------------------------------------------------------------------ E6 e2e
if grep -q -- '--envs' "$P/scripts/e2e.sh"; then
  (cd "$P" && bash scripts/e2e.sh --offline-only --envs dev,staging) >"$OUT/E6-e2e-offline-2.0.log" 2>&1; rc=$?
  res E6.e2e-offline:chart-2.0 "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "exit $rc; $(grep -cE '^PASS|\| PASS' "$OUT/E6-e2e-offline-2.0.log") PASS-lines, $(grep -cE '^FAIL|\| FAIL' "$OUT/E6-e2e-offline-2.0.log") FAIL-lines"
  cp "$KROOT/.tmp/e2e/report.md" "$OUT/E6-e2e-offline-2.0.report.md" 2>/dev/null || true
  (cd "$P" && E2E_SRC_CHART="$C141" bash scripts/e2e.sh --offline-only --envs dev,staging) >"$OUT/E6-e2e-offline-1.4.1.log" 2>&1; rc=$?
  res E6.e2e-offline:chart-1.4.1 "$([[ $rc == 0 ]] && echo PASS || echo FAIL)" "exit $rc (rollback path, source chart 1.4.1)"
  cp "$KROOT/.tmp/e2e/report.md" "$OUT/E6-e2e-offline-1.4.1.report.md" 2>/dev/null || true
else
  res E6.e2e-offline NOT-RUN "scripts/e2e.sh --offline-only renders prod (no --envs option): forbidden"
fi
if command -v kind >/dev/null 2>&1; then res E6.e2e-kind TODO "kind present: run separately (B1)"; else res E6.e2e-kind SKIP "kind and k3d not installed (docker $(docker info --format '{{.ServerVersion}}' 2>/dev/null || echo unreachable)); not installed by this run"; fi

# ------------------------------------------------------------------ E7 other tests
res E7.sops-roundtrip NOT-RUN "tests/sops-age-roundtrip.sh: run by the user only (CLAUDE.md); no SOPS decryption in this run"
res E7.phase-3.3-connectivity NOT-RUN "tests/phase-3.3/connectivity, vap-warn-audit: need a cluster"
echo "done: $OUT/results.tsv"
