#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"

pids=()
for entry in "${stat_data[@]}"; do
  ip="${network}${entry#*:}"
  talosctl shutdown -n "${ip}" -e "${ip}" --context "${cluster_name}" --wait=false --force &
  pids+=("$!")
done

failures=0
for pid in "${pids[@]}"; do
  if ! wait "${pid}"; then
    failures=$((failures + 1))
  fi
done
if [[ "${failures}" -gt 0 ]]; then
  echo "Shutdown finished with ${failures} failure(s)." >&2
  exit 1
fi
