#!/usr/bin/env python3
"""Live-vs-manifest check: every field the release manifest sets must exist with the same value on the live object.
A field the API server dropped silently (feature gate off, unknown field) shows as DROPPED. Defaults the server adds are
ignored (subset check). Secret values are never printed: stringData is compared with base64-decoded data, by key.

Usage: python3 -I drift.py <kubeconfig> <context> <namespace> <manifest.yaml>     exit 0 = no drift
"""
import base64
import json
import re
import subprocess
import sys

QTY = re.compile(r"^([+-]?[0-9.]+)([a-zA-Z]*)$")
SUF = {"": 1, "m": 1e-3, "k": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "Ki": 1024, "Mi": 1024**2, "Gi": 1024**3, "Ti": 1024**4}


def qty(v):
    m = QTY.match(str(v))
    if not m or m.group(2) not in SUF:
        return None
    return float(m.group(1)) * SUF[m.group(2)]


def same(a, b):
    if a == b or str(a) == str(b):
        return True
    qa, qb = qty(a), qty(b)
    return qa is not None and qb is not None and abs(qa - qb) < 1e-9


def walk(want, have, path, out, secret):
    if isinstance(want, dict):
        if not isinstance(have, dict):
            out.append(f"TYPE    {path} (live is {type(have).__name__})")
            return
        for k, v in want.items():
            if v is None:
                continue
            if k not in have:
                out.append(f"DROPPED {path}.{k}")
            else:
                walk(v, have[k], f"{path}.{k}", out, secret)
    elif isinstance(want, list):
        if not isinstance(have, list) or len(have) < len(want):
            out.append(f"LIST    {path} (manifest {len(want)} items, live {len(have) if isinstance(have, list) else '-'})")
            return
        for i, v in enumerate(want):
            walk(v, have[i], f"{path}[{i}]", out, secret)
    elif not same(want, have):
        out.append(f"CHANGED {path}" + ("" if secret else f" manifest={want!r} live={have!r}"))


def main():
    kcfg, ctx, ns, manifest = sys.argv[1:5]
    text = open(manifest).read()
    raw = subprocess.run(["yq", "-o=json", "-I=0", "."], input=text, capture_output=True, text=True, check=True).stdout
    docs = [d for d in (json.loads(x) for x in raw.splitlines() if x.strip()) if isinstance(d, dict) and d.get("kind")]
    problems, checked = [], 0
    for d in docs:
        kind, name = d["kind"], d["metadata"]["name"]
        dns = d["metadata"].get("namespace", ns)
        r = subprocess.run(["kubectl", "--kubeconfig", kcfg, "--context", ctx, "-n", dns, "get", kind, name, "-o", "json"],
                           capture_output=True, text=True)
        if r.returncode:
            problems.append(f"MISSING {kind}/{name}: {r.stderr.strip()[:120]}")
            continue
        live = json.loads(r.stdout)
        out = []
        if kind == "Secret":
            sd = d.pop("stringData", None) or {}
            for k in sd:
                got = live.get("data", {}).get(k)
                if got is None:
                    out.append(f"DROPPED .stringData.{k}")
                elif base64.b64decode(got).decode() != str(sd[k]):
                    out.append(f"CHANGED .stringData.{k} (value differs; not printed)")
        for top in ("metadata", "spec", "data", "binaryData", "type", "rules", "roleRef", "subjects"):
            if top in d:
                walk(d[top], live.get(top), f".{top}", out, kind == "Secret")
        checked += 1
        problems += [f"{kind}/{name} {p}" for p in out]
    for p in problems:
        print(p)
    print(f"drift: {checked} objects checked, {len(problems)} problem(s)")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
