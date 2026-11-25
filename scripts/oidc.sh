#!/usr/bin/env bash
# heap-lab: oidc.sh
# Logins through batchmate.id on the new cluster. The API server's half comes
# from cluster-config's k3s role (`task k3s`, with LAB_OIDC_KUBECTL_CLIENT_ID in
# .env); this script does the rest:
#   1. checks every server (crosby) carries the role's authentication config;
#   2. writes .state/kube/login.yaml, a kubeconfig whose user is kubelogin, with
#      its token cache under .state/ (nothing in ~/.kube);
#   3. gives Argo CD batchmate.id as its OIDC provider, its client secret
#      from cluster-config's platform-secrets.yml, as on Heap;
#   4. makes LAB_OIDC_ADMINS admins in Argo CD (see step 4).
# Step 3 patches the running Argo CD. The lab's heap-k8s/ carries the same url
# and oidc.config, so syncing platform/argocd keeps them; SOURCE=upstream
# doesn't, and a sync there reverts them. Either way a sync of platform/argocd
# drops step 4's admin block from policy.csv: run this again after one.
# Apart from step 4, grants nothing: a login proves who someone is. Kubernetes
# admins come from Heap's own mechanism: the role puts admin_rc_ids in group
# heap:admins, and heap-k8s's platform/rbac binds that group to cluster-admin.
set -euo pipefail
_TAG=oidc
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export KUBECONFIG="${KUBE_DIR}/new.yaml"
[ -f "$KUBECONFIG" ] || error "No new cluster yet (.state/kube/new.yaml)."
: "${LAB_OIDC_ISSUER:?set in config/heap-lab.env}"
: "${LAB_OIDC_KUBECTL_CLIENT_ID:?set in .env (see .env.example)}"
: "${LAB_OIDC_ARGOCD_CLIENT_ID:?set in .env (see .env.example)}"
: "${LAB_OIDC_ARGOCD_CLIENT_SECRET:?set in .env (see .env.example)}"
# kubelogin, by absolute path: krew's bin dir is often missing from the PATH of
# non-interactive shells, and the kubeconfig runs it from whatever shell kubectl
# was started in.
KUBELOGIN=$(command -v kubectl-oidc_login || command -v kubelogin \
    || { [ -x "${KREW_ROOT:-$HOME/.krew}/bin/kubectl-oidc_login" ] && echo "${KREW_ROOT:-$HOME/.krew}/bin/kubectl-oidc_login"; } \
    || true)
[ -n "$KUBELOGIN" ] || error "kubelogin not found: kubectl krew install oidc-login (or brew install kubelogin)"
command -v jq >/dev/null || error "jq not found: brew install jq"

# ── 1. The API servers ──────────────────────────────────────────────────────
SERVERS=$(new_servers | paste -sd" " -)
step "API servers (${SERVERS}): the role's authentication config"
for n in $SERVERS; do
    on "$n" 'sudo grep -q "authentication-config=" /etc/rancher/k3s/config.yaml && sudo test -f /etc/rancher/k3s/authentication.yaml' \
        || error "$n has no OIDC config. Run: task k3s  (with LAB_OIDC_KUBECTL_CLIENT_ID in .env)"
done
info "Accepting ${LAB_OIDC_ISSUER} tokens for ${LAB_OIDC_KUBECTL_CLIENT_ID} on: ${SERVERS}"

# ── 2. A kubeconfig that logs in ────────────────────────────────────────────
LOGIN_KUBECONFIG="${KUBE_DIR}/login.yaml"
step "Writing ${LOGIN_KUBECONFIG#"${LAB_ROOT}/"}"
SERVER=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.server}')
CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
mkdir -p "${KUBE_DIR}/oidc-cache"
cat > "$LOGIN_KUBECONFIG" <<EOF
# heap-lab: kubectl as a person, logged in through ${LAB_OIDC_ISSUER}.
# Written by scripts/oidc.sh. No secret in here; kubelogin caches the tokens in
# .state/kube/oidc-cache.
apiVersion: v1
kind: Config
clusters:
  - name: heap-lab
    cluster:
      server: ${SERVER}
      certificate-authority-data: ${CA}
users:
  - name: batchmate
    user:
      exec:
        apiVersion: client.authentication.k8s.io/v1
        command: ${KUBELOGIN}
        args:
          - get-token
          - --oidc-issuer-url=${LAB_OIDC_ISSUER}
          - --oidc-client-id=${LAB_OIDC_KUBECTL_CLIENT_ID}
          - --oidc-extra-scope=profile
          - --oidc-extra-scope=email
          - --token-cache-dir=${KUBE_DIR}/oidc-cache
        interactiveMode: IfAvailable
  # The device flow, as from a machine with no browser: approve the code at the
  # link it prints. Same client and token cache as batchmate, so delete
  # .state/kube/oidc-cache first to make it log in afresh.
  - name: batchmate-device
    user:
      exec:
        apiVersion: client.authentication.k8s.io/v1
        command: ${KUBELOGIN}
        args:
          - get-token
          - --oidc-issuer-url=${LAB_OIDC_ISSUER}
          - --oidc-client-id=${LAB_OIDC_KUBECTL_CLIENT_ID}
          - --oidc-extra-scope=profile
          - --oidc-extra-scope=email
          - --grant-type=device-code
          - --skip-open-browser
          - --token-cache-dir=${KUBE_DIR}/oidc-cache
        interactiveMode: IfAvailable
contexts:
  - name: heap-lab-login
    context:
      cluster: heap-lab
      user: batchmate
  - name: heap-lab-device
    context:
      cluster: heap-lab
      user: batchmate-device
current-context: heap-lab-login
EOF
chmod 0600 "$LOGIN_KUBECONFIG"

# ── 3. Argo CD ──────────────────────────────────────────────────────────────
step "Argo CD: client secret in Secret argocd-oidc, from platform-secrets.yml"
# cluster-config's playbook, unchanged; the secret reaches it as the inventory's
# vault_argocd_oidc_client_secret, read from .env, never on a command line.
bash "${LAB_ROOT}/scripts/play.sh" platform-secrets.yml >/dev/null

step "Argo CD: url and oidc.config in argocd-cm"
# url is the lab's port-forward (task argo-ui), standing in for
# https://argocd.recurse.cloud; the client's redirect URI has to match it.
OIDC_CONFIG=$(cat <<EOF
name: Recurse
issuer: ${LAB_OIDC_ISSUER}
clientID: ${LAB_OIDC_ARGOCD_CLIENT_ID}
clientSecret: \$argocd-oidc:clientSecret
requestedScopes: ["openid", "profile", "email"]
# batchmate.id requires PKCE (S256) on every authorize request, confidential
# clients included; without it the login comes back invalid_request. Argo CD
# 3.6's server-side login sends PKCE when this is on.
enablePKCEAuthentication: true
EOF
)
new_kubectl -n argocd patch configmap argocd-cm --type merge -p "$(
    jq -n --arg cfg "$OIDC_CONFIG" '{data: {url: "http://localhost:8080", "oidc.config": $cfg}}'
)" >/dev/null
new_kubectl -n argocd rollout restart deployment argocd-server >/dev/null
new_kubectl -n argocd rollout status deployment argocd-server --timeout=180s

# ── 4. Argo CD admins (the lab's own instrument) ───────────────────────────
# LAB_OIDC_ADMINS: space-separated, each a gateway sub_… or an RC id. Argo CD
# matches an RC id through the idp_subject claim, once its rbac scopes list it
# (heap-k8s platform/argocd/values.yaml). On Heap, Argo CD's admins are g lines
# in that file; here they're one marked block of the live policy.csv, rewritten
# whole on each run, so a name dropped from the list loses access and an empty
# list removes the block. Kubernetes admins aren't touched: they're heap:admins
# (see the top). Lab builds before 2026-11-25 also had a ClusterRoleBinding
# heap-lab-oidc-admins; it's deleted if found.
step "Argo CD admins: ${LAB_OIDC_ADMINS:-none}"
read -r -a ADMINS <<< "${LAB_OIDC_ADMINS:-}"
for s in "${ADMINS[@]}"; do case "$s" in sub_*|*[0-9]) ;; *) error "Can't use subject '$s' (want sub_… or an RC id)" ;; esac; done
new_kubectl delete clusterrolebinding heap-lab-oidc-admins --ignore-not-found >/dev/null

BEGIN='# heap-lab: LAB_OIDC_ADMINS begin (scripts/oidc.sh rewrites this block)'
END='# heap-lab: LAB_OIDC_ADMINS end'
CSV=$(new_kubectl -n argocd get configmap argocd-rbac-cm -o jsonpath='{.data.policy\.csv}' \
    | awk -v b="$BEGIN" -v e="$END" '$0==b{skip=1} !skip{print} $0==e{skip=0}')
if [ "${#ADMINS[@]}" -gt 0 ]; then
    # Comments on their own lines: Casbin reads a trailing "# ..." as part of the role.
    CSV="${CSV}
${BEGIN}
$(for s in "${ADMINS[@]}"; do echo "g, ${s}, role:admin"; done)
${END}"
fi
new_kubectl -n argocd patch configmap argocd-rbac-cm --type merge -p "$(
    jq -n --arg c "${CSV}
" '{data: {"policy.csv": $c}}')" >/dev/null
for s in "${ADMINS[@]}"; do info "Argo CD admin: ${s}"; done

info "Done. kubectl as yourself:  KUBECONFIG=${LOGIN_KUBECONFIG#"${LAB_ROOT}/"} kubectl auth whoami"
info "Argo CD:                    task argo-ui, then 'Log in via Recurse'"
