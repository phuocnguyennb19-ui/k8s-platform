#!/usr/bin/env bash
# Regenerate files/crds.yaml from the upstream external-secrets chart (DRAFT, Phase 3.2). Offline if the chart is cached.
#   bash drafts/eso-crds/vendor.sh 2.15.0
# Adds helm.sh/resource-policy: keep so even uninstalling this release never deletes CRDs (deleting a CRD deletes every
# ExternalSecret/SecretStore and, through ownerReferences, every Secret they own).
set -euo pipefail
VERSION="${1:?chart version, e.g. 2.15.0}"
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/eso-crds.XXXXXX")"
trap 'rm -rf "${W}"' EXIT
helm pull oci://ghcr.io/external-secrets/charts/external-secrets --version "${VERSION}" --untar --untardir "${W}" >/dev/null
helm template external-secrets "${W}/external-secrets" --set installCRDs=true |
  yq 'select(.kind == "CustomResourceDefinition") | .metadata.annotations."helm.sh/resource-policy" = "keep" |
      .metadata.labels."app.kubernetes.io/part-of" = "platform-bootstrap"' >"${HERE}/files/crds.yaml"
grep -c '^kind: CustomResourceDefinition' "${HERE}/files/crds.yaml"
