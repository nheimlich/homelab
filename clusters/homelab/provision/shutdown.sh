#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"

for entry in "${stat_data[@]}"; do
  ip="${network}${entry#*:}"
  talosctl shutdown -n "${ip}" -e "${ip}" --context "${cluster_name}" --wait=false --force &
done
wait
