# Shared settings of the release-2.0 review tools (sourced). Never contacts a cluster.
export KUBECONFIG=/dev/null
R3="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KROOT="$(cd "$R3/../../.." && pwd)"          # .../kubernetes
REPOS=(k8s-platform k8s-deploy k8s-cluster-infra k8s-platform-service)
# Generated/working dirs never part of the source tree compared or patched.
RSYNC_EX=(--exclude .git/ --exclude /.review/ --exclude .verify/ --exclude .validate/ --exclude .tmp/ --exclude __pycache__/ --exclude .DS_Store)
DIFF_EX=(-x .git -x .review -x .verify -x .validate -x .tmp -x __pycache__ -x .DS_Store)
