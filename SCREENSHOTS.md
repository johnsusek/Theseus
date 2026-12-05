# Screenshots

## Conversation

Diffs render in color, and subagents sit under the session that started them in the sidebar.

![A conversation showing the git diff for a new --round flag and explaining it, beside a sidebar of pinned sessions, sessions and subagents](docs/screenshots/conversation.png)

## Questions

Pick one of Claude's choices in the transcript, or type your own answer in the prompt field.

![A pending question asking whether recipes should default to metric or US units, with Metric, US units and Other choices](docs/screenshots/question.png)

Answered questions stay in the transcript with the answer under each one.

![Three answered questions about a shopping list export, followed by an approved plan](docs/screenshots/answered-questions.png)

## Permission prompts

An edit waiting for approval shows the change it would make, with Allow and Deny.

![A prompt asking to create units.txt with the content Metric, with Deny, Allow and an Allow all edits this session checkbox](docs/screenshots/permission.png)

## Subagents

Subagents get their own rows in the transcript and their own sessions in the sidebar, nested under the session that started them.

![A conversation that ran two background subagents, with their rows expanded and the two subagent sessions nested in the sidebar](docs/screenshots/subagents.png)

## Tasks

Task list updates fold into one row; expand it to see each task Claude added and updated.

![An expanded row listing added tasks, updated tasks, file reads and a search](docs/screenshots/tasks.png)

## Edits

Every file change shows how many lines it added and removed; click the row to see the change.

![A conversation with rows for created, edited, updated and read files, each with added and removed line counts](docs/screenshots/edits.png)

## Shell commands

Commands run in parallel collapse into one row, and a failed command is marked Failed.

![A conversation with rows for parallel commands, a foreground count, a background wait and a failed test run](docs/screenshots/commands.png)

## Plan mode

![A plan for adding a --units metric flag, with bold labels and inline code in a bulleted list](docs/screenshots/plan-mode.png)

## Markdown

![Headings, inline styles, links, nested bullet and numbered lists and a highlighted code block in a reply](docs/screenshots/markdown.png)

## Pasted images

Images pasted into a prompt show as thumbnails above it.

![A prompt with three pasted color swatches, and a second prompt with only an image](docs/screenshots/pasted-images.png)

## Viewer

Files Claude links to open in the Viewer beside the conversation.

![A conversation about a rounding helper, with scaler.py open in the Viewer beside it](docs/screenshots/viewer.png)

## Files

The files sidebar shows the project folder and selects whatever file is open in the Viewer.

![The files sidebar listing the project's folders, with scaler.py selected, beside a conversation](docs/screenshots/files-sidebar.png)

## Terminal

The bottom panel holds terminals that open in the project folder.

![A terminal in the bottom panel showing git status, recent commits and the project's files](docs/screenshots/terminal.png)

## Servers

The Servers menu starts the dev servers in the project's `.claude/launch.json`.

![The Servers menu listing two configurations, site running with open, logs and stop buttons and site-autoport stopped](docs/screenshots/servers-menu.png)

Each running server gets a tab in the bottom panel with its command and output.

![The bottom panel's site tab showing the server's start time, folder, command and request log](docs/screenshots/services.png)

## Projects and sessions

Click the project in the toolbar to switch projects.

![The projects picker open under the toolbar, listing TheseusLab, Theseus, a TheseusLab worktree and three other projects, with a filter field](docs/screenshots/projects-picker.png)

Click the session to switch sessions, even with the sidebar hidden.

![The sessions picker open under the toolbar with the sidebar hidden, listing sessions and nested subagents, with a filter field](docs/screenshots/sessions-picker.png)
