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
  cluster runs a build of `main` of MuseFlow (`make update-image`), and a release is tagged on a commit it ran.
- A pinned version (tool, chart, action, K3s) changes through a PR of Renovate or by hand, never half: a tool's hash is
  rewritten by `scripts/bump-tool.sh`, Flux's components regenerated. How: `docs/updates.md`.
- Before a PR, run `/pre-pr`: the gates, the reviews, then the PR itself; a hook refuses `gh pr create` from a HEAD it
  did not validate. How it works: `docs/pre-pr.md`.

## Who merges
- **Text only** (a page of `docs/`, the `README.md`, a comment no tool reads): the agent merges its own PR once the
  gates, the reviewers and the CI are green, and says so in one line. Never text only: a command or a security
  instruction in a page, a text that says who merges, describes the gates or accepts a risk, `.claude/`, this file.
  *Why:* these commands run with the rights of production, and an agent does not loosen its own guards.
- **Everything else, or in doubt**: the user merges, never the agent. When the change is sensitive (access, network,
  secrets, data, backups, cost, anything irreversible), the user first runs the proof given by the PR and pastes its
  output; the agent says whether it holds. When no command can prove it, or only in production, after the merge and the
  deploy, the agent asks a plain, guided question before the merge. *Why:* a protection seen working on the cluster
  proves more than a diff that looks right.
- A PR of Renovate follows the table of `docs/updates.md`; a version changed by hand is merged by the user.
