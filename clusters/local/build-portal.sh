#!/usr/bin/env bash
set -euo pipefail

CLUSTER="${CLUSTER:-cluster-dev}"
CTX="${CTX:-cluster-dev}"
IMAGE="docker.io/library/portal:local"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_DIR="${REPO_ROOT}/apps/portal"
TAR_PATH="$(mktemp -t portal-img).tar"
trap 'rm -f "${TAR_PATH}"' EXIT

echo "[1/4] Building ${IMAGE} locally (no push)..."
container build -f "${APP_DIR}/Containerfile" -t "${IMAGE}" "${APP_DIR}"

echo "[2/4] Saving OCI archive..."
container image save -o "${TAR_PATH}" "${IMAGE}"

echo "[3/4] Importing into ${CLUSTER} containerd..."
container exec -i "${CLUSTER}" ctr -n k8s.io images import - < "${TAR_PATH}"

echo "[4/4] Applying manifests to context ${CTX}..."
kubectl --context "${CTX}" apply --server-side -k "${REPO_ROOT}/manifests/portal/overlays/local"
kubectl --context "${CTX}" -n portal rollout restart deploy/portal
kubectl --context "${CTX}" -n portal rollout status deploy/portal --timeout=60s
