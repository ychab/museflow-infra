#!/usr/bin/env bash
# Prints the base of the PR: `origin/main`, unless the branch names another one, an integration branch, in the setting
# `gh pr create` reads too: `git config branch.<branch>.gh-merge-base <base>`. Set, never guessed from the history: a
# wrong guess hides commits from the secret scan and from the reviewers.
set -euo pipefail

branch=$(git branch --show-current)
[[ -n $branch ]] || { echo "base.sh: detached HEAD, check out the branch of the PR" >&2; exit 1; }

base=origin/$(git config --default main --get "branch.$branch.gh-merge-base")
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || { echo "base.sh: no $base, fetch it first" >&2; exit 1; }
echo "$base"
