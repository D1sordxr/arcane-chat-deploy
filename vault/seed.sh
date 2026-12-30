#!/usr/bin/env sh
set -eu

export VAULT_ADDR="${VAULT_ADDR:-https://127.0.0.1:8200}"
export VAULT_CACERT="${VAULT_CACERT:-/vault/userconfig/vault-tls/ca.crt}"
: "${VAULT_TOKEN:?VAULT_TOKEN is required}"

vault token lookup </dev/null >/dev/null

if ! vault secrets list -format=json </dev/null | grep -q '"secret/"'; then
    echo "secret kv mount is not enabled in vault" >&2
    exit 1
fi

rand_hex() {
    val=$(head -c "$1" /dev/urandom | od -A n -t x1 | tr -d ' \t\n')
    [ "${#val}" -eq "$(( $1 * 2 ))" ]
    printf '%s' "$val"
}

seed_if_missing() {
    name="$1"
    path="secret/arcane-chat/$name"
    if vault kv get "$path" </dev/null >/dev/null 2>&1; then
        printf 'skip: %s\n' "$path"
        return 0
    fi
    case "$name" in
        jwt)
            printf '{"JWT_SECRET_KEY":"%s"}\n' "$(rand_hex 32)" | vault kv put "$path" - >/dev/null
            ;;
        postgres)
            printf '{"POSTGRES_PASSWORD":"%s"}\n' "$(rand_hex 24)" | vault kv put "$path" - >/dev/null
            ;;
        postgres-admin)
            printf '{"POSTGRES_ADMIN_PASSWORD":"%s"}\n' "$(rand_hex 24)" | vault kv put "$path" - >/dev/null
            ;;
        redis)
            printf '{"REDIS_PASSWORD":"%s"}\n' "$(rand_hex 24)" | vault kv put "$path" - >/dev/null
            ;;
        minio)
            printf '{"MINIO_ACCESS_KEY":"%s","MINIO_SECRET_KEY":"%s"}\n' "$(rand_hex 12)" "$(rand_hex 24)" | vault kv put "$path" - >/dev/null
            ;;
        *)
            printf 'unknown secret: %s\n' "$name" >&2
            return 1
            ;;
    esac
    printf 'created: %s\n' "$path"
}

seed_if_missing jwt
seed_if_missing postgres
seed_if_missing postgres-admin
seed_if_missing redis
seed_if_missing minio
