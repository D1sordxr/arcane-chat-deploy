# Грабли и диагностика

## `refusing to run: context is '...', expected 'homelab'`

Сработал `lib/guard.sh`. Проверь текущий контекст и переключись осознанно:

    kubectl config get-contexts
    kubectl config use-context homelab

## `psql` или `redis-cli` ругаются на пустой пароль внутри пода

Свежие чарты Bitnami (`postgresql 18.x`, `redis 28.x`) монтируют пароли в файлы
(`*_PASSWORD_FILE`), а не экспортируют их в `env`. Не используй
`$POSTGRES_PASSWORD` или `$REDIS_PASSWORD` внутри `kubectl exec` — читай пароль
из Kubernetes `Secret` и передавай по stdin (как это делает `./_verify.sh`).

## `WARNING: PostgreSQL has been configured without authentication` в `helm NOTES`

Ложное предупреждение шаблона `NOTES.txt` чарта `bitnami/postgresql` при
использовании `auth.existingSecret`. Аутентификация реально включена:
подключение без пароля завершается `fe_sendauth: no password supplied`.

## `WARNING: Rolling tag detected` и `readReplicas.resources` / `replica.resources`

Шаблон Bitnami проверяет дефолтные поля `image.tag: latest` и отключённые в
`architecture: standalone` секции. Проверить реально запущенные образы с
digest'ами:

    kubectl --context homelab get pods -n arcane-chat -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.containerStatuses[*].imageID}{"\n"}{end}'

## `chat` может создавать таблицы в `public` после первого запуска Postgres

На PostgreSQL 15+ Bitnami назначает владельцем БД и схемы `public` пользователя
из `auth.username` (`chat`). Убедись, что `01-app-privileges.sql` содержит обе
строки (`ALTER DATABASE` и `ALTER SCHEMA public OWNER TO postgres`). Если PVC был
инициализирован раньше, примени SQL-команду из [03-postgres](03-postgres.md) —
пересоздавать том не нужно.

## `ExternalSecret` в статусе `SecretSyncedError`

1. Проверь, не запечатан ли Vault после перезагрузки воркера (`vault-0` в
   `0/1 Running`):
   `kubectl --context homelab exec -n vault vault-0 -- vault status`
2. Если `Sealed: true`, распечатай `vault-0` по инструкции `arcane-cluster`.
3. Если `Sealed: false`, проверь наличие и актуальность `ConfigMap` `vault-ca`
   в `arcane-chat` и статус `SecretStore` / события `ExternalSecret`:
   `kubectl --context homelab get configmap vault-ca -n arcane-chat`
   `kubectl --context homelab describe secretstore vault-api -n arcane-chat`
   `kubectl --context homelab describe externalsecret <name> -n arcane-chat`
4. Если `SecretStore` ругается на `x509` / неизвестный CA или отсутствие
   `vault-ca`, перезапусти `./secrets/_apply.sh` (он повторно скопирует
   `vault/vault-ca` в `arcane-chat/vault-ca` и переприменит `SecretStore`) и
   при необходимости запусти `force-sync` из [02-external-secrets](02-external-secrets.md).

## `vault/_run.sh` печатает `Role ... does not have an audience configured`

Информационное предупреждение Vault: явный claim `audience` не задан, и
используется стандартный audience токена Kubernetes. На работу ESO с текущими
`SecretStore` это не влияет.

## `kubectl get pods,pvc,svc -w` завершается ошибкой

Флаг `-w` в `kubectl` принимает только один тип ресурса:

    kubectl --context homelab get pods -n arcane-chat -w
