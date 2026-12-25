## Scripts

```text
scripts/
  ├── common.sh              # Tool checks and cleanup helpers (used by Makefile)
  ├── generate-manifests     # Wrapper for the Go manifest generator
  ├── gen-oidc-jwk           # Wrapper for OIDC JWKS generation from Talos secrets
  ├── gen-cluster-scoped.sh  # Regenerate clusters/cluster-scoped.yaml from live API
  ├── helm-val.sh            # Inspect upstream Helm values (optional fzf picker)
  ├── sync-patch.sh          # Enable/disable ArgoCD automated sync for an app
  └── tool/                  # Go manifest generator & OIDC JWK utility

clusters/local/
  ├── build-portal.sh        # Build apps/portal locally and load into cluster-dev
  ├── up.sh                  # Bootstrap local macOS apple/container dev cluster
  └── test.sh                # Validate policies, Perses YAML, and Kustomize overlays

clusters/homelab/provision/
  ├── config.sh              # Cluster configuration variables (single source of truth)
  ├── setup.sh               # Dynamic DHCP host lookup via GSM MAC addresses
  ├── generate.sh            # Talos machine config generation + JWKS drift guard
  ├── bootstrap.sh           # Cluster bootstrap & post-install orchestration
  ├── pocket-id-state.sh     # Backup/restore Pocket ID state & encryption key
  ├── rebuild.sh             # End-to-end reset, setup, generate, bootstrap, smoke-test
  ├── reset.sh               # Reset and wipe Talos nodes
  ├── shutdown.sh            # Shutdown Talos nodes
  ├── smoke-test.sh          # Verify nodes, ArgoCD, WIF/ESO, Ceph, and HTTPS endpoints
  └── upgrade.sh             # Check available Talos & K8s upgrades
```
