#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

if ! helm show chart bitnami/minio --version 17.0.21 >/dev/null 2>&1; then
    helm repo add --force-update bitnami https://charts.bitnami.com/bitnami
    helm repo update bitnami
fi

helm upgrade --install minio bitnami/minio \
    --kube-context "$KUBE_CONTEXT" \
    --namespace arcane-chat \
    --version 17.0.21 \
    -f values/minio.yaml

kubectl --context "$KUBE_CONTEXT" rollout status deployment/minio -n arcane-chat --timeout=300s
