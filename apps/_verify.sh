#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "$0")" || exit
. ../lib/guard.sh

NS="arcane-chat"
passed=0
fails=0
warns=0

ok() { printf 'OK    %s\n' "$*"; passed=$((passed + 1)); }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
warn() { printf 'WARN  %s\n' "$*"; warns=$((warns + 1)); }
info() { printf 'INFO  %s\n' "$*"; }

k() { kubectl --context "$KUBE_CONTEXT" "$@"; }

ghcr_ready=$(k get externalsecret ghcr -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
if [ "$ghcr_ready" = "True" ]; then
    ok "externalsecret/ghcr SecretSynced"
else
    fail "externalsecret/ghcr not Ready (${ghcr_ready:-missing})"
fi

ghcr_type=$(k get secret ghcr-auth -n "$NS" -o jsonpath='{.type}' 2>/dev/null || true)
if [ "$ghcr_type" = "kubernetes.io/dockerconfigjson" ]; then
    ok "secret/ghcr-auth type is kubernetes.io/dockerconfigjson"
else
    fail "secret/ghcr-auth type=${ghcr_type:-missing}, expected kubernetes.io/dockerconfigjson"
fi

for cm in infra-config api-config ws-server-config outbox-processor-config migrate-config origin-config; do
    if k get configmap "$cm" -n "$NS" >/dev/null 2>&1; then
        ok "configmap/$cm exists"
    else
        fail "configmap/$cm missing"
    fi
done

origin_val=$(k get configmap origin-config -n "$NS" -o jsonpath='{.data.HTTP_ALLOWED_ORIGINS}' 2>/dev/null || true)
case "$origin_val" in
    ""|*"<"*|*">"*)
        fail "configmap/origin-config HTTP_ALLOWED_ORIGINS is empty or placeholder"
        ;;
    *)
        ok "configmap/origin-config HTTP_ALLOWED_ORIGINS is set"
        ;;
esac

pg_chat_query() {
    local sql=$1
    local pass quoted_pass quoted_sql
    pass=$(k get secret postgres-auth -n "$NS" -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)
    if [ -z "$pass" ]; then
        return 1
    fi
    quoted_pass="'${pass//\'/\'\\\'\'}'"
    quoted_sql="'${sql//\'/\'\\\'\'}'"
    printf 'export PGPASSWORD=%s\npsql -U chat -d arcane-chat-db -tAc %s </dev/null\n' \
        "$quoted_pass" "$quoted_sql" | \
        k exec -i -n "$NS" postgres-0 -- sh 2>/dev/null
}

migration_ver=$(pg_chat_query "SELECT max(version_id) FROM goose_db_version WHERE is_applied;" || true)
if [ -n "$migration_ver" ] && [ "$migration_ver" -gt 0 ] 2>/dev/null; then
    ok "migrations applied and readable by chat (latest: $migration_ver)"
else
    fail "migrations check failed (goose_db_version returned '${migration_ver:-empty}')"
fi

for deploy in api ws-server outbox-processor frontend; do
    desired=$(k get deployment "$deploy" -n "$NS" -o jsonpath='{.spec.replicas}' 2>/dev/null || true)
    ready=$(k get deployment "$deploy" -n "$NS" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
    if [ "${desired:-0}" -ge 1 ] 2>/dev/null && [ "${ready:-0}" = "$desired" ]; then
        ok "deployment/$deploy $ready/$desired Ready"
    else
        fail "deployment/$deploy ${ready:-0}/${desired:-missing} Ready"
    fi
done

for spec in api:8080 api:9090 ws-server:8081 frontend:8080; do
    svc=${spec%%:*}
    port=${spec#*:}
    ports=$(k get svc "$svc" -n "$NS" -o jsonpath='{.spec.ports[*].port}' 2>/dev/null || true)
    if grep -qw "$port" <<< "$ports"; then
        ok "svc/$svc exposes $port"
    else
        fail "svc/$svc missing port $port (got: ${ports:-missing})"
    fi
done

frontend_ports=$(k get svc frontend -n "$NS" -o jsonpath='{.spec.ports[*].port}' 2>/dev/null || true)
if grep -qw "8081" <<< "$frontend_ports"; then
    warn "svc/frontend exposes health port 8081"
else
    ok "frontend health port 8081 not exposed"
fi

route_accepted=$(k get httproute arcane-chat-web -n "$NS" -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null || true)
route_resolved=$(k get httproute arcane-chat-web -n "$NS" -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].status}' 2>/dev/null || true)
if [ "$route_accepted" = "True" ]; then
    ok "httproute/arcane-chat-web Accepted"
else
    fail "httproute/arcane-chat-web Accepted=${route_accepted:-missing}"
fi
if [ "$route_resolved" = "True" ]; then
    ok "httproute/arcane-chat-web ResolvedRefs"
else
    fail "httproute/arcane-chat-web ResolvedRefs=${route_resolved:-missing}"
fi

first_origin=${origin_val%%,*}
first_origin=${first_origin%/}
if command -v curl >/dev/null 2>&1 && [[ "$first_origin" == https://* && "$first_origin" != *"<"* && "$first_origin" != *">"* ]]; then
    code_root=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "${first_origin}/" 2>/dev/null || true)
    code_root=${code_root:-000}
    if [ "$code_root" = "200" ]; then
        ok "gateway GET / -> 200"
    else
        fail "gateway GET / -> $code_root, expected 200"
    fi
    code_me=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "${first_origin}/v1/auth/me" 2>/dev/null || true)
    code_me=${code_me:-000}
    if [ "$code_me" = "401" ]; then
        ok "gateway GET /v1/auth/me -> 401"
    else
        fail "gateway GET /v1/auth/me -> $code_me, expected 401"
    fi
    code_health=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "${first_origin}/healthz" 2>/dev/null || true)
    code_health=${code_health:-000}
    if [ "$code_health" = "404" ]; then
        ok "gateway GET /healthz -> 404 (not exposed)"
    else
        warn "gateway GET /healthz -> $code_health, expected 404"
    fi
else
    warn "skipping external HTTPS check (curl missing or origin not https)"
fi

top_out=$(k top pod -n "$NS" -l 'app in (api,ws-server,outbox-processor,frontend)' --no-headers 2>/dev/null || true)
if [ -n "$top_out" ]; then
    while IFS= read -r line; do
        info "pod usage: $line"
    done <<< "$top_out"
else
    warn "metrics-server did not return application pod metrics"
fi

printf '\nSummary: %d ok, %d fail, %d warn\n' "$passed" "$fails" "$warns"
[ "$fails" -eq 0 ]
