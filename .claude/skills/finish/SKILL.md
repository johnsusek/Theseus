---
name: finish
description: Finish a change in Theseus - tests, review, install, on-screen check, commit of only this conversation's changes, archive. Use on your own, without being asked, as soon as code changes for a request are written and before saying the work is done or offering to commit. Also use when John says commit, review, install, merge, or finish.
---

# Finish a change

Run the steps in order. If John asked for one step only ("commit", "install"), do that step and name any earlier one that has not run. Skip a step already done on the current diff; after `/ship`, start at step 6.

Other sessions edit this checkout at the same time. Never stage before step 6, and never revert, fix or commit changes this conversation did not make.

## 1. Size the change

List the files this conversation changed, subagents' files included, from the conversation and not from `git status`. Then pick the row:

| Change | Tests | Review | Install | On-screen check | Commit |
|---|---|---|---|---|---|
| Docs, skills or notes only | no | no | no | no | ask |
| Bug fix in one file | yes | no | yes | if it shows on screen and is not obvious from the code | at once |
| Larger bug fix, visual or layout tweak | yes | no | yes | if it shows on screen | ask |
| Feature or other change of consequence | yes | yes | yes | if it has UI | ask |

## 2. Tests

From `Packages/TheseusKit`, run the suites that cover the changed code, with the checkout's absolute path for `<repo>`:

`xcodebuild -scheme TheseusKit-Package -destination 'platform=macOS' -derivedDataPath <repo>/build/test-derived test -only-testing:<TestTarget>/<Suite>`

Add tests for new logic that has none. If no suite covers the change, say so in the closing message.

## 3. Review

Start one background Agent that did not build the change, with `model: "opus"` and `effort: "high"`. Give it the request in a sentence, the file list, and which hunks are ours in files other sessions also changed. Leave out your reasoning and conclusions. It reads the diff, fixes the bugs it finds, and reports each fix. It does not stage, commit or install.

Read its fixes, and run step 2 again if it changed code.

## 4. Install

In the main checkout, run `scripts/install.sh`. Never quit or relaunch John's running Theseus. If the build fails in a file another session is editing, say which file and stop there; do not fix it.

In a worktree, do not install. Go to "Worktrees" below after the commit.

## 5. On-screen check

Use the burner account `bench`, never John's own session.

1. Quit the old copy through `mcp__burner__run`, never Bash: `pkill -U "$(id -u)" -x Theseus`.
2. Install `build/DerivedData/Build/Products/Debug/Theseus.app` with `mcp__burner__install`, note the time, and open it.
3. Dismiss dialogs and notifications, drive each new control, and try the edge cases.
4. Read errors since the noted time with `log show` on subsystem `net.johnsolo.Theseus`.
5. Fix what breaks, then repeat from step 2 of this skill for that fix.
6. Keep a full screenshot of the feature to show John, and `release` the account.

`bench` has no `claude` CLI, so report anything that needs a sent turn as not exercised. A Tart VM needs John's yes first.

For a new feature, also add a demo of it to `~/Code/TheseusLab`, which is its own repo with its own commit.

## 6. Commit

Unless step 1 says "at once" or John already said to commit, write the closing message (what changed, what was not exercised) and call `wrap_up` with the actions "Commit" and "Not Now".

To commit only our changes:

1. Run `git diff --cached --name-only`. If another session has staged files, leave them staged and do not commit over them; tell John.
2. Compare `git diff -- <file>` for each of our files with what this conversation changed. `Localizable.xcstrings` is the file most often shared.
3. For a file that is all ours, `git add -- <file>`. For a shared file, write our hunks to a patch in the scratchpad and stage them with `git apply --cached <patch>`. Never `git add -A`, `git add .`, `git commit -a` or `git commit -- <paths>`, which take the whole file.
4. Read `git diff --cached` in full, then commit right away so nothing stays staged.

Say in the message what changed for the user. After a review, add the line `Reviewed by <model> <effort>.` with the reviewer's real model and effort. Keep the Co-Authored-By trailer, and do not mention private notes. Do not push unless John asks.

## 7. Archive

Once all of this conversation's work is committed, and merged if it was in a worktree, call `wrap_up` with the actions "Archive" and "Not Now". On "Archive", call `archive_session` with `self`. Never archive without that yes.

## Worktrees

A conversation started in a worktree cannot run git on the main checkout. After the commit there:

1. `git rebase main`, then run step 2 again.
2. Give John this in a `bash` block: `git -C /Users/john/Code/Theseus merge --ff-only <branch>`.
3. Once John has run it, run `/Users/john/Code/Theseus/scripts/install.sh`, then do step 5 if the change has UI.
