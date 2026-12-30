#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "$0")" || exit
. ./lib/guard.sh

NS="arcane-chat"
passed=0
fails=0
warns=0

ok() { printf 'OK    %s\n' "$*"; passed=$((passed + 1)); }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
warn() { printf 'WARN  %s\n' "$*"; warns=$((warns + 1)); }
info() { printf 'INFO  %s\n' "$*"; }

k() { kubectl --context "$KUBE_CONTEXT" "$@"; }

if k get namespace "$NS" >/dev/null 2>&1; then
    ok "namespace/$NS exists"
else
    fail "namespace/$NS missing"
fi

for sa in api ws-server outbox-processor infra migrate; do
    if k get serviceaccount "$sa" -n "$NS" >/dev/null 2>&1; then
        ok "serviceaccount/$sa exists"
    else
        fail "serviceaccount/$sa missing"
    fi
done

vault_ca=$(k get configmap vault-ca -n "$NS" -o jsonpath='{.data.ca\.crt}' 2>/dev/null || true)
if [ -n "$vault_ca" ]; then
    ok "configmap/vault-ca has ca.crt"
else
    fail "configmap/vault-ca missing or empty ca.crt"
fi

for store in vault-api vault-ws-server vault-outbox-processor vault-infra vault-migrate; do
    ready=$(k get secretstore "$store" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
    server=$(k get secretstore "$store" -n "$NS" -o jsonpath='{.spec.provider.vault.server}' 2>/dev/null || true)
    if [ "$ready" = "True" ] && [ "$server" = "https://vault.vault.svc:8200" ]; then
        ok "secretstore/$store Ready (https)"
    else
        fail "secretstore/$store ready=${ready:-missing} server=${server:-missing}"
    fi
done

for es in api ws-server outbox-processor migrate postgres redis minio; do
    ready=$(k get externalsecret "$es" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
    if [ "$ready" = "True" ]; then
        ok "externalsecret/$es SecretSynced"
    else
        fail "externalsecret/$es not Ready (${ready:-missing})"
    fi
done

for pair in api-env:4 ws-server-env:2 outbox-processor-env:2 migrate-env:1 postgres-auth:2 redis-auth:1 minio-auth:2; do
    name=${pair%%:*}
    expected=${pair#*:}
    count=$(k get secret "$name" -n "$NS" -o go-template='{{len .data}}' 2>/dev/null || true)
    if [ "$count" = "$expected" ]; then
        ok "secret/$name has $count key(s)"
    else
        fail "secret/$name has ${count:-missing} key(s), expected $expected"
    fi
done

check_pods_ready() {
    local label=$1 expected=$2
    local rows total ready
    rows=$(k get pods -n "$NS" -l "$label" -o jsonpath='{range .items[*]}{.metadata.name} {.status.phase} {range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' 2>/dev/null || true)
    if [ -z "$rows" ]; then
        fail "pods ($label): none found"
        return
    fi
    total=$(printf '%s\n' "$rows" | grep -c . || true)
    ready=$(printf '%s\n' "$rows" | grep -c ' Running True$' || true)
    if [ "$total" -eq "$expected" ] && [ "$ready" -eq "$expected" ]; then
        ok "pods ($label): $ready/$total Ready"
    else
        fail "pods ($label): $ready/$total Ready, expected $expected"
    fi
}

check_pods_ready "app.kubernetes.io/name=postgresql" 1
check_pods_ready "app.kubernetes.io/name=redis" 1
check_pods_ready "app.kubernetes.io/name=minio" 1

for spec in data-postgres-0:local-path-retain minio:local-path-retain redis-data-redis-master-0:local-path; do
    pvc=${spec%%:*}
    expected_sc=${spec#*:}
    phase=$(k get pvc "$pvc" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    sc=$(k get pvc "$pvc" -n "$NS" -o jsonpath='{.spec.storageClassName}' 2>/dev/null || true)
    if [ "$phase" = "Bound" ] && [ "$sc" = "$expected_sc" ]; then
        ok "pvc/$pvc Bound ($sc)"
    else
        fail "pvc/$pvc status=${phase:-missing} sc=${sc:-missing}, expected Bound ($expected_sc)"
    fi
done

for spec in postgres:5432 redis-master:6379 minio:9000; do
    svc=${spec%%:*}
    port=${spec#*:}
    ports=$(k get svc "$svc" -n "$NS" -o jsonpath='{.spec.ports[*].port}' 2>/dev/null || true)
    if grep -qw "$port" <<< "$ports"; then
        ok "svc/$svc exposes $port"
    else
        fail "svc/$svc missing port $port (got: ${ports:-missing})"
    fi
done

minio_ports=$(k get svc minio -n "$NS" -o jsonpath='{.spec.ports[*].port}' 2>/dev/null || true)
if grep -qw "9001" <<< "$minio_ports"; then
    warn "svc/minio exposes console port 9001"
else
    ok "minio console port 9001 not exposed"
fi

pg_query() {
    local secret_key=$1 user=$2 sql=$3
    local pass quoted_pass quoted_user quoted_sql
    pass=$(k get secret postgres-auth -n "$NS" -o "jsonpath={.data.${secret_key}}" 2>/dev/null | base64 -d || true)
    if [ -z "$pass" ]; then
        return 1
    fi
    quoted_pass="'${pass//\'/\'\\\'\'}'"
    quoted_user="'${user//\'/\'\\\'\'}'"
    quoted_sql="'${sql//\'/\'\\\'\'}'"
    printf 'export PGPASSWORD=%s\npsql -U %s -d arcane-chat-db -tAc %s </dev/null\n' \
        "$quoted_pass" "$quoted_user" "$quoted_sql" | \
        k exec -i -n "$NS" postgres-0 -- sh 2>/dev/null
}

pg_chat=$(pg_query password chat "SELECT current_user;" || true)
if [ "$pg_chat" = "chat" ]; then
    ok "postgres: user chat connects to arcane-chat-db"
else
    fail "postgres: user chat failed to connect"
fi

pg_db_owner=$(pg_query postgres-password postgres "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = 'arcane-chat-db';" || true)
if [ "$pg_db_owner" = "postgres" ]; then
    ok "postgres: arcane-chat-db owned by postgres"
else
    fail "postgres: arcane-chat-db owned by ${pg_db_owner:-unknown}, expected postgres"
fi

pg_schema_owner=$(pg_query postgres-password postgres "SELECT pg_get_userbyid(nspowner) FROM pg_namespace WHERE nspname = 'public';" || true)
if [ "$pg_schema_owner" = "postgres" ]; then
    ok "postgres: schema public owned by postgres"
else
    fail "postgres: schema public owned by ${pg_schema_owner:-unknown}, expected postgres"
fi

pg_chat_create=$(pg_query postgres-password postgres "SELECT has_schema_privilege('chat', 'public', 'CREATE');" || true)
if [ "$pg_chat_create" = "f" ]; then
    ok "postgres: chat has no CREATE on public"
else
    fail "postgres: chat CREATE on public is ${pg_chat_create:-unknown}, expected f"
fi

pg_chat_usage=$(pg_query postgres-password postgres "SELECT has_schema_privilege('chat', 'public', 'USAGE');" || true)
if [ "$pg_chat_usage" = "t" ]; then
    ok "postgres: chat has USAGE on public"
else
    fail "postgres: chat USAGE on public is ${pg_chat_usage:-unknown}, expected t"
fi

pg_def_acl=$(pg_query postgres-password postgres "SELECT count(*) FROM pg_default_acl d JOIN pg_namespace n ON n.oid = d.defaclnamespace WHERE n.nspname = 'public' AND pg_get_userbyid(d.defaclrole) = 'postgres' AND d.defaclacl::text LIKE '%chat=%';" || true)
if [ "${pg_def_acl:-0}" -ge 2 ] 2>/dev/null; then
    ok "postgres: default DML privileges configured for chat ($pg_def_acl entries)"
else
    fail "postgres: default privileges count=${pg_def_acl:-unknown}, expected >= 2"
fi

redis_unauth=$(k exec -n "$NS" redis-master-0 -- redis-cli ping </dev/null 2>&1 || true)
if grep -q "NOAUTH" <<< "$redis_unauth"; then
    ok "redis: unauthenticated ping rejected"
else
    fail "redis: expected NOAUTH without password, got '${redis_unauth:-empty}'"
fi

redis_pass=$(k get secret redis-auth -n "$NS" -o jsonpath='{.data.redis-password}' 2>/dev/null | base64 -d || true)
redis_pong=""
if [ -n "$redis_pass" ]; then
    redis_pong=$(printf '%s\n' "$redis_pass" | k exec -i -n "$NS" redis-master-0 -- \
        sh -c 'IFS= read -r REDISCLI_AUTH; export REDISCLI_AUTH; redis-cli ping </dev/null' 2>/dev/null || true)
fi
if [ "$redis_pong" = "PONG" ]; then
    ok "redis: authenticated ping -> PONG"
else
    fail "redis: authenticated ping failed (got '${redis_pong:-empty}')"
fi

backup_suspend=$(k get cronjob postgres-backup -n "$NS" -o jsonpath='{.spec.suspend}' 2>/dev/null || true)
if k get cronjob postgres-backup -n "$NS" >/dev/null 2>&1; then
    if [ "$backup_suspend" = "true" ]; then
        fail "cronjob/postgres-backup is suspended"
    else
        ok "cronjob/postgres-backup exists and active"
    fi
else
    fail "cronjob/postgres-backup missing"
fi

minio_user=$(k get secret minio-auth -n "$NS" -o jsonpath='{.data.root-user}' 2>/dev/null | base64 -d || true)
minio_pass=$(k get secret minio-auth -n "$NS" -o jsonpath='{.data.root-password}' 2>/dev/null | base64 -d || true)
backups_perm=""
if [ -n "$minio_user" ] && [ -n "$minio_pass" ]; then
    minio_mc_url="http://${minio_user}:${minio_pass}@127.0.0.1:9000"
    quoted_minio_host="'${minio_mc_url//\'/\'\\\'\'}'"
    backups_perm=$(
        {
            printf 'set -eu\n'
            printf 'export HOME=/tmp\n'
            printf 'export MC_HOST_local=%s\n' "$quoted_minio_host"
            printf 'mc ls local/backups >/dev/null\n'
            printf 'mc anonymous get local/backups\n'
        } | k exec -i -n "$NS" deploy/minio -- sh 2>/dev/null || true
    )
fi
if grep -qwE 'none|private' <<< "$backups_perm"; then
    ok "minio: bucket backups exists and is private"
else
    fail "minio: bucket backups missing or not private (${backups_perm:-empty})"
fi

top_out=$(k top pod -n "$NS" --no-headers 2>/dev/null || true)
if [ -n "$top_out" ]; then
    while IFS= read -r line; do
        info "pod usage: $line"
    done <<< "$top_out"
else
    warn "metrics-server did not return pod metrics for $NS"
fi

printf '\nSummary: %d ok, %d fail, %d warn\n' "$passed" "$fails" "$warns"
[ "$fails" -eq 0 ]
