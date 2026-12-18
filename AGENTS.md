# museflow-infra agent guidelines

Deployment of MuseFlow (`ychab/museflow`): OpenTofu for the server, Flux manifests and Helm charts for the K3s cluster.
Claude Code reads this file natively: never add a `CLAUDE.md`.

## Rules
- Everything written for the repo is in English: manifests, comments, commit messages, issues, docs.
- The repo is public. Never commit a secret in clear: a secret is a `*.sops.yaml` file encrypted by SOPS. The age
  private key, the OpenTofu state and the cloud tokens stay out of git. A secret ever pushed in clear is rotated, not
  only removed from the history.
- Never real user data in issues, PRs or docs (genres, artists, listening history): counts and fictional examples.
- Less is more: the simplest manifest that meets the need, sized for a handful of users on one 8 GB node; every
  workload sets its `requests` and `limits`.
- Every change is validated on the local cluster (k3d) before it reaches `clusters/prod`. An image too: the local
  cluster follows the newest build of `main` of MuseFlow, and a release is tagged on a commit it ran.
- A pinned version (tool, chart, action, K3s) changes through a PR of Renovate or by hand, never half: a tool's hash is
  rewritten by `scripts/bump-tool.sh`, Flux's components regenerated. How: `docs/updates.md`.
- Before a PR, run `/pre-pr`: the gates, the reviews, then the PR itself; a hook refuses `gh pr create` from a HEAD it
  did not validate. How it works: `docs/pre-pr.md`.
