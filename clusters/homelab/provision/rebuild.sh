#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/config.sh"
if [[ -f ${CONFIG_FILE} ]]; then
  source "${CONFIG_FILE}"
else
  echo "Error: Missing ${CONFIG_FILE}" >&2
  exit 1
fi

: "${stat_data:?Error: stat_data is not set}"
: "${network:?Error: network is not set}"
: "${cluster_name:?Error: cluster_name is not set}"

if [[ "${FORCE:-0}" != "1" ]]; then
  read -r -p "This will WIPE and REBUILD cluster ${cluster_name} (${#stat_data[@]} nodes). Type 'rebuild' to continue: " confirm
  if [[ "${confirm}" != "rebuild" ]]; then
    echo "Aborted."
    exit 1
  fi
fi

echo "[1/6] Checking required tools..."
./scripts/common.sh check

echo "[2/6] Cleaning local generated files..."
./scripts/common.sh clean

echo "[3/6] Resetting Talos nodes..."
"${SCRIPT_DIR}/reset.sh"

echo "[4/6] Waiting for nodes to reboot into maintenance mode (port 50000)..."
sleep 20
rm -f dhcp_data.sh
for attempt in $(seq 1 30); do
  "${SCRIPT_DIR}/setup.sh" || true
  if [[ -f dhcp_data.sh ]] && ! grep -q "<not found>" dhcp_data.sh; then
    source ./dhcp_data.sh
    all_up=1
    for pair in "${dhcp_data[@]}"; do
      IFS=":" read -r n i <<< "${pair}"
      if ! nc -z -w 2 "${network}${i}" 50000 2>/dev/null; then
        all_up=0
      fi
    done
    if [[ "${all_up}" -eq 1 ]]; then
      echo "All nodes reachable on port 50000."
      break
    fi
  fi
  rm -f dhcp_data.sh
  echo "Attempt ${attempt}/30: nodes not ready yet, retrying in 10s..."
  sleep 10
done

if [[ ! -f dhcp_data.sh ]]; then
  echo "Error: timed out waiting for nodes to enter maintenance mode." >&2
  exit 1
fi

echo "[5/6] Generating configs and bootstrapping cluster..."
"${SCRIPT_DIR}/generate.sh"
"${SCRIPT_DIR}/bootstrap.sh"

echo "[6/6] Running post-bootstrap smoke test..."
"${SCRIPT_DIR}/smoke-test.sh"

./scripts/common.sh clean
echo "Rebuild complete!"
