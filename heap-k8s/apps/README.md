# apps

Each directory here with an `app.yaml` becomes one Argo CD Application, `app-<dir>`, deployed into namespace `app-<dir>` by the ApplicationSets in `bootstrap/community-apps.yaml`.

## Creating an app

1. Copy [`_template/app.yaml`](_template/app.yaml) to `apps/<name>/app.yaml`.
2. Put your username under `owners` (`kubectl auth whoami` prints it), and uncomment the fields your app needs. The file explains each one and what it defaults to.
3. Run `scripts/validate.sh` and open a PR.
4. A few minutes after it merges, the app is at https://argocd.k8s.cluster.recurse.com as `app-<name>`.

Anything `app.yaml` has no field for goes beside it as a manifest: every other `.yaml` file in your directory is applied as it is. To build the directory with Kustomize instead (for `helmCharts`, say), add a `kustomization.yaml` and set `kustomize: true` in `app.yaml`.

## What your namespace starts with

`charts/rc-app-template` gives every app four defaults.

| What | Default |
|---|---|
| Owners | The people under `owners:` in `app.yaml` get kubectl `edit` in your namespace: exec, port-forward, deleting pods, reading Secrets. In Argo CD they can restart the app and delete what it runs. Everyone can already look at everything but Secrets ([../docs/kubectl.md](../docs/kubectl.md)). |
| Quota | Set by `size:` in `app.yaml`; [`_template/app.yaml`](_template/app.yaml) has the table. No GPU unless a container's `gpu:` asks for one |
| Container defaults | A container in `app.yaml` with no `resources` requests 50m CPU and 64Mi, and its memory limit is an equal share of the app's `size`. There is no default CPU limit. Pods from your own manifests get the same request and a 256Mi limit |
| Network | Everything is denied unless allowed. Pods accept traffic from their own namespace, from Cilium's ingress and from Prometheus. They may reach each other, DNS, Alloy's OTLP ports, other apps, anything published at `*.k8s.cluster.recurse.com` and the internet; a CiliumNetworkPolicy of your own can allow more. |

Pods that the `baseline` Pod Security standard rejects (privileged, host network or PID, `hostPath`, added capabilities) are refused. For pods that `restricted` would reject, `kubectl apply` and Argo CD print a warning and nothing more.

## Volumes

Ask for a PersistentVolumeClaim and you get a directory on broome's `/data/k8s/<namespace>/<pvc>`, through the default StorageClass `heap-nfs`. Deleting the claim archives the directory instead of deleting it.

Use a PVC. Mounting `nfs:` or `hostPath:` volumes directly reaches parts of broome's disk that hold other people's data.

SQLite over NFS has locking problems. If your app keeps a database, run Postgres.

## GPUs

crosby, greene and mercer have NVIDIA GPUs and carry the label `gpu=true`. Set `gpu: 1` on the container that needs one; the app's quota follows.

## Publishing over HTTPS

Set `access: rc_public_url` on a container with a port named `http`. cert-manager gets the certificate.

It is published at `<name>.k8s.cluster.recurse.com`. The wildcard record already points at the cluster, so there's nothing to ask for. NodePort and LoadBalancer Services are refused.

## Logs, metrics and traces

Your app's logs are in Grafana (https://grafana.k8s.cluster.recurse.com) under Explore, Loki, `{namespace="app-<name>"}`, with nothing to set up. If it serves HTTP or gRPC, Beyla already records its request rate, errors and latency, and traces each request, so it shows up in the Beyla RED Metrics dashboard and in Tempo. Every `app-*` namespace also gets a 99% availability SLO from those numbers; an alert names your namespace in Zulip.

For more than that:

- **Your own metrics:** expose `/metrics` and add a ServiceMonitor or PodMonitor in your directory. Prometheus picks up both from any namespace.
- **Your own traces, metrics or logs over OTLP:** send them to `alloy.monitoring.svc:4317` (gRPC) or `:4318` (HTTP).
- **Your own SLO:** add a `PrometheusServiceLevel` to your directory. `platform/monitoring/manifests/slos.yaml` has examples.

## Secrets

Never commit a plain Secret. Seal it:

```sh
kubectl -n app-<name> create secret generic <secret> --from-literal=key=value \
  --dry-run=client -o yaml | kubeseal -o yaml > apps/<name>/<secret>.sealed.yaml
```

Only the cluster can decrypt the result, so it's safe to commit. Refer to the Secret from `env` or `secrets` in `app.yaml`.

## Removing an app

Delete the directory. Argo CD deletes the Application and everything in it; volumes are archived on broome. `git revert` brings it back.

## When a sync fails with "not permitted in project"

Your app tried to create something cluster-scoped: a CRD, a ClusterRole, a webhook. Those belong in `platform/`.
