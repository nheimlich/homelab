#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
source "./dhcp_data.sh"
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
  echo "Waiting for manifest bootstrap job to complete (~3 mins wait...)"
  sleep 180
  until kubectl -n kube-system wait --for condition=complete job/bootstrap-install --timeout=10m; do
    failed_count="$(kubectl -n kube-system get job bootstrap-install -o jsonpath='{.status.failed}' 2>/dev/null || true)"
    if [[ "${failed_count:-0}" != "0" ]]; then
      echo "bootstrap-install job failed; node logs:"
      for pair in "${stat_data[@]}"; do
        IFS=":" read -r n i <<< "${pair}"
        tmp_log="$(mktemp)"
        if talosctl -n "${network}${i}" -e "${network}${i}" read /var/log/bootstrap/bootstrap-install.log > "${tmp_log}" 2>/dev/null; then
          echo "--- ${n} ---"
          cat "${tmp_log}"
        fi
        rm -f "${tmp_log}"
      done
      exit 1
    fi
    echo "Retrying..."
    sleep 10
  done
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
}
bootstrap
