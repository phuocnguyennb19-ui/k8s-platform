#!/usr/bin/env bash
# Audit: CI step policy:<env> (scripts/validate-repo.sh) replayed on full helmfile renders, with the OLD (backup-p) and
# the NEW policy/kyverno. Releases namespaces-* excluded as in CI; k8s-cluster-infra (allowAllClusterScoped: true) gets
# require-pinned-images only. Prints one line per repo/env/release/policy-set.
H="$(cd "$(dirname "$0")" && pwd)"
OLD="$H/../backup-p/kyverno"; NEW="$H/../../../policy/kyverno"
for d in "$H"/render/*/*/helmfile.yaml-*; do
  rel="${d##*-}"; [[ "$rel" == namespaces ]] && continue
  case "$(basename "$d")" in *-namespaces-*) continue ;; esac
  repo="$(basename "$(dirname "$(dirname "$d")")")"; env="$(basename "$(dirname "$d")")"; rel="$(basename "$d" | sed 's/^helmfile.yaml-[0-9a-f]*-//')"
  files=(); while IFS= read -r f; do files+=(--resource "$f"); done < <(find "$d" -name '*.yaml' | sort)
  for set in old new; do
    p="$OLD"; [[ $set == new ]] && p="$NEW"
    [[ "$repo" == k8s-cluster-infra ]] && p="$p/require-pinned-images.yaml"
    out="$(kyverno apply "$p" "${files[@]}" 2>&1)"; rc=$?
    printf '%-20s %-8s %-22s %-4s rc=%s %s\n' "$repo" "$env" "$rel" "$set" "$rc" "$(grep -E '^pass:' <<<"$out" | tr -s ' ')"
    [[ $rc == 0 ]] || grep -E 'failed|^ *[0-9]+ - ' <<<"$out" | sed 's/^/      /' | head -8
  done
done
