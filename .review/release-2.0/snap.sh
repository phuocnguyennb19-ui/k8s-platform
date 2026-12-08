#!/usr/bin/env bash
# Copy the four repos (source only) to <dest>. Usage: bash snap.sh <dest-dir>
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repos.sh"
dest="$1"; [[ ! -e "$dest" ]] || { echo "$dest exists" >&2; exit 2; }
for r in "${REPOS[@]}"; do mkdir -p "$dest/$r"; rsync -a "${RSYNC_EX[@]}" "$KROOT/$r/" "$dest/$r/"; done
du -sh "$dest"/* | sed 's/^/  /'
