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

first_origin=${HTTP_ALLOWED_ORIGINS%%,*}
origin_host=${first_origin#https://}
origin_host=${origin_host#http://}
origin_host=${origin_host%%/*}
origin_host=${origin_host%%:*}

minio_public_endpoint=${MINIO_PUBLIC_ENDPOINT:-"${origin_host}:8443"}
minio_public_use_ssl=${MINIO_PUBLIC_USE_SSL:-true}

kubectl --context "$KUBE_CONTEXT" create configmap origin-config \
    --namespace arcane-chat \
    --from-literal="HTTP_ALLOWED_ORIGINS=${HTTP_ALLOWED_ORIGINS}" \
    --from-literal="MINIO_PUBLIC_ENDPOINT=${minio_public_endpoint}" \
    --from-literal="MINIO_PUBLIC_USE_SSL=${minio_public_use_ssl}" \
    --dry-run=client -o yaml | kubectl --context "$KUBE_CONTEXT" apply -f -
