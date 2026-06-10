# argocd-gitops

My take-home setup for running Argo CD in a fully GitOps way - Argo CD manages its own install, Prometheus watches it, and Helm 3.7.2 replaces the bundled binary.

## How it works

The repo uses the App of Apps pattern. A root Application (`app-of-apps.yaml`) watches the `apps/` directory and creates child Applications for Argo CD itself and the Prometheus stack. From there everything is self-managing.

Sync wave ordering:
- `-10` on app-of-apps (the root)
- `-5` on the argocd self-management app
- `0` on prometheus

This ensures Argo CD is stable before Prometheus tries to come up.

## Prerequisites

- Kubernetes cluster (1.25+), tested on kind and k3d
- `kubectl` pointing at your cluster
- Outbound internet access from the cluster (to pull images and charts)

## Deploying

### 1. Clone and update the repo URL

There are three files with `REPLACE_ME` in them - swap that for your actual repo URL:

```bash
grep -r "REPLACE_ME" .
# update app-of-apps.yaml, apps/argocd.yaml, apps/prometheus.yaml
```

### 2. Bootstrap

```bash
export ARGOCD_REPO_URL="https://github.com/your-username/argocd-gitops"
chmod +x bootstrap.sh
./bootstrap.sh
```

This installs Argo CD once manually, waits for it to be ready, then hands it the app-of-apps. After that point all changes go through git.

### 3. Get into the UI

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d

kubectl port-forward svc/argocd-server -n argocd 8080:443
# https://localhost:8080
```

### 4. Grafana

```bash
kubectl port-forward svc/prometheus-stack-grafana -n monitoring 3000:80
# http://localhost:3000  admin / change-me-in-production
```

There are two Argo CD dashboards pre-loaded (gnet IDs 14584 and 19993).

## Repo layout

```
app-of-apps.yaml        # bootstrapped manually, sync-wave: -10
apps/
  argocd.yaml           # self-management app, sync-wave: -5
  prometheus.yaml       # kube-prometheus-stack, sync-wave: 0
argocd/
  kustomization.yaml    # builds on upstream install.yaml with patches
  repo-server-patch.yaml
  argocd-cm-patch.yaml
  servicemonitors.yaml
prometheus/
  values.yaml
  argocd-prometheusrule.yaml
docs/
  argocd-sync-flow.md   # Part 2 writeup
```

## Helm 3.7.2 replacement

Argo CD bundles its own Helm inside argocd-repo-server. To swap it out without a custom image, I'm using an init container that downloads 3.7.2 into an emptyDir and mounts it at `/usr/local/bin/helm` with a subPath, which shadows the bundled binary.

To verify after deploy:
```bash
kubectl exec -n argocd deploy/argocd-repo-server -- helm version --short
# v3.7.2+g...
```

## Assumptions

- Non-HA install (fine for this, would use `ha/install.yaml` in prod)
- Multi-source Applications require Argo CD >= 2.6 (used for the Prometheus chart + values split)
- ServiceMonitors need Prometheus Operator CRDs - these come with kube-prometheus-stack so the order matters (Prometheus deploys after argocd via sync waves)
- Grafana password should come from an external secret in a real setup

## Troubleshooting

**App stuck OutOfSync after sync**

Usually a field Argo CD is mutating that isn't in git. Run `argocd app diff <name>` to see exactly what's different, then add it to `ignoreDifferences` in the Application spec.

**Helm version not changing**

Check the init container logs first:
```bash
kubectl logs -n argocd deploy/argocd-repo-server -c download-helm
```
Most common issue is the kustomize patch not being listed in `kustomization.yaml`.

**Prometheus not scraping Argo CD**

Check the targets page at `http://localhost:9090/targets` after port-forwarding Prometheus. If argocd targets are missing, the ServiceMonitor label selector is probably not matching. The values.yaml sets `serviceMonitorSelector: {}` which should catch everything - confirm it wasn't overridden.

**Argo CD broken after self-management change**

Since Argo CD manages itself, a bad change can put it in a broken state. Fix:
1. Revert the commit in git
2. `kubectl apply -k argocd/` manually to restore the last good state
3. Argo CD will re-sync from the reverted HEAD

## Part 2

See [docs/argocd-sync-flow.md](docs/argocd-sync-flow.md) for the end-to-end sync flow walkthrough including OCI repos.
