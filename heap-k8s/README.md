# heap-k8s, lab copy

The part of [recursecenter/heap-k8s](https://github.com/recursecenter/heap-k8s) the lab can bring to Synced and Healthy, copied from the commit in `HEAP_K8S_MIRRORED` (`config/heap-lab.env`), with Heap's values written as placeholders and two deltas marked `heap-lab:`. `task argo` fills in the placeholders, publishes the tree from broome and lets Argo CD sync it. Everything else here is upstream's bytes.

It's a mirror, and mirrors drift. `task argo-drift` diffs this directory against upstream and fails when upstream has commits in a mirrored directory that this copy doesn't. Re-mirror then: copy the change in, keep the deltas, move `HEAP_K8S_MIRRORED`.

## What's mirrored

| Path | From upstream | Runbook |
|---|---|---|
| `bootstrap/` | All three files and the README; `bootstrap.sh` byte for byte | 4.4, 4.5 |
| `projects/` | Both AppProjects, unchanged | 4.5 |
| `platform/argocd` | Chart, values, OIDC login; plus delta 1 | 4.12, 4.13 |
| `platform/sealed-secrets` | Unchanged | 4.6 |
| `platform/cert-manager` | Chart and values unchanged; the ClusterIssuer is delta 2 | 4.7 |
| `platform/csi-driver-nfs` | Unchanged; `heap-nfs` points at the lab's broome | 4.8 |
| `platform/rbac` | Unchanged | kubectl logins |
| `apps/` | `_template` and the README; no apps | 4.14, Phase 5 |
| `scripts/` | `render.sh` and `validate.sh`, unchanged | 4.3 |

Left out, and why:

| Upstream | Why not here |
|---|---|
| `platform/monitoring` | kube-prometheus-stack wants more memory than 4 GiB VMs have spare (greene sat at 80% with it on 2026-11-18). Its `grafana-admin` Secret no longer blocks it: `platform-secrets.yml` makes one in the lab too. |
| `platform/nvidia-device-plugin` | No GPUs in the lab. |
| `platform/kuberay-operator` | Nothing in the lab runs Ray on the new cluster yet. Copy it in for a Phase 5 Ray drill; it syncs as is. |
| `apps/kafka` | A community app, not platform. Copy it in to drill an app that owns a volume and an Ingress. |
| `docs/`, `opentofu/`, `.github/`, the top-level README | Not anything Argo CD applies. |

`root.yaml` includes `platform/*/application.yaml`, so deleting a directory here is all it takes to leave a component out, and copying one back from upstream is all it takes to add it.

## Placeholders

| Placeholder | Heap's value | Lab's value, from |
|---|---|---|
| `${LAB_GIT_URL}` | `git@github.com:recursecenter/heap-k8s.git` (and the https form) | broome's git server, `LAB_IP_BROOME` and `LAB_GIT_PORT` |
| `${LAB_IP_BROOME}` | `23.136.216.133`, `heap-nfs`'s server | `LAB_IP_BROOME` |
| `${LAB_K8S_DOMAIN}` | `k8s.cluster.recurse.com`, the parent of every Ingress host | `LAB_K8S_DOMAIN` (`k8s.heap-lab`) |
| `${LAB_OIDC_ARGOCD_CLIENT_ID}` | Heap's `svc_` client | `.env` |

`heap_k8s_placeholders` and `heap_k8s_render` in `scripts/lib.sh` do the two directions. Only YAML is rewritten, comments included, so `bootstrap.sh` keeps Heap's `EXPECTED_SERVER` default and `task argo` passes the lab's API instead.

## What `task argo` does around the repo

Heap's bootstrap (`bootstrap/README.md`) is `k3s.yml`, then cluster-config's `platform-secrets.yml`, then `bootstrap.sh` with a deploy key for the private GitHub repo. The lab runs the same two scripts unchanged. `platform-secrets.yml` gets its vault values from the lab's inventory (`inventory/group_vars/k3s_cluster.yml`): Argo CD's client secret from `.env`, placeholders for Route53 and Grafana. The deploy key has no lab equivalent, because broome's git server is plain HTTP, so `task argo` creates `bootstrap.sh`'s Secret `repo-heap-k8s` itself with the lab's URL and no key, and `bootstrap.sh` leaves an existing one alone.

## The deltas

1. **`url: http://localhost:8080`** in `platform/argocd/values.yaml`. That's `task argo-ui`'s port-forward, and the lab's batchmate.id client redirects there. Heap's is `https://argocd.k8s.cluster.recurse.com`.
2. **The ClusterIssuer `letsencrypt-k8s-recurse-com` is self-signed.** Heap's proves names under `k8s.cluster.recurse.com` by DNS-01 in Route53. The lab's names resolve nowhere, its Route53 key is a placeholder, and every rebuild would register a new ACME account. Every Ingress that asks for the issuer gets a self-signed certificate.

Both are the lab's for good. The two deltas that used to come first, waves on the AppProjects and an Ingress health check, were heap-k8s findings 1 and 2; upstream fixed them in `dee4513` and `91cce5a`, and this copy dropped them at `2442b5a`.

## Running it

```bash
task argo                  # publish heap-k8s/, bootstrap Argo CD or refresh it
task argo-status
task argo-ui               # http://localhost:8080
task argo-drift            # this directory against upstream
task argo SOURCE=upstream  # all of upstream instead
```

`task argo` publishes the working tree, uncommitted edits included, as one commit on top of what broome already serves. Publishing is the lab's merge: edit here, `task argo`, watch Argo CD pick it up. `git restore heap-k8s` (`git clean` for new files) and another `task argo` is the revert.
