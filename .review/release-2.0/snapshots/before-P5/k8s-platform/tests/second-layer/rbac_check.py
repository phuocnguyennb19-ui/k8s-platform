#!/usr/bin/env python3
"""Static RBAC evaluation of one group against rendered RBAC objects (offline, no cluster).

  python3 -I rbac_check.py <group> <expectations.tsv> <rendered.yaml>...

Collects every ClusterRoleBinding / RoleBinding whose subjects include Group <group>, resolves the ClusterRoles / Roles
they reference from the same renders, and answers each line of <expectations.tsv>:
  id  apiGroup  resource  verb  resourceName|-  namespace|-   expected(allow|deny)  why
A namespaced question (namespace given) is allowed by a ClusterRoleBinding, or by a RoleBinding in that namespace; a
cluster question (namespace "-") only by a ClusterRoleBinding. Matching follows Kubernetes RBAC: "*" wildcards, and
resourceNames restricting a rule to those names (a rule with resourceNames never matches a question without a name,
which is how `create` behaves: RBAC cannot restrict create by name).
Prints one TSV row per question (id, expected, actual, OK|MISMATCH, evidence) and exits 1 on any mismatch.
"""
import json
import subprocess
import sys


def load(paths):
    docs = []
    for p in paths:
        out = subprocess.run(["yq", "-o=json", "-I=0", "."], stdin=open(p), capture_output=True, text=True, check=True).stdout
        docs += [d for d in (json.loads(l) for l in out.splitlines() if l.strip() and l.strip() != "null") if isinstance(d, dict)]
    return docs


def matches(rule, group, resource, verb, name):
    def has(lst, v):
        return "*" in (lst or []) or v in (lst or [])
    if not (has(rule.get("apiGroups"), group) and has(rule.get("resources"), resource) and has(rule.get("verbs"), verb)):
        return False
    names = rule.get("resourceNames") or []
    return not names or (name is not None and name in names)


def main(subject, expectations, paths):
    docs = load(paths)
    roles = {}
    for d in docs:
        if d.get("kind") in ("ClusterRole", "Role"):
            md = d.get("metadata", {})
            roles[(d["kind"], md.get("namespace", ""), md.get("name"))] = d.get("rules") or []
    grants = []  # (scope namespace or "" for cluster, role key, binding ref)
    for d in docs:
        kind = d.get("kind")
        if kind not in ("ClusterRoleBinding", "RoleBinding"):
            continue
        if not any(s.get("kind") == "Group" and s.get("name") == subject for s in d.get("subjects") or []):
            continue
        md = d.get("metadata", {})
        ref = d.get("roleRef", {})
        ns = md.get("namespace", "") if kind == "RoleBinding" else ""
        key = (ref.get("kind"), ns if ref.get("kind") == "Role" else "", ref.get("name"))
        grants.append((ns, key, f"{kind}/{md.get('namespace', '') + '/' if ns else ''}{md.get('name')}"))
    bad = 0
    print("id\texpected\tactual\tresult\tevidence")
    for line in open(expectations):
        if not line.strip() or line.startswith("id\t") or line.startswith("#"):
            continue
        qid, group, resource, verb, name, ns, expected, _why = line.rstrip("\n").split("\t")
        group = "" if group == "core" else group
        name = None if name == "-" else name
        ns = "" if ns == "-" else ns
        evidence = []
        for scope, key, binding in grants:
            if scope and scope != ns:
                continue
            for rule in roles.get(key, []):
                if matches(rule, group, resource, verb, name):
                    evidence.append(f"{binding} -> {key[0]}/{key[2]}")
        actual = "allow" if evidence else "deny"
        ok = actual == expected
        bad += 0 if ok else 1
        print(f"{qid}\t{expected}\t{actual}\t{'OK' if ok else 'MISMATCH'}\t{'; '.join(sorted(set(evidence))) or 'no binding grants it'}")
    print(f"# group {subject}: {len(grants)} binding(s) found", file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3:]))
