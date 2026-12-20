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
    subgraph app["namespace museflow"]
      api["app (API)"]
      workers["worker-batch, worker-interactive, relay, beat"]
    end
    flux -- "Helm release" --> app
    app -- "5432, 5672, 6379" --> data
  end
  client([curl]) -- "api.museflow.localhost:8080, through Traefik" --> api
  app -- "uploads" --> r2[("R2 bucket museflow-uploads-local")]
  agekey[/"~/.config/sops/age/keys.txt (never in git)"/] -- "make sops-key" --> key
```

## From an empty machine to the cluster

Requirements: Docker, `make`, `curl`, `git`, `jq` (for the [gates](pre-pr.md) and a [restore](backup.md#restore)), and `~/.local/bin` in your `PATH`.

1. `make tools` installs the pinned CLIs (`tools.versions`: URL and sha256 for each; a mismatch stops the install). A new version comes in a PR of
   Renovate: [Automatic updates](updates.md).
2. Create the age key, and **store a copy outside the machine** (a password manager) before using it:
   `age-keygen -o ~/.config/sops/age/keys.txt && chmod 600 ~/.config/sops/age/keys.txt`.
   Put the public key (`age1...`) in `.sops.yaml`. Restoring a lost key from the backup is the same file at the same path.
3. `make cluster-up` creates the k3d cluster (ingress on `localhost:8080` and `:8443`).
4. `make sops-key` gives the cluster the private key as the `sops-age` Secret.
5. `make bootstrap` prints the Flux bootstrap command. It uses a GitHub fine-grained token limited to this repository
   (`Contents` and `Administration`, read and write), so you run it yourself after `export GITHUB_TOKEN=...`.
   **Store the token and its expiry date in a password manager at once**: GitHub shows it only once, and the deploy key
   of Flux [depends on it](#the-access-of-flux-to-this-repository).
6. `make status` shows Flux and the pods. Every Kustomization should be `Ready`.
7. Recreate the pods K3s started before Flux, for their [limits](#workloads-shipped-by-k3s-namespace-kube-system).

From then on, a commit on the tracked branch is applied within about a minute (up to ten for a drift fix).

`make cluster-down` deletes the cluster. Repeating steps 3 to 7 rebuilds it from git alone.

## The access of Flux to this repository

```mermaid
flowchart LR
  token["GitHub token (yours)"] -- "flux bootstrap creates" --> key["deploy key, read and write"]
  key -- "Secret flux-system" --> flux["Flux: reads git, commits the image tags"]
  token -. "expired or deleted: the key stops working" .-> key
```

The key writes to the whole repository: GitHub can't limit it to a path. Whoever takes over this cluster can thus change
`main`. Production applies [one commit chosen by hand](server.md#deploy), which this key can't change, and holds no
key to the repository.

To replace the key (token expired, or lost and
deleted), create a token, delete the Secret, then run the command of `make bootstrap` with `BRANCH=main`:

```sh
kubectl --context k3d-museflow-local -n flux-system delete secret flux-system
```

Without the delete, the bootstrap keeps the old key. It may end with `secrets "flux-system" not found`, a status older
than the new Secret: `flux --context k3d-museflow-local reconcile source git flux-system` tells if the key works.

## Working with secrets

- Name the file `*.sops.yaml` and keep the values under `data` or `stringData`.
- Write it in clear in a scratch place, then `sops -e -i path/to/secret.sops.yaml` before `git add`.
- Check the diff shows `ENC[...]` only. A secret ever pushed in clear is rotated, not only removed.
- The local key and the production key are different keys, with different rules in `.sops.yaml`.
- Rotating a password: change it in the `*.sops.yaml` file. Redis reads it at its next start. PostgreSQL and
  RabbitMQ read it when their volume is created only (checked: CloudNativePG does not follow a change of the secret),
  so also set it in the running service: `ALTER ROLE museflow PASSWORD '...'` with `psql -U postgres` in the
  `museflow-db-1` pod, and `rabbitmqctl change_password museflow '...'` in `rabbitmq-0`.
- These passwords are also in `apps/local/museflow-app.sops.yaml`, as a pod reads no Secret of another namespace:
  change both files.
- A pod reads its Secret when it starts: after a change of `museflow-app`, run
  `kubectl --context k3d-museflow-local -n museflow rollout restart deployment`.

## Stateful services (namespace `data`)

| Service | How | Reached at | Volume |
|---|---|---|---|
| PostgreSQL 19 | CloudNativePG `Cluster`, 1 instance | `museflow-db-rw.data.svc:5432` | 5 Gi `local-path` |
| RabbitMQ 4.4.1 | `StatefulSet`, official image with the management plugin | `rabbitmq.data.svc:5672` | 2 Gi `local-path` |
| Redis 8.12.2 | `StatefulSet`, password, append-only file | `redis.data.svc:6379` | 1 Gi `local-path` |

Credentials are the `*.sops.yaml` files of `infrastructure/config/local/data/` (the manifests
it shares with production are in `infrastructure/config/base/data/`). The services are `ClusterIP`:
nothing is routed from outside, and a `NetworkPolicy` lets in only the `museflow` namespace, and the
PostgreSQL operator. The namespace enforces the `restricted` Pod Security level (no root, no privilege), and Flux never prunes it nor the PostgreSQL `Cluster`: removing them from git leaves them, and their volumes, in place. The RabbitMQ UI is reached with
`kubectl --context k3d-museflow-local -n data port-forward svc/rabbitmq 15672` (user and password from its secret).
To go lighter, use the image `rabbitmq:4.4.1` and drop the port 15672 (see the comment in `rabbitmq.yaml`).

The CronJob that dumps PostgreSQL to R2 is suspended here, started by hand to test it: see
[Backup and restore](backup.md).

Measured on the local cluster at rest: PostgreSQL about 50 Mi, RabbitMQ about 120 Mi, Redis 5 Mi, the operator 30 Mi.

## MuseFlow (namespace `museflow`)

```mermaid
flowchart LR
  commit([Commit]) --> flux["Flux: helm upgrade"] --> job["Job migration: alembic upgrade head"]
  job -- "succeeded" --> pods["the new pods replace the old ones"]
  job -- "failed" --> stop["the old pods keep running, tried again every 2 min"]
```

The chart is `apps/museflow/`, one template per process; `apps/local/helmrelease.yaml` sets the image and the settings of
this cluster. The API answers at `http://api.museflow.localhost:8080`.

```sh
alias m='kubectl --context k3d-museflow-local -n museflow'
m get pods
m logs job/migration
m logs deploy/worker-batch -f
m exec -it deploy/app -- museflow users create --email you@example.com   # no email is sent here: no registration
```

- **No paid call**: the OpenRouter and Spotify keys of this cluster are dummies. A history import needs neither.
- **The image**: see [New images](#new-images).
- **The schema**: until ychab/museflow#510, a new schema replaces the only revision, and the migration fails on a database
  made by the previous one. Empty it, and the next try of Flux creates it again. **It deletes all the data of MuseFlow**:

  ```sh
  kubectl --context k3d-museflow-local -n data exec museflow-db-1 -c postgres -- psql -U postgres -d museflow \
    --single-transaction -c 'DROP SCHEMA public CASCADE' -c 'CREATE SCHEMA public AUTHORIZATION pg_database_owner' \
    -c 'GRANT USAGE ON SCHEMA public TO PUBLIC'
  ```

- **The uploads** wait for their import in the R2 bucket `museflow-uploads-local`, apart from the backups: the app lists
  the whole bucket, and a lifecycle rule deletes what is older than 3 days. How to create it:
  [the docs of MuseFlow](https://github.com/ychab/museflow/blob/main/docs/technical/api-and-workers.md#on-a-bucket-in-production).
- **The `/tmp` of `worker-batch`** is sized for two archives at once (`values.yaml`). A killed import leaves its files
  there; past the size, Kubernetes replaces the pod, and RabbitMQ delivers the import again.
- **An import over 500,000 plays and skips** is refused (`archive_invalid`): the default of
  `MUSEFLOW_HISTORY_IMPORT_MAX_ENTRIES`.

Measured on the local cluster at rest: the API about 130 Mi, each worker 220 Mi, the relay and beat 110 Mi. Two imports of
1 GB at once, 218,000 plays each, every one of a different track, with the image `main-706-de0dd08`: 2 GB in `/tmp`,
990 Mi for `worker-batch`, 340 Mi for PostgreSQL.

### New images

```mermaid
flowchart LR
  ci["CI of MuseFlow: main-run-sha"] --> registry[("ghcr.io")]
  registry -- "read every 5 min" --> policy["ImagePolicy: highest run"]
  policy --> automation["ImageUpdateAutomation"]
  automation -- "commits the tag in apps/local/helmrelease.yaml" --> repo[("museflow-infra, main")]
  repo --> upgrade["helm upgrade"]
```

`apps/local/image-automation.yaml` holds the three resources. `flux --context k3d-museflow-local get images all -A`
shows the tag chosen and the state of the automation; `git log --author=Flux -- apps/local/helmrelease.yaml`, its
commits. A build replaced by a newer one before Flux reads the registry is never deployed. Production has no such automation: its image
will be a release, written by hand.

- **Pull before you push**: Flux commits to `main` too.
- **To go back to an older image**, suspend the automation, or it writes the newest tag again:
  `flux --context k3d-museflow-local -n museflow suspend image update museflow`. Then commit the older tag on `main`. Once
  a fixed build is published, run the same command with `resume`: nothing else ends the suspension.
- **An image with a new schema** fails its migration and the old pods keep running: see "The schema" above.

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

- The API sees one address for every client, as the load balancer in front of Traefik replaces it: its rate limits per
  address are shared by all. To be solved on the real server (#6, #8).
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

  A change in `clusters/local/` is not applied meanwhile: do it with
  `kubectl --context k3d-museflow-local apply -f clusters/local/<file>.yaml`.

  The image automation follows the same branch: it may commit a new tag there. Suspend it if it gets in the way,
  and resume it after the test ([New images](#new-images)).

  Once the test is over, patch the `GitRepository` with `"branch":"main"`, then `flux --context k3d-museflow-local resume kustomization flux-system`.
- When the cluster can't resolve names (Flux: `lookup github.com ... server misbehaving`), restart the node:
  `docker restart k3d-museflow-local-server-0`. The volumes persist.
- Pulling a large image can time out inside k3d (seen with the PostgreSQL one). `docker pull <image>` then
  `k3d image import <image> -c museflow-local` loads it from the host.
