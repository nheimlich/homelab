#!/usr/bin/env bash
set -euo pipefail

[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"

REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
BACKUP_DIR="${REPO_ROOT}/tofu/.ic_state/homelab/pocket-id"
ZIP_FILE="${BACKUP_DIR}/pocket-id.zip"
NS="pocket-id"

cmd="${1:-}"
case "${cmd}" in
  backup)
    mkdir -p "${BACKUP_DIR}"
    chmod 700 "${BACKUP_DIR}"
    umask 077
    tmp_zip="$(mktemp "${BACKUP_DIR}/.pocket-id.XXXXXX")"
    trap 'rm -f "${tmp_zip:-}"' EXIT
    kubectl -n "${NS}" exec deploy/pocket-id -- /app/pocket-id export --path - > "${tmp_zip}"
    if [[ ! -s "${tmp_zip}" ]]; then
      echo "Error: Pocket ID export produced an empty file; keeping existing backup." >&2
      exit 1
    fi
    chmod 600 "${tmp_zip}"
    mv "${tmp_zip}" "${ZIP_FILE}"
    tmp_zip=""
    echo "Backed up Pocket ID state to ${BACKUP_DIR}"
    ;;
  restore)
    if [[ ! -f "${ZIP_FILE}" ]]; then
      echo "No Pocket ID backup found in ${BACKUP_DIR}; skipping restore."
      exit 0
    fi
    echo "Waiting for ${NS} deployment and secret..."
    until kubectl -n "${NS}" get secret pocket-id-secret >/dev/null 2>&1; do sleep 5; done
    until kubectl -n "${NS}" get deploy pocket-id >/dev/null 2>&1; do sleep 5; done
    sync_paused=0
    resume_sync() {
      if [[ "${sync_paused}" -eq 1 ]]; then
        "${REPO_ROOT}/scripts/sync-patch.sh" enable pocket-id >/dev/null 2>&1 || true
      fi
    }
    trap resume_sync EXIT
    if kubectl -n argocd get applications.argoproj.io pocket-id >/dev/null 2>&1; then
      "${REPO_ROOT}/scripts/sync-patch.sh" disable pocket-id >/dev/null
      sync_paused=1
    fi
    image="$(kubectl -n "${NS}" get deploy pocket-id -o jsonpath='{.spec.template.spec.containers[0].image}')"
    kubectl -n "${NS}" scale deploy/pocket-id --replicas=0
    kubectl -n "${NS}" delete pvc pocket-id-data --wait=true
    kubectl apply -f "${REPO_ROOT}/manifests/pocket-id/overlays/homelab/10-pvc.yaml"
    kubectl -n "${NS}" run pocket-id-import --rm -i --restart=Never --image="${image}" \
      --overrides="$(jq -nc --arg img "${image}" '{
        spec: {
          automountServiceAccountToken: false,
          securityContext: {runAsNonRoot: true, runAsUser: 65532, runAsGroup: 65532, fsGroup: 65532, seccompProfile: {type: "RuntimeDefault"}},
          containers: [{
            name: "pocket-id-import",
            image: $img,
            command: ["/app/pocket-id", "import", "--path", "-", "--yes", "--forcefully-acquire-lock"],
            stdin: true,
            stdinOnce: true,
            env: [
              {name: "APP_URL", value: "https://id.nhlabs.org"},
              {name: "TRUST_PROXY", value: "true"},
              {name: "DB_CONNECTION_STRING", value: "/app/data"}
            ],
            envFrom: [{secretRef: {name: "pocket-id-secret"}}],
            volumeMounts: [
              {name: "data", mountPath: "/app/data"},
              {name: "cache", mountPath: "/app/cache"},
              {name: "tmp", mountPath: "/tmp"}
            ],
            resources: {requests: {cpu: "20m", memory: "64Mi"}, limits: {cpu: "500m", memory: "512Mi"}},
            securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}}
          }],
          volumes: [
            {name: "data", persistentVolumeClaim: {claimName: "pocket-id-data"}},
            {name: "cache", emptyDir: {}},
            {name: "tmp", emptyDir: {}}
          ]
        }
      }')" < "${ZIP_FILE}"
    kubectl -n "${NS}" scale deploy/pocket-id --replicas=1
    kubectl -n "${NS}" rollout status deploy/pocket-id --timeout=120s
    echo "Restored Pocket ID state from ${BACKUP_DIR}"
    ;;
  *)
    echo "Usage: $0 <backup|restore>" >&2
    exit 1
    ;;
esac
