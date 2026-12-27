import ClaudeEngine
import Foundation

/// Every project and session the CLI has on disk, plus what only this app knows about them, which `RecordStore` keeps.
/// Subagents are sessions too, filed under the session or agent that started them.
@MainActor @Observable
public final class Workspace {
  /// Approves a launch in a working directory, or throws to refuse it.
  public typealias LaunchAuthorization = @MainActor (URL) async throws -> Void

  /// In no particular order.
  public private(set) var projects: [Project] = []
  /// Transcripts that failed to read, and project folders that failed to list, on the last `reload`.
  public private(set) var unreadable: [URL] = []
  /// Why `records.json` failed to decode on the last `reload`. While set, nothing writes the file, so the records in it survive for the
  /// user to repair.
  public var recordsError: (any Error)? { records.recordsError }
  /// Why `folders.json` failed to read on the last `reload`.
  public var foldersError: (any Error)? { records.foldersError }

  /// The CLI's `projects` folder, `~/.claude/projects` unless the init names another.
  @ObservationIgnored public let projectsDirectory: URL
  /// Where every running CLI registers itself as `<pid>.json`.
  @ObservationIgnored public let sessionsDirectory: URL
  /// The `records.json` file in the records directory.
  public var recordsURL: URL { records.recordsURL }
  /// The CLIs this app launched, for `OrphanRecovery`.
  @ObservationIgnored public let launchesURL: URL
  /// The `folders.json` file in the records directory, which holds each project's session folders.
  public var foldersURL: URL { records.foldersURL }
  /// The Scratch project. Sessions run in any `scratch-<date>-<hex>` folder, such as the desktop app's "This computer" sessions, file
  /// under it, and `start(in:)` makes it on first use.
  @ObservationIgnored public let scratchDirectory: URL
  /// The projects made by name alone.
  @ObservationIgnored public let folderless: FolderlessProjects
  /// Their folders, as last read from disk, which list as projects before they have a conversation.
  @ObservationIgnored private var folderlessFolders: [URL] = []
  /// The desktop app's `claude-code-sessions` folder, whose focus times say which sessions were read there.
  @ObservationIgnored public let desktopSessionsDirectory: URL
  /// The CLI's global config, whose `projects` key `remove` takes a project out of.
  @ObservationIgnored let globalConfig: URL
  /// The CLI live sessions run. Nil finds `claude` on the login shell's PATH.
  @ObservationIgnored public let installation: ClaudeInstallation?
  @ObservationIgnored private let records: RecordStore
  @ObservationIgnored private let index: SessionIndex
  @ObservationIgnored private let history: HistoryStore
  @ObservationIgnored private let launcher: Launcher
  /// Where the rest of a session's state is kept, which `forget` clears with its record.
  @ObservationIgnored public weak var sessionStores: (any SessionStateStore)?

  /// The host's default policy for launches without an interactive confirmation.
  public var authorizeLaunch: LaunchAuthorization {
    get { launcher.authorizeLaunch }
    set { launcher.authorizeLaunch = newValue }
  }

  /// The in-process MCP servers each live session serves to its CLI.
  public var hostServers: @MainActor (Session) -> [HostServer] {
    get { launcher.hostServers }
    set { launcher.hostServers = newValue }
  }

  /// Added to every session's system prompt.
  public var appendSystemPrompt: String? {
    get { launcher.appendSystemPrompt }
    set { launcher.appendSystemPrompt = newValue }
  }

  /// Whether launches ask for a suggested next prompt after each turn. Applies from a session's next start or resume.
  public var promptSuggestions: Bool {
    get { launcher.promptSuggestions }
    set { launcher.promptSuggestions = newValue }
  }

  /// Called with each session whose turn was cut off when orphan recovery stopped a process an earlier launch of this app left running.
  public var onLeftoverStopped: @MainActor (Session) -> Void {
    get { launcher.onLeftoverStopped }
    set { launcher.onLeftoverStopped = newValue }
  }

  /// Called with each file a session's own Write, Edit, MultiEdit, NotebookEdit or txt call saved, its subagents' calls included, and
  /// whether the call wrote all of it.
  public var onFileWritten: @MainActor (URL, _ isWhole: Bool) -> Void {
    get { launcher.onFileWritten }
    set { launcher.onFileWritten = newValue }
  }

  /// Called with the account's plan limits and the plan's name, such as `Claude Max`, each time a live session reads them. A custom model's session reports none.
  public var onPlanUsage: @MainActor (PlanUsage, String?) -> Void {
    get { launcher.onPlanUsage }
    set { launcher.onPlanUsage = newValue }
  }

  /// `projectsDirectory` and `sessionsDirectory` default to `projects` and `sessions` in `$CLAUDE_CONFIG_DIR`, or in `~/.claude`.
  /// `customModels` holds the servers custom-model conversations run on, read on every launch.
  public init(recordsDirectory: URL, projectsDirectory: URL? = nil, sessionsDirectory: URL? = nil, desktopSessionsDirectory: URL? = nil, globalConfig: URL = ClaudePaths.globalConfig, installation: ClaudeInstallation? = nil, summaryCache: URL? = nil, customModels: any CustomModelSource) {
    let projectsDirectory = projectsDirectory ?? ClaudePaths.configDirectory.appending(path: "projects")
    let sessionsDirectory = sessionsDirectory ?? ClaudePaths.configDirectory.appending(path: "sessions")
    let desktopSessionsDirectory = desktopSessionsDirectory ?? URL.applicationSupportDirectory.appending(path: "Claude/claude-code-sessions")
    let scratchDirectory = recordsDirectory.appending(path: "Scratch", directoryHint: .isDirectory).standardizedFileURL
    let folderless = FolderlessProjects(recordsDirectory: recordsDirectory)
    let records = RecordStore(directory: recordsDirectory)
    let index = SessionIndex(projectsDirectory: projectsDirectory, desktopSessionsDirectory: desktopSessionsDirectory, summaryCache: summaryCache)
    let history = HistoryStore(index: index)
    self.projectsDirectory = projectsDirectory
    self.sessionsDirectory = sessionsDirectory
    self.launchesURL = recordsDirectory.appending(path: "launches.json")
    self.scratchDirectory = scratchDirectory
    self.folderless = folderless
    self.desktopSessionsDirectory = desktopSessionsDirectory
    self.globalConfig = globalConfig
    self.installation = installation
    self.records = records
    self.index = index
    self.history = history
    self.launcher = Launcher(index: index, history: history, records: records, customModels: customModels, installation: installation, scratchDirectory: scratchDirectory, folderless: folderless, sessionsDirectory: sessionsDirectory)
    launcher.rebuild = { [weak self] in self?.rebuild() }
    launcher.forgetSessions = { [weak self] in try self?.forget($0) }
    launcher.forkedSession = { [weak self] in self?.sessionStores?.forked($0, as: $1) }
  }

  /// The project a session run in `directory` files under: Scratch for a scratch folder, a worktree's project, else the directory.
  static func project(of directory: URL, scratch: URL) -> URL {
    let isScratch = directory.pathComponents.contains { $0.wholeMatch(of: scratchName) != nil }
    return isScratch ? scratch : ClaudePaths.worktree(of: directory)?.project ?? directory.standardizedFileURL
  }

  /// The folder name the desktop app gives a session started on "This computer": `scratch-2026-11-26-0b4522`.
  private static let scratchName = /scratch-\d{4}-\d{2}-\d{2}-[0-9a-f]{6}/

  /// The folders added to the project that `directory` files under.
  public func addedFolders(for directory: URL) -> [URL] { ProjectFolders.folders(of: Self.project(of: directory, scratch: scratchDirectory)) }

  /// The session with this id, subagents included.
  public func session(_ id: String) -> Session? { index.sessions[id] }

  /// The titles set through `rename`, by session id, from `records.json` in `recordsDirectory`; empty before the first record is saved.
  nonisolated public static func titles(in recordsDirectory: URL) throws -> [String: String] {
    try RecordStore.recordsFile(in: recordsDirectory).read()?.compactMapValues(\.title) ?? [:]
  }

  /// The title a transcript gives itself, its custom title else its last prompt, and the name of the project it files under. Nil for
  /// a transcript with no message yet.
  nonisolated public static func label(ofTranscript file: URL) throws -> (title: String?, project: String)? {
    guard let summary = try TranscriptSummary.read(file) else { return nil }

    let directory = ClaudePaths.worktree(of: summary.workingDirectory)?.project ?? summary.workingDirectory
    return (summary.customTitle ?? summary.lastPrompt, directory.lastPathComponent)
  }

  /// Rescans the transcripts and reloads `records.json` and `folders.json`. Session objects keep their identity across reloads.
  public func reload() async throws {
    records.reload()
    folderlessFolders = folderless.folders()

    let scan: SessionIndex.Scan

    do {
      scan = try await index.scan()
    } catch {
      // The projects made by name list even before the CLI has made its projects folder.
      rebuild()
      throw error
    }

    unreadable = scan.unreadable + scan.unlisted
    let seen = index.merge(scan)

    // A session that was given settings and then never ran, in an app that quit without closing it, left a record and no transcript,
    // and the CLI deletes old transcripts. Sessions are forgotten only after a scan that listed every folder, or a read failure would
    // drop their state for good. A projects folder that does not list throws above. One that lists empty, as an unmounted volume or a
    // new config folder can, forgets nothing either.
    if scan.unlisted.isEmpty, !scan.onDisk.isEmpty {
      let held = records.sessionIds.union(sessionStores?.sessionIds ?? [])
      let gone = held.filter { !(scan.onDisk.contains($0) || seen.contains($0) || scan.added.contains($0) || index.sessions[$0]?.live != nil) }

      do {
        try forget(gone)
      } catch {
        log.error("Sessions not forgotten: \(error.localizedDescription, privacy: .public)")
      }
    }

    rebuild()
  }

  /// Drops what the app keeps for `sessions`: their records, and through `sessionStores` the rest. Called for every session that
  /// leaves: one closed before it ever ran, one whose start failed, and those a reload no longer finds.
  func forget(_ sessions: Set<String>) throws {
    guard !sessions.isEmpty else { return }

    sessionStores?.forget(sessions)
    try records.forget(sessions)
  }

  /// Adds the sessions whose transcripts appeared since the last scan with no process registered for them, such as a short `claude -p`
  /// run that came and went between two reads.
  public func discoverTranscripts() async {
    if await index.discover(skipping: unreadable) { rebuild() }
  }

  // MARK: Processes

  /// Starts a new session in `directory`, as a subsession of `parent` when given, filed in the project folder `folderId`, with
  /// `settings` as its first picks, on `customModel` instead of Claude when given.
  public func start(in directory: URL, parent: Session? = nil, folderId: String? = nil, settings: SessionSettings = SessionSettings(), customModel: CustomModelRef? = nil, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> Session {
    try await launcher.start(in: directory, parent: parent, folderId: folderId, settings: settings, customModel: customModel, configure: configure, authorize: authorize)
  }

  /// Starts a new session holding `source`'s conversation up to and including the message `messageId`, with that history read. It runs
  /// in `directory` when given, which the CLI allows since it finds the source's transcript by its id.
  public func fork(_ source: Session, at messageId: String, in directory: URL? = nil, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> Session {
    try await launcher.fork(source, at: messageId, in: directory, configure: configure, authorize: authorize)
  }

  /// Takes the conversation back to the message `messageId`, for the prompt with the uuid `promptId` to be sent again from there. The
  /// session's process is closed, which ends its turn and its tasks, and a new one resumes at that message. The turns after it
  /// stay in the transcript, as an earlier version of the prompt that `showBranch` shows again. The message has to be on the
  /// transcript's newest branch, the only one the CLI resumes on: one ahead of `Transcript.earlierVersionTurn`.
  @discardableResult
  public func rewind(_ session: Session, to messageId: String, replacing promptId: String, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> LiveSession {
    try await launcher.rewind(session, to: messageId, replacing: promptId, configure: configure, authorize: authorize)
  }

  /// Shows the branch of the conversation that holds the prompt with the uuid `promptId`, one of a turn's `Transcript.versions`, or
  /// the transcript's newest branch when nil. The session's process is closed first, since it holds the branch shown until now.
  /// An earlier version only shows: the CLI resumes on the newest branch, so `open` turns the conversation back to it.
  public func showBranch(_ session: Session, holding promptId: String?) async throws { try await launcher.showBranch(session, holding: promptId) }

  /// Closes the session's process. A session that never ran a turn has nothing on disk, so it also leaves the workspace and `records.json`.
  public func close(_ session: Session) async throws { try await launcher.close(session) }

  /// Resumes a session's conversation in a new process, unless one is already running. A session another process has open is refused.
  @discardableResult
  public func open(_ session: Session, configure: (inout SessionOptions) -> Void = { _ in }, authorize: LaunchAuthorization? = nil) async throws -> LiveSession {
    try await launcher.open(session, configure: configure, authorize: authorize)
  }

  /// Adds the sessions other processes started since the last scan, marks the sessions another process has open,
  /// and re-reads the history of each one already read here whose transcript changed, or whose process went idle, busy or away.
  /// Call it when a file in `sessionsDirectory` or `projectsDirectory` changes, or a registered process exits.
  public func readOwners() async { await launcher.readOwners() }

  package func reconcileOwners(_ registrations: [SessionRegistration], cutOff: [String] = []) async { await launcher.reconcileOwners(registrations, cutOff: cutOff) }

  // MARK: History

  /// Reads the session's transcript from disk the first time it is called. `open` calls it before resuming.
  /// A caller that comes while the read is in flight waits for it, so a later read never replaces turns added since.
  public func loadHistory(_ session: Session) async throws { try await history.load(session) }

  /// Drops the decoded history of a conversation that is off screen and can be loaded from disk again.
  public func releaseHistory(_ session: Session) async { await history.release(session) }

  /// Keeps one recently hidden history for quick switches between conversations.
  public func deferHistoryRelease(_ session: Session) { history.deferRelease(session) }

  /// Cancels a release that `deferHistoryRelease` set up, so the session's history stays loaded.
  public func retainHistory(_ session: Session) { history.retain(session) }

  /// Reads when each session's last turn ended in the desktop app and whether it was on screen since. Call it again when the desktop
  /// app launches or quits, since the session it showed last counts as on screen only while it runs.
  public func readDesktop(appIsRunning: Bool) async {
    if await index.readDesktop(appIsRunning: appIsRunning) { rebuild() }
  }

  // MARK: Records

  /// Records that the session is on screen now. Saves only when it was unread.
  public func markRead(_ session: Session) throws { try records.markRead(session) }

  /// Sets the app's title for a session; nil falls back to the CLI's.
  public func rename(_ session: Session, to title: String?) throws { try records.rename(session, to: title) }

  /// Changes the settings a conversation's next launch passes, for one with no process running.
  public func changeSettings(of session: Session, _ change: (inout SessionSettings) -> Void) throws { try records.changeSettings(of: session, change) }

  /// Archiving also marks the session read, and closes its process once it is idle.
  public func setArchived(_ session: Session, _ isArchived: Bool) throws {
    try records.setArchived(session, isArchived)

    if isArchived { launcher.closeIdle(idleFor: { _ in .infinity }) }
  }

  /// How long a process of a session in an open window may sit idle before `closeIdleProcesses` closes it: the account's prompt cache
  /// lifetime, after which a resume costs no more than keeping the process would.
  public static let shownIdleLifetime: TimeInterval = 60 * 60
  /// The same for a session no window shows.
  public static let hiddenIdleLifetime: TimeInterval = 15 * 60

  /// Closes the processes left idle for `shownIdleLifetime`, or `hiddenIdleLifetime` when `isShown` is false for their session, and those
  /// of archived sessions. Call it every minute or so.
  public func closeIdleProcesses(isShown: (Session) -> Bool) {
    launcher.closeIdle(idleFor: { isShown($0) ? Self.shownIdleLifetime : Self.hiddenIdleLifetime })
  }

  /// Pins or unpins the session and saves it to its record.
  public func setPinned(_ session: Session, _ isPinned: Bool) throws { try records.setPinned(session, isPinned) }

  /// Sets the raw value of the session's own transcript level; nil goes back to its project's.
  public func setTranscriptLevel(_ level: Int?, of session: Session) throws { try records.setTranscriptLevel(level, of: session) }

  /// Sets the name of the lens the session's transcript shows; nil shows the whole transcript.
  public func setTranscriptLens(_ lens: String?, of session: Session) throws { try records.setTranscriptLens(lens, of: session) }

  /// Files `sessions` in the folder `id`, unpinning them so they list in it, or takes them out of their folder when nil.
  public func setFolder(_ id: String?, for sessions: [Session]) throws { try records.setFolder(id, for: sessions) }

  /// Nests `sessions` under `parent`, unpinning them so they list under it, or makes them top-level conversations when nil. A link
  /// from the Claude app or an Agent call still applies when nil.
  public func setParent(_ parent: Session?, for sessions: [Session]) throws {
    guard !sessions.isEmpty else { return }

    try records.setParent(parent, for: sessions)
    rebuild()
  }

  // MARK: Folders

  /// Adds a folder to `project`, after its others.
  @discardableResult
  public func createFolder(in project: Project, named name: String) throws -> SessionFolder { try records.createFolder(in: project, named: name) }

  /// Renames the folder `id` in `project`.
  public func renameFolder(_ id: String, in project: Project, to name: String) throws { try records.renameFolder(id, in: project, to: name) }

  /// Removes the folder from `project`; the sessions in it go back to being unfiled.
  public func deleteFolder(_ id: String, in project: Project) throws { try records.deleteFolder(id, in: project) }

  /// Puts a deleted folder back at `index` among the project's folders, as Undo Delete Folder does.
  public func restoreFolder(_ folder: SessionFolder, at index: Int, in project: Project) throws { try records.restoreFolder(folder, at: index, in: project) }

  // MARK: Projects

  /// The project at `path`, made when no session has filed one there yet, so it can hold folders before its first conversation.
  public func project(at path: URL) -> Project {
    let path = path.standardizedFileURL
    if let project = projects.first(where: { $0.path.standardizedFileURL == path }) { return project }

    let project = Project(path: path)
    projects.append(project)
    return project
  }

  /// Makes a project by name alone, for work that belongs to no folder. Throws a `FolderlessProjects.NameProblem` for a name it can't have.
  @discardableResult
  public func createProject(named name: String) throws -> Project {
    let folder = try folderless.create(named: name)
    folderlessFolders = folderless.folders()
    rebuild()
    return project(at: folder)
  }

  /// The sessions whose folder is that of a project made by name or is in it, such as one started in a subfolder, which files under a
  /// project of its own.
  private func sessions(inFolderOf project: Project) -> [Session] {
    index.sessions.values.filter { folderless.project(holding: $0.workingDirectory)?.path == project.path.path }
  }

  /// Throws why the project can't be deleted now: a conversation in its folder is at work, here or in another process, or `records.json`
  /// can't be written, which `archiveDeleted` has to do.
  public func checkDeletion(of project: Project) throws {
    if let recordsError { throw recordsError }

    let sessions = sessions(inFolderOf: project)
    let isRunning = { (session: Session) in
      if session.opening != nil { return true }

      guard let live = session.live, live.isRunning else { return false }

      // A new session's process reads as idle until it has started.
      return live.initializeInfo == nil || live.state != .idle || !live.pendingPermissions.isEmpty || !session.backgroundWork.isEmpty
    }

    if sessions.contains(where: isRunning) { throw ProjectDeletionError.running }

    if sessions.contains(where: { $0.owner != nil }) { throw ProjectDeletionError.openElsewhere }
  }

  /// Moves the folder of a project made by name to the Trash, which takes it off the lists. Refused while `checkDeletion` throws. A
  /// refusal or a failed move changes nothing. Tests pass a `trash` that deletes.
  public func trashFolder(of project: Project, trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
    precondition(folderless.contains(project.path), "Only a project made by name keeps its folder in Theseus")

    try checkDeletion(of: project)
    try trash(project.path)
    folderlessFolders = folderless.folders()
    rebuild()
  }

  /// Archives the conversations of a project whose folder `trashFolder` moved, and closes their idle processes.
  public func archiveDeleted(_ project: Project) async throws {
    let sessions = sessions(inFolderOf: project).filter { $0.agent == nil }
    let ran = sessions.filter { $0.transcriptFile != nil || !$0.transcript.turns.isEmpty }
    try records.archive(ran)

    for session in sessions where session.live != nil { try await close(session) }

    rebuild()
  }

  /// Takes the project out of the CLI and this app, leaving its own folder alone: closes its processes, moves its transcripts to the
  /// Trash, a whole transcript folder when no other project's session is in it, and drops its entries in the global config and its
  /// conversation folders. Refused while another process has one of its sessions open. Tests pass a `discard` that deletes.
  public func remove(_ project: Project, discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) async throws {
    let sessions = project.sessions

    if let owner = sessions.lazy.compactMap(\.owner).first { throw EngineError.openElsewhere(pid: owner.pid) }

    for session in sessions where session.live != nil { try await close(session) }

    let ids = Set(sessions.map(\.id))
    let root = projectsDirectory.standardizedFileURL.pathComponents
    let filed = index.sessions.values.compactMap { session -> (folder: URL, session: Session)? in
      guard let file = session.transcriptFile?.standardizedFileURL, file.pathComponents.count > root.count + 1, Array(file.pathComponents.prefix(root.count)) == root else { return nil }

      return (projectsDirectory.appending(path: file.pathComponents[root.count], directoryHint: .isDirectory), session)
    }
    var trash: [URL] = []

    for folder in Set(filed.filter { ids.contains($0.session.id) }.map(\.folder)) {
      guard filed.contains(where: { $0.folder == folder && !ids.contains($0.session.id) }) else {
        trash.append(folder)
        continue
      }

      // A transcript's subagents and tool results sit in the folder named for its session.
      for entry in filed where entry.folder == folder && ids.contains(entry.session.id) {
        guard let file = entry.session.transcriptFile else { continue }

        trash += [file, file.deletingPathExtension()]
      }
    }

    for item in trash where FileManager.default.fileExists(atPath: item.path) { try discard(item) }

    let paths = Set([project.path.path] + sessions.map(\.workingDirectory.path))
    try await ClaudeJSONFile.update(globalConfig, locked: true, paths.map { .delete(["projects", $0]) })
    try records.deleteFolders(of: project)
    try forget(ids)
    try await reload()
  }

  /// Files every session under its project, applies records and links subsessions to their parents.
  private func rebuild() {
    let sessionsById = index.sessions
    let existing = Dictionary(uniqueKeysWithValues: projects.map { ($0.path, $0) })
    let parentIds = sessionsById.compactMapValues { records.parentId(of: $0.id) ?? $0.desktop?.parentId ?? index.agentParent(of: $0.id) }
    var grouped: [URL: [Session]] = [:]
    var children: [String: [Session]] = [:]

    for session in sessionsById.values {
      records.apply(to: session)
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

      grouped[Self.project(of: session.workingDirectory, scratch: scratchDirectory), default: []].append(session)
    }

    // Lists of objects wake their observers on every assignment, even an equal one, so only changed lists are assigned.
    for session in sessionsById.values {
      let found = children[session.id] ?? []
      if !Self.same(session.children, found) { session.children = found }
    }

    // A project keeps its folders after its last transcript goes, and one made by name lists before its first.
    // Matched by path string, since URL equality counts a trailing slash and would make a second project for the same folder.
    let groupedPaths = Set(grouped.keys.map(\.path))

    for path in records.folderPaths.map({ URL(filePath: $0).standardizedFileURL }) + folderlessFolders where !groupedPaths.contains(path.path) { grouped[path] = [] }

    let filed = grouped.map { path, sessions in
      let project = existing[path] ?? Project(path: path)
      if !Self.same(project.sessions, sessions) { project.sessions = sessions }
      records.applyFolders(to: project)
      for session in sessions { session.project = project }
      return project
    }

    if !Self.same(projects, filed) { projects = filed }
  }

  private static func same<Item: Identifiable>(_ lhs: [Item], _ rhs: [Item]) -> Bool { lhs.count == rhs.count && Set(lhs.map(\.id)) == Set(rhs.map(\.id)) }
}
