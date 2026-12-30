# Arcane Chat — Deploy

[English](README.md) · Русский

> Декларативный деплой и автоматизация для **Arcane Chat** поверх `arcane-cluster`: политики Vault и генерация секретов KV v2 через External Secrets Operator по внутрикластерному TLS, прибитые Helm-чарты Bitnami (PostgreSQL, Redis, MinIO), ежедневные бэкапы PostgreSQL → MinIO, приватный `ghcr.io`, Go-бэкенд, SPA-фронтенд, голосовые через MinIO `:8443`, маршрутизация Gateway API и 78 read-only проверок.

![Kubernetes](https://img.shields.io/badge/Kubernetes-326CE5?style=flat-square&logo=kubernetes&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-0F1689?style=flat-square&logo=helm&logoColor=white)
![Vault](https://img.shields.io/badge/Vault%20+%20ESO-000000?style=flat-square&logo=vault&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL%2018-4169E1?style=flat-square&logo=postgresql&logoColor=white)
![Redis](https://img.shields.io/badge/Redis%208-DC382D?style=flat-square&logo=redis&logoColor=white)
![MinIO](https://img.shields.io/badge/MinIO-C72E49?style=flat-square&logo=minio&logoColor=white)

Часть экосистемы **Arcane Chat**: [Cluster](https://github.com/D1sordxr/arcane-cluster) · [Contracts](https://github.com/D1sordxr/arcane-chat-contracts) · [Backend](https://github.com/D1sordxr/arcane-chat-backend) · [Frontend](https://github.com/D1sordxr/arcane-chat-frontend) · **Deploy**

Репозиторий следует соглашениям [arcane-cluster](https://github.com/D1sordxr/arcane-cluster): никаких секретов, реальных IP и имён tailnet в git, никаких комментариев в скриптах и манифестах, прибитые версии Helm-чартов и неизменяемые digest/теги образов, защита каждого скрипта проверкой контекста kubeconfig и подробные пошаговые пояснения в [docs/](docs/).

## Ключевой принцип

Приложение ничего не знает про Vault — оно читает конфигурацию только из переменных окружения. Секретная часть хранится в Vault (KV v2) и доставляется в обычные Kubernetes `Secret` через External Secrets Operator (ESO), несекретная лежит в `ConfigMap`, а хост tailnet хранится локально в gitignored `deploy.env`. Одни и те же бинари одинаково запускаются локально и в кластере.

```mermaid
flowchart TD
    V["Vault (KV v2, standalone, TLS)"] -- "kubernetes auth по TLS<br/>отдельная роль и политика на сервис" --> ESO["External Secrets Operator<br/>SecretStore (vault-ca) → ExternalSecret"]
    ESO --> SEC["Kubernetes Secret"]
    CM["ConfigMap"] --> PODS["Поды<br/>envFrom / existingSecret / imagePullSecrets"]
    SEC --> PODS
    SEC -. "reloader.stakater.com/auto: true" .-> REL["Reloader<br/>перезапускает Deployment при обновлении"]
    REL -.-> PODS
```

## Зависимости от кластера

Репозиторий не устанавливает сам Kubernetes, CNI, StorageClass, Vault, ESO, Reloader, `metrics-server` и Traefik — он опирается строго на контракт `arcane-cluster`:

- Выделенный контекст kubeconfig (`homelab`).
- `local-path` (`Delete`, default) и `local-path-retain` (`Retain`).
- Vault (`standalone`, `https://vault.vault.svc:8200`, CA в `ConfigMap` `vault/vault-ca`) с включёнными `secret/` (KV v2) и `kubernetes/` auth.
- ESO с API `external-secrets.io/v1` и Reloader с аннотацией `reloader.stakater.com/auto: "true"`.
- Gateway API (`gateway.networking.k8s.io/v1`), `Gateway` `traefik/traefik-gateway` (`sectionName: web` на `:443` и `sectionName: alt` на `:8443`, TLS через `tailscale serve`).
- Образы приложений из приватного registry `ghcr.io` (через `imagePullSecret` `ghcr-auth`).

Подробно — [00-prerequisites](docs/00-prerequisites.md).

## Порядок развёртывания

Скопируй шаблон локальной конфигурации (`deploy.env` в `.gitignore`):

```bash
cp deploy.env.example deploy.env
```

Переключи контекст `kubectl` на целевой кластер (`KUBE_CONTEXT` из `deploy.env`):

```bash
kubectl config use-context homelab
```

| Шаг | Что делает | Документ |
|---|---|---|
| 0. Подготовка | Контракт кластера, утилиты, `deploy.env`, защита контекста | [00-prerequisites](docs/00-prerequisites.md) |
| 1. Namespace и Vault | Namespace `arcane-chat`, SA, политики/роли и генерация секретов | [01-namespace-and-vault](docs/01-namespace-and-vault.md) |
| 2. External Secrets | Синхронизация `vault-ca`, TLS `SecretStore`, `ExternalSecret`, тест изоляции | [02-external-secrets](docs/02-external-secrets.md) |
| 3. PostgreSQL | Чарт `bitnami/postgresql` `18.11.1` (PG `18.6.0`), `local-path-retain`, DDL/DML | [03-postgres](docs/03-postgres.md) |
| 4. Redis | Чарт `bitnami/redis` `28.1.0` (Redis `8.10.1`), `local-path`, Streams, лимит памяти | [04-redis](docs/04-redis.md) |
| 5. MinIO | Чарт `bitnami/minio` `17.0.21` (MinIO `2025.7.23`), `bitnamilegacy`, `local-path-retain`, без консоли | [05-minio](docs/05-minio.md) |
| 6. Приватный `ghcr.io` | GitHub PAT (`read:packages`), `vault/_set-ghcr.sh`, `ghcr-auth` | [06-registry](docs/06-registry.md) |
| 7. Backend и Gateway API | `origin-config`, миграции, `api`, `ws-server`, `outbox-processor`, `HTTPRoute` | [07-backend](docs/07-backend.md) |
| 8. Frontend (SPA) | `nginx-unprivileged`, `apps/frontend.yaml`, маршрут `/` в `HTTPRoute` | [08-frontend](docs/08-frontend.md) |
| 9. Голосовые сообщения | MinIO `:8443` (`sectionName: alt`), CORS, политика `s3:GetObject`, офлайн SigV4 | [09-voice](docs/09-voice.md) |
| 10. Бэкапы PostgreSQL | Ежедневный `CronJob` (`pg_dump -Fc` → приватный бакет `backups`, ротация 14д) | [10-backups](docs/10-backups.md) |

Инфраструктурный слой (шаги 1–5 + 10; `46` read-only проверок):

```bash
./_apply-all.sh
./_verify.sh
```

Приложения — backend, frontend и голосовые (шаги 7–9, после публикации образов в `ghcr.io`, настройки `vault/_set-ghcr.sh`, заполнения `HTTP_ALLOWED_ORIGINS` в `deploy.env` и публикации `:8443` через `tailscale serve`; `32` read-only проверки):

```bash
./apps/_apply-all.sh
./apps/_verify.sh
```

В сумме `_verify.sh` (`46`) и `apps/_verify.sh` (`32`) выполняют **78** read-only проверок и не печатают значения `HTTP_ALLOWED_ORIGINS` и `MINIO_PUBLIC_ENDPOINT`.

## Маршрутизация

[apps/httproute-web.yaml](apps/httproute-web.yaml) привязан к `traefik/traefik-gateway` (`sectionName: web`) под единым HTTPS-origin (`https://<worker>.<tailnet>.ts.net`):

- `PathPrefix /v1` → `api:8080`
- `Exact /ws` → `ws-server:8081`
- `PathPrefix /` → `frontend:8080`

[apps/httproute-minio.yaml](apps/httproute-minio.yaml) привязан к `traefik/traefik-gateway` (`sectionName: alt`, `:8443`):

- `PathPrefix /voices` → `minio:9000`

Внутренний gRPC (`api:9090`), пробы `/healthz` (`api`, `ws-server`, `frontend:8081`), служебные пути MinIO `/minio/*` и другие бакеты наружу не публикуются.

## Бюджет памяти

Рабочие поды живут на одном воркере (`4 vCPU`, `~2.6 GiB RAM`, `~1.6 GiB` свободно под нагрузки, HDD 5400 RPM). У всех Bitnami-чартов отключён `resourcesPreset` (`"none"`) и заданы явные лимиты памяти; `limits.cpu` намеренно не ставятся, чтобы избежать лишнего CFS-троттлинга.

| Компонент | `requests.cpu` | `requests.memory` | `limits.memory` | Примечание |
|---|---:|---:|---:|---|
| `postgres` | `100m` | `192Mi` | `384Mi` | `local-path-retain` |
| `redis` | `50m` | `48Mi` | `96Mi` | `local-path` |
| `minio` | `100m` | `192Mi` | `384Mi` | `local-path-retain`, `GOMEMLIMIT=300MiB`, без консоли |
| `api` (×1) | `50m` | `32Mi` | `128Mi` | `GOMEMLIMIT=100MiB` |
| `ws-server` (×1) | `25m` | `24Mi` | `96Mi` | `GOMEMLIMIT=72MiB` |
| `outbox-processor` (×1) | `25m` | `24Mi` | `64Mi` | `GOMEMLIMIT=48MiB`, стратегия `Recreate` |
| `frontend` (×1) | `20m` | `16Mi` | `64Mi` | `nginx-unprivileged:1.28-alpine` |
| **Итого постоянно** | **370m** | **528Mi** | **1216Mi** | **~1.19 GiB** |
| `migrate` (Job, разово) | `50m` | `32Mi` | `128Mi` | `ttlSecondsAfterFinished: 600` |
| `postgres-backup` (CronJob, раз в сутки) | `50m` | `64Mi` | `192Mi` | initContainer `dump` + `upload` (`128Mi` lim) |

## CI

[ci.yml](.github/workflows/ci.yml) запускается на push в `main` и pull request:

- Проверка прав на скрипты (`lib/*.sh` — `0644`, остальные `*.sh` — `0755`).
- Проверка отсутствия комментариев в скриптах и YAML-манифестах.
- Проверка синтаксиса `sh -n` / `bash -n` и `ShellCheck`.
- Парсинг YAML и строгая валидация `kubeconform` (`v0.8.0`) для `namespace/`, `secrets/`, `infra/cronjob-postgres-backup.yaml`, `apps/` и `checks/`.
- Поиск секретов по истории git через `gitleaks` (`8.30.1`).

## Структура

```text
.github/workflows/
  ci.yml                  # линт, парсинг YAML, kubeconform, gitleaks
deploy.env.example        # шаблон локальных переменных; deploy.env не коммитится
_apply-all.sh             # единый запуск инфры: namespace, SA, Vault, ESO, infra
_verify.sh                # read-only проверка инфры, Vault CA/TLS, прав Postgres, Redis и бэкапов (46 проверок)
lib/
  env.sh                  # загрузка deploy.env и проверка обязательных переменных
  guard.sh                # отказ при несовпадении kubectl current-context и KUBE_CONTEXT
namespace/                # namespace arcane-chat и _apply.sh
vault/
  _run.sh                 # передача VAULT_TOKEN по stdin в vault-0 (не светится в ps)
  _set-ghcr.sh            # запись GHCR username/token в secret/arcane-chat/ghcr по stdin
  policies.sh             # 5 политик и 5 ролей с префиксом arcane-chat-
  seed.sh                 # идемпотентная генерация случайных секретов в KV v2 (5 секретов)
secrets/                  # 5 TLS SecretStore (vault-ca), 8 ExternalSecret (включая ghcr) и _apply.sh (синк vault/vault-ca)
infra/
  _apply-all.sh           # последовательная установка Postgres, Redis, MinIO и CronJob бэкапа
  _backup-now.sh          # ручной запуск Job бэкапа и вывод backups/postgres/
  postgres.sh             # helm upgrade --install --version 18.11.1
  redis.sh                # helm upgrade --install --version 28.1.0
  minio.sh                # helm upgrade --install --version 17.0.21 + политики voices/backups
  backup.sh               # применение cronjob-postgres-backup.yaml
  cronjob-postgres-backup.yaml
  values/                 # values-файлы чартов (postgres.yaml, redis.yaml, minio.yaml)
apps/
  _apply-all.sh           # SA, origin-config, ConfigMap'ы, миграции, сервисы, HTTPRoute'ы
  _apply-sa.sh            # применение ServiceAccount'ов
  _apply-origin.sh        # создание origin-config (origin + MinIO public endpoint) из deploy.env
  _migrate.sh             # перезапуск Job migrate и ожидание Complete
  _verify.sh              # read-only проверка ghcr-auth, миграций, подов, HTTPRoute и голосовых (32 проверки)
  serviceaccounts.yaml
  configmap-*.yaml
  job-migrate.yaml
  api.yaml
  ws-server.yaml
  outbox-processor.yaml
  frontend.yaml
  httproute-web.yaml
  httproute-minio.yaml
checks/                   # одноразовые проверочные манифесты (изоляция, пробы, Reloader)
docs/                     # пошаговая документация, decisions и troubleshooting
```

## Соглашения

- **Точки входа начинаются с `_`.** Скрипты вроде `_apply-all.sh`, `_apply.sh`, `_run.sh`, `_set-ghcr.sh`, `_migrate.sh`, `_verify.sh` предназначены для прямого запуска.
- **Каждый скрипт, обращающийся к кластеру, подключает `lib/guard.sh`** и передаёт `--context "$KUBE_CONTEXT"` / `--kube-context "$KUBE_CONTEXT"` явно.
- **Секреты не попадают в git и в `ps`.** Токены Vault/GHCR и пароли передаются через stdin, а проверочные поды в `checks/` маскируют значения или печатают короткий SHA-256-отпечаток.
- **Версии чартов и теги/digest образов прибиты.** Скрипты повторяемы и не обновляют зависимости случайно.
- **Никаких комментариев в скриптах и манифестах** (кроме шебанга). Все пояснения живут в [docs/](docs/), правило проверяется в CI.

## Состояние

| Компонент | Состояние |
|---|---|
| `namespace/arcane-chat`, 5 `ServiceAccount` | проверено на `homelab` |
| Vault (`policies.sh`, `seed.sh`) | проверено на `homelab` (5 политик, 5 ролей, 5 сгенерированных секретов + `ghcr` через `_set-ghcr.sh`; скрипты обновлены под HTTPS / `VAULT_CACERT`) |
| ESO (`SecretStore`, `ExternalSecret`, тест изоляции) | проверено на `homelab` (`vault-ca` синхронизирован, `5/5` Ready по `https://vault.vault.svc:8200`, `7/7` infra `SecretSynced` + `ghcr` = `8/8`, `isolation-test` → `SecretSyncedError`) |
| PostgreSQL `18.11.1`, Redis `28.1.0`, MinIO `17.0.21` | проверено на `homelab` (`_verify.sh`: `46/46`, `0 fail, 0 warn`; `62Mi` / `6Mi` / `74Mi`) |
| Приватный `ghcr.io` (`vault/_set-ghcr.sh`, `externalsecret-ghcr.yaml`) | проверено на `homelab` (`SecretSynced`, `kubernetes.io/dockerconfigjson`) |
| Backend (`migrate`, `api`, `ws-server`, `outbox-processor`, `HTTPRoute`) | проверено на `homelab` (`sha-3084935`, миграция `20261219140000`, все `Deployment` `1/1` Ready; `api 5Mi`, `ws-server 2Mi`, `outbox-processor 2Mi`; auth rate limit `10`/`1m`, `listen_enabled: true` / `poll_interval: 10s` и cleaner проверены на `sha-dbd13b0`, конфигурация с тех пор не менялась) |
| Frontend (`nginx-unprivileged`, `/` в `HTTPRoute`) | проверено на `homelab` (`sha-764a3e8`, `apps/_verify.sh`: `32/32`, `0 fail, 0 warn`; `frontend 5Mi`) |
| Голосовые сообщения (`MinIO :8443`, `sectionName: alt`, `PathPrefix /voices`) | проверено на `homelab` (`GET /voices -> 403`, `OPTIONS PUT -> 204`, запись и воспроизведение в браузере проверены на `sha-3084935`, с подписью типа и размера файла) |
| Бэкапы PostgreSQL → MinIO (`CronJob`) | проверено на `homelab` (`./infra/_backup-now.sh` снял и загрузил `31 KiB`, бакет `backups` приватный, `GET :8443/backups -> 404`) |
| Итого проверок | `78/78` read-only проверок пройдено на `homelab` (`46/46` `_verify.sh` + `32/32` `apps/_verify.sh`, `0 fail, 0 warn`) |

## Дальше

- Лёгкий observability (`/metrics`, `pprof` и компактное хранилище метрик в рамках бюджета RAM воркера).
- Опционально: публичный вход с переводом чтения голосовых на presigned `GET` (расширение `arcane-chat-contracts`).

## Лицензия

MIT, см. [LICENSE](LICENSE).
