# heapapp

Run a container at an HTTPS URL on Heap with two `kubectl` commands and no PR. Two kinds do it, both defined with kro (`platform/kro`):

| Kind | What it makes | Who may create one | Argo CD |
|---|---|---|---|
| `HeapSandbox` (cluster-wide) | Namespace `u-<your RC id>` with you as its owner, plus the quota, default limits and network policy of a `size: small` app (`charts/rc-app-template`). No GPU: an app that needs one belongs in `apps/` | You, named for yourself, once | Never sees it |
| `HeapApp` (in a namespace) | A Deployment, a Service and, when `public: true`, an Ingress with a certificate | Owners of the namespace | Syncs it if it's committed under `apps/<name>/` |

The sandbox is for trying things. Nothing in it is in git, nothing in it is backed up, and deleting the HeapSandbox deletes everything in the namespace. There's no expiry yet. An app that others depend on belongs in `apps/`.

## Try it

You need kubectl logged in to Heap (`docs/kubectl.md`). `kubectl auth whoami` shows your username, `rc:<your RC id>`.

```sh
# Your namespace. Use your own RC id; any other is refused.
kubectl create -f - <<<'{"apiVersion": "heap.recurse.com/v1alpha1", "kind": "HeapSandbox", "metadata": {"name": "u-<your RC id>"}}'

# An app.
kubectl apply -n u-<your RC id> -f - <<'EOF'
apiVersion: heap.recurse.com/v1alpha1
kind: HeapApp
metadata:
  name: hello
spec:
  image: docker.io/nginxinc/nginx-unprivileged:1.27-alpine
  public: true
EOF

kubectl get heapapps -n u-<your RC id>
```

`kubectl get heapapps` shows the URL once the pod is up, usually in a few seconds: `https://hello-u-<id>.k8s.cluster.recurse.com`. The certificate and the route take a few seconds more.

## Fields

| Field | Default | Notes |
|---|---|---|
| `image` | required | Pin a tag. The container must run as a non-root user (`restricted` pod security warns otherwise) |
| `port` | `8080` | What the container listens on |
| `public` | `false` | Publish at `https://<host>.k8s.cluster.recurse.com` |
| `host` | `<name>-<namespace>`, or `<name>` in `app-<name>` | One DNS label. The platform's names (`argocd`, `grafana` and a few more, in `manifests/policies.yaml`) are refused. Nothing stops two people choosing the same custom host, so check `kubectl get ingress -A` first |

A HeapApp in a sandbox runs at the lowest priority, `heap-idle`: when an app in `apps/` needs the room, sandbox apps are stopped first and start again when there is some. A sandbox can't use `heap-always-on`. A HeapApp sets no CPU or memory of its own. Its container gets the namespace's defaults: 50m CPU and 64Mi requested, a 256Mi memory limit and no CPU limit. In `apps/`, don't give a HeapApp the name of a container in the same `app.yaml`; `scripts/validate.sh` refuses it.

This schema is a stand-in. The real fields are being worked out with the `apps/` chart work, so expect them to change.

## Keep it

Copy the HeapApp into `apps/<name>/` in a PR, without `namespace`, beside an `app.yaml` that lists you under `owners`. Argo CD deploys it to `app-<name>` and serves it at `<name>.k8s.cluster.recurse.com`. Delete the sandbox copy once it's up.

## How it fits together

- `manifests/heapapp.yaml` and `chart/templates/heapsandbox.yaml` are the kro definitions. The sandbox one is a Helm chart so that its quota and default limits come from `charts/rc-app-template/platform.yaml`, the same file apps are sized from. kro applies what they make with its own rights (`platform/kro/manifests/clusterrole-heap.yaml`), never yours, so a template is the policy: you fill in only its fields.
- `manifests/rbac.yaml` folds both kinds into Kubernetes' `view` and `edit` roles; kro grants nobody access to the kinds it registers. It also lets anyone who logs in create a HeapSandbox.
- `manifests/policies.yaml` holds two admission policies: a HeapSandbox carries its creator's own RC id, and a HeapApp's host is one label the platform doesn't use. Admins and service accounts are exempt, so a HeapApp synced from `apps/` isn't checked; review its host in the PR.
- Every resource a HeapApp makes carries an owner reference to it and its Argo CD tracking id. That puts the pods under the HeapApp in Argo CD's tree and keeps Argo CD from pruning them. kro puts back any hand edit within seconds.
- Pods carry `app.kubernetes.io/name: <name>` and `heap.recurse.com/kind: HeapApp`, so Beyla, Loki and the dashboards can tell which app a pod is.
- `platform/argocd/values.yaml` has a health check for both kinds: kro's `Ready` condition, or Degraded once the Deployment passes its three-minute progress deadline.

Deleting a definition (an RGD) leaves its instances and their pods running, unmanaged, until it's put back. Deleting an instance while its definition is gone waits until the definition returns.
