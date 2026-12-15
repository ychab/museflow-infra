#!/usr/bin/env bash
# PreToolUse hook on Bash: a PR opens (`gh pr create`, or its alias `gh pr new`) only from a HEAD that /pre-pr
# validated, with nothing left uncommitted. No exemption for a small diff: three lines can expose a Service. Exit
# code 2 blocks the call, its stderr telling the agent why; any other failure would let it through, so every error
# blocks.
#
# Accepted risk: a guard against forgetting, not against bypassing. The marker is a file the agent writes, and a PR
# opened another way (`gh api`, the web) is not seen. Nor are the rarer forms of the command: `gh -R <repo> pr create`,
# `command gh`, one after `then` or `do`, a quoted value with a space in a leading variable. After a `cd` in the same
# command, the HEAD checked is still the one of the session's directory. Quotes are not parsed: a quoted mention that
# starts a line or follows a `(` is blocked by mistake, on the safe side.
set -uo pipefail

block() {
    echo "Blocked: $1" >&2
    exit 2
}

input=$(cat)
# The hook sees every Bash call: leave at once when this one cannot open a PR
[[ $input =~ gh.*pr.*(create|new) ]] || exit 0
trap 'block "the pre-PR gate failed at line $LINENO; fix the hook or run /pre-pr"' ERR

command=$(jq -r '.tool_input.command // empty' <<<"$input")
# A command continued on the next line is one command
command=${command//$'\\\n'/ }

# A command that opens a PR, not a mention of one in an echo, a grep or a commit message. Backticks are not split on:
# in a message or a page they quote the command far more often than they run it
opens_pr=false
while IFS= read -r part; do
    if [[ $part =~ ^[[:space:]]*([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*gh[[:space:]]+pr[[:space:]]+(create|new)([[:space:]]|$) ]]; then
        opens_pr=true
    fi
done < <(sed -E 's/[&|;(]/\n/g' <<<"$command")
[[ $opens_pr == true ]] || exit 0

# Where the command runs: a worktree has its own HEAD
cd "$(jq -r '.cwd // empty' <<<"$input")" || block "its working directory does not exist"

marker="$(git rev-parse --git-dir)/museflow-infra-pre-pr"
head=$(git rev-parse HEAD)
changes=$(git status --porcelain)
[[ -z $changes ]] || block "changes are not committed: commit them, then run /pre-pr"
[[ -f $marker && $(cat "$marker") == "$head" ]] || block "run /pre-pr before opening this PR: it did not validate the\
 HEAD ${head:0:8}. It runs the gates and the reviews, then opens the PR itself."
