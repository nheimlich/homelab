#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
YAML_FILE="${REPO_ROOT}/clusters/default_app_config.yaml"
APP="${1:-}"

if [[ -z "${APP}" ]]; then
  APP="$(yq -r '.apps | to_entries | .[] | select(.value.type == "helm") | .key' "${YAML_FILE}" | fzf --prompt="Select App: ")"
fi

[[ -n "${APP}" ]] || exit 1
REPO_URL="$(yq -r ".apps[\"${APP}\"].repo_url // \"\"" "${YAML_FILE}")"
CHART="$(yq -r ".apps[\"${APP}\"].chart // \"\"" "${YAML_FILE}")"
[[ -n "${REPO_URL}" && -n "${CHART}" ]] || { echo "unknown helm app: ${APP}" >&2; exit 1; }

if [[ "${REPO_URL}" == oci://* ]]; then
  helm show values "${REPO_URL}"
else
  helm show values "${CHART}" --repo "${REPO_URL}"
fi
