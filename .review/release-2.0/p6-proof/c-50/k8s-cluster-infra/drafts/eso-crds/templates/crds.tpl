{{- /* CRDs vendored verbatim from the external-secrets chart (same version as the controller release); see ../vendor.sh.
       Kept as a file (not template text) so CRD descriptions are never interpreted by the template engine. */}}
{{ .Files.Get "files/crds.yaml" }}
