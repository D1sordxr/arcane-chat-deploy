#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

target="${1:-}"
case "$target" in
    policies|policies.sh)
        script="policies.sh"
        ;;
    seed|seed.sh)
        script="seed.sh"
        ;;
    *)
        echo "usage: $0 <policies|seed>" >&2
        exit 1
        ;;
esac

if ! kubectl --context "$KUBE_CONTEXT" get pod vault-0 -n vault >/dev/null 2>&1; then
    echo "vault-0 not found in namespace vault" >&2
    exit 1
fi

status_json=$(kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- vault status -format=json 2>/dev/null || true)
if [ -z "$status_json" ]; then
    echo "failed to read vault status from vault-0" >&2
    exit 1
fi
if grep -q '"initialized":[[:space:]]*false' <<< "$status_json"; then
    echo "vault is not initialized: initialize and unseal vault-0 first" >&2
    exit 1
fi
if grep -q '"sealed":[[:space:]]*true' <<< "$status_json"; then
    echo "vault is sealed: unseal vault-0 first" >&2
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready pod/vault-0 -n vault --timeout=120s >/dev/null

if [ -z "${VAULT_TOKEN:-}" ]; then
    if [ -t 0 ]; then
        read -rs -p "Vault token: " VAULT_TOKEN
        echo >&2
    else
        echo "VAULT_TOKEN is not set" >&2
        exit 1
    fi
fi

if [ -z "${VAULT_TOKEN:-}" ]; then
    echo "VAULT_TOKEN is empty" >&2
    exit 1
fi

case "$VAULT_TOKEN" in
    *$'\n'*)
        echo "VAULT_TOKEN must not contain newlines" >&2
        exit 1
        ;;
esac

quoted_token="'${VAULT_TOKEN//\'/\'\\\'\'}'"
{
    printf 'export VAULT_TOKEN=%s\n' "$quoted_token"
    cat "$script"
} | kubectl --context "$KUBE_CONTEXT" exec -i -n vault vault-0 -- sh
