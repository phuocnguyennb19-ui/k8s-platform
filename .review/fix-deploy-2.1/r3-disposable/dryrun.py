#!/usr/bin/env python3
"""R3 on kp-p31-disposable: server-side dry-run of the real k8s-deploy dev/staging renders (../r3/*.yaml, namespace
kp-r3-dryrun), one object per request, then compare the object the API server returns with the one sent (drift.walk:
DROPPED / CHANGED / LIST; defaults added by the server are ignored). Admission warnings (PSA, VAP Warn) come from stderr.
Pods created later by controllers are checked too: each pod template is sent as a Pod (dry-run), because PSA and VAP
kp-pod-security judge Pods, and warnings for controller-created Pods never reach the client.
The template Pod drops serviceAccountName: the ServiceAccount exists only in its own dry-run request, and the
ServiceAccount admission plugin refuses a Pod whose SA is missing; PSA and the VAPs do not read the SA.
Nothing is created (every request is --dry-run=server). Secret values are never printed.

Usage: python3 -I r3-disposable/dryrun.py > evidence/r3-disposable/compare.txt
       python3 -I r3-disposable/dryrun.py <manifest-dir> <namespace> <evidence-subdir>   (R2: release manifests in kp-test)
"""
import json
import pathlib
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import drift  # noqa: E402

KCFG = str(pathlib.Path.home() / ".kube/kp-p31-disposable.yaml")
CTX = "kp-p31-disposable"
SRC, NS, OUT = (pathlib.Path(sys.argv[1]), sys.argv[2], HERE.parent / "evidence" / sys.argv[3]) if len(sys.argv) == 4 else \
    (HERE.parent / "r3", "kp-r3-dryrun", HERE.parent / "evidence/r3-disposable")
TEMPLATES = {"Deployment": ("spec", "template"), "StatefulSet": ("spec", "template"), "DaemonSet": ("spec", "template"),
             "Job": ("spec", "template"), "CronJob": ("spec", "jobTemplate", "spec", "template")}


def docs(path):
    raw = subprocess.run(["yq", "-o=json", "-I=0", "."], input=path.read_text(), capture_output=True, text=True,
                         check=True).stdout
    return [d for d in (json.loads(x) for x in raw.splitlines() if x.strip()) if isinstance(d, dict) and d.get("kind")]


def dry_run(obj, stem):
    (OUT / f"{stem}.sent.json").write_text(json.dumps(obj, indent=1))
    r = subprocess.run(["kubectl", "--kubeconfig", KCFG, "--context", CTX, "apply", "--dry-run=server", "-o", "json",
                        "-f", "-"], input=json.dumps(obj), capture_output=True, text=True)
    (OUT / f"{stem}.stderr").write_text(r.stderr)
    if r.returncode == 0:
        (OUT / f"{stem}.returned.json").write_text(r.stdout)
    # kubectl's own notice for objects that exist without last-applied-configuration (R2: created by helm) is
    # client-side, not admission; every other "Warning:" line (PSA, VAP Warn, deprecation) is kept.
    warnings = [line for line in r.stderr.splitlines() if line.startswith("Warning:")
                and "kubectl.kubernetes.io/last-applied-configuration" not in line]
    errors = [line for line in r.stderr.splitlines() if not line.startswith("Warning:") and line.strip()]
    return (json.loads(r.stdout) if r.returncode == 0 else None), warnings, errors


def compare(sent, got):
    out = []
    for top in ("metadata", "spec", "data", "binaryData", "type", "rules", "roleRef", "subjects"):
        if top in sent:
            drift.walk(sent[top], got.get(top), f".{top}", out, sent["kind"] == "Secret")
    return out


def verdict(src, ref, got, warnings, errors, sent):
    if got is None:
        return f"REFUSED  {src} {ref}: {' | '.join(errors)[:400]}"
    diffs = compare(sent, got)
    fields = "no field dropped/changed" if not diffs else "FIELDS: " + "; ".join(diffs)
    warn = "no admission warning" if not warnings else "WARNINGS: " + " | ".join(warnings)
    return f"ACCEPTED {src} {ref}: {fields}; {warn}"


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    rows = []
    for f in sorted(SRC.glob("*.yaml")):
        for i, d in enumerate(docs(f)):
            d["metadata"]["namespace"] = NS
            ref = f"{d['kind']}/{d['metadata']['name']}"
            got, warnings, errors = dry_run(d, f"{f.stem}.{i}")
            rows.append(verdict(f.stem, ref, got, warnings, errors, d))
            path = TEMPLATES.get(d["kind"])
            if path:
                tpl = d
                for key in path:
                    tpl = tpl.get(key, {})
                pod = {"apiVersion": "v1", "kind": "Pod",
                       "metadata": {**tpl.get("metadata", {}), "name": f"{d['metadata']['name']}-tpl", "namespace": NS},
                       "spec": dict(tpl.get("spec", {}))}
                sa = pod["spec"].pop("serviceAccountName", None)
                # StatefulSet: the controller adds one PVC volume per volumeClaimTemplate (claim <tpl>-<sts>-0).
                for vct in d.get("spec", {}).get("volumeClaimTemplates", []):
                    n = vct["metadata"]["name"]
                    pod["spec"]["volumes"] = pod["spec"].get("volumes", []) + [
                        {"name": n, "persistentVolumeClaim": {"claimName": f"{n}-{d['metadata']['name']}-0"}}]
                got, warnings, errors = dry_run(pod, f"{f.stem}.{i}.pod")
                note = f" [serviceAccountName {sa} removed]" if sa else ""
                rows.append(verdict(f.stem, f"Pod(template of {ref}){note}", got, warnings, errors, pod))
    for r in rows:
        print(r)
    acc = sum(r.startswith("ACCEPTED") for r in rows)
    print(f"summary: {len(rows)} requests, {acc} accepted, {len(rows) - acc} refused, "
          f"{sum('FIELDS:' in r for r in rows)} with dropped/changed fields, {sum('WARNINGS:' in r for r in rows)} with warnings")


if __name__ == "__main__":
    main()
