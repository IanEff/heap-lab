#!/usr/bin/env bash
# Installs Argo CD on a fresh Heap cluster and applies the root app. Run it once,
# after `ansible-playbook k3s.yml` in cluster-config has brought up k3s and
# Cilium. Safe to re-run: it never upgrades Argo CD, because after the first run
# Argo CD's own Application (platform/argocd) owns it.
#
#   KUBECONFIG=~/.kube/heap.yaml DEPLOY_KEY=./key bootstrap/bootstrap.sh
#
# Needs kubectl, helm and yq.
set -euo pipefail

: "${KUBECONFIG:?point KUBECONFIG at the new Heap cluster}"

EXPECTED_SERVER=${EXPECTED_SERVER:-https://k8s.cluster.recurse.com:6443}
cd "$(dirname "$0")/.."

# Refuse to install into whatever cluster the shell happens to point at.
server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
if [ "$server" != "$EXPECTED_SERVER" ]; then
  echo "Refusing to run: KUBECONFIG points at $server, expected $EXPECTED_SERVER." >&2
  echo "Set EXPECTED_SERVER if the API really is somewhere else." >&2
  exit 1
fi

app=platform/argocd/application.yaml
if kubectl -n argocd get deployment argocd-server >/dev/null 2>&1; then
  echo "Argo CD is already installed; leaving it alone."
else
  helm upgrade --install \
    "$(yq '.spec.sources[0].helm.releaseName' "$app")" \
    "$(yq '.spec.sources[0].chart' "$app")" \
    --repo "$(yq '.spec.sources[0].repoURL' "$app")" \
    --version "$(yq '.spec.sources[0].targetRevision' "$app")" \
    --namespace argocd --create-namespace \
    --values platform/argocd/values.yaml \
    --wait --timeout 10m
fi

if kubectl -n argocd get secret repo-heap-k8s >/dev/null 2>&1; then
  echo "Repo credential repo-heap-k8s already exists; leaving it alone."
else
  : "${DEPLOY_KEY:?set DEPLOY_KEY to the private half of the deploy key; see bootstrap/README.md}"
  kubectl -n argocd create secret generic repo-heap-k8s \
    --from-literal=type=git \
    --from-literal=url="$(yq '.spec.source.repoURL' bootstrap/root.yaml)" \
    --from-file=sshPrivateKey="$DEPLOY_KEY"
  kubectl -n argocd label secret repo-heap-k8s argocd.argoproj.io/secret-type=repository
fi

kubectl apply -f bootstrap/root.yaml

echo
echo "Done. Argo CD now syncs everything else from main."
echo "Initial admin password:"
echo "  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
