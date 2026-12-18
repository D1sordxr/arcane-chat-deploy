# arcane-chat-deploy

Декларативный деплой и автоматизация для **Arcane Chat** на готовом
Kubernetes-кластере [arcane-cluster](https://github.com/D1sordxr/arcane-cluster).

Часть экосистемы **Arcane Chat**: [Cluster](https://github.com/D1sordxr/arcane-cluster) ·
[Contracts](https://github.com/D1sordxr/arcane-chat-contracts) ·
[Backend](https://github.com/D1sordxr/arcane-chat-backend) ·
[Frontend](https://github.com/D1sordxr/arcane-chat-frontend) · **Deploy**.

Репозиторий следует соглашениям `arcane-cluster`: никаких секретов, реальных
IP и имён tailnet в git, никаких комментариев в скриптах и манифестах,
прибитые версии Helm-чартов и digest'ы образов, защита каждого скрипта
проверкой контекста kubeconfig и подробные пошаговые пояснения в [docs/](docs/).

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
    Kubernetes Secret  +  ConfigMap  ──►  Поды (envFrom / existingSecret)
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
- образы приложений из внешнего registry `ghcr.io`.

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

Весь инфраструктурный слой поднимается одной командой (внутри те же шаги в
нужном порядке; `vault/_run.sh` запросит `VAULT_TOKEN` без эха, если Vault
распечатан и токен не передан через env):

    ./_apply-all.sh

Проверить развёрнутую инфраструктуру одной read-only командой:

    ./_verify.sh

## Бюджет памяти

Рабочие поды живут на одном воркере (`k8s-w1`: 4 vCPU, ~2.6 GiB RAM, ~1.6 GiB
свободно под нагрузки, HDD 5400 RPM). У всех Bitnami-чартов отключён
`resourcesPreset` и заданы явные лимиты памяти; `limits.cpu` намеренно не
ставятся, чтобы избежать лишнего CFS-троттлинга.

| Компонент | `requests.cpu` | `requests.memory` | `limits.memory` | StorageClass |
|---|---:|---:|---:|---|
| `postgres` | `100m` | `192Mi` | `384Mi` | `local-path-retain` |
| `redis` | `50m` | `48Mi` | `96Mi` | `local-path` |
| `minio` | `100m` | `192Mi` | `384Mi` | `local-path-retain` |
| **Итого (инфра)** | **250m** | **432Mi** | **864Mi** | |

## Структура

    deploy.env.example    шаблон локальных переменных; deploy.env не коммитится
    _apply-all.sh         единый запуск: namespace, SA, Vault, ESO, infra
    _verify.sh            read-only проверка состояния, прав Postgres и Redis
    lib/
      env.sh              загрузка deploy.env и проверка обязательных переменных
      guard.sh            отказ при несовпадении kubectl current-context и KUBE_CONTEXT
    namespace/            namespace arcane-chat и _apply.sh
    vault/
      _run.sh             передача VAULT_TOKEN по stdin в vault-0 (не светится в ps)
      policies.sh         5 политик и 5 ролей с префиксом arcane-chat-
      seed.sh             идемпотентная генерация случайных секретов в KV v2
    secrets/              SecretStore, ExternalSecret и _apply.sh
    infra/
      _apply-all.sh       последовательная установка Postgres, Redis, MinIO
      postgres.sh         helm upgrade --install --version 18.11.1
      redis.sh            helm upgrade --install --version 28.1.0
      minio.sh            helm upgrade --install --version 17.0.21
      values/             values-файлы чартов (postgres.yaml, redis.yaml, minio.yaml)
    apps/                 ServiceAccount'ы (_apply-sa.sh) и актуальные ConfigMap'ы
    checks/               одноразовые проверочные манифесты (изоляция, пробы, Reloader)
    docs/                 пошаговая документация, decisions и troubleshooting

## Соглашения

- **Точки входа начинаются с `_`.** Скрипты вроде `_apply-all.sh`, `_apply.sh`,
  `_run.sh`, `_verify.sh` предназначены для прямого запуска.
- **Каждый скрипт, обращающийся к кластеру, подключает `lib/guard.sh`** и
  передаёт `--context "$KUBE_CONTEXT"` / `--kube-context "$KUBE_CONTEXT"` явно.
- **Секреты не попадают в git и в `ps`.** Токен Vault и сгенерированные пароли
  передаются через stdin, а проверочные поды в `checks/` маскируют значения или
  печатают короткий SHA-256-отпечаток.
- **Версии чартов и digest'ы образов прибиты.** Скрипты повторяемы и не
  обновляют зависимости случайно.
- **Никаких комментариев в скриптах и манифестах** (кроме шебанга). Все
  пояснения живут в [docs/](docs/), правило проверяется в CI.

## Состояние

| Компонент | Состояние |
|---|---|
| `namespace/arcane-chat`, 5 `ServiceAccount` | проверено на `homelab` |
| Vault (`policies.sh`, `seed.sh`) | проверено на `homelab` (5 политик, 5 ролей, 5 секретов) |
| ESO (`SecretStore`, `ExternalSecret`, тест изоляции) | проверено на `homelab` (`5/5 Valid`, `7/7 SecretSynced`, `isolation-test` → `SecretSyncedError`) |
| PostgreSQL `18.11.1` (`18.6.0`), `local-path-retain` | развёрнут (`1/1 Running`, `61Mi` RAM); проверка ACL `chat` — через `_verify.sh` |
| Redis `28.1.0` (`8.10.1`), `local-path` | развёрнут (`1/1 Running`, `5Mi` RAM); проверка `PING` — через `_verify.sh` |
| MinIO `17.0.21` (`2025.7.23`), `local-path-retain`, без консоли | развёрнут (`1/1 Running`, `64Mi` RAM, бакет `voices` создан) |
| `_apply-all.sh`, `_verify.sh` | добавлены, ожидают прогона |
| `apps/` (`migrate` Job, `api`, `ws-server`, `outbox-processor`, `frontend`, `HTTPRoute`) | следующий этап (после публикации образов в `ghcr.io`) |

## Дальше

- Прогнать `./_verify.sh` на `homelab` (и при необходимости передать владение
  схемой `public` в уже созданном `postgres-0`, см. [03-postgres](docs/03-postgres.md)).
- Настроить публикацию `linux/amd64`-образов `arcane-chat-backend` и
  `arcane-chat-frontend` в `ghcr.io` (и при приватных пакетах добавить
  `imagePullSecret` через Vault + ESO).
- Добавить `Job` миграций, `Deployment`/`Service` для `api`, `ws-server`,
  `outbox-processor`, `frontend` и `HTTPRoute` (`sectionName: web`).
- Подключить голосовые сообщения через MinIO (`sectionName: alt`, `:8443`, CORS
  и публичный endpoint подписи presigned PUT в backend).

## Лицензия

MIT, см. [LICENSE](LICENSE).
