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

kubectl --context "$KUBE_CONTEXT" get secretstore,externalsecret -n arcane-chat
