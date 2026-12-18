. "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require KUBE_CONTEXT

current_context=$(kubectl config current-context 2>/dev/null || true)
if [ "$current_context" != "$KUBE_CONTEXT" ]; then
    echo "refusing to run: context is '$current_context', expected '$KUBE_CONTEXT'" >&2
    exit 1
fi
