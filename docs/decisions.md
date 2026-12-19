# Архитектурные решения

## Префикс `arcane-chat-` в Vault

Vault в `arcane-cluster` общий на весь кластер. Политики и роли названы с
префиксом `arcane-chat-` (`arcane-chat-api`, `arcane-chat-ws-server` и т.д.),
чтобы избежать пересечений с другими приложениями.

## Отдельный путь `postgres-admin` и общий путь `jwt`

В Vault KV v2 политики применяются к пути, а не к отдельному ключу.

- `POSTGRES_ADMIN_PASSWORD` вынесен в `secret/arcane-chat/postgres-admin`
  отдельно от `secret/arcane-chat/postgres` (`POSTGRES_PASSWORD` пользователя
  `chat`). Так `api` и `outbox-processor` физически не могут прочитать пароль
  суперюзера.
- `JWT_SECRET_KEY` вынесен в `secret/arcane-chat/jwt`, потому что его читают два
  сервиса: `api` (выпуск и проверка) и `ws-server` (проверка при апгрейде WS).
  При этом `ws-server` не получает доступа к `postgres` и `minio`.

## Разделение `migrate` (`postgres`) и приложений (`chat`)

Миграции запускаются от `postgres` (отдельные SA, политика `arcane-chat-migrate`,
`SecretStore` `vault-migrate`, `ExternalSecret` `migrate`), а `api` и
`outbox-processor` работают от `chat` только с DML-правами. Права выдаются один
раз при инициализации БД через `primary.initdb.scripts` и
`ALTER DEFAULT PRIVILEGES`, без правок в SQL-миграциях `arcane-chat-backend`.

Цена: `Job` миграций использует пароль суперюзера, а `initdb.scripts` срабатывает
только на пустом PVC. Альтернатива (запускать `migrate` от `chat`) проще, но
оставляет приложению права `DROP`/`ALTER TABLE`.

## `HTTP_ALLOWED_ORIGINS` в `deploy.env`, а не в Vault

Имя хоста tailnet не является секретом — его скрытие нужно для публичной
гигиены git. Хранить его в Vault значило бы размывать границу между секретами и
конфигурацией. По аналогии с `cluster.env` в `arcane-cluster` используется
gitignored `deploy.env` с публичным шаблоном `deploy.env.example`.

## `local-path` для Redis и `local-path-retain` для Postgres и MinIO

PostgreSQL и MinIO хранят единственную копию данных пользователей (сообщения и
голосовые) — для них обязателен `local-path-retain`. Redis хранит только
ограниченный поток доставки (`chat:events`, `MAXLEN ~ 10000`), поэтому для него
достаточно `local-path` (`Delete`).

## Отключение `resourcesPreset` и `minio.console`

Воркер `k8s-w1` имеет ~1.6 GiB свободной RAM под нагрузки и HDD 5400 RPM.
Дефолтные пресеты Bitnami подбираются без учёта этого бюджета, поэтому везде
выставлен `resourcesPreset: "none"` и явные `requests`/`limits` по памяти.
Веб-консоль MinIO отключена, чтобы не тратить лишние 64–128 MiB на редкий UI.

## Приватный `ghcr.io` и `imagePullSecret` через `arcane-chat-infra`

Хотя исходники `arcane-chat-backend` и `arcane-chat-frontend` открыты, пакеты `ghcr.io` оставлены
приватными, чтобы отработать и закрепить стандартную продакшн-схему с
`imagePullSecret` (`kubernetes.io/dockerconfigjson` через Vault + ESO). Путь
`secret/data/arcane-chat/ghcr` выдан роли `arcane-chat-infra`, а не сервисам:
`kubelet` подхватывает `ghcr-auth` при скачивании образа, а сами поды не имеют
доступа к GitHub PAT.

## `outbox-processor` без probes и со стратегией `Recreate`

Бинарь `cmd/outbox-processor` не поднимает HTTP/gRPC-сервер, а образ собран
`FROM scratch` (без shell для `exec`-проб). Добавлять фиктивный порт только
ради пробы в манифестах нельзя — до появления health-эндпоинта в backend
контроль опирается на статус процесса (`packages/app` завершает под при ошибке).
Стратегия `Recreate` исключает одновременную работу двух реплик-поллеров во
время обновления.

## Разделение `_verify.sh` и `apps/_verify.sh`

Корневой `./_verify.sh` проверяет только инфраструктурный слой (namespace, SA,
базовые секреты, Postgres, Redis, MinIO), чтобы его можно было прогонять с
`0 fail` ещё до создания GHCR-токена и выкатки приложений. Слой приложений и
`ghcr-auth` проверяется отдельно через `./apps/_verify.sh`.
