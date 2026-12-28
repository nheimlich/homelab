#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/config.sh"

TALOS_DIR="${HOME}/.talos"
ADMIN_CFG="${TALOS_DIR}/config.admin"
DEFAULT_CFG="${TALOS_DIR}/config"
TMP_CFG="$(mktemp "${TALOS_DIR}/.config.reader.XXXXXX")"
trap 'rm -f "${TMP_CFG}"' EXIT

umask 077
mkdir -p "${TALOS_DIR}"

if [[ -f "${DEFAULT_CFG}" && ! -f "${ADMIN_CFG}" ]]; then
  cp "${DEFAULT_CFG}" "${ADMIN_CFG}"
  chmod 600 "${ADMIN_CFG}"
  echo "Backed up existing admin talosconfig to ${ADMIN_CFG}"
fi

[[ -f "${ADMIN_CFG}" ]] || {
  echo "Error: admin talosconfig not found at ${ADMIN_CFG}" >&2
  exit 1
}

endpoints=()
for pair in "${stat_data[@]}"; do
  endpoints+=("${network}${pair#*:}")
done

rm -f "${TMP_CFG}"
talosctl config new "${TMP_CFG}" \
  --talosconfig "${ADMIN_CFG}" \
  --context "${cluster_name}" \
  --nodes "${endpoints[0]}" \
  --roles os:reader \
  --crt-ttl 8760h
talosctl config endpoint "${endpoints[@]}" --talosconfig "${TMP_CFG}"
talosctl config node "${endpoints[@]}" --talosconfig "${TMP_CFG}"
chmod 600 "${TMP_CFG}"
mv "${TMP_CFG}" "${DEFAULT_CFG}"

echo "Installed read-only (os:reader) talosconfig at ${DEFAULT_CFG}"
echo "Elevate when needed with: talosctl --talosconfig ${ADMIN_CFG} <cmd>"
