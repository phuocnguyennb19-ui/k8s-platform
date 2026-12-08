#!/usr/bin/env bash
# For each pod spec field of evidence/extrapodspec-fields.json, set it through extraPodSpec (shared and per workload)
# and report what reaches the manifest. LEAK = the injected value is in the pod spec; REJECT = render failed (chart or
# schema); dropped = rendered without the field. Usage: bash probe-extrapodspec.sh <chart-dir>
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C="$1"
F="$HERE/evidence/extrapodspec-fields.json"
printf '%-30s %-8s %-11s %-8s %-8s %-8s\n' field shared deployment worker job cronjob
for k in $(yq -r 'keys | .[]' "$F"); do
  v="$(yq -o=json -I=0 ".$k | sort_keys(..)" "$F")"
  row=""
  for p in extraPodSpec deployment.extraPodSpec workers.w.extraPodSpec jobs.j.extraPodSpec cronJobs.c.extraPodSpec; do
    extra=(); sel='select(.kind == "Deployment" and .metadata.name == "d") | .spec.template.spec'
    case $p in
      workers.*) extra=(--set 'workers.w.command={x}'); sel='select(.metadata.name == "d-w") | .spec.template.spec' ;;
      jobs.*) sel='select(.kind == "Job") | .spec.template.spec' ;;
      cronJobs.*) extra=(--set 'cronJobs.c.schedule=0 1 * * *'); sel='select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec' ;;
    esac
    if out="$(helm template d "$C" --set-json "$p={\"$k\":$v}" ${extra[@]+"${extra[@]}"} 2>&1)"; then
      got="$(echo "$out" | yq -o=json -I=0 "$sel | .$k | sort_keys(..)")"
      if [[ "$got" == "$v" ]]; then r=LEAK; elif [[ "$got" == null ]]; then r=dropped; else r="other:$got"; fi
    else
      r=REJECT
    fi
    row="$row $(printf '%-8s' "$r")"
  done
  printf '%-30s%s\n' "$k" "$row"
done
