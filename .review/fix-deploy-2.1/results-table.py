#!/usr/bin/env python3
"""evidence/deploy/results.tsv -> markdown table (REPORT.md section 2). Last row per (cluster, release) wins."""
import sys
rows = {}
for line in open(sys.argv[1]):
    f = line.rstrip("\n").split("\t")
    d = dict(x.split("=", 1) for x in f[2:])
    rows[(f[0], f[1])] = d
short = lambda v: (v or "—").split(" (")[0]
print("| Cluster | Release | sync | Ready/Bound/Class/Job | diff sau sync (helm diff + 3-way + drift live) | sync lần 2 (idempotent) | ConfigMap rollout | uninstall → sync lại | trạng thái cuối |")
print("|---|---|---|---|---|---|---|---|---|")
for (c, r), d in rows.items():
    print(f"| {c} | {r} | {d.get('sync')} | {short(d.get('ready'))} | {short(d.get('diff'))} | {short(d.get('idempotent'))} | {short(d.get('cm-rollout'))} | {short(d.get('uninstall'))} | {short(d.get('final'))} |")
