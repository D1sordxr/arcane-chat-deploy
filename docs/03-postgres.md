# 3. PostgreSQL

Устанавливается чарт `bitnami/postgresql` версии `18.11.1` (PostgreSQL
`18.6.0`), образ прибит по digest в [postgres.yaml](../infra/values/postgres.yaml).

## Установка

    ./infra/postgres.sh

Скрипт добавляет репозиторий `bitnami` только если нужная версия отсутствует в
локальном кеше Helm, затем выполняет `helm upgrade --install` и ждёт
`rollout status statefulset/postgres`.

## Ключевые параметры

- `fullnameOverride: postgres` — `Service` называется `postgres:5432` вместо
  `postgres-postgresql`.
- `auth.existingSecret: postgres-auth` — пароли не генерируются чартом, а
  приходят из Vault через ESO (`password` для `chat`, `postgres-password` для
  суперюзера `postgres`).
- `architecture: standalone` — один экземпляр, без реплик.
- `primary.persistence`: `1Gi`, `storageClass: local-path-retain` — том не
  удаляется при сносе PVC или релиза.
- `primary.resourcesPreset: "none"` и явные `resources`: `100m / 192Mi` req,
  `384Mi` lim.
- `primary.extendedConfiguration`: `shared_buffers = 64MB`,
  `max_connections = 40`, `work_mem = 4MB`, `maintenance_work_mem = 32MB` —
  экономный профиль под бюджет памяти воркера.

## Разделение прав DDL и DML

Миграции (`migrate`) запускаются от `postgres` (через `configmap-migrate.yaml` и
`migrate-env`), а приложения (`api`, `outbox-processor`) — от `chat`.

В `primary.initdb.scripts.01-app-privileges.sql` при первом создании пустого PVC
выполняется:

```sql
\connect "arcane-chat-db"
ALTER DATABASE "arcane-chat-db" OWNER TO postgres;
ALTER SCHEMA public OWNER TO postgres;
REVOKE CREATE ON SCHEMA public FROM PUBLIC, chat;
GRANT USAGE ON SCHEMA public TO chat;
GRANT CONNECT ON DATABASE "arcane-chat-db" TO chat;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO chat;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO chat;
```

`primary.initdb.user: postgres` с `existingSecret: postgres-auth` и
`existingSecretKey: postgres-password` обязательны: если их не задать, Bitnami
выполняет `initdb.scripts` от имени `auth.username` (`chat`), у которого нет
прав на `ALTER DATABASE ... OWNER TO postgres` и
`ALTER DEFAULT PRIVILEGES FOR ROLE postgres`.

`ALTER DATABASE` и `ALTER SCHEMA public` тоже обязательны: в PostgreSQL 15+ Bitnami
передаёт владение БД и схемой `public` пользователю `chat`, и пока он остаётся
владельцем, он может создавать и удалять таблицы даже после `REVOKE CREATE`.
`ALTER DEFAULT PRIVILEGES` автоматически выдаёт `chat` DML-права на все таблицы
и sequences, которые позже создаст `postgres` в `public` — сами SQL-миграции в
`arcane-chat-backend` править не нужно.

Если PVC уже был инициализирован без этих настроек, применить права на живом
поде без пересоздания тома (контекст `homelab`):

```bash
{ kubectl --context homelab get secret postgres-auth -n arcane-chat -o jsonpath='{.data.postgres-password}' | base64 -d; echo; } | \
  kubectl --context homelab exec -i -n arcane-chat postgres-0 -- \
  sh -c 'IFS= read -r PGPASSWORD; export PGPASSWORD; psql -v ON_ERROR_STOP=1 -U postgres -d arcane-chat-db </dev/null <<'\''SQL'\''
ALTER DATABASE "arcane-chat-db" OWNER TO postgres;
ALTER SCHEMA public OWNER TO postgres;
REVOKE CREATE ON SCHEMA public FROM PUBLIC, chat;
GRANT USAGE ON SCHEMA public TO chat;
GRANT CONNECT ON DATABASE "arcane-chat-db" TO chat;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO chat;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO chat;
SQL'
```

## Проверка

Свежие чарты Bitnami монтируют пароли как файлы, а не в env контейнера, поэтому
для `psql` пароль передаётся по stdin (без утечки в `ps`). Полная read-only
проверка (подключение `chat`, владелец БД и схемы `public`, отсутствие `CREATE`,
наличие `USAGE` и `pg_default_acl`) встроена в `./_verify.sh`.
