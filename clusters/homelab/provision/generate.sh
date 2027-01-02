#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/config.sh"

REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../" && pwd)"

JWKS_TMP="$(mktemp)"
secrets_ok=0
cleanup() {
  rm -f "${JWKS_TMP}"
  if [[ "${secrets_ok}" -eq 0 ]]; then
    rm -f secrets.yaml
  fi
}
trap cleanup EXIT

(
  umask 077
  gcloud secrets versions access latest --secret=talos-secrets --project="${gcp_project_id}" > secrets.yaml
)

"${REPO_ROOT}/scripts/gen-oidc-jwk" secrets.yaml "${JWKS_TMP}" > /dev/null
if ! cmp -s "${JWKS_TMP}" "${REPO_ROOT}/oidc/openid/v1/jwks"; then
  echo "Error: OIDC JWKS is out of date. Regenerate and sync to the site repo: scripts/gen-oidc-jwk <secrets.yaml> oidc/openid/v1/jwks" >&2
  exit 1
fi
secrets_ok=1

generate_configs() {
  mkdir -p configs/patches
  local -a sans=()
  for pair in "${stat_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    sans+=("${network}${i}" "${n}" "${n}.nhlabs.local")
  done
  local additional_sans
  additional_sans="$(IFS=,; echo "${sans[*]}")"
  image="$(resolve_talos_image)"
  echo "Using Talos installer image: ${image}"
  talosctl gen config "${cluster_name}" --with-secrets secrets.yaml https://"${network}${lbvip}":6443 --force --additional-sans \
    "${additional_sans}" --with-docs=false \
    --install-image "${image}" --kubernetes-version "${kubernetes_version}" --talos-version "${image##*:}" --output-types controlplane -o controlplane.yaml
  for pair in "${stat_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    echo "Generating patch for ${n} (IP: ${network}${i})..."
    cat << EOF > configs/patches/"${n}".patch
---
apiVersion: v1alpha1
kind: HostnameConfig
hostname: "${n}"
auto: off
---
apiVersion: v1alpha1
kind: VolumeConfig
name: STATE
encryption:
  provider: luks2
  keys:
    - slot: 0
      tpm: {}
---
apiVersion: v1alpha1
kind: VolumeConfig
name: EPHEMERAL
encryption:
  provider: luks2
  keys:
    - slot: 0
      tpm: {}
      lockToState: true
---
apiVersion: v1alpha1
kind: UserVolumeConfig
name: local-path
provisioning:
  diskSelector:
    match: disk.dev_path == "${data_disk}"
  minSize: 10GB
filesystem:
  type: xfs
encryption:
  provider: luks2
  keys:
    - slot: 0
      tpm: {}
      lockToState: true
---
apiVersion: v1alpha1
kind: BridgeConfig
name: br-homelab
links:
    - enp1s0
up: true
addresses:
    - address: "${network}${i}/24"
routes:
    - gateway: "${network}1"
---
apiVersion: v1alpha1
kind: Layer2VIPConfig
name: "${network}${lbvip}"
link: br-homelab
---
apiVersion: v1alpha1
kind: CRICustomizationConfig
name: discard-unpacked-layers
content: |
  [plugins."io.containerd.cri.v1.images"]
    discard_unpacked_layers = false
---
apiVersion: v1alpha1
kind: TimeSyncConfig
enabled: true
bootTimeout: 2m
ntp:
  useNTS: true
  servers:
    - time.cloudflare.com
    - nts.netnod.se
---
apiVersion: v1alpha1
kind: ResolverConfig
nameservers:
  - address: 1.1.1.1
  - address: 1.0.0.1
---
apiVersion: v1alpha1
kind: KubeletConfig
image: "ghcr.io/siderolabs/kubelet:${kubernetes_version}"
defaultRuntimeSeccompProfileEnabled: true
config:
  serverTLSBootstrap: true
  containerLogMaxSize: 50Mi
  containerLogMaxFiles: 5
  systemReserved:
    cpu: 100m
    memory: 512Mi
  evictionHard:
    memory.available: 256Mi
    nodefs.available: 10%
    imagefs.available: 10%
---
apiVersion: v1alpha1
kind: UnattendedInstallConfig
provisioning:
    diskSelector:
        match: disk.dev_path == "${install_disk}"
    wipe: true
---
apiVersion: v1alpha1
kind: KubeNodeConfig
labels:
    node.kubernetes.io/exclude-from-external-load-balancers:
        \$patch: delete
taints:
    node-role.kubernetes.io/control-plane:
        \$patch: delete
---
apiVersion: v1alpha1
kind: KubeFlannelCNIConfig
\$patch: delete
---
apiVersion: v1alpha1
kind: KubeProxyConfig
enabled: false
---
apiVersion: v1alpha1
kind: KubeAPIServerConfig
extraArgs:
    service-account-issuer: "${oidc_issuer}"
    api-audiences: "https://${network}${lbvip}:6443,${wif_audience}"
    profiling: "false"
    audit-log-maxage: "30"
    audit-log-maxbackup: "10"
    audit-log-maxsize: "100"
---
apiVersion: v1alpha1
kind: KubeAuditPolicyConfig
configuration:
    apiVersion: audit.k8s.io/v1
    kind: Policy
    omitStages:
        - RequestReceived
    rules:
        - level: None
          nonResourceURLs:
              - /healthz*
              - /livez*
              - /readyz*
              - /metrics
        - level: None
          resources:
              - group: coordination.k8s.io
                resources: ["leases"]
        - level: None
          verbs: ["get", "list", "watch"]
          resources:
              - group: ""
                resources: ["events", "configmaps", "endpoints", "pods/log"]
              - group: events.k8s.io
                resources: ["events"]
              - group: discovery.k8s.io
                resources: ["endpointslices"]
        - level: Metadata
          resources:
              - group: ""
                resources: ["secrets", "pods/exec", "pods/attach", "pods/portforward"]
        - level: None
          verbs: ["get", "list", "watch"]
        - level: Metadata
---
apiVersion: v1alpha1
kind: KubeAdmissionControlConfig
name: PodSecurity
configuration:
    defaults:
        enforce: baseline
        audit: restricted
        warn: restricted
---
apiVersion: v1alpha1
kind: KubeControllerManagerConfig
extraArgs:
    terminated-pod-gc-threshold: "1000"
    profiling: "false"
    bind-address: "127.0.0.1"
---
apiVersion: v1alpha1
kind: KubeSchedulerConfig
extraArgs:
    profiling: "false"
    bind-address: "127.0.0.1"
---
apiVersion: v1alpha1
kind: KubeInlineManifestConfig
name: cluster-bootstrap
manifest: |-
  ---
  apiVersion: v1
  kind: ServiceAccount
  metadata:
    name: bootstrap-install
    namespace: kube-system
  ---
  apiVersion: rbac.authorization.k8s.io/v1
  kind: ClusterRoleBinding
  metadata:
    name: bootstrap-admin
  roleRef:
    apiGroup: rbac.authorization.k8s.io
    kind: ClusterRole
    name: cluster-admin
  subjects:
  - kind: ServiceAccount
    name: bootstrap-install
    namespace: kube-system
  ---
  apiVersion: batch/v1
  kind: Job
  metadata:
    name: bootstrap-install
    namespace: kube-system
  spec:
    backoffLimit: 6
    activeDeadlineSeconds: 900
    ttlSecondsAfterFinished: 1000
    template:
      metadata:
        labels:
          app: bootstrap-install
      spec:
        restartPolicy: OnFailure
        tolerations:
          - effect: NoSchedule
            operator: Exists
          - effect: NoExecute
            operator: Exists
          - effect: PreferNoSchedule
            operator: Exists
          - key: node-role.kubernetes.io/control-plane
            operator: Exists
            effect: NoSchedule
          - key: node-role.kubernetes.io/control-plane
            operator: Exists
            effect: NoExecute
          - key: node-role.kubernetes.io/control-plane
            operator: Exists
            effect: PreferNoSchedule
        affinity:
          nodeAffinity:
            requiredDuringSchedulingIgnoredDuringExecution:
              nodeSelectorTerms:
                - matchExpressions:
                    - key: node-role.kubernetes.io/control-plane
                      operator: Exists
        serviceAccountName: bootstrap-install
        hostNetwork: true
        volumes:
        - name: bootstrap-log
          hostPath:
            path: /var/log/bootstrap
            type: DirectoryOrCreate
        containers:
        - name: bootstrap-install
          image: alpine/curl:8.24.0
          securityContext:
            allowPrivilegeEscalation: false
          resources:
            requests:
              cpu: 50m
              memory: 128Mi
            limits:
              cpu: 500m
              memory: 512Mi
          volumeMounts:
          - name: bootstrap-log
            mountPath: /var/log/bootstrap
          env:
          - name: KUBERNETES_SERVICE_HOST
            value: "localhost"
          - name: KUBERNETES_SERVICE_PORT
            value: "7445"
          command:
            - "/bin/sh"
            - "-c"
            - |
              set -uo pipefail
              LOG=/var/log/bootstrap/bootstrap-install.log
              : > "\${LOG}"
              exec >> "\${LOG}" 2>&1

              TOKEN=\$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
              API_SERVER="https://localhost:7445"
              AUTH_HEADER="Authorization: Bearer \${TOKEN}"

              retry() {
                until "\$@"; do
                  echo "retrying: \$*"
                  sleep 5
                done
              }

              until curl -sfk -H "\${AUTH_HEADER}" "\${API_SERVER}/readyz" > /dev/null 2>&1; do
                sleep 2
              done

              apk update && apk add --no-cache git kubectl kustomize

              rm -rf /repo
              retry git clone -b main --single-branch https://github.com/nheimlich/homelab.git /repo

              cd /repo/manifests || exit 1

              kustomize build cilium/overlays/homelab | kubectl apply --server-side --force-conflicts -f -
              sleep 5

              kustomize build spegel/overlays/homelab | kubectl apply --server-side --force-conflicts -f -
              sleep 5

              kustomize build argocd/overlays/homelab | kubectl apply --server-side --force-conflicts -n argocd -f -

              cd /repo || exit 1

              until kubectl get appproject -n argocd default > /dev/null 2>&1; do
                sleep 5
              done

              retry sh -c 'kubectl apply --server-side --force-conflicts -f clusters/homelab/applications.yaml'

              until kubectl get deployment -n argocd argocd-server > /dev/null 2>&1; do
                sleep 5
              done

              until ! kubectl get clusterrolebinding bootstrap-admin > /dev/null 2>&1; do
                kubectl delete clusterrolebinding bootstrap-admin --wait=false > /dev/null 2>&1 || true
                sleep 10
              done
              kubectl delete serviceaccount -n kube-system bootstrap-install --ignore-not-found --wait=false > /dev/null 2>&1 || true

              echo "Bootstrap complete!"
EOF
    echo "Creating config for ${n} (${network}${i})..."
    if [[ -n "${kubectl_oidc_client_id:-}" ]]; then
      cat << OIDC_EOF >> configs/patches/"${n}".patch
---
apiVersion: v1alpha1
kind: KubeAuthenticationConfig
configuration:
  apiVersion: apiserver.config.k8s.io/v1beta1
  kind: AuthenticationConfiguration
  jwt:
    - issuer:
        url: "https://id${suffix}"
        audiences:
          - "${kubectl_oidc_client_id}"
      claimMappings:
        username:
          claim: email
          prefix: "oidc:"
        groups:
          claim: groups
          prefix: "oidc:"
OIDC_EOF
    fi
    talosctl machineconfig patch controlplane.yaml --patch @configs/patches/"${n}".patch --output configs/"${n}".yaml
    talosctl validate --config configs/"${n}".yaml --mode metal
  done
}
generate_configs
