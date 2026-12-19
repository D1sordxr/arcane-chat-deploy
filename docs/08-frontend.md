# 8. Frontend (SPA)

Веб-клиент `arcane-chat-frontend` (React 19, TypeScript, Vite 7) собирается в
статический бандл и раздаётся `nginxinc/nginx-unprivileged:1.28-alpine` под тем
же HTTPS-origin, что `/v1` и `/ws` — благодаря этому `HttpOnly; Secure;
SameSite=Lax` cookie работает без CORS.

## Сборка и публикация образа

Workflow `.github/workflows/images.yml` в `arcane-chat-frontend` собирает
multi-stage образ `ghcr.io/d1sordxr/arcane-chat-frontend` под `linux/amd64` с
тегами `sha-<7>`, semver и `latest`:

- Стадия `build` (`node:22-alpine`): `npm ci`, затем `npm run build` с
  `VITE_API_URL=""`, `VITE_WS_URL=""`, `VITE_MEDIA_BASE_URL=":8443/voices"`.
  - Пустой `VITE_API_URL` переключает REST-клиент на относительные запросы
    `/v1/...`.
  - Пустой `VITE_WS_URL` заставляет WS-клиент брать `wss://<window.location.host>/ws`.
  - `VITE_MEDIA_BASE_URL=":8443/voices"` в рантайме разворачивается в
    `${window.location.protocol}//${window.location.hostname}:8443/voices`
    (подробнее — [09-voice](09-voice.md)).
  - Имя tailnet в образ не впекается.
- Финальная стадия (`nginxinc/nginx-unprivileged:1.28-alpine`, `USER 101:101`):
  `nginx` запускается напрямую через `ENTRYPOINT ["nginx", "-g", "daemon off;"]`
  без entrypoint-скриптов, которым нужна запись в `/etc/nginx/conf.d`.

## Два порта `nginx`

- **`:8080`** (в `Service/frontend` и `HTTPRoute` `PathPrefix /`): отдаёт
  статику, SPA fallback (`try_files $uri $uri/ /index.html` для `/login`,
  `/register`, `/chat/:chatId`), долгий кеш `immutable` на `/assets/`,
  `no-cache` на `/index.html`, а на `= /healthz` явно отвечает **`404`**.
- **`:8081`** (только внутри пода, **не** включён в `Service/frontend`): отдаёт
  `200 ok` на `= /healthz` для `startupProbe`, `readinessProbe` и `livenessProbe`
  `kubelet`. Так health-эндпоинт не утекает наружу через `PathPrefix /`.

## Изоляция и ресурсы

- `imagePullSecrets: [ghcr-auth]` — используется тот же `read:packages` PAT, что
  и для backend.
- `runAsNonRoot: true`, `101:101`, `readOnlyRootFilesystem: true`,
  `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`,
  `seccompProfile: RuntimeDefault`, `enableServiceLinks: false`,
  `automountServiceAccountToken: false`.
- Два `emptyDir` (`16Mi` каждый) на `/tmp` (для `nginx.pid` и временных файлов)
  и `/var/cache/nginx`.
- `resources`: `20m / 16Mi` req, `64Mi` lim.

## Развёртывание и проверка

    ./apps/_apply-all.sh
    ./apps/_verify.sh

В `httproute-web.yaml` Gateway API сначала выбирает более специфичные маршруты
(`Exact /ws` и `PathPrefix /v1`), а всё остальное направляет на `frontend:8080`.
`apps/_verify.sh` проверяет `deployment/frontend`, отсутствие порта `8081` в
`Service`, `GET /` → `200`, `GET /v1/auth/me` → `401` и `GET /healthz` → `404`.
