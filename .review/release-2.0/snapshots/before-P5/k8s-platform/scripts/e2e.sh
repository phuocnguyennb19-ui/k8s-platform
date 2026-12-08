#!/usr/bin/env bash
# SC2329: scenarios run through "scenario_${id}" (run_scenario), cleanup through `trap cleanup EXIT`; the helpers are
# only called from those.
# shellcheck disable=SC2329
# End-to-end test of the deploy/<env>/<app>/ data + universal-app on a TEMPORARY local cluster (ARCHITECTURE §8.2).
# Data: DEPLOY_DIR, else ../k8s-deploy/deploy next to this repo, else the sample tests/fixtures/deploy/.
# Writes <workspace>/.tmp/e2e/report.md.
#
# Usage: scripts/e2e.sh [--offline-only] [--only id[,id...]] [--envs env[,env...]] [--tool kind|k3d] [-h]
#   ids: render a b c d e f g h i j k l   (default: all, always run in this order)
#   --offline-only  no cluster, no network: render dev/staging/prod with the e2e overlay, g, h,
#                   the render half of k (client-side checks) and of l; cluster scenarios -> SKIP
#   --envs          environments the render, g, h and k scenarios cover (default dev,staging,prod); dev,staging keeps a
#                   run away from prod
#   --tool          kind (default when installed) or k3d
#
# Exit: 0 = no FAIL · 1 = at least one FAIL · 2 = usage error · 3 = prerequisites missing (nothing done)
#
# Environment (optional):
#   HELM4_BIN             path to a Helm 4 binary for scenario l (unset -> SKIP)
#   E2E_KIND_NODE_IMAGE   default kindest/node:v1.30.13 (cluster = EKS 1.30 of the project)
#   E2E_K3S_IMAGE         default rancher/k3s:v1.30.14-k3s1
#   E2E_SRC_CHART         source of the chart copies (default charts/universal-app of this repo), e.g. a 1.x chart to
#                         test the rollback path
#
# universal-app >= 2.0.0 (D64): the namespaces release of the 4.x layout carries Namespaces through extraObjects and needs
# platform.extraObjects.mode=infrastructure. helmfile.yaml.gotmpl of this repo is frozen (rollback layout), so the copies
# made here get the version gate of the platform repos' patch 01 (enable_carrier_mode): on for a 2.x chart, off for 1.x.
#
# Safety: never touches ~/.kube. KUBECONFIG=<workspace>/.tmp/kubeconfig; guard_context runs before every
# cluster call (kubectl/helm/helmfile) and every call passes --context/--kube-context explicitly.
# Only a cluster named tmp-uapp-<suffix> created by this run is used, and a trap deletes it on
# exit (also on error or Ctrl-C) and records `kind get clusters` / `k3d cluster list` in the report.
# Works on a COPY of the repo in .tmp/e2e/; the originals are never modified.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WS="$(cd "${REPO_ROOT}/.." && pwd)"
TMP_DIR="${WS}/.tmp"
E2E_DIR="${TMP_DIR}/e2e"
# Copies: <copy>/ = k8s-platform (VALUES_DIR: clusters/<env>/infra/), <copy>/deploy/ = DEPLOY_DIR (<env>/<app>/) + the e2e test apps.
COPY="${E2E_DIR}/k8s-platform"
H_COPY="${E2E_DIR}/h/k8s-platform"
VALUES_SRC="$(cd "${VALUES_DIR:-${REPO_ROOT}}" && pwd)"
if [[ -n "${DEPLOY_DIR:-}" ]]; then
  DEPLOY_SRC="$(cd "${DEPLOY_DIR}" && pwd)"
elif [[ -d "${REPO_ROOT}/../k8s-deploy/deploy" ]]; then
  DEPLOY_SRC="$(cd "${REPO_ROOT}/../k8s-deploy/deploy" && pwd)"
else
  DEPLOY_SRC="${REPO_ROOT}/tests/fixtures/deploy"
fi
E2E_APPS="tests/fixtures/e2e/deploy"
H_APPS="tests/fixtures/e2e/h-new-app"
CHARTS="${E2E_DIR}/charts"
CHART_V100="${CHARTS}/1.0.0/universal-app"
CHART_V110="${CHARTS}/1.1.0/universal-app"
SRC_CHART="$(cd "${E2E_SRC_CHART:-${REPO_ROOT}/charts/universal-app}" && pwd)"
E2E_ENVS=(dev staging prod)
RENDER_DIR="${E2E_DIR}/rendered"
LOG_DIR="${E2E_DIR}/logs"
REPORT="${E2E_DIR}/report.md"
DETAILS="${E2E_DIR}/details.md.tmp"
GUARD_FLAG="${E2E_DIR}/GUARD_TRIPPED"
KUBECONFIG_PATH="${TMP_DIR}/kubeconfig"
CLUSTER_PREFIX="tmp-uapp-"

OV_DEPLOY="tests/fixtures/e2e/overlays/deploy"
OV_DRYRUN="tests/fixtures/e2e/overlays/dry-run"
SEL_LOCAL="chart=universal-app,source=local"

# ---------------------------------------------------------------- pinned versions (downloaded only in cluster mode)
KIND_NODE_IMAGE="${E2E_KIND_NODE_IMAGE:-kindest/node:v1.30.13}"
K3S_IMAGE="${E2E_K3S_IMAGE:-rancher/k3s:v1.30.14-k3s1}"
GATEWAY_API_VERSION="v1.3.0"
GATEWAY_API_URL="https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml"
PROM_OPERATOR_VERSION="v0.82.0"
SERVICEMONITOR_CRD_URL="https://raw.githubusercontent.com/prometheus-operator/prometheus-operator/${PROM_OPERATOR_VERSION}/example/prometheus-operator-crd/monitoring.coreos.com_servicemonitors.yaml"
INGRESS_NGINX_REPO="https://kubernetes.github.io/ingress-nginx"
# ingress-nginx and ESO versions come from $VALUES_DIR/clusters/dev/infra/<name>/release.yaml (the cluster e2e mirrors).
INGRESS_NGINX_VERSION=""
ESO_VERSION=""
ESO_CRD_URL=""
PROBE_IMAGE="docker.io/busybox:1.37.0"

ALL_IDS="render a b c d e f g h i j k l"
CLUSTER_ONLY_IDS="a b c d e f i j"

MODE="cluster"
ONLY=""
TOOL="${E2E_CLUSTER_TOOL:-}"
SUFFIX="$(date +%m%d%H%M%S)"
CLUSTER="${CLUSTER_PREFIX}${SUFFIX}"
KCTX=""
CLUSTER_ATTEMPTED=0
DEPLOYED=0
APPLY_SEL="group=apps"
HF_HELM_BIN=""
STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# ---------------------------------------------------------------- output helpers
ROWS=()
FAILS=0
SKIPS=0
PASSES=0
SCN_ID=""
SCN_LOG="/dev/null"
SCN_CMDS="/dev/null"
SCN_ROWS_FILE="/dev/null"
SCN_ROWS=0
SCN_FAILED=0

log() { printf '==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
oneline() { tr '\n|' ' /' | sed 's/  */ /g; s/ $//'; }

result() { # row-id STATUS evidence
  local ev
  ev="$(printf '%s' "$3" | oneline)"
  ROWS+=("$(printf '| %-28s | %-4s | %s |' "$1" "$2" "${ev}")")
  case "$2" in
    PASS) PASSES=$((PASSES + 1)) ;;
    FAIL) FAILS=$((FAILS + 1)); SCN_FAILED=1 ;;
    SKIP) SKIPS=$((SKIPS + 1)) ;;
  esac
  SCN_ROWS=$((SCN_ROWS + 1))
  printf '    [%s] %s: %s\n' "$2" "$1" "${ev}"
  # shellcheck disable=SC2016 # backticks are Markdown code spans in the report, not command substitution
  printf -- '- **%s** `%s`: %s\n' "$2" "$1" "${ev}" >>"${SCN_ROWS_FILE}"
}

note_cmd() { printf '%s\n' "$*" >>"${SCN_CMDS}"; }
# kc/hm/hm4/hf record their real command line themselves; everything else is recorded here.
note_unless_wrapper() { case "$1" in kc | hm | hm4 | hf) ;; *) note_cmd "$*" ;; esac; }
x() { # logged command: stdout+stderr -> scenario log
  note_unless_wrapper "$@"
  log "$*"
  "$@" >>"${SCN_LOG}" 2>&1
}
cap() { # captured command: stdout returned, stderr -> scenario log
  note_unless_wrapper "$@"
  "$@" 2>>"${SCN_LOG}"
}
poll() { # seconds cmd... -> 0 once cmd succeeds
  local end=$(($(date +%s) + $1))
  shift
  while true; do
    if "$@" >>"${SCN_LOG}" 2>&1; then return 0; fi
    if [[ $(date +%s) -ge ${end} ]]; then return 1; fi
    sleep 3
  done
}
rel() { printf '%s' "${1#"${WS}"/}"; }

# ---------------------------------------------------------------- guards
die_guard() {
  printf 'GUARD: %s — stopping before any cluster call\n' "$1" >&2
  mkdir -p "${E2E_DIR}" && printf '%s\n' "$1" >"${GUARD_FLAG}"
  exit 1
}

# Before EVERY kubectl/helm/helmfile call in cluster mode. Exits (and flags the main shell) on mismatch.
guard_context() {
  [[ "${MODE}" == "cluster" ]] || die_guard "cluster call attempted in --offline-only mode"
  [[ "${KUBECONFIG:-}" == "${KUBECONFIG_PATH}" ]] || die_guard "KUBECONFIG='${KUBECONFIG:-}' is not ${KUBECONFIG_PATH}"
  [[ -s "${KUBECONFIG_PATH}" ]] || die_guard "${KUBECONFIG_PATH} missing or empty"
  local cur server
  cur="$(kubectl config current-context --kubeconfig "${KUBECONFIG_PATH}" 2>/dev/null)" || die_guard "no current-context in ${KUBECONFIG_PATH}"
  [[ "${cur}" == "${KCTX}" ]] || die_guard "current-context '${cur}' != expected '${KCTX}'"
  case "${cur}" in
    kind-"${CLUSTER_PREFIX}"* | k3d-"${CLUSTER_PREFIX}"*) ;;
    *) die_guard "context '${cur}' lacks prefix kind-/k3d-${CLUSTER_PREFIX}" ;;
  esac
  server="$(kubectl config view --kubeconfig "${KUBECONFIG_PATH}" --context "${KCTX}" --minify \
    -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null)" || die_guard "cannot read server URL"
  case "${server}" in
    https://127.0.0.1:* | https://localhost:* | https://0.0.0.0:*) ;;
    *) die_guard "server '${server}' is not a local loopback URL" ;;
  esac
}

# Offline calls (helmfile/helm template, list): no kubeconfig at all, network blackholed.
guard_offline() {
  [[ "${KUBECONFIG:-}" == "/dev/null" ]] || die_guard "offline call with KUBECONFIG='${KUBECONFIG:-}'"
}

kc() {
  guard_context
  note_cmd "kubectl --context ${KCTX} $*"
  kubectl --kubeconfig "${KUBECONFIG_PATH}" --context "${KCTX}" "$@"
}
hm() {
  guard_context
  note_cmd "helm --kube-context ${KCTX} $*"
  helm --kubeconfig "${KUBECONFIG_PATH}" --kube-context "${KCTX}" "$@"
}
hm4() {
  guard_context
  note_cmd "${HELM4_BIN} --kube-context ${KCTX} $*"
  "${HELM4_BIN}" --kubeconfig "${KUBECONFIG_PATH}" --kube-context "${KCTX}" "$@"
}

# helmfile on a repo copy. chart = "local" (APP_CHART=1.0.0 copy) or a state-values file
# (appChart.chart/version, APP_CHART unset). overlay = dir relative to the copy, or "-".
hf() { # dir env overlay chart helmfile-args...
  local dir="$1" env="$2" overlay="$3" chart="$4"
  shift 4
  local -a args
  args=(--state-values-file "${dir}/tests/fixtures/e2e/state-values.yaml")
  local app_chart="${CHART_V100}"
  if [[ "${chart}" != "local" ]]; then
    args+=(--state-values-file "${chart}")
    app_chart=""
  fi
  if [[ -n "${HF_HELM_BIN}" ]]; then args+=(--helm-binary "${HF_HELM_BIN}"); fi
  if [[ "${MODE}" == "cluster" ]]; then
    guard_context
    args+=(--kube-context "${KCTX}" --state-values-set "environment.kubeContext=${KCTX}")
  else
    guard_offline
  fi
  [[ "${overlay}" != "-" ]] || overlay=""
  note_cmd "(cd $(rel "${dir}") && $([[ -n ${overlay} ]] && printf 'E2E_OVERLAY_DIR=%s ' "${overlay}")$([[ -n ${app_chart} ]] && printf 'APP_CHART=%s ' "$(rel "${app_chart}")")helmfile ${args[*]} -e ${env} $*)"
  (
    cd "${dir}"
    unset APP_CHART E2E_OVERLAY_DIR
    export VALUES_DIR="${dir}" DEPLOY_DIR="${dir}/deploy"
    if [[ -n "${app_chart}" ]]; then export APP_CHART="${app_chart}"; fi
    if [[ -n "${overlay}" ]]; then export E2E_OVERLAY_DIR="${overlay}"; fi
    exec helmfile "${args[@]}" -e "${env}" "$@" </dev/null
  )
}

# ---------------------------------------------------------------- prerequisites (no side effects)
PREREQ_MISSING=0
prereq_tool() { # tool install-hint
  if ! have "$1"; then
    printf 'SKIP prereq: missing %s — install: %s\n' "$1" "$2"
    PREREQ_MISSING=$((PREREQ_MISSING + 1))
  fi
}

check_prereqs() {
  prereq_tool helm "brew install helm"
  prereq_tool helmfile "brew install helmfile"
  prereq_tool yq "brew install yq"
  prereq_tool rsync "macOS built-in / apt-get install rsync"
  if [[ "${MODE}" == "offline" ]]; then return 0; fi
  if [[ -z "${TOOL}" ]]; then
    if have kind; then TOOL=kind; elif have k3d; then TOOL=k3d; fi
  fi
  case "${TOOL}" in
    kind) prereq_tool kind "brew install kind (or: go install sigs.k8s.io/kind@latest)" ;;
    k3d) prereq_tool k3d "brew install k3d" ;;
    "")
      printf 'SKIP prereq: missing kind or k3d — install: brew install kind (preferred) or brew install k3d\n'
      PREREQ_MISSING=$((PREREQ_MISSING + 1))
      ;;
    *) printf 'error: --tool must be kind or k3d\n' >&2; exit 2 ;;
  esac
  prereq_tool kubectl "brew install kubectl"
  prereq_tool docker "Docker Desktop, or: brew install colima docker && colima start"
  prereq_tool age-keygen "brew install age"
  prereq_tool sops "brew install sops"
  if have helm; then
    local plugins p
    plugins="$(KUBECONFIG=/dev/null helm plugin list 2>/dev/null | awk 'NR > 1 {print $1}')"
    for p in diff secrets; do
      if ! printf '%s\n' "${plugins}" | grep -qx "${p}"; then
        printf 'SKIP prereq: missing helm plugin %s — install: helm plugin install %s\n' "${p}" \
          "$([[ ${p} == diff ]] && echo https://github.com/databus23/helm-diff || echo https://github.com/jkroepke/helm-secrets)"
        PREREQ_MISSING=$((PREREQ_MISSING + 1))
      fi
    done
  fi
  if [[ ${PREREQ_MISSING} -eq 0 ]] && ! docker info >/dev/null 2>&1; then
    printf 'SKIP prereq: docker daemon not reachable — start Docker Desktop / colima, then rerun\n'
    PREREQ_MISSING=$((PREREQ_MISSING + 1))
  fi
}

# ---------------------------------------------------------------- environment
isolate_env() {
  mkdir -p "${TMP_DIR}/helm/cache" "${TMP_DIR}/helm/config" "${TMP_DIR}/helmfile-cache"
  export HELM_CACHE_HOME="${TMP_DIR}/helm/cache"
  export HELM_CONFIG_HOME="${TMP_DIR}/helm/config"
  export HELM_REPOSITORY_CONFIG="${TMP_DIR}/helm/config/repositories.yaml"
  export HELM_REPOSITORY_CACHE="${TMP_DIR}/helm/cache/repository"
  export HELM_REGISTRY_CONFIG="${TMP_DIR}/helm/config/registry/config.json"
  export HELMFILE_CACHE_HOME="${TMP_DIR}/helmfile-cache"
  if [[ "${MODE}" == "offline" ]]; then
    local blackhole="http://127.0.0.1:9"
    export HTTP_PROXY="${blackhole}" HTTPS_PROXY="${blackhole}" ALL_PROXY="${blackhole}"
    export http_proxy="${blackhole}" https_proxy="${blackhole}" all_proxy="${blackhole}"
    export NO_PROXY="" no_proxy=""
  fi
}

infra_chart_version() { # infra release name -> chartVersion from $VALUES_DIR/clusters/dev/infra/<name>/release.yaml
  yq -r '.chartVersion' "${VALUES_SRC}/clusters/dev/infra/$1/release.yaml"
}

# The version gate of the platform repos' patch 01 (D64), inserted into a COPY of the frozen 4.x helmfile: the namespaces
# release gets platform.extraObjects.mode=infrastructure when the chart is 2.x (local chart: its schema declares the key;
# pinned chart: version >= 2.0.0), nothing with a 1.x chart. Fails when an anchor is missing (helmfile changed).
enable_carrier_mode() { # copy-dir
  local f="$1/helmfile.yaml.gotmpl" tmp="$1/helmfile.yaml.gotmpl.e2e"
  grep -q 'E2E_OVERLAY_DIR adds <dir>/common.yaml' "${f}" || { printf 'error: carrier-mode anchor 1 missing in %s\n' "${f}" >&2; return 1; }
  # shellcheck disable=SC2016 # template text, not shell expansions
  [[ "$(grep -c '^          {{- toYaml $objects | nindent 10 }}$' "${f}")" == 1 ]] || { printf 'error: carrier-mode anchor 2 missing in %s\n' "${f}" >&2; return 1; }
  # shellcheck disable=SC2016 # template text, not shell expansions
  awk '
    /E2E_OVERLAY_DIR adds <dir>\/common.yaml/ && !g {
      print "{{- /* scripts/e2e.sh (copy only): version gate of patch 01 (D64). */}}"
      print "{{- $e2eCarrier := false }}{{- $e2eChartDir := \"\" }}"
      print "{{- if env \"APP_CHART\" }}{{ $e2eChartDir = env \"APP_CHART\" }}{{ else if or (hasPrefix \".\" $acChart) (hasPrefix \"/\" $acChart) }}{{ $e2eChartDir = $acChart }}{{ end }}"
      print "{{- if $e2eChartDir }}"
      print "  {{- $e2eSchema := readFile (printf \"%s/values.schema.json\" $e2eChartDir) | fromJson }}"
      print "  {{- $e2eCarrier = hasKey (dig \"properties\" \"platform\" \"properties\" dict $e2eSchema) \"extraObjects\" }}"
      print "{{- else if $acVersion }}"
      print "  {{- $e2eCarrier = ge (semver $acVersion).Major 2 }}"
      print "{{- end }}"
      g = 1
    }
    { print }
    /^          \{\{- toYaml \$objects \| nindent 10 \}\}$/ {
      print "      {{- if $e2eCarrier }}"
      print "      - {\"platform\": {\"extraObjects\": {\"mode\": \"infrastructure\"}}}"
      print "      {{- end }}"
    }' "${f}" >"${tmp}" && mv "${tmp}" "${f}"
}

prepare_copy() {
  rm -rf "${E2E_DIR}"
  mkdir -p "${E2E_DIR}" "${RENDER_DIR}" "${LOG_DIR}"
  : >"${DETAILS}"
  rsync -a --exclude '.verify/' --exclude 'rendered/' --exclude '*.dec' --exclude '*.dec.yaml' \
    "${REPO_ROOT}/" "${COPY}/"
  enable_carrier_mode "${COPY}"
  rsync -a --exclude '.verify/' --exclude '*.dec' --exclude '*.dec.yaml' "${DEPLOY_SRC}/" "${COPY}/deploy/"
  mkdir -p "${CHARTS}/1.0.0" "${CHARTS}/1.1.0"
  rsync -a "${SRC_CHART}/" "${CHART_V100}/"
  rsync -a "${SRC_CHART}/" "${CHART_V110}/"
  # Pin each copy to the version named by its directory: the source chart may already be past 1.0.0, and scenario g only
  # proves per-env selection when the two copies carry different versions.
  yq -i '.version = "1.0.0"' "${CHART_V100}/Chart.yaml"
  yq -i '.version = "1.1.0"' "${CHART_V110}/Chart.yaml"
  # Test-only apps, never in the real deploy/ (only orders-api is), laid out like it (deploy/<env>/<app>/):
  # e2e-sts/e2e-ds (scenario c, dev only), debug-tools (b/d: in-cluster client, dev only), report-cron (c: CronJob),
  # payments-api (d/g/j/l: ServiceMonitor, rollback, Helm 4). Each backs a scenario assertion.
  # e2e-hello is not copied here: scenario h adds it to prove auto-discovery.
  rsync -a "${COPY}/${E2E_APPS}/" "${COPY}/deploy/"
  INGRESS_NGINX_VERSION="$(infra_chart_version ingress-nginx)"
  ESO_VERSION="v$(infra_chart_version external-secrets)"
  ESO_CRD_URL="https://raw.githubusercontent.com/external-secrets/external-secrets/${ESO_VERSION}/deploy/crds/bundle.yaml"
}

# orders-api secret: throwaway age key in .tmp, real .sops.yaml path rules with KMS removed, encrypt only.
prepare_sops() {
  local key="${E2E_DIR}/age/key.txt" pub
  mkdir -p "${E2E_DIR}/age"
  (umask 077 && age-keygen -o "${key}" 2>/dev/null)
  pub="$(age-keygen -y "${key}")"
  PUB="${pub}" yq '.creation_rules |= map(del(.kms) | .age = strenv(PUB))' "${REPO_ROOT}/.sops.yaml" >"${COPY}/.sops.yaml"
  cp "${COPY}/tests/fixtures/e2e/orders-api.secrets-dev.template.yaml" "${COPY}/deploy/dev/orders-api/secrets.yaml"
  (cd "${COPY}" && env -u SOPS_KMS_ARN -u SOPS_PGP_FP -u SOPS_AGE_RECIPIENTS \
    sops encrypt --config .sops.yaml --in-place deploy/dev/orders-api/secrets.yaml)
  [[ "$(yq -r '.secret.stringData.DB_PASSWORD' "${COPY}/deploy/dev/orders-api/secrets.yaml")" == ENC\[* ]] || return 1
  export SOPS_AGE_KEY_FILE="${key}"
}

# ---------------------------------------------------------------- cluster lifecycle
cluster_list() {
  if [[ "${TOOL}" == "kind" ]]; then kind get clusters 2>&1 || true; else k3d cluster list 2>&1 || true; fi
}

cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  set +e
  {
    printf '\n## Cluster cleanup\n\n'
    if [[ "${CLUSTER_ATTEMPTED}" -eq 1 ]]; then
      log "deleting temp cluster ${CLUSTER} (${TOOL})" >&2
      if [[ "${TOOL}" == "kind" ]]; then
        # shellcheck disable=SC2016 # Markdown code span in the report
        printf -- '- `kind delete cluster --name %s --kubeconfig %s`\n' "${CLUSTER}" "$(rel "${KUBECONFIG_PATH}")"
        kind delete cluster --name "${CLUSTER}" --kubeconfig "${KUBECONFIG_PATH}" 2>&1 | sed 's/^/  /'
      else
        # shellcheck disable=SC2016 # Markdown code span in the report
        printf -- '- `k3d cluster delete %s`\n' "${CLUSTER}"
        k3d cluster delete "${CLUSTER}" 2>&1 | sed 's/^/  /'
      fi
      rm -f "${KUBECONFIG_PATH}"
      # shellcheck disable=SC2016 # Markdown code spans/fence in the report
      printf -- '- After delete, `%s` printed:\n\n```\n%s\n```\n' \
        "$([[ ${TOOL} == kind ]] && echo 'kind get clusters' || echo 'k3d cluster list')" "$(cluster_list)"
      if cluster_list | grep -q "${CLUSTER}"; then
        printf -- '- **WARNING: %s still listed — delete it manually.**\n' "${CLUSTER}"
      else
        printf -- '- %s no longer listed: deleted.\n' "${CLUSTER}"
      fi
    else
      printf -- '- No cluster was created by this run (%s).\n' "$([[ ${MODE} == offline ]] && echo '--offline-only' || echo 'stopped before creation')"
    fi
  } >>"${DETAILS}" 2>&1
  finalize_report "${rc}"
  exit "${rc}"
}

setup_cluster() {
  KCTX="${TOOL}-${CLUSTER}"
  export KUBECONFIG="${KUBECONFIG_PATH}"
  rm -f "${KUBECONFIG_PATH}"
  local stale
  stale="$(cluster_list | grep "^${CLUSTER_PREFIX}" || true)"
  [[ -z "${stale}" ]] || result setup:stale-clusters SKIP "older temp clusters exist (not touched): ${stale} — delete with: ${TOOL} delete cluster(s) <name>"
  CLUSTER_ATTEMPTED=1
  if [[ "${TOOL}" == "kind" ]]; then
    x kind create cluster --name "${CLUSTER}" --config "${COPY}/tests/fixtures/e2e/kind-config.yaml" \
      --image "${KIND_NODE_IMAGE}" --kubeconfig "${KUBECONFIG_PATH}" --wait 180s || return 1
  else
    x k3d cluster create "${CLUSTER}" --servers 1 --agents 3 --image "${K3S_IMAGE}" \
      --kubeconfig-update-default=false --kubeconfig-switch-context=false \
      --k3s-arg "--disable=traefik@server:*" --wait --timeout 180s || return 1
    note_cmd "k3d kubeconfig get ${CLUSTER} > $(rel "${KUBECONFIG_PATH}")"
    (umask 077 && k3d kubeconfig get "${CLUSTER}" >"${KUBECONFIG_PATH}") || return 1
  fi
  guard_context
  local nodes n i=0 zones=(a b c)
  nodes="$(cap kc get nodes -l '!node-role.kubernetes.io/control-plane' -o name)" || return 1
  for n in ${nodes}; do
    set -- "${zones[@]}"
    shift $((i % 3))
    x kc label "${n}" "topology.kubernetes.io/zone=e2e-zone-$1" --overwrite || return 1
    i=$((i + 1))
  done
  x kc apply --server-side -f "${GATEWAY_API_URL}" || return 1
  x kc apply --server-side -f "${SERVICEMONITOR_CRD_URL}" || return 1
  x kc apply --server-side -f "${ESO_CRD_URL}" || return 1
  x kc wait --for=condition=Established --timeout=90s crd/httproutes.gateway.networking.k8s.io \
    crd/servicemonitors.monitoring.coreos.com crd/externalsecrets.external-secrets.io \
    crd/secretstores.external-secrets.io || return 1
  x hm upgrade --install ingress-nginx ingress-nginx --repo "${INGRESS_NGINX_REPO}" \
    --version "${INGRESS_NGINX_VERSION}" -n ingress-nginx --create-namespace \
    -f "${COPY}/tests/fixtures/e2e/ingress-nginx-values.yaml" --wait --timeout 300s || return 1
  local server
  server="$(kubectl config view --kubeconfig "${KUBECONFIG_PATH}" --context "${KCTX}" --minify -o jsonpath='{.clusters[0].cluster.server}')"
  result setup:cluster PASS "${TOOL} ${CLUSTER} context=${KCTX} server=${server} nodes=$(printf '%s' "${nodes}" | wc -w | tr -d ' ') workers labelled e2e-zone-a/b/c; CRDs: Gateway API ${GATEWAY_API_VERSION}, ServiceMonitor ${PROM_OPERATOR_VERSION}, ESO ${ESO_VERSION}; ingress-nginx ${INGRESS_NGINX_VERSION}"
}

# Dev deploy shared by scenarios that need running workloads (a runs it explicitly).
APPLY_SEL_DONE=0
apply_selector() {
  [[ "${APPLY_SEL_DONE}" -eq 0 ]] || return 0
  APPLY_SEL_DONE=1
  APPLY_SEL="group=apps"
}

deploy_dev() {
  if [[ "${DEPLOYED}" -eq 1 ]]; then return 0; fi
  apply_selector
  # createNamespace is false (AUDIT F-05): the infra release `namespaces` creates every namespace first.
  x hf "${COPY}" dev "${OV_DEPLOY}" local -l app=namespaces apply --skip-deps --suppress-secrets || return 1
  x hf "${COPY}" dev "${OV_DEPLOY}" local -l "${APPLY_SEL}" apply --skip-deps --suppress-secrets || return 1
  DEPLOYED=1
}

ensure_deployed() {
  [[ "${DEPLOYED}" -eq 1 ]] && return 0
  if ! deploy_dev; then
    result "${SCN_ID}:deploy" FAIL "helmfile -e dev apply failed — see $(rel "${SCN_LOG}")"
    return 1
  fi
}

# ---------------------------------------------------------------- render checks (offline-capable)
render_env() { # env -> file (dev: deploy overlay; staging/prod: dry-run overlay)
  local env="$1" ov="${OV_DRYRUN}" out="${RENDER_DIR}/$1.yaml"
  [[ "${env}" != "dev" ]] || ov="${OV_DEPLOY}"
  log "render ${env} -> $(rel "${out}")"
  hf "${COPY}" "${env}" "${ov}" local -l "${SEL_LOCAL}" template --skip-deps --skip-refresh >"${out}" 2>>"${SCN_LOG}"
}

images_of() { # rendered file -> unique images
  yq ea -r '.. | select(tag == "!!map" and has("containers")) | ((.containers // []) + (.initContainers // []))[] | .image' "$1" |
    grep -v '^---$' | sort -u
}

insecure_containers() { # rendered file -> containers not runAsNonRoot + readOnlyRootFilesystem
  # shellcheck disable=SC2016 # $p is a yq variable, not a shell expansion
  yq ea -r '.. | select(tag == "!!map" and has("containers")) | . as $p
    | ((.containers // []) + (.initContainers // []))[]
    | select(((.securityContext.runAsNonRoot // $p.securityContext.runAsNonRoot // false) != true)
        or ((.securityContext.readOnlyRootFilesystem // false) != true)) | .name' "$1" | grep -v '^---$' || true
}

scenario_render() {
  local env out n imgs bad insecure ph
  for env in "${E2E_ENVS[@]}"; do
    out="${RENDER_DIR}/${env}.yaml"
    if ! render_env "${env}"; then
      result "render:${env}" FAIL "helmfile template failed — see $(rel "${SCN_LOG}")"
      continue
    fi
    n="$(yq ea '[.] | length' "${out}" | tail -1)"
    imgs="$(images_of "${out}")"
    bad="$(printf '%s\n' "${imgs}" | grep -E 'CHANGEME-|:latest$|^[^:@]+$' || true)"
    insecure="$(insecure_containers "${out}")"
    ph="$(grep -c 'CHANGEME-' "${out}" || true)"
    local problems=""
    [[ -z "${bad}" ]] || problems="${problems} bad images: ${bad};"
    [[ -z "${insecure}" ]] || problems="${problems} containers without runAsNonRoot+readOnlyRootFilesystem: ${insecure};"
    if [[ "${env}" == "dev" ]]; then
      [[ "${ph}" == "0" ]] || problems="${problems} ${ph} CHANGEME- left in dev render;"
      local eso sw jw
      eso="$(yq ea -r 'select(.kind == "ExternalSecret" or .kind == "SecretStore") | .kind' "${out}" | grep -v '^---$' || true)"
      [[ -z "${eso}" ]] || problems="${problems} ESO objects still in dev render;"
      sw="$(yq ea -r 'select(.kind == "Secret" and .metadata.name == "orders-api-db") | .metadata.annotations["helm.sh/hook-weight"]' "${out}" | grep -v '^---$' || true)"
      jw="$(yq ea -r 'select(.kind == "Job" and .metadata.name == "orders-api-migrate") | .metadata.annotations["helm.sh/hook-weight"]' "${out}" | grep -v '^---$' || true)"
      if [[ -z "${sw}" || -z "${jw}" ]] || [[ "${sw}" -ge "${jw}" ]]; then
        problems="${problems} hook order wrong (Secret weight='${sw}', migrate weight='${jw}');"
      fi
    fi
    if [[ -n "${problems}" ]]; then
      result "render:${env}" FAIL "${problems}"
    else
      local extra=""
      if [[ "${env}" == "dev" ]]; then
        extra="0 CHANGEME-; hooks Secret orders-api-db(${sw}) < Job orders-api-migrate(${jw}); no ESO objects"
      else
        extra="${ph} CHANGEME- left on purpose: $(grep -o 'CHANGEME-[a-z0-9-]*' "${out}" | sort -u | tr '\n' ' ')(orders-api ESO hooks kept as in ${env})"
      fi
      result "render:${env}" PASS "${n} docs -> $(rel "${out}"); images: $(printf '%s' "${imgs}" | tr '\n' ' '); all containers non-root + readOnlyRootFilesystem; ${extra}"
    fi
    # The namespaces release (not in SEL_LOCAL) carries Namespaces through extraObjects: with a 2.x chart it renders only in
    # the infrastructure mode set by enable_carrier_mode (D64), with a 1.x chart without it.
    local nsout="${RENDER_DIR}/${env}-namespaces.yaml" nsn
    if hf "${COPY}" "${env}" - local -l app=namespaces template --skip-deps --skip-refresh >"${nsout}" 2>>"${SCN_LOG}"; then
      nsn="$(yq ea -r 'select(.kind == "Namespace") | .metadata.name' "${nsout}" | grep -cv '^---$' || true)"
      result "render:namespaces:${env}" PASS "${nsn} Namespace(s) via extraObjects, chart $(yq -r '.version' "${SRC_CHART}/Chart.yaml") (infrastructure mode set by the copy's version gate when 2.x)"
    else
      result "render:namespaces:${env}" FAIL "namespaces release failed to render — see $(rel "${SCN_LOG}")"
    fi
  done
}

# ---------------------------------------------------------------- a. apply dev
pods_problems() { # namespace -> lines for pods not Ready or in CrashLoopBackOff (Succeeded pods ignored)
  local f="${E2E_DIR}/pods.json"
  kc -n "$1" get pods -o json >"${f}" 2>>"${SCN_LOG}" || { echo "$1: get pods failed"; return 0; }
  # shellcheck disable=SC2016 # $crash/$ready are yq variables, not shell expansions
  yq -p json -r '.items[] | select(.status.phase != "Succeeded")
    | ([(.status.containerStatuses // [])[] | select(.state.waiting.reason == "CrashLoopBackOff")] | length) as $crash
    | ([(.status.conditions // [])[] | select(.type == "Ready" and .status == "True")] | length) as $ready
    | select($crash > 0 or $ready == 0)
    | .metadata.namespace + "/" + .metadata.name + " phase=" + .status.phase + " crashloop=" + ($crash | tostring)' "${f}"
}

scenario_a() {
  if ! deploy_dev; then
    result a:apply FAIL "helmfile -e dev -l ${APPLY_SEL} apply failed — see $(rel "${SCN_LOG}")"
    return 0
  fi
  local list="${E2E_DIR}/a-list.json" hl="${E2E_DIR}/a-helm.json" pairs ns name st problems="" n=0
  hf "${COPY}" dev "${OV_DEPLOY}" local -l "${APPLY_SEL}" list --output json >"${list}" 2>>"${SCN_LOG}"
  pairs="$(yq -p json -r '.[] | select(.installed == true or .installed == "true") | .namespace + " " + .name' "${list}")"
  kc version -o json >>"${SCN_LOG}" 2>&1 || true
  hm list -A -o json >"${hl}" 2>>"${SCN_LOG}"
  while read -r ns name; do
    [[ -n "${name}" ]] || continue
    n=$((n + 1))
    st="$(NAME="${name}" NS="${ns}" yq -p json -r '.[] | select(.name == strenv(NAME) and .namespace == strenv(NS)) | .status' "${hl}")"
    [[ "${st}" == "deployed" ]] || problems="${problems} ${ns}/${name}=${st:-missing};"
    local w
    for w in $(kc -n "${ns}" get deploy,statefulset,daemonset -o name 2>>"${SCN_LOG}"); do
      x kc -n "${ns}" rollout status "${w}" --timeout=180s || problems="${problems} rollout ${ns}/${w} not complete;"
    done
    local pp
    pp="$(pods_problems "${ns}")"
    [[ -z "${pp}" ]] || problems="${problems} ${pp};"
  done <<<"${pairs}"
  if [[ -z "${problems}" ]]; then
    result a:apply PASS "${n} releases deployed ($(printf '%s' "${pairs}" | awk '{print $2}' | tr '\n' ' ')); all rollouts complete; all pods Ready; no CrashLoopBackOff"
  else
    result a:apply FAIL "${problems}"
  fi
}

# ---------------------------------------------------------------- b. smoke
debug_curl() { # args for curl (inside debug-tools pod) -> prints HTTP code
  kc -n debug-tools exec deploy/debug-tools -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@" 2>>"${SCN_LOG}" || true
}
expect_200() { [[ "$(debug_curl "$@")" == "200" ]]; }

scenario_b() {
  ensure_deployed || return 0
  local svc_url="http://orders-api.orders.svc.cluster.local/" ip
  if poll 60 expect_200 "${svc_url}"; then
    result b:service PASS "debug-tools -> ${svc_url} = 200"
  else
    result b:service FAIL "${svc_url} -> $(debug_curl "${svc_url}")"
  fi
  ip="$(cap kc -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.clusterIP}')" || ip=""
  if [[ -n "${ip}" ]] && poll 90 expect_200 -k --resolve "orders.e2e.local:443:${ip}" https://orders.e2e.local/; then
    result b:ingress PASS "ingress-nginx ${ip} Host orders.e2e.local (https, default cert) = 200"
  else
    result b:ingress FAIL "ingress https://orders.e2e.local via ${ip:-<no ip>} -> $(debug_curl -k --resolve "orders.e2e.local:443:${ip}" https://orders.e2e.local/)"
  fi
  local route gwc
  route="$(cap kc -n orders get httproute orders-api -o jsonpath='{.spec.parentRefs[0].name}/{.spec.hostnames[0]}')" || route=""
  gwc="$(cap kc get gatewayclass -o name | wc -l | tr -d ' ')" || gwc="?"
  if [[ -n "${route}" ]]; then
    result b:httproute-manifest PASS "HTTPRoute orders/orders-api accepted by API server (parentRef/hostname ${route})"
  else
    result b:httproute-manifest FAIL "HTTPRoute orders/orders-api not found"
  fi
  result b:httproute-traffic SKIP "chỉ kiểm được manifest — no Gateway controller in the temp cluster (GatewayClasses: ${gwc})"
}

# ---------------------------------------------------------------- c. workload kinds
scenario_c() {
  ensure_deployed || return 0
  local j
  # Deployment
  if x kc -n orders rollout status deployment/orders-api --timeout=120s; then
    result c:deployment PASS "deployment/orders-api rolled out ($(cap kc -n orders get deploy orders-api -o jsonpath='{.status.readyReplicas}') ready)"
  else
    result c:deployment FAIL "deployment/orders-api rollout not complete"
  fi
  # StatefulSet + volumeClaimTemplate
  local ready pvcs bound nodes zones
  ready="$(cap kc -n e2e-sts get sts e2e-sts -o jsonpath='{.status.readyReplicas}')" || ready=""
  pvcs="$(cap kc -n e2e-sts get pvc -l app.kubernetes.io/instance=e2e-sts -o jsonpath='{range .items[*]}{.metadata.name}={.status.phase} {end}')" || pvcs=""
  bound="$(printf '%s' "${pvcs}" | tr ' ' '\n' | grep -c '=Bound$' || true)"
  nodes="$(cap kc -n e2e-sts get pods -l app.kubernetes.io/instance=e2e-sts,app.kubernetes.io/component=main -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | grep -c . || true)"
  zones="$(for j in $(kc -n e2e-sts get pods -l app.kubernetes.io/instance=e2e-sts,app.kubernetes.io/component=main -o jsonpath='{.items[*].spec.nodeName}' 2>>"${SCN_LOG}"); do
    kc get node "${j}" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}{"\n"}' 2>>"${SCN_LOG}"
  done | sort -u | grep -c . || true)"
  if [[ "${ready}" == "3" && "${bound}" == "3" && "${nodes}" == "3" && "${zones}" == "3" ]]; then
    result c:statefulset PASS "sts/e2e-sts 3/3 ready; PVC (volumeClaimTemplate data): ${pvcs}; pods on 3 nodes / 3 zones (anti-affinity hard + topologySpread)"
  else
    result c:statefulset FAIL "ready=${ready} pvcs='${pvcs}' nodes=${nodes} zones=${zones}"
  fi
  # DaemonSet
  local desired dsready
  desired="$(cap kc -n e2e-ds get ds e2e-ds -o jsonpath='{.status.desiredNumberScheduled}')" || desired=""
  dsready="$(cap kc -n e2e-ds get ds e2e-ds -o jsonpath='{.status.numberReady}')" || dsready=""
  if [[ -n "${desired}" && "${desired}" -ge 3 && "${desired}" == "${dsready}" ]]; then
    result c:daemonset PASS "ds/e2e-ds ${dsready}/${desired} ready (one per schedulable node)"
  else
    result c:daemonset FAIL "desired=${desired} ready=${dsready}"
  fi
  # CronJob -> manual Job
  local job="e2e-manual-${SUFFIX}"
  if x kc -n report-cron create job "${job}" --from=cronjob/report-cron-nightly &&
    x kc -n report-cron wait --for=condition=complete "job/${job}" --timeout=180s; then
    result c:cronjob PASS "job/${job} from cronjob/report-cron-nightly Complete; log: $(cap kc -n report-cron logs "job/${job}" --tail=5 | tr '\n' ' ')"
  else
    result c:cronjob FAIL "job/${job} did not complete — see $(rel "${SCN_LOG}")"
  fi
  # Migration hook ordering: Secret (-10) before Job (-5); Job Complete; Job saw the secret.
  local hooks sct jct succ jlog
  hooks="$(cap hm -n orders get hooks orders-api | yq e -r 'select(.kind != null) | (.metadata.annotations["helm.sh/hook-weight"] // "0") + " " + .kind + "/" + .metadata.name' | grep -v '^---$' | sort -n | tr '\n' ';')" || hooks=""
  sct="$(cap kc -n orders get secret orders-api-db -o jsonpath='{.metadata.creationTimestamp}')" || sct=""
  jct="$(cap kc -n orders get job orders-api-migrate -o jsonpath='{.metadata.creationTimestamp}')" || jct=""
  succ="$(cap kc -n orders get job orders-api-migrate -o jsonpath='{.status.succeeded}')" || succ=""
  jlog="$(cap kc -n orders logs job/orders-api-migrate --tail=5 | tr '\n' ' ')" || jlog=""
  if [[ -n "${sct}" && -n "${jct}" && ! "${sct}" > "${jct}" && "${succ}" -ge 1 && "${jlog}" == *migration-ok* ]]; then
    result c:migration-hook PASS "hooks by weight: ${hooks} Secret created ${sct} <= Job ${jct}; Job succeeded; log: ${jlog}"
  else
    result c:migration-hook FAIL "hooks='${hooks}' secret=${sct} job=${jct} succeeded=${succ} log='${jlog}'"
  fi
}

# ---------------------------------------------------------------- d. auxiliary resources
pdb_ok() { [[ "$(kc -n orders get pdb orders-api -o jsonpath='{.status.disruptionsAllowed}')" -ge 1 ]]; }

scenario_d() {
  ensure_deployed || return 0
  local v
  v="$(cap kc -n orders get hpa orders-api -o jsonpath='{.spec.scaleTargetRef.kind}/{.spec.scaleTargetRef.name} min={.spec.minReplicas} max={.spec.maxReplicas}')" || v=""
  if [[ "${v}" == "Deployment/orders-api min=2 max=3" ]]; then result d:hpa PASS "hpa/orders-api ${v}"; else result d:hpa FAIL "hpa/orders-api '${v}'"; fi
  if poll 120 pdb_ok; then
    result d:pdb PASS "pdb/orders-api disruptionsAllowed=$(cap kc -n orders get pdb orders-api -o jsonpath='{.status.disruptionsAllowed}') (maxUnavailable 1); pdb/e2e-sts $(cap kc -n e2e-sts get pdb e2e-sts -o jsonpath='{.spec.maxUnavailable}')"
  else
    result d:pdb FAIL "pdb/orders-api disruptionsAllowed < 1 (drain would block)"
  fi
  v="$(cap kc -n orders get sa orders-api -o jsonpath='{.metadata.name} automount={.automountServiceAccountToken}')" || v=""
  if [[ "${v}" == "orders-api automount=false" ]]; then result d:serviceaccount PASS "sa/${v}"; else result d:serviceaccount FAIL "sa '${v}'"; fi
  local yes no
  yes="$(cap kc auth can-i list configmaps -n e2e-sts --as=system:serviceaccount:e2e-sts:e2e-sts || true)"
  no="$(cap kc auth can-i list secrets -n e2e-sts --as=system:serviceaccount:e2e-sts:e2e-sts || true)"
  if [[ "${yes}" == "yes" && "${no}" == "no" ]]; then
    result d:rbac PASS "sa e2e-sts: can-i list configmaps=yes, list secrets=no (Role/RoleBinding e2e-sts)"
  else
    result d:rbac FAIL "can-i configmaps='${yes}' secrets='${no}'"
  fi
  v="$(cap kc -n payments get servicemonitor payments-api -o jsonpath='{.spec.endpoints[0].port}{.spec.endpoints[0].path}')" || v=""
  if [[ -n "${v}" ]]; then result d:servicemonitor PASS "servicemonitor/payments-api endpoint ${v}"; else result d:servicemonitor FAIL "servicemonitor/payments-api missing"; fi
  v="$(cap kc -n e2e-sts get networkpolicy e2e-sts -o jsonpath='{.spec.policyTypes}')" || v=""
  if [[ -n "${v}" ]]; then result d:networkpolicy-manifest PASS "networkpolicy/e2e-sts policyTypes=${v}"; else result d:networkpolicy-manifest FAIL "networkpolicy/e2e-sts missing"; fi
  # Enforcement: allowed namespace (debug-tools) vs other namespace; baseline proves the probe pod has network.
  local url="http://e2e-sts.e2e-sts.svc.cluster.local/" allowed out
  if poll 60 expect_200 "${url}"; then allowed=200; else allowed="$(debug_curl "${url}")"; fi
  kc get namespace e2e-np-probe >/dev/null 2>&1 || x kc create namespace e2e-np-probe
  out="$(cap kc -n e2e-np-probe run "np-probe-${SUFFIX}" --image="${PROBE_IMAGE}" --restart=Never --rm -i --quiet \
    --pod-running-timeout=180s --command -- sh -c \
    "if wget -q -T 5 -O /dev/null http://orders-api.orders.svc.cluster.local/; then echo BASELINE_OK; else echo BASELINE_FAIL; fi;
     if wget -q -T 5 -O /dev/null ${url}; then echo NP_OPEN; else echo NP_BLOCKED; fi")" || true
  if [[ "${allowed}" != "200" || "${out}" != *BASELINE_OK* ]]; then
    result d:networkpolicy-enforcement FAIL "inconclusive: allowed path=${allowed}, probe output='${out}'"
  elif [[ "${out}" == *NP_BLOCKED* ]]; then
    result d:networkpolicy-enforcement PASS "CNI enforces: debug-tools -> e2e-sts = 200; e2e-np-probe -> e2e-sts blocked; e2e-np-probe -> orders-api reachable"
  else
    result d:networkpolicy-enforcement SKIP "chỉ kiểm được manifest — CNI of the temp cluster does not enforce NetworkPolicy (e2e-np-probe reached e2e-sts)"
  fi
}

# ---------------------------------------------------------------- e. idempotency
scenario_e() {
  ensure_deployed || return 0
  if ! x hf "${COPY}" dev "${OV_DEPLOY}" local -l "${APPLY_SEL}" apply --skip-deps --suppress-secrets; then
    result e:second-apply FAIL "second apply failed"
    return 0
  fi
  local rc=0 out="${E2E_DIR}/e-diff.txt"
  hf "${COPY}" dev "${OV_DEPLOY}" local -l "${APPLY_SEL}" diff --skip-deps --suppress-secrets --detailed-exitcode --context 3 >"${out}" 2>>"${SCN_LOG}" || rc=$?
  case "${rc}" in
    0) result e:diff-empty PASS "helmfile diff --detailed-exitcode = 0 after second apply" ;;
    2) result e:diff-empty FAIL "diff not empty after second apply: $(grep -E '^[-+] ' "${out}" | head -5 | tr '\n' ' ') (full: $(rel "${out}"))" ;;
    *) result e:diff-empty FAIL "helmfile diff error rc=${rc}" ;;
  esac
}

# ---------------------------------------------------------------- f. checksum restart
PAY_SEL="app.kubernetes.io/instance=payments-api,app.kubernetes.io/component=main"
pay_pods() { kc -n payments get pods -l "${PAY_SEL}" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>>"${SCN_LOG}" | sort; }
pay_field() { kc -n payments get deploy payments-api -o jsonpath="$1" 2>>"${SCN_LOG}"; }

scenario_f() {
  ensure_deployed || return 0
  local ov="${COPY}/${OV_DEPLOY}/payments-api.yaml" g0 c0 p0 g1 c1 p1 g2 p2 old ok=1
  g0="$(pay_field '{.metadata.generation}')"
  c0="$(pay_field '{.spec.template.metadata.annotations.checksum/config}')"
  p0="$(pay_pods)"
  note_cmd "yq -i '.configMap.data.E2E_MARKER = \"v2-${SUFFIX}\"' $(rel "${ov}")"
  yq -i ".configMap.data.E2E_MARKER = \"v2-${SUFFIX}\"" "${ov}"
  x hf "${COPY}" dev "${OV_DEPLOY}" local -l name=payments-api apply --skip-deps --suppress-secrets || ok=0
  x kc -n payments rollout status deployment/payments-api --timeout=180s || ok=0
  for old in ${p0}; do x kc -n payments wait --for=delete "pod/${old}" --timeout=120s || ok=0; done
  g1="$(pay_field '{.metadata.generation}')"
  c1="$(pay_field '{.spec.template.metadata.annotations.checksum/config}')"
  p1="$(pay_pods)"
  if [[ "${ok}" -eq 1 && "${c1}" != "${c0}" && "${g1}" -gt "${g0}" && -n "${p1}" ]] && ! printf '%s\n' "${p1}" | grep -qxF -f <(printf '%s\n' "${p0}"); then
    result f:config-change-restarts PASS "configMap.data changed -> checksum/config ${c0:0:12}..->${c1:0:12}.., generation ${g0}->${g1}, pods replaced ($(printf '%s' "${p0}" | tr '\n' ' ')-> $(printf '%s' "${p1}" | tr '\n' ' '))"
  else
    result f:config-change-restarts FAIL "checksum ${c0:0:12}->${c1:0:12} generation ${g0}->${g1} pods before='$(printf '%s' "${p0}" | tr '\n' ' ')' after='$(printf '%s' "${p1}" | tr '\n' ' ')'"
  fi
  note_cmd "yq -i '.service.annotations[\"e2e/unrelated\"] = \"${SUFFIX}\"' $(rel "${ov}")"
  yq -i ".service.annotations[\"e2e/unrelated\"] = \"${SUFFIX}\"" "${ov}"
  ok=1
  x hf "${COPY}" dev "${OV_DEPLOY}" local -l name=payments-api apply --skip-deps --suppress-secrets || ok=0
  local ann
  ann="$(cap kc -n payments get svc payments-api -o jsonpath='{.metadata.annotations.e2e/unrelated}')" || ann=""
  g2="$(pay_field '{.metadata.generation}')"
  p2="$(pay_pods)"
  if [[ "${ok}" -eq 1 && "${ann}" == "${SUFFIX}" && "${g2}" == "${g1}" && "${p2}" == "${p1}" ]]; then
    result f:unrelated-change-no-restart PASS "Service annotation applied (e2e/unrelated=${ann}); deployment generation ${g2} unchanged; same pods"
  else
    result f:unrelated-change-no-restart FAIL "annotation='${ann}' generation ${g1}->${g2} pods '$(printf '%s' "${p1}" | tr '\n' ' ')'->'$(printf '%s' "${p2}" | tr '\n' ' ')'"
  fi
}

# ---------------------------------------------------------------- g. chart version per env (offline)
scenario_g() {
  local orig env ver want ov out label lv problems="" evidence=""
  orig="$(yq -r '.version' "${SRC_CHART}/Chart.yaml")"
  [[ "$(yq -r '.version' "${CHART_V110}/Chart.yaml")" == "1.1.0" ]] || problems="${problems} 1.1.0 copy not bumped;"
  [[ "$(yq -r '.version' "${CHART_V100}/Chart.yaml")" == "1.0.0" ]] || problems="${problems} 1.0.0 copy not pinned;"
  for env in "${E2E_ENVS[@]}"; do
    # charts/1.0.0 and charts/1.1.0 are copies of the source chart with only Chart.yaml version changed.
    ver="1.0.0"
    want="1.0.0"
    ov="${OV_DRYRUN}"
    if [[ "${env}" == "dev" ]]; then ver="1.1.0"; want="1.1.0"; ov="${OV_DEPLOY}"; fi
    out="${RENDER_DIR}/g-${env}.yaml"
    local sv="${COPY}/tests/fixtures/e2e/state-values.chart-${ver}.yaml"
    if ! hf "${COPY}" "${env}" "${ov}" "${sv}" -l name=payments-api template --skip-deps --skip-refresh >"${out}" 2>>"${SCN_LOG}"; then
      problems="${problems} ${env}: template failed;"
      continue
    fi
    label="$(yq ea -r 'select(.kind == "Deployment" and .metadata.name == "payments-api") | .metadata.labels["helm.sh/chart"]' "${out}" | grep -v '^---$' || true)"
    hf "${COPY}" "${env}" "${ov}" "${sv}" -l name=payments-api list --output json >"${E2E_DIR}/g-list-${env}.json" 2>>"${SCN_LOG}" || true
    lv="$(yq -p json -r '.[0].version // ""' "${E2E_DIR}/g-list-${env}.json" 2>/dev/null || true)"
    [[ "${label}" == "universal-app-${want}" ]] || problems="${problems} ${env}: helm.sh/chart='${label}' expected universal-app-${want};"
    evidence="${evidence} ${env}: helm.sh/chart=${label} (helmfile list version=${lv});"
  done
  [[ "$(yq -r '.version' "${SRC_CHART}/Chart.yaml")" == "${orig}" ]] || problems="${problems} ORIGINAL chart version changed!;"
  if [[ -z "${problems}" ]]; then
    result g:chart-version-per-env PASS "${evidence} original chart still ${orig}"
  else
    result g:chart-version-per-env FAIL "${problems}${evidence}"
  fi
}

# ---------------------------------------------------------------- h. auto-discovery (offline, separate copy)
names_in() { # json file -> sorted names
  yq -p json -r '.[].name' "$1" | sort | tr '\n' ' '
}

scenario_h() {
  rm -rf "${E2E_DIR}/h"
  mkdir -p "${E2E_DIR}/h"
  note_cmd "rsync -a k8s-platform/ $(rel "${H_COPY}")/ && rsync -a <DEPLOY_DIR>/ $(rel "${H_COPY}")/deploy/"
  rsync -a --exclude '.verify/' --exclude 'rendered/' "${REPO_ROOT}/" "${H_COPY}/"
  enable_carrier_mode "${H_COPY}"
  rsync -a --exclude '.verify/' "${DEPLOY_SRC}/" "${H_COPY}/deploy/"
  local sum0 sum1 env before problems="" evidence=""
  sum0="$(shasum -a 256 "${H_COPY}/helmfile.yaml.gotmpl" | awk '{print $1}')"
  hf "${H_COPY}" dev - local -l "${SEL_LOCAL}" list --output json >"${E2E_DIR}/h-before-dev.json" 2>>"${SCN_LOG}" || problems="${problems} list before failed;"
  before="$(names_in "${E2E_DIR}/h-before-dev.json" 2>/dev/null || true)"
  [[ " ${before} " != *" e2e-hello "* ]] || problems="${problems} e2e-hello present before adding it;"
  note_cmd "add deploy/{dev,staging,prod}/e2e-hello/ and deploy/dev/e2e-sts/   (in the h copy; no helmfile edit)"
  rsync -a "${H_COPY}/${H_APPS}/" "${H_COPY}/deploy/"
  rsync -a "${H_COPY}/${E2E_APPS}/dev/e2e-sts" "${H_COPY}/deploy/dev/"
  for env in "${E2E_ENVS[@]}"; do
    local f="${E2E_DIR}/h-after-${env}.json" names
    if ! hf "${H_COPY}" "${env}" - local -l "${SEL_LOCAL}" list --output json >"${f}" 2>>"${SCN_LOG}"; then
      problems="${problems} ${env}: list failed;"
      continue
    fi
    names="$(names_in "${f}")"
    [[ " ${names} " == *" e2e-hello "* ]] || problems="${problems} ${env}: e2e-hello missing;"
    if [[ "${env}" == "dev" ]]; then
      [[ " ${names} " == *" e2e-sts "* ]] || problems="${problems} dev: dev-only e2e-sts missing;"
    else
      [[ " ${names} " != *" e2e-sts "* ]] || problems="${problems} ${env}: dev-only e2e-sts present;"
      [[ " ${names} " != *" debug-tools "* ]] || problems="${problems} ${env}: dev-only debug-tools present;"
    fi
    evidence="${evidence} ${env}=[${names% }];"
  done
  local out="${RENDER_DIR}/h-e2e-hello-dev.yaml" kinds
  if hf "${H_COPY}" dev - local -l name=e2e-hello template --skip-deps --skip-refresh >"${out}" 2>>"${SCN_LOG}"; then
    kinds="$(yq ea -r '.kind' "${out}" | grep -v '^---$' | sort | tr '\n' ' ')"
  else
    problems="${problems} e2e-hello template failed;"
  fi
  sum1="$(shasum -a 256 "${H_COPY}/helmfile.yaml.gotmpl" | awk '{print $1}')"
  [[ "${sum0}" == "${sum1}" ]] || problems="${problems} helmfile.yaml.gotmpl changed;"
  if [[ -z "${problems}" ]]; then
    result h:auto-discovery PASS "new dirs deploy/<env>/e2e-hello -> release in ${E2E_ENVS[*]} (renders: ${kinds}); dev-only e2e-sts + debug-tools absent from the other envs; helmfile.yaml.gotmpl sha256 unchanged (${sum0:0:12}..);${evidence}"
  else
    result h:auto-discovery FAIL "${problems}${evidence}"
  fi
}

# ---------------------------------------------------------------- i. remove a service
sts_leftovers() {
  local kinds="all,configmap,secret,serviceaccount,persistentvolumeclaim,role,rolebinding,networkpolicy,poddisruptionbudget,servicemonitor,ingress,httproute"
  kc -n e2e-sts get "${kinds}" -l app.kubernetes.io/instance=e2e-sts -o name 2>>"${SCN_LOG}"
  kc get pv -o json 2>>"${SCN_LOG}" | yq -p json -r '.items[] | select(.spec.claimRef.namespace == "e2e-sts") | "pv/" + .metadata.name'
}
no_sts_leftovers() { [[ -z "$(sts_leftovers)" ]]; }

scenario_i() {
  ensure_deployed || return 0
  local left hooks
  # Removing an app (no installed: false since platform 4.0.0): destroy it by selector FIRST, then delete its directory.
  # Deleting the directory alone only stops Helmfile managing the release (it stays on the cluster).
  if ! x hf "${COPY}" dev "${OV_DEPLOY}" local -l app=e2e-sts destroy --skip-deps; then
    result i:uninstall FAIL "helmfile -l app=e2e-sts destroy failed"
    return 0
  fi
  if x hm -n e2e-sts status e2e-sts; then
    result i:uninstall FAIL "release e2e-sts still present"
    return 0
  fi
  result i:uninstall PASS "helmfile -e dev -l app=e2e-sts destroy -> helm status e2e-sts: not found"
  if poll 180 no_sts_leftovers; then
    result i:no-leftovers PASS "no labelled objects, no PVC (retention whenDeleted: Delete), no PV left in e2e-sts; namespace e2e-sts kept by design (Helm never deletes namespaces)"
  else
    left="$(sts_leftovers | tr '\n' ' ')"
    result i:no-leftovers FAIL "left: ${left}"
  fi
  note_cmd "rm -rf deploy/dev/e2e-sts   (copy)"
  rm -rf "${COPY}/deploy/dev/e2e-sts"
  hf "${COPY}" dev "${OV_DEPLOY}" local -l "${SEL_LOCAL}" list --output json >"${E2E_DIR}/i-list.json" 2>>"${SCN_LOG}" || true
  if [[ " $(names_in "${E2E_DIR}/i-list.json") " != *" e2e-sts "* ]]; then
    result i:dir-removed PASS "deploy/dev/e2e-sts deleted; release gone from helmfile list"
  else
    result i:dir-removed FAIL "e2e-sts still listed"
  fi
  # Documented leftovers of a service WITH hooks (not uninstalled here): hooks Helm never deletes on uninstall.
  hooks="$(cap hm -n orders get hooks orders-api | yq e -r 'select(.kind != null) | select((.metadata.annotations["helm.sh/hook-delete-policy"] // "") | test("hook-succeeded") | not) | .kind + "/" + .metadata.name' | grep -v '^---$' | tr '\n' ' ')" || hooks=""
  result i:hook-leftovers-documented PASS "uninstalling orders-api would leave hook objects (no hook-succeeded policy, README §7 'dọn tay'): ${hooks:-none}"
}

# ---------------------------------------------------------------- j. rollback
scenario_j() {
  ensure_deployed || return 0
  local rev0 img reason rc=0
  rev0="$(cap hm -n payments history payments-api -o json | yq -p json -r '.[-1].revision')" || rev0=""
  if x hm -n payments upgrade payments-api "${CHART_V100}" --reuse-values --set image.tag=0.0.0-e2e-does-not-exist --wait --timeout 90s; then
    result j:bad-release FAIL "upgrade with a non-existent image tag succeeded"
    return 0
  fi
  x kc -n payments rollout status deployment/payments-api --timeout=30s || rc=$?
  reason="$(cap kc -n payments get pods -l "${PAY_SEL}" -o jsonpath='{range .items[*]}{.status.containerStatuses[0].state.waiting.reason}{" "}{end}')" || reason=""
  if [[ "${rc}" -ne 0 ]]; then
    result j:failure-detected PASS "helm upgrade (no --atomic) failed; rollout status timed out; pod waiting reasons: ${reason}; helm status: $(cap hm -n payments status payments-api -o json | yq -p json -r '.info.status')"
  else
    result j:failure-detected FAIL "rollout reported success with a bad image"
  fi
  if x hm -n payments rollback payments-api "${rev0}" --wait --timeout 180s &&
    x kc -n payments rollout status deployment/payments-api --timeout=180s; then
    img="$(cap kc -n payments get deploy payments-api -o jsonpath='{.spec.template.spec.containers[0].image}')"
    result j:rollback PASS "helm rollback payments-api ${rev0} -> $(cap hm -n payments status payments-api -o json | yq -p json -r '.info.status'); image ${img}; rollout complete"
  else
    result j:rollback FAIL "rollback to revision ${rev0} failed"
  fi
}

# ---------------------------------------------------------------- k. staging/prod: render + server dry-run
ALLOWED_API='^(v1|apps/v1|batch/v1|autoscaling/v2|policy/v1|networking\.k8s\.io/v1|rbac\.authorization\.k8s\.io/v1|gateway\.networking\.k8s\.io/v1|monitoring\.coreos\.com/v1|external-secrets\.io/v1)$'

# Rendered per release and dry-run with -n <release namespace>: objects without metadata.namespace (e.g. the
# orders-api ESO hooks) get the release namespace from Helm at install, so a merged file would be wrong.
k_check_doc() { # file namespace -> invalid docs (apiVersion outside allowlist, missing kind/name, foreign namespace)
  # `yq e` (per document): `ea` would combine kind/name/apiVersion/namespace across documents.
  API="${ALLOWED_API}" NS="$2" yq e -r 'select(. != null)
    | select((.apiVersion // "" | test(strenv(API)) | not) or (.kind // "") == "" or (.metadata.name // "") == ""
        or ((.metadata.namespace // strenv(NS)) != strenv(NS)))
    | (.kind // "?") + "/" + (.metadata.name // "?") + " (" + (.apiVersion // "?") + ", ns " + (.metadata.namespace // "-") + ")"' "$1" |
    grep -v '^---$' || true
}

scenario_k() {
  local env list pairs ns name f bad kinds docs rejected accepted
  for env in staging prod; do
    [[ " ${E2E_ENVS[*]} " == *" ${env} "* ]] || continue
    local ov="${OV_DRYRUN}" dir="${RENDER_DIR}/k-${env}"
    list="${E2E_DIR}/k-list-${env}.json"
    mkdir -p "${dir}"
    if ! hf "${COPY}" "${env}" "${ov}" local -l "${SEL_LOCAL}" list --output json >"${list}" 2>>"${SCN_LOG}"; then
      result "k:render:${env}" FAIL "helmfile list failed — see $(rel "${SCN_LOG}")"
      continue
    fi
    pairs="$(yq -p json -r '.[] | .namespace + " " + .name' "${list}")"
    bad=""
    docs=0
    while read -r ns name; do
      [[ -n "${name}" ]] || continue
      f="${dir}/${name}.yaml"
      if ! hf "${COPY}" "${env}" "${ov}" local -l "name=${name}" template --skip-deps --skip-refresh >"${f}" 2>>"${SCN_LOG}"; then
        bad="${bad} ${name}: template failed;"
        continue
      fi
      docs=$((docs + $(yq ea -r 'select(. != null) | .kind' "${f}" | grep -cv '^---$' || true)))
      local b
      b="$(k_check_doc "${f}" "${ns}")"
      [[ -z "${b}" ]] || bad="${bad} ${name}: ${b};"
    done <<<"${pairs}"
    kinds="$(cat "${dir}"/*.yaml 2>/dev/null | yq ea -r 'select(. != null) | .kind' | grep -v '^---$' | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}')"
    if [[ -n "${bad}" ]]; then
      result "k:render:${env}" FAIL "${bad}"
      continue
    fi
    result "k:render:${env}" PASS "client-side, ${docs} docs in $(rel "${dir}")/: apiVersion in EKS 1.30 allowlist, kind/name set, namespace absent or = release namespace; ${kinds}"
    if [[ "${MODE}" != "cluster" ]]; then
      result "k:server-dry-run:${env}" SKIP "needs temp cluster — run: scripts/e2e.sh --only k (kubeconform not used: schemas need a download)"
      continue
    fi
    rejected=""
    accepted=0
    while read -r ns name; do
      [[ -n "${name}" ]] || continue
      f="${dir}/${name}.yaml"
      kc get namespace "${ns}" >/dev/null 2>&1 || x kc create namespace "${ns}"
      if kc -n "${ns}" apply --dry-run=server -f "${f}" >"${f%.yaml}.dry-run.txt" 2>>"${SCN_LOG}"; then
        accepted=$((accepted + $(grep -c 'server dry run' "${f%.yaml}.dry-run.txt" || true)))
      else
        rejected="${rejected} ${ns}/${name}"
      fi
    done <<<"${pairs}"
    if [[ -z "${rejected}" ]]; then
      result "k:server-dry-run:${env}" PASS "kubectl -n <release ns> apply --dry-run=server per release: ${accepted} objects accepted (incl. ESO SecretStore/ExternalSecret hooks, HPA, PDB, Ingress via ingress-nginx admission)"
    else
      result "k:server-dry-run:${env}" FAIL "API server rejected:${rejected} — see $(rel "${SCN_LOG}")"
    fi
  done
}

# ---------------------------------------------------------------- l. Helm 4
scenario_l() {
  if [[ -z "${HELM4_BIN:-}" ]]; then
    result l:helm4 SKIP "HELM4_BIN not set (Helm 3 used everywhere: $(helm version --short 2>/dev/null)) — run: HELM4_BIN=/path/to/helm4 scripts/e2e.sh --only l"
    return 0
  fi
  local v out="${RENDER_DIR}/l-staging-helm4.yaml" ref="${RENDER_DIR}/staging.yaml" a b
  v="$(KUBECONFIG=/dev/null "${HELM4_BIN}" version --short 2>/dev/null || true)"
  if [[ "${v}" != v4* ]]; then
    result l:helm4 FAIL "HELM4_BIN=${HELM4_BIN} is not Helm 4 ('${v}')"
    return 0
  fi
  [[ -s "${ref}" ]] || render_env staging || true
  HF_HELM_BIN="${HELM4_BIN}"
  if hf "${COPY}" staging "${OV_DRYRUN}" local -l "${SEL_LOCAL}" template --skip-deps --skip-refresh >"${out}" 2>>"${SCN_LOG}"; then
    a="$(yq e -r 'select(. != null) | .kind + "/" + .metadata.name' "${ref}" | grep -v '^---$' | sort | shasum | awk '{print $1}')"
    b="$(yq e -r 'select(. != null) | .kind + "/" + .metadata.name' "${out}" | grep -v '^---$' | sort | shasum | awk '{print $1}')"
    if [[ "${a}" == "${b}" ]]; then
      result l:helm4-render PASS "${v}: staging render has the same kind/name set as Helm 3"
    else
      result l:helm4-render FAIL "${v}: kind/name set differs from Helm 3 render ($(rel "${out}") vs $(rel "${ref}"))"
    fi
  else
    result l:helm4-render FAIL "${v}: helmfile template with Helm 4 failed"
  fi
  HF_HELM_BIN=""
  if [[ "${MODE}" != "cluster" ]]; then
    result l:helm4-upgrade SKIP "needs temp cluster — run: HELM4_BIN=${HELM4_BIN} scripts/e2e.sh --only l"
    return 0
  fi
  ensure_deployed || return 0
  if x hm4 -n payments upgrade payments-api "${CHART_V100}" --reuse-values --wait --timeout 180s; then
    result l:helm4-upgrade PASS "${v} upgraded the Helm 3 release payments-api: $(cap hm4 -n payments status payments-api -o json | yq -p json -r '.info.status')"
  else
    result l:helm4-upgrade FAIL "${v} upgrade of payments-api failed"
  fi
}

# ---------------------------------------------------------------- driver
TITLES="render:Render dev/staging/prod with e2e overlay|a:helmfile -e dev apply (all releases)|b:Smoke HTTP via Service and Ingress/HTTPRoute|c:Workload kinds + migration hook order|d:HPA, PDB, SA, RBAC, NetworkPolicy, ServiceMonitor|e:Idempotency (diff empty after 2nd apply)|f:Checksum restart vs no restart|g:Chart version per env|h:Auto-discovery|i:Remove service (installed: false)|j:Rollback after bad image|k:Staging/prod render + server dry-run|l:Helm 4"
title_of() { printf '%s' "${TITLES}" | tr '|' '\n' | awk -F: -v k="$1" '$1 == k {sub(/^[^:]*:/, ""); print}'; }

run_scenario() {
  local id="$1"
  SCN_ID="${id}"
  SCN_LOG="${LOG_DIR}/${id}.log"
  SCN_CMDS="${LOG_DIR}/${id}.cmds"
  SCN_ROWS_FILE="${LOG_DIR}/${id}.rows"
  SCN_ROWS=0
  SCN_FAILED=0
  : >"${SCN_LOG}"
  : >"${SCN_CMDS}"
  : >"${SCN_ROWS_FILE}"
  log "scenario ${id}: $(title_of "${id}")"
  if [[ "${MODE}" == "offline" ]] && [[ " ${CLUSTER_ONLY_IDS} " == *" ${id} "* ]]; then
    result "${id}" SKIP "needs temp cluster (--offline-only) — run: scripts/e2e.sh --only ${id}"
  else
    local rc=0
    "scenario_${id}" || rc=$?
    if [[ -f "${GUARD_FLAG}" ]]; then
      result "${id}:guard" FAIL "guard_context stopped the run: $(cat "${GUARD_FLAG}")"
      exit 1
    fi
    if [[ "${rc}" -ne 0 && "${SCN_FAILED}" -eq 0 ]]; then result "${id}" FAIL "scenario aborted (rc=${rc}) — see $(rel "${SCN_LOG}")"; fi
    if [[ "${SCN_ROWS}" -eq 0 ]]; then result "${id}" FAIL "no verdict recorded"; fi
  fi
  {
    printf '\n### %s — %s\n\n' "${id}" "$(title_of "${id}")"
    if [[ -s "${SCN_CMDS}" ]]; then
      printf 'Commands (deduplicated, in order):\n\n```\n'
      awk '!seen[$0]++' "${SCN_CMDS}"
      printf '```\n\n'
    fi
    cat "${SCN_ROWS_FILE}"
    # shellcheck disable=SC2016 # Markdown code span in the report
    if [[ -s "${SCN_LOG}" ]]; then printf '\nLog: `%s`\n' "$(rel "${SCN_LOG}")"; fi
  } >>"${DETAILS}"
}

finalize_report() {
  [[ -d "${E2E_DIR}" ]] || return 0
  {
    printf '# E2E report — k8s-platform + universal-app\n\n'
    printf -- '- Started: %s · finished: %s · exit: %s\n' "${STARTED}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1"
    printf -- '- Mode: %s · tool: %s · cluster: %s · context: %s\n' "${MODE}" "${TOOL:-none}" \
      "$([[ ${CLUSTER_ATTEMPTED} -eq 1 ]] && echo "${CLUSTER}" || echo none)" "${KCTX:-none}"
    printf -- '- Chart: local copy %s (APP_CHART); g uses state values per env\n' "$(rel "${CHART_V100}")"
    printf -- '- Tools: %s · helmfile %s · %s\n' "$(helm version --short 2>/dev/null)" \
      "$(helmfile --version 2>/dev/null | awk '{print $NF}')" "$(yq --version 2>/dev/null | awk '{print "yq " $NF}')"
    printf -- '- Result: PASS=%d FAIL=%d SKIP=%d\n\n' "${PASSES}" "${FAILS}" "${SKIPS}"
    printf '| %-28s | %-4s | %s |\n|---|---|---|\n' "check" "result" "evidence"
    printf '%s\n' ${ROWS[@]+"${ROWS[@]}"}
    printf '\n## Details\n'
    cat "${DETAILS}" 2>/dev/null || true
  } >"${REPORT}"
  rm -f "${DETAILS}"
  printf '\nPASS=%d FAIL=%d SKIP=%d — report: %s\n' "${PASSES}" "${FAILS}" "${SKIPS}" "$(rel "${REPORT}")"
}

usage() {
  sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --offline-only) MODE="offline" ;;
      --only)
        [[ $# -ge 2 ]] || usage 2
        ONLY="$2"
        shift
        ;;
      --tool)
        [[ $# -ge 2 ]] || usage 2
        TOOL="$2"
        shift
        ;;
      --envs)
        [[ $# -ge 2 ]] || usage 2
        read -r -a E2E_ENVS <<<"$(printf '%s' "$2" | tr ',' ' ')"
        for id in "${E2E_ENVS[@]}"; do
          [[ " dev staging prod " == *" ${id} "* ]] || { printf 'error: unknown env %s (dev, staging, prod)\n' "${id}" >&2; exit 2; }
        done
        shift
        ;;
      -h | --help) usage 0 ;;
      *) printf 'error: unknown argument %s\n' "$1" >&2; usage 2 ;;
    esac
    shift
  done
  local id selected=""
  if [[ -n "${ONLY}" ]]; then
    for id in $(printf '%s' "${ONLY}" | tr ',' ' '); do
      [[ " ${ALL_IDS} " == *" ${id} "* ]] || { printf 'error: unknown scenario %s (ids: %s)\n' "${id}" "${ALL_IDS}" >&2; exit 2; }
    done
  fi
  for id in ${ALL_IDS}; do
    if [[ -z "${ONLY}" || ",${ONLY}," == *",${id},"* ]]; then selected="${selected} ${id}"; fi
  done

  # Never read the ambient kubeconfig (~/.kube): only the kubeconfig of the temp cluster is ever set below.
  export KUBECONFIG=/dev/null

  check_prereqs
  if [[ ${PREREQ_MISSING} -gt 0 ]]; then
    for id in ${selected}; do
      printf 'SKIP %s: prerequisites missing (see above) — nothing was created or changed\n' "${id}"
    done
    printf 'Offline part only (no cluster, no network): scripts/e2e.sh --offline-only\n'
    exit 3
  fi

  isolate_env
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  prepare_copy
  if [[ "${MODE}" == "cluster" ]]; then
    SCN_ID=setup
    SCN_LOG="${LOG_DIR}/setup.log"
    SCN_CMDS="${LOG_DIR}/setup.cmds"
    SCN_ROWS_FILE="${LOG_DIR}/setup.rows"
    : >"${SCN_LOG}"
    : >"${SCN_CMDS}"
    : >"${SCN_ROWS_FILE}"
    if ! prepare_sops; then
      result setup:sops FAIL "SOPS encryption of the test secret failed — see $(rel "${SCN_LOG}")"
      exit 1
    fi
    result setup:sops PASS "deploy/dev/orders-api/secrets.yaml (copy) encrypted with test age key $(rel "${E2E_DIR}/age/key.txt"); values not printed"
    if ! setup_cluster; then
      [[ ! -f "${GUARD_FLAG}" ]] || result setup:guard FAIL "$(cat "${GUARD_FLAG}")"
      result setup:cluster FAIL "temp cluster setup failed — see $(rel "${SCN_LOG}")"
      exit 1
    fi
    { printf '\n### setup\n\nCommands:\n\n```\n'; awk '!seen[$0]++' "${SCN_CMDS}"; printf '```\n\n'; cat "${SCN_ROWS_FILE}"; } >>"${DETAILS}"
  else
    SCN_ROWS_FILE="/dev/null"
  fi
  for id in ${selected}; do run_scenario "${id}"; done
  if [[ "${FAILS}" -gt 0 ]]; then exit 1; fi
  exit 0
}

main "$@"
