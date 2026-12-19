#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

kubectl --context "$KUBE_CONTEXT" apply -f cronjob-postgres-backup.yaml
