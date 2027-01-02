#!/usr/bin/env bash
set -euo pipefail

[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"

ACTION="${1:-}"
APP_NAME="${2:-}"
NAMESPACE="argocd"

usage() {
  printf "Usage: %s <enable|disable> <app-name>\n" "$0" >&2
  exit 1
}

[[ -n "${ACTION}" && -n "${APP_NAME}" ]] || usage

case "${ACTION}" in
  enable)
    kubectl patch application "${APP_NAME}" -n "${NAMESPACE}" --type=merge -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}'
    ;;
  disable)
    kubectl patch application "${APP_NAME}" -n "${NAMESPACE}" --type=json -p '[{"op":"remove","path":"/spec/syncPolicy/automated"}]'
    ;;
  *)
    usage
    ;;
esac
