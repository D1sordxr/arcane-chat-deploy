#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if ! kubectl --context "$KUBE_CONTEXT" get configmap vault-ca -n vault -o jsonpath='{.data.ca\.crt}' > "$tmp/ca.crt"; then
    echo "configmap/vault-ca not found in namespace vault" >&2
    exit 1
fi
if [ ! -s "$tmp/ca.crt" ]; then
    echo "configmap/vault-ca in namespace vault has empty ca.crt" >&2
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" create configmap vault-ca -n arcane-chat \
    --from-file=ca.crt="$tmp/ca.crt" --dry-run=client -o yaml \
    | kubectl --context "$KUBE_CONTEXT" apply --server-side --force-conflicts -f -

for f in secretstore-*.yaml; do
    kubectl --context "$KUBE_CONTEXT" apply -f "$f"
done

kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready \
    secretstore/vault-api \
    secretstore/vault-ws-server \
    secretstore/vault-outbox-processor \
    secretstore/vault-migrate \
    secretstore/vault-infra \
    -n arcane-chat --timeout=120s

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
