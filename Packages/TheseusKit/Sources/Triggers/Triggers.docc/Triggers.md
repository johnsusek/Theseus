# ``Triggers``

Trigger files and schedules, shared by the app and the agent.

## Overview

A trigger is a Markdown file in a project's `.claude/triggers` folder. Its frontmatter names the event that starts a run and how the run goes, and its body is the prompt. Theseus approves each file by its hash, and the agent runs approved triggers and logs each run.

- ``TriggerFile`` parses a trigger file and hashes it with the gate files it names.
- ``Schedule`` and ``Cron`` work out when a scheduled trigger is due, including times missed while the Mac slept.
- ``TriggerStore`` reads and writes the registry, the run logs and the run requests Theseus and the agent share.
- ``TriggerState`` says where a file stands against the registry.

## Topics

### Trigger Files

- ``TriggerFile``
- ``TriggerState``

### Schedules

- ``Schedule``
- ``Cron``

### Approvals and Runs

- ``TriggerStore``
- ``TriggerRegistry``
- ``TriggerRequest``
- ``TriggerRun``
