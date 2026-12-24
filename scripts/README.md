## Scripts

### Layout
```text
scripts/
  ├── common.sh              # Tool checks and cleanup helpers (used by Makefile)
  ├── generate-manifests     # Wrapper for the Go manifest generator
  ├── gen-oidc-jwk           # Wrapper for OIDC JWKS generation from Talos secrets
  ├── gen-cluster-scoped.sh  # Regenerate clusters/cluster-scoped.yaml from live API
  ├── helm-val.sh            # Inspect upstream Helm values (interactive via fzf)
  ├── sync-patch.sh          # Enable/disable ArgoCD automated sync for an app
  └── tool/                  # Go manifest generator & OIDC JWK utility

clusters/homelab/provision/
  ├── config.sh              # Cluster configuration variables (single source of truth)
  ├── setup.sh               # Dynamic DHCP host lookup via GSM MAC addresses
  ├── generate.sh            # Talos machine config generation + JWKS drift guard
  ├── bootstrap.sh           # Cluster bootstrap & post-install orchestration
  ├── reset.sh               # Reset and wipe Talos nodes
  └── upgrade.sh             # Check available Talos & K8s upgrades
```
