#!/usr/bin/env python3
"""P1: make every chart example satisfy policy/kyverno (resources for every container of every workload, readinessProbe
for long-running workloads). Inserts after an anchor line that must occur exactly once; fails otherwise."""
import pathlib, sys
EX = pathlib.Path(sys.argv[1])

def res(ind, cpu="50m", mem="64Mi", lim="128Mi", note=""):
    return (f"{ind}resources:{note}\n{ind}  requests: {{cpu: {cpu}, memory: {mem}}}\n{ind}  limits: {{memory: {lim}}}\n")

def http_probe(ind, path="/ready", port="http"):
    return f"{ind}readinessProbe:\n{ind}  httpGet: {{path: {path}, port: {port}}}\n"

def exec_probe(ind, cmd):
    return f"{ind}readinessProbe:\n{ind}  exec:\n{ind}    command: {cmd}\n"

JOB_NOTE = "            # each Job/CronJob declares its own: nothing is inherited from deployment"
EDITS = {
  "01-default.yaml": [("    limits: {memory: 128Mi}\n", http_probe("  "))],
  "03-config-secret.yaml": [(None, "deployment:\n" + res("  ", "100m", "128Mi", "256Mi") + http_probe("  "))],
  "04-hpa-pdb.yaml": [("    limits: {memory: 512Mi}\n", http_probe("  "))],
  "05-worker.yaml": [
      ("      limits: {memory: 256Mi}\n", exec_probe("    ", '["./orders", "healthcheck"]')),
      ("      limits: {memory: 512Mi}\n", exec_probe("    ", '["./orders", "healthcheck"]'))],
  "06-cronjobs.yaml": [
      ('    command: ["./orders", "cleanup"]\n', res("    ", "100m", "128Mi", "256Mi", JOB_NOTE)),
      ('    command: ["./orders", "report"]\n', res("    ", "100m", "128Mi", "256Mi")),
      ('    command: ["./orders", "archive"]\n', res("    ", "100m", "128Mi", "256Mi"))],
  "07-jobs.yaml": [
      ('    command: ["./orders", "migrate", "up"]\n', res("    ", "100m", "128Mi", "256Mi", JOB_NOTE)),
      ('    command: ["./orders", "seed"]\n', res("    ", "100m", "128Mi", "256Mi")),
      ('    command: ["./orders", "reindex"]      # plain Job: immutable, change its key to run it again\n', res("    ", "100m", "128Mi", "256Mi"))],
  "08-persistence.yaml": [("deployment:\n", res("  ", "100m", "128Mi", "256Mi") + http_probe("  "))],
  "09-init-sidecars.yaml": [
      ("deployment:\n", res("  ", "100m", "128Mi", "256Mi") + http_probe("  ")),
      ("        - {name: metrics, containerPort: 9100}\n", res("      ", "10m", "16Mi", "32Mi", "   # sidecars too: every container of the pod"))],
  "10-platform-eks.yaml": [("  strategy: {type: Recreate}\n", res("  ", "100m", "128Mi", "256Mi") + http_probe("  ", "/healthz"))],
  "11-platform-k3s.yaml": [("  strategy: {type: Recreate}\n", res("  ", "100m", "128Mi", "256Mi") + http_probe("  "))],
  "12-statefulset.yaml": [("  kind: StatefulSet\n", res("  ", "250m", "512Mi", "1Gi") + http_probe("  "))],
  "13-daemonset.yaml": [("    limits: {memory: 64Mi}\n", exec_probe("  ", '["./node-agent", "healthcheck"]'))],
  "14-httproute.yaml": [(None, "deployment:\n" + res("  ") + http_probe("  "))],
  "15-container-options.yaml": [("    type: Recreate          # single ReadWriteOnce claim: never run two pods at once\n",
                                 res("  ", "10m", "16Mi", "32Mi") + http_probe("  "))],
  "16-production.yaml": [('    command: ["./orders-api", "migrate"]\n', res("    ", "100m", "128Mi", "256Mi", JOB_NOTE))],
  "17-workload-isolation.yaml": [
      (None, "deployment:\n" + res("  ", "100m", "128Mi", "256Mi") + http_probe("  ")),
      ("      limits: {memory: 256Mi}\n", exec_probe("    ", '["./thumbnailer", "healthcheck"]')),
      ('    command: ["./shop", "migrate", "up"]\n', res("    ", "100m", "128Mi", "256Mi", JOB_NOTE))],
}
for name, edits in EDITS.items():
    p = EX / name; s = p.read_text()
    for anchor, block in edits:
        if anchor is None:
            s = s.rstrip("\n") + "\n" + block
            continue
        n = s.count(anchor)
        if n != 1:
            sys.exit(f"{name}: anchor occurs {n} times: {anchor!r}")
        s = s.replace(anchor, anchor + block)
    p.write_text(s)
    print("edited", name)
