# SEC-01 regression: ClusterIssuer content fence (wave 2, 2026-11-27) — kyverno CLI, local

Checks the **rendered** VAP `kp-boundary-k8s-cluster-infra` (release `platform-vap`) against ClusterIssuer create/update/delete
requests from the infra apply identity, plus fence self-protection and namespace-boundary cases.
Level: Local (kyverno 1.20 CEL evaluation). Not API-server or runtime evidence.

## Run

```bash
cd k8s-cluster-infra
APP_CHART=../k8s-platform/charts/universal-app helmfile -e dev template --skip-deps --selector tier=bootstrap-policy > /tmp/vap.yaml
yq 'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == "kp-boundary-k8s-cluster-infra")' /tmp/vap.yaml > /tmp/p.yaml
# harness policy per operation (see "Harness shims"); <OP> = CREATE | UPDATE | DELETE
yq "(.spec.variables[] | select(.name == \"ns\") | .expression) = \"request.kind.kind == 'ClusterIssuer' ? '' : (has(request.namespace) ? request.namespace : '')\" \
  | (.spec.validations[].expression) |= sub(\"request.operation\", \"'<OP>'\")" /tmp/p.yaml > /tmp/p.<OP>.yaml
cd ../k8s-platform/tests/clusterissuer-fence
kyverno apply /tmp/p.<OP>.yaml --resource cases/<id>.json --userinfo ctx/user-<user>.yaml --values-file ctx/values.yaml \
  --crd-paths crds/clusterissuers.yaml        # crds/issuers.yaml for N-NS-03
```

One line of `cases.tsv` (`id policy operation user expected why`) = one run. `fail` > 0 = deny, `pass` > 0 = allow, both 0 = skip
(matchCondition does not match the requester), `error` > 0 = the policy did not evaluate (counts as a mismatch).

| File | Content |
|---|---|
| `cases.tsv`, `cases/*.json` | 38 cases: 3 allowed, 25 ClusterIssuer content/name denials, 5 fence self-protection, 3 namespace boundary, 2 other identities |
| `results.dev.tsv`, `results.staging.tsv` | wave-2 policy: 38/38 OK on each env |
| `results-baseline-pre-wave2.dev.tsv` | same infra cases against the policy before wave 2: 22 content changes (server, email, key Secret, EAB, skipTLSVerify, caBundle, solvers, podTemplate, ingressTemplate, ingress.name, ca/selfSigned/vault/venafi, spec removed) were **allowed** |
| `crds/` | cert-manager v1.21.3 CRDs (the chart version in `clusters/<env>/infra/cert-manager/release.yaml`), for `--crd-paths` only |
| `ctx/` | requesters (infra/deploy/admin) and the namespace objects (`namespaceObject`), incl. application namespace `orders` |

## Harness shims (test-only; the rules under test are not changed)

1. `variables.ns`: kyverno CLI gives a cluster-scoped **CRD** object the namespace `default` (built-in cluster-scoped kinds get
   `''`). The API server sends no namespace for a cluster-scoped request. The shim makes `ns` empty for ClusterIssuer only.
2. `request.operation`: kyverno CLI simulates CREATE only. UPDATE/DELETE runs replace `request.operation` with the literal. The rules
   read `object` (the new state), so an UPDATE or PATCH (PATCH reaches admission as UPDATE) with given content takes the same path as
   a CREATE with that content. For DELETE the API server sends `object: null`; the shimmed run still has an object, which only the
   content rules read, and those rules skip DELETE.

## Found while writing this suite

`toJson` of the approved spec is not a valid CEL literal for the type checker (map values of different types) — the policy would not
have compiled and, with `failurePolicy: Fail`, would have denied every infra write. platform-vap now emits the literal through
`kp.cel` (every element wrapped in `dyn()`).

## Not covered here (needs a cluster: `08-final-blockers.md` §C / wave-2 `09-remaining-blockers.md`)

- API-server type checking of `object.spec == variables.issuers[...]` against the CRD schema (status.typeChecking).
- Real UPDATE/PATCH/DELETE admission, `oldObject`, and Helm upgrade/uninstall of `cluster-issuers` through the fence.
- RBAC itself (RBAC is evaluated before admission; this suite tests only the VAP layer).
