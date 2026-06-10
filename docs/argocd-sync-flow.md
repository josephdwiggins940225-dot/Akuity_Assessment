# Argo CD Sync Flow - End to End

What actually happens when a commit lands in git and Argo CD auto-syncs it to the cluster.

---

## Components and what they do

| Component | What it actually does |
|---|---|
| git server | Source of truth. Just stores YAML/Helm/Kustomize - doesn't know Argo CD exists |
| argocd-server | Handles the UI, API, and webhooks. NOT in the critical sync path |
| application-controller | The actual reconciliation engine - diffs desired vs live and applies changes |
| repo-server | Stateless service that clones repos and renders templates. Does the heavy lifting |
| kube-api-server | Receives the final apply calls, enforces admission, writes to etcd |

Worth noting: argocd-server is often confused with being the thing that does syncs. It doesn't. The application-controller does. argocd-server just proxies commands from users/webhooks to the controller.

---

## The flow when you push a commit

```
git push
    |
    v
Git Server (GitHub etc)
    |
    |-- webhook POST /api/webhook --> argocd-server
    |                                      |
    |                                      | marks the relevant Application
    |                                      | for immediate refresh
    |                                      v
    |                             application-controller
    |                             (also polls every 3 min without webhook)
    |                                      |
    |                    1. reads live state from kube-api-server
    |                       (list/watch on resources it manages)
    |                                      |
    |                    2. asks repo-server: render manifests for
    |                       this repo + path + revision
    |                                      |
    |                                 repo-server
    |                                      |
    |                          git fetch (uses cache if same revision)
    |                                      |
    |                          detects tool type and renders:
    |                          - Helm -> helm template
    |                          - Kustomize -> kustomize build
    |                          - plain YAML -> reads directly
    |                                      |
    |                          returns rendered manifest list
    |                                      |
    |                             application-controller
    |                                      |
    |                    3. 3-way diff:
    |                       desired (git) vs live (k8s) vs last-applied
    |                                      |
    |                    4. OutOfSync + autoSync enabled -> sync
    |                                      |
    |                    5. kubectl apply to kube-api-server
    |                       (server-side apply by default)
    |                       -> admission webhooks run
    |                       -> written to etcd
    |                       -> kubelet picks up pod changes
    |                                      |
    |                    6. controller watches resource health
    |                                      |
    |                    7. Synced + Healthy
```

---

## A few things worth calling out

**Webhook vs polling** - Without a webhook configured, the application-controller polls every 3 minutes (`--app-resync-period`). Webhooks make it near-instant. The webhook hits argocd-server which signals the controller to refresh that specific app rather than waiting.

**repo-server caching** - repo-server caches rendered manifests keyed by repo URL + commit SHA. If two Applications point to the same repo and revision, the second one gets the cached result. This is why repo-server can become a bottleneck at scale - lots of cache misses on busy repos.

**3-way diff** - The diff isn't just "desired vs live". It also compares against the last-applied state stored as an annotation (`kubectl.kubernetes.io/last-applied-configuration`). This is how Argo CD distinguishes between "this field was removed from git" vs "this field was added externally" (self-heal behaviour).

**Health checks** - After applying, the controller evaluates health using built-in checks per resource type (Deployment checks ready replicas, etc.) plus any custom Lua health checks defined in argocd-cm. It won't mark an app Healthy until all resources pass.

---

## How OCI repositories fit in

OCI (Open Container Initiative) lets you store Helm charts in a container registry instead of a git repo or HTTP chart repo.

```
helm push mychart.tgz oci://registry.example.com/charts
    |
    v
OCI Registry (ECR, GHCR, Harbor, Docker Hub, etc)
    |
    | no webhook support - Argo CD polls for new digest
    v
repo-server
    |
    | helm pull oci://registry.example.com/charts/mychart --version 1.2.3
    | authenticates using credentials from argocd-repo-server secret
    |
    | helm template ... (renders the chart)
    v
application-controller
    (identical diff + apply flow from here)
```

The main differences vs git:

- **No clone** - repo-server uses the Helm OCI client to pull a tarball from the registry, not git
- **No webhooks** - OCI registries don't support push notifications to Argo CD. You're stuck with polling
- **Immutability via digest** - Using `sha256:abc123` instead of a version tag gives you true immutability since tags are mutable. Pinning to digest is safer for production
- **Auth** - Credentials stored as a Kubernetes Secret in argocd namespace, with the label `argocd.argoproj.io/secret-type: repository`

Multi-source is useful here: you can point one source at the OCI chart and a second source at your git repo for the values file. This lets you version the chart and values separately.

OCI credential secret example:
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: my-oci-registry
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: helm
  url: oci://registry.example.com/charts
  enableOCI: "true"
  username: myuser
  password: mytoken
```

---

## Sync waves

When a sync runs, resources get applied in wave order (lowest number first). Within each wave the controller waits for all resources to report Healthy before moving to the next wave.

Order of operations in a sync:
1. PreSync hooks (jobs with `argocd.argoproj.io/hook: PreSync`)
2. Wave resources, lowest to highest (so `-10` before `-5` before `0`)
3. PostSync hooks
4. SyncFail hooks (only if something went wrong)

That's why the app-of-apps has `sync-wave: "-10"` - if something is managing it as part of a larger sync, it comes up first.
