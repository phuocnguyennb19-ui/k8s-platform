"""Local CEL validation harness for the Phase 3.1 draft VAPs (kyverno CLI 1.20, no cluster).

Usage: python3 -I harness.py <p31-dir>   -> prints a markdown table; exit 1 if any case deviates from expectation.
Limits (documented in PHASE-3.1-CEL-VALIDATION.md): kyverno evaluates CEL dynamically (no OpenAPI type-check),
has no oldObject (UPDATE checks use *-harness policies where oldObject is passed as params), cannot simulate
subresource requests (TokenRequest) and loads one CRD file per run.
"""
import copy
import json
import os
import subprocess
import sys
import tempfile

D = sys.argv[1]
POL = os.path.join(D, "policies")
UI = {
    "infra": {"username": "ci-infra", "groups": ["kp:k8s-cluster-infra:apply", "system:authenticated"]},
    "deploy": {"username": "ci-deploy", "groups": ["kp:k8s-deploy:apply", "system:authenticated"]},
    "bootstrap": {"username": "admin", "groups": ["kp:platform:bootstrap", "system:authenticated"]},
    "cainjector": {"username": "system:serviceaccount:cert-manager:cert-manager-cainjector",
                   "groups": ["system:serviceaccounts", "system:serviceaccounts:cert-manager", "system:authenticated"]},
    "certmanager": {"username": "system:serviceaccount:cert-manager:cert-manager",
                    "groups": ["system:serviceaccounts", "system:serviceaccounts:cert-manager", "system:authenticated"]},
    "eso": {"username": "system:serviceaccount:external-secrets:external-secrets",
            "groups": ["system:serviceaccounts", "system:serviceaccounts:external-secrets", "system:authenticated"]},
    "operator": {"username": "system:serviceaccount:monitoring:kube-prometheus-stack-operator",
                 "groups": ["system:serviceaccounts", "system:serviceaccounts:monitoring", "system:authenticated"]},
    "rs-controller": {"username": "system:serviceaccount:kube-system:replicaset-controller",
                      "groups": ["system:serviceaccounts", "system:serviceaccounts:kube-system", "system:authenticated"]},
}


def dep(ns, name, sa=None, image="busybox:1.36", kind="Deployment", init=None, extra=None):
    spec = {"containers": [{"name": "c", "image": image}]}
    if sa is not None:
        spec["serviceAccountName"] = sa
    if init:
        spec["initContainers"] = [{"name": "i", "image": init}]
    if extra:
        spec.update(extra)
    meta = {"name": name, "namespace": ns}
    if kind == "Pod":
        return {"apiVersion": "v1", "kind": "Pod", "metadata": meta, "spec": spec}
    tpl = {"metadata": {"labels": {"a": "b"}}, "spec": spec}
    if kind == "CronJob":
        return {"apiVersion": "batch/v1", "kind": "CronJob", "metadata": meta,
                "spec": {"schedule": "* * * * *", "jobTemplate": {"spec": {"template": tpl}}}}
    if kind == "Job":
        return {"apiVersion": "batch/v1", "kind": "Job", "metadata": meta, "spec": {"template": tpl}}
    if kind == "ReplicationController":
        return {"apiVersion": "v1", "kind": "ReplicationController", "metadata": meta, "spec": {"selector": {"a": "b"}, "template": tpl}}
    return {"apiVersion": "apps/v1", "kind": kind, "metadata": meta, "spec": {"selector": {"matchLabels": {"a": "b"}}, "template": tpl}}


ESO_IMG = "ghcr.io/external-secrets/external-secrets:v2.15.0"
OLD_VWC = json.load(open(os.path.join(D, "res/old-vwc.json")))
OLD_CRD = json.load(open(os.path.join(D, "res/old-crd.json")))


def vwc(mut):
    o = copy.deepcopy(OLD_VWC)
    mut(o)
    return o


def crd(mut):
    o = copy.deepcopy(OLD_CRD)
    mut(o)
    return o


def prom(mut=None, name="kube-prometheus-stack-prometheus"):
    o = {"apiVersion": "monitoring.coreos.com/v1", "kind": "Prometheus", "metadata": {"name": name, "namespace": "monitoring"},
         "spec": {"serviceAccountName": "kube-prometheus-stack-prometheus", "image": "quay.io/prometheus/prometheus:v3.16.0-distroless"}}
    if mut:
        mut(o)
    return o


def ns(name, enforce=None):
    o = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": name}}
    if enforce:
        o["metadata"]["labels"] = {"pod-security.kubernetes.io/enforce": enforce}
    return o


def cr(name, extra):
    o = {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRole", "metadata": {"name": name}, "rules": []}
    o.update(extra)
    return o


NE = "kube-prometheus-stack-prometheus-node-exporter"


def ne_pod(ns_, owner=True, path="/proc", sa=NE):
    p = dep(ns_, "ne-x", sa=sa, image="quay.io/prometheus/node-exporter:v1.12.1-distroless", kind="Pod",
            extra={"hostPID": True, "hostNetwork": True, "volumes": [{"name": "h", "hostPath": {"path": path}}]})
    if owner:
        p["metadata"]["ownerReferences"] = [{"apiVersion": "apps/v1", "kind": "DaemonSet", "name": NE, "uid": "u"}]
    return p


# (id, policy, user, resource, expected: pass|fail|skip, note, params, crd)
CASES = [
    ("A1", "kp-workload-identity", "infra", dep("monitoring", "evil", "kube-prometheus-stack-operator"), "fail", "Deployment unmapped, controller SA", None, None),
    ("A2", "kp-workload-identity", "infra", dep("monitoring", "evil"), "fail", "serviceAccountName omitted (default) in infra ns", None, None),
    ("A3", "kp-workload-identity", "infra", dep("monitoring", "evil", ""), "fail", "serviceAccountName empty string", None, None),
    ("A4", "kp-workload-identity", "infra", dep("external-secrets", "external-secrets", "external-secrets", image="evil.example/x:1"), "fail", "mapped workload, unapproved image", None, None),
    ("A5", "kp-workload-identity", "infra", dep("external-secrets", "external-secrets", "external-secrets", image=ESO_IMG, init="evil.example/x:1"), "fail", "mapped workload, unapproved initContainer image", None, None),
    ("A6", "kp-workload-identity", "infra", dep("external-secrets", "external-secrets", "default", image=ESO_IMG), "fail", "mapped workload, explicit default SA", None, None),
    ("A7", "kp-workload-identity", "infra", dep("cert-manager", "cert-manager", "cert-manager-cainjector", image="quay.io/jetstack/cert-manager-controller:v1.21.3"), "fail", "mapped name, another controller SA", None, None),
    ("A8", "kp-workload-identity", "infra", dep("monitoring", "evil", "kube-prometheus-stack-operator", kind="StatefulSet"), "fail", "StatefulSet", None, None),
    ("A9", "kp-workload-identity", "infra", dep("monitoring-node", "evil", NE, kind="DaemonSet", extra={"hostPID": True}), "fail", "DaemonSet unmapped (hostPID)", None, None),
    ("A10", "kp-workload-identity", "infra", dep("cert-manager", "evil", "cert-manager-cainjector", kind="Job"), "fail", "Job", None, None),
    ("A11", "kp-workload-identity", "infra", dep("cert-manager", "evil", "cert-manager", kind="CronJob"), "fail", "CronJob", None, None),
    ("A12", "kp-workload-identity", "infra", dep("monitoring", "evil", "kube-prometheus-stack-operator", kind="ReplicationController"), "fail", "ReplicationController", None, None),
    ("A13", "kp-workload-identity", "infra", dep("external-secrets", "evil", "external-secrets", kind="ReplicaSet"), "fail", "ReplicaSet", None, None),
    ("A14", "kp-workload-identity", "infra", dep("monitoring", "evil", kind="Pod"), "fail", "Pod", None, None),
    ("A15", "kp-workload-identity", "infra", dep("external-secrets", "external-secrets", "external-secrets", image=ESO_IMG, extra={"ephemeralContainers": [{"name": "e", "image": ESO_IMG}]}), "fail", "ephemeralContainers in template", None, None),
    ("A16", "kp-workload-identity", "infra", dep("external-secrets", "external-secrets", "external-secrets", image=ESO_IMG), "pass", "positive: mapped name+SA+image", None, None),
    ("A17", "kp-workload-identity", "deploy", dep("web", "app"), "pass", "consumer default SA in own ns", None, None),
    ("A18", "kp-workload-identity", "deploy", dep("web", "app", "kube-prometheus-stack-operator"), "pass", "consumer SA with same NAME in its own ns (not protected)", None, None),
    ("A19", "kp-workload-identity", "deploy", dep("monitoring", "x", "default"), "fail", "consumer workload in infra ns", None, None),
    ("A20", "kp-workload-identity", "operator", dep("monitoring", "evil", "kube-prometheus-stack-operator", kind="StatefulSet"), "skip", "requester = operator SA: not matched (indirect path -> kp-operator-cr-guard)", None, None),
    ("O1", "kp-operator-cr-guard", "infra", prom(name="evil"), "fail", "Prometheus CR unmapped", None, "prometheuses"),
    ("O2", "kp-operator-cr-guard", "infra", prom(lambda o: o["spec"].update(serviceAccountName="kube-prometheus-stack-operator")), "fail", "mapped CR, operator SA", None, "prometheuses"),
    ("O3", "kp-operator-cr-guard", "infra", prom(lambda o: o["spec"].update(containers=[{"name": "x", "image": "busybox", "securityContext": {"privileged": True}}])), "fail", "containers injection", None, "prometheuses"),
    ("O4", "kp-operator-cr-guard", "infra", prom(lambda o: o["spec"].update(hostNetwork=True)), "fail", "hostNetwork", None, "prometheuses"),
    ("O5", "kp-operator-cr-guard", "infra", prom(lambda o: o["spec"].update(volumes=[{"name": "h", "hostPath": {"path": "/"}}])), "fail", "hostPath volume", None, "prometheuses"),
    ("O6", "kp-operator-cr-guard", "infra", prom(lambda o: o["spec"].update(image="evil.example/prom:1")), "fail", "unapproved image", None, "prometheuses"),
    ("O7", "kp-operator-cr-guard", "infra", prom(lambda o: o["spec"].update(initContainers=[{"name": "i", "image": "busybox"}])), "fail", "initContainers injection", None, "prometheuses"),
    ("O8", "kp-operator-cr-guard", "infra", prom(), "pass", "positive: rendered CR", None, "prometheuses"),
    ("N1", "kp-namespace-guard", "infra", ns("monitoring", "restricted"), "fail", "create reserved infra namespace", None, None),
    ("N2", "kp-namespace-guard", "deploy", ns("kp-new", "privileged"), "fail", "new namespace PSA privileged", None, None),
    ("N3", "kp-namespace-guard", "deploy", ns("kp-new"), "fail", "new namespace without PSA label", None, None),
    ("N4", "kp-namespace-guard", "deploy", ns("kp-new", "restricted"), "pass", "positive: new namespace restricted", None, None),
    ("N5", "kp-namespace-guard", "deploy", ns("kube-system", "baseline"), "fail", "create system namespace name", None, None),
    ("N6", "kp-namespace-guard", "bootstrap", ns("monitoring", "privileged"), "skip", "bootstrap not matched", None, None),
    ("NU1", "kp-namespace-guard-harness", "eso", ns("monitoring", "privileged"), "fail", "UPDATE: ESO SA changes PSA label (old=restricted)", ns("monitoring", "restricted"), None),
    ("NU2", "kp-namespace-guard-harness", "infra", ns("monitoring", "restricted"), "pass", "UPDATE: labels unchanged", ns("monitoring", "restricted"), None),
    ("NU3", "kp-namespace-guard-harness", "deploy", ns("web"), "fail", "UPDATE: remove PSA label", ns("web", "baseline"), None),
    ("C1", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0]["clientConfig"].update(caBundle="TkVXQ0E=")), "pass", "only caBundle changed", OLD_VWC, None),
    ("C2", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0]["rules"][0].update(apiGroups=["*"], resources=["*"])), "fail", "rules broadened", OLD_VWC, None),
    ("C3", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0]["clientConfig"]["service"].update(name="evil")), "fail", "clientConfig.service changed", OLD_VWC, None),
    ("C4", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0].update(clientConfig={"url": "https://evil.example/"})), "fail", "service replaced by url", OLD_VWC, None),
    ("C5", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0].update(failurePolicy="Ignore")), "fail", "failurePolicy changed", OLD_VWC, None),
    ("C6", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"].append(dict(copy.deepcopy(o["webhooks"][0]), name="evil.example.com"))), "fail", "webhook appended", OLD_VWC, None),
    ("C7", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0].update(namespaceSelector={})), "fail", "namespaceSelector changed", OLD_VWC, None),
    ("C8", "kp-cabundle-only-harness", "cainjector", vwc(lambda o: o["webhooks"][0].update(timeoutSeconds=1)), "fail", "timeoutSeconds changed", OLD_VWC, None),
    ("C9", "kp-cabundle-only-harness", "infra", vwc(lambda o: o["webhooks"][0].update(failurePolicy="Ignore")), "skip", "infra not a CA writer (blocked by RBAC under Option C)", OLD_VWC, None),
    ("D1", "kp-crd-guard-harness", "cainjector", crd(lambda o: o["spec"].update(conversion={"strategy": "Webhook", "webhook": {"conversionReviewVersions": ["v1"], "clientConfig": {"service": {"namespace": "monitoring", "name": "evil"}}}})), "fail", "conversion None -> Webhook", OLD_CRD, None),
    ("D2", "kp-crd-guard-harness", "infra", crd(lambda o: o["spec"]["versions"][0].update(name="v2")), "fail", "drop stored version v1", OLD_CRD, None),
    ("D3", "kp-crd-guard-harness", "infra", crd(lambda o: o["metadata"].setdefault("labels", {}).update({"x": "y"})), "pass", "positive: metadata/schema change only", OLD_CRD, None),
    ("D4", "kp-crd-guard-harness", "bootstrap", crd(lambda o: o["spec"].update(conversion={"strategy": "Webhook"})), "skip", "bootstrap not matched", OLD_CRD, None),
    ("S1", "kp-system-namespace-guard", "infra", dep("kube-system", "evil", kind="Pod"), "fail", "CI Pod in kube-system", None, None),
    ("S2", "kp-system-namespace-guard", "certmanager", dep("kube-system", "evil", kind="Pod"), "fail", "cert-manager SA Pod in kube-system", None, None),
    ("S3", "kp-system-namespace-guard", "eso", dep("kube-system", "evil"), "fail", "ESO SA Deployment in kube-system", None, None),
    ("S4", "kp-system-namespace-guard", "rs-controller", dep("kube-system", "coredns-x", kind="Pod"), "skip", "system controller not matched", None, None),
    ("S5", "kp-system-namespace-guard", "deploy", dep("web", "app"), "pass", "consumer in own ns", None, None),
    ("S6", "kp-system-namespace-guard", "certmanager", dep("web", "cm-acme-http-solver-x", kind="Pod"), "pass", "cert-manager Pod in app ns (solver guard decides)", None, None),
    ("M1", "kp-certmanager-solver-guard", "certmanager", dict(dep("web", "s", kind="Pod", image="quay.io/jetstack/cert-manager-acmesolver:v1.21.3"), metadata={"name": "s", "namespace": "web", "labels": {"acme.cert-manager.io/http01-solver": "true"}}), "pass", "solver pod", None, None),
    ("M2", "kp-certmanager-solver-guard", "certmanager", dict(dep("web", "s", kind="Pod", image="busybox"), metadata={"name": "s", "namespace": "web", "labels": {"acme.cert-manager.io/http01-solver": "true"}}), "fail", "solver label, foreign image", None, None),
    ("M3", "kp-certmanager-solver-guard", "certmanager", dep("web", "s", kind="Pod", image="quay.io/jetstack/cert-manager-acmesolver:v1.21.3"), "fail", "no solver label", None, None),
    ("M4", "kp-certmanager-solver-guard", "certmanager", dict(dep("web", "s", "privileged-sa", kind="Pod", image="quay.io/jetstack/cert-manager-acmesolver:v1.21.3"), metadata={"name": "s", "namespace": "web", "labels": {"acme.cert-manager.io/http01-solver": "true"}}), "fail", "solver with non-default SA", None, None),
    ("R1", "kp-rbac-content", "infra", cr("x", {"aggregationRule": {"clusterRoleSelectors": [{"matchLabels": {"kubernetes.io/bootstrapping": "rbac-defaults"}}]}}), "fail", "aggregationRule", None, None),
    ("R2", "kp-rbac-content", "infra", cr("x", {"metadata": {"name": "x", "labels": {"rbac.authorization.k8s.io/aggregate-to-admin": "true"}}}), "fail", "aggregate-to-admin label", None, None),
    ("R3", "kp-rbac-content", "infra", cr("x", {}), "pass", "plain ClusterRole", None, None),
    ("R4", "kp-rbac-content", "bootstrap", cr("x", {"aggregationRule": {"clusterRoleSelectors": []}}), "skip", "bootstrap not matched", None, None),
    ("P1", "kp-pod-security-infra-harness", "rs-controller", ne_pod("monitoring-node"), "pass", "node-exporter pod in monitoring-node", None, None),
    ("P2", "kp-pod-security-infra-harness", "rs-controller", ne_pod("monitoring"), "fail", "host access in monitoring", None, None),
    ("P3", "kp-pod-security-infra-harness", "rs-controller", ne_pod("monitoring-node", owner=False), "fail", "host access without node-exporter owner", None, None),
    ("P4", "kp-pod-security-infra-harness", "rs-controller", ne_pod("monitoring-node", path="/etc"), "fail", "hostPath outside /,/proc,/sys", None, None),
    ("P5", "kp-pod-security-infra-harness", "rs-controller", dep("cert-manager", "x", kind="Pod", extra={}) | {"spec": {"containers": [{"name": "c", "image": "busybox", "securityContext": {"privileged": True}}]}}, "fail", "privileged container", None, None),
]


def cel(v):
    """JSON -> CEL literal; every element wrapped in dyn() so heterogeneous maps type-check."""
    if isinstance(v, dict):
        return "{" + ", ".join(f"{cel(k)}: dyn({cel(x)})" for k, x in v.items()) + "}"
    if isinstance(v, list):
        return "[" + ", ".join(f"dyn({cel(x)})" for x in v) + "]"
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "null"
    if isinstance(v, (int, float)):
        return repr(v)
    return json.dumps(str(v))  # CEL double-quoted strings share JSON escapes (\\n, \\", \\uXXXX)


def literal_policy(policy_path, old, out):
    """Harness only: replace `params` (old object) by a literal CEL variable `variables.old`."""
    pol = json.loads(subprocess.run(["yq", "-o=json", ".", policy_path], capture_output=True, text=True).stdout)
    pol["spec"].pop("paramKind", None)
    pol["spec"]["variables"] = [{"name": "old", "expression": cel(old)}] + pol["spec"].get("variables", [])
    for v in pol["spec"]["validations"]:
        v["expression"] = v["expression"].replace("params.", "variables.old.")
    tmp = out + ".json"
    json.dump(pol, open(tmp, "w"))
    open(out, "w").write(subprocess.run(["yq", "-P", "-o=yaml", ".", tmp], capture_output=True, text=True).stdout)


def run(case):
    cid, pol, user, res, exp, note, params, crdname = case
    with tempfile.TemporaryDirectory() as t:
        rf, uf = os.path.join(t, "r.json"), os.path.join(t, "u.yaml")
        json.dump(res, open(rf, "w"))
        json.dump({"userInfo": UI[user]}, open(uf, "w"))
        policy = os.path.join(POL, pol + ".yaml")
        cmd = ["kyverno", "apply", policy, "--resource", rf, "-u", uf]
        if params is not None:
            lp = os.path.join(t, "pol.yaml")
            literal_policy(policy, params, lp)
            cmd = ["kyverno", "apply", lp, "--resource", rf, "-u", uf]
        if crdname:
            cmd += ["--crd-paths", os.path.join(D, "crds", crdname + ".yaml")]
        out = subprocess.run(cmd, capture_output=True, text=True).stdout
    line = [x for x in out.splitlines() if x.startswith("pass:")]
    s = line[0] if line else out.strip().splitlines()[-1:]
    got = "error"
    if line:
        n = dict(kv.split(": ") for kv in line[0].split(", "))
        got = "fail" if int(n["fail"]) else "pass" if int(n["pass"]) else "error" if int(n["error"]) else "skip"
    return got, s


def main():
    bad = 0
    print("| ID | Policy | Requester | Case | Expected | Got | Match |")
    print("|---|---|---|---|---|---|---|")
    for c in CASES:
        got, _ = run(c)
        ok = got == c[4]
        bad += not ok
        print(f"| {c[0]} | {c[1]} | {c[2]} | {c[5]} | {c[4]} | {got} | {'OK' if ok else '**MISMATCH**'} |")
    print(f"\nTOTAL {len(CASES)}, MISMATCH {bad}")
    sys.exit(1 if bad else 0)


main()
