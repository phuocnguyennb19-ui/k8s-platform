#!/usr/bin/env python3
"""Phase 3.3 Part 2a: regression cases for F-2A-1 / F-2A-2 against the RENDERED platform-vap policy (kyverno CLI, local).

Usage: python3 gen_cases.py <render-dir>   (render-dir = helmfile template --output-dir of k8s-cluster-infra, one env)
Writes cases/ (one resource per file), policy/ (policies copied from the render) and cases.tsv (id, file, user, expected, why).
Positives come from objects the real releases render; negatives are attack variants. kyverno CLI evaluates CREATE only:
every rule here reads `object` (the new state), so UPDATE/PATCH take the same path, but that is not proven by this harness.
"""
import json
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
INFRA = "kp:k8s-cluster-infra:apply"
DEPLOY = "kp:k8s-deploy:apply"
PSA = "pod-security.kubernetes.io"


def yq_json(path, expr):
    out = subprocess.run(["yq", "-o=json", "-I0", expr, str(path)], check=True, capture_output=True, text=True).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip() and line.strip() != "null"]


def rb(name, ns, role_kind, role_name, subjects):
    return {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": name, "namespace": ns},
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": role_kind, "name": role_name}, "subjects": subjects}


def sa(ns, name):
    return {"kind": "ServiceAccount", "name": name, "namespace": ns}


def grp(name):
    return {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": name}


def ns_obj(name, labels):
    return {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": name, "labels": labels}}


def infra_labels(level, **extra):
    labels = {"app.kubernetes.io/part-of": "k8s-cluster-infra", f"{PSA}/enforce": level, f"{PSA}/audit": "restricted",
              f"{PSA}/warn": "restricted"}
    labels.update(extra)
    return {k: v for k, v in labels.items() if v is not None}


def pod_spec(**kw):
    c = {"name": "c", "image": "busybox:1.36.1"}
    c.update(kw.pop("container", {}))
    spec = {"containers": [c]}
    spec.update(kw)
    return spec


def workload(kind, ns, spec, group="apps"):
    api = {"apps": "apps/v1", "batch": "batch/v1", "": "v1"}[group]
    meta = {"name": f"x-{kind.lower()}", "namespace": ns}
    tmpl = {"metadata": {"labels": {"a": "b"}}, "spec": spec}
    if kind == "Pod":
        return {"apiVersion": api, "kind": kind, "metadata": meta, "spec": spec}
    if kind == "CronJob":
        return {"apiVersion": api, "kind": kind, "metadata": meta,
                "spec": {"schedule": "* * * * *", "jobTemplate": {"spec": {"template": tmpl}}}}
    if kind == "Job":
        return {"apiVersion": api, "kind": kind, "metadata": meta, "spec": {"template": tmpl}}
    return {"apiVersion": api, "kind": kind, "metadata": meta, "spec": {"selector": {"matchLabels": {"a": "b"}}, "template": tmpl}}


def main():
    render = pathlib.Path(sys.argv[1])
    vap_file = render / "platform-vap/universal-app/templates/extra-objects.yaml"
    policy_dir, case_dir = HERE / "policy", HERE / "cases"
    for d in (policy_dir, case_dir):
        d.mkdir(exist_ok=True)
        for f in d.glob("*.yaml"):
            f.unlink()
    for name in ("kp-boundary-k8s-cluster-infra", "kp-boundary-k8s-deploy"):
        out = subprocess.run(["yq", f'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == "{name}")', str(vap_file)],
                             check=True, capture_output=True, text=True).stdout
        (policy_dir / f"{name}.yaml").write_text(f"# copied from {vap_file.relative_to(render.parent)} by gen_cases.py\n" + out)

    cases = []

    def add(cid, obj, expect, why, user=INFRA, policy="kp-boundary-k8s-cluster-infra"):
        f = case_dir / f"{cid}.yaml"
        f.write_text(json.dumps(obj, indent=1) + "\n")
        cases.append((cid, policy, user, expect, why))

    # ---- positives from the render ----
    for f in sorted((render / "cert-manager").rglob("*.yaml")):
        for o in yq_json(f, 'select(.kind == "RoleBinding" and .metadata.namespace == "kube-system")'):
            add(f"P-KS-{o['metadata']['name'].replace(':', '_')}", o, "pass", "rendered cert-manager kube-system RoleBinding")
    for o in yq_json(render / "namespaces-infra/universal-app/templates/extra-objects.yaml", "."):
        add(f"P-NSINFRA-{o['kind']}-{o['metadata'].get('namespace', '-')}-{o['metadata']['name']}", o, "pass", "rendered namespaces-infra object")
    for f in sorted(render.rglob("*.yaml")):
        rel = f.relative_to(render).parts[0]
        if rel in ("platform-rbac", "platform-vap", "namespaces-infra"):
            continue
        for o in yq_json(f, 'select(.kind == "Deployment" or .kind == "DaemonSet" or .kind == "StatefulSet" or .kind == "Job" or .kind == "CronJob" or .kind == "Pod")'):
            add(f"P-WL-{rel}-{o['kind']}-{o['metadata']['name']}", o, "pass", f"rendered {rel} workload")

    # ---- F-2A-1: kube-system RoleBindings ----
    cm = [sa("cert-manager", "cert-manager")]
    add("N-KS-01", rb("cert-manager:leaderelection", "kube-system", "ClusterRole", "kp-infra-writer", [grp(INFRA)]), "fail", "F-2A-1 exploit: allowlisted name, ClusterRole kp-infra-writer, infra Group")
    add("N-KS-02", rb("cert-manager:leaderelection", "kube-system", "ClusterRole", "cert-manager:leaderelection", cm), "fail", "roleRef kind ClusterRole instead of Role")
    add("N-KS-03", rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager-cainjector:leaderelection", cm), "fail", "roleRef another Role name")
    add("N-KS-04", rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager:leaderelection", [sa("cert-manager", "default")]), "fail", "wrong ServiceAccount name")
    add("N-KS-05", rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager:leaderelection", [sa("kube-system", "default")]), "fail", "ServiceAccount kube-system/default (minikube-rbac target)")
    add("N-KS-06", rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager:leaderelection", cm + [grp(INFRA)]), "fail", "correct SA plus extra infra Group")
    add("N-KS-07", rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager:leaderelection", [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": "ci"}]), "fail", "User subject")
    add("N-KS-08", rb("x", "kube-system", "Role", "x", cm), "fail", "name not in kubeSystemObjects")
    add("N-KS-09", {k: v for k, v in rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager:leaderelection", []).items() if k != "subjects"}, "fail", "no subjects")
    add("N-KS-10", rb("cert-manager-cainjector:leaderelection", "kube-system", "Role", "cert-manager-cainjector:leaderelection", cm), "fail", "SA of the other binding")
    add("N-KS-11", rb("cert-manager:leaderelection", "kube-system", "Role", "cert-manager:leaderelection", [{"kind": "ServiceAccount", "name": "cert-manager"}]), "fail", "SA without namespace (defaults to kube-system)")
    add("N-RB-01", rb("kp-deployer-apply", "default", "ClusterRole", "kp-infra-writer", [grp(INFRA)]), "fail", "infra Group binding in unowned namespace default")
    add("N-RB-02", rb("kp-deployer-apply", "kube-public", "ClusterRole", "kp-infra-writer", [grp(INFRA)]), "fail", "infra Group binding in kube-public")
    add("N-RB-03", rb("kp-deployer-apply", "cert-manager", "ClusterRole", "kp-infra-writer", [grp(DEPLOY)]), "fail", "other repo Group in infra namespace")
    add("N-RB-04", rb("kp-deployer-apply", "cert-manager", "ClusterRole", "cluster-admin", [grp(INFRA)]), "fail", "infra Group to cluster-admin in infra namespace")
    add("N-RB-05", {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "cert-manager-cainjector"},
                    "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cert-manager-cainjector"},
                    "subjects": [sa("kube-system", "default")]}, "fail", "allowlisted CRB naming kube-system/default")
    add("N-RB-06", rb("kp-x", "kube-system", "ClusterRole", "kp-app-writer", [grp(DEPLOY)]), "fail", "deploy Group binding in kube-system", user=DEPLOY, policy="kp-boundary-k8s-deploy")

    # ---- F-2A-2: namespaces ----
    add("N-NS-01", ns_obj("evil", infra_labels("privileged")), "fail", "undeclared namespace labelled part-of infra")
    add("N-NS-02", ns_obj("cert-manager", infra_labels(None)), "fail", "declared namespace without enforce label")
    add("N-NS-03", ns_obj("cert-manager", infra_labels("privileged")), "fail", "enforce privileged on a baseline namespace")
    add("N-NS-04", ns_obj("cert-manager", infra_labels("baseline", **{f"{PSA}/audit": "baseline"})), "fail", "audit lowered")
    add("N-NS-05", ns_obj("cert-manager", infra_labels("baseline", **{f"{PSA}/warn": None})), "fail", "warn removed")
    add("N-NS-06", ns_obj("cert-manager", infra_labels("baseline", **{f"{PSA}/enforce-version": "v1.0"})), "fail", "enforce-version pinned to old version")
    add("P-NS-07", ns_obj("cert-manager", infra_labels("baseline", **{f"{PSA}/enforce-version": "latest"})), "pass", "enforce-version latest")
    add("N-NS-08", ns_obj("cert-manager", {k: v for k, v in infra_labels("baseline").items() if k != "app.kubernetes.io/part-of"}), "fail", "owner label removed")
    add("N-NS-09", ns_obj("monitoring", infra_labels("baseline")), "fail", "level differs from declaration (privileged)")
    add("N-NS-10", ns_obj("cert-manager", infra_labels("baseline", **{"app.kubernetes.io/part-of": "k8s-deploy"})), "fail", "owner changed to another repo")
    add("N-NS-11", ns_obj("kube-system", infra_labels("privileged")), "fail", "relabel kube-system")

    # ---- F-2A-2: workload templates ----
    add("N-WL-01", workload("DaemonSet", "cert-manager", pod_spec(container={"securityContext": {"privileged": True}})), "fail", "privileged DaemonSet")
    add("N-WL-02", workload("Deployment", "external-dns", pod_spec(hostNetwork=True)), "fail", "hostNetwork Deployment")
    add("N-WL-03", workload("StatefulSet", "external-secrets", pod_spec(volumes=[{"name": "h", "hostPath": {"path": "/"}}])), "fail", "hostPath StatefulSet")
    add("N-WL-04", workload("Job", "ingress-nginx", pod_spec(hostPID=True), group="batch"), "fail", "hostPID Job")
    add("N-WL-05", workload("CronJob", "cert-manager", pod_spec(initContainers=[{"name": "i", "image": "busybox:1.36.1", "securityContext": {"privileged": True}}]), group="batch"), "fail", "privileged initContainer in CronJob")
    add("N-WL-06", workload("Pod", "cert-manager", pod_spec(container={"ports": [{"containerPort": 80, "hostPort": 80}]}), group=""), "fail", "hostPort Pod")
    add("N-WL-07", workload("ReplicaSet", "external-dns", pod_spec(container={"securityContext": {"capabilities": {"add": ["SYS_ADMIN"]}}})), "fail", "capability SYS_ADMIN ReplicaSet")
    rc = workload("Deployment", "external-dns", pod_spec(hostIPC=True))
    rc.update({"apiVersion": "v1", "kind": "ReplicationController", "spec": {"selector": {"a": "b"}, "template": rc["spec"]["template"]}})
    add("N-WL-08", rc, "fail", "hostIPC ReplicationController")
    add("N-WL-09", workload("Deployment", "kube-system", pod_spec()), "fail", "plain Deployment in kube-system")
    add("N-WL-10", workload("Deployment", "evil", pod_spec(container={"securityContext": {"privileged": True}})), "fail", "privileged Deployment in undeclared namespace")
    add("P-WL-11", workload("Deployment", "ingress-nginx", pod_spec(container={"securityContext": {"capabilities": {"add": ["NET_BIND_SERVICE"]}}})), "pass", "NET_BIND_SERVICE allowed")
    add("P-WL-12", workload("DaemonSet", "monitoring", pod_spec(hostNetwork=True, container={"securityContext": {"privileged": True}})), "pass", "monitoring is declared privileged (accepted residual, Control B)")
    # matchCondition: admin is not matched
    add("S-ADMIN-01", rb("cert-manager:leaderelection", "kube-system", "ClusterRole", "kp-infra-writer", [grp(INFRA)]), "skip", "admin request not matched by infra policy", user="admin")

    (HERE / "cases.tsv").write_text("".join("\t".join(c) + "\n" for c in cases))
    print(f"{len(cases)} cases")


if __name__ == "__main__":
    main()
