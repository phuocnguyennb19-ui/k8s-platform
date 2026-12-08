#!/usr/bin/env python3
"""K1: kyverno apply (policy/kyverno of k8s-platform, unchanged, as scripts/validate-repo.sh step policy does) on every
render under k1/render/ and on k1/negative-control.yaml, one file per run, JSON policy report per file in k1/out/.
Prints one line per (file, policy, object) that is not pass, then totals per input group and per policy.

Usage: python3 -I k1/run.py > evidence/k1/results.txt
"""
import collections
import json
import pathlib
import subprocess
import sys

K1 = pathlib.Path(__file__).resolve().parent
POLICIES = K1.parents[2] / "policy/kyverno"
OUT = K1 / "out"


def apply(f):
    r = subprocess.run(["kyverno", "apply", str(POLICIES), "--resource", str(f), "-p", "--output-format", "json"],
                       capture_output=True, text=True)
    tag = str(f.relative_to(K1)).replace("/", "__")
    (OUT / f"{tag}.json").write_text(r.stdout)
    (OUT / f"{tag}.stderr").write_text(r.stderr)
    start = r.stdout.find("{")
    if start < 0:
        return None, r.stderr.strip()[:300]
    return json.loads(r.stdout[start:]), None


def main():
    OUT.mkdir(exist_ok=True)
    files = sorted((K1 / "render").rglob("*.yaml")) + [K1 / "negative-control.yaml"]
    groups = collections.defaultdict(collections.Counter)
    per_policy = collections.defaultdict(collections.Counter)
    for f in files:
        group = str(f.relative_to(K1).parent)
        rep, err = apply(f)
        if rep is None:
            print(f"ERROR   {f.relative_to(K1)}: {err}")
            groups[group]["error"] += 1
            continue
        for res in rep.get("results", []):
            groups[group][res["result"]] += 1
            per_policy[res["policy"]][res["result"]] += 1
            if res["result"] != "pass":
                o = res["resources"][0]
                print(f"{res['result'].upper():7} {f.relative_to(K1)} {res['policy']} "
                      f"{o['kind']}/{o.get('namespace', '-')}/{o['name']}: {res.get('message', '')}")
    print("\n# totals per input group (files: render/<group>/*.yaml)")
    for g, c in sorted(groups.items()):
        print(f"{g:28} " + " ".join(f"{k}={c[k]}" for k in ("pass", "fail", "warn", "error", "skip")))
    print("\n# totals per policy")
    for p, c in sorted(per_policy.items()):
        print(f"{p:30} " + " ".join(f"{k}={c[k]}" for k in ("pass", "fail", "warn", "error", "skip")))
    print(f"\nfiles: {len(files)}")


if __name__ == "__main__":
    sys.exit(main())
