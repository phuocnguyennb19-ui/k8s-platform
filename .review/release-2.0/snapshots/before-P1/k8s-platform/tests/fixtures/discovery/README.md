# Discovery fixtures (scripts/verify.sh --only discovery[:<case>])
Each `<case>/deploy/` is a complete DEPLOY_DIR (layout of k8s-deploy: deploy/<env>/<app>/values.yaml). An optional
`<case>/platform/clusters/<env>/config.yaml` replaces that file in the copy of the platform. verify.sh copies the
platform (helmfile.yaml.gotmpl, schemas/, clusters/) into .verify/discovery/<case>/ and runs helmfile
there with DEPLOY_DIR=<copy>/deploy, never on the real tree. Secret stubs are fake SOPS structures (never decrypted).
