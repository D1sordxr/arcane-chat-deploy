# 6. Приватный registry (`ghcr.io`)

В `arcane-cluster` нет локального registry — образы приложений хранятся в
приватных пакетах `ghcr.io/d1sordxr/arcane-chat-*`. Чтобы `kubelet` на воркере
мог их скачивать без `401 Unauthorized`, кластеру нужен `Secret` типа
`kubernetes.io/dockerconfigjson` (`ghcr-auth`), доставляемый из Vault через ESO.

## 1. Создать токен GitHub

Открой GitHub → *Settings → Developer settings → Personal access tokens →
Tokens (classic)* и выпусти токен с **единственным** правом `read:packages`
(без `repo` и `write:packages`).

*(Кластеру не нужно право на запись — образы в `ghcr.io` пушит GitHub Actions
через встроенный `GITHUB_TOKEN`.)*

## 2. Обновить политику Vault и сохранить креды

Путь `secret/data/arcane-chat/ghcr` добавлен в политику `arcane-chat-infra`
(приложения `api`, `ws-server`, `outbox-processor` и `migrate` не имеют права
читать этот секрет — `ghcr-auth` читает только `kubelet` при скачивании образа).

    ./vault/_run.sh policies
    ./vault/_set-ghcr.sh

Скрипт `vault/_set-ghcr.sh` проверит контекст через `lib/guard.sh`, спросит
`VAULT_TOKEN`, логин GitHub (по умолчанию `d1sordxr`, приводится к нижнему
регистру) и `read:packages` PAT без эха, и запишет JSON
`{"username":"...","token":"..."}` в `secret/arcane-chat/ghcr` через stdin по
HTTPS внутри `vault-0` (`VAULT_ADDR=https://127.0.0.1:8200`,
`VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt`, без `-tls-skip-verify`) —
токен не попадёт в `ps` и не сохранится на диске.

## 3. Синхронизировать `ghcr-auth` через ESO

    ./secrets/_apply.sh

В [externalsecret-ghcr.yaml](../secrets/externalsecret-ghcr.yaml) используется
`spec.target.template` с типом `kubernetes.io/dockerconfigjson`: ESO сам
собирает ключ `.dockerconfigjson` с `auth` (`base64(username:token)`).

Проверить (read-only, значения не выводятся):

    kubectl --context homelab get externalsecret ghcr -n arcane-chat
    kubectl --context homelab get secret ghcr-auth -n arcane-chat

Ожидаемо: `SecretSynced`, `TYPE=kubernetes.io/dockerconfigjson`, `DATA=1`.

## Ротация токена

Когда PAT истекает, выпусти новый classic PAT (`read:packages`), снова выполни
`./vault/_set-ghcr.sh` и разбуди ESO:

    kubectl --context homelab annotate es ghcr -n arcane-chat force-sync="$(date +%s)" --overwrite
