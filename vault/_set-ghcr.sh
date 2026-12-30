#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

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

case "$VAULT_TOKEN" in
    ""|*$'\n'*)
        echo "VAULT_TOKEN must be non-empty and contain no newlines" >&2
        exit 1
        ;;
esac

if [ -z "${GHCR_USERNAME:-}" ]; then
    if [ -t 0 ]; then
        read -r -p "GHCR username [d1sordxr]: " GHCR_USERNAME
        GHCR_USERNAME="${GHCR_USERNAME:-d1sordxr}"
    else
        echo "GHCR_USERNAME is not set" >&2
        exit 1
    fi
fi

GHCR_USERNAME=${GHCR_USERNAME,,}
case "$GHCR_USERNAME" in
    ""|*[[:space:]\"\'\\]*)
        echo "GHCR_USERNAME must be non-empty and contain no spaces or quotes" >&2
        exit 1
        ;;
esac

if [ -z "${GHCR_TOKEN:-}" ]; then
    if [ -t 0 ]; then
        read -rs -p "GHCR read:packages token: " GHCR_TOKEN
        echo >&2
    else
        echo "GHCR_TOKEN is not set" >&2
        exit 1
    fi
fi

case "$GHCR_TOKEN" in
    ""|*[[:space:]\"\'\\]*)
        echo "GHCR_TOKEN must be non-empty and contain no spaces or quotes" >&2
        exit 1
        ;;
esac

quoted_vault_token="'${VAULT_TOKEN//\'/\'\\\'\'}'"
{
    cat <<'SH'
set -eu
export VAULT_ADDR="${VAULT_ADDR:-https://127.0.0.1:8200}"
export VAULT_CACERT="${VAULT_CACERT:-/vault/userconfig/vault-tls/ca.crt}"
SH
    printf 'export VAULT_TOKEN=%s\n' "$quoted_vault_token"
    printf 'vault token lookup </dev/null >/dev/null\n'
    printf "vault kv put secret/arcane-chat/ghcr - >/dev/null <<'JSON'\n"
    printf '{"username":"%s","token":"%s"}\n' "$GHCR_USERNAME" "$GHCR_TOKEN"
    printf 'JSON\n'
    printf 'echo "saved: secret/arcane-chat/ghcr"\n'
} | kubectl --context "$KUBE_CONTEXT" exec -i -n vault vault-0 -- sh
