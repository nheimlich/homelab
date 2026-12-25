#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

check() {
  local tools=(talosctl gcloud jq nmap kubectl openssl nc yq kustomize pre-commit)
  local missing=0
  for cmd in "${tools[@]}"; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
      printf '%s is missing\n' "${cmd}" >&2
      missing=1
    fi
  done
  [[ "${missing}" -eq 0 ]] || exit 1
  printf 'All required tools are available.\n'
}

clean() {
  local p
  for p in controlplane.yaml secrets.yaml dhcp_data.sh configs; do
    if [[ -e "${REPO_ROOT}/${p}" ]]; then
      printf 'Removing %s\n' "${p}"
      rm -rf "${REPO_ROOT:?}/${p}"
    fi
  done
}

case "${1:-}" in
  clean) clean ;;
  check) check ;;
  *) printf 'Usage: %s {clean|check}\n' "$0" >&2; exit 1 ;;
esac
