# Архитектурные решения

## Префикс `arcane-chat-` в Vault

Vault в `arcane-cluster` общий на весь кластер. Политики и роли названы с
префиксом `arcane-chat-` (`arcane-chat-api`, `arcane-chat-ws-server` и т.д.),
чтобы избежать пересечений с другими приложениями.

## Внутрикластерный TLS для Vault и локальный `ConfigMap` `vault-ca`

Все `SecretStore` подключаются к Vault по `https://vault.vault.svc:8200` и
ссылаются на локальный `ConfigMap` `vault-ca` (ключ `ca.crt`) через
`caProvider` без поля `namespace`.

- Admission webhook ESO запрещает кросс-namespace ссылки в `caProvider` у
  namespaced `SecretStore`, поэтому `vault/vault-ca` копируется в `arcane-chat`
  в начале `./secrets/_apply.sh`.
- Inline `caBundle` в git не используется: репозиторий остаётся независимым от
  конкретного корневого CA кластера, а ротация CA сводится к повторному запуску
  `./secrets/_apply.sh`.
- Все скрипты внутри `vault-0` работают по `https://127.0.0.1:8200` с
  `VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt` без `-tls-skip-verify`.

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
базовые секреты, Postgres, Redis, MinIO, `CronJob` бэкапов и приватность бакета
`backups`), чтобы его можно было прогонять с `0 fail` ещё до создания
GHCR-токена и выкатки приложений. Слой приложений, `ghcr-auth` и маршруты
голосовых проверяются отдельно через `./apps/_verify.sh`.

## Голосовые через `:8443`, офлайн-подпись и `s3:GetObject`-only

- **Офлайн SigV4 с явным `MINIO_REGION`:** `api` держит два клиента MinIO —
  внутренний (`minio:9000`) для health-check и `minioSigner` с
  `MINIO_PUBLIC_ENDPOINT` (`<host>:8443`) и явным `Region: us-east-1`. Без
  явного `Region` библиотека `minio-go` при подписи ссылки пытается
  выполнить `GET /voices?location=` к внешнему адресу, которого нет в CoreDNS
  кластера.
- **Вывод `:8443` из `HTTP_ALLOWED_ORIGINS` и `VITE_MEDIA_BASE_URL=":8443/voices"`:**
  позволяет не дублировать tailnet-хост в `deploy.env` и не впекать его в образ
  фронтенда.
- **Ограничение поверхности на двух уровнях:** `httproute-minio.yaml` проксирует
  только `PathPrefix /voices` (блокируя `/minio/v2/metrics/*`, `/minio/health/*`
  и другие бакеты вроде `backups` на Traefik), а политика бакета в MinIO выдаёт
  анонимно только `s3:GetObject` на `voices/*` (запрещая `s3:ListBucket`).
  Это закрывает чтение голосовых внутри tailnet без изменения контракта
  `arcane-chat-contracts`; для публичного интернета потребуется presigned `GET`
  и расширение контракта.

## Бэкапы Postgres через initContainer + `mc rm` вместо сторонних образов и ILM

- **Два уже прибитых образа (`bitnami/postgresql` + `bitnamilegacy/minio`):**
  `pg_dump` гарантированно совпадает по мажорной версии с PostgreSQL 18, а оба
  образа уже закешированы на воркере и работают под `1001:1001` с
  `readOnlyRootFilesystem: true`.
- **Ротация через `mc rm --older-than 14d` после успешного `mc cp`:** вместо
  слепого server-side ILM старые дампы удаляются только после того, как свежий
  дамп прошёл `pg_restore --list`, загрузился и подтвердился через `mc stat`.
  Если кластер выключен на пару недель, последний рабочий бэкап не протухнет.

## Rate limiting в `api`, `LISTEN/NOTIFY` и очистка `outbox`

- **Per-IP token bucket в HTTP gateway `api`:** защищает `POST /v1/auth/login`
  и `POST /v1/auth/register` независимо от типа ingress/proxy, работает без
  дополнительных CRD Traefik, ограничен по памяти (`10000` ключей) и возвращает
  стандартный JSON + `Retry-After` с сохранённым `Access-Control-Allow-Origin`.
- **Транзакционный `pg_notify` + `LISTEN` с `10s` fallback:** `OutboxStore.Save`
  делает `INSERT` и `SELECT pg_notify('outbox_events', '')` одним CTE-запросом —
  уведомление уходит строго после `COMMIT` и без лишнего round-trip. Выделенное
  соединение `OutboxListener` автоматически переподключается при обрыве, а
  редкий тикер (`10s`) страхует доставку и бережёт HDD.
- **Батчевая очистка `processed`-строк:** отдельный компонент `outbox.Cleaner`
  удаляет обработанные записи старше `24h` порциями по `1000` по частичному
  индексу `idx_outbox_processed_updated_at`, не создавая долгих блокировок и
  всплесков WAL.
