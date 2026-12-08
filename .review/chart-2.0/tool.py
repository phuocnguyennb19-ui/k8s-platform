#!/usr/bin/env python3
"""Review chart 1.5 helpers. Reads render.sh output dirs (YAML parsed through yq, no PyYAML needed).

  python3 -I tool.py b5 <render-dir>                 consumer impact checks on rendered manifests (B5)
  python3 -I tool.py compare <base-dir> <new-dir>    identity + selector check and per-file diff summary
"""
import json
import pathlib
import subprocess
import sys

SELECTOR_KINDS = {"Deployment", "StatefulSet", "DaemonSet", "ReplicaSet"}


def docs(path):
    text = path.read_text()
    if text.startswith("RENDER-FAILED"):
        return None
    out = subprocess.run(["yq", "-o=json", "-I=0", "."], input=text, capture_output=True, text=True, check=True).stdout
    return [d for d in (json.loads(line) for line in out.splitlines() if line.strip()) if isinstance(d, dict)]


def files(root):
    return sorted(p for p in pathlib.Path(root).rglob("*.yaml"))


def ident(d):
    md = d.get("metadata", {})
    return (d.get("kind"), md.get("namespace", ""), md.get("name"))


def selectors(d):
    """Every label set that selects pods, by where it lives."""
    kind, spec = d.get("kind"), d.get("spec") or {}
    out = {}
    if kind in SELECTOR_KINDS:
        out["spec.selector"] = spec.get("selector")
        tmpl = (spec.get("template") or {}).get("metadata", {}).get("labels") or {}
        sel = (spec.get("selector") or {}).get("matchLabels") or {}
        out["template.labels[selector keys]"] = {k: tmpl.get(k) for k in sel}
    elif kind == "Service":
        out["spec.selector"] = spec.get("selector")
    elif kind in ("PodDisruptionBudget", "ServiceMonitor"):
        out["spec.selector"] = spec.get("selector")
    elif kind == "NetworkPolicy":
        out["spec.podSelector"] = spec.get("podSelector")
    elif kind == "HorizontalPodAutoscaler":
        out["spec.scaleTargetRef"] = spec.get("scaleTargetRef")
    elif kind == "CronJob":
        out["jobTemplate.labels"] = ((spec.get("jobTemplate") or {}).get("metadata") or {}).get("labels", {}).get("app.kubernetes.io/component")
    return out


def app_container(workload):
    pod = ((workload.get("spec") or {}).get("template") or {}).get("spec") or {}
    for c in pod.get("containers") or []:
        if c.get("name") == "app":
            return c
    return {}


def b5(root):
    root = pathlib.Path(root)
    for p in files(root):
        ds = docs(p)
        if not ds:
            continue
        rel = p.relative_to(root)
        byid = {(d.get("kind"), (d.get("metadata") or {}).get("name")): d for d in ds}
        for d in ds:
            kind, name = d.get("kind"), (d.get("metadata") or {}).get("name")
            spec = d.get("spec") or {}
            if kind == "HorizontalPodAutoscaler":
                ref = spec.get("scaleTargetRef") or {}
                target = byid.get((ref.get("kind"), ref.get("name")))
                req = ((app_container(target or {}).get("resources") or {}).get("requests")) or {}
                for m in spec.get("metrics") or []:
                    r = m.get("resource") or {}
                    if m.get("type") == "Resource" and (r.get("target") or {}).get("type") == "Utilization" and r.get("name") not in req:
                        print(f"HPA-MISSING-REQUEST {rel}: HPA {name} targets {r.get('name')} utilization, {ref.get('kind')}/{ref.get('name')} app requests={sorted(req)}")
            if kind == "PodDisruptionBudget":
                sel = (spec.get("selector") or {}).get("matchLabels") or {}
                for t in ds:
                    if t.get("kind") == "DaemonSet" and ((t.get("spec") or {}).get("selector") or {}).get("matchLabels") == sel:
                        print(f"PDB-ON-DAEMONSET {rel}: PDB {name} selects DaemonSet {(t.get('metadata') or {}).get('name')}")
            if kind == "Ingress":
                for rule in spec.get("rules") or []:
                    for path in ((rule.get("http") or {}).get("paths")) or []:
                        svc = (path.get("backend") or {}).get("service") or {}
                        port = svc.get("port") or {}
                        if "name" in port:
                            s = byid.get(("Service", svc.get("name")))
                            names = [x.get("name") for x in ((s or {}).get("spec") or {}).get("ports") or []]
                            note = "numeric-string" if str(port["name"]).isdigit() else ("not-a-service-port" if s and port["name"] not in names else ("service-not-in-release" if not s else "ok"))
                            if note != "ok":
                                print(f"INGRESS-PORT {rel}: Ingress {name} -> {svc.get('name')} port.name={port['name']!r}: {note} (service ports {names})")
            if kind == "HTTPRoute":
                for rule in spec.get("rules") or []:
                    for b in rule.get("backendRefs") or []:
                        if isinstance(b.get("port"), str):
                            print(f"HTTPROUTE-PORT {rel}: HTTPRoute {name} backendRef port is a string {b.get('port')!r}")
    print("b5 done")


def compare(base, new):
    base, new = pathlib.Path(base), pathlib.Path(new)
    bfiles = {p.relative_to(base) for p in files(base)}
    nfiles = {p.relative_to(new) for p in files(new)}
    errors = 0
    for rel in sorted(bfiles ^ nfiles):
        print(f"FILESET {rel}: only in {'base' if rel in bfiles else 'new'}")
        errors += 1
    for rel in sorted(bfiles & nfiles):
        b, n = (base / rel).read_text(), (new / rel).read_text()
        if b == n:
            continue
        bd, nd = docs(base / rel), docs(new / rel)
        if bd is None or nd is None:
            state = f"base={'FAILED' if bd is None else 'ok'} new={'FAILED' if nd is None else 'ok'}"
            print(f"RENDER-STATE {rel}: {state}")
            if (bd is None) != (nd is None):
                errors += 1
            continue
        bi = {ident(d): d for d in bd}
        ni = {ident(d): d for d in nd}
        for i in sorted(set(bi) ^ set(ni), key=str):
            print(f"IDENTITY {rel}: {i} only in {'base' if i in bi else 'new'}")
            errors += 1
        for i in sorted(set(bi) & set(ni), key=str):
            if selectors(bi[i]) != selectors(ni[i]):
                print(f"SELECTOR {rel}: {i}\n    base={selectors(bi[i])}\n    new ={selectors(ni[i])}")
                errors += 1
        print(f"CHANGED {rel}")
    print(f"compare done: {errors} identity/selector/fileset error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "b5":
        b5(sys.argv[2])
    elif cmd == "compare":
        sys.exit(compare(sys.argv[2], sys.argv[3]))
    else:
        sys.exit(__doc__)
