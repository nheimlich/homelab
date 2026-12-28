#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
for pair in "${stat_data[@]}"; do
  IFS=":" read -r n i <<< "${pair}"
  if [[ "${WIPE_DATA:-0}" == "1" ]]; then
    echo "Wiping data disk ${data_disk} on ${n} (${network}${i})..."
    talosctl wipe disk "${data_disk##*/}" -n "${network}${i}" -e "${network}${i}" || true
  fi
  echo "Resetting node: ${n} (${network}${i})..."
  talosctl reset --graceful=false -n "${network}${i}" -e "${network}${i}" \
    --wait=false --system-labels-to-wipe STATE --system-labels-to-wipe EPHEMERAL --reboot=true
done
