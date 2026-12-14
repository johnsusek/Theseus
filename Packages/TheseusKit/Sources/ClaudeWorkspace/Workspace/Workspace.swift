import ClaudeEngine
import Foundation

/// Every project and session the CLI has on disk, plus what only this app knows about them:
/// subsession links, titles set here, the archived and pinned flags and each session's settings, kept in `records.json`.
/// Subagents are sessions too, filed under the session or agent that started them.
@MainActor @Observable
public final class Workspace {
  /// In no particular order.
  public private(set) var projects: [Project] = []
  /// Transcripts that failed to read on the last `reload`.
  public private(set) var unreadable: [URL] = []
  /// The account's plan limits, as the live session that read them last reported.
  public private(set) var planUsage: PlanUsage?

  @ObservationIgnored public let projectsDirectory: URL
  /// Where every running CLI registers itself as `<pid>.json`.
  @ObservationIgnored public let sessionsDirectory: URL
  @ObservationIgnored public let recordsURL: URL
  /// The Scratch project. Sessions run in any `scratch-<date>-<hex>` folder, such as the desktop app's "This computer" sessions, file
  /// under it, and `start(in:)` makes it on first use.
  @ObservationIgnored public let scratchDirectory: URL
  /// The desktop app's `claude-code-sessions` folder, whose focus times say which sessions were read there.
  @ObservationIgnored public let desktopSessionsDirectory: URL
  /// The CLI live sessions run. Nil finds `claude` on the login shell's PATH.
  @ObservationIgnored public let installation: ClaudeInstallation?
  /// The in-process MCP servers each live session serves to its CLI.
  @ObservationIgnored public var hostServers: @MainActor (Session) -> [HostServer] = { _ in [] }
  /// Added to every session's system prompt.
  @ObservationIgnored public var appendSystemPrompt: String?
  /// Whether launches ask for a suggested next prompt after each turn. Applies from a session's next start or resume.
  @ObservationIgnored public var promptSuggestions = false
  /// Called with each session whose turn was cut off when `readOwners` stopped a process an earlier launch of this app left running.
  @ObservationIgnored public var onLeftoverStopped: @MainActor (Session) -> Void = { _ in }
  @ObservationIgnored private var sessionsById: [String: Session] = [:]
  @ObservationIgnored private var records: [String: Record] = [:]
  @ObservationIgnored private var desktopSessions = DesktopSessions()
  @ObservationIgnored private var desktopMarks: [String: DesktopMarks] = [:]
  /// Each subagent's parent: the session, or the agent, whose Agent call started it.
  @ObservationIgnored private var agentParents: [String: String] = [:]
  /// When each subagent's transcript or meta last changed, as last read.
  @ObservationIgnored private var agentStamps: [String: Date] = [:]

  private struct Record: Codable {
    var parentId: String?
    var title: String?
    var isArchived = false
    var isPinned = false
    var settings: SessionSettings?
    var readAt: Date?
    var turnEndedAt: Date?
  }

  /// The CLI's folder: `$CLAUDE_CONFIG_DIR`, or `~/.claude`.
  nonisolated public static let configDirectory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".claude")

  /// `projectsDirectory` and `sessionsDirectory` default to `projects` and `sessions` in `$CLAUDE_CONFIG_DIR`, or in `~/.claude`.
  public init(recordsDirectory: URL, projectsDirectory: URL? = nil, sessionsDirectory: URL? = nil, desktopSessionsDirectory: URL? = nil, installation: ClaudeInstallation? = nil) {
    self.projectsDirectory = projectsDirectory ?? Self.configDirectory.appending(path: "projects")
    self.sessionsDirectory = sessionsDirectory ?? Self.configDirectory.appending(path: "sessions")
    self.recordsURL = recordsDirectory.appending(path: "records.json")
    self.scratchDirectory = recordsDirectory.appending(path: "Scratch", directoryHint: .isDirectory).standardizedFileURL
    self.desktopSessionsDirectory = desktopSessionsDirectory ?? URL.applicationSupportDirectory.appending(path: "Claude/claude-code-sessions")
    self.installation = installation
  }

  public func session(_ id: String) -> Session? { sessionsById[id] }

  /// Rescans the transcripts and reloads `records.json`. Session objects keep their identity across reloads.
  public func reload() async throws {
    records = FileManager.default.fileExists(atPath: recordsURL.path) ? try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: recordsURL)) : [:]
    let known = Set(sessionsById.keys)
    let (summaries, agents, unreadable, onDisk) = try await Self.scan(projectsDirectory)
    self.unreadable = unreadable
    // `readOwners` can add a session whose transcript appeared after the scan listed the folders; it stays, with its record.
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

    // A session started here has no transcript until its first turn, so live ones stay until `close` drops them.
    sessionsById = sessionsById.filter { seen.contains($0.key) || added.contains($0.key) || $0.value.live != nil }

    // A session that was given settings and then never ran, in an app that quit without closing it, left a record and no transcript.
    let kept = records.filter { onDisk.contains($0.key) || seen.contains($0.key) || added.contains($0.key) || sessionsById[$0.key]?.live != nil }

    if kept.count < records.count {
      records = kept
      try save()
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
    session.summarizedLastMessageAt = summary.lastMessageAt
    session.closing = summary.closing
    session.desktop = desktopMarks[summary.id]
    sessionsById[summary.id] = session
  }

  private func apply(_ found: AgentSummary) {
    apply(found.summary)
    let session = sessionsById[found.summary.id]
    session?.agent = found.agent
    session?.customTitle = found.description
    agentParents[found.summary.id] = found.parentId
    agentStamps[found.summary.id] = found.stamp
  }

  /// Starts a new session in `directory`, as a subsession of `parent` when given, with `settings` as its first picks.
  public func start(in directory: URL, parent: Session? = nil, settings: SessionSettings = SessionSettings(), configure: (inout SessionOptions) -> Void = { _ in }) async throws -> Session {
    if directory.standardizedFileURL == scratchDirectory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    let session = Session(id: UUID().uuidString.lowercased(), workingDirectory: directory, updatedAt: .now)
    session.createdAt = .now
    session.settings = settings
    var options = launchOptions(for: session, configure)
    options.sessionId = session.id

    if parent != nil || settings != SessionSettings() {
      records[session.id] = Record(parentId: parent?.id, settings: settings)

      do {
        try save()
      } catch {
        records[session.id] = nil
        throw error
      }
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

  /// Starts a new session holding `source`'s conversation up to and including the message `messageId`, with that history read.
  public func fork(_ source: Session, at messageId: String, configure: (inout SessionOptions) -> Void = { _ in }) async throws -> Session {
    guard let file = await transcriptFile(of: source) else { throw EngineError.forkPointMissing(messageId: messageId) }

    let history = try await Self.history(of: file, through: messageId)
    let session = try await start(in: source.workingDirectory, settings: source.settings) {
      configure(&$0)
      $0.resume = file.deletingPathExtension().lastPathComponent
      $0.forkSession = true
      $0.resumeSessionAt = messageId
    }
    session.forkedFrom = source
    session.transcript = history
    session.live?.seedTasks()
    return session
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
  public func open(_ session: Session, configure: (inout SessionOptions) -> Void = { _ in }) async throws -> LiveSession {
    if let opening = session.opening { return try await opening.value }
    if let live = session.live, live.isRunning { return live }

    if let owner = session.owner { throw EngineError.openElsewhere(pid: owner.pid) }

    var options = launchOptions(for: session, configure)
    options.resume = session.id

    let opening = Task {
      try await loadHistory(session)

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

  /// Reads the session's transcript from disk the first time it is called. `open` calls it before resuming.
  /// A caller that comes while the read is in flight waits for it, so a later read never replaces turns added since.
  public func loadHistory(_ session: Session) async throws {
    if let load = session.historyLoad { return try await load.value }

    // A subagent's transcript is its part of its parent's, which keeps it current from then on.
    if let agent = session.agent, let parent = session.parent {
      try await loadHistory(parent)
      guard session.historyLoad == nil else { return }

      session.historyLoad = Task {}
      session.unloadedHistory = nil
      session.transcript = parent.transcript.agentTranscript(agent.toolUseId) ?? Transcript()
      return
    }

    guard let file = session.transcriptFile else { return }

    try await read(session, from: file).value
  }

  /// Drops the decoded history of a conversation that is off screen and can be loaded from disk again.
  public func releaseHistory(_ session: Session) async {
    guard !Task.isCancelled else { return }

    session.releasesHistory = true
    await releaseHiddenHistory(session)
  }

  public func retainHistory(_ session: Session) {
    session.releasesHistory = false
  }

  private func releaseHiddenHistory(_ session: Session) async {
    // A subagent on screen reads its parent's transcript.
    guard session.releasesHistory, session.live?.isRunning != true, session.opening == nil, !session.children.contains(where: { $0.agent != nil && $0.historyLoad != nil }) else { return }

    if session.transcriptFile == nil, !session.transcript.turns.isEmpty,
       let summary = await Self.summaries(of: [session.id], in: projectsDirectory).first,
       !Task.isCancelled, session.releasesHistory, session.live?.isRunning != true, session.opening == nil {
      apply(summary)
    }

    guard !Task.isCancelled, session.releasesHistory, session.transcriptFile != nil, session.live?.isRunning != true, session.opening == nil else { return }

    session.historyLoad?.cancel()
    session.historyLoad = nil
    session.historyReader = nil
    session.historyGeneration += 1

    if !session.transcript.turns.isEmpty {
      session.unloadedHistory = (session.firstPrompt, session.lastTurnStatus, session.lastTurnStartedAt)
    }

    session.summarizedLastMessageAt = session.lastMessageAt
    session.transcript = Transcript()

    if session.agent != nil, let parent = session.parent { await releaseHiddenHistory(parent) }
  }

  /// Adds the sessions other processes started since the last scan, marks the sessions another process has open,
  /// and re-reads the history of each one already read here whose transcript changed, or whose process went idle, busy or away.
  /// Call it when a file in `sessionsDirectory` or `projectsDirectory` changes, or a registered process exits.
  public func readOwners() async {
    let (owners, cutOff) = await Self.owners(in: sessionsDirectory)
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

      guard owner != nil || wasOwned, let file = session.transcriptFile else { continue }

      // A session not read here still follows the other process's activity and renames, which its row and the Updated filter show.
      guard let load = session.historyLoad else {
        let stamp = Self.stamp(file, of: session)

        if stamp != session.summaryStamp, let summary = await Self.summary(of: file) {
          session.summaryStamp = stamp
          apply(summary)
        }

        continue
      }

      // A read still in flight finishes first, so two reads never race.
      let generation = session.historyGeneration

      // A failed read in flight is reported to whoever started it.
      do {
        try await load.value
      } catch {}

      guard session.historyGeneration == generation, session.live?.isRunning != true else { continue }

      do {
        try await read(session, from: file).value
      } catch {
        log.error("Transcript \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      }

      // The other process can rename the session while it runs.
      let stamp = Self.stamp(file, of: session)

      if stamp != session.summaryStamp, let summary = await Self.summary(of: file) {
        session.summaryStamp = stamp
        apply(summary)
      }
    }

    await readAgents()

    for session in cutOff.compactMap({ sessionsById[$0] }) { onLeftoverStopped(session) }
  }

  /// Adds the subagents that sessions with a process started since the last read, and re-reads the ones that changed.
  private func readAgents() async {
    // A process this app ran counts after it exits, since the CLI marks its last agents finished as it goes.
    let active = sessionsById.values.filter { $0.agent == nil && ($0.live != nil || $0.owner != nil) }.map(\.id)
    guard !active.isEmpty else { return }

    let found = await Self.agents(of: active, in: projectsDirectory, unchanged: agentStamps)
    guard !found.isEmpty else { return }

    for agent in found { apply(agent) }

    rebuild()
  }

  /// Reads when each session's last turn ended in the desktop app and whether it was on screen since.
  public func readDesktop() async {
    let (marks, reader) = await Self.readDesktop(desktopSessions, desktopSessionsDirectory)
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
  private static func readDesktop(_ reader: DesktopSessions, _ directory: URL) async -> ([String: DesktopMarks], DesktopSessions) {
    var reader = reader
    let marks = reader.read(directory)
    return (marks, reader)
  }

  /// Records that the session is on screen now. Saves only when it was unread.
  public func markRead(_ session: Session) throws {
    guard session.isUnread else { return }

    session.readAt = .now
    records[session.id, default: Record()].readAt = session.readAt
    try save()
  }

  /// Reads the transcript into the session, leaving its last turn open while another process is busy with it.
  private func read(_ session: Session, from file: URL) -> Task<Void, any Error> {
    let isOpen = session.owner?.isBusy == true
    let isOwned = session.owner != nil
    let generation = session.historyGeneration
    let reader = session.historyReader ?? TranscriptHistoryReader()
    let previous = session.historyLoad
    let load = Task {
      do {
        let (transcript, reader) = try await Self.readHistory(reader, file, leavesLastTurnOpen: isOpen, keepsAgentsActive: isOwned)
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

  private static func stamp(_ file: URL, of session: Session) -> HistoryStamp {
    var attributes: [FileAttributeKey: Any] = [:]

    do {
      attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Transcript \(file.path, privacy: .public) not stamped: \(error.localizedDescription, privacy: .public)")
    }

    return HistoryStamp(modified: attributes[.modificationDate] as? Date, size: (attributes[.size] as? NSNumber)?.intValue, leavesTurnOpen: session.owner?.isBusy == true, isOwned: session.owner != nil)
  }

  /// Sets the app's title for a session; nil falls back to the CLI's.
  public func rename(_ session: Session, to title: String?) throws {
    records[session.id, default: Record()].title = title
    session.appTitle = title
    try save()
  }

  /// Changes the settings a conversation's next launch passes, for one with no process running.
  public func changeSettings(of session: Session, _ change: (inout SessionSettings) -> Void) throws {
    change(&session.settings)
    records[session.id, default: Record()].settings = session.settings
    try save()
  }

  public func setArchived(_ session: Session, _ isArchived: Bool) throws {
    records[session.id, default: Record()].isArchived = isArchived
    session.isArchived = isArchived
    try save()
  }

  public func setPinned(_ session: Session, _ isPinned: Bool) throws {
    records[session.id, default: Record()].isPinned = isPinned
    session.isPinned = isPinned
    try save()
  }

  /// `--resume` restores none of the session's settings, so every launch passes them again.
  /// Fast mode has no flag; `LiveSession.start` turns it on.
  private func launchOptions(for session: Session, _ configure: (inout SessionOptions) -> Void) -> SessionOptions {
    var options = SessionOptions(workingDirectory: session.workingDirectory)
    options.installation = installation
    options.replayUserMessages = true
    // The CLI writes `task_summary` and `post_turn_summary` frames only for the desktop app's entrypoint.
    options.environment["CLAUDE_CODE_ENTRYPOINT"] = "claude-desktop"
    options.environment[Self.hostMarker.key] = Self.hostMarker.value
    options.model = session.settings.model
    options.effort = session.settings.effort
    options.permissionMode = session.settings.permissionMode
    options.appendSystemPrompt = appendSystemPrompt
    options.promptSuggestions = promptSuggestions
    options.agentProgressSummaries = true
    configure(&options)
    return options
  }

  private func makeLive(_ options: SessionOptions, _ session: Session) -> LiveSession {
    let live = LiveSession(options: options, session: session, hostServers: hostServers(session), onPlanUsage: { [weak self] usage in
      self?.planUsage = usage

      Task.detached {
        do {
          try UsageHistory.record(usage)
        } catch {
          log.error("Usage history not written: \(error.localizedDescription, privacy: .public)")
        }
      }
    }) { [weak self] session in
      // A pick still in flight when `close` forgot a blank session must not bring its record back.
      guard let self, sessionsById[session.id] != nil else { return }

      records[session.id, default: Record()].settings = session.settings
      records[session.id, default: Record()].turnEndedAt = session.turnEndedAt
      try save()
    }

    live.onExit = { [weak self] session in
      Task { await self?.releaseHiddenHistory(session) }
    }
    return live
  }

  private func forget(_ session: Session) throws {
    sessionsById[session.id] = nil
    rebuild()
    if records.removeValue(forKey: session.id) != nil { try save() }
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
      session.settings = record?.settings ?? SessionSettings()
      session.readAt = record?.readAt
      session.turnEndedAt = record?.turnEndedAt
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
      let isScratch = session.workingDirectory.pathComponents.contains { $0.wholeMatch(of: Self.scratchName) != nil }
      grouped[isScratch ? scratchDirectory : worktree?.project ?? session.workingDirectory.standardizedFileURL, default: []].append(session)
    }

    for session in sessionsById.values {
      session.children = children[session.id] ?? []
    }

    projects = grouped.map { path, sessions in
      let project = existing[path] ?? Project(path: path)
      project.sessions = sessions
      for session in sessions { session.project = project }
      return project
    }
  }

  private func save() throws {
    try FileManager.default.createDirectory(at: recordsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(records).write(to: recordsURL, options: .atomic)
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
  private static func readHistory(_ reader: TranscriptHistoryReader, _ file: URL, leavesLastTurnOpen: Bool, keepsAgentsActive: Bool) async throws -> (Transcript?, TranscriptHistoryReader) {
    var reader = reader
    let transcript = try reader.read(file, leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive)
    return (transcript, reader)
  }

  @concurrent
  private static func history(of file: URL, through messageId: String) async throws -> Transcript { try TranscriptHistoryReader.read(file, through: messageId) }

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

  /// Marks the CLIs this app launches, so a later launch can find the ones an app that crashed or was force quit left running.
  private nonisolated static let hostMarker = (key: "THESEUS_HOST", value: "1")

  /// The sessions running CLIs have registered, by session id, and the sessions whose turn was cut off by stopping a CLI an earlier
  /// launch of this app left running. A process that crashed leaves its file behind, so only live pids count.
  @concurrent
  private static func owners(in directory: URL) async -> ([String: SessionOwner], cutOff: [String]) {
    struct Entry: Decodable {
      let pid: Int32
      let sessionId: String
      let status: String?
      let entrypoint: String?
      /// Milliseconds since 1970.
      let startedAt: Double?
    }

    var files: [URL] = []

    do {
      files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Sessions \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    var owners: [String: SessionOwner] = [:]
    var cutOff: [String] = []

    for file in files where file.pathExtension == "json" {
      let entry: Entry

      // A CLI removes its file as it exits, and may be partway through writing it.
      do {
        entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: file))
      } catch {
        continue
      }

      guard kill(entry.pid, 0) == 0 || errno == EPERM else { continue }

      // A crashed CLI's file outlives it, and its pid can later go to an unrelated process, which started after the CLI registered.
      if let registered = entry.startedAt, let started = startTime(of: entry.pid), started.timeIntervalSince1970 * 1000 > registered + 2000 { continue }

      // No app can talk to a leftover, so it is stopped like a quit stops it, and its turn resumes in a process of this launch.
      if isLeftover(entry.pid) {
        await stop(entry.pid)
        if entry.status ?? "idle" != "idle" { cutOff.append(entry.sessionId) }
        continue
      }

      owners[entry.sessionId] = SessionOwner(pid: entry.pid, status: entry.status ?? "idle", entrypoint: entry.entrypoint)
    }

    return (owners, cutOff)
  }

  /// Whether `pid` is a CLI this app launched whose app is gone, which leaves launchd as its parent.
  private nonisolated static func isLeftover(_ pid: Int32) -> Bool {
    var info = kinfo_proc()
    var infoSize = MemoryLayout<kinfo_proc>.stride
    var infoMib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&infoMib, u_int(infoMib.count), &info, &infoSize, nil, 0) == 0, infoSize > 0, info.kp_eproc.e_ppid == 1 else { return false }

    // The arguments buffer ends with the environment, one NUL-terminated `KEY=value` string each.
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return false }

    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return false }

    let marker = Array("\(hostMarker.key)=\(hostMarker.value)".utf8)
    return buffer[..<size].split(separator: 0).contains { $0.elementsEqual(marker) }
  }

  /// Sends SIGTERM, then SIGKILL after three seconds, and returns once `pid` is gone.
  private nonisolated static func stop(_ pid: Int32) async {
    kill(pid, SIGTERM)

    for _ in 0..<30 {
      guard kill(pid, 0) == 0 else { return }

      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }
    }

    kill(pid, SIGKILL)

    while kill(pid, 0) == 0 {
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }
    }
  }

  /// When the process with `pid` started, or nil when it cannot be read.
  private nonisolated static func startTime(of pid: Int32) -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }

    let start = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }

  /// The summaries of the given sessions' transcripts, for those that have one yet.
  @concurrent
  private static func summaries(of ids: [String], in directory: URL) async -> [TranscriptSummary] {
    var folders: [URL] = []

    do {
      folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Projects \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    return ids.compactMap { id in folders.lazy.map { $0.appending(path: "\(id).jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) } }.compactMap { file in
      do {
        return try TranscriptSummary.read(file)
      } catch {
        log.error("Transcript \(file.path, privacy: .public) not summarized: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  @concurrent
  /// The subagents of the sessions `ids` whose transcript or meta changed since the dates in `unchanged`.
  private static func agents(of ids: [String], in directory: URL, unchanged: [String: Date]) async -> [AgentSummary] {
    var folders: [URL] = []

    do {
      folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Projects \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    return ids.flatMap { id in folders.flatMap { AgentSummary.read(of: id, in: $0, unchanged: unchanged) } }
  }

  @concurrent
  /// The readable transcripts, their subagents, the ones that failed to read, and the id of every transcript file, readable or not.
  private static func scan(_ directory: URL) async throws -> ([TranscriptSummary], [AgentSummary], [URL], Set<String>) {
    let files = FileManager.default
    let transcripts = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).flatMap { folder in
      // The projects folder can hold files such as .DS_Store, which list nothing.
      do {
        return try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
      } catch {
        return []
      }
    }

    return await withTaskGroup(of: (URL, Result<TranscriptSummary?, any Error>, [AgentSummary]).self) { group in
      var summaries: [TranscriptSummary] = []
      var agents: [AgentSummary] = []
      var unreadable: [URL] = []

      for file in transcripts {
        group.addTask {
          let agents = AgentSummary.read(of: file.deletingPathExtension().lastPathComponent, in: file.deletingLastPathComponent(), unchanged: [:])
          return (file, Result { try TranscriptSummary.read(file) }, agents)
        }
      }

      for await (file, result, found) in group {
        agents += found

        switch result {
        case .success(let summary): if let summary { summaries.append(summary) }
        case .failure: unreadable.append(file)
        }
      }

      return (summaries, agents, unreadable, Set(transcripts.map { $0.deletingPathExtension().lastPathComponent }))
    }
  }
}
