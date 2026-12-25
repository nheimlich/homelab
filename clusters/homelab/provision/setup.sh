#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
OUTPUT_FILE="dhcp_data.sh"

dhcp_setup() {
  local macs_json exclude_re
  local -a excluded=("${lbvip}$")
  for pair in "${stat_data[@]}"; do
    excluded+=("${pair#*:}$")
  done
  exclude_re="$(IFS='|'; echo "${excluded[*]}")"

  echo "Updating ARP cache (requires sudo)..."
  sudo arp -a -d > /dev/null
  sudo nmap -T4 -sP -n "${network}2-100" > /dev/null

  macs_json="$(gcloud secrets versions access latest --secret="talos-macaddr" --project="${gcp_project_id}")"
  : > "${OUTPUT_FILE}"

  for i in "${!dhcp_data[@]}"; do
    IFS=":" read -r name _ <<< "${dhcp_data[${i}]}"
    mac_addr="$(jq -r --arg n "${name}" '.[$n] // empty' <<< "${macs_json}" | tr '[:upper:]' '[:lower:]' | cut -d ':' -f 4,5,6)"
    if [[ -n ${mac_addr} ]]; then
      ip="$(arp -an | grep -E "${mac_addr}" | awk '{print $2}' | sed 's/[()]//g' | grep -Eo '[0-9]{1,3}$' | grep -Ev "${exclude_re}" || true)"
      if [[ -z ${ip} ]]; then
        echo "IP not found for ${name}"
      fi
      dhcp_data[i]="${name}:${ip:-<not found>}"
    fi
    echo "dhcp_data[${i}]=\"${dhcp_data[${i}]}\"" >> "${OUTPUT_FILE}"
  done
  echo "Updated DHCP Data:"
  printf "%s\n" "${dhcp_data[@]}"
  echo "Updated DHCP Data saved to ${OUTPUT_FILE}"
}
dhcp_setup
