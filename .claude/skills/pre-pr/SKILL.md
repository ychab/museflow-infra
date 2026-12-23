---
name: pre-pr
description: Runs the local gates (shellcheck, SOPS encryption, secret scan, manifest schemas, dry-run on k3d) and the reviewer subagents the diff calls for, fixes what they find, then opens the PR, and merges it when it is text only. Use before every PR; a hook refuses `gh pr create` from a HEAD it did not validate.
argument-hint: "[issue number]"
---

Take the change from "the manifests are written" to "the PR is open", or merged when it is text only, with the checks no one may forget. You are the
author: you run this inline, keeping the context of the ticket, and the reviewers run apart, without it.

The issue: $ARGUMENTS (if empty, take it from the branch or the conversation).

## The diff and its reviewers

The base of the PR and the reviewers the diff calls for, by `scripts/route.sh`: a rule, not a judgement. Run every
reviewer it lists, and no other.

!`"$(git rev-parse --show-toplevel)/.claude/skills/pre-pr/scripts/route.sh"`

## 1. Commit, then the gates

Commit the change first: the gates check a commit, and the secret scan reads the history the PR will publish. A
conventional message (`feat: …`), its body saying what and why, and the co-author trailer the session gives.

Run `.claude/skills/pre-pr/scripts/gates.sh`. It stops at the first failure and prints the end of its log: fix, commit,
run it again, until `ALL GATES PASSED`. Two failures are not fixed by a new commit:
- `leaks`: the secret is in a commit. Tell the user. If it was never pushed, rewrite that commit; if it was, it is
  rotated first.
- `cluster`: the k3d cluster is down, or the change brings a new namespace or CRD. Never skip the gate: follow what it
  prints, with the user for a push.

## 2. The reviews, in parallel

Run `.claude/skills/pre-pr/scripts/route.sh` again: a fix for a gate may have touched new files, and this list replaces
the one above. Launch every reviewer it lists in **one message**, one Agent call each (`subagent_type` = the reviewer's
name), so that they run at the same time. Each one starts cold, without this conversation: its prompt gives

- the base of the PR and its files, as `route.sh` lists them;
- the issue number, and what the change sets out to do in two sentences: the reviewer checks the files against the
  intent, never takes the intent for the result.

Nothing else: no summary of the diff, no hint of what to look for. Their eyes are fresh only if you don't lend them
yours.

Note each reviewer's tokens and duration from its completion notification, reruns included: the PR reports them, to
weigh what the reviews cost against what they find.

## 3. One report, then the fixes

Merge the reports into one table, the most severe first: reviewer, severity, file and line, finding, and what you do
with it. Then:

- fix every `BLOCKER`, `CRITICAL`, `HIGH` and `WARNING`, and the `MEDIUM` and `LOW` free wins;
- an `INFO` is a choice: apply it when it is cheap and right, otherwise say why not in one line;
- a finding you judge wrong is not fixed: say why, with the rule or the manifest that contradicts it. A reviewer can be
  wrong; the user decides.

Show the user the table. Commit the fixes and run the gates again. Run a reviewer again only after a fix that reshaped
what it reviewed.

## 4. The PR

1. Mark the HEAD as validated: `git rev-parse HEAD > "$(git rev-parse --git-dir)/museflow-infra-pre-pr"`. A commit
   after it needs the gates and this step again: the hook compares the HEAD.
2. Push, then `gh pr create --base <base without origin/>`, in a call of its own. The body:
   - `Closes #N` (or `Part of #N` and where it stands);
   - `## What changes`: the decisions, as a reader of the diff needs them, not a list of files;
   - `## Proof`, when the change is sensitive (`AGENTS.md`, *Who merges*): in plain words, the worst case, the way back
     and what is not tested; then 1 to 3 read-only commands for the user, each with what it shows, the output to expect,
     and its `--context` when it reaches a cluster. Never one that prints a secret: its output is pasted in the session.
     The local cluster follows `main`: say how to apply the branch on it first, then go back to `main`
     (`docs/local-cluster.md`, *Known gaps*), or the commands show the state before the change. A proof that only exists
     in production is run after `make deploy`: say so, and the issue stays open until then (`Part of #N`);
   - `## Checks`: the gates passed, then one table row per reviewer run: reviewer, verdict, findings (fixed), tokens,
     duration; then what changed after the reviews;
   - the attribution line the session gives.

Once the PR is open, a change is a new commit on top, never a force push.

## 5. The merge

`AGENTS.md` (*Who merges*) says who merges. The user: give them the commands of the proof in the session, if there is
one, and stop there. You, for a text-only PR:
1. `gh pr checks --watch` is green; "no checks reported" means not started yet, so run it again.
2. The HEAD is still the one marked as validated, and the PR still text only. Otherwise, back to step 1 of this skill.
3. `gh pr merge --rebase --match-head-commit <sha of the marker>`.

Never a secret nor real user data in a PR, a commit or a report.
