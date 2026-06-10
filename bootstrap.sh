#!/usr/bin/env bash
# One-time bootstrap - installs Argo CD then hands off to GitOps.
# After this script runs you shouldn't need to touch kubectl again for deploys.
set -euo pipefail

ARGOCD_NAMESPACE="argocd"
ARGOCD_VERSION="v2.13.3"
REPO_URL="${ARGOCD_REPO_URL:-https://github.com/josephdwiggins940225-dot/Akuity_Assessment}"

echo "creating argocd namespace..."
kubectl create namespace "${ARGOCD_NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

echo "installing Argo CD ${ARGOCD_VERSION}..."
kubectl apply -n "${ARGOCD_NAMESPACE}" -f \
  "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"

echo "waiting for deployments to be ready..."
kubectl rollout status deployment/argocd-server -n "${ARGOCD_NAMESPACE}" --timeout=300s
kubectl rollout status deployment/argocd-repo-server -n "${ARGOCD_NAMESPACE}" --timeout=300s
kubectl rollout status deployment/argocd-application-controller -n "${ARGOCD_NAMESPACE}" --timeout=300s 2>/dev/null || \
  kubectl rollout status statefulset/argocd-application-controller -n "${ARGOCD_NAMESPACE}" --timeout=300s

echo "applying app-of-apps..."
sed "s|https://github.com/josephdwiggins940225-dot/Akuity_Assessment|${REPO_URL}|g" app-of-apps.yaml | \
  kubectl apply -f -

echo ""
echo "done. Argo CD is running and the app-of-apps is applied."
echo ""
echo "initial admin password:"
echo "  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
echo ""
echo "UI:"
echo "  kubectl port-forward svc/argocd-server -n argocd 8080:443"
