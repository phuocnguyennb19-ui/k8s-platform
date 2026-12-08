"""Generate the draft ValidatingAdmissionPolicies (Phase 3.2) from a rendered k8s-cluster-infra environment.

Usage: python3 -I gen_policies.py <render.jsonl> <outdir> [<workload-identities.yaml-out>]
  render.jsonl: `yq -o=json -I0 'select(.kind != null) | {"obj": .}' <helmfile template output>` (run.sh does this).
Writes one JSON file per policy (run.sh converts to YAML under policy/vap-drafts/) and workload-map.json.
Drafts only: nothing here is applied to a cluster or referenced by a helmfile.
"""
import json
import sys

THANOS_REPOS = ["quay.io/thanos/thanos"]
INFRA_NS = ["cert-manager", "external-dns", "external-secrets", "ingress-nginx", "monitoring", "monitoring-node"]
CI = "request.userInfo.groups.exists(g, g.startsWith('kp:') && (g.endsWith(':apply') || g.endsWith(':rbac')))"
WORKLOAD_RULES = [
    {"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"], "resources": ["pods", "replicationcontrollers"]},
    {"apiGroups": ["apps"], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"],
     "resources": ["deployments", "statefulsets", "daemonsets", "replicasets"]},
    {"apiGroups": ["batch"], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"], "resources": ["jobs", "cronjobs"]},
]
TPL = ("object.kind == 'Pod' ? object.spec : (object.kind == 'CronJob' ? object.spec.jobTemplate.spec.template.spec : "
       "object.spec.template.spec)")


def podspec(o):
    k = o["kind"]
    if k == "Pod":
        return o["spec"]
    if k == "CronJob":
        return o["spec"]["jobTemplate"]["spec"]["template"]["spec"]
    return o["spec"]["template"]["spec"]


def repo(img):
    return img.split("@")[0].rsplit(":", 1)[0] if ":" in img.split("/")[-1] or "@" in img else img


def cel_str_list(xs):
    return "[" + ", ".join("'" + x + "'" for x in xs) + "]"


def vap(name, rules, validations, variables=None, match_conditions=None, param_kind=None):
    spec = {"failurePolicy": "Fail", "matchConstraints": {"resourceRules": rules}, "validations": validations}
    if variables:
        spec["variables"] = variables
    if match_conditions:
        spec["matchConditions"] = match_conditions
    if param_kind:
        spec["paramKind"] = param_kind
    return {"apiVersion": "admissionregistration.k8s.io/v1", "kind": "ValidatingAdmissionPolicy",
            "metadata": {"name": name}, "spec": spec}


def main(src, out):
    objs = [json.loads(line)["obj"] for line in open(src)]
    wmap = {}
    for o in objs:
        if o["kind"] not in ("Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob", "ReplicaSet", "Pod"):
            continue
        ns = o["metadata"].get("namespace", "")
        if ns not in INFRA_NS:
            continue
        ps = podspec(o)
        imgs = sorted({repo(c["image"]) for c in ps.get("containers", []) + ps.get("initContainers", [])})
        if o["kind"] == "DaemonSet" and "node-exporter" in o["metadata"]["name"]:
            ns = "monitoring-node"  # target placement (Control B)
        wmap[f'{ns}/{o["kind"]}/{o["metadata"]["name"]}'] = {"sa": ps.get("serviceAccountName") or "default", "images": imgs}
    # operator-managed CRs that spawn StatefulSets (indirect workloads)
    for o in objs:
        if o["kind"] in ("Prometheus", "Alertmanager", "ThanosRuler", "PrometheusAgent"):
            wmap[f'{o["metadata"]["namespace"]}/{o["kind"]}/{o["metadata"]["name"]}'] = {
                "sa": o["spec"].get("serviceAccountName") or "default",
                "images": [repo(o["spec"]["image"])] if o["spec"].get("image") else []}
    # CEL map literals must be homogeneous: one map for ServiceAccounts (string), one for image prefixes (list(string)).
    sa_map = "{" + ", ".join(f"'{k}': '{v['sa']}'" for k, v in sorted(wmap.items())) + "}"
    img_map = "{" + ", ".join(f"'{k}': {cel_str_list(v['images'])}" for k, v in sorted(wmap.items())) + "}"
    json.dump(wmap, open(f"{out}/workload-map.json", "w"), indent=1, sort_keys=True)

    common_vars = [
        {"name": "ns", "expression": "has(request.namespace) ? request.namespace : ''"},
        {"name": "saMap", "expression": sa_map},
        {"name": "imageMap", "expression": img_map},
        {"name": "key", "expression": "variables.ns + '/' + object.kind + '/' + object.metadata.name"},
        {"name": "protected", "expression": "variables.saMap.map(k, k.split('/')[0] + '/' + variables.saMap[k])"},
    ]
    a = vap("kp-workload-identity", WORKLOAD_RULES, [
        {"expression": "variables.key in variables.saMap ? variables.sa == variables.saMap[variables.key] : "
                       "!((variables.ns + '/' + variables.sa) in variables.protected)",
         "messageExpression": "'workload ' + variables.key + ' may not run as ServiceAccount ' + variables.sa"},
        {"expression": "!(variables.key in variables.imageMap) || variables.images.all(i, "
                       "variables.imageMap[variables.key].exists(p, i.startsWith(p + ':') || i.startsWith(p + '@')))",
         "message": "image of a mapped workload must come from its approved repository"},
        {"expression": "variables.key in variables.saMap || !(variables.ns in " + cel_str_list(INFRA_NS) + ")",
         "message": "only mapped workloads may be created or updated in infrastructure namespaces"},
        {"expression": "!has(variables.tpl.ephemeralContainers)", "message": "ephemeral containers are not allowed from CI"},
    ], variables=common_vars + [
        {"name": "tpl", "expression": TPL},
        {"name": "sa", "expression": "has(variables.tpl.serviceAccountName) && variables.tpl.serviceAccountName != '' ? "
                                     "variables.tpl.serviceAccountName : 'default'"},
        {"name": "images", "expression": "variables.tpl.containers.map(c, c.image) + (has(variables.tpl.initContainers) ? "
                                         "variables.tpl.initContainers.map(c, c.image) : [])"},
    ], match_conditions=[{"name": "routine-ci", "expression": CI}])
    # Operator CRs spawn StatefulSets through the prometheus-operator ServiceAccount (Control A cannot see the requester).
    # Pod-shaping fields from the 0.95.2 CRD schemas: containers, initContainers, image/baseImage/sha/tag, thanos.*image*,
    # serviceAccountName, hostNetwork, volumes, securityContext, priorityClassName, mode (PrometheusAgent).
    sc = "object.spec.securityContext"
    op = vap("kp-operator-cr-guard", [{"apiGroups": ["monitoring.coreos.com"], "apiVersions": ["*"],
                                      "operations": ["CREATE", "UPDATE"],
                                      "resources": ["prometheuses", "alertmanagers", "thanosrulers", "prometheusagents"]}], [
        {"expression": "variables.key in variables.saMap && (has(object.spec.serviceAccountName) ? object.spec.serviceAccountName : 'default') == variables.saMap[variables.key]",
         "messageExpression": "'operator CR ' + variables.key + ' must be mapped and use its approved ServiceAccount'"},
        {"expression": "!has(object.spec.containers) && !has(object.spec.initContainers)",
         "message": "operator CRs from CI may not add or patch containers / initContainers"},
        {"expression": "!(has(object.spec.hostNetwork) && object.spec.hostNetwork) && "
                       "(!has(object.spec.volumes) || object.spec.volumes.all(v, !has(v.hostPath)))",
         "message": "operator CRs from CI may not use host network or hostPath volumes"},
        {"expression": "!has(object.spec.baseImage) && !has(object.spec.sha) && !has(object.spec.tag) && (!has(object.spec.image) || "
                       "(variables.key in variables.imageMap && variables.imageMap[variables.key].exists(p, object.spec.image.startsWith(p + ':') || object.spec.image.startsWith(p + '@'))))",
         "message": "operator CR image must come from its approved repository (baseImage/sha/tag are not allowed)"},
        {"expression": "!has(object.spec.thanos) || (!has(object.spec.thanos.baseImage) && !has(object.spec.thanos.sha) && !has(object.spec.thanos.tag) && "
                       "(!has(object.spec.thanos.image) || " + str(THANOS_REPOS).replace('"', "'") + ".exists(p, object.spec.thanos.image.startsWith(p + ':') || object.spec.thanos.image.startsWith(p + '@'))))",
         "message": "thanos sidecar image must come from an approved repository"},
        {"expression": "!has(" + sc + ") || (!(has(" + sc + ".runAsUser) && " + sc + ".runAsUser == 0) && !(has(" + sc + ".runAsNonRoot) && !" + sc + ".runAsNonRoot) && "
                       "!has(" + sc + ".sysctls) && !has(" + sc + ".seLinuxOptions) && "
                       "!(has(" + sc + ".windowsOptions) && has(" + sc + ".windowsOptions.hostProcess) && " + sc + ".windowsOptions.hostProcess) && "
                       "!(has(" + sc + ".seccompProfile) && " + sc + ".seccompProfile.type == 'Unconfined') && "
                       "!(has(" + sc + ".appArmorProfile) && " + sc + ".appArmorProfile.type == 'Unconfined'))",
         "message": "operator CR securityContext may not run as root, set sysctls/seLinuxOptions/hostProcess or disable seccomp/AppArmor"},
        {"expression": "(!has(object.spec.mode) || object.spec.mode == 'StatefulSet') && "
                       "(!has(object.spec.priorityClassName) || !object.spec.priorityClassName.startsWith('system-'))",
         "message": "operator CRs may not use DaemonSet mode or system-* priority classes"},
    ], variables=common_vars, match_conditions=[{"name": "routine-ci", "expression": CI}])
    ns_guard = vap("kp-namespace-guard", [{"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"],
                                          "resources": ["namespaces"]}], [
        {"expression": "variables.isUpdate ? variables.secLabels(object) == variables.secLabels(oldObject) : true",
         "message": "pod-security and ownership labels of a namespace may only be changed by bootstrap"},
        {"expression": "variables.isUpdate || !(object.metadata.name in variables.reserved)",
         "message": "infrastructure, system and releaseHome namespaces are created by bootstrap only"},
        {"expression": "variables.isUpdate || (has(object.metadata.labels) && "
                       "object.metadata.labels.exists(k, k == 'pod-security.kubernetes.io/enforce') && "
                       "object.metadata.labels['pod-security.kubernetes.io/enforce'] in ['baseline', 'restricted'])",
         "message": "new namespaces must set pod-security.kubernetes.io/enforce to baseline or restricted"},
    ], variables=[
        {"name": "isUpdate", "expression": "request.operation == 'UPDATE'"},
        {"name": "reserved", "expression": cel_str_list(INFRA_NS + ["kube-system", "kube-public", "kube-node-lease", "default",
                                                                    "helmfile-infra", "helmfile-apps", "helmfile-platform-services"])},
    ], match_conditions=[{"name": "not-bootstrap", "expression": "!request.userInfo.groups.exists(g, g == 'kp:platform:bootstrap') && "
                                                                 "!request.userInfo.groups.exists(g, g == 'system:masters')"}])
    # CEL has no user-defined functions: inline the label projection.
    lbl = ("{0}.metadata.labels.filter(k, k.startsWith('pod-security.kubernetes.io/') || k == 'app.kubernetes.io/part-of')"
           ".map(k, k + '=' + {0}.metadata.labels[k])")
    # Set equality (map iteration order is not defined in CEL): every protected label of the new object exists with the
    # same value on the old one and vice versa.
    def same(a, b):
        return (f"(!has({a}.metadata.labels) || {a}.metadata.labels.all(k, !(k.startsWith('pod-security.kubernetes.io/') || "
                f"k == 'app.kubernetes.io/part-of') || (has({b}.metadata.labels) && k in {b}.metadata.labels && "
                f"{b}.metadata.labels[k] == {a}.metadata.labels[k])))")
    ns_guard["spec"]["validations"][0]["expression"] = (
        "!variables.isUpdate || (" + same("object", "oldObject") + " && " + same("oldObject", "object") + ")")

    # kp-cabundle-only: oldObject replaced by params for the local harness (kyverno CLI has no oldObject); the deployable
    # variant uses oldObject (same expression with 'params' -> 'oldObject').
    cab_expr = ("object.webhooks.size() == OLD.webhooks.size() && object.webhooks.all(w, OLD.webhooks.exists(o, o.name == w.name && "
                "o.rules == w.rules && o.failurePolicy == w.failurePolicy && o.sideEffects == w.sideEffects && "
                "o.matchPolicy == w.matchPolicy && o.namespaceSelector == w.namespaceSelector && o.objectSelector == w.objectSelector && "
                "o.admissionReviewVersions == w.admissionReviewVersions && o.timeoutSeconds == w.timeoutSeconds && "
                "(has(o.reinvocationPolicy) == has(w.reinvocationPolicy)) && (!has(o.reinvocationPolicy) || o.reinvocationPolicy == w.reinvocationPolicy) && "
                "(has(o.clientConfig.service) ? (has(w.clientConfig.service) && o.clientConfig.service == w.clientConfig.service) : !has(w.clientConfig.service)) && "
                "!has(w.clientConfig.url) && (has(o.matchConditions) == has(w.matchConditions)) && "
                "(!has(o.matchConditions) || o.matchConditions == w.matchConditions)))")
    cab_rules = [{"apiGroups": ["admissionregistration.k8s.io"], "apiVersions": ["v1"], "operations": ["UPDATE"],
                  "resources": ["validatingwebhookconfigurations", "mutatingwebhookconfigurations"]}]
    controller_sas = ["system:serviceaccount:cert-manager:cert-manager-cainjector",
                      "system:serviceaccount:external-secrets:external-secrets-cert-controller",
                      "system:serviceaccount:monitoring:kube-prometheus-stack-admission",
                      "system:serviceaccount:ingress-nginx:ingress-nginx-admission"]
    cab_mc = [{"name": "ca-writers", "expression": "request.userInfo.username in " + cel_str_list(controller_sas)}]
    cab = vap("kp-cabundle-only", cab_rules, [{"expression": cab_expr.replace("OLD", "oldObject"),
                                              "message": "controllers may only change clientConfig.caBundle of webhooks"}],
              match_conditions=cab_mc)
    cab_h = vap("kp-cabundle-only-harness", cab_rules, [{"expression": cab_expr.replace("OLD", "params"),
                                                        "message": "controllers may only change clientConfig.caBundle of webhooks"}],
                match_conditions=cab_mc, param_kind={"apiVersion": "admissionregistration.k8s.io/v1",
                                                     "kind": "ValidatingWebhookConfiguration"})
    crd_expr = ("(has(OLD.spec.conversion) ? OLD.spec.conversion.strategy : 'None') == (has(object.spec.conversion) ? object.spec.conversion.strategy : 'None') && "
                "(!has(object.spec.conversion) || !has(object.spec.conversion.webhook) || "
                "(has(OLD.spec.conversion.webhook) && object.spec.conversion.webhook.clientConfig.service == OLD.spec.conversion.webhook.clientConfig.service && "
                "!has(object.spec.conversion.webhook.clientConfig.url))) && "
                "(!has(OLD.status) || !has(OLD.status.storedVersions) || OLD.status.storedVersions.all(v, object.spec.versions.exists(x, x.name == v)))")
    crd_rules = [{"apiGroups": ["apiextensions.k8s.io"], "apiVersions": ["v1"], "operations": ["UPDATE"],
                  "resources": ["customresourcedefinitions"]}]
    crd_mc = [{"name": "not-bootstrap", "expression": "!request.userInfo.groups.exists(g, g == 'kp:platform:bootstrap')"}]
    crd = vap("kp-crd-guard", crd_rules, [{"expression": crd_expr.replace("OLD", "oldObject"),
                                          "message": "CRD conversion and stored versions may only be changed by bootstrap"}],
              match_conditions=crd_mc)
    crd_h = vap("kp-crd-guard-harness", crd_rules, [{"expression": crd_expr.replace("OLD", "params"),
                                                    "message": "CRD conversion and stored versions may only be changed by bootstrap"}],
                match_conditions=crd_mc, param_kind={"apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition"})
    risky = ("request.userInfo.groups.exists(g, g.startsWith('kp:') && (g.endsWith(':apply') || g.endsWith(':rbac'))) || "
             "request.userInfo.groups.exists(g, g in " + cel_str_list(["system:serviceaccounts:" + n for n in INFRA_NS]) + ")")
    sysg = vap("kp-system-namespace-guard", [
        {"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"],
         "resources": ["pods", "replicationcontrollers", "serviceaccounts/token", "serviceaccounts"]},
        {"apiGroups": ["apps"], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"],
         "resources": ["deployments", "statefulsets", "daemonsets", "replicasets"]},
        {"apiGroups": ["batch"], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"], "resources": ["jobs", "cronjobs"]},
        {"apiGroups": ["rbac.authorization.k8s.io"], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE", "DELETE"],
         "resources": ["roles", "rolebindings"]}],
        [{"expression": "!(variables.ns in ['kube-system', 'kube-public', 'kube-node-lease', 'default'] + variables.tokenProtected) || "
                        "(variables.ns in variables.tokenProtected && request.resource.resource != 'serviceaccounts')",
          "messageExpression": "'requester ' + request.userInfo.username + ' may not write workloads, tokens or RBAC in ' + variables.ns"}],
        variables=[{"name": "ns", "expression": "has(request.namespace) ? request.namespace : ''"},
                   {"name": "tokenProtected", "expression": cel_str_list(INFRA_NS + ["helmfile-infra", "helmfile-apps", "helmfile-platform-services"])}],
        match_conditions=[{"name": "risky-requesters", "expression": risky}])
    # Pods created by the cert-manager controller (HTTP-01 solvers) must look like solvers.
    solver = vap("kp-certmanager-solver-guard", [{"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE"], "resources": ["pods"]}], [
        {"expression": "has(object.metadata.labels) && object.metadata.labels.exists(k, k == 'acme.cert-manager.io/http01-solver') && "
                       "object.spec.containers.all(c, c.image.startsWith('quay.io/jetstack/cert-manager-acmesolver:') || c.image.startsWith('quay.io/jetstack/cert-manager-acmesolver@')) && "
                       "!has(object.spec.initContainers) && (!has(object.spec.volumes) || object.spec.volumes.all(v, !has(v.hostPath))) && "
                       "(!has(object.spec.serviceAccountName) || object.spec.serviceAccountName == 'default')",
         "message": "cert-manager may only create ACME HTTP-01 solver pods"}],
        match_conditions=[{"name": "cert-manager-controller", "expression": "request.userInfo.username == 'system:serviceaccount:cert-manager:cert-manager'"}])
    rbac = vap("kp-rbac-content", [{"apiGroups": ["rbac.authorization.k8s.io"], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"],
                                   "resources": ["clusterroles", "roles"]}], [
        {"expression": "!has(object.aggregationRule)", "message": "aggregationRule is reserved for bootstrap"},
        {"expression": "!has(object.metadata.labels) || !object.metadata.labels.exists(k, k.startsWith('rbac.authorization.k8s.io/aggregate-to-'))",
         "message": "aggregate-to-* labels are reserved for bootstrap"},
    ], match_conditions=[{"name": "not-bootstrap", "expression": "!request.userInfo.groups.exists(g, g in ['kp:platform:bootstrap', 'system:masters'])"}])
    psi = vap("kp-pod-security-infra", [{"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE", "UPDATE"], "resources": ["pods"]}], [
        {"expression": "variables.host ? (variables.ns == 'monitoring-node' && variables.ne && "
                       "(!has(object.spec.volumes) || object.spec.volumes.all(v, !has(v.hostPath) || v.hostPath.path in ['/', '/proc', '/sys']))) : true",
         "message": "host namespaces/hostPath only for the node-exporter DaemonSet in monitoring-node"},
        {"expression": "object.spec.containers.all(c, !has(c.securityContext) || !has(c.securityContext.privileged) || !c.securityContext.privileged)",
         "message": "privileged containers are not allowed in infrastructure namespaces"}],
        variables=[{"name": "ns", "expression": "has(request.namespace) ? request.namespace : ''"},
                   {"name": "host", "expression": "(has(object.spec.hostNetwork) && object.spec.hostNetwork) || (has(object.spec.hostPID) && object.spec.hostPID) || "
                                                  "(has(object.spec.hostIPC) && object.spec.hostIPC) || (has(object.spec.volumes) && object.spec.volumes.exists(v, has(v.hostPath)))"},
                   {"name": "ne", "expression": "has(object.metadata.ownerReferences) && object.metadata.ownerReferences.exists(r, r.kind == 'DaemonSet' && r.name == 'kube-prometheus-stack-prometheus-node-exporter') && "
                                                "object.spec.serviceAccountName == 'kube-prometheus-stack-prometheus-node-exporter'"}])
    psi["spec"]["matchConstraints"]["namespaceSelector"] = {"matchExpressions": [{"key": "kubernetes.io/metadata.name", "operator": "In", "values": INFRA_NS}]}
    # Harness-only variants (never deployable): kyverno CLI simulates CREATE only, has no oldObject and no Namespace objects.
    # Same validation logic; only the source of the old object / namespace match differs (see REGRESSION-FIXTURES.md).
    import copy
    for h in (cab_h, crd_h):
        for r in h["spec"]["matchConstraints"]["resourceRules"]:
            r["operations"] = ["CREATE", "UPDATE"]
    ns_h = copy.deepcopy(ns_guard)
    ns_h["metadata"]["name"] = "kp-namespace-guard-harness"
    ns_h["spec"]["paramKind"] = {"apiVersion": "v1", "kind": "Namespace"}
    for v in ns_h["spec"]["variables"]:
        if v["name"] == "isUpdate":
            v["expression"] = "true"
    for v in ns_h["spec"]["validations"]:
        v["expression"] = v["expression"].replace("oldObject", "params")
    psi_h = copy.deepcopy(psi)
    psi_h["metadata"]["name"] = "kp-pod-security-infra-harness"
    del psi_h["spec"]["matchConstraints"]["namespaceSelector"]
    psi_h["spec"]["matchConditions"] = [{"name": "infra-namespaces", "expression": "request.namespace in " + cel_str_list(INFRA_NS)}]
    if len(sys.argv) > 3:
        with open(sys.argv[3], "w") as f:
            f.write("# GENERATED by k8s-platform/tests/policy-vap/gen_policies.py from the rendered environment - DRAFT, not read by any\n"
                    "# template yet. Key: <namespace>/<Kind>/<name> -> approved ServiceAccount and image repositories.\n")
            f.write("workloadIdentities:\n")
            for k, v in sorted(wmap.items()):
                f.write(f"  {k}: {{sa: {v['sa']}, images: [{', '.join(v['images'])}]}}\n")
    for p in (a, op, ns_guard, ns_h, cab, cab_h, crd, crd_h, sysg, solver, rbac, psi, psi_h):
        json.dump(p, open(f'{out}/{p["metadata"]["name"]}.json', "w"), indent=1, sort_keys=True)
    print(f"workload map entries: {len(wmap)}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
