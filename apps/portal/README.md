# Cluster Portal

Ultra-minimal, zero-dependency Go web app that discovers Kubernetes `HTTPRoute` resources in real time and renders them as a dark-mode landing page with route health and Kyverno `PolicyReport` counts. Also serves `/api/routes` (JSON) and `/healthz`, and shows node/pod metadata and its SPIFFE ID in the footer.

## Security Model

- Runs as **non-root** (`65532:65532`) in a `FROM scratch` image (~8 MB, no shell, no OS packages).
- Complies with Kubernetes **`restricted`** Pod Security Standard (`readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`).
- **Secretless & read-only:** ServiceAccount bound to a minimal `ClusterRole` granting only `get` and `list` on `httproutes.gateway.networking.k8s.io`, `endpointslices.discovery.k8s.io`, and `policyreports.wgpolicyk8s.io`.

## Files

| File | Purpose |
| --- | --- |
| `main.go` | Pure Go stdlib HTTP server + K8s API client + embedded dark-mode HTML template |
| `go.mod` | Zero external dependencies |
| `Containerfile` | Multi-stage static build (`TARGETARCH=amd64` for homelab, `arm64` for `cluster-dev`) → `FROM scratch` |

## `HTTPRoute` Annotations

- `portal.nhlabs.org/title` — Friendly card title (defaults to `metadata.name`)
- `portal.nhlabs.org/hidden: "true"` — Exclude a route from the grid (used on redirects and the portal's own route)
- `portal.nhlabs.org/scheme` — Override `http` / `https` (otherwise inferred from `parentRefs[0].sectionName`)

## Local Build & Deploy (`apple/container`)

```sh
./clusters/local/build-portal.sh
```

## Homelab

Live at `https://portal.nhlabs.org` (manifests under `manifests/default-backend/resources/portal.yaml`, image hosted in `zot.nhlabs.org/portal`).

## Endpoints

- `/` — Dark-mode HTML portal
- `/api/routes` — JSON list of discovered routes
- `/healthz` — Readiness / liveness probe
