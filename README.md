# museflow-infra

Deployment of [MuseFlow](https://github.com/ychab/museflow) on a single-node K3s cluster, driven by GitOps: what this
repository holds is what runs.

```
 museflow (app repo) ── CI ──► ghcr.io image
                                     │ on the local cluster, `make update-image` writes the new tag here
                                     ▼
 museflow-infra (this repo) ◄── Flux ── K3s on one Hetzner server
   tofu/      the server and its firewall (OpenTofu)
   clusters/  one entry point per cluster: local (k3d), prod
   infrastructure/  cert-manager, CloudNativePG, RabbitMQ, Redis, OpenTelemetry Collector
   apps/      the MuseFlow Helm chart and its release
```

The server is created by hand with OpenTofu: [the server, step by step](docs/server.md).

## Stack

| Concern | Choice |
|---------|--------|
| Server | Hetzner Cloud CX33 (x86, EU), provisioned with OpenTofu + cloud-init, Hetzner Cloud Firewall |
| Cluster | K3s single node, Traefik ingress, cert-manager + Let's Encrypt |
| GitOps | Flux, driven from the command line |
| Secrets | SOPS + age: committed encrypted, decrypted in the cluster only |
| Data | PostgreSQL (CloudNativePG), RabbitMQ, Redis on local volumes; daily `pg_dump` to Cloudflare R2, three kept ([how to restore](docs/backup.md)) |
| Files | Cloudflare R2 (S3 API) for the uploaded archives |
| Observability | Grafana Cloud free tier, through an in-cluster OpenTelemetry Collector |
| Web client | Cloudflare Pages, on its own subdomain |

Everything is built first on a local cluster (k3d) before the server replays it. The pinned versions (tools, charts,
actions) are kept up to date by [Renovate](docs/updates.md). Target: about 15 € a month.

## Secrets

This repository is public. Secrets live in it only encrypted by SOPS; the age private key, the OpenTofu state and the
cloud tokens never enter git.

## Status

Work in progress: see the [Production milestone](https://github.com/ychab/museflow-infra/milestones).
