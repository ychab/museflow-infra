# Before a PR: the gates and the reviewers

`/pre-pr`, a Claude Code skill, takes a finished change to an open PR. The gates are free and run locally;
the reviewers are subagents that start cold, without the context of the author.

```mermaid
flowchart TD
  change([Change committed]) --> gates["gates.sh: local checks, stop at the first failure"]
  gates --> route["route.sh: changed files → reviewers"]
  route -- "*.md" --> docs["docs-reviewer"]
  route -- "everything else, and the .md of .claude/" --> manifest["manifest-reviewer"]
  route -- "everything else, and the .md of .claude/" --> security["security-reviewer"]
  docs & manifest & security --> fixes["one report, fixes, gates again"]
  fixes --> marker["HEAD marked as validated"]
  marker --> pr["gh pr create"]
  pr -- "text only, CI green" --> agent(["the agent merges"])
  pr -- "everything else" --> user(["you run the proof if the change is sensitive, then you merge"])
  hook{{"hook: refuses a PR from any other HEAD"}} -.-> pr
```

What counts as text only or sensitive, and what the proof is: *Who merges*, in `AGENTS.md`.

## The gates

| Gate | What it checks |
|---|---|
| `committed` | Nothing is left uncommitted, and the branch has a commit: the gates check the one the PR opens from |
| `shell` | `shellcheck` on every script |
| `sops` | Every value of a `*.sops.yaml` is encrypted, and no Secret lives in another file, nor a `List`, which could hide one |
| `leaks` | `gitleaks` on the commits of the branch, as a secret removed later stays in the public history |
| `manifests` | Every kustomization, and every chart with the values of its release, builds and matches its schemas, custom resources included (`kubeconform`), except Secrets and CRDs, left to `cluster` |
| `tofu` | `tofu/` is formatted and valid. It reads neither the state nor Hetzner: a `tofu plan`, by you, does that |
| `cluster` | The local k3d cluster accepts what Flux would apply (`flux diff`, a dry-run that changes nothing) |

Run them alone with `.claude/skills/pre-pr/scripts/gates.sh`. They need the tools of `make tools` (run it again when
`tools.versions` changes), `jq`, the local cluster, and network access to download the schemas. The
`cluster` gate fails when the cluster is down, rather than being skipped.

A dry-run starts no pod: it shows neither a crash nor a pod refused by the Pod Security level. Applying the branch on
the local cluster does, as described in [Local cluster](local-cluster.md#known-gaps).

## In the CI

GitHub Actions (`.github/workflows/ci.yml`) runs the same script on every PR and every push to `main`, for what skips
`/pre-pr`: the commits of Flux, a PR opened from the web. It runs `gates.sh --ci <base>`, a mode refused outside GitHub
Actions. On a PR, it checks the branch merged into its base, since the base of the PR; on a push, the commits since the
one `main` was at before.

- The `cluster` gate does not run: it would need a cluster, and the age key on GitHub. A green check says nothing of
  what the cluster accepts.
- The check warns and blocks nothing: required on `main`, it would refuse the commits of Flux. GitHub emails a failure
  to the account that pushed: for Flux, the account that added its deploy key, under which GitHub records its pushes.
- It comes after the push: a secret it finds is already public, so it is rotated, not only removed.
- Each push is checked on its own: a green check does not mean the red one before it was fixed.
- `manifests` downloads its schemas: if the log shows a network error, run the job again.
- The PRs of Renovate go through it too, and not through `/pre-pr`: a red check on a PR that changes `tools.versions`
  (`tools`, `kubernetes`, `flux`) is the hashes to rewrite ([Automatic updates](updates.md#a-pr-of-the-bot-step-by-step)).

## The reviewers

They live in `.claude/agents/`, each with its model pinned to Opus: a missed leak costs more than the extra tokens. They are
read-only by instruction: the edit tools are denied, but they keep Bash, to read the diff. The routing is a rule on the
paths, so a change to pages alone calls `docs-reviewer` and nothing else. The agents and the skills go to all three:
they are prose, but they set tools and run commands.

The base of the PR is `main`. For a branch cut from an integration branch, name it once, in the setting `gh` reads too:
`git config branch.<branch>.gh-merge-base <base>`.

The hook (`.claude/hooks/pre-pr-gate.sh`) guards against forgetting, not against bypassing: a PR opened from the web is
not seen.
