# 7. Backend и Gateway API

На этом шаге накатываются миграции БД и запускаются три сервиса backend
(`api`, `ws-server`, `outbox-processor`) за общим `Gateway`
`traefik/traefik-gateway`.

## Сборка и публикация образов

В `arcane-chat-backend` добавлен workflow `.github/workflows/images.yml`. При
пуше в `main` или тега `v*` он собирает матрицу из четырёх `linux/amd64`-образов
(`FROM scratch`, `USER 65532:65532`) и пушит их в `ghcr.io`:

- `ghcr.io/d1sordxr/arcane-chat-api`
- `ghcr.io/d1sordxr/arcane-chat-ws-server`
- `ghcr.io/d1sordxr/arcane-chat-outbox-processor`
- `ghcr.io/d1sordxr/arcane-chat-migrate`

Каждой сборке назначаются теги `sha-<7 символов коммита>`, semver (для `v*`) и
`latest` (для `main`). В манифестах `apps/` образы прибиваются по
неизменяемому `sha-...` тегу с `imagePullPolicy: IfNotPresent`.

## Заполнить `HTTP_ALLOWED_ORIGINS`

Открой локальный `deploy.env` (не коммитится) и замени плейсхолдер на реальный
HTTPS-origin воркера **без** завершающего слэша:

    HTTP_ALLOWED_ORIGINS=https://<worker>.<tailnet>.ts.net

Скрипт `apps/_apply-origin.sh` создаёт `ConfigMap` `origin-config` с
`HTTP_ALLOWED_ORIGINS` и выведенными из него `MINIO_PUBLIC_ENDPOINT`
(`<host>:8443`) и `MINIO_PUBLIC_USE_SSL` (`true`), не таща `KUBE_CONTEXT` в
поды. Заполнение `HTTP_ALLOWED_ORIGINS` обязательно для `ws-server`: браузер
всегда отправляет заголовок `Origin` при WebSocket upgrade, даже на
same-origin, и без совпадения сервер отвечает `403`.

## Развёртывание

    ./apps/_apply-all.sh

Что выполняется по порядку:

1. Проверка наличия `secret/ghcr-auth`.
2. `apps/_apply-sa.sh` — `ServiceAccount`'ы.
3. `apps/_apply-origin.sh` — `ConfigMap` `origin-config` из `deploy.env`.
4. Применение `apps/configmap-*.yaml` (`infra`, `api`, `ws-server`,
   `outbox-processor`, `migrate`).
5. `apps/_migrate.sh` — пересоздаёт `Job` `migrate` (объект `Job` неизменяем),
   ждёт `Complete` и печатает логи `goose`.
6. Применение `api.yaml`, `ws-server.yaml`, `outbox-processor.yaml`,
   `frontend.yaml`, `httproute-web.yaml`, `httproute-minio.yaml` и ожидание
   `rollout status` (подробнее про фронтенд и голосовые —
   [08-frontend](08-frontend.md), [09-voice](09-voice.md)).

## Особенности подов

- Все поды запускаются с `runAsNonRoot: true`, `65532:65532`,
  `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`,
  `capabilities.drop: [ALL]`, `seccompProfile: RuntimeDefault`,
  `enableServiceLinks: false`, `automountServiceAccountToken: false` и
  `emptyDir` на `/tmp` (`16Mi`).
- На всех трёх `Deployment` включён `reloader.stakater.com/auto: "true"`.
- У `api` и `ws-server` настроены `startupProbe`, `readinessProbe` и
  `livenessProbe` на `GET /healthz`.
- На `api` включён in-memory per-IP rate limiter (token bucket) на
  `POST /v1/auth/login` и `POST /v1/auth/register` (`AUTH_RATE_LIMIT_REQUESTS=10`,
  `AUTH_RATE_LIMIT_WINDOW=1m`, `AUTH_RATE_LIMIT_TRUST_PROXY=true`). При превышении
  возвращается `429 Too Many Requests` с `Retry-After` и CORS/request-id
  заголовками; размер таблицы клиентов ограничен сверху (`10000`), чтобы
  подмена заголовков не раздувала память пода.
- У `outbox-processor` нет HTTP/gRPC-сервера, а образ собран `FROM scratch`
  (без shell), поэтому probes у него отсутствуют до добавления health-эндпоинта
  в коде. Стратегия обновления — `Recreate`, чтобы при выкатке два процесса не
  конкурировали за чтение outbox-таблицы. Доставка событий разбуживается через
  PostgreSQL `LISTEN/NOTIFY` (`pg_notify('outbox_events', '')` внутри транзакции
  `OutboxStore.Save`), поэтому `OUTBOX_POLL_INTERVAL` увеличен до `10s` как
  страховочный fallback — это почти убирает фоновые запросы к HDD 5400 RPM в
  простое и снижает задержку доставки до миллисекунд. Раз в час
  (`OUTBOX_CLEANUP_INTERVAL=1h`) батчами по `1000` удаляются `processed`-строки
  старше `OUTBOX_CLEANUP_RETENTION=24h`.

## Внешний вход (`HTTPRoute`)

[httproute-web.yaml](../apps/httproute-web.yaml) (`gateway.networking.k8s.io/v1`)
привязан к `traefik/traefik-gateway` (`sectionName: web`, `hostnames` опущен):

- `PathPrefix /v1` → `api:8080`
- `Exact /ws` → `ws-server:8081`
- `PathPrefix /` → `frontend:8080` (подробнее — [08-frontend](08-frontend.md))

Эндпоинт `/healthz` и внутренний gRPC-порт `api:9090` наружу не публикуются.

## Проверка

    ./apps/_verify.sh

Скрипт read-only и **не печатает** значения `HTTP_ALLOWED_ORIGINS` и
`MINIO_PUBLIC_ENDPOINT` (имя tailnet не утечёт при копировании вывода).
Проверяет:

- `externalsecret/ghcr` (`SecretSynced`) и тип `secret/ghcr-auth` (`dockerconfigjson`);
- наличие всех 6 `ConfigMap` (включая заполненный `origin-config` с `MINIO_PUBLIC_ENDPOINT` и `MINIO_PUBLIC_USE_SSL`);
- таблицу `goose_db_version` от имени пользователя `chat` (подтверждает и накат
  миграций, и работу `ALTER DEFAULT PRIVILEGES`);
- готовность `api`, `ws-server`, `outbox-processor`, `frontend` и порты `Service` (плюс отсутствие `8081` в `Service/frontend`);
- `HTTPRoute` `arcane-chat-web` и `arcane-chat-minio` (`Accepted=True`, `ResolvedRefs=True`);
- внешние HTTPS-запросы на `:443` (`GET /` → `200`, `GET /v1/auth/me` → `401`, `GET /healthz` → `404`) и `:8443` (голосовые и изоляция `backups`, подробнее — [09-voice](09-voice.md), [10-backups](10-backups.md)).
