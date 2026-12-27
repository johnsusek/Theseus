import ClaudeEngine
import Foundation

/// A running `claude` process for a session. Messages go to the session's `transcript`; the rest is state a UI can bind to.
@MainActor @Observable
public final class LiveSession {
  /// The engine session that runs the process.
  public let engine: ClaudeSession
  /// The session whose transcript this process feeds.
  @ObservationIgnored public private(set) weak var session: Session?
  /// The engine's state, as its last event reported it.
  public private(set) var state = SessionState.idle
  /// The task list, seeded from the loaded history and updated by every message.
  public private(set) var taskList = TaskList()
  /// The reply being written. Its blocks follow the session's `transcript` with no overlap.
  private var streamingRevision = 0
  /// The current stream without observing deltas, for callers with a separate stream display.
  @ObservationIgnored public private(set) var streamingSnapshot = StreamingMessage()
  /// The reply being written, observed with every delta.
  public var streaming: StreamingMessage {
    _ = streamingRevision
    return streamingSnapshot
  }
  /// The `turnOrigin` the CLI records for each prompt sent with an initiator, by uuid. The live echo leaves it out.
  @ObservationIgnored private var initiatedOrigins: [String: String] = [:]
  /// The prompts sent without an initiator that the CLI has not echoed yet.
  @ObservationIgnored private var ownPrompts: Set<String> = []
  /// The `initialize` reply; nil until it arrives.
  public private(set) var initializeInfo: InitializeInfo?
  /// The CLI's own line on what it is doing now, from `system/task_summary`. Nil between turns, and for a host the CLI sends no summaries.
  public private(set) var activity: String?
  /// The CLI's guess at the next prompt, from `prompt_suggestion`. Nil from the start of the next turn.
  public private(set) var promptSuggestion: String?
  /// What the process has in force. The model is the one the next request will use as the CLI resolves it, such as
  /// `claude-opus-5-5`, and the effort is nil for a model without effort levels. The permission mode follows the CLI, which changes
  /// it itself when a plan is approved or an answer allows edits for the session. Fast mode asks for fast output, which the CLI
  /// honors when the model and the account allow.
  public private(set) var applied = SessionSettings()
  /// How full the context window is. Read once the process is up, after every turn's result and after a change of model, which changes the window.
  public private(set) var contextUsage: ContextUsage?
  /// Slash commands and skills, from `initialize` and then every `commands_changed`.
  public private(set) var commands: [SlashCommand] = []
  /// Permission prompts waiting on `respond`, oldest first.
  public private(set) var pendingPermissions: [PermissionRequest] = []
  /// Protocol errors and requests the engine could not serve.
  public private(set) var issues: [String] = []
  /// How the process ended; nil while it runs.
  public private(set) var exit: ProcessExit?
  /// Set once `close` has closed the process's input; the process may still be finishing a turn or a background task.
  @ObservationIgnored public private(set) var isClosing = false
  /// When the process last went idle, or started.
  @ObservationIgnored public private(set) var idleSince = Date.now
  /// The panes mods open in this session. Made with the process, because the CLI sends the first roster before `initialize` returns.
  public let mods: ModSurface

  /// Whether the process has not exited.
  public var isRunning: Bool { exit == nil }

  /// The entry of `initializeInfo.models` in force: the one picked through `setModel` when it resolves to the applied model, else the first that does.
  public var modelInfo: InitializeInfo.Model? { initializeInfo?.models.model(applied: applied.model, preferredValue: session?.settings.model) }

  @ObservationIgnored private var answers: [String: CheckedContinuation<PermissionDecision, Never>] = [:]
  @ObservationIgnored private var attemptedStart = false
  @ObservationIgnored private var eventLoop: Task<Void, Never>?
  /// Changes the session's settings in the workspace's records, which the next launch of this conversation starts with.
  @ObservationIgnored private let saveSettings: @MainActor (Session, (inout SessionSettings) -> Void) throws -> Void
  /// Writes the session's turn end to the workspace's records.
  @ObservationIgnored private let saveTurnEnd: @MainActor (Session) throws -> Void
  @ObservationIgnored var onExit: @MainActor (Session) -> Void = { _ in }
  @ObservationIgnored private var pendingWrites: [String: WrittenFile] = [:]
  @ObservationIgnored var onFileWritten: @MainActor (URL, _ original: Data?, _ result: Data) -> Void = { _, _, _ in }
  /// Takes the account's plan usage and the plan's name, which every session shares.
  @ObservationIgnored private let onPlanUsage: @MainActor (PlanUsage, String?) -> Void
  /// Counts `get_settings` reads, so a reply that a newer read has overtaken is dropped.
  @ObservationIgnored private var appliedReads = 0
  @ObservationIgnored private var usageReads = 0
  /// Set once the first prompt went out for a title, so a second send before the title arrives asks for none.
  @ObservationIgnored private var titleRequested = false

  /// Takes the task list from the history, for a fork whose history is read after its process started.
  func seedTasks() { taskList = TaskList(session?.transcript ?? Transcript()) }

  init(options: SessionOptions, session: Session, hostServers: [HostServer], onPlanUsage: @escaping @MainActor (PlanUsage, String?) -> Void, saveSettings: @escaping @MainActor (Session, (inout SessionSettings) -> Void) throws -> Void, saveTurnEnd: @escaping @MainActor (Session) throws -> Void) {
    self.session = session
    self.onPlanUsage = onPlanUsage
    self.saveSettings = saveSettings
    self.saveTurnEnd = saveTurnEnd
    // A resumed session's history already holds its task calls.
    taskList = TaskList(session.transcript)
    let owner = Owner()
    engine = ClaudeSession(options: options, permissionHandler: { request in
      guard let live = await owner.live else { return .deny(message: "The session closed.") }
      return await live.ask(request)
    }, hostServers: hostServers)
    mods = ModSurface(request: { [engine] subtype, fields in try await engine.request(subtype, fields) }, report: { issue in owner.live?.issues.append(issue) })
    owner.live = self
    eventLoop = Task { [weak self, events = engine.events] in
      for await event in events { self?.handle(event) }
    }
  }

  func start() async throws {
    attemptedStart = true
    let info = try await engine.start()
    initializeInfo = info
    commands = info.commands
    applied.permissionMode = info.currentPermissionMode
    applied.fastMode = (info.fastModeState ?? "off") != "off"

    // The CLI has no launch flag for fast mode, so a session that had it on gets it back here.
    if session?.settings.fastMode == true, applied.fastMode != true {
      do {
        try await engine.setFastMode(true)
        applied.fastMode = true
      } catch {
        issues.append("Could not turn fast mode back on: \(error.localizedDescription)")
      }
    }

    await readApplied()
    Task { await readContextUsage() }
    Task { await readPlanUsage() }
    Task { await mods.attach() }
  }

  /// `value` is one of `initializeInfo.models`. It applies from the next request, also mid-turn.
  public func setModel(_ value: String) async throws {
    try await engine.setModel(value)
    await readApplied()
    await readContextUsage()
    try record { $0.model = value }
  }

  /// A level from `modelInfo.supportedEffortLevels`.
  public func setEffort(_ level: String) async throws {
    try await engine.setEffort(level)
    await readApplied()
    try record { $0.effort = level }
  }

  /// Changes the permission mode and saves it to the session's record.
  public func setPermissionMode(_ mode: PermissionMode) async throws {
    try await engine.setPermissionMode(mode)
    applied.permissionMode = mode
    try record { $0.permissionMode = mode }
  }

  /// Turns fast mode on or off and saves it to the session's record.
  public func setFastMode(_ enabled: Bool) async throws {
    try await engine.setFastMode(enabled)
    applied.fastMode = enabled
    try record { $0.fastMode = enabled }
  }

  private func record(_ change: (inout SessionSettings) -> Void) throws {
    guard let session else { return }

    try saveSettings(session, change)
  }

  /// Sends a text prompt and returns its uuid.
  @discardableResult
  public func send(_ text: String, uuid: String = UUID().uuidString.lowercased(), initiator: TurnInitiator? = nil) async throws -> String {
    try await send([.text(text)], uuid: uuid, initiator: initiator)
  }

  /// The CLI's echo of the message carries `uuid`. A prompt with an `initiator` was not typed, so it neither titles the session nor
  /// becomes its last prompt.
  @discardableResult
  public func send(_ blocks: [InputBlock], uuid: String = UUID().uuidString.lowercased(), initiator: TurnInitiator? = nil) async throws -> String {
    let sent = try await engine.send(blocks, uuid: uuid, initiator: initiator)
    session?.ask = nil

    if let initiator {
      let origins: [TurnInitiator: String] = [.scheduledTask: "scheduled", .dispatch: "peer"]
      initiatedOrigins[sent] = origins[initiator] ?? "auto_continuation"
      return sent
    }


    ownPrompts.insert(sent)
    let texts = blocks.compactMap { block in
      guard case .text(let text) = block else { return nil as String? }
      return text
    }

    let prompt = texts.joined(separator: "\n\n")
    requestTitle(for: prompt)
    // An image-only prompt has no text; an empty `lastPrompt` would read as a title and block the automatic one.
    if !prompt.isEmpty { session?.lastPrompt = prompt }
    return sent
  }

  /// Names a session that has no title from its first prompt, the way the desktop app does. The CLI's echo of the rename sets `customTitle`.
  private func requestTitle(for prompt: String) {
    guard let session, session.title == nil, !titleRequested, !prompt.isEmpty else { return }

    titleRequested = true
    Task {
      do {
        guard let title = try await engine.generateTitle(for: prompt) else { return }

        try await engine.rename(session.id, to: title)
      } catch {
        if isRunning { issues.append("Could not title the session: \(error.localizedDescription)") }
      }
    }
  }

  /// Takes a prompt queued behind the running turn back out of the CLI's queue. Returns false when the turn has already taken it in.
  public func cancelQueued(_ uuid: String) async throws -> Bool {
    try await engine.cancelQueued(uuid)
  }

  /// Stops the running turn. The turn reads `ended` rather than `failed` when the CLI's error result arrives.
  public func interrupt() async throws {
    if state != .idle { session?.isStoppedByUser = true }

    session?.transcript.interruptTurn()
    try await engine.interrupt()
  }

  /// Answers a prompt from `pendingPermissions`.
  public func respond(to request: PermissionRequest, with decision: PermissionDecision) {
    answers.removeValue(forKey: request.requestId)?.resume(returning: decision)
    pendingPermissions.removeAll { $0.requestId == request.requestId }
  }

  /// Closes the process's input and waits for it to exit, ending it after `timeout`. The CLI stays up past the end of its input
  /// while a turn or a background task runs.
  public func close(timeout: Duration = .seconds(10)) async {
    isClosing = true
    await engine.close(timeout: timeout)

    // A launch attempt finishes the stream even if the process fails to start.
    if attemptedStart { await eventLoop?.value }
  }

  /// Adds `request` to `pendingPermissions` and waits for the user's answer. A host tool raises its own request here for a call the CLI
  /// runs without asking.
  public func ask(_ request: PermissionRequest) async -> PermissionDecision {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        answers[request.requestId] = continuation
        pendingPermissions.append(request)
      }
    } onCancel: {
      Task { @MainActor in self.withdraw(request.requestId) }
    }
  }

  /// The CLI withdrew the prompt; the engine sends no reply, so any decision unblocks the handler.
  private func withdraw(_ requestId: String) {
    answers.removeValue(forKey: requestId)?.resume(returning: .deny(message: "Withdrawn."))
    pendingPermissions.removeAll { $0.requestId == requestId }
  }

  /// Reads the model and effort in force. `initialize` reports neither, and a change of model can change the effort.
  private func readApplied() async {
    appliedReads += 1
    let read = appliedReads

    do {
      let reported = try await engine.appliedSettings()
      guard read == appliedReads else { return }

      // Read after every turn, so an unchanged value is left alone rather than waking every observer of the live model.
      if applied.model != reported.model { applied.model = reported.model }

      if applied.effort != reported.effort { applied.effort = reported.effort }
    } catch {
      if isRunning { issues.append("Could not read the session's model and effort: \(error.localizedDescription)") }
    }
  }

  /// Reads the plan limits, which the workspace keeps. Done at start and after every turn's result.
  public func readPlanUsage() async {
    do {
      // The usage reply names the plan by its type, which stays `max` on Ultra; the initialize reply has the name the CLI shows.
      onPlanUsage(try await engine.usage(), initializeInfo?.account.subscriptionType)
    } catch {
      if isRunning { issues.append("Could not read the plan usage: \(error.localizedDescription)") }
    }
  }

  private func readContextUsage() async {
    usageReads += 1
    let read = usageReads

    do {
      let usage = try await engine.contextUsage(summary: true)
      if read == usageReads { contextUsage = usage }
    } catch {
      if isRunning { issues.append("Could not read the context usage: \(error.localizedDescription)") }
    }
  }

  /// Takes a permission mode the CLI reports, which is also the mode a resumed session should come back in.
  private func follow(_ mode: PermissionMode) {
    guard mode != applied.permissionMode else { return }

    applied.permissionMode = mode

    do {
      try record { $0.permissionMode = mode }
    } catch {
      issues.append("Could not save the session's permission mode: \(error.localizedDescription)")
    }
  }

  private func handle(_ event: SessionEvent) {
    switch event {
    case .message(var message):
      // Cleared by the echo and not the send, since a prompt queued before the stop is the user's next message too.
      if let uuid = message.uuid, ownPrompts.remove(uuid) != nil { session?.isStoppedByUser = false }

      if case .user = message.kind, message.turnOrigin == nil, let uuid = message.uuid, let origin = initiatedOrigins.removeValue(forKey: uuid) { message.turnOrigin = origin }

      // Both reducers change in one main-actor step, so an observer never sees a block in both or in neither.
      if case .streamEvent(let stream) = message.kind {
        // The task summary describes the last tool call, so it is out of date once the answer starts.
        if message.parentToolUseId == nil, case .contentBlockStart(_, .text) = stream.event { activity = nil }
        applyStreaming(message)
        return
      }

      // The mod surface's pushes are not part of the conversation, and the CLI does not save them.
      if case .system(let subtype) = message.kind, subtype.hasPrefix("ui_") { return mods.handle(subtype, message.fields ?? .null) }

      session?.transcript.apply(message)
      taskList.apply(message)
      applyStreaming(message)

      switch message.kind {
      case .assistant(let assistant):
        guard let session else { break }

        for case .toolUse(let id, let name, let input) in assistant.message.content {
          pendingWrites[id] = WrittenFile(name: name, input: input, directory: session.workingDirectory)
        }
      case .user(let user):
        for case .toolResult(let id, _, let failed) in user.content {
          guard let saved = pendingWrites.removeValue(forKey: id), !failed, let file = saved.verify() else { continue }

          onFileWritten(file, saved.original, saved.expected)
        }
      default:
        break
      }

      // The transcript file changes with every frame, but only a rescan reads its date, so a long turn would keep its start date.
      // Moving it twice a minute keeps lists sorted by activity without re-sorting them on every frame.
      if let session, Date.now.timeIntervalSince(session.updatedAt) > 30 { session.updatedAt = .now }

      switch message.kind {
      case .taskSummary(let detail):
        activity = detail
      case .assistant(let assistant) where message.parentToolUseId == nil && assistant.message.content.contains(where: { if case .text = $0 { true } else { false } }):
        activity = nil
      case .status(let status):
        if let mode = status.permissionMode { follow(mode) }
      case .titleChanged(let title):
        session?.customTitle = title.isEmpty ? nil : title
      case .system("commands_changed"):
        do {
          if let changed = try message.fields?["commands"]?.decode([SlashCommand].self) { commands = changed }
        } catch {
          issues.append("Could not read the changed commands: \(error.localizedDescription)")
        }

        // The skills Claude can load come only with the context usage.
        Task { await readContextUsage() }
      case .promptSuggestion(let text):
        promptSuggestion = text.isEmpty ? nil : text
      case .systemInit(let info):
        if applied.model != info.model { applied.model = info.model }

        follow(info.permissionMode)
      case .result where message.parentToolUseId == nil:
        activity = nil

        if let session {
          session.turnEndedAt = .now

          if let turn = session.transcript.turns.last {
            (session.closing, session.ask) = TranscriptSummary.closing(of: session.transcript.replies(in: turn.messageRange).lazy.map(\.reply.message.content))
          }

          session.tail = TurnTail(session.transcript)

          do {
            try saveTurnEnd(session)
          } catch {
            issues.append("Could not save when the turn ended: \(error.localizedDescription)")
          }
        }

        // A slash command or a fallback can change the model and effort during a turn.
        Task {
          await readApplied()
          await readContextUsage()
        }
        Task { await readPlanUsage() }
      default:
        break
      }
    case .stateChanged(let state):
      if state == .idle, self.state != .idle { idleSince = .now }

      self.state = state
      if state == .running { promptSuggestion = nil }
    case .requestWithdrawn(let requestId):
      withdraw(requestId)
    case .unhandledControlRequest(let request):
      issues.append("Unhandled control request: \(request["subtype"]?.string ?? "unknown")")
    case .protocolError(let message, _):
      issues.append(message)
    case .stderr:
      break
    case .exited(let exit):
      self.exit = exit
      state = .idle
      activity = nil
      // No result frame is coming for a turn the process left open, and no task frame for the agents it was running.
      session?.transcript.endTurn()
      session?.transcript.stopActiveTasks()
      for requestId in Array(answers.keys) { withdraw(requestId) }
      if let session { onExit(session) }
    }
  }

  private func applyStreaming(_ message: Message) {
    let previousId = streamingSnapshot.messageId
    let changed = streamingSnapshot.apply(message)

    if changed || previousId != streamingSnapshot.messageId { streamingRevision &+= 1 }
  }
}

/// Lets the permission handler reach its `LiveSession`, which does not exist yet when the engine session is made.
@MainActor
private final class Owner {
  weak var live: LiveSession?
}
