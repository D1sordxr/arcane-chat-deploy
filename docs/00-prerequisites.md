# 0. Подготовка

Репозиторий разворачивает Arcane Chat поверх готового кластера
`arcane-cluster` и опирается только на его публичный контракт.

## Что должно быть в кластере

- Рабочий контекст kubeconfig (по умолчанию `homelab`).
- Классы хранения `local-path` (`WaitForFirstConsumer`, `Delete`, default) и
  `local-path-retain` (`WaitForFirstConsumer`, `Retain`).
- Vault в режиме `standalone` с внутрикластерным TLS по адресу
  `https://vault.vault.svc:8200`, инициализированный и распечатанный
  (`1/1 Running`), с уже включёнными KV v2 `secret/` и auth-методом
  `kubernetes/`, публичным `ConfigMap` `vault/vault-ca` (ключ `ca.crt`) и
  выставленными в `vault-0` переменными `VAULT_ADDR=https://127.0.0.1:8200` и
  `VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt`.
- External Secrets Operator с CRD `external-secrets.io/v1`.
- Stakater Reloader (реагирует на `reloader.stakater.com/auto: "true"`).
- `metrics-server` (`kubectl top`).
- Gateway API (`gateway.networking.k8s.io/v1`) и `Gateway`
  `traefik/traefik-gateway` с listener'ами `web` (`:443`) и `alt` (`:8443`).

Репозиторий **не** изменяет namespace'ы кластера (`vault`, `external-secrets`,
`reloader`, `traefik`) и **не** перезаписывает `auth/kubernetes/config` в Vault
(из `vault` читается только публичный `ConfigMap` `vault-ca` для синхронизации
в `arcane-chat`).

## Что нужно на рабочей машине

- `bash`
- `kubectl`
- `helm`
- `curl` (опционально — для внешних HTTPS-проверок в `apps/_verify.sh`)
- `base64`, `grep`, `printf` (стандартный набор coreutils)

## Локальная конфигурация

Скопируй шаблон:

    cp deploy.env.example deploy.env

Файл `deploy.env` добавлен в `.gitignore` и никогда не коммитится. Внутри:

- `KUBE_CONTEXT` — ожидаемый контекст `kubectl` (по умолчанию `homelab`).
- `HTTP_ALLOWED_ORIGINS` — публичный HTTPS-origin вида
  `https://<worker>.<tailnet>.ts.net` (понадобится на этапе запуска `api` и
  `ws-server`; для поднятия инфраструктуры его можно пока не заполнять).

## Защита контекста

В kubeconfig часто рядом лежат рабочие/продовые кластеры. Поэтому каждый скрипт,
обращающийся к API, подключает `lib/guard.sh`:

1. Читает `deploy.env` через `lib/env.sh` и требует непустой `KUBE_CONTEXT`.
2. Сравнивает `kubectl config current-context` с `KUBE_CONTEXT` и сразу
   завершается с ошибкой при несовпадении.
3. Все вызовы внутри скриптов дополнительно передают `--context "$KUBE_CONTEXT"`
   или `--kube-context "$KUBE_CONTEXT"` явно.

Перед запуском убедись, что активен нужный контекст:

    kubectl config use-context homelab
    kubectl config current-context
