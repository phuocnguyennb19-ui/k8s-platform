# eso-crds (DRAFT, Phase 3.2)

Bootstrap-owned CRDs of External Secrets Operator (Option A of docs/phase-3.1/PHASE-3.1-DECISION-RECOMMENDATIONS.md §2).
Not referenced by any helmfile; nothing here is applied. Design and test plan: k8s-platform/docs/phase-3.2/ESO-CRD-OWNERSHIP.md.

- `templates/crds.tpl` (`.tpl`: a Helm template, so validate-repo yamllint does not parse it) renders `files/crds.yaml`: 25 CRDs from external-secrets chart 2.15.0 (`helm template --set installCRDs=true`), plus
  `helm.sh/resource-policy: keep` and `app.kubernetes.io/part-of: platform-bootstrap`. Regenerate: `bash vendor.sh <version>`.
- `release.yaml.draft`: bootstrap-tier release; `controller-values.patch.yaml`: controller changes, in two steps.

Migration (existing cluster, each step approved separately; bootstrap identity):
1. Snapshot CRDs + ESO custom resources (metadata of target Secrets only).
2. Controller release: `crds.annotations: {helm.sh/resource-policy: keep}` -> upgrade (CRDs get `keep`).
3. Controller release: `installCRDs: false` -> upgrade. Helm skips deleting `keep` resources; verify 25 CRDs + all CRs remain.
4. Re-label CRD ownership for the new release (`meta.helm.sh/release-name=external-secrets-crds`,
   `meta.helm.sh/release-namespace=external-secrets`), then install `external-secrets-crds` (Helm adopts).
5. Verify reconcile; from now on CRD upgrades = bootstrap release first, controller after.
New cluster: install `external-secrets-crds` (bootstrap) before the controller (`installCRDs: false` from the start).
