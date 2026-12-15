#!/usr/bin/env bash
# Prints the remote branch the current one was cut from, the base of its PR: of `origin/main` and the integration
# branches (`origin/feat/*`), the one with the fewest commits up to HEAD. `origin/main` comes first, so it wins a tie.
set -euo pipefail

branch=$(git branch --show-current)
[[ -n $branch ]] || { echo "base.sh: detached HEAD, check out the branch of the PR" >&2; exit 1; }
git rev-parse --verify --quiet origin/main >/dev/null || { echo "base.sh: no origin/main, fetch it first" >&2; exit 1; }

best=origin/main
best_count=$(git rev-list --count "$best..HEAD")
refs=$(git for-each-ref --format='%(refname:short)' 'refs/remotes/origin/feat/*')
for ref in $refs; do
    # The branch itself once pushed, or one that already contains HEAD, is not what it was cut from
    [[ $ref == "origin/$branch" ]] && continue
    git merge-base --is-ancestor HEAD "$ref" && continue
    count=$(git rev-list --count "$ref..HEAD")
    if [[ $count -lt $best_count ]]; then
        best=$ref
        best_count=$count
    fi
done

echo "$best"
