import ClaudeEngine
import Foundation

/// The lines a file tool added and removed.
public struct LineDelta: Sendable, Hashable {
  /// The count of `+` lines.
  public let added: Int
  /// The count of `-` lines.
  public let removed: Int

  /// Counts the `+` and `-` lines of `patchLines(output)`. Nil for output with no patch.
  init?(output: JSONValue?) {
    guard let lines = patchLines(output) else { return nil }

    self.init(lines: lines)
  }

  init(lines: [String]) {
    var added = 0
    var removed = 0

    for line in lines {
      if line.hasPrefix("+") { added += 1 }
      if line.hasPrefix("-") { removed += 1 }
    }

    self.added = added
    self.removed = removed
  }
}

/// An Edit or Write tool output's patch with its hunk headers. Nil for output with no patch.
public func patchLines(_ output: JSONValue?) -> [String]? {
  guard let hunks = output?["structuredPatch"]?.array else { return nil }

  if hunks.isEmpty, output?["type"]?.string == "create", let content = output?["content"]?.string { return createdFileLines(content) }

  return hunks.flatMap { hunk in
    let lines = hunk["lines"]?.array?.compactMap(\.string) ?? []
    guard let oldStart = hunk["oldStart"]?.int, let oldLines = hunk["oldLines"]?.int, let newStart = hunk["newStart"]?.int, let newLines = hunk["newLines"]?.int else { return lines }

    return ["@@ -\(oldStart),\(oldLines) +\(newStart),\(newLines) @@"] + lines
  }
}

/// A new file's content as added diff lines. Split at LF bytes so CRLF also ends a line.
func createdFileLines(_ content: String) -> [String] {
  var lines = content.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { "+" + String(decoding: $0, as: UTF8.self) }

  if lines.last == "+" { lines.removeLast() }

  return lines
}

/// A tool_use block paired with its tool_result.
public struct ToolCall: Sendable, Identifiable {
  /// Where a call stands: waiting on its result, or done with a result that is or is not an error.
  public enum Status: String, Sendable {
    case running, completed, failed
  }

  /// The tool_use id.
  public let id: String
  /// The tool's name as the model called it.
  public let name: String
  public let input: JSONValue
  /// The kind made from `name` and `input`.
  public let kind: ToolKind
  /// The Agent tool_use id when a subagent made this call.
  public let parentToolUseId: String?
  /// The tool_result's content; nil until it arrives.
  public internal(set) var result: [ContentBlock]?
  /// Whether the tool_result is an error.
  public internal(set) var isError = false
  /// The tool's structured output (`tool_use_result`), when it sends one.
  public internal(set) var output: JSONValue?
  /// Lines added and removed, once an Edit or Write has succeeded.
  public internal(set) var lineDelta: LineDelta?
  /// The date on the frame that made the call.
  public internal(set) var startedAt: Date?
  /// The date on the frame that carried the result.
  public internal(set) var endedAt: Date?
  /// What the CLI says kept the call from running to its end: `user-rejected`, `permission-rule`, `automode-blocked`,
  /// `automode-unavailable`, `automode-parsing-error`, `interrupted` or `cancelled`. Nil for a call that ran.
  public internal(set) var nonExecution: String?
  /// The `_meta` the call's MCP tool returned with its result.
  public internal(set) var meta: JSONValue?

  /// Running until a result arrives, then failed or completed by `isError`.
  public var status: Status { result == nil ? .running : isError ? .failed : .completed }
  /// The time from `startedAt` to `endedAt`; nil while either is missing.
  public var duration: Duration? { Duration(from: startedAt, to: endedAt) }

  init(id: String, name: String, input: JSONValue, parentToolUseId: String?, startedAt: Date?) {
    self.id = id
    self.name = name
    self.input = input
    kind = ToolKind(name: name, input: input)
    self.parentToolUseId = parentToolUseId
    self.startedAt = startedAt
  }
}

extension ToolCall {
  /// Why a call did not run to its end.
  public enum Halt: Sendable {
    /// Refused before it ran: by the user, a rule, a hook or the auto mode classifier.
    case denied
    /// Interrupted, or cancelled before it ran.
    case stopped
  }

  /// Why a failed call did not run to its end. Nil for a call that ran and failed.
  public var halt: Halt? {
    guard isError, let nonExecution else { return nil }

    // A call the user stopped while it ran is recorded as `user-rejected`, like a refusal at the prompt.
    if nonExecution == "interrupted" || nonExecution == "cancelled" || (nonExecution == "user-rejected" && EnglishMarkers.isStopWhileRunning(result?.text ?? "")) { return .stopped }

    return .denied
  }
}

/// A subagent's final report, handed back as a prompt whose `origin` says `handback`.
public struct Handback: Sendable, Hashable {
  /// The agent's task id, which `ClaudeTask.taskId` holds.
  public let agentId: String
  /// The report as the agent wrote it, without the CLI's framing. Empty in transcripts of CLIs that kept no report apart, 2.1.295 and earlier.
  public let report: String

  init?(origin: JSONValue?) {
    guard origin?["handback"]?.bool == true, let agentId = origin?["senderTaskId"]?.string else { return nil }

    self.agentId = agentId
    report = origin?["handbackReportText"]?.string ?? ""
  }
}

/// One piece of a turn's main-thread content.
public struct TurnItem: Sendable, Hashable, Identifiable {
  /// What an item holds.
  public enum Content: Sendable, Hashable {
    /// A text block as the model wrote it, which can be empty or only whitespace.
    case text(String)
    /// A thinking block. The text is empty when the CLI kept only its signature.
    case thinking(String)
    /// An id into `Transcript.toolCalls`.
    case toolCall(String)
    /// A prompt the CLI took while the turn was running, where it came from when the CLI says (`human`, `task_notification` and others),
    /// the report it hands back when a subagent sent it, and what its text is.
    case prompt([ContentBlock], origin: String?, handback: Handback? = nil, kind: PromptKind)
    /// `system/compact_boundary`: the CLI summarized the conversation before this point. `trigger` is `manual` or `auto`.
    case compaction(trigger: String?)
    /// A line the CLI wrote for the user, not the model: its `system` subtype or record type, one of `Transcript.noticeTypes`, and the whole line.
    case notice(String, line: JSONValue)
  }

  /// The tool_use id for a tool call; otherwise the message's uuid and the block's index, which a reload from disk keeps.
  public let id: String
  /// The uuid of the message the item came from, or its place in `Transcript.messages` for a message without one.
  public let messageId: String
  /// What the item holds.
  public let content: Content
}

/// The main-thread frames from a turn's start through its result.
/// A turn opens on the first init, assistant or user frame after the previous result.
public struct Turn: Sendable, Identifiable {
  /// Where a turn stands.
  public enum Status: String, Sendable {
    /// `ended` is a turn closed without a result frame, as every turn loaded from history is, or one the host interrupted, whose
    /// error result reports the stop rather than a failure.
    case running, completed, failed, ended
  }

  public let id: Int
  /// The prompt that opened the turn. Live sessions have it only with `replayUserMessages`,
  /// and not for turns a finished background task started.
  public internal(set) var prompt: [ContentBlock]?
  /// What the prompt's text holds; nil for a turn without one.
  public internal(set) var promptKind: PromptKind?
  /// The uuid the prompt is saved under in the transcript.
  public internal(set) var promptId: String?
  /// Where the prompt came from when the CLI records it: `human`, `task_notification`, `scheduled`, `peer` and others.
  public internal(set) var origin: String?
  /// The report the prompt hands back when a subagent sent it.
  public internal(set) var handback: Handback?
  /// The permission mode the turn started in: the one the init or last status frame reported, or the one a saved prompt records.
  public internal(set) var permissionMode: PermissionMode?
  /// Indices into `Transcript.messages`.
  public internal(set) var messageRange: Range<Int>
  /// Main-thread tool calls in order, as ids into `Transcript.toolCalls`.
  public internal(set) var toolCallIds: [String] = []
  /// What Claude wrote and did on the main thread, in order: one item per assistant content block.
  public internal(set) var items: [TurnItem] = []
  /// The result frame that closed the turn; nil while it runs and for a turn that ended without one.
  public internal(set) var result: ResultMessage?
  /// The date on the turn's first dated frame, which is the prompt when the session replays user messages.
  public internal(set) var startedAt: Date?
  var lastFrameAt: Date?
  /// The `system/turn_duration` line the CLI writes when a turn stops.
  var loggedDuration: Duration?
  var isEnded = false
  var isInterrupted = false

  /// Running until a result arrives, then completed or failed by the result, or ended when no result came or the host interrupted it.
  public var status: Status {
    if isInterrupted, result?.isError != false { return .ended }

    return result.map { $0.isError ? .failed : .completed } ?? (isEnded ? .ended : .running)
  }

  /// How long the turn took: the result frame's `durationMs`, else the CLI's `turn_duration` line, else the span of its dated frames
  /// for a turn that ended without either. Nil while the turn runs.
  public var duration: Duration? {
    if let result { return .milliseconds(result.durationMs) }

    if let loggedDuration { return loggedDuration }

    return isEnded ? Duration(from: startedAt, to: lastFrameAt) : nil
  }
}

extension Duration {
  /// The time between two dates, to the millisecond. Nil when either is missing.
  init?(from start: Date?, to end: Date?) {
    guard let start, let end else { return nil }

    self = .milliseconds(Int64((end.timeIntervalSince(start) * 1000).rounded()))
  }
}

/// Splits the message stream into the main thread and one thread per subagent,
/// groups the main thread into turns, pairs every tool call with its result and tracks tasks.
/// Stream events are skipped; feed them to a renderer directly.
public struct Transcript: Sendable {
  /// The `system` subtypes and record types that become `TurnItem.Content.notice`: a failed API request the CLI retried, a note such as
  /// an idle compaction, what a local slash command printed, a pull request the session opened, a switch to another model, the CLI's
  /// own notifications, and transcript writes a full disk lost.
  public static let noticeTypes = modelFallbackTypes.union(["api_error", "informational", "local_command", "pr-link", "notification", "session_writes_lost", "model_refusal_no_fallback"])
  /// The notices of a switch the CLI made to another model on its own.
  public static let modelFallbackTypes: Set = ["model_fallback", "model_consent_fallback", "model_refusal_fallback"]

  /// The main thread's messages in the order they came, without stream events.
  public private(set) var messages: [Message] = []
  /// The main thread's turns, oldest first.
  public private(set) var turns: [Turn] = []
  /// Every tool call in the session, subagents' included.
  public private(set) var toolCalls: [ToolCall] = []
  /// Agents, background Bash commands, monitors and workflows.
  public internal(set) var tasks: [ClaudeTask] = []
  private var toolCallIndex: [String: Int] = [:]
  /// The permission mode in force, which the next turn starts in.
  private var permissionMode: PermissionMode?
  /// The date on the newest dated frame of any thread, which stands in for frames that carry none.
  var latestDate: Date?
  /// For each prompt shown that was sent more than once from the same point, by its uuid: the uuids of every version in the order
  /// they were sent. The versions not shown stay in the transcript file with the turns that followed them.
  var promptVersions: [String: [String]] = [:]
  /// The versions the next prompt is one more of: set when the conversation was taken back to send a prompt again.
  var replacedPrompts: [String]?
  /// The uuid of the first prompt shown that is not on the transcript file's newest branch, when an earlier version of a prompt shows.
  var earlierVersionPrompt: String?
  private var turnIsOpen: Bool { turns.last.map { $0.result == nil && !$0.isEnded } ?? false }

  /// Makes an empty transcript.
  public init() {}

  /// The tool call with this tool_use id.
  public func toolCall(_ id: String) -> ToolCall? { toolCallIndex[id].map { toolCalls[$0] } }

  /// The task with this `ClaudeTask.id`.
  public func task(_ id: String) -> ClaudeTask? { tasks.first { $0.id == id } }

  /// Closes the open turn without a result, as a process that exits mid-turn leaves it. Its status becomes `ended`.
  public mutating func endTurn() {
    if turnIsOpen { turns[turns.count - 1].isEnded = true }
  }

  /// Marks the open turn as stopped by the host, so the error result the CLI sends for an interrupt does not fail it.
  public mutating func interruptTurn() {
    if turnIsOpen { turns[turns.count - 1].isInterrupted = true }
  }

  /// Marks every task still active as stopped. Nothing runs once the process has exited, and no frame will say so.
  public mutating func stopActiveTasks() {
    for index in tasks.indices where tasks[index].status.isActive {
      tasks[index].status = .stopped
      tasks[index].settleEnd(at: tasks[index].messages.last?.timestamp ?? latestDate)
      tasks[index].revision = UUID()
    }
  }

  /// Returns what a user message's text holds, which a prompt it adds keeps; nil for any other message.
  @discardableResult
  public mutating func apply(_ message: Message) -> PromptKind? {
    if case .streamEvent = message.kind { return nil }

    let parent = message.parentToolUseId
    var read: PromptKind?
    latestDate = message.timestamp ?? latestDate

    // A saved prompt records the mode it was sent in; a live session reports it at launch and after every change.
    switch message.kind {
    case .systemInit(let info): permissionMode = info.permissionMode
    case .status(let status): permissionMode = status.permissionMode ?? permissionMode
    case .user where parent == nil: permissionMode = message.permissionMode ?? permissionMode
    default: break
    }

    if let parent, let index = tasks.firstIndex(where: { $0.id == parent }) {
      tasks[index].messages.append(message)
      tasks[index].revision = UUID()
    } else if parent == nil {
      // A subagent's message whose Agent call is unknown stays out, so it can't open a turn in the main thread.
      switch message.kind {
      case .systemInit, .assistant, .user:
        if !turnIsOpen { turns.append(Turn(id: turns.count, permissionMode: permissionMode, messageRange: messages.count..<messages.count)) }
      default:
        break
      }

      messages.append(message)

      if turnIsOpen {
        turns[turns.count - 1].messageRange = turns[turns.count - 1].messageRange.lowerBound..<messages.count
        turns[turns.count - 1].startedAt = turns[turns.count - 1].startedAt ?? message.timestamp
        turns[turns.count - 1].lastFrameAt = message.timestamp ?? turns[turns.count - 1].lastFrameAt
      }
    }

    // A frame without a uuid is named by its place in `messages`, which only ever grows.
    let itemPrefix = message.uuid ?? "message-\(messages.count - 1)"

    switch message.kind {
    case .assistant(let assistant):
      if parent == nil, turnIsOpen {
        for (index, block) in assistant.message.content.enumerated() {
          let blockId = "\(itemPrefix)#\(index)"

          switch block {
          case .text(let text): turns[turns.count - 1].items.append(TurnItem(id: blockId, messageId: itemPrefix, content: .text(text)))
          case .thinking(let text, _): turns[turns.count - 1].items.append(TurnItem(id: blockId, messageId: itemPrefix, content: .thinking(text)))
          case .redactedThinking: turns[turns.count - 1].items.append(TurnItem(id: blockId, messageId: itemPrefix, content: .thinking("")))
          case .toolUse(let id, _, _): turns[turns.count - 1].items.append(TurnItem(id: id, messageId: itemPrefix, content: .toolCall(id)))
          default: break
          }
        }
      }

      for case .toolUse(let id, let name, let input) in assistant.message.content {
        toolCallIndex[id] = toolCalls.count
        let call = ToolCall(id: id, name: name, input: input, parentToolUseId: parent, startedAt: message.timestamp)
        toolCalls.append(call)

        if parent == nil, turnIsOpen { turns[turns.count - 1].toolCallIds.append(id) }

        guard call.kind == .agent else { continue }
        tasks.append(ClaudeTask(id: id, toolUseId: id, parentId: parent, kind: .agent, description: input["description"]?.string ?? "", prompt: input["prompt"]?.string, subagentType: input["subagent_type"]?.string, startedAt: message.timestamp))
      }
    case .user(let user):
      let text = user.content.text
      let kind = PromptKind(text)
      read = kind

      if parent == nil, message.isReplay, turnIsOpen {
        let handback = Handback(origin: message.origin)

        if turns[turns.count - 1].prompt == nil, turns[turns.count - 1].items.isEmpty {
          turns[turns.count - 1].prompt = user.content
          turns[turns.count - 1].promptKind = kind
          turns[turns.count - 1].promptId = message.uuid
          turns[turns.count - 1].origin = message.turnOrigin
          turns[turns.count - 1].handback = handback

          if let replacedPrompts, let uuid = message.uuid {
            promptVersions[uuid] = replacedPrompts + [uuid]
            self.replacedPrompts = nil
          }
        } else if !text.isEmpty || user.content.contains(where: { if case .image = $0 { true } else { false } }) {
          turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", messageId: itemPrefix, content: .prompt(user.content, origin: message.turnOrigin, handback: handback, kind: kind)))
        }
      }

      // Stopping a turn at a permission prompt records the call as a refusal, then adds the interruption line right after it.
      if parent == nil, EnglishMarkers.isInterruption(text), messages.count > 1, case .user(let previous) = messages[messages.count - 2].kind {
        for case .toolResult(let toolUseId, _, true) in previous.content {
          guard let index = toolCallIndex[toolUseId], toolCalls[index].nonExecution == "user-rejected" else { continue }

          toolCalls[index].nonExecution = "interrupted"
        }
      }

      for case .toolResult(let toolUseId, let content, let isError) in user.content {
        if let index = toolCallIndex[toolUseId] {
          toolCalls[index].result = content
          toolCalls[index].isError = isError
          toolCalls[index].output = user.toolUseResult
          toolCalls[index].lineDelta = isError ? nil : LineDelta(output: user.toolUseResult)
          toolCalls[index].endedAt = message.timestamp
          toolCalls[index].nonExecution = user.nonExecution[toolUseId]
          toolCalls[index].meta = user.toolMeta
        }

        // SendMessage to a stopped agent, as after a restart, runs it again under its old Agent call.
        if !isError, let resumed = user.toolUseResult?["resumedAgentId"]?.string, let index = tasks.firstIndex(where: { $0.taskId == resumed }) {
          tasks[index].status = .running
          tasks[index].endedAt = nil
          tasks[index].revision = UUID()
          continue
        }

        guard let index = tasks.firstIndex(where: { $0.id == toolUseId }) else { continue }
        let result = user.toolUseResult
        tasks[index].taskId = result?["agentId"]?.string ?? tasks[index].taskId

        if isError {
          tasks[index].status = .failed
          tasks[index].summary = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if result?["status"]?.string == "async_launched" {
          tasks[index].isBackground = true
        } else {
          tasks[index].status = .completed
          // The result's own content holds the report without the hand-back framing; a host harness adds a block of tool names.
          let blocks = (result?["content"]?.array ?? []).compactMap { $0["text"]?.string }.filter { !$0.hasPrefix("<tools-used-before-summary>") }
          tasks[index].summary = blocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        tasks[index].settleEnd(at: latestDate)
        tasks[index].revision = UUID()
      }
    case .result(let result):
      if parent == nil, turnIsOpen { turns[turns.count - 1].result = result }
    case .system(let subtype):
      let fields = message.fields ?? .null

      if subtype == "compact_boundary", parent == nil, turnIsOpen {
        let trigger = (fields["compact_metadata"] ?? fields["compactMetadata"])?["trigger"]?.string
        turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", messageId: itemPrefix, content: .compaction(trigger: trigger)))
      }

      if subtype == "turn_duration", parent == nil, !turns.isEmpty, let milliseconds = fields["durationMs"]?.int { turns[turns.count - 1].loggedDuration = .milliseconds(milliseconds) }

      // A notice between turns, such as one the CLI writes as it exits, stays with the turn before it.
      if Self.noticeTypes.contains(subtype), parent == nil, !turns.isEmpty { turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", messageId: itemPrefix, content: .notice(subtype, line: fields))) }

      applyTaskFrame(subtype, fields)
    case .unknown(let type):
      if Self.noticeTypes.contains(type), parent == nil, !turns.isEmpty { turns[turns.count - 1].items.append(TurnItem(id: "\(itemPrefix)#0", messageId: itemPrefix, content: .notice(type, line: message.fields ?? .null))) }
    default:
      break
    }

    return read
  }
}

extension Transcript {
  /// Where forks of a finished turn end, as message uuids the CLI's `--resume-session-at` takes: `before`, the last message ahead of
  /// the turn's prompt, for sending the prompt again edited; `after`, the turn's last message, for going on from its reply.
  /// Only main-thread prompts and replies count, because result frames and subagents' messages are not in the session's chain.
  public func forkPoints(of turnId: Int) -> (before: String?, after: String?) {
    guard let turn = turns.first(where: { $0.id == turnId }), turn.status != .running else { return (nil, nil) }

    let chain = { (message: Message) -> String? in
      guard message.parentToolUseId == nil else { return nil }

      switch message.kind {
      case .user, .assistant: return message.uuid
      default: return nil
      }
    }

    return (messages[..<turn.messageRange.lowerBound].reversed().lazy.compactMap(chain).first, messages[turn.messageRange].reversed().lazy.compactMap(chain).first)
  }

  /// The versions of a turn's prompt, for one sent more than once from the same point: every version's uuid in the order they were
  /// sent, and the place of the turn's own among them.
  public func versions(of turnId: Int) -> (ids: [String], index: Int)? {
    guard let promptId = turns.first(where: { $0.id == turnId })?.promptId, let ids = promptVersions[promptId], let index = ids.firstIndex(of: promptId) else { return nil }

    return (ids, index)
  }

  /// The first turn that is not on the transcript file's newest branch, when an earlier version of a prompt shows. The CLI resumes a
  /// session only on its newest branch, so the conversation can neither go on after this turn nor fork from it; its prompt, and any
  /// before it, can still be sent again.
  public var earlierVersionTurn: Int? { earlierVersionPrompt.flatMap { promptId in turns.first { $0.promptId == promptId }?.id } }

  /// The conversation as it read before the turn `turnId`, which a prompt being edited shows until it is sent.
  public func ending(beforeTurn turnId: Int) -> Transcript {
    guard let index = turns.firstIndex(where: { $0.id == turnId }) else { return self }

    var earlier = self
    earlier.messages = Array(messages[..<turns[index].messageRange.lowerBound])
    earlier.turns = Array(turns[..<index])
    return earlier
  }
}
