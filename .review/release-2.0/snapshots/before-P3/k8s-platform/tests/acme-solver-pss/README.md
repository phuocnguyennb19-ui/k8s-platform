# ACME HTTP-01 solver pod vs PSS restricted (SEC-02 / NP-03, wave 2, 2026-11-27) — static

`solver-pod.yaml` transcribes the pod cert-manager v1.21.3 builds for an HTTP-01 challenge (`pkg/issuer/acme/http/pod.go`,
`buildDefaultPod`; default `ACMEHTTP01SolverRunAsNonRoot=true`). It is **not** cluster output. Static checks, all PASS on 2026-11-27:
the 8 PSS-restricted fields (yq checklist in `audit/remediation/wave-2/07-runtime-blockers.md`), kubeconform 1.30, Kyverno
`disallow-privileged-pods`, VAP `kp-pod-security` (rendered staging).

Why it holds only with the SEC-01 fence: a ClusterIssuer `podTemplate.spec.securityContext` REPLACES the whole pod securityContext
(`mergePodObjectMetaWithPodTemplate`), dropping runAsNonRoot/seccomp. The approved spec has no podTemplate and the VAP denies one.

Still runtime-only (staging or `kp-p31-disposable`): the image's USER must be a non-zero numeric UID (kubelet enforces runAsNonRoot);
PSA admission of the real pod in namespace `orders` (`enforce: restricted`); challenge reachability through NetworkPolicy
`allow-acme-http01-solver` (port value of `acmeSolverListenPort` not confirmed from source).
