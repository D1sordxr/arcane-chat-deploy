# 4. Redis

Устанавливается чарт `bitnami/redis` версии `28.1.0` (Redis `8.10.1`), образ
прибит по digest в [redis.yaml](../infra/values/redis.yaml).

## Зачем нужен Redis

В `arcane-chat-backend` для доставки событий используется **Redis Streams**: `outbox-processor`
пишет события из таблицы outbox (`XADD` с `MAXLEN ~ 10000`), а каждая реплика
`ws-server` читает поток целиком для fan-out подключённым клиентам. `api` с
Redis не работает.

## Установка

    ./infra/redis.sh

## Ключевые параметры

- `fullnameOverride: redis` — чарт добавляет суффикс роли, поэтому `Service`
  называется `redis-master:6379`.
- `architecture: standalone` — один экземпляр без Sentinel и реплик.
- `auth.existingSecret: redis-auth` (`existingSecretPasswordKey: redis-password`)
  — пароль из Vault через ESO.
- `master.persistence`: `1Gi`, `storageClass: local-path` (`Delete`). Redis
  используется как временный буфер доставки событий; вся история сообщений и
  состояние хранятся в PostgreSQL.
- `master.resourcesPreset: "none"` и явные `resources`: `50m / 48Mi` req,
  `96Mi` lim.
- `master.configuration` (перекрывает дефолты из `commonConfiguration`):
  - `appendonly no` — отключает AOF, чтобы не нагружать HDD 5400 RPM частыми
    `fsync`.
  - `save 300 10` и `save 60 1000` — редкие RDB-снимки.
  - `maxmemory 64mb` — с запасом внутри лимита `96Mi`.
  - `maxmemory-policy noeviction` — при переполнении Redis вернёт ошибку на
    запись вместо того, чтобы целиком вытеснить ключ потока `chat:events`
    (`outbox-processor` просто повторит отправку).

## Проверка

Чарт не кладёт пароль в `REDIS_PASSWORD` внутри пода (используются файлы).
Проверка отказа без пароля (`NOAUTH`) и успешного `PING` → `PONG` с паролем по
stdin встроена в `./_verify.sh`.
