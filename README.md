# arcane-chat-deploy

Декларативный деплой и автоматизация для **Arcane Chat** на готовом
Kubernetes-кластере [arcane-cluster](https://github.com/D1sordxr/arcane-cluster).

Часть экосистемы **Arcane Chat**: [Cluster](https://github.com/D1sordxr/arcane-cluster) ·
[Contracts](https://github.com/D1sordxr/arcane-chat-contracts) ·
[Backend](https://github.com/D1sordxr/arcane-chat-backend) ·
[Frontend](https://github.com/D1sordxr/arcane-chat-frontend) · **Deploy**.

Репозиторий следует соглашениям `arcane-cluster`: никаких секретов, реальных
IP и имён tailnet в git, никаких комментариев в скриптах и манифестах,
прибитые версии Helm-чартов и образов, защита каждого скрипта проверкой
контекста kubeconfig и подробные пошаговые пояснения в [docs/](docs/).

## Ключевой принцип

Приложение ничего не знает про Vault — оно читает конфигурацию только из
переменных окружения. Секретная часть хранится в Vault (KV v2) и доставляется
в обычные Kubernetes `Secret` через External Secrets Operator (ESO), несекретная
лежит в `ConfigMap`, а хост tailnet хранится локально в gitignored `deploy.env`.
Одни и те же бинари одинаково запускаются локально и в кластере.

    Vault (KV v2, standalone)
        │  kubernetes auth (отдельная роль и политика на сервис)
        ▼
    External Secrets Operator (SecretStore → ExternalSecret)
        │
        ▼
    Kubernetes Secret  +  ConfigMap  ──►  Поды (envFrom / existingSecret / imagePullSecrets)
        │
        └── Reloader (reloader.stakater.com/auto: "true") перезапускает Deployment при обновлении

## Зависимости от кластера

Репозиторий не устанавливает сам Kubernetes, CNI, StorageClass, Vault, ESO,
Reloader, `metrics-server` и Traefik — он опирается строго на контракт
`arcane-cluster`:

- выделенный контекст kubeconfig (`homelab`);
- `local-path` (`Delete`, default) и `local-path-retain` (`Retain`);
- Vault (`standalone`, `http://vault.vault.svc:8200`) с включёнными `secret/`
  (KV v2) и `kubernetes/` auth;
- ESO с API `external-secrets.io/v1` и Reloader с аннотацией
  `reloader.stakater.com/auto: "true"`;
- Gateway API (`gateway.networking.k8s.io/v1`), `Gateway` `traefik/traefik-gateway`
  (`sectionName: web` на `:443` и `sectionName: alt` на `:8443`, TLS через
  `tailscale serve`);
- образы приложений из приватного registry `ghcr.io` (через `imagePullSecret`).

Подробно — [00-prerequisites](docs/00-prerequisites.md).

## Порядок развёртывания

Скопируй шаблон локальной конфигурации (`deploy.env` в `.gitignore`):

    cp deploy.env.example deploy.env

Переключи контекст `kubectl` на целевой кластер (`KUBE_CONTEXT` из `deploy.env`):

    kubectl config use-context homelab

| Шаг | Что делает | Документ |
|---|---|---|
| 0. Подготовка | Контракт кластера, утилиты, `deploy.env`, защита контекста | [00-prerequisites](docs/00-prerequisites.md) |
| 1. Namespace и Vault | Namespace `arcane-chat`, SA, политики/роли и генерация секретов | [01-namespace-and-vault](docs/01-namespace-and-vault.md) |
| 2. External Secrets | `SecretStore`, `ExternalSecret`, тест изоляции между ролями | [02-external-secrets](docs/02-external-secrets.md) |
| 3. PostgreSQL | Чарт `bitnami/postgresql` `18.11.1`, `local-path-retain`, DDL/DML | [03-postgres](docs/03-postgres.md) |
| 4. Redis | Чарт `bitnami/redis` `28.1.0`, `local-path`, Streams, лимит памяти | [04-redis](docs/04-redis.md) |
| 5. MinIO | Чарт `bitnami/minio` `17.0.21`, `bitnamilegacy`, `local-path-retain`, без консоли | [05-minio](docs/05-minio.md) |
| 6. Приватный `ghcr.io` | GitHub PAT (`read:packages`), `vault/_set-ghcr.sh`, `ghcr-auth` | [06-registry](docs/06-registry.md) |
| 7. Backend и Gateway API | `origin-config`, миграции, `api`, `ws-server`, `outbox-processor`, `HTTPRoute` | [07-backend](docs/07-backend.md) |
| 8. Frontend (SPA) | `nginx-unprivileged`, `apps/frontend.yaml`, маршрут `/` в `HTTPRoute` | [08-frontend](docs/08-frontend.md) |

Инфраструктурный слой (шаги 1–5):

    ./_apply-all.sh
    ./_verify.sh

Backend (после публикации образов в `ghcr.io`, настройки `vault/_set-ghcr.sh` и
заполнения `HTTP_ALLOWED_ORIGINS` в `deploy.env`):

    ./apps/_apply-all.sh
    ./apps/_verify.sh

## Бюджет памяти

Рабочие поды живут на одном воркере (`k8s-w1`: 4 vCPU, ~2.6 GiB RAM, ~1.6 GiB
свободно под нагрузки, HDD 5400 RPM). У всех Bitnami-чартов отключён
`resourcesPreset` и заданы явные лимиты памяти; `limits.cpu` намеренно не
ставятся, чтобы избежать лишнего CFS-троттлинга.

| Компонент | `requests.cpu` | `requests.memory` | `limits.memory` | Примечание |
|---|---:|---:|---:|---|
| `postgres` | `100m` | `192Mi` | `384Mi` | `local-path-retain` |
| `redis` | `50m` | `48Mi` | `96Mi` | `local-path` |
| `minio` | `100m` | `192Mi` | `384Mi` | `local-path-retain`, без консоли |
| `api` (×1) | `50m` | `32Mi` | `128Mi` | `GOMEMLIMIT=100MiB` |
| `ws-server` (×1) | `25m` | `24Mi` | `96Mi` | `GOMEMLIMIT=72MiB` |
| `outbox-processor` (×1) | `25m` | `24Mi` | `64Mi` | `GOMEMLIMIT=48MiB` |
| `frontend` (×1) | `20m` | `16Mi` | `64Mi` | `nginx-unprivileged:1.28-alpine` |
| **Итого постоянно** | **370m** | **528Mi** | **1216Mi** | **~1.19 GiB** |
| `migrate` (Job, разово) | `50m` | `32Mi` | `128Mi` | `ttlSecondsAfterFinished: 600` |

## Структура

    deploy.env.example    шаблон локальных переменных; deploy.env не коммитится
    _apply-all.sh         единый запуск инфры: namespace, SA, Vault, ESO, infra
    _verify.sh            read-only проверка инфры, прав Postgres и Redis
    lib/
      env.sh              загрузка deploy.env и проверка обязательных переменных
      guard.sh            отказ при несовпадении kubectl current-context и KUBE_CONTEXT
    namespace/            namespace arcane-chat и _apply.sh
    vault/
      _run.sh             передача VAULT_TOKEN по stdin в vault-0 (не светится в ps)
      _set-ghcr.sh        запись GHCR username/token в secret/arcane-chat/ghcr по stdin
      policies.sh         5 политик и 5 ролей с префиксом arcane-chat-
      seed.sh             идемпотентная генерация случайных секретов в KV v2
    secrets/              SecretStore, ExternalSecret (включая ghcr) и _apply.sh
    infra/
      _apply-all.sh       последовательная установка Postgres, Redis, MinIO
      postgres.sh         helm upgrade --install --version 18.11.1
      redis.sh            helm upgrade --install --version 28.1.0
      minio.sh            helm upgrade --install --version 17.0.21
      values/             values-файлы чартов (postgres.yaml, redis.yaml, minio.yaml)
    apps/
      _apply-all.sh       SA, origin-config, ConfigMap'ы, миграции, backend, HTTPRoute
      _apply-sa.sh        применение ServiceAccount'ов
      _apply-origin.sh    создание origin-config из HTTP_ALLOWED_ORIGINS в deploy.env
      _migrate.sh         перезапуск Job migrate и ожидание Complete
      _verify.sh          read-only проверка ghcr-auth, миграций, подов и HTTPRoute
      serviceaccounts.yaml
      configmap-*.yaml
      job-migrate.yaml
      api.yaml
      ws-server.yaml
      outbox-processor.yaml
      frontend.yaml
      httproute-web.yaml
    checks/               одноразовые проверочные манифесты (изоляция, пробы, Reloader)
    docs/                 пошаговая документация, decisions и troubleshooting

## Соглашения

- **Точки входа начинаются с `_`.** Скрипты вроде `_apply-all.sh`, `_apply.sh`,
  `_run.sh`, `_set-ghcr.sh`, `_migrate.sh`, `_verify.sh` предназначены для
  прямого запуска.
- **Каждый скрипт, обращающийся к кластеру, подключает `lib/guard.sh`** и
  передаёт `--context "$KUBE_CONTEXT"` / `--kube-context "$KUBE_CONTEXT"` явно.
- **Секреты не попадают в git и в `ps`.** Токены Vault/GHCR и пароли
  передаются через stdin, а проверочные поды в `checks/` маскируют значения или
  печатают короткий SHA-256-отпечаток.
- **Версии чартов и образов прибиты.** Скрипты повторяемы и не обновляют
  зависимости случайно.
- **Никаких комментариев в скриптах и манифестах** (кроме шебанга). Все
  пояснения живут в [docs/](docs/), правило проверяется в CI.

## Состояние

| Компонент | Состояние |
|---|---|
| `namespace/arcane-chat`, 5 `ServiceAccount` | проверено на `homelab` |
| Vault (`policies.sh`, `seed.sh`) | проверено на `homelab` (5 политик, 5 ролей, 5 секретов) |
| ESO (`SecretStore`, `ExternalSecret`, тест изоляции) | проверено на `homelab` (`5/5 Valid`, `7/7 SecretSynced`, `isolation-test` → `SecretSyncedError`) |
| PostgreSQL `18.11.1`, Redis `28.1.0`, MinIO `17.0.21` | проверено на `homelab` (`_verify.sh`: `43 ok, 0 fail, 0 warn`; `62Mi` / `6Mi` / `74Mi`) |
| Приватный `ghcr.io` (`vault/_set-ghcr.sh`, `externalsecret-ghcr.yaml`) | проверено на `homelab` (`SecretSynced`, `kubernetes.io/dockerconfigjson`) |
| Backend (`migrate`, `api`, `ws-server`, `outbox-processor`, `HTTPRoute`) | проверено на `homelab` (`sha-a401ff5`, миграция `20261217043000`, `apps/_verify.sh`: `20 ok, 0 fail, 0 warn`; `api 5Mi`, `ws-server 2Mi`) |
| Frontend (`nginx-unprivileged`, `/` в `HTTPRoute`) | добавлено, ожидает сборки образа `sha-85f8fc6` и запуска `apps/_apply-all.sh` |
| Голосовые сообщения (`MinIO :8443`, `sectionName: alt`) | следующий этап |

## Дальше

- Запушить `arcane-chat-frontend` для сборки образа `sha-85f8fc6` и выкатить
  (`apps/_apply-all.sh`, затем `apps/_verify.sh`).
- Подключить голосовые сообщения через MinIO (`sectionName: alt`, `:8443`, CORS
  и публичный endpoint подписи presigned PUT в backend).

## Лицензия

MIT, см. [LICENSE](LICENSE).
