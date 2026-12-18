#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ./lib/guard.sh

echo "==> namespace/_apply.sh"
./namespace/_apply.sh

echo "==> apps/_apply-sa.sh"
./apps/_apply-sa.sh

echo "==> vault/_run.sh"
status_json=$(kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- vault status -format=json 2>/dev/null || true)
if grep -q '"initialized":[[:space:]]*true' <<< "$status_json" && grep -q '"sealed":[[:space:]]*false' <<< "$status_json"; then
    if [ -z "${VAULT_TOKEN:-}" ] && [ -t 0 ]; then
        read -rs -p "Vault token (leave empty to skip Vault step): " VAULT_TOKEN
        echo >&2
    fi
    if [ -n "${VAULT_TOKEN:-}" ]; then
        export VAULT_TOKEN
        ./vault/_run.sh policies
        ./vault/_run.sh seed
        unset VAULT_TOKEN
    else
        echo "skipping Vault step: set VAULT_TOKEN to run ./vault/_run.sh policies and seed"
    fi
else
    echo "vault is uninitialized or sealed: unseal vault-0 first, then run ./vault/_run.sh policies and seed"
fi

echo "==> secrets/_apply.sh"
./secrets/_apply.sh

echo "==> infra/_apply-all.sh"
./infra/_apply-all.sh
