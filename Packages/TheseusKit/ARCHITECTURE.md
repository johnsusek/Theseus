# ClaudeWorkspace architecture

Theseus's model of Claude Code sessions, on top of [ClaudeEngine](https://github.com/johnsusek/ClaudeEngine): reducers that turn the message stream into something to draw, the `@Observable` workspace of projects and sessions, and wrappers for one-shot CLI subcommands and worktrees.

## Reducers

These structs fold the message stream into state a UI can render. Feed each `Message` to `apply(_:)`:

- `Transcript` splits the main thread from each subagent's messages, keyed by `parent_tool_use_id`, and exports Markdown with `markdown()`. It groups the main thread into `turns`: a turn opens on the first init, assistant or user frame after the previous result and closes on its `ResultMessage`, so a finished background task that wakes the session starts a turn with no prompt. `Turn.items` is a turn's main-thread content in order. An item is text, thinking, a tool call (an id into `toolCalls`) or a prompt the CLI took while the turn ran, with its origin. Its id survives a reload: the tool_use id for a tool call, otherwise the message uuid plus the block's index. `toolCalls` pairs every `tool_use` with its `tool_result`, subagents' calls included; `PermissionRequest.toolUseId` links a prompt to its call. `Message.timestamp` is the date on a frame; only `assistant` and `user` frames have one. A `Turn` takes its `startedAt` from its first dated frame. Its `duration` is the result frame's `durationMs`; a turn that ended without a result, as every loaded turn does, gets the span of its dated frames. A `ToolCall` has `startedAt`, `endedAt` and `duration`. `ToolCall.lineDelta` counts the lines an Edit or Write added and removed, from the `structuredPatch` in its output. A created file has no patch, so its content's lines count as added. `changedFiles` lists each file those calls changed, with its lines summed across calls and `isCreated` when the session wrote it new; a failed call adds nothing, and files changed through Bash are missing. `tasks` holds one `ClaudeTask` per agent, background Bash command, monitor or workflow, built from Agent tool calls and the `system/task_*` messages. An agent's `id` is its Agent tool_use id and its `messages` hold the subagent's thread; other tasks use the CLI's task id. `taskId` is what `stopTask` and `taskOutput` take, and `status.isActive` picks the running ones. A task has `startedAt`, `endedAt` and `duration`: an agent starts at the date on its Agent call and ends at the `end_time` in `task_updated` or at its tool result. Task frames have no date, so other tasks use the last dated frame before them.

  `Transcript(contentsOf:)` rebuilds a past session from the CLI's `<session id>.jsonl` and its `subagents/` folder. Each turn opens at a line with `turnPosition`, and `Turn.origin` records whether a person, a task notification, a schedule or another session started it. The files hold no result frames, so loaded turns end as `.ended`, and only agents appear in `tasks`. Lines from rewound branches stay in, in file order, because the `parentUuid` chain also branches at parallel tool calls. A line that fails to decode throws `WorkspaceError.historyLine` with its file and line number.
- `StreamingMessage` holds the reply as the CLI writes it: every text, thinking or tool-use block (a tool use with its partial input JSON) that a stream event has started and no `assistant` frame has delivered. When an `assistant` frame arrives, the blocks in it leave `StreamingMessage`, so a UI that draws `Transcript` and then `StreamingMessage.blocks` shows each block exactly once. It ignores subagents' stream events.
- `TaskList` tracks TaskCreate, TaskUpdate, TaskList and TaskGet. `TaskList(transcript)` rebuilds the list from a loaded transcript, replaying the main thread's and the subagents' calls in date order. These tools only exist in `-p` mode when `options.enableTaskTools` is on.

## Workspace

`Workspace` and its classes are an app model on top of ClaudeEngine: `@Observable`, `@MainActor` classes a SwiftUI app binds to directly.

```swift
let workspace = Workspace(recordsDirectory: URL.applicationSupportDirectory.appending(path: "MyApp"))
try await workspace.reload()

let parent = workspace.projects[0].sessions[0]
let child = try await workspace.start(in: parent.workingDirectory, parent: parent)
try await child.live?.send("Write the tests")
```

- `Workspace` scans `~/.claude/projects` (or `$CLAUDE_CONFIG_DIR/projects`) on `reload()`, reading each transcript's first message line and last 64 KB. `start(in:parent:settings:)` begins a new session, `open(_:)` resumes one, and `rename` and `setArchived` change what the CLI does not store. `close(_:)` ends a session's process. A session that never ran a turn has no transcript on disk, so `close` also drops it from the workspace and from `records.json`; `start` does the same when its process fails to launch.
- `Project` is a working directory with its sessions, in no particular order; the app sorts them. Sessions run in `<project>/.claude/worktrees/<name>` are filed under the project with `worktree` set.
- `Session` is one conversation: title (the app's, then the CLI's custom title, then the last prompt), branch, dates, `parent` and `children`, `isArchived`, `transcript`, and `live` while a process is attached. `Workspace.loadHistory(_:)` fills `transcript` from disk; `open(_:)` calls it before resuming. A subagent is a `Session` too, with `agent` set and the id `agent-<id>`, read from `<session id>/subagents/agent-<id>.jsonl` and its `.meta.json`; it is a child of the session whose Agent call started it, or of the agent that did for a nested one. Its title is the meta's description and its last prompt the Agent call's prompt. `loadHistory` loads its parent and takes `Transcript.agentTranscript(_:)`, the agent's thread as a conversation of its own, which stays current as the parent's transcript changes; the parent's history stays loaded while the agent's is. `isAgentRunning` follows the agent's task in the root session's transcript, else the meta's `finished` flag while a process has that session open. `readOwners()` adds agents that sessions with a process start. Subagents are never unread.
- `LiveSession` owns a `ClaudeSession`, appends its messages to the session's `transcript`, and keeps `streaming` (the reply in flight), `taskList`, `state` and `pendingPermissions`. `model`, `effort`, `permissionMode` and `fastMode` are the values the next request will use, and `setModel`, `setEffort`, `setPermissionMode` and `setFastMode` change them. They are known before the first turn: the `initialize` reply has the permission mode and the fast mode state, and `get_settings` reports the resolved model and the effort under `applied`. Every mode change comes as a `system/status` frame (`Message.Kind.status`), also when an approved plan or an answer that allows edits for the session causes it, so `permissionMode` stays current. It refuses `bypassPermissions` unless the process was launched with `--dangerously-skip-permissions`. `modelInfo` is the `InitializeInfo.Model` in force, with its effort levels and whether it offers fast and auto mode. `contextUsage` is the `get_context_usage` summary, read when the process is up, after each turn's result and after a change of model. `activity` is the CLI's one-line description of its current work, taken from `system/task_summary` frames (`Message.Kind.taskSummary`); it goes back to nil with the turn's result. The CLI writes these summaries only for hosts it picks by `CLAUDE_CODE_ENTRYPOINT`, so `Workspace` launches every session with it set to `claude-desktop`; a `ClaudeSession` launched without it gets none. `open(_:)` seeds `taskList` from the loaded history, so a resumed session shows the tasks it had. When the process exits mid-turn no result frame follows, so `LiveSession` calls `Transcript.endTurn()` and the turn reads `.ended`; it also calls `stopActiveTasks()`, so an agent the process was running reads `.stopped` instead of running for good. A permission prompt waits until `respond(to:with:)` answers it. Sessions started or opened here turn on `replayUserMessages`, so prompts appear in the transcript.

Subsession links, app titles, archived flags and each session's `settings` live in `records.json` in the records directory. `reload()` drops a record whose session has neither a transcript file nor a live process. `SessionSettings` holds the model, effort, permission mode and fast mode picked through `LiveSession`, plus a mode change the CLI made, such as leaving plan mode after an approval. Because `--resume` restores no settings, `start` and `open` pass the model, effort and mode as launch flags every time and turn fast mode on after `initialize`. Session objects keep their identity across reloads, so views and live processes survive a rescan.

## CLI helpers

`ClaudeCLI` runs one-shot `claude` subcommands for configuration that lives outside a session:

- Plugins: `plugins(includeAvailable:)`, `installPlugin`, `updatePlugin`, `uninstallPlugin`, `setPluginEnabled`
- Marketplaces: `marketplaces()`, `addMarketplace`, `removeMarketplace`, `updateMarketplace`
- MCP config: `addMcpServer`, `removeMcpServer`, `loginMcpServer` (OAuth in the browser), `logoutMcpServer`
- Background sessions: `backgroundSessions`, `startBackgroundSession`, `backgroundLogs`, `stopBackgroundSession`, `respawnBackgroundSession`, `removeBackgroundSession`
- Side queries: `query(_:system:schema:as:model:)` asks Haiku (by default) one question through `claude -p` with tools, MCP servers, settings and session saving off, and decodes the `structured_output` the CLI holds to a JSON Schema. Host apps use it for small judgments such as naming topics.

`ClaudeWorktree.list(in:)` and `remove(from:deletingBranch:)` manage the worktrees that `--worktree` creates under `.claude/worktrees/`. Their locks outlive the session process, so `isInUse` checks whether the locking pid is still running.

## Tests

```bash
swift test
```

The suite runs fake CLIs (`Tests/ClaudeWorkspaceTests/Fixtures/fake_claude.py` and `fake_cli.py`) and replays recorded frames, so it needs no network. `CLAUDE_ENGINE_LIVE=1 swift test --filter LiveWorkspaceTests` scans your real `~/.claude/projects` and loads every history without changing anything, printing how long each step took. It also launches the real CLI once and changes its model, effort and permission mode without running a turn. `CLAUDE_ENGINE_LIVE=1 swift test --filter LiveCLITests` reads the real plugin and marketplace catalogs.
