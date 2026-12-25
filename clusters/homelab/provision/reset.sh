#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
for pair in "${stat_data[@]}"; do
  IFS=":" read -r n i <<< "${pair}"
  echo "Resetting node: ${n} (${network}${i})..."
  talosctl reset --graceful=false -n "${network}${i}" -e "${network}${i}" \
    --wait=false --system-labels-to-wipe STATE --system-labels-to-wipe EPHEMERAL --reboot=true
done
