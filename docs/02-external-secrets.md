# 2. External Secrets

На этом шаге ESO подключается к Vault от имени каждого сервиса и синхронизирует
секреты в обычные Kubernetes `Secret`. Все манифесты используют API
`external-secrets.io/v1`.

## Применение

    ./secrets/_apply.sh

Порядок важен: сначала применяются все `secretstore-*.yaml`, затем
`externalsecret-*.yaml`, после чего скрипт ждёт `condition=Ready` у 7 базовых
`ExternalSecret` (иначе при полном `_apply-all.sh` Helm-чарты могут стартовать
раньше, чем появятся `postgres-auth`, `redis-auth`, `minio-auth`). Восьмой
`ExternalSecret` (`ghcr`) проверяется отдельно с мягким таймаутом 15s, так как
токен GHCR добавляется позже (шаг 6).

## Что создаётся

| `ExternalSecret` | `SecretStore` | Итоговый `Secret` | Ключи |
|---|---|---|---|
| `api` | `vault-api` | `api-env` | `JWT_SECRET_KEY`, `POSTGRES_PASSWORD`, `MINIO_ACCESS_KEY`, `MINIO_SECRET_KEY` |
| `ws-server` | `vault-ws-server` | `ws-server-env` | `JWT_SECRET_KEY`, `REDIS_PASSWORD` |
| `outbox-processor` | `vault-outbox-processor` | `outbox-processor-env` | `POSTGRES_PASSWORD`, `REDIS_PASSWORD` |
| `migrate` | `vault-migrate` | `migrate-env` | `POSTGRES_PASSWORD` (из `postgres-admin`) |
| `postgres` | `vault-infra` | `postgres-auth` | `password`, `postgres-password` |
| `redis` | `vault-infra` | `redis-auth` | `redis-password` |
| `minio` | `vault-infra` | `minio-auth` | `root-user`, `root-password` |
| `ghcr` | `vault-infra` | `ghcr-auth` (`dockerconfigjson`) | `.dockerconfigjson` (из `username` и `token`) |

Один и тот же пароль в Vault переименовывается в разные ключи через `spec.data`
и `remoteRef.property`: Helm-чарт PostgreSQL ждёт `password` и
`postgres-password`, а Go-сервисы и `migrate` читают `POSTGRES_PASSWORD`.
`creationPolicy: Owner` ставит `ownerReference`, поэтому при удалении
`ExternalSecret` связанный `Secret` удаляется автоматически.

## Принудительная синхронизация

`refreshInterval: 1h` — это интервал опроса успешных синхронизаций. Чтобы не
ждать час после ручного изменения секрета в Vault:

    kubectl --context homelab annotate es api -n arcane-chat force-sync="$(date +%s)" --overwrite

При ошибках ESO повторяет попытки с экспоненциальным backoff автоматически.
Если Vault запечатан после перезагрузки воркера, уже созданные `Secret` остаются
на месте и работают; на паузу встают только обновления.

## Негативный тест изоляции

Проверяет, что роль `arcane-chat-ws-server` не может прочитать
`secret/arcane-chat/postgres`:

    kubectl --context homelab apply -f checks/externalsecret-isolation-test.yaml
    kubectl --context homelab describe externalsecret isolation-test -n arcane-chat | tail -n 15
    kubectl --context homelab get secret isolation-test-env -n arcane-chat
    kubectl --context homelab delete -f checks/externalsecret-isolation-test.yaml

Ожидаемо: `Reason: SecretSyncedError`, а `secret/isolation-test-env` возвращает
`NotFound`. Тестовые манифесты намеренно вынесены в `checks/`, чтобы не
применялись вместе с боевыми каталогами.

## Проверка Reloader

В `checks/reload-demo.yaml` лежит демонстрационный `Deployment` с аннотацией
`reloader.stakater.com/auto: "true"`. Вместо самих секретов он печатает в логи
первые 12 символов их SHA-256 — после изменения секрета в Vault и `force-sync`
под должен пересоздаться и вывести новый отпечаток.
