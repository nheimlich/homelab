#!/usr/bin/env bash
set -euo pipefail

CLUSTER="${CLUSTER:-cluster-dev}"
CTX="${CTX:-cluster-dev}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EG_VERSION="${EG_VERSION:-v1.10.1}"

k() { kubectl --context "${CTX}" "$@"; }
app_ver() {
  local v
  v="$(yq -r ".versions[\"$1\"] // \"\"" "${REPO_ROOT}/clusters/homelab/app_config.yaml")"
  [[ -n "${v}" ]] || { echo "missing version for $1" >&2; exit 1; }
  printf '%s' "${v}"
}

echo "=== [1/9] Ensure local apple/container cluster '${CLUSTER}' is running ==="
if ! container system status >/dev/null 2>&1; then
  container system start
fi
if ! grep -qx "${CLUSTER}" < <(container cluster list | awk 'NR>1 {print $1}'); then
  container cluster create --name "${CLUSTER}" --workers 0
fi

echo "=== [2/9] Tier 1: local-path + metrics-server ==="
k apply --server-side -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.39/deploy/local-path-storage.yaml"
k patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}' >/dev/null
k apply --server-side -k "${REPO_ROOT}/manifests/metrics-server/components/$(app_ver metrics-server)"
if ! grep -q kubelet-insecure-tls <<< "$(k -n kube-system get deploy metrics-server -o jsonpath='{.spec.template.spec.containers[0].args}')"; then
  k -n kube-system patch deployment metrics-server --type=json -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
fi

echo "=== [3/9] Tier 2: Gateway API CRDs + Kyverno (CEL Deny) + cert-manager ==="
k apply --server-side --force-conflicts -f "${REPO_ROOT}/manifests/shared-gateway/components/$(app_ver shared-gateway)/customresourcedefinition.yaml"
k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/kyverno/components/$(app_ver kyverno)"
k -n kyverno rollout status deploy/kyverno-admission-controller --timeout=180s
k apply --server-side -f "${REPO_ROOT}/manifests/kyverno/overlays/homelab/resources/validatingpolicy-baseline.yaml"
k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/cert-manager/components/$(app_ver cert-manager)"
k -n cert-manager rollout status deploy/cert-manager-webhook --timeout=180s

echo "=== [4/9] Envoy Gateway (${EG_VERSION}) on hostPort 80 ==="
TMP_EG="$(mktemp -t eg-install).yaml"
TMP_EG_NOCRD="$(mktemp -t eg-nocrd).yaml"
trap 'rm -f "${TMP_EG}" "${TMP_EG_NOCRD}"' EXIT
curl -sSL "https://github.com/envoyproxy/gateway/releases/download/${EG_VERSION}/install.yaml" -o "${TMP_EG}"
python3 -c '
import sys
docs = open(sys.argv[1]).read().split("\n---\n")
kept = [d for d in docs if not ("kind: CustomResourceDefinition" in d and "gateway.networking.k8s.io" in d and "gateway.envoyproxy.io" not in d)]
open(sys.argv[2], "w").write("\n---\n".join(kept))
' "${TMP_EG}" "${TMP_EG_NOCRD}"
k apply --server-side --force-conflicts -f "${TMP_EG_NOCRD}"
k -n envoy-gateway-system rollout status deploy/envoy-gateway --timeout=180s
k apply --server-side --force-conflicts -f - <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: shared-gateway
---
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata:
  name: local-nodeport
  namespace: envoy-gateway-system
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyService:
        type: NodePort
        externalTrafficPolicy: Local
      envoyDeployment:
        patch:
          type: StrategicMerge
          value:
            spec:
              template:
                spec:
                  containers:
                    - name: envoy
                      ports:
                        - name: http-80
                          containerPort: 10080
                          hostPort: 80
                          protocol: TCP
---
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: eg
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller
  parametersRef:
    group: gateway.envoyproxy.io
    kind: EnvoyProxy
    name: local-nodeport
    namespace: envoy-gateway-system
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: local-gateway
  namespace: shared-gateway
spec:
  gatewayClassName: eg
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      allowedRoutes:
        namespaces:
          from: Selector
          selector:
            matchLabels:
              shared-gateway-access: "true"
EOF

echo "=== [5/9] Observability: VM + vmalert + Alertmanager + VL + KSM + OTel ==="
kustomize build "${REPO_ROOT}/manifests/victoria-metrics/overlays/homelab" \
  | sed 's/storageClassName: ceph-block/storageClassName: local-path/g; s/storage: 30Gi/storage: 2Gi/g' \
  | k apply --server-side --force-conflicts -f -
kustomize build "${REPO_ROOT}/manifests/victoria-logs/components/$(app_ver victoria-logs)" \
  | sed 's/storageClassName: ceph-block/storageClassName: local-path/g; s/storage: 20Gi/storage: 2Gi/g' \
  | k apply --server-side --force-conflicts -f -
k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/kube-state-metrics/components/$(app_ver kube-state-metrics)"
k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/opentelemetry-collector/components/$(app_ver opentelemetry-collector)"

echo "=== [6/9] Perses operator + HTTPProxy datasources + Cluster dashboard ==="
k apply --server-side -f "${REPO_ROOT}/manifests/perses-operator/overlays/homelab/resources/00-namespace.yaml"
k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/perses-operator/components/$(app_ver perses-operator)"
k -n perses rollout status deploy/perses-operator-controller-manager --timeout=180s
k apply --server-side -f "${REPO_ROOT}/manifests/perses-operator/overlays/homelab/resources/25-provisioning.yaml"
k apply --server-side -f - <<'EOF'
apiVersion: perses.dev/v1alpha2
kind: Perses
metadata:
  name: perses
  namespace: perses
spec:
  image: docker.io/persesdev/perses:v0.54.0
  containerPort: 8080
  storage:
    pvcTemplate:
      accessModes: [ReadWriteOnce]
      storageClassName: local-path
      resources:
        requests:
          storage: 1Gi
  config:
    database:
      file:
        extension: json
        folder: /perses
    provisioning:
      folders: [/etc/perses/provisioning]
    security:
      enable_auth: false
      readonly: true
      cookie:
        secure: false
  provisioning:
    secretRefs:
      - {name: perses-provisioning, key: project.yaml}
      - {name: perses-provisioning, key: ds-vm.yaml}
      - {name: perses-provisioning, key: ds-vl.yaml}
      - {name: perses-provisioning, key: dash-cluster.yaml}
  resources:
    requests: {cpu: 50m, memory: 128Mi}
    limits: {memory: 512Mi}
EOF

echo "=== [7/9] CNPG + backup-free Postgres Cluster ==="
if [[ -d "${REPO_ROOT}/manifests/cnpg/components/$(app_ver cnpg)" ]]; then
  k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/cnpg/components/$(app_ver cnpg)"
  k -n cnpg-system rollout status deploy/cnpg-cloudnative-pg --timeout=180s
  k apply --server-side -f "${REPO_ROOT}/manifests/cnpg/overlays/homelab/resources/00-namespace.yaml"
  k apply --server-side -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: homelab-pg
  namespace: database
spec:
  instances: 1
  storage:
    size: 1Gi
    storageClass: local-path
EOF
  k apply --server-side -f "${REPO_ROOT}/manifests/cnpg/overlays/homelab/resources/20-database-appdb.yaml"
fi

echo "=== [8/9] SPIRE + workload-to-workload mTLS demo ==="
k apply --server-side --force-conflicts -k "${REPO_ROOT}/manifests/spire-crds/components/$(app_ver spire-crds)"
kustomize build "${REPO_ROOT}/manifests/spire/overlays/homelab" \
  | sed 's/storageClassName: ceph-block/storageClassName: local-path/g' \
  | k apply --server-side --force-conflicts -f -
k -n spire-system rollout status sts/spire-server --timeout=180s
k -n spire-system rollout status ds/spire-agent --timeout=180s
k -n spire-system rollout status ds/spire-spiffe-csi-driver --timeout=180s
if [[ -x "${REPO_ROOT}/apps/spire-mtls/build-and-load.sh" ]]; then
  CLUSTER="${CLUSTER}" CTX="${CTX}" "${REPO_ROOT}/apps/spire-mtls/build-and-load.sh"
fi

echo "=== [9/9] default-backend + dark-mode Portal + HTTPRoutes ==="
k apply --server-side -f "${REPO_ROOT}/manifests/default-backend/resources/namespace.yaml"
for f in service-account.yaml configuration.yaml deployment.yaml service.yaml; do
  k apply --server-side -n default-backend -f "${REPO_ROOT}/manifests/default-backend/resources/${f}"
done
k label ns perses victoria-metrics victoria-logs default-backend shared-gateway-access=true --overwrite
CLUSTER="${CLUSTER}" CTX="${CTX}" "${REPO_ROOT}/apps/portal/build-and-load.sh"
k apply --server-side -f "${REPO_ROOT}/apps/portal/routes-local.yaml"

echo "Local cluster '${CLUSTER}' is ready! Portal: http://192.168.64.2/ (or http://dev.nhlabs.org/)"
