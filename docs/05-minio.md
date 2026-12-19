# 5. MinIO

Устанавливается чарт `bitnami/minio` версии `17.0.21` (MinIO `2025.7.23`),
образы взяты из `bitnamilegacy` и прибиты по digest в
[minio.yaml](../infra/values/minio.yaml).

## Установка

    ./infra/minio.sh

## Ключевые параметры

- `fullnameOverride: minio` — `Service` называется `minio:9000` (S3 API).
- `global.security.allowInsecureImages: true` — обязательный флаг Bitnami при
  переопределении репозитория на `bitnamilegacy/minio` (после сокращения
  бесплатного каталога Bitnami в августе 2025 года).
- `mode: standalone` — один узел.
- `updateStrategy.type: Recreate` — гарантирует, что при обновлении старый под
  освободит `ReadWriteOnce`-том и `.minio.sys` до старта нового.
- `extraEnvVars`: `GOMEMLIMIT=300MiB` — мягкий порог сборки мусора Go ниже
  жёсткого `limits.memory: 384Mi`, и `MINIO_API_CORS_ALLOW_ORIGIN` из
  `ConfigMap` `origin-config` (`HTTP_ALLOWED_ORIGINS`, `optional: true`, чтобы
  инфра поднималась до выкатки приложений).
- `commonAnnotations`: `configmap.reloader.stakater.com/reload: "origin-config"` —
  Reloader перезапустит MinIO при создании или изменении `origin-config`.
- Политика бакета `voices`: `infra/minio.sh` после `rollout status` применяет
  через `mc anonymous set-json` (с передачей учётных данных по stdin) правило,
  разрешающее **только** `s3:GetObject` на `arn:aws:s3:::voices/*` (без
  `s3:ListBucket`; подробнее — [09-voice](09-voice.md)).
- `console.enabled: false` — веб-консоль (порт `9001`) отключена ради экономии
  RAM. Digest `bitnamilegacy/minio-object-browser` сохранён в values на случай
  временного включения.
- `auth.existingSecret: minio-auth` (`rootUserSecretKey: root-user`,
  `rootPasswordSecretKey: root-password`) — ключи из Vault через ESO.
- `defaultBuckets: voices,backups` — бакеты для голосовых и бэкапов PostgreSQL
  создаются при первом запуске (`infra/minio.sh` дополнительно гарантирует
  существование `backups` и политику `none` на уже развёрнутом PVC).
- `persistence`: `1Gi`, `storageClass: local-path-retain` — файлы не удаляются
  при сносе PVC или релиза.
- `resourcesPreset: "none"` и явные `resources`: `100m / 192Mi` req, `384Mi`
  lim.

## Проверка

Базовые проверки (`1/1 Running`, `pvc/minio` в `local-path-retain`, порт `9000`
без `9001`, существование и приватность бакета `backups` — `none`/`private`)
входят в `./_verify.sh`. Проверить список бакетов через `mc` можно
одноразовым подом из `checks/`:

    kubectl --context homelab apply -f checks/minio-probe.yaml
    kubectl --context homelab logs minio-probe -n arcane-chat
    kubectl --context homelab delete -f checks/minio-probe.yaml
