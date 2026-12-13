---
name: auto-commit
description: Commit the working-tree changes of this repo automatically with a clear message. Use right after finishing any code, script or docs change in this repo (no need to ask first), and whenever the user says commit, /auto-commit, คอมมิต or "commit ให้หน่อย". Never pushes.
---

# Auto commit (MiniServe)

The user has asked that finished work in this repo be committed without asking each time.
Commit on the current branch (this repo works on `main`). Never push, never amend, never rebase, never force.

## Steps

1. `git status --short` and `git diff --stat`. If nothing changed, say so in one line and stop.
2. Skip the commit and tell the user why when:
   - a merge/rebase is in progress, or there are conflict markers;
   - tests you ran for this change failed (commit only work that passed, or say plainly it is untested, e.g. Swift could not compile).
3. Never stage secrets or generated output: `.env*`, `*.p12`, `*.pfx`, `*.pem`, `*.key`, credentials/token files, `.claude/settings.local.json`, `app/mac/MiniServe-Latest.*`, `app/mac/MiniServe Launcher.app`, `app/*/source/build/`, `patch/` (except `patch/README.md`), `state/`, `site-data/`, `backups/`. If one of these shows as changed, leave it out and mention it.
4. Stage files by name (`git add <paths>`), not `git add -A`, so nothing unrelated slips in. Include untracked files only if they belong to the change.
5. Message:
   - Subject ≤ 72 chars, imperative, says what changed (not "update"), e.g. `Split dist into install/ and patch/ folders`.
   - Blank line, then 1–5 bullet lines on why/what, Thai or English to match the user.
   - End with the attribution trailer from the current session instructions (e.g. `Co-Authored-By: ...`).
   - Pass it with a heredoc: `git commit -F - <<'EOF' ... EOF`.
6. Show the result: `git log --oneline -1` and report the hash + subject in one line. If a hook rejects the commit, show its output, fix the cause if it is clearly ours, and create a new commit (do not use `--no-verify`).

## Scope

- One logical change per commit; if the tree mixes unrelated work, split into several commits.
- Do not commit work the user said not to commit or still wants to review.
- Pushing stays manual: only push when the user asks in that moment.
