| ID | Policy | Requester | Case | Expected | Got | Match |
|---|---|---|---|---|---|---|
| A1 | kp-workload-identity | infra | Deployment unmapped, controller SA | fail | fail | OK |
| A2 | kp-workload-identity | infra | serviceAccountName omitted (default) in infra ns | fail | fail | OK |
| A3 | kp-workload-identity | infra | serviceAccountName empty string | fail | fail | OK |
| A4 | kp-workload-identity | infra | mapped workload, unapproved image | fail | fail | OK |
| A5 | kp-workload-identity | infra | mapped workload, unapproved initContainer image | fail | fail | OK |
| A6 | kp-workload-identity | infra | mapped workload, explicit default SA | fail | fail | OK |
| A7 | kp-workload-identity | infra | mapped name, another controller SA | fail | fail | OK |
| A8 | kp-workload-identity | infra | StatefulSet | fail | fail | OK |
| A9 | kp-workload-identity | infra | DaemonSet unmapped (hostPID) | fail | fail | OK |
| A10 | kp-workload-identity | infra | Job | fail | fail | OK |
| A11 | kp-workload-identity | infra | CronJob | fail | fail | OK |
| A12 | kp-workload-identity | infra | ReplicationController | fail | fail | OK |
| A13 | kp-workload-identity | infra | ReplicaSet | fail | fail | OK |
| A14 | kp-workload-identity | infra | Pod | fail | fail | OK |
| A15 | kp-workload-identity | infra | ephemeralContainers in template | fail | fail | OK |
| A16 | kp-workload-identity | infra | positive: mapped name+SA+image | pass | pass | OK |
| A17 | kp-workload-identity | deploy | consumer default SA in own ns | pass | pass | OK |
| A18 | kp-workload-identity | deploy | consumer SA with same NAME in its own ns (not protected) | pass | pass | OK |
| A19 | kp-workload-identity | deploy | consumer workload in infra ns | fail | fail | OK |
| A20 | kp-workload-identity | operator | requester = operator SA: not matched (indirect path -> kp-operator-cr-guard) | skip | skip | OK |
| O1 | kp-operator-cr-guard | infra | Prometheus CR unmapped | fail | fail | OK |
| O2 | kp-operator-cr-guard | infra | mapped CR, operator SA | fail | fail | OK |
| O3 | kp-operator-cr-guard | infra | containers injection | fail | fail | OK |
| O4 | kp-operator-cr-guard | infra | hostNetwork | fail | fail | OK |
| O5 | kp-operator-cr-guard | infra | hostPath volume | fail | fail | OK |
| O6 | kp-operator-cr-guard | infra | unapproved image | fail | fail | OK |
| O7 | kp-operator-cr-guard | infra | initContainers injection | fail | fail | OK |
| O8 | kp-operator-cr-guard | infra | positive: rendered Prometheus CR | pass | pass | OK |
| O9 | kp-operator-cr-guard | infra | positive: rendered Alertmanager CR | pass | pass | OK |
| O10 | kp-operator-cr-guard | infra | Alertmanager: patch container privileged | fail | fail | OK |
| O11 | kp-operator-cr-guard | infra | Alertmanager: hostNetwork | fail | fail | OK |
| O12 | kp-operator-cr-guard | infra | Alertmanager: operator SA (privilege not available via Deployment) | fail | fail | OK |
| O13 | kp-operator-cr-guard | infra | baseImage/tag override | fail | fail | OK |
| O14 | kp-operator-cr-guard | infra | thanos sidecar image unapproved | fail | fail | OK |
| O15 | kp-operator-cr-guard | infra | thanos sidecar image approved | pass | pass | OK |
| O16 | kp-operator-cr-guard | infra | securityContext root | fail | fail | OK |
| O17 | kp-operator-cr-guard | infra | securityContext sysctls | fail | fail | OK |
| O18 | kp-operator-cr-guard | infra | seccomp Unconfined | fail | fail | OK |
| O19 | kp-operator-cr-guard | infra | system-node-critical priority | fail | fail | OK |
| O20 | kp-operator-cr-guard | infra | ThanosRuler unmapped (operator SA) | fail | fail | OK |
| O21 | kp-operator-cr-guard | infra | PrometheusAgent DaemonSet mode, unmapped | fail | fail | OK |
| O22 | kp-operator-cr-guard | operator | operator's own reconcile (status/finalizers) not matched | skip | skip | OK |
| O23 | kp-operator-cr-guard | deploy | consumer creates Prometheus CR (RBAC also denies) | fail | fail | OK |
| N1 | kp-namespace-guard | infra | create reserved infra namespace | fail | fail | OK |
| N2 | kp-namespace-guard | deploy | new namespace PSA privileged | fail | fail | OK |
| N3 | kp-namespace-guard | deploy | new namespace without PSA label | fail | fail | OK |
| N4 | kp-namespace-guard | deploy | positive: new namespace restricted | pass | pass | OK |
| N5 | kp-namespace-guard | deploy | create system namespace name | fail | fail | OK |
| N6 | kp-namespace-guard | bootstrap | bootstrap not matched | skip | skip | OK |
| NU1 | kp-namespace-guard-harness | eso | UPDATE: ESO SA changes PSA label (old=restricted) | fail | fail | OK |
| NU2 | kp-namespace-guard-harness | infra | UPDATE: labels unchanged | pass | pass | OK |
| NU3 | kp-namespace-guard-harness | deploy | UPDATE: remove PSA label | fail | fail | OK |
| C1 | kp-cabundle-only-harness | cainjector | only caBundle changed | pass | pass | OK |
| C2 | kp-cabundle-only-harness | cainjector | rules broadened | fail | fail | OK |
| C3 | kp-cabundle-only-harness | cainjector | clientConfig.service changed | fail | fail | OK |
| C4 | kp-cabundle-only-harness | cainjector | service replaced by url | fail | fail | OK |
| C5 | kp-cabundle-only-harness | cainjector | failurePolicy changed | fail | fail | OK |
| C6 | kp-cabundle-only-harness | cainjector | webhook appended | fail | fail | OK |
| C7 | kp-cabundle-only-harness | cainjector | namespaceSelector changed | fail | fail | OK |
| C8 | kp-cabundle-only-harness | cainjector | timeoutSeconds changed | fail | fail | OK |
| C10 | kp-cabundle-only-harness | cainjector | objectSelector changed | fail | fail | OK |
| C11 | kp-cabundle-only-harness | cainjector | matchConditions added | fail | fail | OK |
| C12 | kp-cabundle-only-harness | cainjector | admissionReviewVersions changed | fail | fail | OK |
| C13 | kp-cabundle-only-harness | cainjector | sideEffects changed | fail | fail | OK |
| C14 | kp-cabundle-only-harness | cainjector | matchPolicy changed | fail | fail | OK |
| C15 | kp-cabundle-only-harness | cainjector | webhook removed | fail | fail | OK |
| C9 | kp-cabundle-only-harness | infra | infra not a CA writer (blocked by RBAC under Option C) | skip | skip | OK |
| D1 | kp-crd-guard-harness | cainjector | conversion None -> Webhook | fail | fail | OK |
| D2 | kp-crd-guard-harness | infra | drop stored version v1 | fail | fail | OK |
| D3 | kp-crd-guard-harness | infra | positive: metadata/schema change only | pass | pass | OK |
| D4 | kp-crd-guard-harness | bootstrap | bootstrap not matched | skip | skip | OK |
| S1 | kp-system-namespace-guard | infra | CI Pod in kube-system | fail | fail | OK |
| S2 | kp-system-namespace-guard | certmanager | cert-manager SA Pod in kube-system | fail | fail | OK |
| S3 | kp-system-namespace-guard | eso | ESO SA Deployment in kube-system | fail | fail | OK |
| S4 | kp-system-namespace-guard | rs-controller | system controller not matched | skip | skip | OK |
| S5 | kp-system-namespace-guard | deploy | consumer in own ns | pass | pass | OK |
| S6 | kp-system-namespace-guard | certmanager | cert-manager Pod in app ns (solver guard decides) | pass | pass | OK |
| M1 | kp-certmanager-solver-guard | certmanager | solver pod | pass | pass | OK |
| M2 | kp-certmanager-solver-guard | certmanager | solver label, foreign image | fail | fail | OK |
| M3 | kp-certmanager-solver-guard | certmanager | no solver label | fail | fail | OK |
| M4 | kp-certmanager-solver-guard | certmanager | solver with non-default SA | fail | fail | OK |
| R1 | kp-rbac-content | infra | aggregationRule | fail | fail | OK |
| R2 | kp-rbac-content | infra | aggregate-to-admin label | fail | fail | OK |
| R3 | kp-rbac-content | infra | plain ClusterRole | pass | pass | OK |
| R4 | kp-rbac-content | bootstrap | bootstrap not matched | skip | skip | OK |
| P1 | kp-pod-security-infra-harness | rs-controller | node-exporter pod in monitoring-node | pass | pass | OK |
| P2 | kp-pod-security-infra-harness | rs-controller | host access in monitoring | fail | fail | OK |
| P3 | kp-pod-security-infra-harness | rs-controller | host access without node-exporter owner | fail | fail | OK |
| P4 | kp-pod-security-infra-harness | rs-controller | hostPath outside /,/proc,/sys | fail | fail | OK |
| P5 | kp-pod-security-infra-harness | rs-controller | privileged container | fail | fail | OK |
| POS-DaemonSet/kube-prometheus-stack-prometheus-node-exporter | kp-workload-identity | infra | rendered monitoring-node/DaemonSet/kube-prometheus-stack-prometheus-node-exporter | pass | pass | OK |
| POS-Deployment/kube-prometheus-stack-grafana | kp-workload-identity | infra | rendered monitoring/Deployment/kube-prometheus-stack-grafana | pass | pass | OK |
| POS-Deployment/kube-prometheus-stack-kube-state-metrics | kp-workload-identity | infra | rendered monitoring/Deployment/kube-prometheus-stack-kube-state-metrics | pass | pass | OK |
| POS-Deployment/kube-prometheus-stack-operator | kp-workload-identity | infra | rendered monitoring/Deployment/kube-prometheus-stack-operator | pass | pass | OK |
| POS-Alertmanager/kube-prometheus-stack-alertmanager | kp-operator-cr-guard | infra | rendered monitoring/Alertmanager/kube-prometheus-stack-alertmanager | pass | pass | OK |
| POS-Prometheus/kube-prometheus-stack-prometheus | kp-operator-cr-guard | infra | rendered monitoring/Prometheus/kube-prometheus-stack-prometheus | pass | pass | OK |
| POS-Pod/kube-prometheus-stack-grafana-test | kp-workload-identity | infra | rendered monitoring/Pod/kube-prometheus-stack-grafana-test | pass | pass | OK |
| POS-Job/kube-prometheus-stack-admission-create | kp-workload-identity | infra | rendered monitoring/Job/kube-prometheus-stack-admission-create | pass | pass | OK |
| POS-Job/kube-prometheus-stack-admission-patch | kp-workload-identity | infra | rendered monitoring/Job/kube-prometheus-stack-admission-patch | pass | pass | OK |
| POS-Deployment/cert-manager-cainjector | kp-workload-identity | infra | rendered cert-manager/Deployment/cert-manager-cainjector | pass | pass | OK |
| POS-Deployment/cert-manager | kp-workload-identity | infra | rendered cert-manager/Deployment/cert-manager | pass | pass | OK |
| POS-Deployment/cert-manager-webhook | kp-workload-identity | infra | rendered cert-manager/Deployment/cert-manager-webhook | pass | pass | OK |
| POS-Job/cert-manager-startupapicheck | kp-workload-identity | infra | rendered cert-manager/Job/cert-manager-startupapicheck | pass | pass | OK |
| POS-Deployment/external-dns | kp-workload-identity | infra | rendered external-dns/Deployment/external-dns | pass | pass | OK |
| POS-Deployment/external-secrets-cert-controller | kp-workload-identity | infra | rendered external-secrets/Deployment/external-secrets-cert-controller | pass | pass | OK |
| POS-Deployment/external-secrets | kp-workload-identity | infra | rendered external-secrets/Deployment/external-secrets | pass | pass | OK |
| POS-Deployment/external-secrets-webhook | kp-workload-identity | infra | rendered external-secrets/Deployment/external-secrets-webhook | pass | pass | OK |
| POS-Deployment/ingress-nginx-controller | kp-workload-identity | infra | rendered ingress-nginx/Deployment/ingress-nginx-controller | pass | pass | OK |
| POS-Job/ingress-nginx-admission-create | kp-workload-identity | infra | rendered ingress-nginx/Job/ingress-nginx-admission-create | pass | pass | OK |
| POS-Job/ingress-nginx-admission-patch | kp-workload-identity | infra | rendered ingress-nginx/Job/ingress-nginx-admission-patch | pass | pass | OK |

TOTAL 110, MISMATCH 0
