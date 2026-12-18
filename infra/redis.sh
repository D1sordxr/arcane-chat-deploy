#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

if ! helm show chart bitnami/redis --version 28.1.0 >/dev/null 2>&1; then
    helm repo add --force-update bitnami https://charts.bitnami.com/bitnami
    helm repo update bitnami
fi

helm upgrade --install redis bitnami/redis \
    --kube-context "$KUBE_CONTEXT" \
    --namespace arcane-chat \
    --version 28.1.0 \
    -f values/redis.yaml

kubectl --context "$KUBE_CONTEXT" rollout status statefulset/redis-master -n arcane-chat --timeout=300s
