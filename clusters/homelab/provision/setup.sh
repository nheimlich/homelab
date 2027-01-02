#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
OUTPUT_FILE="dhcp_data.sh"

dhcp_setup() {
  local macs_json exclude_re open_ips arp_table
  local -a excluded=("${lbvip}$")
  for pair in "${stat_data[@]}"; do
    excluded+=("${pair#*:}$")
  done
  exclude_re="$(IFS='|'; echo "${excluded[*]}")"

  echo "Scanning for maintenance-mode nodes on port 50000..."
  open_ips="$(nmap -T4 -Pn -p 50000 --open "${network}2-254" 2>/dev/null | awk '/Nmap scan report for/ {print $NF}' | tr -d '()' || true)"
  arp_table="$(arp -an)"

  macs_json="$(gcloud secrets versions access latest --secret="talos-macaddr" --project="${gcp_project_id}")"
  : > "${OUTPUT_FILE}"

  for i in "${!dhcp_data[@]}"; do
    IFS=":" read -r name _ <<< "${dhcp_data[${i}]}"
    # macOS `arp -an` strips leading zeros from hex octets (e.g. 0a -> a).
    mac_re="$(jq -r --arg n "${name}" '.[$n] // empty' <<< "${macs_json}" | tr '[:upper:]' '[:lower:]' | cut -d ':' -f 4,5,6 | sed -E 's/(^|:)0([0-9a-f])/\10?\2/g')"
    if [[ -n ${mac_re} ]]; then
      ip="$(printf '%s\n' "${arp_table}" | grep -E "(^|[[:space:]])${mac_re}([[:space:]]|$)" | awk '{print $2}' | sed 's/[()]//g' | grep -Eo '[0-9]{1,3}$' | grep -Ev "${exclude_re}" | head -n1 || true)"
      if [[ -z ${ip} ]] || ! grep -qx "${network}${ip}" <<< "${open_ips}"; then
        echo "IP not found for ${name}"
        ip=""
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
