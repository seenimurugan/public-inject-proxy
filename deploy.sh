#!/usr/bin/env bash
# deploy.sh — idempotent deploy for public-inject-proxy
# Deploys the nginx inject-proxy that adds Umami tracking to the two public
# Funnel apps (seeni-photos, seeni-chores) WITHOUT exposing the Umami dashboard.
#
# Usage: ./deploy.sh
# Safe to re-run; existing resources are patched, not replaced.
# This script does NOT modify immich, chores, umami, or any private ingresses.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── 1. Load .env ─────────────────────────────────────────────────────────────
ENV_FILE="$SCRIPT_DIR/.env"
if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: .env not found."
  echo "       Copy .env.example to .env and fill in real values, then re-run."
  echo "         cp .env.example .env && \$EDITOR .env"
  exit 1
fi
# shellcheck disable=SC1090
set -a; source "$ENV_FILE"; set +a

# ── 2. Prereq checks ─────────────────────────────────────────────────────────
if ! command -v kubectl &>/dev/null; then
  echo "ERROR: kubectl not found in PATH."
  exit 1
fi
if ! command -v envsubst &>/dev/null; then
  echo "ERROR: envsubst not found. Install via: brew install gettext"
  exit 1
fi
if ! kubectl cluster-info &>/dev/null; then
  echo "ERROR: Cannot reach the Kubernetes cluster. Is OrbStack running?"
  exit 1
fi

# ── 3. Ensure namespace exists ───────────────────────────────────────────────
NAMESPACE="${NAMESPACE:-homelab}"
if ! kubectl get namespace "$NAMESPACE" &>/dev/null; then
  echo "Namespace '$NAMESPACE' not found — creating it."
  kubectl create namespace "$NAMESPACE"
else
  echo "Namespace '$NAMESPACE' already exists."
fi

# ── 4. Apply nginx ConfigMap + Deployment + Service ──────────────────────────
# envsubst allow-list: ONLY substitute these vars.
# CRITICAL: nginx.conf uses $host, $uri, $remote_addr, etc. — bare envsubst
# would blank them. The allow-list is mandatory, not optional.
K8S_DIR="$SCRIPT_DIR/k8s"
ENVSUBST_VARS='${NAMESPACE} ${UMAMI_SEENI_PHOTOS_ID} ${UMAMI_SEENI_CHORES_ID}'

echo "Applying k8s manifests (envsubst → kubectl apply)..."
for f in \
  "$K8S_DIR/10-configmap.yaml" \
  "$K8S_DIR/20-deployment.yaml" \
  "$K8S_DIR/30-service.yaml"; do
  echo "  → $f"
  envsubst "$ENVSUBST_VARS" < "$f" | kubectl apply -f -
done

# ── 5. Wait for rollout ───────────────────────────────────────────────────────
echo "Waiting for public-inject-proxy rollout..."
kubectl -n "$NAMESPACE" rollout status deployment/public-inject-proxy --timeout=5m

# ── 6. Done ───────────────────────────────────────────────────────────────────
echo ""
echo "public-inject-proxy deployed successfully."
echo ""
echo "  In-cluster URL:  http://public-inject-proxy.homelab.svc.cluster.local:80"
echo ""
echo "  Next steps:"
echo "    1. Repoint seeni-photos Funnel ingress → public-inject-proxy:80"
echo "       kubectl apply -f /Users/nila/Developer/apps/immich-public-proxy/k8s/30-ingress.yaml"
echo "    2. Repoint seeni-chores Funnel ingress → public-inject-proxy:80"
echo "       kubectl apply -f /Users/nila/Developer/apps/chores/k8s/30-ingress.yaml"
echo ""
