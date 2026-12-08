#!/usr/bin/env bash
# Guard run before EVERY write to a test cluster (rule A1): the kube-system namespace UID of <context> must equal the one
# recorded at the start of the session (evidence/uid-<context>.txt). Only kind-kp-test-* and kp-p31-disposable are accepted;
# each is read from its own single-context kubeconfig (never ~/.kube/config).
# Usage: bash uid-check.sh <context> && <write command>     Exit 0 = same cluster; 1 = mismatch / unreachable / not allowed.
set -uo pipefail
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ctx="${1:?context}"
case "$ctx" in kind-kp-test-*) kc="$HOME/.kube/kp-test-kind.yaml" ;; kp-p31-disposable) kc="$HOME/.kube/kp-p31-disposable.yaml" ;; *) echo "uid-check: context $ctx is not an allowed write target" | tee -a "$H/evidence/uid-checks.log"; exit 1 ;; esac
want="$(cat "$H/evidence/uid-$ctx.txt" 2>/dev/null)" || { echo "uid-check: no recorded UID for $ctx" | tee -a "$H/evidence/uid-checks.log"; exit 1; }
got="$(kubectl --kubeconfig "$kc" --context "$ctx" --request-timeout=10s get ns kube-system -o jsonpath='{.metadata.uid}' 2>/dev/null)"
if [[ -n "$want" && "$got" == "$want" ]]; then
  echo "$(date -u +%FT%TZ) OK   $ctx kube-system uid $got" >>"$H/evidence/uid-checks.log"; exit 0
fi
echo "$(date -u +%FT%TZ) STOP $ctx kube-system uid '$got' != recorded '$want'" | tee -a "$H/evidence/uid-checks.log"; exit 1
