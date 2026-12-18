#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

if ! helm show chart bitnami/postgresql --version 18.11.1 >/dev/null 2>&1; then
    helm repo add --force-update bitnami https://charts.bitnami.com/bitnami
    helm repo update bitnami
fi

helm upgrade --install postgres bitnami/postgresql \
    --kube-context "$KUBE_CONTEXT" \
    --namespace arcane-chat \
    --version 18.11.1 \
    -f values/postgres.yaml

kubectl --context "$KUBE_CONTEXT" rollout status statefulset/postgres -n arcane-chat --timeout=300s
