#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"

if [[ "${FORCE:-0}" != "1" ]]; then
  read -r -p "This will RESET ${#stat_data[@]} Talos node(s) in ${cluster_name} (WIPE_DATA=${WIPE_DATA:-0}). Type 'reset' to continue: " confirm
  if [[ "${confirm}" != "reset" ]]; then
    echo "Aborted."
    exit 1
  fi
fi

failures=0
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
  if ! talosctl reset "${reset_args[@]}"; then
    echo "Error: failed to reset ${n} (${network}${i})" >&2
    failures=$((failures + 1))
  fi
done
if [[ "${failures}" -gt 0 ]]; then
  echo "Reset finished with ${failures} failure(s)." >&2
  exit 1
fi
