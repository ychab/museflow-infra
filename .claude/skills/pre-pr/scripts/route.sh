#!/usr/bin/env bash
# Prints the base of the PR, then, for each reviewer the change needs, the changed files it reads. The routing is a
# rule, not a judgement: the same diff always calls the same reviewers. A deleted file counts: removing a
# NetworkPolicy or a `securityContext` patch is a change to review.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

base=$(.claude/scripts/base.sh)
# Committed since the base, then what is not committed yet. Captured first: a failed git stops the routing
files=$(
    git diff --name-only --no-renames "$base"...HEAD
    git diff --name-only --no-renames HEAD
    git ls-files --others --exclude-standard
)

docs="" rest=""
while IFS= read -r file; do
    case $file in
        "") ;;
        docs/* | *.md) docs+=" $file" ;;
        *) rest+=" $file" ;;
    esac
done < <(sort -u <<<"$files")

echo "base: $base"
if [[ -n $docs ]]; then
    echo "docs-reviewer:$docs"
fi
if [[ -n $rest ]]; then
    echo "manifest-reviewer:$rest"
    echo "security-reviewer:$rest"
fi
