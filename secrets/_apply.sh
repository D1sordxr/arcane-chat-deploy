#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

for f in secretstore-*.yaml; do
    kubectl --context "$KUBE_CONTEXT" apply -f "$f"
done

for f in externalsecret-*.yaml; do
    kubectl --context "$KUBE_CONTEXT" apply -f "$f"
done

kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready \
    externalsecret/api \
    externalsecret/ws-server \
    externalsecret/outbox-processor \
    externalsecret/migrate \
    externalsecret/postgres \
    externalsecret/redis \
    externalsecret/minio \
    -n arcane-chat --timeout=120s

if ! kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready externalsecret/ghcr -n arcane-chat --timeout=15s >/dev/null 2>&1; then
    echo "note: externalsecret/ghcr is not Ready yet; run ./vault/_set-ghcr.sh after setting up your GHCR read:packages token"
fi

kubectl --context "$KUBE_CONTEXT" get secretstore,externalsecret -n arcane-chat
