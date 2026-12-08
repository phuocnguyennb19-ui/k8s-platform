#!/usr/bin/env python3
"""Inventory of objects rendered by templates/extra-objects.yaml.

  python3 -I inventory.py <file>...     each file: one render (one release, or a fixture/consumer values render)

Prints one row per (source, kind, apiVersion, scope, namespace) with a count. Scope comes from SCOPE below
(Kubernetes API reference for built-in kinds, the CRD's `spec.scope` upstream for custom resources); an unknown
kind prints "?" so it is never guessed.
"""
import collections
import json
import pathlib
import subprocess
import sys

SCOPE = {
    ("", "Namespace"): "cluster", ("", "ServiceAccount"): "namespaced", ("", "ConfigMap"): "namespaced",
    ("", "Secret"): "namespaced", ("", "Service"): "namespaced", ("", "PersistentVolumeClaim"): "namespaced",
    ("", "ResourceQuota"): "namespaced", ("", "LimitRange"): "namespaced",
    ("rbac.authorization.k8s.io", "Role"): "namespaced", ("rbac.authorization.k8s.io", "RoleBinding"): "namespaced",
    ("rbac.authorization.k8s.io", "ClusterRole"): "cluster", ("rbac.authorization.k8s.io", "ClusterRoleBinding"): "cluster",
    ("networking.k8s.io", "NetworkPolicy"): "namespaced",
    ("admissionregistration.k8s.io", "ValidatingAdmissionPolicy"): "cluster",
    ("admissionregistration.k8s.io", "ValidatingAdmissionPolicyBinding"): "cluster",
    ("admissionregistration.k8s.io", "ValidatingWebhookConfiguration"): "cluster",
    ("admissionregistration.k8s.io", "MutatingWebhookConfiguration"): "cluster",
    ("scheduling.k8s.io", "PriorityClass"): "cluster",
    ("external-secrets.io", "ExternalSecret"): "namespaced", ("external-secrets.io", "SecretStore"): "namespaced",
    ("external-secrets.io", "ClusterSecretStore"): "cluster", ("external-secrets.io", "ClusterExternalSecret"): "cluster",
    ("cert-manager.io", "ClusterIssuer"): "cluster", ("cert-manager.io", "Issuer"): "namespaced",
    ("cert-manager.io", "Certificate"): "namespaced",
    ("monitoring.coreos.com", "ServiceMonitor"): "namespaced", ("monitoring.coreos.com", "PodMonitor"): "namespaced",
    ("monitoring.coreos.com", "PrometheusRule"): "namespaced",
}


def docs_from_extra_objects(path):
    """Docs whose Helm source comment is templates/extra-objects.yaml."""
    out, cur, src = [], [], None
    for line in pathlib.Path(path).read_text().splitlines():
        if line.startswith("---"):
            if cur and src and src.endswith("templates/extra-objects.yaml"):
                out.append("\n".join(cur))
            cur, src = [], None
            continue
        if line.startswith("# Source: "):
            src = line[len("# Source: "):].strip()
        cur.append(line)
    if cur and src and src.endswith("templates/extra-objects.yaml"):
        out.append("\n".join(cur))
    objs = []
    for d in out:
        j = subprocess.run(["yq", "-o=json", "-I=0", "."], input=d, capture_output=True, text=True, check=True).stdout
        if j.strip() and j.strip() != "null":
            objs.append(json.loads(j))
    return objs


def main(paths):
    rows = collections.Counter()
    for p in paths:
        if pathlib.Path(p).read_text().startswith("RENDER-FAILED"):
            continue
        for o in docs_from_extra_objects(p):
            api = o.get("apiVersion", "")
            group = api.split("/")[0] if "/" in api else ""
            kind = o.get("kind", "")
            ns = (o.get("metadata") or {}).get("namespace", "<unset>")
            rows[(pathlib.Path(p).stem, kind, api, SCOPE.get((group, kind), "?"), ns)] += 1
    print("| Source | Kind | apiVersion | Scope | metadata.namespace | Count |")
    print("|---|---|---|---|---|---|")
    for (src, kind, api, scope, ns), n in sorted(rows.items()):
        print(f"| {src} | {kind} | {api} | {scope} | {ns} | {n} |")


if __name__ == "__main__":
    main(sys.argv[1:])
