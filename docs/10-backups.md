# 10. Бэкапы PostgreSQL → MinIO

Ежедневное резервное копирование `arcane-chat-db` выполняется нативным
`CronJob` [cronjob-postgres-backup.yaml](../infra/cronjob-postgres-backup.yaml)
без сторонних образов — переиспользуются уже прибитые по digest образы
`bitnami/postgresql` и `bitnamilegacy/minio`, которые закешированы на воркере.

## Как устроен `CronJob`

- **Расписание:** `0 3 * * *` (`UTC`), `concurrencyPolicy: Forbid`,
  `startingDeadlineSeconds: 600`, `successfulJobsHistoryLimit: 3`,
  `failedJobsHistoryLimit: 3`.
- **Init-контейнер `dump` (`bitnami/postgresql`, `1001:1001`, `readOnlyRootFilesystem`):**
  - снимает логический дамп `pg_dump --format=custom --compress=6` от имени
    `postgres` (`PGPASSWORD` из `secret/postgres-auth`);
  - перед завершением проверяет непустоту файла и читаемость оглавления через
    `pg_restore --list`, чтобы битый дамп не дошёл до загрузки;
  - передаёт файл в `upload` через локальный `emptyDir` (`/backup`, `256Mi`).
- **Основной контейнер `upload` (`bitnamilegacy/minio`, `1001:1001`, `readOnlyRootFilesystem`):**
  - подключается к `minio:9000` через `MC_HOST_local` в env (пароли из
    `secret/minio-auth`, не светятся в `ps`);
  - загружает файл в `backups/postgres/arcane-chat-db-<YYYYMMDDTHHMMSSZ>.dump`
    и подтверждает его наличие через `mc stat`;
  - только после успешной загрузки удаляет дампы старше `RETENTION_DAYS` (`14d`)
    командой `mc rm --recursive --force --older-than 14d`. Если бэкапы по
    какой-то причине перестанут выполняться, последние удачные копии не
    исчезнут.

## Изоляция бакета `backups`

- [infra/minio.sh](../infra/minio.sh) создаёт бакет `backups` и выставляет
  `mc anonymous set none local/backups` (только по ключам).
- Внешний [httproute-minio.yaml](../apps/httproute-minio.yaml) проксирует только
  `PathPrefix /voices`, поэтому `GET https://<worker>.<tailnet>.ts.net:8443/backups`
  возвращает `404` на уровне Traefik.
- Оба условия проверяются автоматически: `./_verify.sh` проверяет приватность
  бакета внутри MinIO и наличие `cronjob/postgres-backup`, а `./apps/_verify.sh`
  проверяет `GET /backups -> 404` снаружи.

## Установка и ручной прогон

    ./infra/minio.sh
    ./infra/backup.sh
    ./infra/_backup-now.sh

`infra/_backup-now.sh` создаёт разовый `Job` `postgres-backup-manual` из
`CronJob`, ждёт `Complete`, выводит логи `dump` и `upload` и показывает список
файлов в `backups/postgres/`.

## Проверка восстановления (без затрагивания боевой БД)

Проверить, что последний дамп реально восстанавливается, можно во временной БД
`arcane_restore_test` (выполняй при активном контексте `homelab`):

1. Скачай нужный дамп локально из MinIO во временный файл (имя файла возьми из
   вывода `./infra/_backup-now.sh`):

       DUMP_FILE="arcane-chat-db-<timestamp>.dump"
       {
         printf 'export HOME=/tmp\n'
         printf 'export MC_HOST_local="http://%s:%s@127.0.0.1:9000"\n' \
           "$(kubectl --context homelab get secret minio-auth -n arcane-chat -o jsonpath='{.data.root-user}' | base64 -d)" \
           "$(kubectl --context homelab get secret minio-auth -n arcane-chat -o jsonpath='{.data.root-password}' | base64 -d)"
         printf 'mc cat local/backups/postgres/%s\n' "$DUMP_FILE"
       } | kubectl --context homelab exec -i -n arcane-chat deploy/minio -- sh > "/tmp/${DUMP_FILE}"

2. Создай временную БД, восстанови дамп и проверь число строк:

       PGPASS=$(kubectl --context homelab get secret postgres-auth -n arcane-chat -o jsonpath='{.data.postgres-password}' | base64 -d)
       kubectl --context homelab exec -i -n arcane-chat postgres-0 -- env PGPASSWORD="$PGPASS" psql -U postgres -c 'CREATE DATABASE arcane_restore_test;'
       kubectl --context homelab exec -i -n arcane-chat postgres-0 -- env PGPASSWORD="$PGPASS" pg_restore -U postgres -d arcane_restore_test --exit-on-error < "/tmp/${DUMP_FILE}"
       kubectl --context homelab exec -i -n arcane-chat postgres-0 -- env PGPASSWORD="$PGPASS" psql -U postgres -d arcane_restore_test -c 'SELECT count(*) FROM users; SELECT count(*) FROM messages;'
       kubectl --context homelab exec -i -n arcane-chat postgres-0 -- env PGPASSWORD="$PGPASS" psql -U postgres -c 'DROP DATABASE arcane_restore_test;'
       rm -f "/tmp/${DUMP_FILE}"

## Аварийное восстановление `arcane-chat-db`

1. Останови потребителей БД:

       kubectl --context homelab scale deploy api outbox-processor -n arcane-chat --replicas=0

2. Восстанови дамп с `--clean --if-exists`:

       PGPASS=$(kubectl --context homelab get secret postgres-auth -n arcane-chat -o jsonpath='{.data.postgres-password}' | base64 -d)
       kubectl --context homelab exec -i -n arcane-chat postgres-0 -- env PGPASSWORD="$PGPASS" pg_restore -U postgres -d arcane-chat-db --clean --if-exists --exit-on-error < "/tmp/${DUMP_FILE}"

3. Подними сервисы обратно и проверь:

       kubectl --context homelab scale deploy api outbox-processor -n arcane-chat --replicas=1
       ./_verify.sh
       ./apps/_verify.sh

## Ограничение однонодового хранения

В текущей конфигурации и PostgreSQL, и MinIO лежат на одном HDD воркера
`k8s-w1`. Такой бэкап защищает от ошибочной миграции, случайного `DELETE`/`DROP`
и порчи логического состояния БД, но **не** защищает от физической смерти диска
`k8s-w1`. Для защиты от отказа диска периодически копируй свежий дамп с MinIO
на рабочую машину (шаг 1 выше) или во внешнее S3-хранилище.
