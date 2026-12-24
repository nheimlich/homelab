#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="$(dirname "$0")/config.sh"
if [[ -f ${CONFIG_FILE} ]]; then
  source "${CONFIG_FILE}"
else
  echo "Error: Missing ${CONFIG_FILE}" >&2
  exit 1
fi
: "${cluster_name:?Error: cluster_name is not set}"
: "${image:?Error: image is not set}"
: "${network:?Error: network is not set}"
: "${stat_data:?Error: stat_data is not set}"

IFS=":" read -r _ first_i <<< "${stat_data[0]}"
CTX="${cluster_name}"
NODE="${network}${first_i}"
INSTALLER_BASE="${image%:*}"

CUR_TALOS=$(talosctl version --short 2>/dev/null | grep -E 'Tag:' | awk '{print $2}' | tr -d 'v' | head -n1)
UP_TALOS=$(curl -s https://api.github.com/repos/siderolabs/talos/releases/latest | sed -nE 's/.*"tag_name": "v?([0-9.]+).*/\1/p' | head -n1)

CUR_K8S=$(kubectl get --raw /version 2>/dev/null | sed -nE 's/.*"gitVersion": "v?([0-9.]+).*/\1/p' | head -n1)
UP_K8S=$(curl -s https://api.github.com/repos/siderolabs/kubelet/releases/latest | sed -nE 's/.*"tag_name": "v?([0-9.]+).*/\1/p' | head -n1)

check_upgrade() {
    local name=$1; local cur=$2; local up=$3; local cmd=$4

    if [[ -z "${cur}" || -z "${up}" ]]; then echo "${name}: Could not determine version"; return; fi

    if [[ "${cur}" != "${up}" && "$(printf '%s\n%s' "${cur}" "${up}" | sort -V | tail -n1)" == "${up}" ]]; then
        echo "${name} upgrade available: v${cur} -> v${up}"
        echo "${cmd}"
    else
        echo "${name}: v${cur} (Up to date)"
    fi
}

check_upgrade "Talos" "${CUR_TALOS}" "${UP_TALOS}" \
  "talosctl upgrade -i ${INSTALLER_BASE}:v${UP_TALOS} --context ${CTX} --wait=false --drain=false"

check_upgrade "K8s" "${CUR_K8S}" "${UP_K8S}" \
  "talosctl upgrade-k8s --context ${CTX} --to v${UP_K8S} --nodes ${NODE}"
