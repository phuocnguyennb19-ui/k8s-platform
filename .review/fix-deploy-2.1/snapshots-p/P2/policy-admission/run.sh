#!/usr/bin/env bash
# Admission test of policy/kyverno on a real API server (FINAL-REPORT P4, 2026-12-01). Catches what `kyverno apply`
# offline cannot: API defaulting (schedulerName...), controller-made objects and UPDATEs (scheduled Pods, Job finalizers,
# ReplicaSets), and the namespace scope of the policies. See README.md for the cases and how to read the result.
#
#   bash tests/policy-admission/run.sh            # create kind cluster kp-policy-admission, run, delete it
#   KEEP=1 bash tests/policy-admission/run.sh     # keep the cluster afterwards (kubeconfig printed at the end)
#   REUSE=1 ...                                   # reuse the cluster if it exists (Kyverno/policies re-applied)
#
# Exit 0 = every case PASS, 1 = a case FAILED, 2 = BLOCKED (missing tool, cluster not reachable, wrong cluster).
# Writes only to the kind cluster it created (context kind-<CLUSTER>, its own kubeconfig); every write is preceded by a
# check that kube-system still has the UID recorded when the cluster was created/reused.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PLATFORM="$(cd "${HERE}/../.." && pwd)"
CHART="${PLATFORM}/charts/universal-app"
POLICIES="${PLATFORM}/policy/kyverno"
CLUSTER="${CLUSTER:-kp-policy-admission}"
CTX="kind-${CLUSTER}"
# Oldest Kubernetes the platform supports (chart kubeVersion >= 1.30, environments kubeVersion 1.30.0).
NODE_IMAGE="${NODE_IMAGE:-kindest/node:v1.30.13@sha256:397209b3d947d154f6641f2d0ce8d473732bd91c87d9575ade99049aa33cd648}"
# Kyverno >= 1.20 (ci/templates/validate.yml): chart 3.10.0 = Kyverno v1.20.0.
KYVERNO_CHART_VERSION="${KYVERNO_CHART_VERSION:-3.10.0}"
# First pull of the four Kyverno images from reg.kyverno.io took ~10 min on a laptop (2026-12-01): 10m was too short.
KYVERNO_TIMEOUT="${KYVERNO_TIMEOUT:-20m}"
OUT="${OUT_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/policy-admission.XXXXXX")}"
mkdir -p "${OUT}"
export KUBECONFIG="${OUT}/kubeconfig"
APP_NS=pa-app        # labelled like an app namespace of namespaces-apps (part-of k8s-deploy, PSA restricted)
OTHER_NS=pa-other    # no part-of label: the app policies must not apply
RES="${OUT}/results.tsv"; : >"${RES}"
fails=0

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }
result() { # group case PASS|FAIL detail
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >>"${RES}"
  printf '%-5s %-10s %-38s %s\n' "$3" "$1" "$2" "$4"
  [[ "$3" == PASS ]] || fails=$((fails + 1))
}
k() { kubectl --context "${CTX}" "$@"; }
h() { helm --kube-context "${CTX}" "$@"; }

for t in kind kubectl helm kyverno yq jq docker; do
  command -v "$t" >/dev/null 2>&1 || { echo "BLOCKED: missing tool $t" >&2; exit 2; }
done
kv="$(kyverno version 2>/dev/null | sed -n 's/^Version: v\{0,1\}\([0-9]*\.[0-9]*\).*/\1/p')"
[[ -n "$kv" && "$(printf '%s\n1.20\n' "$kv" | sort -V | head -1)" == "1.20" ]] || { echo "BLOCKED: kyverno CLI >= 1.20 required (got '${kv}')" >&2; exit 2; }

# ---------------------------------------------------------------- cluster + identity guard
if kind get clusters 2>/dev/null | grep -qx "${CLUSTER}"; then
  [[ "${REUSE:-0}" == 1 ]] || { echo "BLOCKED: kind cluster ${CLUSTER} exists (REUSE=1 to reuse it)" >&2; exit 2; }
  kind get kubeconfig --name "${CLUSTER}" >"${KUBECONFIG}"
else
  log "creating kind cluster ${CLUSTER} (${NODE_IMAGE%@*})"
  kind create cluster --name "${CLUSTER}" --image "${NODE_IMAGE}" --kubeconfig "${KUBECONFIG}" --wait 180s >"${OUT}/kind-create.log" 2>&1 \
    || { cat "${OUT}/kind-create.log"; echo "BLOCKED: kind create failed" >&2; exit 2; }
fi
server="$(kubectl config view --minify --context "${CTX}" -o jsonpath='{.clusters[0].cluster.server}')"
[[ "${server}" =~ ^https://(127\.0\.0\.1|localhost): ]] || { echo "BLOCKED: ${CTX} server ${server} is not local" >&2; exit 2; }
UID0="$(k get ns kube-system -o jsonpath='{.metadata.uid}')"
[[ -n "${UID0}" ]] || { echo "BLOCKED: cannot read kube-system of ${CTX}" >&2; exit 2; }
log "cluster ${CTX} server ${server} kube-system uid ${UID0} (k8s $(k get --raw /version | jq -r .gitVersion))"
guard() { [[ "$(k get ns kube-system -o jsonpath='{.metadata.uid}')" == "${UID0}" ]] || { echo "STOP: kube-system UID of ${CTX} changed" >&2; exit 2; }; }
cleanup() {
  if [[ "${KEEP:-0}" == 1 ]]; then log "kept: KUBECONFIG=${KUBECONFIG} kubectl --context ${CTX} ..."; else kind delete cluster --name "${CLUSTER}" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

# ---------------------------------------------------------------- Kyverno + policies + namespaces
guard
helm repo add kyverno https://kyverno.github.io/kyverno/ --force-update >/dev/null 2>&1 || { echo "BLOCKED: cannot add the kyverno chart repo" >&2; exit 2; }
# REUSE: a deployed Kyverno of the requested chart is kept as is. Any other existing release (failed, pending,
# uninstalling, other version) stops the run: upgrading or uninstalling over a broken release runs Kyverno's hooks, which
# time out on a loaded machine (2026-12-01). Start again from a fresh cluster instead.
# `helm list` gives the chart as <name>-<version>; `helm status -o json` (Helm 3.20) has no .chart field.
kstate="$(h -n kyverno list -a -o json 2>/dev/null | jq -r '.[] | select(.name == "kyverno") | "\(.status) \(.chart)"')"
if [[ "${kstate}" == "deployed kyverno-${KYVERNO_CHART_VERSION}" ]]; then
  log "Kyverno chart ${KYVERNO_CHART_VERSION} already deployed (REUSE)"
elif [[ -n "${kstate}" ]]; then
  echo "BLOCKED: Kyverno release is '${kstate}' (want 'deployed kyverno-${KYVERNO_CHART_VERSION}'): delete the cluster (kind delete cluster --name ${CLUSTER}) and run again" >&2
  exit 2
else
  log "installing Kyverno chart ${KYVERNO_CHART_VERSION}"
  h install kyverno kyverno/kyverno --version "${KYVERNO_CHART_VERSION}" -n kyverno --create-namespace --wait --timeout "${KYVERNO_TIMEOUT}" \
    >"${OUT}/kyverno-install.log" 2>&1 || { tail -5 "${OUT}/kyverno-install.log"; echo "BLOCKED: Kyverno install failed" >&2; exit 2; }
fi
guard
k apply -f "${POLICIES}" >"${OUT}/policies-apply.log" 2>&1 || { cat "${OUT}/policies-apply.log"; echo "FAILED: policies do not apply" >&2; exit 1; }
k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: ${APP_NS}
  labels:
    app.kubernetes.io/part-of: k8s-deploy
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: v1.30
    pod-security.kubernetes.io/warn: restricted
    pod-security.kubernetes.io/audit: restricted
---
apiVersion: v1
kind: Namespace
metadata:
  name: ${OTHER_NS}
EOF
# Every policy with admission enabled must have its webhook before the cases run.
for _ in $(seq 1 60); do
  notready="$(k get validatingpolicies.policies.kyverno.io -o json | jq -r '[.items[] | select((.spec.evaluation.admission.enabled | if . == null then true else . end) and ([.status.conditionStatus.conditions[]? | select(.type == "WebhookConfigured" and .status == "True")] | length) == 0) | .metadata.name] | join(" ")')"
  [[ -z "${notready}" ]] && break
  sleep 5
done
[[ -z "${notready}" ]] || { echo "FAILED: webhook not configured for: ${notready}" >&2; exit 1; }
k get validatingpolicies.policies.kyverno.io -o json | jq -r '.items[] | "\(.metadata.name) admission=\(.spec.evaluation.admission.enabled | if . == null then true else . end) background=\(.spec.evaluation.background.enabled | if . == null then true else . end)"' >"${OUT}/policies.txt"
result setup policies-ready PASS "$(wc -l <"${OUT}/policies.txt" | tr -d ' ') ValidatingPolicy, webhooks configured"

# ---------------------------------------------------------------- 1. offline (the CI view) on the same cases
expect_of() { yq -r '.metadata.annotations["policy-admission.kp/expect"]' "$1"; }
for f in "${HERE}"/cases/negative/*.yaml "${HERE}"/cases/ci-only/*.yaml; do
  want="$(expect_of "$f")"; name="$(basename "$f" .yaml)"
  out="$(kyverno apply "${POLICIES}" --resource "$f" 2>&1)"
  if grep -q "policy ${want} -> resource .* failed" <<<"${out}"; then result offline "${name}" PASS "fails ${want}"
  else result offline "${name}" FAIL "expected ${want} to fail: $(grep -E '^pass:' <<<"${out}")"; fi
done

# ---------------------------------------------------------------- 2. negative cases at admission (server dry-run)
for f in "${HERE}"/cases/negative/*.yaml; do
  want="$(expect_of "$f")"; name="$(basename "$f" .yaml)"
  guard
  if out="$(k create --dry-run=server -f "$f" 2>&1)"; then result denied "${name}" FAIL "accepted, expected ${want}"
  elif grep -q "Policy ${want} failed" <<<"${out}"; then result denied "${name}" PASS "${want}: $(grep -o "Policy ${want} failed: [^;]*" <<<"${out}" | head -1 | cut -c1-120)"
  else result denied "${name}" FAIL "denied by something else: $(tail -1 <<<"${out}" | cut -c1-200)"; fi
done

# ---------------------------------------------------------------- 3. scope: no part-of label = app policies do not apply
for f in "${HERE}"/cases/scope/*.yaml; do
  name="$(basename "$f" .yaml)"; guard
  if out="$(k create --dry-run=server -f "$f" 2>&1)"; then result scope "${name}" PASS "accepted in ${OTHER_NS}"
  else result scope "${name}" FAIL "$(tail -1 <<<"${out}" | cut -c1-200)"; fi
done
# CI-only policy: denied offline (section 1), accepted at admission (evaluation.admission.enabled: false).
for f in "${HERE}"/cases/ci-only/*.yaml; do
  name="$(basename "$f" .yaml)"; guard
  if out="$(k create --dry-run=server -f "$f" 2>&1)"; then result scope "ci-only-${name}" PASS "accepted at admission (CI-only policy)"
  else result scope "ci-only-${name}" FAIL "$(tail -1 <<<"${out}" | cut -c1-200)"; fi
done

# ---------------------------------------------------------------- 4. positive cases: real chart renders of the examples
install() { # release example
  guard
  h upgrade --install "$1" "${CHART}" -n "${APP_NS}" -f "${CHART}/examples/$2.yaml" -f "${HERE}/runnable/$2.yaml" \
    --wait --wait-for-jobs --timeout 5m >"${OUT}/install-$1.log" 2>&1
}
pods_without_finalizers() { # label selector -> count of pods that still carry a finalizer
  k -n "${APP_NS}" get pods -l "$1" -o json | jq '[.items[] | select((.metadata.finalizers // []) | length > 0)] | length'
}

if install pa-deploy 01-default && k -n "${APP_NS}" rollout status deploy/pa-deploy --timeout=120s >/dev/null 2>&1; then
  result positive deployment PASS "examples/01-default Ready"
else result positive deployment FAIL "$(tail -3 "${OUT}/install-pa-deploy.log" | tr '\n' ' ' | cut -c1-200)"; fi

if install pa-sts 12-statefulset && k -n "${APP_NS}" rollout status sts/pa-sts --timeout=180s >/dev/null 2>&1; then
  result positive statefulset PASS "examples/12-statefulset Ready, PVC $(k -n "${APP_NS}" get pvc -l app.kubernetes.io/instance=pa-sts -o jsonpath='{.items[*].status.phase}')"
else result positive statefulset FAIL "$(tail -3 "${OUT}/install-pa-sts.log" | tr '\n' ' ' | cut -c1-200)"; fi

if install pa-ds 13-daemonset && k -n "${APP_NS}" rollout status ds/pa-ds --timeout=120s >/dev/null 2>&1; then
  result positive daemonset PASS "examples/13-daemonset Ready"
else result positive daemonset FAIL "$(tail -3 "${OUT}/install-pa-ds.log" | tr '\n' ' ' | cut -c1-200)"; fi

# Jobs: pre-install hook (migrate), post-install hook (seed), plain Job (reindex). Hooks must complete (helm waits) and
# be deleted (hook-delete-policy hook-succeeded); every Job pod must lose its tracking finalizer (P-1 b); uninstall must
# leave nothing behind.
if install pa-jobs 07-jobs; then
  k -n "${APP_NS}" wait --for=condition=complete job/pa-jobs-reindex --timeout=180s >/dev/null 2>&1; c=$?
  sleep 5
  left="$(pods_without_finalizers app.kubernetes.io/instance=pa-jobs)"
  hooks="$(k -n "${APP_NS}" get job pa-jobs-migrate pa-jobs-seed -o name 2>/dev/null | wc -l | tr -d ' ')"
  if [[ $c == 0 && "${left}" == 0 && "${hooks}" == 0 ]]; then result positive job-complete PASS "migrate+seed hooks completed and deleted, reindex Complete, 0 pod with finalizer"
  else result positive job-complete FAIL "reindex complete rc=${c}, pods with finalizer=${left}, hooks left=${hooks}"; fi
  guard
  h uninstall pa-jobs -n "${APP_NS}" --wait --timeout 2m >"${OUT}/uninstall-pa-jobs.log" 2>&1
  k -n "${APP_NS}" wait --for=delete pod -l app.kubernetes.io/instance=pa-jobs --timeout=120s >/dev/null 2>&1
  rest="$(k -n "${APP_NS}" get job,pod -l app.kubernetes.io/instance=pa-jobs -o name 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "${rest}" == 0 ]]; then result positive job-cleanup PASS "uninstall left no Job or Pod"; else result positive job-cleanup FAIL "${rest} object(s) left"; fi
else
  result positive job-complete FAIL "$(tail -3 "${OUT}/install-pa-jobs.log" | tr '\n' ' ' | cut -c1-200)"
fi

# CronJob: `report` fires every minute; one run must reach Complete and its pod lose the tracking finalizer.
if install pa-cron 06-cronjobs; then
  job=""
  for _ in $(seq 1 30); do
    job="$(k -n "${APP_NS}" get jobs -o json | jq -r '[.items[] | select(.metadata.ownerReferences[0].name == "pa-cron-report")][0].metadata.name // ""')"
    [[ -n "${job}" ]] && break; sleep 6
  done
  if [[ -n "${job}" ]] && k -n "${APP_NS}" wait --for=condition=complete "job/${job}" --timeout=120s >/dev/null 2>&1; then
    sleep 5
    left="$(pods_without_finalizers "batch.kubernetes.io/job-name=${job}")"
    if [[ "${left}" == 0 ]]; then result positive cronjob PASS "job ${job} Complete, finalizer removed"
    else result positive cronjob FAIL "job ${job} Complete but ${left} pod(s) keep a finalizer"; fi
  else result positive cronjob FAIL "no completed run of pa-cron-report (job='${job}')"; fi
else result positive cronjob FAIL "$(tail -3 "${OUT}/install-pa-cron.log" | tr '\n' ' ' | cut -c1-200)"; fi

# Rolling update through helm (new ReplicaSet, controller-created Pods), then scale up and down.
guard
if h upgrade pa-deploy "${CHART}" -n "${APP_NS}" -f "${CHART}/examples/01-default.yaml" -f "${HERE}/runnable/01-default.yaml" \
     --set-string env.ROLL=2 --wait --timeout 5m >"${OUT}/upgrade-pa-deploy.log" 2>&1 \
   && k -n "${APP_NS}" rollout status deploy/pa-deploy --timeout=120s >/dev/null 2>&1 \
   && [[ "$(k -n "${APP_NS}" get rs -l app.kubernetes.io/instance=pa-deploy -o name | wc -l | tr -d ' ')" -ge 2 ]]; then
  result positive rolling-update PASS "new ReplicaSet rolled out"
else result positive rolling-update FAIL "$(tail -3 "${OUT}/upgrade-pa-deploy.log" | tr '\n' ' ' | cut -c1-200)"; fi
guard
if k -n "${APP_NS}" scale deploy/pa-deploy --replicas=3 >/dev/null 2>&1 && k -n "${APP_NS}" rollout status deploy/pa-deploy --timeout=120s >/dev/null 2>&1 \
   && [[ "$(k -n "${APP_NS}" get deploy pa-deploy -o jsonpath='{.status.readyReplicas}')" == 3 ]] \
   && k -n "${APP_NS}" scale deploy/pa-deploy --replicas=1 >/dev/null 2>&1 \
   && k -n "${APP_NS}" wait --for=jsonpath='{.status.replicas}'=1 deploy/pa-deploy --timeout=120s >/dev/null 2>&1; then
  result positive scale PASS "1 -> 3 Ready -> 1"
else result positive scale FAIL "scale 3/1 did not converge"; fi
# UPDATE of a scheduled Pod (it has spec.nodeName): must be accepted (P-1 b).
pod="$(k -n "${APP_NS}" get pod -l app.kubernetes.io/instance=pa-deploy -o jsonpath='{.items[0].metadata.name}')"
guard
if out="$(k -n "${APP_NS}" label pod "${pod}" policy-admission=updated --overwrite 2>&1)"; then result positive pod-update PASS "label on scheduled pod ${pod} accepted"
else result positive pod-update FAIL "$(tail -1 <<<"${out}" | cut -c1-200)"; fi

# ---------------------------------------------------------------- summary
echo
log "results: ${RES}"
if [[ ${fails} -gt 0 ]]; then echo "FAILED: ${fails} case(s)"; exit 1; fi
echo "ALL CASES PASSED ($(wc -l <"${RES}" | tr -d ' '))"
