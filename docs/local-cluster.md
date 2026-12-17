# Local cluster (k3d, Flux, SOPS)

The local cluster is where every change is validated before it reaches `clusters/prod`.

```mermaid
flowchart LR
  dev([You]) -- "git push" --> repo[("GitHub: museflow-infra")]
  repo -- "Flux pulls every ~1 min" --> flux
  subgraph k3d["k3d cluster (K3s in Docker)"]
    flux["Flux controllers"] -- "applies" --> cm["cert-manager + ClusterIssuer selfsigned"]
    flux -- "applies" --> cnpg["CloudNativePG operator"]
    key[["Secret sops-age (age private key)"]] -. "decrypts *.sops.yaml" .-> flux
    subgraph data["namespace data (ClusterIP only, no Ingress)"]
      pg[("PostgreSQL museflow-db-rw :5432")]
      rmq[("RabbitMQ rabbitmq :5672, UI :15672")]
      redis[("Redis redis :6379")]
    end
    cnpg -- "runs" --> pg
    flux -- "applies" --> rmq
    flux -- "applies" --> redis
  end
  agekey[/"~/.config/sops/age/keys.txt (never in git)"/] -- "make sops-key" --> key
```

## From an empty machine to the cluster

Requirements: Docker, `make`, `curl`, `git`, `jq` (for the [gates](pre-pr.md) and a [restore](backup.md#restore)), and `~/.local/bin` in your `PATH`.

1. `make tools` installs the pinned CLIs (`tools.versions`: URL and sha256 for each; a mismatch stops the install).
2. Create the age key, and **store a copy outside the machine** (a password manager) before using it:
   `age-keygen -o ~/.config/sops/age/keys.txt && chmod 600 ~/.config/sops/age/keys.txt`.
   Put the public key (`age1...`) in `.sops.yaml`. Restoring a lost key from the backup is the same file at the same path.
3. `make cluster-up` creates the k3d cluster (ingress on `localhost:8080` and `:8443`).
4. `make sops-key` gives the cluster the private key as the `sops-age` Secret.
5. `make bootstrap` prints the Flux bootstrap command. It uses a GitHub fine-grained token limited to this repository
   (`Contents` and `Administration`, read and write), so you run it yourself after `export GITHUB_TOKEN=...`.
6. `make status` shows Flux and the pods. Every Kustomization should be `Ready`.
7. Recreate the pods K3s started before Flux, for their [limits](#workloads-shipped-by-k3s-namespace-kube-system).

From then on, a commit on the tracked branch is applied within about a minute (up to ten for a drift fix).

`make cluster-down` deletes the cluster. Repeating steps 3 to 7 rebuilds it from git alone.

## Working with secrets

- Name the file `*.sops.yaml` and keep the values under `data` or `stringData`.
- Write it in clear in a scratch place, then `sops -e -i path/to/secret.sops.yaml` before `git add`.
- Check the diff shows `ENC[...]` only. A secret ever pushed in clear is rotated, not only removed.
- The local key and the production key are different keys, with different rules in `.sops.yaml` (production: #6).
- Rotating a password: change it in the `*.sops.yaml` file. Redis reads it at its next start. PostgreSQL and
  RabbitMQ read it when their volume is created only (checked: CloudNativePG does not follow a change of the secret),
  so also set it in the running service: `ALTER ROLE museflow PASSWORD '...'` with `psql -U postgres` in the
  `museflow-db-1` pod, and `rabbitmqctl change_password museflow '...'` in `rabbitmq-0`.

## Stateful services (namespace `data`)

| Service | How | Reached at | Volume |
|---|---|---|---|
| PostgreSQL 19 | CloudNativePG `Cluster`, 1 instance | `museflow-db-rw.data.svc:5432` | 5 Gi `local-path` |
| RabbitMQ 4.4.1 | `StatefulSet`, official image with the management plugin | `rabbitmq.data.svc:5672` | 2 Gi `local-path` |
| Redis 8.12.2 | `StatefulSet`, password, append-only file | `redis.data.svc:6379` | 1 Gi `local-path` |

Credentials are the `*.sops.yaml` files of `infrastructure/config/local/data/`. The services are `ClusterIP`:
nothing is routed from outside. The namespace enforces the `restricted` Pod Security level (no root, no privilege),
and Flux never prunes it nor the PostgreSQL `Cluster`: removing them from git leaves them, and their volumes, in place. The RabbitMQ UI is reached with
`kubectl --context k3d-museflow-local -n data port-forward svc/rabbitmq 15672` (user and password from its secret).
To go lighter, use the image `rabbitmq:4.4.1` and drop the port 15672 (see the comment in `rabbitmq.yaml`).

The CronJob that dumps PostgreSQL to R2 is suspended here, started by hand to test it: see
[Backup and restore](backup.md).

Measured on the local cluster at rest: PostgreSQL about 50 Mi, RabbitMQ about 120 Mi, Redis 5 Mi, the operator 30 Mi.

## Workloads shipped by K3s (namespace `kube-system`)

K3s installs them itself; `infrastructure/base/kube-system/` only adds the `requests` and `limits` they lack:

- Traefik: a `HelmChartConfig`, the values K3s merges into its bundled chart.
- local-path-provisioner, svclb and metrics-server: K3s has no setting for them, so a `LimitRange` gives its defaults
  for whatever a container of the namespace does not set (for metrics-server, its memory limit only). No default CPU limit: it would also throttle CoreDNS.

A `LimitRange` applies when a pod is created. On a new cluster these pods start before Flux brings it, so recreate them
once after the bootstrap:

```sh
kubectl --context k3d-museflow-local -n kube-system rollout restart deployment local-path-provisioner metrics-server
kubectl --context k3d-museflow-local -n kube-system delete pod -l svccontroller.k3s.cattle.io/svcname=traefik
```

The same restart is needed once in production, with its own context.

metrics-server stays, for about 20 Mi: `kubectl top` is how the node is sized.

## Known gaps

- The Helm install jobs of K3s (`helm-install-*`) set limits larger than the 8 GB production node (32 CPU, 32 GB). They
  last under a minute, at an install or an upgrade; left as they are.
- To test a ticket branch before the merge (the `flux-system` Kustomization would undo the patch, so suspend it first):

  ```sh
  flux --context k3d-museflow-local suspend kustomization flux-system
  kubectl --context k3d-museflow-local -n flux-system patch gitrepository flux-system --type merge \
    -p '{"spec":{"ref":{"branch":"<branch>"}}}'
  ```

  A reconciliation already running at the suspend can still undo the patch: check the branch with
  `flux --context k3d-museflow-local get sources git`, and patch again if it is back to `main`.

  Once the test is over, patch the `GitRepository` with `"branch":"main"`, then `flux --context k3d-museflow-local resume kustomization flux-system`.
- When the cluster can't resolve names (Flux: `lookup github.com ... server misbehaving`), restart the node:
  `docker restart k3d-museflow-local-server-0`. The volumes persist.
- Pulling a large image can time out inside k3d (seen with the PostgreSQL one). `docker pull <image>` then
  `k3d image import <image> -c museflow-local` loads it from the host.
