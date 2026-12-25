#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
BACKUP_DIR="${REPO_ROOT}/tofu/.ic_state/homelab/pocket-id"
ZIP_FILE="${BACKUP_DIR}/pocket-id.zip"
KEY_FILE="${BACKUP_DIR}/encryption-key"
NS="pocket-id"

cmd="${1:-}"
case "${cmd}" in
  backup)
    mkdir -p "${BACKUP_DIR}"
    chmod 700 "${BACKUP_DIR}"
    umask 077
    kubectl -n "${NS}" exec deploy/pocket-id -- /app/pocket-id export --path - > "${ZIP_FILE}"
    kubectl -n "${NS}" get secret pocket-id-secret -o jsonpath='{.data.ENCRYPTION_KEY}' | base64 -d > "${KEY_FILE}"
    chmod 600 "${ZIP_FILE}" "${KEY_FILE}"
    echo "Backed up Pocket ID state to ${BACKUP_DIR}"
    ;;
  restore)
    if [[ ! -f "${ZIP_FILE}" || ! -f "${KEY_FILE}" ]]; then
      echo "No Pocket ID backup found in ${BACKUP_DIR}; skipping restore."
      exit 0
    fi
    echo "Waiting for ${NS} deployment and secret..."
    until kubectl -n "${NS}" get secret pocket-id-secret >/dev/null 2>&1; do sleep 5; done
    until kubectl -n "${NS}" rollout status deploy/pocket-id --timeout=5m >/dev/null 2>&1; do sleep 5; done
    key_b64=$(base64 < "${KEY_FILE}" | tr -d '\n')
    printf '{"data":{"ENCRYPTION_KEY":"%s"}}\n' "${key_b64}" | kubectl -n "${NS}" patch secret pocket-id-secret --type=merge --patch-file /dev/stdin
    kubectl -n "${NS}" rollout restart deploy/pocket-id
    kubectl -n "${NS}" rollout status deploy/pocket-id --timeout=120s
    kubectl -n "${NS}" exec -i deploy/pocket-id -- /app/pocket-id import --path - --yes --forcefully-acquire-lock < "${ZIP_FILE}"
    kubectl -n "${NS}" rollout restart deploy/pocket-id
    kubectl -n "${NS}" rollout status deploy/pocket-id --timeout=120s
    echo "Restored Pocket ID state from ${BACKUP_DIR}"
    ;;
  *)
    echo "Usage: $0 <backup|restore>" >&2
    exit 1
    ;;
esac
