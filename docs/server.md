# The server, step by step

One Hetzner Cloud server, created by OpenTofu (`tofu/`), that Flux then fills from `clusters/prod`, on the branch
`prod`. Every command here is run by you: they spend money or touch the server.

```mermaid
flowchart LR
  you([You]) -- "tofu apply" --> hz["Hetzner: server + firewall (22, 80, 443) + SSH key"]
  you -. "state" .-> r2[("R2: museflow-tofu-state")]
  hz -- "cloud-init, first boot" --> k3s["SSH by key, security updates, K3s"]
  you -- "SSH tunnel, then kubectl" --> k3s
  you -- "install Flux, by hand" --> k3s
  repo[("GitHub, branch prod")] -- "read over HTTPS" --> k3s
  you -- "A record, by hand" --> ovh[("OVH DNS")]
```

**Not there yet:** MuseFlow itself (`apps/prod`) and HTTPS (#8). What this gives is the server and the data services.

## Before the first time

Store each secret in the password manager **as soon as it is created**: most are shown once.

1. `make tools`.
2. An SSH key, if `~/.ssh/id_ed25519.pub` does not exist: `ssh-keygen -t ed25519`. It is the only way in.
3. **Hetzner:** an account, a project `museflow`, then *Security → API tokens*, **Read & Write**.
4. **R2, for the state:** a bucket `museflow-tofu-state` (European Union jurisdiction, no public access) and an account
   API token, **Object Read & Write**, on this bucket only.
5. **The age key of production**, if it does not exist:
   `age-keygen -pq -o ~/.config/sops/age/prod.txt && chmod 600 ~/.config/sops/age/prod.txt`, its public key in the first
   rule of `.sops.yaml`. Its copy in the password manager is what rebuilds the server.
6. **R2, for the backups:** the same with a bucket `museflow-backups-prod` and another token
   ([why](backup.md#set-up-r2-for-a-cluster)). Put its values in the Secret, in the editor `sops` opens:

   ```sh
   SOPS_AGE_KEY_FILE=~/.config/sops/age/prod.txt sops infrastructure/config/prod/data/r2-backup.sops.yaml
   ```

   Commit it: the file is encrypted.
7. Check the price of the server on Hetzner.
8. [The branch `prod`](#the-branch-prod) and its rules.

## The branch `prod`

```mermaid
flowchart LR
  others["PRs, Renovate, Flux of the local cluster"] --> main[("main")]
  main -- "you: git push origin main:prod" --> prod[("prod")]
  prod -- "read over HTTPS" --> server["Flux of the server"]
```

Only an administrator of the repository can move `prod`. Any session or token of your account is one, the
[token of the local bootstrap](local-cluster.md#the-access-of-flux-to-this-repository) included: it can also change the
rules. Keep it in the password manager only, never in a file or on a cluster. Once:

1. `git pull` on `main`, then `git push origin main:prod`: it creates the branch.
2. On GitHub, *Settings → Rules → Rulesets*, open `main: no rewrite, no deletion` and add `prod` to its target branches.
   Its bypass list stays empty.
3. *New branch ruleset*: name `prod: admins only`, *Enforcement status* **Active**, target the branch `prod`, rules
   **Restrict creations** and **Restrict updates** only. In the bypass list, add **Repository admin**, never
   **Deploy keys**.
4. Check that the key of the local cluster is refused. This pushes a commit on top of `prod` with that key:

   ```sh
   (
     key=$(mktemp) && trap 'rm -f "$key"' EXIT
     kubectl --context k3d-museflow-local -n flux-system get secret flux-system -o jsonpath='{.data.identity}' \
       | base64 -d > "$key"
     commit=$(git commit-tree 'origin/prod^{tree}' -p origin/prod -m 'test: must be refused')
     GIT_SSH_COMMAND="ssh -i $key -o IdentitiesOnly=yes -o IdentityAgent=none" \
       git push git@github.com:ychab/museflow-infra.git "$commit:refs/heads/prod"
   )
   ```

   Expected: `remote rejected`, with a rule violation. If the push goes through, the rule is wrong: fix it, then remove
   the test commit (`git push --force origin origin/prod:prod`, after taking `prod` out of the first ruleset for that
   one push: **add it back** right after).

## Deploy

A merge changes nothing in production until you move `prod`:

```sh
git switch main && git pull
git log -p origin/prod..main    # read it: this is what production will apply
git push origin main:prod
```

Read before you push: the rules stop the key of the local cluster on `prod`, not a bad commit it would leave on `main`.
To go back, revert on `main`, then deploy: `prod` is never rewritten.

## Create the server

The variables live in the shell only, never in a file of the repository.

```sh
read -rs HCLOUD_TOKEN && export HCLOUD_TOKEN
read -rs AWS_ACCESS_KEY_ID && export AWS_ACCESS_KEY_ID
read -rs AWS_SECRET_ACCESS_KEY && export AWS_SECRET_ACCESS_KEY
export AWS_ENDPOINT_URL_S3=https://<ACCOUNT_ID>.eu.r2.cloudflarestorage.com

tofu -chdir=tofu init
tofu -chdir=tofu plan -out=prod.tfplan    # read it: 3 resources to add, nothing to destroy
tofu -chdir=tofu apply prod.tfplan        # the server is billed from here, by the hour
```

The installation goes on for a few minutes after `apply`.

Before the first `ssh`, open the console of the server on Hetzner: cloud-init prints the fingerprints of its host keys at
the end of the first boot. `ssh` must show the same one before you answer `yes`: what follows sends the age key of
production to whatever answers.


```sh
IP=$(tofu -chdir=tofu output -raw ipv4)
ssh root@"$IP" cloud-init status --wait    # "status: done"; on an error, /var/log/cloud-init-output.log
```

## Reach the cluster

The API of Kubernetes is closed to the internet. Keep the tunnel open in its own terminal:

```sh
ssh -N -L 6443:127.0.0.1:6443 root@"$IP"
```

In another one, copy the access file once. It is an administrator of the cluster: keep it readable by you only.

```sh
(umask 077; ssh root@"$IP" cat /etc/rancher/k3s/k3s.yaml | sed 's/: default$/: museflow-prod/' > ~/.kube/museflow-prod.yaml)
export KUBECONFIG=~/.kube/config:~/.kube/museflow-prod.yaml    # both clusters; again in each new terminal
kubectl --context museflow-prod get nodes
```

## Install Flux

Production applies the branch `prod`, never `main`: the Flux of the local cluster holds a key that
[writes to `main`](local-cluster.md#the-access-of-flux-to-this-repository).

There is no `flux bootstrap`: it would commit to `prod`, which would then diverge from `main`. The files of
`clusters/prod/flux-system/` are in the repository instead. The repository is public, so the server reads it over HTTPS
and holds **no key and no token to the repository**: whoever takes over the server can't change it.

`clusters/prod/flux-system/` must be merged, then [deployed](#deploy) to `prod`. From an up-to-date `main`, with `prod` on
the same commit:

```sh
make sops-key CONTEXT=museflow-prod AGE_KEY=~/.config/sops/age/prod.txt
kubectl --context museflow-prod apply --server-side -f clusters/prod/flux-system/gotk-components.yaml
kubectl --context museflow-prod -n flux-system wait --for=condition=Available deployment --all --timeout=5m
kubectl --context museflow-prod apply -f clusters/prod/flux-system/gotk-sync.yaml    # Flux takes over from here
```

Then, once, recreate the pods K3s started before Flux, for their
[limits](local-cluster.md#workloads-shipped-by-k3s-namespace-kube-system), and check:

```sh
kubectl --context museflow-prod -n kube-system rollout restart deployment local-path-provisioner metrics-server
kubectl --context museflow-prod -n kube-system delete pod -l svccontroller.k3s.cattle.io/svcname=traefik
flux --context museflow-prod get kustomizations    # all Ready
kubectl --context museflow-prod get pods -A
```

## The DNS record

At OVH, an `A` record of the host name of the API (for example `api.example.org`) to `tofu -chdir=tofu output -raw ipv4`. A new server has a new address:
update the record.

## Change or destroy

- A change of `server_type` resizes the server in place (it reboots). Always read the `plan`.
- A change of `cloud-init.yaml`, of the K3s version or of the SSH key does **nothing** to a running server: replacing it
  would delete its data. To replace it on purpose, after a [backup](backup.md):
  `tofu -chdir=tofu apply -replace=hcloud_server.prod`.
- A new K3s version on the running server, after its [PR](updates.md): on the server, run the two `runcmd` lines of
  `tofu/cloud-init.yaml` that download and run `install.sh`, with the new version and its sha256.
- `tofu -chdir=tofu destroy` deletes the server **and every data on it**; only the dumps in R2 stay. It stops the
  billing: a server powered off is still billed.
- After a new server: tunnel and access file again, *Install Flux*, DNS record, then [restore](backup.md#restore) with
  `CTX=museflow-prod`. Once MuseFlow runs there, suspend `db-backup` until the restore is done
  (step 1 of the restore): a dump of empty tables would replace a good one. `ssh` refuses the new host key on a reused address: `ssh-keygen -R "$IP"`.
