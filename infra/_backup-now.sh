#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

job="postgres-backup-manual"

kubectl --context "$KUBE_CONTEXT" delete job "$job" -n arcane-chat --ignore-not-found
kubectl --context "$KUBE_CONTEXT" create job --from=cronjob/postgres-backup "$job" -n arcane-chat

if ! kubectl --context "$KUBE_CONTEXT" wait --for=condition=Complete "job/$job" -n arcane-chat --timeout=300s; then
    kubectl --context "$KUBE_CONTEXT" describe job "$job" -n arcane-chat | tail -n 25 || true
    kubectl --context "$KUBE_CONTEXT" logs "job/$job" -n arcane-chat -c dump --tail=100 || true
    kubectl --context "$KUBE_CONTEXT" logs "job/$job" -n arcane-chat -c upload --tail=100 || true
    exit 1
fi

echo "==> dump"
kubectl --context "$KUBE_CONTEXT" logs "job/$job" -n arcane-chat -c dump
echo "==> upload"
kubectl --context "$KUBE_CONTEXT" logs "job/$job" -n arcane-chat -c upload

user=$(kubectl --context "$KUBE_CONTEXT" get secret minio-auth -n arcane-chat -o jsonpath='{.data.root-user}' | base64 -d)
pass=$(kubectl --context "$KUBE_CONTEXT" get secret minio-auth -n arcane-chat -o jsonpath='{.data.root-password}' | base64 -d)
mc_url="http://${user}:${pass}@127.0.0.1:9000"
quoted_host="'${mc_url//\'/\'\\\'\'}'"

echo "==> backups/postgres"
{
    printf 'set -eu\n'
    printf 'export HOME=/tmp\n'
    printf 'export MC_HOST_local=%s\n' "$quoted_host"
    printf 'mc ls local/backups/postgres/\n'
} | kubectl --context "$KUBE_CONTEXT" exec -i -n arcane-chat deploy/minio -- sh
