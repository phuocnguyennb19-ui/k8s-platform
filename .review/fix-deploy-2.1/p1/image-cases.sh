#!/usr/bin/env bash
# P1: image pinning cases of the chart (render only). Prints the image line or the chart error per case.
C="$(cd "$(dirname "$0")/../../../charts/universal-app" && pwd)"
D=sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
t() { echo "== $1"; shift; helm template t "$C" --kube-version 1.30.0 "$@" 2>&1 | grep -E "Error|image:" | head -2; }
t "tag latest"          --set image.tag=latest
t "tag LATEST"          --set image.tag=LATEST
t "tag empty"           --set image.tag=
t "tag blank"           --set-string 'image.tag= '
t "latest + digest"     --set image.tag=latest --set image.digest=$D
t "tag 3.10 (default)"
t "sidecar no tag"      --set-json 'extraContainers=[{"name":"s","image":"busybox"}]'
t "sidecar :Latest"     --set-json 'extraContainers=[{"name":"s","image":"busybox:Latest"}]'
t "sidecar port no tag" --set-json 'extraContainers=[{"name":"s","image":"reg.example:5000/busybox"}]'
t "sidecar port + tag"  --set-json 'extraContainers=[{"name":"s","image":"reg.example:5000/busybox:1.37.0"}]'
t "init digest only"    --set-json "extraInitContainers=[{\"name\":\"i\",\"image\":\"busybox@$D\"}]"
