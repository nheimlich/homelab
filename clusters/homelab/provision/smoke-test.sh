#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
[[ -n "${KUBECONFIG:-}" || ! -f "${HOME}/.kube/config.admin" ]] || export KUBECONFIG="${HOME}/.kube/config.admin"

k() { kubectl --request-timeout=10s "$@"; }

failures=0
pass() { printf '[PASS] %s\n' "$1"; }
fail() { printf '[FAIL] %s\n' "$1" >&2; failures=$((failures + 1)); }

echo "=== Nodes ==="
expected_nodes="${#stat_data[@]}"
ready_nodes=$(k get nodes --no-headers 2>/dev/null | awk '$2=="Ready" {c++} END {print c+0}')
if [[ "${ready_nodes}" -ge "${expected_nodes}" ]]; then
  pass "${ready_nodes}/${expected_nodes} nodes Ready"
else
  fail "${ready_nodes}/${expected_nodes} nodes Ready"
fi

echo "=== ArgoCD ==="
out_of_sync=$(k -n argocd get applications.argoproj.io -o jsonpath='{range .items[?(@.status.sync.status!="Synced")]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
degraded=$(k -n argocd get applications.argoproj.io -o jsonpath='{range .items[?(@.status.health.status=="Degraded")]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
if [[ -z "${out_of_sync}" && -z "${degraded}" ]]; then
  pass "All ArgoCD Applications Synced and non-Degraded"
else
  [[ -n "${out_of_sync}" ]] && fail "Out-of-sync ArgoCD Applications: $(echo "${out_of_sync}" | tr '\n' ' ')"
  [[ -n "${degraded}" ]] && fail "Degraded ArgoCD Applications: $(echo "${degraded}" | tr '\n' ' ')"
fi

echo "=== External Secrets / WIF ==="
css_ready=$(k get clustersecretstore gcp -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
if [[ "${css_ready}" == "True" ]]; then
  pass "ClusterSecretStore/gcp is Ready"
else
  fail "ClusterSecretStore/gcp Ready=${css_ready:-missing}"
fi

unsynced_es=$(k get externalsecrets -A -o jsonpath='{range .items[?(@.status.conditions[0].reason!="SecretSynced")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
if [[ -z "${unsynced_es}" ]]; then
  pass "All ExternalSecrets SecretSynced"
else
  fail "Unsynced ExternalSecrets: $(echo "${unsynced_es}" | tr '\n' ' ')"
fi

echo "=== Storage ==="
default_sc=$(k get sc local-path -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' 2>/dev/null || true)
if [[ "${default_sc}" == "true" ]]; then
  pass "StorageClass/local-path is default"
else
  fail "StorageClass/local-path default=${default_sc:-missing}"
fi
garage_ready=$(k -n garage get sts garage -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
if [[ "${garage_ready:-0}" -eq 3 ]]; then
  pass "Garage 3/3 Ready"
else
  fail "Garage Ready=${garage_ready:-0}/3"
fi
bsl_phase=$(k -n velero get bsl default -o jsonpath='{.status.phase}' 2>/dev/null || true)
if [[ "${bsl_phase}" == "Available" ]]; then
  pass "Velero BSL Available"
else
  fail "Velero BSL=${bsl_phase:-missing}"
fi

echo "=== HTTPS Endpoints ==="
for host in "cd${suffix}" "hubble${suffix}" "monitoring${suffix}" "id${suffix}" "portal${suffix}" "zot${suffix}"; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "https://${host}" || true)
  if [[ "${code}" =~ ^(200|301|302|307|308|401|403)$ ]]; then
    pass "https://${host} responded HTTP ${code}"
  else
    fail "https://${host} responded HTTP ${code:-err}"
  fi
done

if [[ "${failures}" -gt 0 ]]; then
  echo "Smoke test finished with ${failures} failure(s)." >&2
  exit 1
fi
echo "Smoke test passed!"
