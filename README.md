# Arcane Chat — Deploy

English · [Русский](README.ru.md)

> Declarative Kubernetes deployment and automation for Arcane Chat on top of `arcane-cluster`: Vault policies and seeded KV v2 secrets via External Secrets Operator over in-cluster TLS, pinned Bitnami Helm charts (PostgreSQL, Redis, MinIO), daily PostgreSQL → MinIO backups, private `ghcr.io` pulls, Go backend workloads, SPA frontend, voice messages over MinIO `:8443`, Gateway API routing, and 78 read-only verification checks.

![Kubernetes](https://img.shields.io/badge/Kubernetes-326CE5?style=flat-square&logo=kubernetes&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-0F1689?style=flat-square&logo=helm&logoColor=white)
![Vault](https://img.shields.io/badge/Vault%20+%20ESO-000000?style=flat-square&logo=vault&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL%2018-4169E1?style=flat-square&logo=postgresql&logoColor=white)
![Redis](https://img.shields.io/badge/Redis%208-DC382D?style=flat-square&logo=redis&logoColor=white)
![MinIO](https://img.shields.io/badge/MinIO-C72E49?style=flat-square&logo=minio&logoColor=white)

Part of the **Arcane Chat** ecosystem: [Cluster](https://github.com/D1sordxr/arcane-cluster) · [Contracts](https://github.com/D1sordxr/arcane-chat-contracts) · [Backend](https://github.com/D1sordxr/arcane-chat-backend) · [Frontend](https://github.com/D1sordxr/arcane-chat-frontend) · **Deploy**

Follows the conventions of [arcane-cluster](https://github.com/D1sordxr/arcane-cluster): no secrets, real IPs, or tailnet hostnames in git; no comments in scripts or manifests; pinned Helm chart versions and immutable image digests/tags; kubeconfig context guard on every script; and step-by-step guides in [docs/](docs/) *(in Russian)*.

## Core principle

Applications know nothing about Vault — they read configuration solely from environment variables. Secrets live in Vault (KV v2) and sync into regular Kubernetes `Secret`s through External Secrets Operator (ESO), non-secret config lives in `ConfigMap`s, and the tailnet origin stays locally in gitignored `deploy.env`. The exact same binaries run identically locally and in the cluster.

```mermaid
flowchart TD
    V["Vault (KV v2, standalone, TLS)"] -- "kubernetes auth over TLS<br/>per-service role & policy" --> ESO["External Secrets Operator<br/>SecretStore (vault-ca) → ExternalSecret"]
    ESO --> SEC["Kubernetes Secret"]
    CM["ConfigMap"] --> PODS["Pods<br/>envFrom / existingSecret / imagePullSecrets"]
    SEC --> PODS
    SEC -. "reloader.stakater.com/auto: true" .-> REL["Reloader<br/>restarts Deployment on change"]
    REL -.-> PODS
```

## Cluster dependencies

This repository does not install Kubernetes, CNI, StorageClasses, Vault, ESO, Reloader, `metrics-server`, or Traefik — it relies strictly on the `arcane-cluster` contract:

- Dedicated kubeconfig context (`homelab`).
- `local-path` (`Delete`, default) and `local-path-retain` (`Retain`).
- Vault (`standalone`, `https://vault.vault.svc:8200`, CA in `ConfigMap` `vault/vault-ca`) with `secret/` (KV v2) and `kubernetes/` auth enabled.
- ESO serving `external-secrets.io/v1` and Reloader watching `reloader.stakater.com/auto: "true"`.
- Gateway API (`gateway.networking.k8s.io/v1`), `Gateway` `traefik/traefik-gateway` (`sectionName: web` on `:443` and `sectionName: alt` on `:8443`, TLS via `tailscale serve`).
- Application images from private `ghcr.io` (pulled via `imagePullSecret` `ghcr-auth`).

Details: [00-prerequisites](docs/00-prerequisites.md).

## Deployment order

Copy the local config template (`deploy.env` is gitignored):

```bash
cp deploy.env.example deploy.env
```

Switch `kubectl` to the target context (`KUBE_CONTEXT` in `deploy.env`):

```bash
kubectl config use-context homelab
```

| Step | What it does | Doc |
|---|---|---|
| 0. Prerequisites | Cluster contract, CLI tools, `deploy.env`, context guard | [00-prerequisites](docs/00-prerequisites.md) |
| 1. Namespace & Vault | `arcane-chat` namespace, SAs, policies/roles, seeded secrets | [01-namespace-and-vault](docs/01-namespace-and-vault.md) |
| 2. External Secrets | `vault-ca` sync, TLS `SecretStore`, `ExternalSecret`, role isolation test | [02-external-secrets](docs/02-external-secrets.md) |
| 3. PostgreSQL | `bitnami/postgresql` `18.11.1` (PG `18.6.0`), `local-path-retain`, DDL/DML split | [03-postgres](docs/03-postgres.md) |
| 4. Redis | `bitnami/redis` `28.1.0` (Redis `8.10.1`), `local-path`, Streams, memory cap | [04-redis](docs/04-redis.md) |
| 5. MinIO | `bitnami/minio` `17.0.21` (MinIO `2025.7.23`), `bitnamilegacy`, `local-path-retain`, no console | [05-minio](docs/05-minio.md) |
| 6. Private `ghcr.io` | GitHub PAT (`read:packages`), `vault/_set-ghcr.sh`, `ghcr-auth` | [06-registry](docs/06-registry.md) |
| 7. Backend & Gateway API | `origin-config`, migrations, `api`, `ws-server`, `outbox-processor`, `HTTPRoute` | [07-backend](docs/07-backend.md) |
| 8. Frontend (SPA) | `nginx-unprivileged`, `apps/frontend.yaml`, `/` route in `HTTPRoute` | [08-frontend](docs/08-frontend.md) |
| 9. Voice messages | MinIO `:8443` (`sectionName: alt`), CORS, `s3:GetObject` policy, offline SigV4 | [09-voice](docs/09-voice.md) |
| 10. PostgreSQL backups | Daily `CronJob` (`pg_dump -Fc` → private `backups` bucket, 14-day retention) | [10-backups](docs/10-backups.md) |

Infrastructure layer (steps 1–5 + 10; `46` read-only checks):

```bash
./_apply-all.sh
./_verify.sh
```

Applications — backend, frontend, and voice (steps 7–9, after pushing images to `ghcr.io`, running `vault/_set-ghcr.sh`, setting `HTTP_ALLOWED_ORIGINS` in `deploy.env`, and exposing `:8443` via `tailscale serve`; `32` read-only checks):

```bash
./apps/_apply-all.sh
./apps/_verify.sh
```

Together, `_verify.sh` (`46`) and `apps/_verify.sh` (`32`) run **78** read-only checks without printing `HTTP_ALLOWED_ORIGINS` or `MINIO_PUBLIC_ENDPOINT`.

## Routing

[apps/httproute-web.yaml](apps/httproute-web.yaml) attaches to `traefik/traefik-gateway` (`sectionName: web`) under a single HTTPS origin (`https://<worker>.<tailnet>.ts.net`):

- `PathPrefix /v1` → `api:8080`
- `Exact /ws` → `ws-server:8081`
- `PathPrefix /` → `frontend:8080`

[apps/httproute-minio.yaml](apps/httproute-minio.yaml) attaches to `traefik/traefik-gateway` (`sectionName: alt`, `:8443`):

- `PathPrefix /voices` → `minio:9000`

Internal gRPC (`api:9090`), `/healthz` probes (`api`, `ws-server`, `frontend:8081`), MinIO `/minio/*` health/metrics endpoints, and non-`voices` buckets are not exposed externally.

## Memory budget

Workloads run on a single worker node (`4 vCPU`, `~2.6 GiB RAM`, `~1.6 GiB` free for workloads, HDD 5400 RPM). Every Bitnami chart sets `resourcesPreset: "none"` with explicit memory limits; `limits.cpu` is intentionally omitted to avoid unnecessary CFS throttling.

| Component | `requests.cpu` | `requests.memory` | `limits.memory` | Notes |
|---|---:|---:|---:|---|
| `postgres` | `100m` | `192Mi` | `384Mi` | `local-path-retain` |
| `redis` | `50m` | `48Mi` | `96Mi` | `local-path` |
| `minio` | `100m` | `192Mi` | `384Mi` | `local-path-retain`, `GOMEMLIMIT=300MiB`, no console |
| `api` (×1) | `50m` | `32Mi` | `128Mi` | `GOMEMLIMIT=100MiB` |
| `ws-server` (×1) | `25m` | `24Mi` | `96Mi` | `GOMEMLIMIT=72MiB` |
| `outbox-processor` (×1) | `25m` | `24Mi` | `64Mi` | `GOMEMLIMIT=48MiB`, `Recreate` strategy |
| `frontend` (×1) | `20m` | `16Mi` | `64Mi` | `nginx-unprivileged:1.28-alpine` |
| **Total steady-state** | **370m** | **528Mi** | **1216Mi** | **~1.19 GiB** |
| `migrate` (Job, one-shot) | `50m` | `32Mi` | `128Mi` | `ttlSecondsAfterFinished: 600` |
| `postgres-backup` (CronJob, daily) | `50m` | `64Mi` | `192Mi` | `dump` initContainer + `upload` (`128Mi` lim) |

## CI

[ci.yml](.github/workflows/ci.yml) runs on pushes to `main` and pull requests:

- Script permission checks (`lib/*.sh` `0644`, other `*.sh` `0755`).
- No-comments check on scripts and YAML manifests.
- `sh -n` / `bash -n` syntax checks and `ShellCheck`.
- YAML parsing and strict `kubeconform` (`v0.8.0`) validation across `namespace/`, `secrets/`, `infra/cronjob-postgres-backup.yaml`, `apps/`, and `checks/`.
- Secret scanning across git history with `gitleaks` (`8.30.1`).

## Repository layout

```text
.github/workflows/
  ci.yml                  # lint, YAML parse, kubeconform, gitleaks
deploy.env.example        # local variable template; deploy.env is gitignored
_apply-all.sh             # infra entrypoint: namespace, SA, Vault, ESO, infra
_verify.sh                # read-only infra, Vault CA/TLS, Postgres, Redis, and backup checks (46 checks)
lib/
  env.sh                  # loads deploy.env and validates required variables
  guard.sh                # aborts if kubectl current-context != KUBE_CONTEXT
namespace/                # arcane-chat namespace and _apply.sh
vault/
  _run.sh                 # pipes VAULT_TOKEN over stdin into vault-0 (hidden from ps)
  _set-ghcr.sh            # stores GHCR username/token in secret/arcane-chat/ghcr via stdin
  policies.sh             # 5 policies and 5 roles prefixed with arcane-chat-
  seed.sh                 # idempotent random secret generation in KV v2 (5 secrets)
secrets/                  # 5 TLS SecretStores (vault-ca), 8 ExternalSecrets (incl. ghcr), and _apply.sh (syncs vault/vault-ca)
infra/
  _apply-all.sh           # installs Postgres, Redis, MinIO, and postgres-backup CronJob
  _backup-now.sh          # triggers a manual backup Job and lists backups/postgres/
  postgres.sh             # helm upgrade --install --version 18.11.1
  redis.sh                # helm upgrade --install --version 28.1.0
  minio.sh                # helm upgrade --install --version 17.0.21 + voices/backups policies
  backup.sh               # applies cronjob-postgres-backup.yaml
  cronjob-postgres-backup.yaml
  values/                 # pinned chart values (postgres.yaml, redis.yaml, minio.yaml)
apps/
  _apply-all.sh           # SA, origin-config, ConfigMaps, migrations, workloads, HTTPRoutes
  _apply-sa.sh            # applies ServiceAccounts
  _apply-origin.sh        # creates origin-config (origin + MinIO public endpoint) from deploy.env
  _migrate.sh             # recreates Job migrate and waits for Complete
  _verify.sh              # read-only ghcr-auth, migrations, pods, HTTPRoute, and voice checks (32 checks)
  serviceaccounts.yaml
  configmap-*.yaml
  job-migrate.yaml
  api.yaml
  ws-server.yaml
  outbox-processor.yaml
  frontend.yaml
  httproute-web.yaml
  httproute-minio.yaml
checks/                   # one-off verification manifests (isolation, probes, Reloader)
docs/                     # step-by-step guides, decisions, troubleshooting (Russian)
```

## Conventions

- **Entrypoints start with `_`.** Scripts like `_apply-all.sh`, `_apply.sh`, `_run.sh`, `_set-ghcr.sh`, `_migrate.sh`, and `_verify.sh` are meant to be run directly.
- **Every cluster-touching script sources `lib/guard.sh`** and passes `--context "$KUBE_CONTEXT"` / `--kube-context "$KUBE_CONTEXT"` explicitly.
- **Secrets never enter git or `ps`.** Vault/GHCR tokens and passwords are piped via stdin; probe manifests in `checks/` mask values or print short SHA-256 fingerprints.
- **Chart versions and image tags/digests are pinned.** Re-running scripts never pulls unexpected updates.
- **No comments in scripts or manifests** (except the shebang). Explanations live in [docs/](docs/) and CI enforces the rule.

## Status

| Component | State |
|---|---|
| `namespace/arcane-chat`, 5 `ServiceAccount`s | verified on `homelab` |
| Vault (`policies.sh`, `seed.sh`) | verified on `homelab` (5 policies, 5 roles, 5 seeded secrets + `ghcr` via `_set-ghcr.sh`; scripts updated for HTTPS / `VAULT_CACERT`) |
| ESO (`SecretStore`, `ExternalSecret`, isolation test) | verified on `homelab` (`vault-ca` synced, `5/5` Ready over `https://vault.vault.svc:8200`, `7/7` infra `SecretSynced` + `ghcr` = `8/8`, `isolation-test` → `SecretSyncedError`) |
| PostgreSQL `18.11.1`, Redis `28.1.0`, MinIO `17.0.21` | verified on `homelab` (`_verify.sh`: `46/46`, `0 fail, 0 warn`; `62Mi` / `6Mi` / `74Mi`) |
| Private `ghcr.io` (`vault/_set-ghcr.sh`, `externalsecret-ghcr.yaml`) | verified on `homelab` (`SecretSynced`, `kubernetes.io/dockerconfigjson`) |
| Backend (`migrate`, `api`, `ws-server`, `outbox-processor`, `HTTPRoute`) | verified on `homelab` (`sha-3084935`, migration `20261219140000`, every `Deployment` `1/1` Ready; `api 5Mi`, `ws-server 2Mi`, `outbox-processor 2Mi`; auth rate limit `10`/`1m`, `listen_enabled: true` / `poll_interval: 10s` and the cleaner verified on `sha-dbd13b0`, configuration unchanged since) |
| Frontend (`nginx-unprivileged`, `/` in `HTTPRoute`) | verified on `homelab` (`sha-764a3e8`, `apps/_verify.sh`: `32/32`, `0 fail, 0 warn`; `frontend 5Mi`) |
| Voice messages (`MinIO :8443`, `sectionName: alt`, `PathPrefix /voices`) | verified on `homelab` (`GET /voices -> 403`, `OPTIONS PUT -> 204`, browser recording and playback verified on `sha-3084935`, with the file type and size signed) |
| PostgreSQL → MinIO backup `CronJob` | verified on `homelab` (`./infra/_backup-now.sh` dumped & uploaded `31 KiB`, `backups` bucket private, `GET :8443/backups -> 404`) |
| Total verification | `78/78` read-only checks passing on `homelab` (`46/46` `_verify.sh` + `32/32` `apps/_verify.sh`, `0 fail, 0 warn`) |

## Next

- Lightweight observability (`/metrics`, `pprof`, and a low-RAM metrics store fitting the worker budget).
- Optional public edge with presigned `GET` for voice downloads (an `arcane-chat-contracts` extension).

## License

MIT, see [LICENSE](LICENSE).
