#!/usr/bin/env bash
# Create the local kind cluster, install ArgoCD and point it at the main branch.
# Nothing is published: the API server is on 127.0.0.1 and UIs are reached with kubectl port-forward.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.local/bin:$PATH"
ARGOCD_VERSION=v3.6.7

kind get clusters | grep -qx wayfarer || kind create cluster --config deploy/gitops/kind-config.yaml
kubectl config use-context kind-wayfarer >/dev/null

kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml" >/dev/null
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s

# Grafana admin password: random, created here, never in Git.
kubectl create namespace wayfarer-observability --dry-run=client -o yaml | kubectl apply -f -
if ! kubectl -n wayfarer-observability get secret grafana-admin >/dev/null 2>&1; then
  kubectl -n wayfarer-observability create secret generic grafana-admin \
    --from-literal=password="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)" >/dev/null
fi

kubectl apply -f deploy/gitops/root-app.yaml
echo "ArgoCD installed. Root app applied (tracks branch main)."
