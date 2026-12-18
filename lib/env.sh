ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if [ ! -f "$ROOT/deploy.env" ]; then
    echo "missing $ROOT/deploy.env: copy deploy.env.example and fill it in" >&2
    exit 1
fi

set -a
. "$ROOT/deploy.env"
set +a

require() {
    for name in "$@"; do
        if [ -z "${!name:-}" ]; then
            echo "deploy.env: $name is empty" >&2
            exit 1
        fi
    done
}
