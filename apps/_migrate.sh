#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

if ! kubectl --context "$KUBE_CONTEXT" get secret ghcr-auth -n arcane-chat >/dev/null 2>&1; then
    echo "secret/ghcr-auth not found: run ./vault/_set-ghcr.sh and ./secrets/_apply.sh first" >&2
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" delete job migrate -n arcane-chat --ignore-not-found
kubectl --context "$KUBE_CONTEXT" apply -f job-migrate.yaml

if ! kubectl --context "$KUBE_CONTEXT" wait --for=condition=Complete job/migrate -n arcane-chat --timeout=180s; then
    kubectl --context "$KUBE_CONTEXT" describe job migrate -n arcane-chat | tail -n 25 || true
    kubectl --context "$KUBE_CONTEXT" logs job/migrate -n arcane-chat --tail=100 || true
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" logs job/migrate -n arcane-chat
