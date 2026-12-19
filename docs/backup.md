# Backup and restore of PostgreSQL

In production (still to come), one dump a day goes to Cloudflare R2 and three are kept: the data can go back three
days at most. On the local cluster the CronJob is suspended: it runs only when started by hand, to test it.

```mermaid
flowchart LR
  subgraph job["CronJob db-backup, 03:00 UTC"]
    dump["dump: pg_dump, then reads the file back"] -- "only if it succeeded" --> upload["upload: rclone"]
  end
  pg[("PostgreSQL museflow")] --> dump
  upload --> r2[("R2 bucket: backups/museflow-1, -2, -3.dump")]
  r2 -. "restore, by hand" .-> new[("museflow_restore")]
  new -. "renamed" .-> pg
```

- **Three fixed names.** The number is the day modulo 3, so each file is replaced every three days. `rclone lsl` gives
  the dates. No lifecycle rule: it counts days, so it would delete the last good dump of a job that keeps failing.
- **A bad dump is never uploaded.** A failed `pg_dump`, a truncated file or a database without tables fails the job and
  leaves the bucket as it was. Tables without rows are not detected.
- **A failure is a failed job**, shown by `k get jobs`. The alert waits for ychab/museflow#470.
- **Accepted risk:** the token of the cluster can overwrite or delete the dumps, so whoever takes over the cluster can
  destroy the database and its backups together. A bucket lock would prevent it, but also refuse a second run in a day.

The manifest is `infrastructure/config/base/data/backup.yaml`, its bucket set by each cluster. The commands of this page use these
shortcuts; for production, change `CTX`:

```sh
CTX=k3d-museflow-local
alias k='kubectl --context "$CTX" -n data'
```

## Set up R2 for a cluster

One bucket per cluster, for the backups only: a token is limited to a bucket, not to a prefix, and two clusters sharing
one would overwrite each other's dumps.

1. Create the bucket (local: `museflow-backups-local`) in the **European Union** jurisdiction, which can't be changed
   later. No public access, no lifecycle rule.
2. Create an account API token, **Object Read & Write**, applied to this bucket only.
3. Put `endpoint` (`https://<ACCOUNT_ID>.eu.r2.cloudflarestorage.com`), `access_key_id` (32 characters) and
   `secret_access_key` (64 characters) in the Secret `r2-backup`, encrypted as in
   [Working with secrets](local-cluster.md#working-with-secrets).

## Run a backup now

```sh
k create job db-backup-manual --from=cronjob/db-backup
k wait --for=condition=Complete job/db-backup-manual --timeout=120s
k logs job/db-backup-manual -c upload
k delete job db-backup-manual
```

## Restore

The dump goes into a new database, checked before it replaces the current one. It is streamed from R2 to PostgreSQL:
no copy of the users' data stays on your machine, which needs `jq`.

1. Production only: stop the CronJob, as a daily dump of damaged data, or of a rebuilt database whose tables are still
   empty, would replace the good ones. Flux is suspended first, as it would undo the change.

   ```sh
   flux --context "$CTX" suspend kustomization infrastructure-config
   k patch cronjob db-backup -p '{"spec":{"suspend":true}}'
   ```

2. Start `restore-shell`: the two containers of the CronJob, idle for 30 minutes, with rclone and the R2 token in
   `upload`, and the PostgreSQL tools and the `museflow` user in `dump`.

   ```sh
   k create job restore-shell --from=cronjob/db-backup --dry-run=client -o json \
     | jq '.spec.template.spec |= (.containers += .initContainers | del(.initContainers) | .containers[].args = ["sleep 1800"])' \
     | k create -f -
   k wait --for=create --for=condition=Ready pod -l job-name=restore-shell --timeout=60s
   k exec job/restore-shell -c upload -- sh -c 'rclone lsl "r2:$BUCKET/backups"'
   ```

3. Pick a dump by its date, here `museflow-2.dump`, and restore it beside the current database. `museflow` is not a
   superuser, so a forged dump can't run commands on the server.

   ```sh
   k exec museflow-db-1 -c postgres -- createdb -U postgres -O museflow museflow_restore
   k exec job/restore-shell -c upload -- sh -c 'rclone cat "r2:$BUCKET/backups/museflow-2.dump"' \
     | k exec -i job/restore-shell -c dump -- pg_restore --exit-on-error --single-transaction -d museflow_restore
   ```

4. Check the tables and their rows, then close the shell.

   ```sh
   k exec job/restore-shell -c dump -- psql -d museflow_restore -c 'SELECT count(*) FROM museflow_user'
   k delete job restore-shell
   ```

5. Stop the app, which must hold no connection, then swap the two databases. Its release is suspended first, as an
   upgrade would start it again.

   ```sh
   flux --context "$CTX" suspend helmrelease museflow -n museflow
   kubectl --context "$CTX" -n museflow scale deployment --all --replicas=0
   kubectl --context "$CTX" -n museflow wait --for=delete pod --timeout=150s \
     -l 'app in (app, worker-batch, worker-interactive, relay, beat)'
   k exec museflow-db-1 -c postgres -- psql -U postgres -v ON_ERROR_STOP=1 \
     -c 'ALTER DATABASE museflow RENAME TO museflow_old' \
     -c 'ALTER DATABASE museflow_restore RENAME TO museflow'
   ```

6. Start the app. Resuming its release changes nothing by itself: forcing an upgrade runs the migration, which brings an
   older dump to the current schema, then starts the pods.

   ```sh
   flux --context "$CTX" resume helmrelease museflow -n museflow
   flux --context "$CTX" reconcile helmrelease museflow -n museflow --force
   ```

   Once you have checked that the app works, and only then, drop the old database: it is the way back.

   ```sh
   k exec museflow-db-1 -c postgres -- dropdb -U postgres museflow_old
   ```

7. Production only: start the CronJob again. On the local cluster it stays suspended.

   ```sh
   k patch cronjob db-backup -p '{"spec":{"suspend":false}}'
   flux --context "$CTX" resume kustomization infrastructure-config
   ```

Run on the local cluster on 2026-12-16 from a dump in R2, with fictional data: schema and rows identical, `alembic
check` clean, and the API of the published image logs a user in and reads their data. Steps 5 and 6 were run again with
the deployed app on 2026-12-17, from a dump made in place.
