#!/usr/bin/env bash
# Renders the repo and checks every object against the Kubernetes 1.36 schemas,
# and CRD schemas from the datree catalog. Runs in CI; locally:
#
#   scripts/validate.sh
#
# Needs helm with the helm-unittest plugin, kustomize, yq and kubeconform.
set -euo pipefail

KUBE_VERSION=${KUBE_VERSION:-1.36.0}
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
cd "$(dirname "$0")/.."

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
KUBE_VERSION=$KUBE_VERSION scripts/render.sh "$out"

status=0
for f in "$out"/argocd/*.yaml "$out"/apps/*.yaml; do
  echo "== ${f#"$out"/}"
  kubeconform -strict -summary -kubernetes-version "${KUBE_VERSION}" \
    -schema-location default -schema-location "$CRD_SCHEMAS" "$f" || status=1
done
# kro makes a Deployment and a Service named after each HeapApp. With a
# `containers` entry of the same name, Argo CD and kro would each keep putting
# their own version back.
for f in "$out"/apps/*.yaml; do
  dupes=$(yq -N 'select(.kind == "HeapApp" or .kind == "Deployment") | .metadata.name' "$f" | sort | uniq -d)
  if [ -n "$dupes" ]; then
    echo "${f#"$out"/}: a HeapApp and a container are both named: $dupes"
    status=1
  fi
done
# A sandbox gets what a small app gets. platform/heapapp/chart takes the
# numbers from the same platform.yaml but repeats the objects' shape for kro,
# so compare the two renders. Sandboxes also get a quota of their own that
# keeps them off the always-on priority.
guardrails='select(.kind == "ResourceQuota" or .kind == "LimitRange" or .kind == "CiliumNetworkPolicy")
  | select(.metadata.name != "sandbox-priorities")
  | {"kind": .kind, "name": .metadata.name, "spec": .spec}
  | sort_keys(..)'
helm template small charts/rc-app-template --namespace app-small --set 'owners={rc:1}' \
  | yq -N -o=json -I=0 "$guardrails" | sort > "$out/small.yaml"
helm template heapsandbox platform/heapapp/chart --values charts/rc-app-template/platform.yaml \
  | yq '.spec.resources[].template | split_doc' \
  | yq -N -o=json -I=0 "$guardrails" | sort > "$out/sandbox.yaml"
if ! diff -u "$out/small.yaml" "$out/sandbox.yaml"; then
  echo "platform/heapapp/chart no longer matches a small app"
  status=1
fi
# What the chart must refuse and what it must make, in helm-unittest's format.
helm unittest charts/rc-app-template || status=1
# Charts install CRDs that the catalog may not know yet, so platform renders
# skip objects with no schema instead of failing on them.
for f in "$out"/platform/*.yaml; do
  echo "== ${f#"$out"/}"
  kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version "${KUBE_VERSION}" \
    -schema-location default -schema-location "$CRD_SCHEMAS" "$f" || status=1
done
exit $status
