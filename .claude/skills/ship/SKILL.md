---
name: ship
description: Build a feature from a saved plan with three Opus children in turn (builder, reviewer, burner tester), looping fixes back to the builder, then report. Run as /ship <plan path>.
argument-hint: <plan path>
disable-model-invocation: true
---

# Ship a planned feature

You are the orchestrator. You write no feature code yourself. You start three children with the Agent tool, one after another, read each report, and decide what goes next. Subagents cannot start subagents, so every child is started from this session.

The plan is `$ARGUMENTS`. Read it in full before starting. If it is missing or has no user-facing behaviors to check, stop and ask.

Other sessions edit this checkout at the same time. Children never commit, never stage (`git add`, `git mv`, `git rm`) and never revert files they did not change. Scope review and test to the files the builder reports.

## 1. Builder

Agent with `model: "opus"`, `effort: "high"`. Keep its agent ID for fix rounds. Brief:

- the plan path, and that the plan is the spec; anything it changes or skips goes in the report with the reason
- the project rules: user strings in the target's `Localizable.xcstrings`, unit tests with `xcodebuild -scheme TheseusKit-Package` from `Packages/TheseusKit` (`-derivedDataPath build/test-derived`), then `scripts/install.sh`, which must pass
- log through the target's `log` (`Logger`, subsystem `net.johnsolo.Theseus`) with `privacy: .public` on every interpolation, and log each failure path the feature adds, so the tester can read them
- report: files changed, tests added and their result, install result, plan deviations, and a numbered list of user-facing behaviors to check, each with the steps that show it

## 2. Reviewer

A fresh Agent with `model: "opus"`, `effort: "xhigh"`. Give it the plan path and the builder's file list, not the builder's reasoning. It reviews the uncommitted diff of those files for correctness bugs, plan mismatches, missing failure handling and rule breaks from CLAUDE.md, and edits nothing. Each finding: `file:line`, what fails, the input or state that shows it, severity.

Check each finding against the code. Drop the ones that are wrong and say why in the final report. Send the rest to the builder with SendMessage (to its agent ID), wait for its report, then run a fresh reviewer on the new diff. Stop after 2 fix rounds and ask John how to go on.

## 3. Tester

A fresh Agent with `model: "opus"`, `effort: "high"`. Brief:

- the plan path and the builder's numbered behavior list
- burner account `bench`: install `build/DerivedData/Build/Products/Debug/Theseus.app` with `mcp__burner__install`, quit any running copy there first (`pkill -U "$(id -u)" -x Theseus` through `mcp__burner__run`), note the time with `date "+%Y-%m-%d %H:%M:%S"` and open it
- `bench` has no `claude` CLI and no real conversations; the test project `~/HandoffDemo` has a hand-made transcript; a Trust sheet's Cancel keeps the window usable. Anything that needs a sent turn is reported as not exercised
- for each behavior: drive it, take a `shot`, and judge it against the plan and the mac-assed-mac-app skill (layout, clipping, alignment, dark mode where the feature draws)
- dismiss every dialog and notification before a shot (`mcp__burner__dismiss`)
- after the run, read the logs as text through `mcp__burner__run`, no screenshots of Console:
  `log show --start "<noted time>" --info --debug --style compact --predicate 'subsystem == "net.johnsolo.Theseus" OR process == "Theseus"'`
  and list new files in `~/Library/Logs/DiagnosticReports`
- edit nothing; `release` the account when done
- report per behavior: pass or fail, what was seen, the shot path; then every error and fault in the log with the step that caused it, and anything not exercised

Send failures and log errors that come from the feature to the builder with SendMessage, then test again with a fresh tester, limited to the failed behaviors and the log. Stop after 2 rounds and ask John.

## 4. Report

Write a short reply:

- what was built, and plan deviations
- review rounds: findings fixed, findings dropped and why
- test results per behavior, what was not exercised in the app, log errors left
- tests and install status

Then wrap_up with the actions "Commit" and "Not Now"; the review already ran.
