# ``ClaudeWorkspace``

Track Claude Code projects and sessions, and fold the CLI's messages into state a UI can draw.

## Overview

ClaudeWorkspace sits on top of ClaudeEngine. Its reducers fold each `Message` into transcripts, tasks and the reply in flight, and its `@Observable`, `@MainActor` classes give a SwiftUI app every project and session the CLI has on disk, with a live process attached when one runs.

- ``Workspace`` scans `~/.claude/projects` on `reload()`, starts and resumes sessions, and keeps what the CLI does not store in `records.json`.
- ``Project`` is a working directory with its sessions, worktree sessions included.
- ``Session`` is one conversation, a subagent included, whether or not a process is attached.
- ``LiveSession`` owns the `ClaudeSession` of a running process and keeps its settings, permission prompts and streaming reply.
- ``Transcript`` splits the message stream into turns, tool calls and tasks, and rebuilds a past session from its JSONL file.
- ``StreamingMessage`` holds the blocks a stream has started that no `assistant` frame has delivered.
- ``TaskList`` tracks the TaskCreate, TaskUpdate, TaskList and TaskGet calls.
- ``ModSurface`` draws the panes CLI mods open, over the `ui_*` control requests.

## Topics

### Workspace

- ``Workspace``
- ``Project``
- ``SessionFolder``
- ``Session``
- ``LiveSession``
- ``SessionSettings``
- ``SessionStateStore``
- ``WorkspaceError``

### Session Details

- ``SessionOwner``
- ``SessionAgent``
- ``BackgroundShell``
- ``DesktopMarks``
- ``NextStep``
- ``TurnTail``
- ``ModelFallback``

### Custom Models

- ``CustomModelRef``
- ``CustomModelSource``
- ``CustomModelLaunch``

### Transcripts

- ``Transcript``
- ``Turn``
- ``TurnItem``
- ``ToolCall``
- ``LineDelta``
- ``Handback``
- ``ClaudeTask``
- ``TranscriptHistoryReader``
- ``patchLines(_:)``

### Streaming and Tasks

- ``StreamingMessage``
- ``TaskList``
- ``TaskItem``

### Prompt Text

- ``PromptKind``
- ``TaskNotice``
- ``ShellRun``
- ``EnglishMarkers``

### Tools

- ``ToolKind``
- ``ToolName``

### Mods

- ``ModSurface``
- ``ModPane``
- ``ModViewport``
- ``ModDrawing``
- ``ModNode``

### CLI Files and Git

- ``ClaudePaths``
- ``ClaudeJSONFile``
- ``WorkspaceTrust``
- ``ProjectFolders``
- ``FolderlessProjects``
- ``ProjectDeletionError``
- ``ClaudeWorktree``
- ``git(_:in:limit:)``
- ``frontmatter(of:)``
