# Local cluster (k3d, Flux, SOPS)

The local cluster is where every change is validated before it reaches `clusters/prod`.

```mermaid
flowchart LR
  dev([You]) -- "git push" --> repo[("GitHub: museflow-infra")]
  repo -- "Flux pulls every ~1 min" --> flux
  subgraph k3d["k3d cluster (K3s in Docker)"]
    flux["Flux controllers"] -- "applies" --> cm["cert-manager + ClusterIssuer selfsigned"]
    key[["Secret sops-age (age private key)"]] -. "decrypts *.sops.yaml" .-> flux
  end
  agekey[/"~/.config/sops/age/keys.txt (never in git)"/] -- "make sops-key" --> key
```

## From an empty machine to the cluster

Requirements: Docker, `make`, `curl`, `git`, and `~/.local/bin` in your `PATH`.

1. `make tools` installs the pinned CLIs (`tools.versions`: URL and sha256 for each; a mismatch stops the install).
2. Create the age key, and **store a copy outside the machine** (a password manager) before using it:
   `age-keygen -o ~/.config/sops/age/keys.txt && chmod 600 ~/.config/sops/age/keys.txt`.
   Put the public key (`age1...`) in `.sops.yaml`. Restoring a lost key from the backup is the same file at the same path.
3. `make cluster-up` creates the k3d cluster (ingress on `localhost:8080` and `:8443`).
4. `make sops-key` gives the cluster the private key as the `sops-age` Secret.
5. `make bootstrap` prints the Flux bootstrap command. It uses a GitHub fine-grained token limited to this repository
   (`Contents` and `Administration`, read and write), so you run it yourself after `export GITHUB_TOKEN=...`.
6. `make status` shows Flux and the pods. Every Kustomization should be `Ready`.

From then on, a commit on the tracked branch is applied within about a minute (up to ten for a drift fix).

`make cluster-down` deletes the cluster. Repeating steps 3 to 5 rebuilds it from git alone.

## Working with secrets

- Name the file `*.sops.yaml` and keep the values under `data` or `stringData`.
- Write it in clear in a scratch place, then `sops -e -i path/to/secret.sops.yaml` before `git add`.
- Check the diff shows `ENC[...]` only. A secret ever pushed in clear is rotated, not only removed.
- The local key and the production key are different keys, with different rules in `.sops.yaml` (production: #6).

## Known gaps

- The workloads shipped by K3s (Traefik, metrics-server, local-path-provisioner) set no `requests` or `limits`.
- Flux tracks the ticket branch during development. After the merge, run the bootstrap again with `--branch=main`.
