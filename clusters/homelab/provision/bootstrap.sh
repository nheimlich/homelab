#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
source "./dhcp_data.sh"
[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"
[[ -n "${TALOSCONFIG:-}" || ! -f "${HOME}/.talos/config.admin" ]] || export TALOSCONFIG="${HOME}/.talos/config.admin"
bootstrap() {
  printf "waiting for nodes to come online...\n"
  for pair in "${dhcp_data[@]}"; do
    IFS=":" read -r n i <<< "${pair}"
    nc -v -w 1 "${network}${i}" 50000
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
    until ping -c 3 -W 1 "${network}${i}"; do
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
  until ping -c 3 -W 1 "${network}${lbvip}"; do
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
  local tmp_log
  tmp_log="$(mktemp)"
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
      rm -f "${tmp_log}"
      exit 1
    fi
    if (( SECONDS - wait_start >= max_wait )); then
      echo "Timed out waiting for bootstrap-install job after ${max_wait}s." >&2
      rm -f "${tmp_log}"
      exit 1
    fi
    sleep 3
  done
  rm -f "${tmp_log}"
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
  until kubectl wait --for condition=established crd/gateways.gateway.networking.k8s.io --timeout=15m 2>/dev/null; do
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
  until kubectl -n zot rollout status deploy/zot --timeout=5m >/dev/null 2>&1; do sleep 5; done
  cosign_pub="$(yq -r '.spec.attestors[0].cosign.key.data' "$(dirname "$0")/../../../manifests/kyverno/overlays/homelab/resources/imagevalidatingpolicy-zot.yaml")"
  until printf '%s' "${cosign_pub}" | curl -sf --max-time 10 -X POST -H 'Content-Type: text/plain' --data-binary @- "https://zot${suffix}/v2/_zot/ext/cosign" >/dev/null; do
    echo "Retrying zot cosign key upload..."
    sleep 5
  done
  kubectl -n zot rollout restart deploy/zot
  kubectl -n zot rollout status deploy/zot --timeout=120s
  echo "Triggering initial portal build..."
  until kubectl -n tekton-pipelines get cronjob portal-poller >/dev/null 2>&1; do sleep 5; done
  kubectl -n tekton-pipelines create job --from=cronjob/portal-poller portal-poller-bootstrap --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n tekton-pipelines wait --for=condition=complete job/portal-poller-bootstrap --timeout=2m
  echo "Refreshing ArgoCD applications to clear initial CRD diff cache..."
  kubectl -n argocd annotate applications.argoproj.io --all argocd.argoproj.io/refresh=hard --overwrite >/dev/null || true
}
bootstrap
