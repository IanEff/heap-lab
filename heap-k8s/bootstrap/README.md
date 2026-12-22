# bootstrap

For building the cluster from nothing. In normal use nobody touches this directory.

| File | What it is |
|---|---|
| `bootstrap.sh` | Installs Argo CD with Helm, stores the deploy key as Argo CD's repo credential, then applies `root.yaml`. Run once per cluster. |
| `root.yaml` | The app-of-apps. It deploys `projects/*.yaml`, every `platform/*/application.yaml` and `community-apps.yaml`. |
| `community-apps.yaml` | Two ApplicationSets over `apps/*/app.yaml`. One makes the app's Argo CD project from `charts/project`. The other makes its Application: `charts/rc-app-template` rendered with that file, plus the directory's other manifests. |

## From an empty cluster

k3s and Cilium come first, from `ansible-playbook k3s.yml` in cluster-config, then the Secrets Argo CD and cert-manager refer to by name, from `ansible-playbook platform-secrets.yml`.

The repo is private, so Argo CD reads it with a read-only deploy key. Each cluster gets its own key, generated on one of its nodes so the private half never leaves the cluster:

If the cluster being replaced already has a key (Secret `argocd/repo-heap-k8s`), copy its private half to `/root/heap-k8s-deploy-key` on the new server before tearing the old one down, skip steps 1 and 2, and use that path for `$d/key` in step 3.

1. On a control-plane node, make the key:
   ```sh
   d=$(sudo mktemp -d)
   sudo ssh-keygen -q -t ed25519 -N '' -C argocd-heap -f "$d/key"
   sudo cat "$d/key.pub"
   ```
2. Put the public half in `opentofu/argocd-deploy-key.pub` (replacing the old cluster's key, if this cluster replaces it), open a PR, and run `tofu apply` once it merges.
3. Still on that node, with this repo checked out, run the script with the private half, then destroy the file. From then on the only copy is Secret `argocd/repo-heap-k8s`. The nodes have no Helm or yq; Nix has both. `k3s.yaml` points at `127.0.0.1`, hence `EXPECTED_SERVER`.
   ```sh
   . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
   nix-shell -p kubernetes-helm yq-go --run \
     "sudo env PATH=\$PATH KUBECONFIG=/etc/rancher/k3s/k3s.yaml EXPECTED_SERVER=https://127.0.0.1:6443 DEPLOY_KEY=$d/key bootstrap/bootstrap.sh"
   sudo shred -u "$d/key" && sudo rm -rf "$d"
   ```

The script refuses to run unless the kubeconfig points at `https://k8s.cluster.recurse.com:6443`; set `EXPECTED_SERVER` if the API is somewhere else. It installs the same chart and values that `platform/argocd` pins, so Argo CD adopts its own release on the first sync.

After that, restore the sealed-secrets controller key from its backup before sealed-secrets first syncs. Without it, every SealedSecret in the repo is unreadable and has to be sealed again.

## Why the root app has no finalizer

With `resources-finalizer.argocd.argoproj.io`, deleting `root` would delete every platform component and every community app. Without it, deleting `root` deletes nothing.
