#!/usr/bin/env bash
set -euo pipefail

[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"

NS="garage"
VELERO_NS="velero"
BUCKET="velero-backups"
KEY_NAME="velero"

echo "Waiting for Garage pods to start..."
wait_start="${SECONDS}"
max_wait=600
until replicas="$(kubectl -n "${NS}" get sts garage -o jsonpath='{.spec.replicas}' 2>/dev/null)" && [[ "${replicas}" =~ ^[1-9][0-9]*$ ]]; do
  if (( SECONDS - wait_start >= max_wait )); then
    echo "Error: timed out waiting for sts/garage after ${max_wait}s." >&2
    exit 1
  fi
  sleep 5
done

last_idx=$(( replicas - 1 ))
for i in $(seq 0 "${last_idx}"); do
  until kubectl -n "${NS}" exec "garage-${i}" -- /garage -c /etc/garage.toml status >/dev/null 2>&1; do
    if (( SECONDS - wait_start >= max_wait )); then
      echo "Error: timed out waiting for garage-${i} after ${max_wait}s." >&2
      exit 1
    fi
    sleep 5
  done
done

node_ids=()
for i in $(seq 0 "${last_idx}"); do
  id="$(kubectl -n "${NS}" exec "garage-${i}" -- /garage -c /etc/garage.toml node id -q | cut -d'@' -f1)"
  node_ids+=("${id}")
done

for i in $(seq 0 "${last_idx}"); do
  kubectl -n "${NS}" exec "garage-${i}" -- /garage -c /etc/garage.toml node connect "${node_ids[0]}@garage-0.garage.${NS}.svc.cluster.local:3901" >/dev/null 2>&1 || true
done
for i in $(seq 1 "${last_idx}"); do
  kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml node connect "${node_ids[i]}@garage-${i}.garage.${NS}.svc.cluster.local:3901" >/dev/null 2>&1 || true
done

status_out="$(kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml status)"
if grep -q "NO ROLE ASSIGNED" <<< "${status_out}"; then
  for id in "${node_ids[@]}"; do
    kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml layout assign -z dc1 -c 16G "${id}" >/dev/null
  done
  layout_ver="$(kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml layout show | awk '/Current cluster layout version:/ {print $NF}')"
  next_ver="$(( ${layout_ver:-0} + 1 ))"
  kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml layout apply --version "${next_ver}" >/dev/null
fi

kubectl -n "${NS}" rollout status sts/garage --timeout=5m

if ! kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml bucket info "${BUCKET}" >/dev/null 2>&1; then
  kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml bucket create "${BUCKET}" >/dev/null
fi

if ! kubectl -n "${VELERO_NS}" get secret velero-s3-credentials >/dev/null 2>&1; then
  kubectl get ns "${VELERO_NS}" >/dev/null 2>&1 || kubectl create ns "${VELERO_NS}" >/dev/null
  key_json="$(kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml json-api CreateKey "{\"name\":\"${KEY_NAME}\"}")"
  access_key="$(jq -r '.accessKeyId // .id // empty' <<< "${key_json}")"
  secret_key="$(jq -r '.secretAccessKey // .secretKey // empty' <<< "${key_json}")"
  if [[ -z "${access_key}" || -z "${secret_key}" ]]; then
    echo "Error: Garage CreateKey did not return access/secret keys for ${KEY_NAME}." >&2
    exit 1
  fi
  kubectl -n "${VELERO_NS}" create secret generic velero-s3-credentials \
    --from-literal=cloud="$(printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' "${access_key}" "${secret_key}")" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
fi

kubectl -n "${NS}" exec garage-0 -- /garage -c /etc/garage.toml bucket allow --read --write --owner "${BUCKET}" --key "${KEY_NAME}" >/dev/null
echo "Garage bootstrap complete!"
