import ClaudeEngine
import Foundation

/// Starts, forks, resumes, rewinds and closes the `claude` processes of sessions, and follows the sessions other processes have open.
@MainActor
final class Launcher {
  var authorizeLaunch: Workspace.LaunchAuthorization = { _ in }
  var hostServers: @MainActor (Session) -> [HostServer] = { _ in [] }
  var appendSystemPrompt: String?
  var confinement: @MainActor (URL) -> ((inout SessionOptions) -> Void)? = { _ in nil }
  var promptSuggestions = false
  var onLeftoverStopped: @MainActor (Session) -> Void = { _ in }
  var onFileWritten: @MainActor (URL) -> Void = { _ in }
  var onPlanUsage: @MainActor (PlanUsage, String?) -> Void = { _, _ in }
  /// Files the sessions under their projects again, after a session came or went.
  var rebuild: @MainActor () -> Void = {}
  /// Drops what the app keeps for sessions that left the workspace.
  var forgetSessions: @MainActor (Set<String>) throws -> Void = { _ in }
  /// Hands the source and the new session of every fork of a listed session to the stores beside the records.
  var forkedSession: @MainActor (String, String) -> Void = { _, _ in }

  private let index: SessionIndex
  private let history: HistoryStore
  private let records: RecordStore
  private let customModels: any CustomModelSource
  private let installation: ClaudeInstallation?
  private let scratchDirectory: URL
  private let sessionsDirectory: URL

  init(index: SessionIndex, history: HistoryStore, records: RecordStore, customModels: any CustomModelSource, installation: ClaudeInstallation?, scratchDirectory: URL, sessionsDirectory: URL) {
    self.index = index
    self.history = history
    self.records = records
    self.customModels = customModels
    self.installation = installation
    self.scratchDirectory = scratchDirectory
    self.sessionsDirectory = sessionsDirectory
  }

  func start(in directory: URL, parent: Session?, folderId: String?, settings: SessionSettings, customModel: CustomModelRef?, configure: (inout SessionOptions) -> Void, authorize: Workspace.LaunchAuthorization?) async throws -> Session {
    if directory.standardizedFileURL == scratchDirectory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    let session = Session(id: UUID().uuidString.lowercased(), workingDirectory: directory, updatedAt: .now, createdAt: .now, settings: settings, customModel: customModel)
    var options = try launchOptions(for: session, configure)
    options.sessionId = session.id
    options.workingDirectory = try await authorizedDirectory(options.workingDirectory, using: authorize)
    try records.file(session, under: parent, in: folderId)

    session.live = makeLive(options, session)
    history.markStarted(session)
    index.insert(session)
    rebuild()

    do {
      try await session.live?.start()
    } catch {
      do {
        try forget(session)
      } catch let forgetError {
        log.error("Session \(session.id, privacy: .public) not forgotten: \(forgetError.localizedDescription, privacy: .public)")
      }

      throw error
    }

    return session
  }

  func fork(_ source: Session, at messageId: String, in directory: URL?, configure: (inout SessionOptions) -> Void, authorize: Workspace.LaunchAuthorization?) async throws -> Session {
    guard let file = await transcriptFile(of: source) else { throw EngineError.forkPointMissing(messageId: messageId) }

    let session = try await fork(file, at: messageId, in: directory ?? source.workingDirectory, settings: source.settings, customModel: source.customModel, configure: configure, authorize: authorize)
    session.forkedFrom = source
    forkedSession(source.id, session.id)

    do {
      try records.markFork(session, of: source)
    } catch {
      log.error("Fork \(session.id, privacy: .public) not recorded: \(error.localizedDescription, privacy: .public)")
    }

    return session
  }

  /// A session in `directory` that goes on from the newest turn of the transcript at `file`, which may belong to another process's
  /// workspace, so the fork is not recorded as one.
  func forkLatest(transcript file: URL, in directory: URL, settings: SessionSettings, configure: (inout SessionOptions) -> Void, authorize: Workspace.LaunchAuthorization?) async throws -> Session {
    let latest = try await HistoryStore.latestHistory(of: file)
    guard let turn = latest.turns.last, let messageId = latest.forkPoints(of: turn.id).after else { throw EngineError.forkPointMissing(messageId: "last") }

    return try await fork(file, at: messageId, in: directory, settings: settings, customModel: nil, configure: configure, authorize: authorize)
  }

  private func fork(_ file: URL, at messageId: String, in directory: URL, settings: SessionSettings, customModel: CustomModelRef?, configure: (inout SessionOptions) -> Void, authorize: Workspace.LaunchAuthorization?) async throws -> Session {
    let carried = try await HistoryStore.history(of: file, through: messageId)
    let session = try await start(in: directory, parent: nil, folderId: nil, settings: settings, customModel: customModel, configure: {
      configure(&$0)
      $0.resume = file.deletingPathExtension().lastPathComponent
      $0.forkSession = true
      $0.resumeSessionAt = messageId
    }, authorize: authorize)

    history.seed(session, with: carried)
    session.live?.seedTasks()
    return session
  }

  func rewind(_ session: Session, to messageId: String, replacing promptId: String, configure: (inout SessionOptions) -> Void, authorize: Workspace.LaunchAuthorization?) async throws -> LiveSession {
    if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

    guard let file = await transcriptFile(of: session) else { throw EngineError.forkPointMissing(messageId: messageId) }

    await retire(session)
    let earlier = session.transcript.promptVersions[promptId] ?? [promptId]
    var rewound = try await HistoryStore.history(of: file, through: messageId)
    rewound.replacedPrompts = earlier
    history.reset(session, to: rewound)

    do {
      // The prompt about to be sent makes its branch the newest.
      if session.branch != nil { try records.setBranch(nil, of: session) }

      return try await open(session, configure: {
        configure(&$0)
        $0.resumeSessionAt = messageId
      }, authorize: authorize)
    } catch {
      // Nothing was sent, so the conversation reads as its transcript still has it.
      do {
        try await history.read(session, from: file).value
      } catch let readError {
        log.error("Transcript \(file.path, privacy: .public) not read: \(readError.localizedDescription, privacy: .public)")
      }

      throw error
    }
  }

  func showBranch(_ session: Session, holding promptId: String?) async throws {
    guard let file = await transcriptFile(of: session) else { return }

    await retire(session)
    try records.setBranch(promptId, of: session)
    try await history.reread(session, from: file).value

    // A version on the newest branch needs nothing kept to show it.
    if promptId != nil, session.branch == promptId, session.transcript.earlierVersionTurn == nil { try records.setBranch(nil, of: session) }
  }

  /// Closes the session's process and lets go of it, ahead of a change to the branch the conversation shows, which the process's
  /// state and task list would no longer describe.
  private func retire(_ session: Session) async {
    if let opening = session.opening {
      // Whoever started the launch reports its failure.
      do {
        _ = try await opening.value
      } catch {}
    }

    // The exit of a process that is being replaced must not release the history its replacement is about to start from.
    session.live?.onExit = { [weak self] session in self?.index.noteStopped(session.id) }
    // An idle process exits as its input closes. One with a turn or a task running would wait for it, and that work is being left.
    await session.live?.close(timeout: .seconds(2))
    session.live = nil
  }

  /// The transcript a fork of `session` reads. A session started here learns its file only from a later scan, and a fork that has
  /// not sent its first prompt has none, so its history is read from the session it forked from.
  func transcriptFile(of session: Session) async -> URL? {
    if let file = session.transcriptFile { return file }
    if let file = await index.summaries(of: [session.id]).first?.file { return file }
    guard let source = session.forkedFrom else { return nil }

    return await transcriptFile(of: source)
  }

  func close(_ session: Session) async throws {
    let neverRan = session.transcriptFile == nil && session.transcript.turns.isEmpty
    let forgotten = Result { if neverRan { try forget(session) } }
    await session.live?.close()
    try forgotten.get()
  }

  /// Closes the processes left idle for as many seconds as `idleFor` gives their session, and an archived session's as soon as it is idle.
  /// A process with a turn, a permission prompt, background work or a pending wakeup keeps running; a later sweep closes it once that is done.
  func closeIdle(idleFor: (Session) -> TimeInterval, now: Date = .now) {
    for session in index.sessions.values {
      guard let live = session.live, live.isRunning, !live.isClosing, live.state == .idle, live.pendingPermissions.isEmpty, session.backgroundWork.isEmpty else { continue }

      if let wakeup = session.tail.wakeup, wakeup > now { continue }

      guard session.isArchived || now.timeIntervalSince(live.idleSince) >= idleFor(session) else { continue }

      Task { await live.close() }
    }
  }

  func open(_ session: Session, configure: (inout SessionOptions) -> Void, authorize: Workspace.LaunchAuthorization?) async throws -> LiveSession {
    if let opening = session.opening { return try await opening.value }
    // A process the idle sweep is closing takes no more input, so a prompt sent meanwhile waits for it to exit and starts another.
    if let live = session.live, live.isClosing { await live.close() }
    if let live = session.live, live.isRunning { return live }

    if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

    // The CLI resumes on the transcript's newest branch, so a conversation showing an earlier version of a prompt turns to it first.
    if session.branch != nil {
      try await showBranch(session, holding: nil)
      if let opening = session.opening { return try await opening.value }
      if let live = session.live, live.isRunning { return live }
    }

    // A conversation started outside Theseus names its model only in its transcript, which decides whether it resumes on a server.
    if session.customModel == nil {
      try await history.load(session)
      if let opening = session.opening { return try await opening.value }
      if let live = session.live, live.isRunning { return live }

      try matchCustomModel(session)
    }

    var options = try launchOptions(for: session, configure)
    options.resume = session.id

    let opening = Task {
      try await history.load(session)
      options.workingDirectory = try await authorizedDirectory(options.workingDirectory, using: authorize)

      if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

      let live = makeLive(options, session)
      session.live = live

      do {
        try await live.start()
        history.handOff(session)
        return live
      } catch {
        await live.close()
        if session.live === live { session.live = nil }
        throw error
      }
    }
    session.opening = opening
    defer { session.opening = nil }

    return try await opening.value
  }

  /// Files a conversation whose last reply came from a model that is not Claude, such as one `claude` ran in a terminal against
  /// LM Studio, under the one server whose cached list has that model. With several such servers it does not resume. With none it
  /// resumes on Claude, since a gateway alias or Bedrock ARN names a Claude model without saying so.
  private func matchCustomModel(_ session: Session) throws {
    guard let last = session.transcript.lastReply() else { return }

    let modelId = last.message.requestedModel ?? last.reply.message.model
    guard !modelId.contains("claude"), let ref = try customModels.match(modelId: modelId) else { return }

    try records.setCustomModel(ref, of: session)
  }

  private func authorizedDirectory(_ directory: URL, using authorize: Workspace.LaunchAuthorization?) async throws -> URL {
    let actual = directory.resolvingSymlinksInPath().standardizedFileURL
    let scratch = records.recordsURL.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: scratchDirectory.lastPathComponent)
    if actual.path != scratch.path { try await (authorize ?? authorizeLaunch)(actual) }

    return actual
  }

  func readOwners() async {
    await reconcileOwners(SessionRegistration.read(in: sessionsDirectory), cutOff: [])
  }

  func reconcileOwners(_ registrations: [SessionRegistration], cutOff: [String]) async {
    let owners = Dictionary(registrations.map { ($0.sessionId, $0.owner) }, uniquingKeysWith: { _, latest in latest })
    let missingFiles = (Array(owners.keys) + cutOff).filter { index.sessions[$0]?.transcriptFile == nil && index.sessions[$0]?.live?.isRunning != true }

    // A new session has no transcript until its first message, so it is looked for again on each call until one appears.
    if !missingFiles.isEmpty {
      let summaries = await index.summaries(of: missingFiles).filter {
        index.sessions[$0.id]?.transcriptFile == nil && index.sessions[$0.id]?.live?.isRunning != true
      }

      if !summaries.isEmpty {
        summaries.forEach(index.apply)
        rebuild()
      }
    }

    for session in index.sessions.values {
      let wasOwned = session.owner != nil
      // This app's own processes register too.
      let owner = session.live?.isRunning == true ? nil : owners[session.id]

      if session.owner != owner { session.owner = owner }

      if wasOwned, owner == nil { index.noteStopped(session.id) }

      guard owner != nil || wasOwned, let file = session.transcriptFile else { continue }

      if let load = session.historyLoad {
        let generation = session.historyGeneration

        // A read still in flight finishes first. Whoever started it reports any failure.
        do {
          try await load.value
        } catch {}

        guard session.historyGeneration == generation, session.live?.isRunning != true else { continue }

        do {
          try await history.read(session, from: file).value
        } catch {
          log.error("Transcript \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        }
      }

      // An unopened transcript still follows the other process's activity and renames.
      let previousStamp = session.summaryStamp
      let currentOwner = session.owner
      guard let (summary, stamp) = await SessionIndex.changedOwnerSummary(of: file, owner: currentOwner, since: previousStamp),
            index.sessions[session.id] === session, session.transcriptFile == file, session.owner == currentOwner,
            session.summaryStamp == previousStamp, session.live?.isRunning != true else { continue }

      session.summaryStamp = stamp
      index.apply(summary)
    }

    if await index.readAgents() { rebuild() }

    for session in cutOff.compactMap({ index.sessions[$0] }) { onLeftoverStopped(session) }
  }

  /// `--resume` restores none of the session's settings, so every launch passes them again.
  /// Fast mode has no flag; `LiveSession.start` turns it on.
  func launchOptions(for session: Session, _ configure: (inout SessionOptions) -> Void) throws -> SessionOptions {
    var options = SessionOptions(workingDirectory: session.workingDirectory)
    options.installation = installation
    options.replayUserMessages = true
    // The CLI writes `task_summary` and `post_turn_summary` frames only for the desktop app's entrypoint.
    options.environment["CLAUDE_CODE_ENTRYPOINT"] = "claude-desktop"
    options.model = session.settings.model
    options.effort = session.settings.effort
    // A conversation carried over from a terminal run with `--dangerously-skip-permissions` starts in the CLI's default mode instead.
    options.permissionMode = session.settings.permissionMode == .bypassPermissions ? nil : session.settings.permissionMode
    let confine = confinement(session.workingDirectory)
    options.appendSystemPrompt = appendSystemPrompt

    if confine == nil { options.extraArguments += ProjectFolders.launchArguments(for: Workspace.project(of: session.workingDirectory, scratch: scratchDirectory)) }

    options.promptSuggestions = promptSuggestions
    options.agentProgressSummaries = true

    if let custom = session.customModel { try customModels.apply(custom, to: &options) }

    configure(&options)

    // A confined applet session has no Skill tool and reads only its folder; its guide carries the applet rules instead.
    if confine == nil, options.environment["CLAUDE_CODE_SIMPLE"] != "1" { TheseusPlugin.add(to: &options) }

    confine?(&options)
    return options
  }

  private func makeLive(_ options: SessionOptions, _ session: Session) -> LiveSession {
    // A lean custom-model launch gets none of this app's tools, to keep a small context free.
    let served = options.environment["CLAUDE_CODE_SIMPLE"] == "1" ? [] : hostServers(session)
    let isCustom = session.customModel != nil
    let live = LiveSession(options: options, session: session, hostServers: served, onPlanUsage: { [weak self] usage, plan in
      // A custom model's CLI reports no plan limits, and its totals are not Claude usage.
      guard let self, !isCustom else { return }

      self.onPlanUsage(usage, plan)
    }, saveSettings: { [weak self] session, change in
      // A pick still in flight when `close` forgot a blank session must not bring its record back.
      guard let self, index.sessions[session.id] != nil else { return }

      try records.changeSettings(of: session, change)
    }, saveTurnEnd: { [weak self] session in
      guard let self, index.sessions[session.id] != nil else { return }

      try records.saveLive(session)
    })

    live.onFileWritten = { [weak self] file in self?.onFileWritten(file) }
    live.onExit = { [weak self] session in
      self?.index.noteStopped(session.id)
      Task { await self?.history.releaseHidden(session) }
    }
    return live
  }

  private func forget(_ session: Session) throws {
    index.remove(session.id)
    rebuild()
    try forgetSessions([session.id])
  }
}
