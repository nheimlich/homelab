#!/usr/bin/env bash
set -euo pipefail

CTX="${CTX:-cluster-dev}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
k() { kubectl --context "${CTX}" "$@"; }

failures=0
pass() { printf '[PASS] %s\n' "$1"; }
fail() { printf '[FAIL] %s\n' "$1" >&2; failures=$((failures + 1)); }

if grep -q ' Ready ' <<< "$(k get node "${CTX}" --no-headers 2>/dev/null)"; then
  pass "node ${CTX} Ready"
else
  fail "node ${CTX} not Ready"
  exit 1
fi

for f in validatingpolicy-baseline.yaml validatingpolicy-audit.yaml; do
  if k apply --server-side --dry-run=server -f "${REPO_ROOT}/manifests/kyverno/overlays/homelab/resources/${f}" >/dev/null; then
    pass "policy schema ${f}"
  else
    fail "policy schema ${f}"
  fi
done

bad_out="$(k apply --dry-run=server -f - 2>&1 <<'EOF' || true
apiVersion: v1
kind: Pod
metadata:
  name: policy-test-bad
  namespace: default
spec:
  containers:
    - name: app
      image: nginx:latest
EOF
)"
if grep -q 'disallow-latest-tag' <<< "${bad_out}" \
  && grep -q 'require-resource-requests' <<< "${bad_out}" \
  && grep -q 'disallow-privilege-escalation' <<< "${bad_out}"; then
  pass "baseline policies denied non-compliant pod"
else
  fail "baseline policies did not deny non-compliant pod"
fi

if k apply --dry-run=server -f - >/dev/null 2>&1 <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: policy-test-good
  namespace: default
spec:
  containers:
    - name: app
      image: nginx:1.29.0
      resources:
        requests: {cpu: 10m, memory: 32Mi}
      securityContext:
        allowPrivilegeEscalation: false
EOF
then
  pass "baseline policies allowed compliant pod"
else
  fail "baseline policies rejected compliant pod"
fi

if yq -e '.stringData | keys | length > 0' "${REPO_ROOT}/manifests/perses-operator/overlays/homelab/resources/25-provisioning.yaml" >/dev/null 2>&1; then
  bad_dash=0
  while IFS= read -r key; do
    if ! yq -r ".stringData[\"${key}\"]" "${REPO_ROOT}/manifests/perses-operator/overlays/homelab/resources/25-provisioning.yaml" | yq -e '.' >/dev/null 2>&1; then
      fail "invalid YAML in perses provisioning key ${key}"
      bad_dash=1
    fi
  done < <(yq -r '.stringData | keys[]' "${REPO_ROOT}/manifests/perses-operator/overlays/homelab/resources/25-provisioning.yaml")
  [[ "${bad_dash}" -eq 0 ]] && pass "perses provisioning YAML keys valid"
else
  fail "perses provisioning secret missing stringData"
fi

if [[ $# -gt 0 ]]; then
  for app in "$@"; do
    ovl="${REPO_ROOT}/manifests/${app}/overlays/homelab"
    if [[ -d "${ovl}" ]] && kustomize build "${ovl}" >/dev/null; then
      pass "kustomize build ${app}"
    else
      fail "kustomize build ${app}"
    fi
  done
else
  for ovl in "${REPO_ROOT}"/manifests/*/overlays/homelab; do
    app="$(basename "$(dirname "$(dirname "${ovl}")")")"
    if kustomize build "${ovl}" >/dev/null 2>&1; then
      pass "kustomize build ${app}"
    else
      fail "kustomize build ${app}"
    fi
  done
fi

[[ "${failures}" -eq 0 ]] || { printf 'local-test failed (%d)\n' "${failures}" >&2; exit 1; }
printf 'local-test passed!\n'
