## Scripts

```text
scripts/
  ├── common.sh              # Tool checks and cleanup helpers (used by Makefile)
  ├── generate-manifests     # Wrapper for the Go manifest generator
  ├── gen-oidc-jwk           # Wrapper for OIDC JWKS generation from Talos secrets
  ├── gen-cluster-scoped.sh  # Regenerate clusters/cluster-scoped.yaml from live API
  ├── helm-val.sh            # Inspect upstream Helm values (optional fzf picker)
  ├── pki-ceremony.sh        # Offline ECDSA P-384 CA, intermediate, leaf, CRL, verify
  ├── rotate.sh              # Expiry status & manual/annual rotation helper
  ├── sync-patch.sh          # Enable/disable ArgoCD automated sync for an app
  └── tool/                  # Go manifest generator & OIDC JWK utility

clusters/local/
  ├── build-portal.sh        # Build apps/portal locally and load into cluster-dev
  ├── up.sh                  # Bootstrap local macOS apple/container dev cluster
  └── test.sh                # Validate policies, Perses YAML, and Kustomize overlays

clusters/homelab/provision/
  ├── config.sh                    # Cluster configuration variables (single source of truth)
  ├── setup.sh                     # Dynamic DHCP host lookup via GSM MAC addresses
  ├── generate.sh                  # Talos machine config generation + JWKS drift guard
  ├── bootstrap.sh                 # Cluster bootstrap & post-install orchestration
  ├── garage-bootstrap.sh          # Garage layout initialization
  ├── pocket-id-state.sh           # Backup/restore Pocket ID state (ENCRYPTION_KEY in GCP)
  ├── setup-oidc-kubeconfig.sh     # Configure passkey-only read-only kubectl context
  ├── setup-readonly-talosconfig.sh # Mint 1y os:reader talosconfig (backs up config.admin)
  ├── rebuild.sh                   # End-to-end reset, setup, generate, bootstrap, smoke-test
  ├── reset.sh                     # Reset and wipe Talos nodes
  ├── shutdown.sh                  # Shutdown Talos nodes
  ├── smoke-test.sh                # Verify nodes, ArgoCD, WIF/ESO, Garage, and HTTPS endpoints
  └── upgrade.sh                   # Check available Talos & K8s upgrades
```
