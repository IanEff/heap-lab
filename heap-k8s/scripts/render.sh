#!/usr/bin/env bash
# Renders everything Argo CD would apply into one YAML file per Application, so
# CI can validate it and diff it against main. Usage:
#
#   scripts/render.sh <out-dir>
#
# Needs helm, kustomize and yq.
set -euo pipefail

out=${1:?usage: scripts/render.sh <out-dir>}
KUBE_VERSION=${KUBE_VERSION:-1.36.0}
cd "$(dirname "$0")/.."
mkdir -p "$out/platform" "$out/apps" "$out/argocd"

# The Argo CD objects themselves.
for f in bootstrap/root.yaml bootstrap/community-apps.yaml projects/*.yaml platform/*/application.yaml; do
  printf -- '---\n'
  cat "$f"
done > "$out/argocd/argocd.yaml"

for app in platform/*/application.yaml; do
  dir=$(dirname "$app")
  name=$(basename "$dir")
  dest="$out/platform/$name.yaml"
  : > "$dest"

  # Sources with a chart are Helm releases, each with its own values files
  # (monitoring has several); sources with a path are plain manifests from
  # this repo. platform/rbac has no chart at all.
  for i in $(seq 0 $(($(yq '.spec.sources | length' "$app") - 1))); do
    src=".spec.sources[$i]"
    chart=$(yq "$src.chart // \"\"" "$app")
    [ -n "$chart" ] || continue
    repo=$(yq "$src.repoURL" "$app")
    # Argo CD reads a repoURL with no scheme as an OCI registry; helm wants oci://.
    if [[ $repo == *://* ]]; then ref=("$chart" --repo "$repo"); else ref=("oci://$repo/$chart"); fi
    values=()
    for v in $(yq "$src.helm.valueFiles[] // \"\"" "$app"); do
      values+=(--values "${v#\$values/}")
    done
    helm template \
      "$(yq "$src.helm.releaseName" "$app")" \
      "${ref[@]}" \
      --version "$(yq "$src.targetRevision" "$app")" \
      --namespace "$(yq '.spec.destination.namespace' "$app")" \
      --kube-version "$KUBE_VERSION" \
      --include-crds \
      ${values[@]+"${values[@]}"} \
      >> "$dest"
  done

  for i in $(seq 0 $(($(yq '.spec.sources | length' "$app") - 1))); do
    src=".spec.sources[$i]"
    path=$(yq "$src.path // \"\"" "$app")
    [ -n "$path" ] || continue
    if [ "$(yq "$src | has(\"helm\")" "$app")" = true ]; then
      # A chart in this repo. Its value files are paths from the repo's root.
      values=()
      for v in $(yq "$src.helm.valueFiles[] // \"\"" "$app"); do
        values+=(--values "${v#/}")
      done
      helm template "$(yq "$src.helm.releaseName" "$app")" "$path" \
        --kube-version "$KUBE_VERSION" ${values[@]+"${values[@]}"} >> "$dest"
      continue
    fi
    for f in "$path"/*.yaml; do
      [ -e "$f" ] || continue
      printf -- '---\n' >> "$dest"
      cat "$f" >> "$dest"
    done
  done
done

for dir in apps/*/; do
  name=$(basename "$dir")
  group=apps
  values=${dir}app.yaml
  dest="$out/$group/$name.yaml"
  if [ ! -e "$values" ]; then
    echo "$dir has no app.yaml, so Argo CD doesn't deploy it" >&2
    continue
  fi
  if [ "$name" = _template ]; then
    # The template's optional fields are commented out. Rendered with all of
    # them uncommented, so an example that stops working fails here.
    values=$(mktemp)
    sed -e '/^##/d' -e 's/^# \{0,1\}//' "${dir}app.yaml" > "$values"
  fi
  helm template "${name#_}" charts/rc-app-template --values "$values" \
    --namespace "app-${name#_}" --kube-version "$KUBE_VERSION" > "$dest"
  if [ "$name" = _template ]; then
    rm -f "$values"
    continue
  fi
  if [ "$group" = apps ]; then
    helm template "$name" charts/project --values "$values" \
      --namespace argocd > "$out/argocd/project-$name.yaml"
  fi
  if [ "$(yq '.kustomize // false' "$values")" = true ]; then
    printf -- '---\n' >> "$dest"
    kustomize build "$dir" >> "$dest"
  else
    for f in "$dir"*.yaml; do
      [ "$f" = "$values" ] && continue
      printf -- '---\n' >> "$dest"
      cat "$f" >> "$dest"
    done
  fi
done
