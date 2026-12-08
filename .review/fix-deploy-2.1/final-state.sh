#!/usr/bin/env bash
# E: read-only final state of the kind test clusters: identity, releases, workloads, and for every release an empty
# helmfile diff (plain + three-way) and no live drift. Usage: bash final-state.sh > evidence/final-state.log
set -uo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for ENV in kind-130 kind-latest disposable; do
  case "$ENV" in
    disposable) CTX=kp-p31-disposable; export KUBECONFIG="$HOME/.kube/kp-p31-disposable.yaml"; export KP_FIXTURES=../k3/fixtures ;;  # K3 state
    *) CTX="kind-kp-test-${ENV#kind-}"; export KUBECONFIG="$HOME/.kube/kp-test-kind.yaml"; unset KP_FIXTURES ;;
  esac
  echo "################ $CTX"
  echo "server: $(kubectl config view --context "$CTX" --minify -o jsonpath='{.clusters[0].cluster.server}')"
  echo "kube-system uid: $(kubectl --context "$CTX" get ns kube-system -o jsonpath='{.metadata.uid}') (recorded $(cat "$H/evidence/uid-$CTX.txt"))"
  echo "server version: $(kubectl --context "$CTX" get --raw /version | jq -r .gitVersion)"
  kubectl --context "$CTX" get ns kp-test --show-labels
  helm --kube-context "$CTX" -n kp-test list -a
  kubectl --context "$CTX" -n kp-test get deploy,sts,ds,job,cronjob,pvc,ingress,hpa,pdb,networkpolicy -o wide 2>&1 | cut -c1-180
  kubectl --context "$CTX" -n kp-test get pods -o wide | cut -c1-140
  for rel in $(helm --kube-context "$CTX" -n kp-test list -q); do
    (cd "$H/helmfile" && helmfile -e "$ENV" --kube-context "$CTX" -l "name=$rel" diff --detailed-exitcode --suppress-secrets >/dev/null 2>&1); a=$?
    (cd "$H/helmfile" && helmfile -e "$ENV" --kube-context "$CTX" -l "name=$rel" diff --detailed-exitcode --suppress-secrets --diff-args "--three-way-merge" >/dev/null 2>&1); b=$?
    helm --kube-context "$CTX" -n kp-test get manifest "$rel" >"$H/evidence/final-manifest-$ENV-$rel.yaml"
    d="$(python3 -I "$H/drift.py" "$KUBECONFIG" "$CTX" kp-test "$H/evidence/final-manifest-$ENV-$rel.yaml" 2>&1 | tail -1)"
    printf 'release %-13s diff rc=%s three-way rc=%s %s\n' "$rel" "$a" "$b" "$d"
  done
done
