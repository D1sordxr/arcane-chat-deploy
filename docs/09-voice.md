# 9. Голосовые сообщения (MinIO `:8443`)

Голосовые сообщения работают напрямую между браузером и MinIO через отдельный
listener `Gateway` `traefik/traefik-gateway` (`sectionName: alt`, порт `:8443`),
не прогоняя аудиопоток через `api`.

## Поток данных

1. Браузер записывает аудио (`MediaRecorder`) и вызывает
   `POST /v1/chats/{chat_id}/voice-uploads`.
2. `api` генерирует `object_key` (`<chat_id>/<uuid>`) и локально (офлайн)
   подписывает presigned `PUT`-URL на `https://<worker>.<tailnet>.ts.net:8443/voices/<object_key>`.
   В подпись входят `Content-Type` и `Content-Length`, поэтому файл другого типа
   или размера MinIO отклоняет с `403`.
3. Браузер делает CORS preflight `OPTIONS` и загружает файл напрямую `PUT` на
   `:8443`, после чего сохраняет метаданные через `POST /v1/chats/{chat_id}/voice-messages`.
4. Плеер воспроизводит аудио через `GET https://<worker>.<tailnet>.ts.net:8443/voices/<object_key>`.

## Что настроено в трёх репозиториях

- **Backend (`arcane-chat-backend`, начиная с `sha-1d3f706`, сейчас `sha-3084935`):**
  - Внутренний клиент `minioConn` (`MINIO_ENDPOINT=minio:9000`, `MINIO_USE_SSL=false`)
    остался для health-check (`ListBuckets`) внутри кластера.
  - Отдельный `minioSigner` читает `MINIO_PUBLIC_ENDPOINT`, `MINIO_PUBLIC_USE_SSL`
    и `MINIO_REGION` (по умолчанию `us-east-1`). Явно заданный `Region`
    запрещает `minio-go` ходить по сети на `GET /voices?location=` при подписи —
    SigV4 вычисляется офлайн без DNS-зависимости от tailnet внутри пода.
- **Frontend (`arcane-chat-frontend`, `sha-764a3e8`):**
  - В `Dockerfile` впечён относительный по хосту `VITE_MEDIA_BASE_URL=":8443/voices"`.
  - В рантайме `resolveMediaBaseUrl` разворачивает его в
    `${window.location.protocol}//${window.location.hostname}:8443/voices` —
    имя tailnet по-прежнему не попадает в образ.
- **Deploy (`arcane-chat-deploy`):**
  - [apps/_apply-origin.sh](../apps/_apply-origin.sh) вычисляет из
    `HTTP_ALLOWED_ORIGINS` значения `MINIO_PUBLIC_ENDPOINT` (`<host>:8443`) и
    `MINIO_PUBLIC_USE_SSL` (`true`) и кладёт их в `ConfigMap` `origin-config`
    (при необходимости обе переменные можно переопределить в локальном `deploy.env`).
  - [apps/httproute-minio.yaml](../apps/httproute-minio.yaml) привязан к
    `traefik/traefik-gateway` (`sectionName: alt`) и проксирует **только**
    `PathPrefix /voices` → `minio:9000`. Остальные пути (`/`, `/minio/health/*`,
    `/minio/v2/metrics/*` и другие бакеты вроде `backups`) возвращают `404` на
    уровне Traefik.
  - [infra/values/minio.yaml](../infra/values/minio.yaml) пробрасывает
    `MINIO_API_CORS_ALLOW_ORIGIN` из `origin-config` (`HTTP_ALLOWED_ORIGINS`,
    `optional: true`) и вешает аннотацию `configmap.reloader.stakater.com/reload: "origin-config"`,
    чтобы Reloader автоматически перезапускал MinIO при смене origin.
  - [infra/minio.sh](../infra/minio.sh) после `rollout status` применяет через
    `mc anonymous set-json` политику, разрешающую **только** `s3:GetObject` на
    `arn:aws:s3:::voices/*` (без `s3:ListBucket` — `GET /voices` отвечает `403`,
    а другие бакеты остаются закрыты).

## Включить порт `:8443` на воркере (`tailscale serve`)

По контракту `arcane-cluster` (`10-gateway.md`) listener `alt` слушает
`NodePort 30081`. Выполни на воркере `k8s-w1`:

    sudo tailscale serve --bg --https=8443 http://127.0.0.1:30081
    tailscale serve status

Убедись, что оба порта (`:443` → `30080`, `:8443` → `30081`) отмечены как
`(tailnet only)`.

## Порядок развёртывания

После публикации актуальных образов backend (`sha-3084935`) и frontend
(`sha-764a3e8`) в `ghcr.io`:

    ./apps/_apply-origin.sh
    ./infra/minio.sh
    ./apps/_apply-all.sh
    ./apps/_verify.sh

Примечание: при обновлении `minio` (`updateStrategy: Recreate`) в логах `api` может
появиться `MinIO health check failed` от 30-секундной проверки `ListBuckets`. Начиная
с `sha-7e6d8e8` под из-за этого не перезапускается: процесс останавливает только
сбой проверки при старте. Более старые образы могут один раз перезапуститься.

## Проверка

`./apps/_verify.sh` проверяет дополнительно:

- наличие `MINIO_PUBLIC_ENDPOINT` и `MINIO_PUBLIC_USE_SSL` в `origin-config`;
- `httproute/arcane-chat-minio` (`Accepted=True`, `ResolvedRefs=True`);
- `GET https://<worker>.<tailnet>.ts.net:8443/voices` → `403` (листинг бакета запрещён);
- `GET https://<worker>.<tailnet>.ts.net:8443/minio/health/live` → `404` (служебные пути не проксируются);
- `OPTIONS https://<worker>.<tailnet>.ts.net:8443/voices/cors-probe` с `Origin` и
  `Access-Control-Request-Method: PUT` → `200`/`204` и точное совпадение
  `Access-Control-Allow-Origin` с `HTTP_ALLOWED_ORIGINS` (а не `*`).

## Ограничения безопасности

Политика `s3:GetObject` на `voices/*` означает, что любой участник tailnet,
знающий точный UUID-ключ `<chat_id>/<voice_id>`, может скачать объект без
дополнительного токена (перебор списка файлов при этом закрыт: `403`). Для
текущей модели доступа внутри личного tailnet этого достаточно и не требует
менять контракт `arcane-chat-contracts`. При выходе в публичный интернет чтение
голосовых стоит перевести на presigned `GET` (расширение контракта) и закрыть
анонимный `GetObject` на бакете.
