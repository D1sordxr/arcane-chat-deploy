#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

steps=(
    postgres.sh
    redis.sh
    minio.sh
    backup.sh
)

for step in "${steps[@]}"; do
    echo "==> infra/$step"
    "./$step"
done
