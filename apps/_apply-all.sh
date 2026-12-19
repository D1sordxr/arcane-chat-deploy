#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

if ! kubectl --context "$KUBE_CONTEXT" get secret ghcr-auth -n arcane-chat >/dev/null 2>&1; then
    echo "secret/ghcr-auth not found: run ./vault/_set-ghcr.sh and ./secrets/_apply.sh first" >&2
    exit 1
fi

echo "==> apps/_apply-sa.sh"
./_apply-sa.sh

echo "==> apps/_apply-origin.sh"
./_apply-origin.sh

echo "==> apps/configmaps"
for f in configmap-*.yaml; do
    kubectl --context "$KUBE_CONTEXT" apply -f "$f"
done

echo "==> apps/_migrate.sh"
./_migrate.sh

echo "==> apps/workloads"
kubectl --context "$KUBE_CONTEXT" apply \
    -f api.yaml \
    -f ws-server.yaml \
    -f outbox-processor.yaml \
    -f frontend.yaml \
    -f httproute-web.yaml \
    -f httproute-minio.yaml

kubectl --context "$KUBE_CONTEXT" rollout status deployment/api -n arcane-chat --timeout=180s
kubectl --context "$KUBE_CONTEXT" rollout status deployment/ws-server -n arcane-chat --timeout=180s
kubectl --context "$KUBE_CONTEXT" rollout status deployment/outbox-processor -n arcane-chat --timeout=180s
kubectl --context "$KUBE_CONTEXT" rollout status deployment/frontend -n arcane-chat --timeout=180s
