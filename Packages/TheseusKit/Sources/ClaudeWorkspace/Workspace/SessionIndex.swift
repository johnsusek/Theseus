import Foundation

/// Every session found on disk, by id: the transcripts in the CLI's projects folder, their subagents and the desktop app's marks on
/// them, plus the sessions started here that have no transcript yet.
@MainActor
final class SessionIndex {
  /// What a full scan of the projects folder found.
  struct Scan {
    let summaries: [TranscriptSummary]
    let agents: [AgentSummary]
    /// Transcripts that failed to read.
    let unreadable: [URL]
    /// The id of every transcript file, readable or not.
    let onDisk: Set<String>
    /// Folders that failed to list.
    let unlisted: [URL]
    /// Sessions owner reconciliation added while the scan ran.
    let added: Set<String>
  }

  private(set) var sessions: [String: Session] = [:]
  private let scope: SessionScope
  private let projectsDirectory: URL
  private let desktopSessionsDirectory: URL
  private let summaryCache: URL?
  private var desktopSessions = DesktopSessions()
  private var desktopMarks: [String: DesktopMarks] = [:]
  /// Each subagent's parent: the session, or the agent, whose Agent call started it.
  private var agentParents: [String: String] = [:]
  private var agentCallers: [String: AgentSummary.Caller] = [:]
  /// When each subagent's transcript or meta last changed, as last read.
  private var agentStamps: [String: Date] = [:]
  /// Sessions whose process stopped since subagents were last read. They are read once more, since the CLI marks its last agents
  /// finished as it exits.
  private var stoppedSinceAgentRead: Set<String> = []
  /// Each project folder's date when `discover` last listed it.
  private var folderStamps: [URL: Date] = [:]

  init(scope: SessionScope, projectsDirectory: URL, desktopSessionsDirectory: URL, summaryCache: URL?) {
    self.scope = scope
    self.projectsDirectory = projectsDirectory
    self.desktopSessionsDirectory = desktopSessionsDirectory
    self.summaryCache = summaryCache
  }

  func agentParent(of id: String) -> String? { agentParents[id] }

  func insert(_ session: Session) { sessions[session.id] = session }

  func remove(_ id: String) { sessions[id] = nil }

  /// Notes a session whose process stopped, so `readAgents` reads its subagents once more.
  func noteStopped(_ id: String) { stoppedSinceAgentRead.insert(id) }

  /// Lists and summarizes every transcript and subagent in the projects folder.
  func scan() async throws -> Scan {
    let known = Set(sessions.keys)
    let (summaries, agents, unreadable, onDisk, unlisted) = try await Self.scan(projectsDirectory, searching: scope.searches, cache: summaryCache)
    // Ownership reconciliation can add a session whose transcript appeared after the scan listed the folders; it stays, with its record.
    return Scan(summaries: summaries, agents: agents, unreadable: unreadable, onDisk: onDisk, unlisted: unlisted, added: Set(sessions.keys).subtracting(known))
  }

  /// Takes the sessions `scan` found and drops the ones it no longer found. Returns the ids it found.
  func merge(_ scan: Scan) -> Set<String> {
    var seen = Set<String>()

    for summary in scan.summaries where scope.includes(summary.workingDirectory) {
      seen.insert(summary.id)
      apply(summary)
    }

    for found in scan.agents where scope.includes(found.summary.workingDirectory) {
      seen.insert(found.summary.id)
      apply(found)
    }

    // A session started here has no transcript until its first turn, so live ones stay until `close` drops them. Sessions in a folder
    // that failed to list stay too, since their transcripts may still be there.
    let folders = Set(scan.unlisted.map(\.standardizedFileURL))
    sessions = sessions.filter { entry in
      let inUnlisted = entry.value.transcriptFile.map { file in
        let folder = file.deletingLastPathComponent().standardizedFileURL
        return folders.contains(folder) || (entry.value.agent != nil && folders.contains(folder.deletingLastPathComponent().deletingLastPathComponent()))
      } ?? false
      return seen.contains(entry.key) || scan.added.contains(entry.key) || entry.value.live != nil || inUnlisted
    }
    agentCallers = agentCallers.filter { sessions[$0.key] != nil }
    return seen
  }

  /// Takes in a transcript's summary, unless the scope leaves its session to another process.
  func apply(_ summary: TranscriptSummary) {
    guard scope.includes(summary.workingDirectory) else { return }

    let session = sessions[summary.id] ?? Session(id: summary.id, workingDirectory: summary.workingDirectory, updatedAt: summary.updatedAt)
    session.apply(summary, desktop: desktopMarks[summary.id])
    sessions[summary.id] = session
  }

  private func apply(_ found: AgentSummary) {
    guard scope.includes(found.summary.workingDirectory) else { return }

    apply(found.summary)
    let session = sessions[found.summary.id]
    session?.agent = found.agent
    session?.customTitle = found.description
    agentParents[found.summary.id] = found.parentId
    agentCallers[found.summary.id] = found.caller
    agentStamps[found.summary.id] = found.stamp
  }

  /// The summaries of the given sessions' transcripts, for those that have one yet.
  func summaries(of ids: [String]) async -> [TranscriptSummary] { await Self.summaries(of: ids, in: projectsDirectory, searching: scope.searches) }

  /// Adds the sessions whose transcripts appeared since the last scan, skipping the `unreadable` ones. Only a project folder whose
  /// date moved, as it does when it gains a file, is listed. Returns whether a session was added.
  func discover(skipping unreadable: [URL]) async -> Bool {
    // Transcripts the last reload could not read are not tried again on every change.
    let known = Set(sessions.keys).union(unreadable.map { $0.deletingPathExtension().lastPathComponent })
    let (found, stamps) = await Self.unknownTranscripts(in: projectsDirectory, searching: scope.searches, since: folderStamps, known: known)
    var added = false

    for (folder, files) in found {
      var complete = true

      for file in files {
        // A transcript just created can have no complete line yet; its folder is listed again next time.
        guard let summary = await Self.summary(of: file) else {
          complete = false
          continue
        }

        if sessions[summary.id] == nil {
          apply(summary)
          added = true
        }
      }

      if complete { folderStamps[folder] = stamps[folder] }
    }

    for (folder, stamp) in stamps where found[folder] == nil { folderStamps[folder] = stamp }

    return added
  }

  /// Adds the subagents that sessions with a process started since the last read, and re-reads the ones that changed. Returns whether
  /// sessions need filing again.
  func readAgents() async -> Bool {
    let stopped = stoppedSinceAgentRead
    stoppedSinceAgentRead = []
    let active = sessions.values.filter { $0.agent == nil && ($0.live?.isRunning == true || $0.owner != nil || stopped.contains($0.id)) }
    guard !active.isEmpty else { return false }

    // Sessions started here have no transcript until their first turn; publishing it as soon as it is found lets search index them.
    let unfound = active.filter { $0.transcriptFile == nil }.map(\.id)

    if !unfound.isEmpty {
      for (id, file) in await Self.transcripts(of: unfound, in: projectsDirectory, searching: scope.searches) where sessions[id]?.transcriptFile == nil { sessions[id]?.transcriptFile = file }
    }

    let folders = active.compactMap { session in session.transcriptFile.map { (id: session.id, folder: $0.deletingLastPathComponent()) } }
    let found = await Self.agents(of: folders, unchanged: agentStamps, callers: agentCallers)
    guard !found.isEmpty else { return false }

    // An agent that only wrote more updates its own row; a new one, or one under a different parent, files sessions again.
    let refiles = found.contains { sessions[$0.summary.id] == nil || agentParents[$0.summary.id] != $0.parentId }

    for agent in found { apply(agent) }

    return refiles
  }

  /// Reads when each session's last turn ended in the desktop app and whether it was on screen since. Returns whether a session's
  /// desktop parent changed.
  func readDesktop(appIsRunning: Bool) async -> Bool {
    let (marks, reader) = await Self.readDesktop(desktopSessions, desktopSessionsDirectory, appIsRunning: appIsRunning)
    desktopSessions = reader
    desktopMarks = marks

    var parentsChanged = false

    for session in sessions.values where session.desktop != marks[session.id] {
      parentsChanged = parentsChanged || session.desktop?.parentId != marks[session.id]?.parentId
      session.setDesktop(marks[session.id])
    }

    return parentsChanged
  }

  @concurrent
  private static func readDesktop(_ reader: DesktopSessions, _ directory: URL, appIsRunning: Bool) async -> ([String: DesktopMarks], DesktopSessions) {
    var reader = reader
    let marks = reader.read(directory, appIsRunning: appIsRunning)
    return (marks, reader)
  }

  /// The transcript's summary when its date, its size or its owner changed since `previous`, with the stamp it was read at.
  @concurrent
  static func changedOwnerSummary(of file: URL, owner: SessionOwner?, since previous: HistoryStamp?) async -> (TranscriptSummary, HistoryStamp)? {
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

  /// The transcripts, by folder, of sessions not in `known`, in the project folders whose dates differ from `stamps`, and every folder's
  /// date.
  @concurrent
  private static func unknownTranscripts(in directory: URL, searching searches: @Sendable (String) -> Bool, since stamps: [URL: Date], known: Set<String>) async -> ([URL: [URL]], [URL: Date]) {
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

    for folder in folders where searches(folder.lastPathComponent) {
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

  @concurrent
  private static func summaries(of ids: [String], in directory: URL, searching searches: @Sendable (String) -> Bool) async -> [TranscriptSummary] {
    await transcripts(of: ids, in: directory, searching: searches).values.compactMap { file in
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
  private static func transcripts(of ids: [String], in directory: URL, searching searches: @Sendable (String) -> Bool) async -> [String: URL] {
    var folders: [URL] = []

    do {
      folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).filter { searches($0.lastPathComponent) }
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

  /// The readable transcripts, their subagents, the ones that failed to read, the id of every transcript file, readable or not, and the
  /// folders that failed to list.
  @concurrent
  private static func scan(_ directory: URL, searching searches: @Sendable (String) -> Bool, cache: URL?) async throws -> ([TranscriptSummary], [AgentSummary], [URL], Set<String>, [URL]) {
    let files = FileManager.default
    var unlisted: [URL] = []
    var transcripts: [URL] = []

    for folder in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) where searches(folder.lastPathComponent) {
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
