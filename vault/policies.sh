#!/usr/bin/env sh
set -eu

export VAULT_ADDR="${VAULT_ADDR:-https://127.0.0.1:8200}"
export VAULT_CACERT="${VAULT_CACERT:-/vault/userconfig/vault-tls/ca.crt}"
: "${VAULT_TOKEN:?VAULT_TOKEN is required}"

vault token lookup </dev/null >/dev/null

if ! vault auth list -format=json </dev/null | grep -q '"kubernetes/"'; then
    echo "kubernetes auth is not enabled in vault" >&2
    exit 1
fi

vault policy write arcane-chat-api - >/dev/null <<'POLICY'
path "secret/data/arcane-chat/jwt" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/postgres" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/minio" {
  capabilities = ["read"]
}
POLICY

vault policy write arcane-chat-ws-server - >/dev/null <<'POLICY'
path "secret/data/arcane-chat/jwt" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/redis" {
  capabilities = ["read"]
}
POLICY

vault policy write arcane-chat-outbox-processor - >/dev/null <<'POLICY'
path "secret/data/arcane-chat/postgres" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/redis" {
  capabilities = ["read"]
}
POLICY

vault policy write arcane-chat-infra - >/dev/null <<'POLICY'
path "secret/data/arcane-chat/postgres" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/postgres-admin" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/redis" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/minio" {
  capabilities = ["read"]
}
path "secret/data/arcane-chat/ghcr" {
  capabilities = ["read"]
}
POLICY

vault policy write arcane-chat-migrate - >/dev/null <<'POLICY'
path "secret/data/arcane-chat/postgres-admin" {
  capabilities = ["read"]
}
POLICY

vault write auth/kubernetes/role/arcane-chat-api \
    bound_service_account_names=api \
    bound_service_account_namespaces=arcane-chat \
    token_policies=arcane-chat-api \
    token_ttl=1h </dev/null >/dev/null

vault write auth/kubernetes/role/arcane-chat-ws-server \
    bound_service_account_names=ws-server \
    bound_service_account_namespaces=arcane-chat \
    token_policies=arcane-chat-ws-server \
    token_ttl=1h </dev/null >/dev/null

vault write auth/kubernetes/role/arcane-chat-outbox-processor \
    bound_service_account_names=outbox-processor \
    bound_service_account_namespaces=arcane-chat \
    token_policies=arcane-chat-outbox-processor \
    token_ttl=1h </dev/null >/dev/null

vault write auth/kubernetes/role/arcane-chat-infra \
    bound_service_account_names=infra \
    bound_service_account_namespaces=arcane-chat \
    token_policies=arcane-chat-infra \
    token_ttl=1h </dev/null >/dev/null

vault write auth/kubernetes/role/arcane-chat-migrate \
    bound_service_account_names=migrate \
    bound_service_account_namespaces=arcane-chat \
    token_policies=arcane-chat-migrate \
    token_ttl=1h </dev/null >/dev/null

printf 'policies:\n'
vault policy list </dev/null | grep '^arcane-chat-'
printf 'roles:\n'
vault list auth/kubernetes/role </dev/null | grep '^arcane-chat-'
