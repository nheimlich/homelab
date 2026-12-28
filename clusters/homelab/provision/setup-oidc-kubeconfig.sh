#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/config.sh"

CLIENT_ID="${1:-${kubectl_oidc_client_id:-}}"
ISSUER="${2:-https://id${suffix}}"
CONTEXT="${cluster_name}-oidc"
CLUSTER="${cluster_name}"

if [[ -z "${CLIENT_ID}" ]]; then
  echo "Usage: $0 <pocket-id-client-id> [issuer-url]" >&2
  echo "Create a public PKCE client in Pocket ID with callback http://localhost:8000" >&2
  exit 1
fi

command -v kubectl-oidc_login >/dev/null 2>&1 || {
  echo "Error: install kubelogin first (brew install int128/kubelogin/kubelogin)" >&2
  exit 1
}

kubectl config set-credentials "${CONTEXT}" \
  --exec-api-version=client.authentication.k8s.io/v1beta1 \
  --exec-command=kubectl \
  --exec-arg=oidc-login \
  --exec-arg=get-token \
  --exec-arg="--oidc-issuer-url=${ISSUER}" \
  --exec-arg="--oidc-client-id=${CLIENT_ID}" \
  --exec-arg="--oidc-extra-scope=email" \
  --exec-arg="--oidc-extra-scope=profile" \
  --exec-arg="--oidc-extra-scope=groups"

kubectl config set-context "${CONTEXT}" --cluster="${CLUSTER}" --user="${CONTEXT}"
echo "Configured context ${CONTEXT} (read-only by default)."
echo "Elevate explicitly with: kubectl --context=${CONTEXT} --as=cluster-admin --as-group=system:masters <cmd>"
echo "Patch Talos nodes with KubeAuthenticationConfig:"
echo "  issuer: ${ISSUER}, audience: ${CLIENT_ID}, usernameClaim: email, usernamePrefix: oidc:"
