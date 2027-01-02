#!/usr/bin/env bash
set -euo pipefail

declare -a stat_data=("sol:111" "clu:112" "ion:113")
declare -a dhcp_data=("sol:<missing>" "clu:<missing>" "ion:<missing>")
suffix=".nhlabs.org"
network="10.0.0."
lbvip="115"
install_disk="/dev/nvme0n1"
data_disk="/dev/sda"
talos_version="v1.14.9"
talos_installer_repo="factory.talos.dev/metal-installer-secureboot"
talos_schematic_file="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/talos-schematic.yaml"
image="${talos_installer_repo}/f86bc77399ae727ce538870276018aa5409fed90df4ef055cc3c65f51e90a0c6:${talos_version}"

resolve_talos_image() {
  local id
  id="$(curl -fsS --max-time 10 -X POST https://factory.talos.dev/schematics \
    --data-binary "@${talos_schematic_file}" 2>/dev/null | jq -r '.id // empty' 2>/dev/null || true)"
  if [[ -n "${id}" ]]; then
    printf '%s/%s:%s\n' "${talos_installer_repo}" "${id}" "${talos_version}"
  else
    printf '%s\n' "${image}"
  fi
}
cluster_name="k8s.nhlabs.local"
kubernetes_version="v1.37.4"
gcp_project_id="homelab-a70a4db3c74cf8cd"
oidc_issuer="https://nhlabs.org/oidc"
kubectl_oidc_client_id="9e10002e-ef66-495a-a866-3a13d55a5cf6"
wif_audience="//iam.googleapis.com/projects/285407169922/locations/global/workloadIdentityPools/homelab/providers/k8s-oidc"

: "${stat_data:?Error: stat_data is not set}"
: "${network:?Error: network is not set}"
: "${install_disk:?Error: install_disk is not set}"
: "${data_disk:?Error: data_disk is not set}"
: "${image:?Error: image is not set}"
: "${lbvip:?Error: lbvip is not set}"
: "${cluster_name:?Error: cluster_name is not set}"
: "${kubernetes_version:?Error: kubernetes_version is not set}"
: "${suffix:?Error: suffix is not set}"
: "${dhcp_data:?Error: dhcp_data is not set}"
: "${gcp_project_id:?Error: gcp_project_id is not set}"
: "${oidc_issuer:?Error: oidc_issuer is not set}"
: "${wif_audience:?Error: wif_audience is not set}"

if [[ ${gcp_project_id} == *CHANGEME* ]]; then
  echo "Error: set gcp_project_id in config.sh (run: tofu output -raw gcp_project_id)" >&2
  exit 1
fi
