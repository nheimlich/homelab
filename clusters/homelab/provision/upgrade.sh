#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"

BUMP="${BUMP:-0}"
for arg in "$@"; do
  case "${arg}" in
    --bump|--major) BUMP=1 ;;
    -h|--help)
      echo "Usage: $0 [--bump]"
      exit 0
      ;;
  esac
done

IFS=":" read -r _ first_i <<< "${stat_data[0]}"
CTX="${cluster_name}"
NODE="${network}${first_i}"
image="$(resolve_talos_image)"
image_no_digest="${image%@*}"
INSTALLER_BASE="${image_no_digest%:*}"

pick_version() {
  local json=$1; local prefix=$2
  printf '%s' "${json}" | jq -r --arg p "v${prefix}" '
    [ .[] | select(.draft == false and .prerelease == false)
      | .tag_name
      | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))
      | select(startswith($p)) ]
    | sort_by(ltrimstr("v") | split(".") | map(tonumber))
    | last // empty
    | ltrimstr("v")'
}

check_upgrade() {
  local name=$1; local repo=$2; local cur=$3; local cmd_tpl=$4
  local json
  json=$(curl -fsSL "https://api.github.com/repos/${repo}/releases?per_page=100" 2>/dev/null || true)

  if [[ -z "${cur}" || -z "${json}" ]]; then
    echo "${name}: Could not determine version"
    return
  fi

  local prefix=""
  [[ "${BUMP}" != "1" ]] && prefix="$(echo "${cur}" | cut -d. -f1-2)."

  local up latest_all
  up=$(pick_version "${json}" "${prefix}")
  latest_all=$(pick_version "${json}" "")

  if [[ -z "${up}" ]]; then
    echo "${name}: Could not determine version for v${prefix}x"
  elif [[ "${cur}" != "${up}" && "$(printf '%s\n%s' "${cur}" "${up}" | sort -V | tail -n1)" == "${up}" ]]; then
    echo "${name} upgrade available: v${cur} -> v${up}"
    echo "${cmd_tpl//VERSION/${up}}"
  else
    echo "${name}: v${cur} (Up to date)"
  fi

  if [[ "${BUMP}" != "1" && -n "${latest_all}" && "${latest_all}" != "${up:-${cur}}" && "$(printf '%s\n%s' "${up:-${cur}}" "${latest_all}" | sort -V | tail -n1)" == "${latest_all}" ]]; then
    echo "${name}: newer series available (make upgrade BUMP=1): v${latest_all}"
  fi
}

CUR_TALOS=$(talosctl version --short -n "${NODE}" -e "${NODE}" 2>/dev/null | awk '/^Server:/{f=1} f && /Tag:/{gsub(/^v/,"",$2); print $2; exit}' || true)
CUR_K8S=$(kubectl get --raw /version 2>/dev/null | sed -nE 's/.*"gitVersion": "v?([0-9.]+).*/\1/p' | head -n1 || true)

check_upgrade "Talos" "siderolabs/talos" "${CUR_TALOS}" \
  "talosctl --talosconfig ~/.talos/config.admin upgrade -i ${INSTALLER_BASE}:vVERSION --context ${CTX} --wait=false --drain=false"

check_upgrade "K8s" "siderolabs/kubelet" "${CUR_K8S}" \
  "talosctl --talosconfig ~/.talos/config.admin upgrade-k8s --context ${CTX} --to vVERSION --nodes ${NODE}"
