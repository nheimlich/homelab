#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/config.sh"
[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"

if [[ "${FORCE:-0}" != "1" ]]; then
  read -r -p "This will WIPE and REBUILD cluster ${cluster_name} (${#stat_data[@]} nodes). Type 'rebuild' to continue: " confirm
  if [[ "${confirm}" != "rebuild" ]]; then
    echo "Aborted."
    exit 1
  fi
fi

rebuild_start="${SECONDS}"
stage_start=0
stage_name=""
begin_stage() {
  stage_name="$1"
  stage_start="${SECONDS}"
  echo ""
  echo "${stage_name}"
}
end_stage() {
  local elapsed=$(( SECONDS - stage_start ))
  printf '  -> done in %dm%02ds\n' $(( elapsed / 60 )) $(( elapsed % 60 ))
}

begin_stage "[1/6] Checking required tools..."
./scripts/common.sh check
end_stage

begin_stage "[2/6] Cleaning local generated files..."
./scripts/common.sh clean

if [[ "${SKIP_BACKUP:-0}" == "1" ]]; then
  echo "SKIP_BACKUP=1 set; skipping Pocket ID backup."
else
  if ! kubectl --request-timeout=10s -n pocket-id get deploy pocket-id >/dev/null 2>&1; then
    echo "Error: cannot reach pocket-id deployment to back up state; aborting reset (set SKIP_BACKUP=1 to bypass)." >&2
    exit 1
  fi
  echo "Backing up Pocket ID state before reset..."
  "${SCRIPT_DIR}/pocket-id-state.sh" backup || {
    echo "Error: Pocket ID backup failed; aborting reset (set SKIP_BACKUP=1 to bypass)." >&2
    exit 1
  }
fi
end_stage

begin_stage "[3/6] Resetting Talos nodes (WIPE_DATA=${WIPE_DATA:-1})..."
FORCE=1 WIPE_DATA="${WIPE_DATA:-1}" "${SCRIPT_DIR}/reset.sh"
end_stage

begin_stage "[4/6] Waiting for nodes to reboot into maintenance mode (port 50000)..."
sleep 20
rm -f dhcp_data.sh
for attempt in $(seq 1 30); do
  "${SCRIPT_DIR}/setup.sh" || true
  if [[ -f dhcp_data.sh ]] && ! grep -Eq '<(not found|missing)>' dhcp_data.sh; then
    source ./dhcp_data.sh
    all_up=1
    for pair in "${dhcp_data[@]}"; do
      IFS=":" read -r _ i <<< "${pair}"
      if [[ ! "${i}" =~ ^[0-9]+$ ]] || ! nc -z -w 2 "${network}${i}" 50000 2>/dev/null; then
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
end_stage

begin_stage "[5/6] Generating configs and bootstrapping cluster..."
"${SCRIPT_DIR}/generate.sh"
"${SCRIPT_DIR}/bootstrap.sh"
end_stage

begin_stage "[6/6] Running post-bootstrap smoke test (with convergence retries)..."
smoke_ok=0
smoke_attempts="${SMOKE_ATTEMPTS:-20}"
for attempt in $(seq 1 "${smoke_attempts}"); do
  if "${SCRIPT_DIR}/smoke-test.sh"; then
    smoke_ok=1
    break
  fi
  if [[ "${attempt}" -lt "${smoke_attempts}" ]]; then
    echo "Smoke test attempt ${attempt}/${smoke_attempts} failed; waiting 15s for convergence..."
    sleep 15
  fi
done
if [[ "${smoke_ok}" -ne 1 ]]; then
  echo "Error: smoke test still failing after ${smoke_attempts} attempts." >&2
  exit 1
fi
end_stage

./scripts/common.sh clean
total_elapsed=$(( SECONDS - rebuild_start ))
printf 'Rebuild complete in %dm%02ds!\n' $(( total_elapsed / 60 )) $(( total_elapsed % 60 ))
