#!/usr/bin/env bash
# Section D lifecycle of ONE release on ONE kind test cluster, through the minimal helmfile:
#   sync -> Ready/Bound/IngressClass/Job/CronJob checks -> diff (plain + three-way) -> live drift check -> sync again
#   (manifest identical) -> ConfigMap change (rollout) -> revert (rollout) -> sync (no extra rollout) -> uninstall
#   (nothing of the release left, except what is kept by design) -> sync again -> final checks.
# Every write is preceded by uid-check.sh (rule A1). Logs: evidence/deploy/<env>/<app>/; result row: evidence/deploy/results.tsv
# Usage: bash deploy-test.sh <env: kind-130|kind-latest|disposable> <app>
# disposable = kp-p31-disposable (R2): no IngressClass there (A3 allows only the namespace and platform-vap), so the
# Ingress check expects spec.ingressClassName to stay empty instead of the default class nginx.
set -uo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV="$1"; APP="$2"; NS=kp-test
case "$ENV" in
  kind-*)     CTX="kind-kp-test-${ENV#kind-}"; export KUBECONFIG="$HOME/.kube/kp-test-kind.yaml"; WANTCLASS=nginx ;;
  disposable) CTX=kp-p31-disposable; export KUBECONFIG="$HOME/.kube/kp-p31-disposable.yaml"
              # expected class = the cluster's default IngressClass ("" while none exists: R2; nginx after K2)
              WANTCLASS="$(kubectl --context "$CTX" get ingressclass -o json | jq -r '[.items[] | select(.metadata.annotations["ingressclass.kubernetes.io/is-default-class"] == "true") | .metadata.name][0] // ""')" ;;
  *) echo "unknown env $ENV"; exit 2 ;;
esac
RUN="${KP_RUN:-$ENV}"   # K3: KP_RUN=disposable-k3 keeps R2 logs; KP_FIXTURES picks the fixture dir (helmfile)
L="$H/evidence/deploy/$RUN/$APP"; mkdir -p "$L"
k() { kubectl --context "$CTX" -n "$NS" "$@"; }
hf() { (cd "$H/helmfile" && helmfile -e "$ENV" --kube-context "$CTX" -l "name=$APP" "$@"); }
guard() { bash "$H/uid-check.sh" "$CTX" || { echo "UID MISMATCH: no write" >>"$L/steps.log"; exit 3; }; }
log() { echo "$(date -u +%T) $*" | tee -a "$L/steps.log"; }
SEL="app.kubernetes.io/instance=$APP"
rev() { helm --kube-context "$CTX" -n "$NS" status "$APP" -o json 2>/dev/null | jq -r .version; }
gens() { k get deploy,sts,ds,cronjob -l "$SEL" -o json | jq -r '.items[] | "\(.kind)/\(.metadata.name)=\(.metadata.generation)"' | sort | tr '\n' ' '; }

checks() {   # $1 = label; Ready / Bound / class / job / cronjob
  local tag=$1 r=PASS
  {
    echo "== $tag"
    for w in $(k get deploy,sts,ds -l "$SEL" -o name); do
      k rollout status "$w" --timeout=180s || r=FAIL
    done
    if [[ -n "$(k get pods -l "$SEL" -o name 2>/dev/null)" ]]; then
      k get pods -l "$SEL" -o wide
      nr="$(k get pods -l "$SEL" -o json | jq '[.items[] | select((.metadata.ownerReferences[0].kind // "") != "Job") | select(.status.phase != "Running" or ([.status.conditions[]? | select(.type=="Ready" and .status=="True")] | length) == 0)] | length')"
      [[ "$nr" == 0 ]] || { echo "pods not Ready: $nr"; r=FAIL; }
    fi
    for p in $(k get pvc -l "$SEL" -o name; k get pvc -o name | grep "/data-$APP-" ); do
      ph="$(k get "$p" -o jsonpath='{.status.phase} {.spec.storageClassName}')"; echo "$p $ph"; [[ "$ph" == "Bound standard" ]] || r=FAIL
    done
    for i in $(k get ingress -l "$SEL" -o name); do
      c="$(k get "$i" -o jsonpath='{.spec.ingressClassName}')"; echo "$i class='$c' expected='$WANTCLASS'"; [[ "$c" == "$WANTCLASS" ]] || r=FAIL
    done
    for j in $(k get job -l "$SEL" -o name); do
      k wait --for=condition=complete "$j" --timeout=180s || r=FAIL
    done
    for c in $(k get cronjob -l "$SEL" -o name); do echo "$c exists, schedule $(k get "$c" -o jsonpath='{.spec.schedule}')"; done
  } >>"$L/checks.log" 2>&1
  echo "$r"
}

diffs() {   # empty plain diff, empty three-way diff, no live drift
  local r=PASS
  hf diff --detailed-exitcode --suppress-secrets >"$L/diff-$1.log" 2>&1; local a=$?
  hf diff --detailed-exitcode --suppress-secrets --diff-args "--three-way-merge" >"$L/diff3-$1.log" 2>&1; local b=$?
  helm --kube-context "$CTX" -n "$NS" get manifest "$APP" >"$L/manifest-$1.yaml"
  python3 -I "$H/drift.py" "$KUBECONFIG" "$CTX" "$NS" "$L/manifest-$1.yaml" >"$L/drift-$1.log" 2>&1; local c=$?
  [[ $a == 0 && $b == 0 && $c == 0 ]] || r=FAIL
  echo "$r (diff rc=$a, three-way rc=$b, drift rc=$c: $(tail -1 "$L/drift-$1.log"))"
}

: >"$L/steps.log"
guard; hf sync >"$L/sync1.log" 2>&1; rc=$?
if [[ $rc != 0 ]]; then
  log "sync1 FAIL rc=$rc: $(grep -m1 -o 'universal-app: [^\"]\{0,160\}\|Error: .\{0,200\}' "$L/sync1.log")"
  printf '%s\t%s\tsync=FAIL(rc=%s)\n' "$RUN" "$APP" "$rc" >>"$H/evidence/deploy/results.tsv"; exit 1
fi
SYNC=PASS; R1="$(rev)"; log "sync1 PASS rev $R1"
READY="$(checks after-sync1)"; log "ready $READY"
DIFF="$(diffs after-sync1)"; log "diff+drift $DIFF"

guard; G0="$(gens)"; hf sync >"$L/sync2.log" 2>&1; R2="$(rev)"
helm --kube-context "$CTX" -n "$NS" get manifest "$APP" --revision "$R1" >"$L/m-r$R1.yaml"
helm --kube-context "$CTX" -n "$NS" get manifest "$APP" --revision "$R2" >"$L/m-r$R2.yaml"
if cmp -s "$L/m-r$R1.yaml" "$L/m-r$R2.yaml" && [[ "$(gens)" == "$G0" ]]; then IDEM="PASS (rev $R1->$R2 manifest identical, generations unchanged)"; else IDEM="FAIL (rev $R1->$R2)"; diff "$L/m-r$R1.yaml" "$L/m-r$R2.yaml" >"$L/idempotency.diff"; fi
log "idempotency $IDEM"

if k get configmap "$APP" >/dev/null 2>&1 && [[ -n "$(k get deploy,sts,ds,cronjob -l "$SEL" -o name)" ]]; then
  guard; G1="$(gens)"; KP_CM_PROBE=one hf sync >"$L/sync-cm1.log" 2>&1; a=$?; checks after-cm1 >/dev/null; G2="$(gens)"
  guard; hf sync >"$L/sync-cm2.log" 2>&1; b=$?; checks after-cm2 >/dev/null; G3="$(gens)"
  guard; hf sync >"$L/sync-cm3.log" 2>&1; c=$?; G4="$(gens)"
  echo -e "before   $G1\nchange   $G2\nrevert   $G3\nresync   $G4" >"$L/rollout.log"
  if [[ $a$b$c == 000 && "$G1" != "$G2" && "$G2" != "$G3" && "$G3" == "$G4" ]]; then CM="PASS (generation changed on change and on revert, not on re-sync)"; else CM="FAIL (rc $a$b$c; see rollout.log)"; fi
else
  CM="N/A (no ConfigMap or no long-running workload/CronJob)"
fi
log "configmap-rollout $CM"

guard; hf destroy >"$L/destroy.log" 2>&1; d=$?
k wait --for=delete pod -l "$SEL" --timeout=180s >>"$L/destroy.log" 2>&1 || true
left="$(k get all,cm,secret,pvc,ingress,hpa,pdb,networkpolicy,sa,role,rolebinding -l "$SEL" -o name 2>/dev/null; k get pvc -o name | grep "/data-$APP-")"
kept="$(k get pvc -o json | jq -r --arg a "$APP" '.items[] | select(.metadata.annotations["helm.sh/resource-policy"]=="keep" or (.metadata.name | startswith("data-" + $a + "-"))) | .metadata.name' | grep -E "^$APP$|^data-$APP-" | tr '\n' ' ')"
other="$(echo "$left" | grep -v -E "persistentvolumeclaim/($APP|data-$APP-.*)$" | grep . || true)"
echo -e "destroy rc=$d\nleft:\n$left\nkept by design: $kept" >"$L/uninstall.log"
guard; hf sync >"$L/sync-reinstall.log" 2>&1; e=$?
RE="$(checks after-reinstall)"
if [[ $d == 0 && -z "$other" && $e == 0 && $RE == PASS ]]; then UN="PASS (nothing left${kept:+ except PVC kept by design: $kept}; reinstall Ready)"; else UN="FAIL (destroy rc=$d, reinstall rc=$e, ready=$RE, left: $(echo $other))"; fi
log "uninstall-reinstall $UN"

FINAL="$(diffs final)"; log "final diff+drift $FINAL"
printf '%s\t%s\tsync=%s\tready=%s\tdiff=%s\tidempotent=%s\tcm-rollout=%s\tuninstall=%s\tfinal=%s\n' \
  "$RUN" "$APP" "$SYNC" "$READY" "$DIFF" "$IDEM" "$CM" "$UN" "$FINAL" >>"$H/evidence/deploy/results.tsv"
