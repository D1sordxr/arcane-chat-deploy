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

user=$(kubectl --context "$KUBE_CONTEXT" get secret minio-auth -n arcane-chat -o jsonpath='{.data.root-user}' | base64 -d)
pass=$(kubectl --context "$KUBE_CONTEXT" get secret minio-auth -n arcane-chat -o jsonpath='{.data.root-password}' | base64 -d)
mc_url="http://${user}:${pass}@127.0.0.1:9000"
quoted_host="'${mc_url//\'/\'\\\'\'}'"

{
    printf 'set -eu\n'
    printf 'export HOME=/tmp\n'
    printf 'export MC_HOST_local=%s\n' "$quoted_host"
    printf 'trap "rm -f /tmp/voices-policy.json" EXIT\n'
    printf "cat >/tmp/voices-policy.json <<'JSON'\n"
    printf '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"AWS":["*"]},"Action":["s3:GetObject"],"Resource":["arn:aws:s3:::voices/*"]}]}\n'
    printf 'JSON\n'
    printf 'mc anonymous set-json /tmp/voices-policy.json local/voices >/dev/null\n'
    printf 'mc mb --ignore-existing local/backups >/dev/null\n'
    printf 'mc anonymous set none local/backups >/dev/null\n'
    printf 'echo "minio: voices GetObject policy and private backups bucket configured"\n'
} | kubectl --context "$KUBE_CONTEXT" exec -i -n arcane-chat deploy/minio -- sh
