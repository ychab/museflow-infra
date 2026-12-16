# Backup and restore of PostgreSQL

One dump a day goes to Cloudflare R2, and three are kept: the data can go back three days at most.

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
- **A failure is a failed job**, shown by `kubectl -n data get jobs`. The alert waits for ychab/museflow#470.
- **On the local cluster the CronJob is suspended**: it runs only when started by hand.

The manifest is `infrastructure/config/local/data/backup.yaml`.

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
alias k='kubectl --context k3d-museflow-local -n data'
k create job db-backup-manual --from=cronjob/db-backup
k wait --for=condition=Complete job/db-backup-manual --timeout=120s
k logs job/db-backup-manual -c upload
k delete job db-backup-manual
```

## Restore

The dump goes into a new database, checked before it replaces the current one.

1. Download it. The job `r2-shell` is the CronJob without its dump: rclone, with the token already set.

   ```sh
   k create job r2-shell --from=cronjob/db-backup --dry-run=client -o json \
     | jq 'del(.spec.template.spec.initContainers) | .spec.template.spec.containers[0].args = ["sleep 1800"]' \
     | k create -f -
   k wait --for=condition=Ready pod -l job-name=r2-shell --timeout=60s
   k exec job/r2-shell -- sh -c 'rclone lsl "r2:$BUCKET/backups"'      # pick one by its date
   k exec job/r2-shell -- sh -c 'rclone cat "r2:$BUCKET/backups/museflow-2.dump"' > museflow.dump
   k delete job r2-shell
   ```

2. Restore it beside the current database.

   ```sh
   k exec museflow-db-1 -c postgres -- createdb -U postgres -O museflow museflow_restore
   k exec -i museflow-db-1 -c postgres -- \
     pg_restore -U postgres --exit-on-error --single-transaction -d museflow_restore < museflow.dump
   ```

3. Check it: the tables and their rows, with `psql -U postgres -d museflow_restore` in the same pod.
4. Stop the app, which must hold no connection, then swap the two databases.

   ```sh
   k exec museflow-db-1 -c postgres -- psql -U postgres -v ON_ERROR_STOP=1 \
     -c 'ALTER DATABASE museflow RENAME TO museflow_old' \
     -c 'ALTER DATABASE museflow_restore RENAME TO museflow'
   ```

5. Start the app. Once it works, drop the old database (`dropdb -U postgres museflow_old`) and delete `museflow.dump`
   from your machine: it holds the users' data.

Run on the local cluster on 2026-12-16 from a dump downloaded from R2, with fictional data: schema and rows identical,
`alembic check` clean, and the API of the published image logs a user in and reads their data. To be run again with the
deployed app (#4).
