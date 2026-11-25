#!/usr/bin/env bash
# heap-lab: kubeconfig.sh
# Fetch an admin kubeconfig from every node that serves an API, pointed at that
# node's forwarded API port on the Mac:
#   .state/kube/new.yaml     the new cluster, from its server (crosby; the
#                            inventory's k3s_init), context heap-lab
#   .state/kube/crosby.yaml  crosby's standalone experiment, on the old stage
#                            and until crosby's card, context heap-lab-crosby
#   .state/kube/old.yaml     broome, the old cluster, context heap-lab-old
# crosby is one or the other: its k3s belongs to the new cluster once the role
# has marked it (/etc/rancher/k3s/.managed-by-ansible). A file whose node no
# longer serves that API is removed. Nothing outside .state/ is written.
set -euo pipefail
_TAG=kubeconfig
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
mkdir -p "${KUBE_DIR}"

fetch() {  # node file context
    local n="$1" f="${KUBE_DIR}/$2" ctx="$3" tmp
    tmp=$(mktemp)
    if on "$n" 'sudo test -f /etc/rancher/k3s/k3s.yaml && sudo cat /etc/rancher/k3s/k3s.yaml' >"$tmp" 2>/dev/null && [ -s "$tmp" ]; then
        sed -e "s#https://127.0.0.1:6443#https://127.0.0.1:$(api_port "$n")#" \
            -e "s/: default\$/: ${ctx}/" "$tmp" > "$f"
        chmod 600 "$f"
    else
        rm -f "$f"
    fi
    rm -f "$tmp"
}
S=$(new_server)
if on "$S" 'sudo test -f /etc/rancher/k3s/.managed-by-ansible' 2>/dev/null; then
    fetch "$S" new.yaml heap-lab
    [ "$S" = crosby ] && rm -f "${KUBE_DIR}/crosby.yaml"
else
    rm -f "${KUBE_DIR}/new.yaml"
    [ "$S" = crosby ] && fetch crosby crosby.yaml heap-lab-crosby
fi
fetch broome old.yaml heap-lab-old
ls "${KUBE_DIR}" | sed 's/^/  /'
