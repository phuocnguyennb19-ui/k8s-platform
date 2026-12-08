#!/usr/bin/env bash
# Proof of the rollout patches (P6) on copies: dev/staging renders only, never -e prod; prod changes are checked on the
# prod fixtures with helm template (tests/fixtures/deploy/prod). Usage: bash p6-verify.sh <out-dir>
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
OUT="$1"; [[ ! -e "$OUT" ]] || { echo "$OUT exists" >&2; exit 2; }; mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
P="$KROOT/k8s-platform"; CH="$P/charts/universal-app"; C141="$P/.review/chart-1.5/backup-1.4.1/universal-app"
RP="$R3/rollout-patches"; XP="$R3/external-patches"
row() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" | tee -a "$OUT/results.tsv"; }
norm() { sed -E 's#helm.sh/chart: universal-app-[0-9][^ ]*#helm.sh/chart: universal-app-X#' "$1"; }
copy() { # name -> fresh copies of the 3 consumer repos (current trees) with patch 01 applied if missing
  local d="$OUT/$1" r; mkdir -p "$d"
  for r in k8s-deploy k8s-cluster-infra k8s-platform-service; do
    rsync -a "${RSYNC_EX[@]}" "$KROOT/$r/" "$d/$r/"
    grep -q 'carrierMode\|infraValues' "$d/$r/helmfile.yaml.gotmpl" || (cd "$d/$r" && patch -s -p1 <"$XP/$r--01-extraobjects-infrastructure-mode.patch")
  done
  echo "$d"
}
render() { # root chart out -> one file per repo/env/selector (dev, staging)
  local root=$1 chart=$2 out=$3 env spec repo sel f; mkdir -p "$out"
  for env in dev staging; do
    for spec in "k8s-deploy:" "k8s-platform-service:" "k8s-cluster-infra:name=namespaces-infra" "k8s-cluster-infra:name=platform-rbac" "k8s-cluster-infra:name=platform-vap" "k8s-cluster-infra:name=cluster-issuers"; do
      repo="${spec%%:*}"; sel="${spec#*:}"; f="$out/$repo--$env${sel:+--${sel#name=}}.yaml"
      (cd "$root/$repo" && APP_CHART="$chart" helmfile -e "$env" ${sel:+--selector "$sel"} template --skip-deps >"$f" 2>"$f.err") || echo "RENDER-FAILED" >>"$f"
    done
  done
}
same() { # a b -> "identical" | list of differing files (helm.sh/chart normalized)
  local a=$1 b=$2 d="" f
  for f in $(cd "$a" && ls *.yaml); do cmp -s <(norm "$a/$f") <(norm "$b/$f") || d+="$f "; done
  [[ -z "$d" ]] && echo identical || echo "differs: $d"
}
apply() { # root patch-id -> apply <patch-id>.<repo>.patch to each repo of root that has one
  local root=$1 id=$2 r
  for r in k8s-deploy k8s-cluster-infra k8s-platform-service; do
    [[ ! -f "$RP/$id.$r.patch" ]] || (cd "$root/$r" && patch -s -p1 <"$RP/$id.$r.patch") || return 1
  done
}

REF="$(copy ref)"; render "$REF" "$CH" "$OUT/r-ref-2.0"; render "$REF" "$C141" "$OUT/r-ref-1.4.1"
row ref INFO "patch-01 copies: chart 2.0.0 renders $(grep -l RENDER-FAILED "$OUT"/r-ref-2.0/*.yaml 2>/dev/null | wc -l | tr -d ' ') failed of $(ls "$OUT"/r-ref-2.0/*.yaml | wc -l | tr -d ' ') (platform-service: no releases); chart 1.4.1: $(grep -l RENDER-FAILED "$OUT"/r-ref-1.4.1/*.yaml 2>/dev/null | wc -l | tr -d ' ') failed"

for id in 20-dev-2.0.0 30-staging-2.0.0; do
  D="$(copy "c-$id")"
  if apply "$D" "$id"; then
    env="${id#*-}"; env="${env%%-*}"
    v="$(cd "$D/k8s-deploy" && helmfile -e "$env" list --skip-deps --output json 2>/dev/null | yq -p json -r '[.[].version] | unique | join(",")')"
    render "$D" "$CH" "$OUT/r-$id"
    row "$id" "$([[ "$v" == 2.0.0 ]] && echo PASS || echo FAIL)" "applies; helmfile -e $env list: universal-app version '$v'; renders (APP_CHART=2.0.0) vs reference: $(same "$OUT/r-ref-2.0" "$OUT/r-$id")"
  else row "$id" FAIL "patch does not apply"; fi
done
D="$(copy c-10-40)"
if apply "$D" 10-prod-1.4.1 && apply "$D" 40-prod-2.0.0; then
  row 10+40 PASS "10 then 40 apply in order; prod pin: $(grep -h '^  version:' "$D"/k8s-deploy/environments/prod.yaml | tr -s ' ') (no -e prod run)"
else row 10+40 FAIL "patch 10 then 40 do not apply"; fi
D="$(copy c-50)"
if apply "$D" 50-remove-version-gate; then
  render "$D" "$CH" "$OUT/r-50-2.0"; render "$D" "$C141" "$OUT/r-50-1.4.1"
  row 50 PASS "applies; chart 2.0.0: $(same "$OUT/r-ref-2.0" "$OUT/r-50-2.0"); chart 1.4.1 (expected to break: gate removed): $(grep -l RENDER-FAILED "$OUT"/r-50-1.4.1/*.yaml | wc -l | tr -d ' ') failed render(s)"
else row 50 FAIL "patch does not apply"; fi
D="$(copy c-60)"
if apply "$D" 50-remove-version-gate && apply "$D" 60-checksum-salt; then
  render "$D" "$CH" "$OUT/r-60"
  row 60:no-salt-file PASS "50+60 apply; no environments/secrets/<env>.yaml: $(same "$OUT/r-ref-2.0" "$OUT/r-60")"
  cp "$D/k8s-deploy/environments/secrets/checksum-salt.template.yaml" "$D/k8s-deploy/environments/secrets/dev.yaml"
  msg="$(cd "$D/k8s-deploy" && helmfile -e dev list --skip-deps 2>&1 | grep -o 'environments/secrets/dev.yaml: chưa mã hóa SOPS.\{0,40\}' | head -1)"
  row 60:plaintext-refused "$([[ -n "$msg" ]] && echo PASS || echo FAIL)" "placeholder copied unencrypted to environments/secrets/dev.yaml -> helmfile refuses before any decryption: '$msg'"
  envs="$(cd "$D/k8s-deploy" && helmfile -e staging list --skip-deps >/dev/null 2>&1 && echo ok || echo failed)"
  row 60:env-discovery "$([[ "$envs" == ok ]] && echo PASS || echo FAIL)" "environments/secrets/ subdirectory does not become an environment (staging list: $envs)"
else row 60 FAIL "patch 50+60 do not apply"; fi

# prod 1.3.0 -> 1.4.1 on the prod fixtures only (helm template; no -e prod)
mkdir -p "$OUT/chart-1.3.0" && tar -xzf "$KROOT/audit/remediation/evidence/chart-1.3.0/universal-app-1.3.0.tgz" -C "$OUT/chart-1.3.0"
for f in "$P"/tests/fixtures/deploy/prod/*/values.yaml; do
  app="$(basename "$(dirname "$f")")"; ns="$(yq '.namespaceOverride // ""' "$f")"; [[ -n "$ns" && "$ns" != null ]] || ns="$app"
  helm template "$app" "$OUT/chart-1.3.0/universal-app" -n "$ns" --kube-version 1.30.0 --api-versions monitoring.coreos.com/v1 -f "$f" >"$OUT/prod-$app-1.3.0.yaml" 2>&1
  helm template "$app" "$C141" -n "$ns" --kube-version 1.30.0 --api-versions monitoring.coreos.com/v1 -f "$f" >"$OUT/prod-$app-1.4.1.yaml" 2>&1
  diff -u "$OUT/prod-$app-1.3.0.yaml" "$OUT/prod-$app-1.4.1.yaml" >"$OUT/prod-$app-1.3.0-to-1.4.1.diff"
  row "10:fixture-$app" INFO "1.3.0 -> 1.4.1: $(grep -c '^[-+][^-+]' "$OUT/prod-$app-1.3.0-to-1.4.1.diff") changed line(s): $(grep '^[-+][^-+]' "$OUT/prod-$app-1.3.0-to-1.4.1.diff" | sed -E 's/^([-+]) *([a-zA-Z0-9./_-]+):.*/\1\2/' | sort | uniq -c | tr -s ' ' | tr '\n' ';')"
done
echo "done: $OUT/results.tsv"
