#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
source "./dhcp_data.sh"
[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"
bootstrap() {
  local ping_wait=1
  if [[ "$(uname -s)" == "Darwin" ]]; then
    ping_wait=1000
  fi

  printf "waiting for nodes to come online...\n"
  for pair in "${dhcp_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    until nc -z -w 2 "${network}${i}" 50000 2>/dev/null; do
      echo "Waiting for ${n} (${network}${i}:50000)..."
      sleep 5
    done
  done
  for pair in "${dhcp_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    echo "Applying config to ${n} (${network}${i})..."
    until talosctl apply-config --insecure -n "${network}${i}" --file "configs/${n}.yaml"; do
      echo "Retrying..."
      sleep 5
    done
  done
  printf "waiting for nodes to come online...\n"
  sleep 20
  for pair in "${stat_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    until ping -c 3 -W "${ping_wait}" "${network}${i}"; do
      echo "Retrying..."
      sleep 5
    done
  done
  for pair in "${stat_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    printf "validating certificate issued for %s\n" "${n}"
    until grep -q "Subject: CN=${n}" <<< "$(openssl s_client -connect "${network}${i}:50000" -showcerts < /dev/null 2> /dev/null | openssl x509 -noout -text 2>/dev/null || true)"; do
      echo "Retrying..."
      sleep 5
    done
  done

  IFS=":" read -r first_n first_i <<< "${stat_data[0]}"
  echo "Bootstrapping Talos on ${first_n} (${network}${first_i})..."
  until talosctl bootstrap -n "${network}${first_i}" -e "${network}${first_i}"; do
    echo "Retrying..."
    sleep 5
  done
  until ping -c 3 -W "${ping_wait}" "${network}${lbvip}"; do
    echo "Retrying..."
    sleep 5
  done
  echo "Bootstrapping complete!"
  echo ""
  echo "Waiting for manifest bootstrap job to start..."
  until kubectl --request-timeout=5s -n kube-system get job bootstrap-install >/dev/null 2>&1; do
    sleep 5
  done

  node_ip_for_name() {
    local target="$1" pair n i
    for pair in "${stat_data[@]}"; do
      IFS=":" read -r n i <<< "${pair}"
      if [[ "${n}" == "${target}" ]]; then
        printf '%s%s' "${network}" "${i}"
        return 0
      fi
    done
    return 1
  }

  echo "Streaming /var/log/bootstrap/bootstrap-install.log..."
  local last_node="" last_lines=0 wait_start="${SECONDS}" max_wait=900
  tmp_log="$(mktemp)"
  trap 'rm -f "${tmp_log:-}"' EXIT
  while true; do
    local pod_node="" pod_ip=""
    pod_node="$(kubectl --request-timeout=5s -n kube-system get pod -l job-name=bootstrap-install --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].spec.nodeName}' 2>/dev/null || true)"
    if [[ -n "${pod_node}" ]]; then
      pod_ip="$(node_ip_for_name "${pod_node}" || true)"
      if [[ "${pod_node}" != "${last_node}" && -n "${pod_ip}" ]]; then
        last_node="${pod_node}"
        last_lines=0
        echo "--- bootstrap-install running on ${pod_node} (${pod_ip}) ---"
      fi
    fi

    if [[ -n "${pod_ip}" ]]; then
      if talosctl -n "${pod_ip}" -e "${pod_ip}" read /var/log/bootstrap/bootstrap-install.log > "${tmp_log}" 2>/dev/null; then
        local total_lines
        total_lines="$(wc -l < "${tmp_log}" | tr -d ' ')"
        if [[ "${total_lines}" -gt "${last_lines}" ]]; then
          tail -n +"$(( last_lines + 1 ))" "${tmp_log}"
          last_lines="${total_lines}"
        fi
      fi
    fi

    local succeeded failed
    succeeded="$(kubectl --request-timeout=5s -n kube-system get job bootstrap-install -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"
    failed="$(kubectl --request-timeout=5s -n kube-system get job bootstrap-install -o jsonpath='{.status.failed}' 2>/dev/null || true)"
    if [[ "${succeeded:-0}" -ge 1 ]]; then
      break
    fi
    if [[ "${failed:-0}" -gt 0 ]]; then
      echo "bootstrap-install job failed (failed=${failed})."
      exit 1
    fi
    if (( SECONDS - wait_start >= max_wait )); then
      echo "Timed out waiting for bootstrap-install job after ${max_wait}s." >&2
      exit 1
    fi
    sleep 3
  done
  rm -f "${tmp_log}"
  tmp_log=""
  trap - EXIT
  echo "Bootstrap Job Completed"
  echo ""
  for pair in "${stat_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    printf "Removing KubeInlineManifestConfig\n"
    until talosctl patch mc -n "${network}${i}" -e "${network}${i}" --patch "apiVersion: v1alpha1
kind: KubeInlineManifestConfig
name: cluster-bootstrap
\$patch: delete"; do
      echo "Retrying..."
      sleep 5
    done
  done
  echo "Waiting for Gateway API CRDs to be applied by ArgoCD..."
  local gw_start="${SECONDS}" gw_max=900
  until kubectl wait --for condition=established crd/gateways.gateway.networking.k8s.io --timeout=30s 2>/dev/null; do
    if (( SECONDS - gw_start >= gw_max )); then
      echo "Error: timed out waiting for Gateway API CRDs after ${gw_max}s." >&2
      exit 1
    fi
    echo "Retrying..."
    sleep 10
  done
  echo "Restarting Cilium to pick up Gateway API CRDs..."
  kubectl -n kube-system rollout restart deploy/cilium-operator
  kubectl -n kube-system rollout status deploy/cilium-operator --timeout=5m
  kubectl -n kube-system rollout restart daemonset/cilium
  kubectl -n kube-system rollout status daemonset/cilium --timeout=5m
  "$(dirname "$0")/pocket-id-state.sh" restore
  "$(dirname "$0")/garage-bootstrap.sh"
  echo "Uploading cosign public key to zot..."
  local zot_start="${SECONDS}" zot_max=600
  until kubectl -n zot rollout status deploy/zot --timeout=30s >/dev/null 2>&1; do
    if (( SECONDS - zot_start >= zot_max )); then
      echo "Error: timed out waiting for zot rollout after ${zot_max}s." >&2
      exit 1
    fi
    sleep 5
  done
  cosign_pub="$(yq -r '.spec.attestors[0].cosign.key.data' "$(dirname "$0")/../../../manifests/kyverno/overlays/homelab/resources/imagevalidatingpolicy-zot.yaml")"
  local upload_start="${SECONDS}" upload_max=300
  until zot_token="$(kubectl -n zot create token zot-admin --audience "https://zot${suffix}" --duration 10m 2>/dev/null)" && \
    printf '%s' "${cosign_pub}" | curl -sf --max-time 10 -X POST \
      -H "Authorization: Bearer ${zot_token}" \
      -H 'Content-Type: text/plain' \
      --data-binary @- "https://zot${suffix}/v2/_zot/ext/cosign" >/dev/null; do
    if (( SECONDS - upload_start >= upload_max )); then
      echo "Error: timed out uploading cosign public key to zot after ${upload_max}s." >&2
      exit 1
    fi
    echo "Retrying zot cosign key upload..."
    sleep 5
  done
  kubectl -n zot rollout restart deploy/zot
  kubectl -n zot rollout status deploy/zot --timeout=120s
  echo "Triggering initial portal build..."
  local poller_start="${SECONDS}" poller_max=300
  until kubectl -n tekton-pipelines get cronjob portal-poller >/dev/null 2>&1; do
    if (( SECONDS - poller_start >= poller_max )); then
      echo "Error: timed out waiting for cronjob/portal-poller after ${poller_max}s." >&2
      exit 1
    fi
    sleep 5
  done
  kubectl -n tekton-pipelines delete job portal-poller-bootstrap --ignore-not-found --wait=true >/dev/null
  kubectl -n tekton-pipelines create job --from=cronjob/portal-poller portal-poller-bootstrap
  if ! kubectl -n tekton-pipelines wait --for=condition=complete job/portal-poller-bootstrap --timeout=2m; then
    echo "Error: portal-poller-bootstrap failed; recent logs:" >&2
    kubectl -n tekton-pipelines logs job/portal-poller-bootstrap --tail=50 >&2 || true
    exit 1
  fi
  echo "Refreshing ArgoCD applications to clear initial CRD diff cache..."
  kubectl -n argocd annotate applications.argoproj.io --all argocd.argoproj.io/refresh=hard --overwrite >/dev/null || true
}
bootstrap
