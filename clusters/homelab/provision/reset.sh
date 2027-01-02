#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"
for pair in "${stat_data[@]}"; do
  IFS=":" read -r n i <<< "${pair}"
  reset_args=(--graceful=false -n "${network}${i}" -e "${network}${i}"
    --wait=false --system-labels-to-wipe STATE --system-labels-to-wipe EPHEMERAL --reboot=true)
  if [[ "${WIPE_DATA:-0}" == "1" ]]; then
    echo "Resetting node ${n} (${network}${i}) and wiping ${data_disk}..."
    reset_args+=(--user-disks-to-wipe "${data_disk}")
  else
    echo "Resetting node: ${n} (${network}${i})..."
  fi
  talosctl reset "${reset_args[@]}"
done
