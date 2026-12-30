# 1. Namespace и Vault

На этом шаге создаются namespace `arcane-chat`, `ServiceAccount`'ы для ролей,
политики/роли в Vault и сами случайные секреты.

## Namespace и ServiceAccount

    ./namespace/_apply.sh
    ./apps/_apply-sa.sh

В `apps/serviceaccounts.yaml` объявлено пять `ServiceAccount`: `api`,
`ws-server`, `outbox-processor`, `infra`, `migrate`. В Vault ходит не сам под,
а контроллер ESO — через `TokenRequest` API он запрашивает JWT нужного SA и
предъявляет его Vault. Поэтому у подов можно выключать
`automountServiceAccountToken: false`.

## Политики и роли в Vault

    ./vault/_run.sh policies

Что делает обёртка `vault/_run.sh`:

1. Проверяет контекст через `lib/guard.sh`.
2. Убеждается, что под `vault-0` существует, инициализирован, распечатан и
   `Ready`.
3. Берёт `VAULT_TOKEN` из переменной окружения или запрашивает без эха
   (`read -rs`), отклоняет пустой токен и переносы строк.
4. Передаёт `export VAULT_TOKEN=...` и текст скрипта в `kubectl exec -i` по
   stdin — токен не попадает в аргументы командной строки (`ps`).
5. Все команды внутри `vault-0` работают по HTTPS через переменные контейнера
   `VAULT_ADDR=https://127.0.0.1:8200` и
   `VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt` (скрипты `policies.sh` и
   `seed.sh` используют эти же значения по умолчанию и никогда не передают
   `-tls-skip-verify`).

Что делает `vault/policies.sh`:

- Не вызывает `vault auth enable kubernetes` и **не** перезаписывает
  `auth/kubernetes/config` — только проверяет, что `kubernetes/` уже включён
  кластером.
- Создаёт политики и роли с префиксом `arcane-chat-` (чтобы не конфликтовать с
  другими приложениями в общем Vault), используя `token_policies` и
  `token_ttl=1h`.

| Роль / политика | SA (`arcane-chat`) | Доступные пути (`secret/data/arcane-chat/...`) |
|---|---|---|
| `arcane-chat-api` | `api` | `jwt`, `postgres`, `minio` |
| `arcane-chat-ws-server` | `ws-server` | `jwt`, `redis` |
| `arcane-chat-outbox-processor` | `outbox-processor` | `postgres`, `redis` |
| `arcane-chat-infra` | `infra` | `postgres`, `postgres-admin`, `redis`, `minio`, `ghcr` |
| `arcane-chat-migrate` | `migrate` | `postgres-admin` |

Обрати внимание: `postgres` и `postgres-admin` — **два разных пути**. В KV v2
политики работают на уровне пути, а не отдельного ключа: если положить оба
пароля в один секрет, `api` и `outbox-processor` получили бы доступ к паролю
суперюзера.

Также в путях пишется `secret/arcane-chat/...` при записи через `vault kv put`,
а в политиках — `secret/data/arcane-chat/...` (особенность KV v2).

## Генерация секретов

    ./vault/_run.sh seed

Скрипт `vault/seed.sh` идемпотентный:

- Проверяет, что смонтирован `secret/`.
- Если путь уже существует (`vault kv get` вернул 0), печатает `skip:` и **не**
  перезаписывает его.
- Если пути нет, генерирует случайный hex из `/dev/urandom` и записывает JSON
  через stdin (`vault kv put <path> -`), чтобы пароли не появлялись в `ps` и не
  печатались в stdout.

Создаваемые пути и ключи:

- `secret/arcane-chat/jwt` → `JWT_SECRET_KEY` (32 байта / 64 hex)
- `secret/arcane-chat/postgres` → `POSTGRES_PASSWORD` (24 байта / 48 hex)
- `secret/arcane-chat/postgres-admin` → `POSTGRES_ADMIN_PASSWORD` (24 байта / 48 hex)
- `secret/arcane-chat/redis` → `REDIS_PASSWORD` (24 байта / 48 hex)
- `secret/arcane-chat/minio` → `MINIO_ACCESS_KEY` (12 байт / 24 hex), `MINIO_SECRET_KEY` (24 байта / 48 hex)

Чтобы не вводить токен дважды при ручном запуске:

    read -rs VAULT_TOKEN; echo
    export VAULT_TOKEN
    ./vault/_run.sh policies
    ./vault/_run.sh seed
    unset VAULT_TOKEN

## Проверка

В выводе `policies` должны быть все 5 политик и 5 ролей `arcane-chat-*`, в
выводе `seed` — 5 строк `created:` (или `skip:` при повторном запуске).
Предупреждение Vault `does not have an audience configured` информационное и не
мешает работе ESO.
