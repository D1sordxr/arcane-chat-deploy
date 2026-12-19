#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh
require HTTP_ALLOWED_ORIGINS

case "$HTTP_ALLOWED_ORIGINS" in
    *"<"*|*">"*|*[[:space:]]*)
        echo "deploy.env: replace placeholder in HTTP_ALLOWED_ORIGINS with your real https origin (no spaces)" >&2
        exit 1
        ;;
    */)
        echo "deploy.env: remove trailing slash from HTTP_ALLOWED_ORIGINS" >&2
        exit 1
        ;;
esac

kubectl --context "$KUBE_CONTEXT" create configmap origin-config \
    --namespace arcane-chat \
    --from-literal="HTTP_ALLOWED_ORIGINS=${HTTP_ALLOWED_ORIGINS}" \
    --dry-run=client -o yaml | kubectl --context "$KUBE_CONTEXT" apply -f -
