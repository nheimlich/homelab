## Personal Kubernetes Cluster Repository

**Directory Structure:**
```sh
├── clusters/
│   ├── cluster-scoped.yaml       # Cluster-scoped K8s kinds (for namespace injection)
│   ├── default_app_config.yaml   # App source definitions (URL / Helm repos)
│   ├── local/                    # Local macOS apple/container dev cluster (up.sh, test.sh)
│   └── homelab/
│       ├── app_config.yaml       # Install list + version pins (single source of truth)
│       ├── applications.yaml     # ArgoCD ApplicationSet
│       └── provision/            # Talos bootstrap & lifecycle scripts
├── manifests/
│   └── {app_name}/
│       ├── values/
│       │   ├── default.yaml      # Helm values (optional {env}.yaml override)
│       ├── components/
│       │   └── {version}/        # Pre-rendered manifests (uniform for URL & Helm)
│       ├── overlays/
│       │   └── {env}/
│       │       ├── kustomization.yaml  # Generated, points to components
│       │       ├── patches/            # Environment-specific patches
│       │       └── resources/          # Additional overlay resources
│       ├── patches/              # Shared patches
│       └── resources/            # Shared non-versioned resources
├── scripts/
│   ├── generate-manifests        # Wrapper for the Go tool
│   └── tool/                     # Manifest generator & OIDC JWK utility (Go)
├── tofu/                         # OpenTofu (GCP + GitHub)
└── Makefile
```

See [docs/wif.md](docs/wif.md) for GCP Workload Identity setup and [docs/runbook.md](docs/runbook.md) for access, break-glass, rotation, and recovery.

**Cluster:** 3× Lenovo M75q Gen 2 (`sol`/`clu`/`ion`, `10.0.0.111–113`, VIP `10.0.0.115`), Talos `v1.14.9` / K8s `v1.37.4`, Cilium `1.20.6` (`10.0.0.150–200`, Gateway `10.0.0.153`), local-path + Garage S3, Pocket ID OIDC PKCE (passkey `kubectl` read-only by default), ESO (GCP WIF), SPIRE/ghostunnel mTLS on VictoriaMetrics/Logs, internal-only via Tailscale.

**Lifecycle:** `make rebuild` | `make smoke-test` | `make shutdown` | `make upgrade` | `make kubescape` | `./clusters/local/up.sh` (macOS `apple/container` dev cluster).

**Manifest Generation:**
```sh
./scripts/generate-manifests --env homelab --app cilium
./scripts/generate-manifests --all                           # All apps across all envs
./scripts/generate-manifests --env homelab -u                # Update versions to latest
./scripts/generate-manifests --check --env homelab           # Version check only
./scripts/generate-manifests --env homelab --app cilium -f   # Force regenerate
./scripts/generate-manifests --app cilium --diff             # Diff last two versions
./scripts/generate-manifests --sync [--app cilium]           # Rebuild overlay kustomizations
./scripts/generate-manifests -l                              # List available apps
```

Generated components are committed to git for GitOps simplicity — ArgoCD scans `manifests/*/overlays/{env}/` and applies them via Kustomize.

**Creating a New App:**
1. Add source definition to `clusters/default_app_config.yaml`
2. Add to `install_list` + set version in `clusters/homelab/app_config.yaml`
3. Create Helm values at `manifests/{app}/values/default.yaml` (if needed)
4. Run `./scripts/generate-manifests --env homelab --app {app} -f`
