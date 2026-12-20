import ClaudeEngine
import Foundation

/// Every project and session the CLI has on disk, plus what only this app knows about them:
/// subsession links, titles set here, the archived and pinned flags, folders and each session's settings, kept in `records.json`,
/// and each project's folders, kept in `folders.json`.
/// Subagents are sessions too, filed under the session or agent that started them.
@MainActor @Observable
public final class Workspace {
  public typealias LaunchAuthorization = @MainActor (URL) async throws -> Void

  /// In no particular order.
  public private(set) var projects: [Project] = []
  /// Transcripts that failed to read, and project folders that failed to list, on the last `reload`.
  public private(set) var unreadable: [URL] = []
  /// Why `records.json` failed to decode on the last `reload`. While set, nothing writes the file, so the records in it survive for the
  /// user to repair.
  public private(set) var recordsError: (any Error)?
  public private(set) var foldersError: (any Error)?
  /// The account's plan limits, as the live session that read them last reported.
  public private(set) var planUsage: PlanUsage?
  /// The purchased usage credits left, read while credits are on; nil until read or when the read failed.
  public private(set) var creditBalance: Double?
  @ObservationIgnored private var balanceReadAt: Date?

  @ObservationIgnored public let projectsDirectory: URL
  /// Where every running CLI registers itself as `<pid>.json`.
  @ObservationIgnored public let sessionsDirectory: URL
  @ObservationIgnored public let recordsURL: URL
  /// The CLIs this app launched, for `OrphanRecovery`.
  @ObservationIgnored public let launchesURL: URL
  @ObservationIgnored private let summaryCache: URL?
  @ObservationIgnored public let foldersURL: URL
  /// The Scratch project. Sessions run in any `scratch-<date>-<hex>` folder, such as the desktop app's "This computer" sessions, file
  /// under it, and `start(in:)` makes it on first use.
  @ObservationIgnored public let scratchDirectory: URL
  /// The desktop app's `claude-code-sessions` folder, whose focus times say which sessions were read there.
  @ObservationIgnored public let desktopSessionsDirectory: URL
  /// The CLI live sessions run. Nil finds `claude` on the login shell's PATH.
  @ObservationIgnored public let installation: ClaudeInstallation?
  /// The host's default policy for launches without an interactive confirmation.
  @ObservationIgnored public var authorizeLaunch: LaunchAuthorization = { _ in }
  /// The in-process MCP servers each live session serves to its CLI.
  @ObservationIgnored public var hostServers: @MainActor (Session) -> [HostServer] = { _ in [] }
  /// Where each project's notes folder is kept, which every launch can read and write. Nil gives projects none.
  @ObservationIgnored public let notes: ProjectNotes?
  /// Added to every session's system prompt, given the notes folder of the session's project.
  @ObservationIgnored public var appendSystemPrompt: @MainActor (URL?) -> String? = { _ in nil }
  /// Given a session's working directory, the closure every launch there applies to its options after `configure` has run, or nil for
  /// an ordinary folder. A session in a folder it answers for gets no notes folder.
  @ObservationIgnored public var confinement: @MainActor (URL) -> ((inout SessionOptions) -> Void)? = { _ in nil }
  /// Whether launches ask for a suggested next prompt after each turn. Applies from a session's next start or resume.
  @ObservationIgnored public var promptSuggestions = false
  /// The servers custom-model conversations run on, read on every launch.
  @ObservationIgnored public var modelServers = ModelServerStore()
  /// Called with each session whose turn was cut off when orphan recovery stopped a process an earlier launch of this app left running.
  @ObservationIgnored public var onLeftoverStopped: @MainActor (Session) -> Void = { _ in }
  @ObservationIgnored private var sessionsById: [String: Session] = [:]
  @ObservationIgnored private var deferredHistory: (session: Session, release: Task<Void, Never>)?
  @ObservationIgnored private var records: [String: Record] = [:]
  /// Each project's folders, by project path.
  @ObservationIgnored private var folders: [String: [SessionFolder]] = [:]
  @ObservationIgnored private var desktopSessions = DesktopSessions()
  @ObservationIgnored private var desktopMarks: [String: DesktopMarks] = [:]
  /// Each subagent's parent: the session, or the agent, whose Agent call started it.
  @ObservationIgnored private var agentParents: [String: String] = [:]
  @ObservationIgnored private var agentCallers: [String: AgentSummary.Caller] = [:]
  /// When each subagent's transcript or meta last changed, as last read.
  @ObservationIgnored private var agentStamps: [String: Date] = [:]
  /// Sessions whose process stopped since subagents were last read. They are read once more, since the CLI marks its last agents
  /// finished as it exits.
  @ObservationIgnored private var stoppedSinceAgentRead: Set<String> = []
  /// Each project folder's date when `discoverTranscripts` last listed it.
  @ObservationIgnored private var folderStamps: [URL: Date] = [:]

  private struct Record: Codable {
    var parentId: String?
    var title: String?
    var isArchived = false
    var isPinned = false
    var folderId: String?
    var settings: SessionSettings?
    var customModel: CustomModelRef?
    var readAt: Date?
    var turnEndedAt: Date?
    var branch: String?
  }

  /// The CLI's folder: `$CLAUDE_CONFIG_DIR`, or `~/.claude`.
  nonisolated public static let configDirectory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".claude")

  /// `projectsDirectory` and `sessionsDirectory` default to `projects` and `sessions` in `$CLAUDE_CONFIG_DIR`, or in `~/.claude`.
  public init(recordsDirectory: URL, projectsDirectory: URL? = nil, sessionsDirectory: URL? = nil, desktopSessionsDirectory: URL? = nil, installation: ClaudeInstallation? = nil, summaryCache: URL? = nil, notes: ProjectNotes? = nil) {
    self.projectsDirectory = projectsDirectory ?? Self.configDirectory.appending(path: "projects")
    self.sessionsDirectory = sessionsDirectory ?? Self.configDirectory.appending(path: "sessions")
    self.recordsURL = recordsDirectory.appending(path: "records.json")
    self.foldersURL = recordsDirectory.appending(path: "folders.json")
    self.launchesURL = recordsDirectory.appending(path: "launches.json")
    self.scratchDirectory = recordsDirectory.appending(path: "Scratch", directoryHint: .isDirectory).standardizedFileURL
    self.desktopSessionsDirectory = desktopSessionsDirectory ?? URL.applicationSupportDirectory.appending(path: "Claude/claude-code-sessions")
    self.installation = installation
    self.summaryCache = summaryCache
    self.notes = notes
  }

  /// The project a session run in `directory` files under: Scratch for a scratch folder, a worktree's project, else the directory.
  private func project(of directory: URL) -> URL {
    let isScratch = directory.pathComponents.contains { $0.wholeMatch(of: Self.scratchName) != nil }
    return isScratch ? scratchDirectory : Self.worktree(of: directory)?.project ?? directory.standardizedFileURL
  }

  /// The notes folder of the project that `directory` files under, made on first use. Nil when the workspace keeps none, or when it
  /// could not be made.
  public func notesFolder(for directory: URL) -> URL? {
    guard let notes else { return nil }

    do {
      return try notes.folder(for: project(of: directory))
    } catch {
      log.error("No notes folder for \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  public func session(_ id: String) -> Session? { sessionsById[id] }

  /// The titles set through `rename`, by session id, from `records.json` in `recordsDirectory`; empty before the first record is saved.
  nonisolated public static func titles(in recordsDirectory: URL) throws -> [String: String] {
    let url = recordsDirectory.appending(path: "records.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return [:] }

    return try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: url)).compactMapValues(\.title)
  }

  /// Rescans the transcripts and reloads `records.json` and `folders.json`. Session objects keep their identity across reloads.
  public func reload() async throws {
    do {
      records = FileManager.default.fileExists(atPath: recordsURL.path) ? try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: recordsURL)) : [:]
      recordsError = nil
    } catch {
      log.error("Records not read, saving is off: \(error.localizedDescription, privacy: .public)")
      recordsError = error
    }

    loadFolders()

    let known = Set(sessionsById.keys)
    let (summaries, agents, unreadable, onDisk, unlisted) = try await Self.scan(projectsDirectory, cache: summaryCache)
    self.unreadable = unreadable + unlisted
    // Ownership reconciliation can add a session whose transcript appeared after the scan listed the folders; it stays, with its record.
    let added = Set(sessionsById.keys).subtracting(known)

    var seen = Set<String>()

    for summary in summaries {
      seen.insert(summary.id)
      apply(summary)
    }

    for found in agents {
      seen.insert(found.summary.id)
      apply(found)
    }

    // A session started here has no transcript until its first turn, so live ones stay until `close` drops them. Sessions in a folder
    // that failed to list stay too, since their transcripts may still be there.
    let folders = Set(unlisted.map(\.standardizedFileURL))
    sessionsById = sessionsById.filter { entry in
      let inUnlisted = entry.value.transcriptFile.map { file in
        let folder = file.deletingLastPathComponent().standardizedFileURL
        return folders.contains(folder) || (entry.value.agent != nil && folders.contains(folder.deletingLastPathComponent().deletingLastPathComponent()))
      } ?? false
      return seen.contains(entry.key) || added.contains(entry.key) || entry.value.live != nil || inUnlisted
    }
    agentCallers = agentCallers.filter { sessionsById[$0.key] != nil }

    // A session that was given settings and then never ran, in an app that quit without closing it, left a record and no transcript.
    // Records are pruned only after a scan that listed every folder, or a read failure would drop them for good.
    let kept = records.filter { onDisk.contains($0.key) || seen.contains($0.key) || added.contains($0.key) || sessionsById[$0.key]?.live != nil }

    if unlisted.isEmpty, recordsError == nil, kept.count < records.count {
      do {
        try save(kept)
        records = kept
      } catch {
        log.error("Records not pruned: \(error.localizedDescription, privacy: .public)")
      }
    }

    rebuild()
  }

  private func apply(_ summary: TranscriptSummary) {
    let session = sessionsById[summary.id] ?? Session(id: summary.id, workingDirectory: summary.workingDirectory, updatedAt: summary.updatedAt)
    session.transcriptFile = summary.file
    session.workingDirectory = summary.workingDirectory
    session.gitBranch = summary.gitBranch
    session.createdAt = summary.createdAt
    session.updatedAt = summary.updatedAt
    session.customTitle = summary.customTitle
    session.lastPrompt = summary.lastPrompt
    session.closing = summary.closing
    session.ask = summary.ask
    session.desktop = desktopMarks[summary.id]
    sessionsById[summary.id] = session
  }

  private func apply(_ found: AgentSummary) {
    apply(found.summary)
    let session = sessionsById[found.summary.id]
    session?.agent = found.agent
    session?.customTitle = found.description
    agentParents[found.summary.id] = found.parentId
    agentCallers[found.summary.id] = found.caller
    agentStamps[found.summary.id] = found.stamp
  }

  /// Starts a new session in `directory`, as a subsession of `parent` when given, filed in the project folder `folderId`, with
  /// `settings` as its first picks, on `customModel` instead of Claude when given.
  public func start(in directory: URL, parent: Session? = nil, folderId: String? = nil, settings: SessionSettings = SessionSettings(), customModel: CustomModelRef? = nil, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> Session {
    if directory.standardizedFileURL == scratchDirectory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    let session = Session(id: UUID().uuidString.lowercased(), workingDirectory: directory, updatedAt: .now)
    session.createdAt = .now
    session.settings = settings
    session.customModel = customModel
    var options = try launchOptions(for: session, configure)
    options.sessionId = session.id
    options.workingDirectory = try await authorizedDirectory(options.workingDirectory, using: authorize)

    if parent != nil || folderId != nil || settings != SessionSettings() || customModel != nil {
      try updateRecord(session.id) { $0 = Record(parentId: parent?.id, folderId: folderId, settings: settings, customModel: customModel) }
    }

    session.live = makeLive(options, session)
    session.historyLoad = Task {}
    sessionsById[session.id] = session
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

  /// Starts a new session holding `source`'s conversation up to and including the message `messageId`, with that history read. It runs
  /// in `directory` when given, which the CLI allows since it finds the source's transcript by its id.
  public func fork(_ source: Session, at messageId: String, in directory: URL? = nil, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> Session {
    guard let file = await transcriptFile(of: source) else { throw EngineError.forkPointMissing(messageId: messageId) }

    let history = try await Self.history(of: file, through: messageId)
    let session = try await start(in: directory ?? source.workingDirectory, settings: source.settings, customModel: source.customModel, configure: {
      configure(&$0)
      $0.resume = file.deletingPathExtension().lastPathComponent
      $0.forkSession = true
      $0.resumeSessionAt = messageId
    }, authorize: authorize)
    session.forkedFrom = source
    session.transcript = history
    session.live?.seedTasks()
    return session
  }

  /// Forks `source` after its last reply into `directory`. Throws when the conversation has no finished turn to fork from.
  public func forkLatest(_ source: Session, in directory: URL, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> Session {
    guard let file = await transcriptFile(of: source) else { throw EngineError.forkPointMissing(messageId: "last") }

    let history = try await Self.latestHistory(of: file)
    guard let turn = history.turns.last, let messageId = history.forkPoints(of: turn.id).after else { throw EngineError.forkPointMissing(messageId: "last") }

    return try await fork(source, at: messageId, in: directory, configure: configure, authorize: authorize)
  }

  /// Takes the conversation back to the message `messageId`, for the prompt with the uuid `promptId` to be sent again from there. The
  /// session's process is closed, which ends its turn and its tasks, and a new one resumes at that message. The turns after it
  /// stay in the transcript, as an earlier version of the prompt that `showBranch` shows again. The message has to be on the
  /// transcript's newest branch, the only one the CLI resumes on: one ahead of `Transcript.earlierVersionTurn`.
  @discardableResult
  public func rewind(_ session: Session, to messageId: String, replacing promptId: String, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> LiveSession {
    if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

    guard let file = await transcriptFile(of: session) else { throw EngineError.forkPointMissing(messageId: messageId) }

    await retire(session)
    let earlier = session.transcript.promptVersions[promptId] ?? [promptId]
    var history = try await Self.history(of: file, through: messageId)
    history.replacedPrompts = earlier
    session.historyGeneration += 1
    session.historyReader = nil
    session.historyLoad = Task {}
    session.unloadedHistory = nil
    session.transcript = history

    do {
      // The prompt about to be sent makes its branch the newest.
      if session.branch != nil {
        try updateRecord(session.id) { $0.branch = nil }
        session.branch = nil
      }

      return try await open(session, configure: {
        configure(&$0)
        $0.resumeSessionAt = messageId
      }, authorize: authorize)
    } catch {
      // Nothing was sent, so the conversation reads as its transcript still has it.
      do {
        try await read(session, from: file).value
      } catch let readError {
        log.error("Transcript \(file.path, privacy: .public) not read: \(readError.localizedDescription, privacy: .public)")
      }

      throw error
    }
  }

  /// Shows the branch of the conversation that holds the prompt with the uuid `promptId`, one of a turn's `Transcript.versions`, or
  /// the transcript's newest branch when nil. The session's process is closed first, since it holds the branch shown until now.
  /// An earlier version only shows: the CLI resumes on the newest branch, so `open` turns the conversation back to it.
  public func showBranch(_ session: Session, holding promptId: String?) async throws {
    guard let file = await transcriptFile(of: session) else { return }

    await retire(session)
    try updateRecord(session.id) { $0.branch = promptId }
    session.branch = promptId
    session.historyGeneration += 1
    session.historyReader = nil
    try await read(session, from: file).value

    // A version on the newest branch needs nothing kept to show it.
    if promptId != nil, session.branch == promptId, session.transcript.earlierVersionTurn == nil {
      try updateRecord(session.id) { $0.branch = nil }
      session.branch = nil
    }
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
    session.live?.onExit = { [weak self] session in self?.stoppedSinceAgentRead.insert(session.id) }
    // An idle process exits as its input closes. One with a turn or a task running would wait for it, and that work is being left.
    await session.live?.close(timeout: .seconds(2))
    session.live = nil
  }

  /// The transcript a fork of `session` reads. A session started here learns its file only from a later scan, and a fork that has
  /// not sent its first prompt has none, so its history is read from the session it forked from.
  private func transcriptFile(of session: Session) async -> URL? {
    if let file = session.transcriptFile { return file }
    if let file = await Self.summaries(of: [session.id], in: projectsDirectory).first?.file { return file }
    guard let source = session.forkedFrom else { return nil }

    return await transcriptFile(of: source)
  }

  /// Closes the session's process. A session that never ran a turn has nothing on disk, so it also leaves the workspace and `records.json`.
  public func close(_ session: Session) async throws {
    let neverRan = session.transcriptFile == nil && session.transcript.turns.isEmpty
    let forgotten = Result { if neverRan { try forget(session) } }
    await session.live?.close()
    try forgotten.get()
  }

  /// Resumes a session's conversation in a new process, unless one is already running. A session another process has open is refused.
  @discardableResult
  public func open(_ session: Session, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> LiveSession {
    if let opening = session.opening { return try await opening.value }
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
      try await loadHistory(session)
      if let opening = session.opening { return try await opening.value }
      if let live = session.live, live.isRunning { return live }

      try matchCustomModel(session)
    }

    var options = try launchOptions(for: session, configure)
    options.resume = session.id

    let opening = Task {
      try await loadHistory(session)
      options.workingDirectory = try await authorizedDirectory(options.workingDirectory, using: authorize)

      if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

      let live = makeLive(options, session)
      session.live = live

      do {
        try await live.start()
        session.historyReader = nil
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
    let reply = session.transcript.messages.last { message in
      guard case .assistant(let reply) = message.kind else { return false }

      return reply.parentToolUseId == nil && reply.message.model != "<synthetic>"
    }
    guard let reply, case .assistant(let body) = reply.kind else { return }

    let modelId = reply.raw["requestedModel"]?.string ?? body.message.model
    guard !modelId.contains("claude") else { return }

    let servers = try modelServers.servers().filter { try modelServers.cachedModels(of: $0.id)?.contains { $0.id == modelId } == true }
    guard servers.count < 2 else { throw CustomModelLaunch.Failure.modelAmbiguous(modelId) }
    guard let server = servers.first else { return }

    let ref = CustomModelRef(serverId: server.id, modelId: modelId)
    try updateRecord(session.id) { $0.customModel = ref }
    session.customModel = ref
  }

  private func authorizedDirectory(_ directory: URL, using authorize: LaunchAuthorization?) async throws -> URL {
    let actual = directory.resolvingSymlinksInPath().standardizedFileURL
    let scratch = recordsURL.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: scratchDirectory.lastPathComponent)
    if actual.path != scratch.path { try await (authorize ?? authorizeLaunch)(actual) }

    return actual
  }

  /// Reads the session's transcript from disk the first time it is called. `open` calls it before resuming.
  /// A caller that comes while the read is in flight waits for it, so a later read never replaces turns added since.
  public func loadHistory(_ session: Session) async throws {
    if let load = session.historyLoad { return try await load.value }

    // A subagent's transcript is its part of its parent's, which keeps it current from then on.
    if session.agent != nil, let parent = session.parent {
      try await loadHistory(parent)
      guard session.historyLoad == nil else { return }

      session.historyLoad = Task {}
      session.unloadedHistory = nil
      parent.refreshAgentHistory(session)
      return
    }

    guard let file = session.transcriptFile else { return }

    try await read(session, from: file).value
  }

  /// Reads a transcript for a single request without adding it to the workspace's resident histories.
  public func transcriptSnapshot(_ session: Session) async throws -> Transcript {
    if let load = session.historyLoad {
      do {
        try await load.value
      } catch is CancellationError where !Task.isCancelled {
        // The conversation may have released its history while this request was waiting.
      }

      if session.historyLoad != nil { return session.transcript }
    }

    if let agent = session.agent, let parent = session.parent {
      let transcript = try await transcriptSnapshot(parent)
      return transcript.agentFrames(agent.toolUseId).map(transcript.agentTranscript) ?? Transcript()
    }

    if session.live?.isRunning == true { return session.transcript }
    guard let file = session.transcriptFile else { return session.transcript }

    let (transcript, _) = try await Self.readHistory(TranscriptHistoryReader(), file, branch: session.branch, leavesLastTurnOpen: session.owner?.isBusy == true, keepsAgentsActive: session.owner != nil)
    return transcript ?? Transcript()
  }

  /// Drops the decoded history of a conversation that is off screen and can be loaded from disk again.
  public func releaseHistory(_ session: Session) async {
    guard !Task.isCancelled else { return }

    cancelDeferredRelease(of: session)
    session.releasesHistory = true
    await releaseHiddenHistory(session)
  }

  /// Keeps one recently hidden history for quick switches between conversations.
  public func deferHistoryRelease(_ session: Session) {
    session.releasesHistory = true
    guard session.live?.isRunning != true, !session.transcript.turns.isEmpty else {
      Task { await releaseHiddenHistory(session) }
      return
    }

    if let previous = deferredHistory {
      guard previous.session !== session else { return }

      previous.release.cancel()
      Task { await releaseHiddenHistory(previous.session) }
    }

    deferredHistory = (session, Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(10))
      } catch {
        return
      }

      guard let self, !Task.isCancelled else { return }

      deferredHistory = nil
      await releaseHiddenHistory(session)
    })
  }

  public func retainHistory(_ session: Session) {
    cancelDeferredRelease(of: session)
    session.releasesHistory = false
  }

  private func cancelDeferredRelease(of session: Session) {
    guard deferredHistory?.session === session else { return }

    deferredHistory?.release.cancel()
    deferredHistory = nil
  }

  private func releaseHiddenHistory(_ session: Session) async {
    // A subagent on screen reads its parent's transcript.
    guard session.releasesHistory, deferredHistory?.session !== session, session.live?.isRunning != true, session.opening == nil, !session.children.contains(where: { $0.agent != nil && $0.historyLoad != nil }) else { return }

    if session.transcriptFile == nil, !session.transcript.turns.isEmpty,
       let summary = await Self.summaries(of: [session.id], in: projectsDirectory).first,
       !Task.isCancelled, session.releasesHistory, session.live?.isRunning != true, session.opening == nil {
      apply(summary)
    }

    guard !Task.isCancelled, session.releasesHistory, deferredHistory?.session !== session, session.transcriptFile != nil, session.live?.isRunning != true, session.opening == nil else { return }

    session.historyLoad?.cancel()
    session.historyLoad = nil
    session.historyReader = nil
    session.historyGeneration += 1
    session.agentHistoryRevisions = []

    if !session.transcript.turns.isEmpty {
      session.unloadedHistory = (session.firstPrompt, session.lastTurnStatus, session.lastTurnStartedAt)
    }

    session.transcript = Transcript()

    if session.agent != nil, let parent = session.parent { await releaseHiddenHistory(parent) }
  }

  /// Adds the sessions other processes started since the last scan, marks the sessions another process has open,
  /// and re-reads the history of each one already read here whose transcript changed, or whose process went idle, busy or away.
  /// Call it when a file in `sessionsDirectory` or `projectsDirectory` changes, or a registered process exits.
  public func readOwners() async {
    await reconcileOwners(SessionRegistration.read(in: sessionsDirectory))
  }

  package func reconcileOwners(_ registrations: [SessionRegistration], cutOff: [String] = []) async {
    let owners = Dictionary(registrations.map { ($0.sessionId, $0.owner) }, uniquingKeysWith: { _, latest in latest })
    let missingFiles = (Array(owners.keys) + cutOff).filter { sessionsById[$0]?.transcriptFile == nil && sessionsById[$0]?.live?.isRunning != true }

    // A new session has no transcript until its first message, so it is looked for again on each call until one appears.
    if !missingFiles.isEmpty {
      let summaries = await Self.summaries(of: missingFiles, in: projectsDirectory).filter {
        sessionsById[$0.id]?.transcriptFile == nil && sessionsById[$0.id]?.live?.isRunning != true
      }

      if !summaries.isEmpty {
        summaries.forEach(apply)
        rebuild()
      }
    }

    for session in sessionsById.values {
      let wasOwned = session.owner != nil
      // This app's own processes register too.
      let owner = session.live?.isRunning == true ? nil : owners[session.id]

      if session.owner != owner { session.owner = owner }

      if wasOwned, owner == nil { stoppedSinceAgentRead.insert(session.id) }

      guard owner != nil || wasOwned, let file = session.transcriptFile else { continue }

      if let load = session.historyLoad {
        let generation = session.historyGeneration

        // A read still in flight finishes first. Whoever started it reports any failure.
        do {
          try await load.value
        } catch {}

        guard session.historyGeneration == generation, session.live?.isRunning != true else { continue }

        do {
          try await read(session, from: file).value
        } catch {
          log.error("Transcript \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        }
      }

      // An unopened transcript still follows the other process's activity and renames.
      let previousStamp = session.summaryStamp
      let currentOwner = session.owner
      guard let (summary, stamp) = await Self.changedOwnerSummary(of: file, owner: currentOwner, since: previousStamp),
            sessionsById[session.id] === session, session.transcriptFile == file, session.owner == currentOwner,
            session.summaryStamp == previousStamp, session.live?.isRunning != true else { continue }

      session.summaryStamp = stamp
      apply(summary)
    }

    await readAgents()

    for session in cutOff.compactMap({ sessionsById[$0] }) { onLeftoverStopped(session) }
  }

  /// Adds the subagents that sessions with a process started since the last read, and re-reads the ones that changed.
  private func readAgents() async {
    let stopped = stoppedSinceAgentRead
    stoppedSinceAgentRead = []
    let active = sessionsById.values.filter { $0.agent == nil && ($0.live?.isRunning == true || $0.owner != nil || stopped.contains($0.id)) }
    guard !active.isEmpty else { return }

    // Sessions started here have no transcript until their first turn; publishing it as soon as it is found lets search index them.
    let unfound = active.filter { $0.transcriptFile == nil }.map(\.id)

    if !unfound.isEmpty {
      for (id, file) in await Self.transcripts(of: unfound, in: projectsDirectory) where sessionsById[id]?.transcriptFile == nil { sessionsById[id]?.transcriptFile = file }
    }

    let folders = active.compactMap { session in session.transcriptFile.map { (id: session.id, folder: $0.deletingLastPathComponent()) } }
    let found = await Self.agents(of: folders, unchanged: agentStamps, callers: agentCallers)
    guard !found.isEmpty else { return }

    // An agent that only wrote more updates its own row; a new one, or one under a different parent, files sessions again.
    let refiles = found.contains { sessionsById[$0.summary.id] == nil || agentParents[$0.summary.id] != $0.parentId }

    for agent in found { apply(agent) }

    if refiles { rebuild() }
  }

  /// Reads when each session's last turn ended in the desktop app and whether it was on screen since. Call it again when the desktop
  /// app launches or quits, since the session it showed last counts as on screen only while it runs.
  public func readDesktop(appIsRunning: Bool) async {
    let (marks, reader) = await Self.readDesktop(desktopSessions, desktopSessionsDirectory, appIsRunning: appIsRunning)
    desktopSessions = reader
    desktopMarks = marks

    var parentsChanged = false

    for session in sessionsById.values where session.desktop != marks[session.id] {
      parentsChanged = parentsChanged || session.desktop?.parentId != marks[session.id]?.parentId
      session.desktop = marks[session.id]
    }

    if parentsChanged { rebuild() }
  }

  @concurrent
  private static func readDesktop(_ reader: DesktopSessions, _ directory: URL, appIsRunning: Bool) async -> ([String: DesktopMarks], DesktopSessions) {
    var reader = reader
    let marks = reader.read(directory, appIsRunning: appIsRunning)
    return (marks, reader)
  }

  /// Records that the session is on screen now. Saves only when it was unread.
  public func markRead(_ session: Session) throws {
    guard session.isUnread else { return }

    let now = Date.now
    try updateRecord(session.id) { $0.readAt = now }
    session.readAt = now
  }

  /// Reads the transcript into the session, leaving its last turn open while another process is busy with it.
  private func read(_ session: Session, from file: URL) -> Task<Void, any Error> {
    let isOpen = session.owner?.isBusy == true
    let isOwned = session.owner != nil
    let generation = session.historyGeneration
    let reader = session.historyReader ?? TranscriptHistoryReader()
    let previous = session.historyLoad
    let branch = session.branch
    let load = Task {
      do {
        let (transcript, reader) = try await Self.readHistory(reader, file, branch: branch, leavesLastTurnOpen: isOpen, keepsAgentsActive: isOwned)
        guard !Task.isCancelled, session.historyGeneration == generation else { return }

        session.historyReader = reader

        if let transcript {
          session.unloadedHistory = nil
          session.transcript = transcript
        }
      } catch {
        if session.historyGeneration == generation { session.historyLoad = previous }
        throw error
      }
    }

    session.historyLoad = load
    return load
  }

  /// Sets the app's title for a session; nil falls back to the CLI's.
  public func rename(_ session: Session, to title: String?) throws {
    try updateRecord(session.id) { $0.title = title }
    session.appTitle = title
  }

  /// Changes the settings a conversation's next launch passes, for one with no process running.
  public func changeSettings(of session: Session, _ change: (inout SessionSettings) -> Void) throws {
    var settings = session.settings
    change(&settings)
    try updateRecord(session.id) { $0.settings = settings }
    session.settings = settings
  }

  /// Archiving also marks the session read.
  public func setArchived(_ session: Session, _ isArchived: Bool) throws {
    let readAt = isArchived && session.isUnread ? Date.now : session.readAt
    try updateRecord(session.id) {
      $0.isArchived = isArchived
      $0.readAt = readAt
    }

    session.isArchived = isArchived
    session.readAt = readAt
  }

  public func setPinned(_ session: Session, _ isPinned: Bool) throws {
    try updateRecord(session.id) { $0.isPinned = isPinned }
    session.isPinned = isPinned
  }

  /// Saves the records with one changed, and keeps the change only once the save succeeds, so a failed save never reaches disk later.
  private func updateRecord(_ id: String, _ change: (inout Record) -> Void) throws {
    var proposed = records
    change(&proposed[id, default: Record()])
    try save(proposed)
    records = proposed
  }

  // MARK: Folders

  /// Adds a folder to `project`, after its others.
  @discardableResult
  public func createFolder(in project: Project, named name: String) throws -> SessionFolder {
    let folder = SessionFolder(id: UUID().uuidString.lowercased(), name: name)
    try changeFolders(of: project) { $0.append(folder) }
    return folder
  }

  public func renameFolder(_ id: String, in project: Project, to name: String) throws {
    try changeFolders(of: project) { folders in
      if let index = folders.firstIndex(where: { $0.id == id }) { folders[index].name = name }
    }
  }

  /// Removes the folder from `project`; the sessions in it go back to being unfiled. When the sessions fail to save, the folder is put
  /// back, so a failure leaves both as they were.
  public func deleteFolder(_ id: String, in project: Project) throws {
    let before = project.folders
    try changeFolders(of: project) { $0.removeAll { $0.id == id } }

    do {
      try setFolder(nil, for: project.sessions.filter { $0.folderId == id })
    } catch {
      do {
        try changeFolders(of: project) { $0 = before }
      } catch let restoreError {
        log.error("Deleted folder not restored: \(restoreError.localizedDescription, privacy: .public)")
      }
      throw error
    }
  }

  /// Puts a deleted folder back at `index` among the project's folders, as Undo Delete Folder does.
  public func restoreFolder(_ folder: SessionFolder, at index: Int, in project: Project) throws {
    try changeFolders(of: project) { folders in
      guard !folders.contains(where: { $0.id == folder.id }) else { return }

      folders.insert(folder, at: min(index, folders.count))
    }
  }

  /// The project at `path`, made when no session has filed one there yet, so it can hold folders before its first conversation.
  public func project(at path: URL) -> Project {
    let path = path.standardizedFileURL
    if let project = projects.first(where: { $0.path.standardizedFileURL == path }) { return project }

    let project = Project(path: path)
    projects.append(project)
    return project
  }

  /// Files `sessions` in the folder `id`, unpinning them so they list in it, or takes them out of their folder when nil.
  public func setFolder(_ id: String?, for sessions: [Session]) throws {
    guard !sessions.isEmpty else { return }

    var proposed = records

    for session in sessions {
      proposed[session.id, default: Record()].folderId = id
      if id != nil { proposed[session.id, default: Record()].isPinned = false }
    }

    try save(proposed)
    records = proposed

    for session in sessions {
      session.folderId = id
      if id != nil { session.isPinned = false }
    }
  }

  /// Nests `sessions` under `parent`, unpinning them so they list under it, or makes them top-level conversations when nil. A link
  /// from the Claude app or an Agent call still applies when nil.
  public func setParent(_ parent: Session?, for sessions: [Session]) throws {
    guard !sessions.isEmpty else { return }

    var proposed = records

    for session in sessions {
      proposed[session.id, default: Record()].parentId = parent?.id
      if parent != nil { proposed[session.id, default: Record()].isPinned = false }
    }

    try save(proposed)
    records = proposed
    rebuild()
  }

  /// Saves `folders.json` with the project's folders changed, and keeps the change only once the save succeeds.
  private func changeFolders(of project: Project, _ change: (inout [SessionFolder]) -> Void) throws {
    loadFolders()
    if let foldersError { throw foldersError }

    var changed = folders[project.path.path] ?? []
    change(&changed)
    var proposed = folders
    proposed[project.path.path] = changed.isEmpty ? nil : changed
    try FileManager.default.createDirectory(at: foldersURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(proposed).write(to: foldersURL, options: .atomic)
    folders = proposed
    project.folders = changed
  }

  private func loadFolders() {
    do {
      folders = try JSONDecoder().decode([String: [SessionFolder]].self, from: Data(contentsOf: foldersURL))
      foldersError = nil
    } catch CocoaError.fileReadNoSuchFile {
      folders = [:]
      foldersError = nil
    } catch {
      log.error("Folders not read, saving is off: \(error.localizedDescription, privacy: .public)")
      foldersError = error
    }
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
    options.permissionMode = session.settings.permissionMode
    let confine = confinement(session.workingDirectory)
    let notesFolder = confine == nil ? notesFolder(for: session.workingDirectory) : nil
    options.appendSystemPrompt = appendSystemPrompt(notesFolder)

    if let notesFolder { options.extraArguments += ["--add-dir", notesFolder.path] }

    options.promptSuggestions = promptSuggestions
    options.agentProgressSummaries = true

    if let custom = session.customModel {
      guard let server = try modelServers.server(custom.serverId) else { throw CustomModelLaunch.Failure.serverMissing(custom) }

      let model = try modelServers.cachedModels(of: server.id)?.first { $0.id == custom.modelId }
      try CustomModelLaunch.apply(to: &options, server: server, model: model, modelId: custom.modelId, apiKey: ModelServerStore.apiKey(for: server.id))
    }

    configure(&options)
    confine?(&options)
    return options
  }

  private func makeLive(_ options: SessionOptions, _ session: Session) -> LiveSession {
    // A lean custom-model launch gets none of this app's tools, to keep a small context free.
    let served = options.environment["CLAUDE_CODE_SIMPLE"] == "1" ? [] : hostServers(session)
    let isCustom = session.customModel != nil
    let live = LiveSession(options: options, session: session, hostServers: served, onPlanUsage: { [weak self] usage in
      // A custom model's CLI reports no plan limits, and its totals are not Claude usage.
      guard let self, !isCustom else { return }

      planUsage = usage
      // The balance is an HTTP read of its own, so it is read at most once a minute and only while credits are on.
      let readBalance = usage.credits != nil && balanceReadAt.map { Date.now.timeIntervalSince($0) > 60 } != false

      if readBalance { balanceReadAt = .now }

      if usage.credits == nil { creditBalance = nil }

      Task { [weak self] in
        var balance = self?.creditBalance

        if readBalance {
          do {
            balance = try await PrepaidCredits.balance()
          } catch {
            balance = nil
            log.error("Credit balance not read: \(error.localizedDescription, privacy: .public)")
          }

          self?.creditBalance = balance
        }

        let recorded = usage.credits == nil ? nil : balance
        await Task.detached {
          do {
            try UsageHistory.record(usage, balance: recorded)
          } catch {
            log.error("Usage history not written: \(error.localizedDescription, privacy: .public)")
          }
        }.value
      }
    }) { [weak self] session in
      // A pick still in flight when `close` forgot a blank session must not bring its record back.
      guard let self, sessionsById[session.id] != nil else { return }

      try updateRecord(session.id) { record in
        record.settings = session.settings
        record.turnEndedAt = session.turnEndedAt
      }
    }

    live.onExit = { [weak self] session in
      self?.stoppedSinceAgentRead.insert(session.id)
      Task { await self?.releaseHiddenHistory(session) }
    }
    return live
  }

  private func forget(_ session: Session) throws {
    sessionsById[session.id] = nil
    rebuild()
    guard records[session.id] != nil else { return }

    var kept = records
    kept[session.id] = nil
    try save(kept)
    records = kept
  }

  /// Files every session under its project, applies records and links subsessions to their parents.
  private func rebuild() {
    let existing = Dictionary(uniqueKeysWithValues: projects.map { ($0.path, $0) })
    let parentIds = sessionsById.compactMapValues { records[$0.id]?.parentId ?? $0.desktop?.parentId ?? agentParents[$0.id] }
    var grouped: [URL: [Session]] = [:]
    var children: [String: [Session]] = [:]

    for session in sessionsById.values {
      let record = records[session.id]
      session.appTitle = record?.title
      session.isArchived = record?.isArchived ?? false
      session.isPinned = record?.isPinned ?? false
      session.folderId = record?.folderId
      session.settings = record?.settings ?? SessionSettings()
      session.customModel = record?.customModel
      session.readAt = record?.readAt
      session.turnEndedAt = record?.turnEndedAt
      session.branch = record?.branch
      session.parent = nil

      if let parentId = parentIds[session.id], let parent = sessionsById[parentId] {
        var seen = Set<String>()
        var ancestor: String? = parentId

        while let id = ancestor, id != session.id, seen.insert(id).inserted { ancestor = parentIds[id] }

        if ancestor != session.id {
          session.parent = parent
          children[parentId, default: []].append(session)
        }
      }

      let worktree = Self.worktree(of: session.workingDirectory)
      session.worktree = worktree?.name
      grouped[project(of: session.workingDirectory), default: []].append(session)
    }

    // Lists of objects wake their observers on every assignment, even an equal one, so only changed lists are assigned.
    for session in sessionsById.values {
      let found = children[session.id] ?? []
      if !Self.same(session.children, found) { session.children = found }
    }

    // A project keeps its folders after its last transcript goes.
    // Matched by path string, since URL equality counts a trailing slash and would make a second project for the same folder.
    let groupedPaths = Set(grouped.keys.map(\.path))

    for path in folders.keys.map({ URL(filePath: $0).standardizedFileURL }) where !groupedPaths.contains(path.path) { grouped[path] = [] }

    let filed = grouped.map { path, sessions in
      let project = existing[path] ?? Project(path: path)
      if !Self.same(project.sessions, sessions) { project.sessions = sessions }
      let projectFolders = folders[path.path] ?? []
      if project.folders != projectFolders { project.folders = projectFolders }
      for session in sessions { session.project = project }
      return project
    }

    if !Self.same(projects, filed) { projects = filed }
  }

  private static func same<Item: Identifiable>(_ lhs: [Item], _ rhs: [Item]) -> Bool { lhs.count == rhs.count && Set(lhs.map(\.id)) == Set(rhs.map(\.id)) }

  private func save(_ proposed: [String: Record]) throws {
    if let recordsError { throw recordsError }

    try FileManager.default.createDirectory(at: recordsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(proposed).write(to: recordsURL, options: .atomic)
  }

  /// The folder name the desktop app gives a session started on "This computer": `scratch-2026-11-26-0b4522`.
  private static let scratchName = /scratch-\d{4}-\d{2}-\d{2}-[0-9a-f]{6}/

  /// Splits `<project>/.claude/worktrees/<name>[/...]` into the project and the worktree name.
  nonisolated static func worktree(of directory: URL) -> (project: URL, name: String)? {
    let components = directory.standardizedFileURL.pathComponents
    guard let index = components.firstIndex(of: ".claude"), index + 2 < components.count, components[index + 1] == "worktrees" else { return nil }
    return (URL(filePath: NSString.path(withComponents: Array(components[..<index])), directoryHint: .isDirectory), components[index + 2])
  }

  @concurrent
  private static func readHistory(_ reader: TranscriptHistoryReader, _ file: URL, branch: String?, leavesLastTurnOpen: Bool, keepsAgentsActive: Bool) async throws -> (Transcript?, TranscriptHistoryReader) {
    var reader = reader
    let transcript = try reader.read(file, branch: branch, leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive)
    return (transcript, reader)
  }

  @concurrent
  private static func history(of file: URL, through messageId: String) async throws -> Transcript { try TranscriptHistoryReader.read(file, through: messageId) }

  @concurrent
  private static func latestHistory(of file: URL) async throws -> Transcript {
    var reader = TranscriptHistoryReader()
    return try reader.read(file, leavesLastTurnOpen: false, keepsAgentsActive: false) ?? Transcript()
  }

  @concurrent
  private static func changedOwnerSummary(of file: URL, owner: SessionOwner?, since previous: HistoryStamp?) async -> (TranscriptSummary, HistoryStamp)? {
    let attributes: [FileAttributeKey: Any]

    do {
      attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Transcript \(file.path, privacy: .public) not stamped: \(error.localizedDescription, privacy: .public)")
      return nil
    }

    let stamp = HistoryStamp(modified: attributes[.modificationDate] as? Date, size: (attributes[.size] as? NSNumber)?.intValue, leavesTurnOpen: owner?.isBusy == true, isOwned: owner != nil)
    guard stamp != previous, let summary = await Self.summary(of: file) else { return nil }

    return (summary, stamp)
  }

  @concurrent
  private static func summary(of file: URL) async -> TranscriptSummary? {
    do {
      return try TranscriptSummary.read(file)
    } catch CocoaError.fileNoSuchFile {
      return nil
    } catch {
      log.error("Transcript \(file.path, privacy: .public) not summarized: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Adds the sessions whose transcripts appeared since the last scan with no process registered for them, such as a short `claude -p`
  /// run that came and went between two reads. Only a project folder whose date moved, as it does when it gains a file, is listed.
  public func discoverTranscripts() async {
    // Transcripts the last reload could not read are not tried again on every change.
    let known = Set(sessionsById.keys).union(unreadable.map { $0.deletingPathExtension().lastPathComponent })
    let (found, stamps) = await Self.unknownTranscripts(in: projectsDirectory, since: folderStamps, known: known)
    var added = false

    for (folder, files) in found {
      var complete = true

      for file in files {
        // A transcript just created can have no complete line yet; its folder is listed again next time.
        guard let summary = await Self.summary(of: file) else {
          complete = false
          continue
        }

        if sessionsById[summary.id] == nil {
          apply(summary)
          added = true
        }
      }

      if complete { folderStamps[folder] = stamps[folder] }
    }

    for (folder, stamp) in stamps where found[folder] == nil { folderStamps[folder] = stamp }

    if added { rebuild() }
  }

  /// The transcripts, by folder, of sessions not in `known`, in the project folders whose dates differ from `stamps`, and every folder's
  /// date.
  @concurrent
  private static func unknownTranscripts(in directory: URL, since stamps: [URL: Date], known: Set<String>) async -> ([URL: [URL]], [URL: Date]) {
    let files = FileManager.default
    var found: [URL: [URL]] = [:]
    var dates: [URL: Date] = [:]
    var folders: [URL] = []

    do {
      folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: .skipsHiddenFiles)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Projects \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    for folder in folders {
      do {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
        guard values.isDirectory == true, let date = values.contentModificationDate else { continue }

        dates[folder] = date
        guard stamps[folder] != date else { continue }

        let unknown = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" && !known.contains($0.deletingPathExtension().lastPathComponent) }

        if !unknown.isEmpty { found[folder] = unknown }
      } catch {
        log.error("Project \(folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
      }
    }

    return (found, dates)
  }

  /// The summaries of the given sessions' transcripts, for those that have one yet.
  @concurrent
  private static func summaries(of ids: [String], in directory: URL) async -> [TranscriptSummary] {
    await transcripts(of: ids, in: directory).values.compactMap { file in
      do {
        return try TranscriptSummary.read(file)
      } catch {
        log.error("Transcript \(file.path, privacy: .public) not summarized: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  /// The transcript of each of the given sessions that has one yet, by id, looked for in every project folder.
  @concurrent
  private static func transcripts(of ids: [String], in directory: URL) async -> [String: URL] {
    var folders: [URL] = []

    do {
      folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Projects \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    let found = ids.compactMap { id in folders.lazy.map { $0.appending(path: "\(id).jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }.map { (id, $0) } }
    return Dictionary(found, uniquingKeysWith: { first, _ in first })
  }

  /// The subagents of the given sessions, each in its transcript's folder, whose transcript or meta changed since the dates in `unchanged`.
  @concurrent
  private static func agents(of sessions: [(id: String, folder: URL)], unchanged: [String: Date], callers: [String: AgentSummary.Caller]) async -> [AgentSummary] {
    sessions.flatMap { session -> [AgentSummary] in
      do {
        return try AgentSummary.read(of: session.id, in: session.folder, unchanged: unchanged, callers: callers).summaries
      } catch {
        log.error("Subagents for \(session.id, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
        return []
      }
    }
  }

  @concurrent
  /// The readable transcripts, their subagents, the ones that failed to read, the id of every transcript file, readable or not, and the
  /// folders that failed to list.
  private static func scan(_ directory: URL, cache: URL?) async throws -> ([TranscriptSummary], [AgentSummary], [URL], Set<String>, [URL]) {
    let files = FileManager.default
    var unlisted: [URL] = []
    var transcripts: [URL] = []

    for folder in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
      var isFolder: ObjCBool = false
      guard files.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { continue }

      do {
        transcripts += try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
      } catch {
        log.error("Project \(folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
        unlisted.append(folder)
      }
    }

    let cached = cache.map(TranscriptSummaryCache.load) ?? [:]

    return await withTaskGroup(of: (URL, Result<TranscriptSummaryCache.Read, any Error>, Result<AgentSummary.Scan, any Error>).self) { group in
      var summaries: [TranscriptSummary] = []
      var agents: [AgentSummary] = []
      var unreadable: [URL] = []
      var entries: [String: TranscriptSummaryCache.Entry] = [:]
      var onDisk = Set(transcripts.map { $0.deletingPathExtension().lastPathComponent })

      for file in transcripts {
        group.addTask {
          let agents = Result { try AgentSummary.read(of: file.deletingPathExtension().lastPathComponent, in: file.deletingLastPathComponent(), unchanged: [:]) }
          let summary: Result<TranscriptSummaryCache.Read, any Error> = Result {
            if cache == nil { return (try TranscriptSummary.read(file), nil) }

            return try TranscriptSummaryCache.read(file, cached: cached[file.path])
          }
          return (file, summary, agents)
        }
      }

      for await (file, result, found) in group {
        switch found {
        case .success(let scan):
          agents += scan.summaries
          onDisk.formUnion(scan.ids)
          unreadable += scan.unreadable
        case .failure(let error):
          let directory = AgentSummary.directory(of: file.deletingPathExtension().lastPathComponent, in: file.deletingLastPathComponent())
          log.error("Subagents \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
          unlisted.append(directory)
        }

        switch result {
        case .success(let read):
          if let summary = read.summary { summaries.append(summary) }

          entries[file.path] = read.entry
        case .failure: unreadable.append(file)
        }
      }

      if let cache, !Task.isCancelled, entries != cached { TranscriptSummaryCache.save(entries, to: cache) }

      return (summaries, agents, unreadable, onDisk, unlisted)
    }
  }
}
