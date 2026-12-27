import Foundation
import TheseusStorage

/// What only this app knows about each session, kept in `records.json`: subsession links, titles set here, the archived and pinned
/// flags, the folder, the settings, the custom model, when it was read and its last turn ended, the branch and the transcript level
/// it shows. And each project's folders, kept in `folders.json`. Every change is saved first and reaches the session or project only
/// once the save succeeds, so a failed save never reaches disk later.
@MainActor
final class RecordStore {
  struct Record: Codable {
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
    var transcriptLevel: Int?
    var transcriptLens: String?
    var forkedFrom: String?
  }

  private var records: StoredValue<[String: Record]>
  /// Each project's folders, by project path.
  private var folders: StoredValue<[String: [SessionFolder]]>

  /// Reads `records.json` and `folders.json` in `directory`.
  init(directory: URL) {
    records = StoredValue(Self.recordsFile(in: directory), default: [:])
    folders = StoredValue(StoreFile(directory.appending(path: "folders.json")), default: [:])
  }

  nonisolated static func recordsFile(in directory: URL) -> StoreFile<[String: Record]> { StoreFile(directory.appending(path: "records.json")) }

  var recordsURL: URL { records.file.url }
  var foldersURL: URL { folders.file.url }
  /// While set, nothing writes `records.json`, so the records in it survive for the user to repair.
  var recordsError: (any Error)? { records.readError }
  var foldersError: (any Error)? { folders.readError }
  /// The paths of the projects that have folders.
  var folderPaths: [String] { Array(folders.value.keys) }

  func reload() {
    records.reload()
    folders.reload()
  }

  func parentId(of id: String) -> String? { records.value[id]?.parentId }

  /// Gives the session what its record holds, or the defaults when it has none.
  func apply(to session: Session) {
    let record = records.value[session.id]
    session.appTitle = record?.title
    session.isArchived = record?.isArchived ?? false
    session.isPinned = record?.isPinned ?? false
    session.folderId = record?.folderId
    session.settings = record?.settings ?? SessionSettings()
    session.customModel = record?.customModel
    session.readAt = record?.readAt
    session.turnEndedAt = record?.turnEndedAt
    session.branch = record?.branch
    session.transcriptLevel = record?.transcriptLevel
    session.transcriptLens = record?.transcriptLens
    session.isFork = record?.forkedFrom != nil
  }

  /// Gives the project the folders saved for it.
  func applyFolders(to project: Project) {
    let saved = folders.value[project.path.path] ?? []
    if project.folders != saved { project.folders = saved }
  }

  /// Saves a session that is starting, when it is a subsession, filed in a folder, or has picks or a custom model to keep.
  func file(_ session: Session, under parent: Session?, in folderId: String?) throws {
    guard parent != nil || folderId != nil || session.settings != SessionSettings() || session.customModel != nil else { return }

    try update(session.id) { $0 = Record(parentId: parent?.id, folderId: folderId, settings: session.settings, customModel: session.customModel) }
  }

  /// The sessions that have a record.
  var sessionIds: Set<String> { Set(records.value.keys) }

  func forget(_ sessions: Set<String>) throws {
    guard !sessionIds.isDisjoint(with: sessions) else { return }

    try records.save(records.value.filter { !sessions.contains($0.key) })
  }

  /// Saves the turn end a live process set on the session.
  func saveLive(_ session: Session) throws {
    try update(session.id) { $0.turnEndedAt = session.turnEndedAt }
  }

  func rename(_ session: Session, to title: String?) throws {
    try update(session.id) { $0.title = title }
    session.appTitle = title
  }

  func changeSettings(of session: Session, _ change: (inout SessionSettings) -> Void) throws {
    var settings = session.settings
    change(&settings)
    try update(session.id) { $0.settings = settings }
    session.settings = settings
  }

  func setCustomModel(_ ref: CustomModelRef, of session: Session) throws {
    try update(session.id) { $0.customModel = ref }
    session.customModel = ref
  }

  func setBranch(_ promptId: String?, of session: Session) throws {
    try update(session.id) { $0.branch = promptId }
    session.branch = promptId
  }

  func markFork(_ session: Session, of source: Session) throws {
    try update(session.id) { $0.forkedFrom = source.id }
    session.isFork = true
  }

  func setTranscriptLevel(_ level: Int?, of session: Session) throws {
    try update(session.id) { $0.transcriptLevel = level }
    session.transcriptLevel = level
  }

  func setTranscriptLens(_ lens: String?, of session: Session) throws {
    try update(session.id) { $0.transcriptLens = lens }
    session.transcriptLens = lens
  }

  func markRead(_ session: Session) throws {
    guard session.isUnread else { return }

    let now = Date.now
    try update(session.id) { $0.readAt = now }
    session.readAt = now
  }

  func setArchived(_ session: Session, _ isArchived: Bool) throws {
    let readAt = isArchived && session.isUnread ? Date.now : session.readAt
    try update(session.id) {
      $0.isArchived = isArchived
      $0.readAt = readAt
    }

    session.isArchived = isArchived
    session.readAt = readAt
  }

  /// Archives every one of `sessions` in one save, marking the unread ones read.
  func archive(_ sessions: [Session]) throws {
    let now = Date.now
    let read = sessions.map { ($0, $0.isUnread ? now : $0.readAt) }
    var proposed = records.value

    for (session, readAt) in read {
      proposed[session.id, default: Record()].isArchived = true
      proposed[session.id, default: Record()].readAt = readAt
    }

    try records.save(proposed)

    for (session, readAt) in read {
      session.isArchived = true
      session.readAt = readAt
    }
  }

  func setPinned(_ session: Session, _ isPinned: Bool) throws {
    try update(session.id) { $0.isPinned = isPinned }
    session.isPinned = isPinned
  }

  func setFolder(_ id: String?, for sessions: [Session]) throws {
    guard !sessions.isEmpty else { return }

    var proposed = records.value

    for session in sessions {
      proposed[session.id, default: Record()].folderId = id
      if id != nil { proposed[session.id, default: Record()].isPinned = false }
    }

    try records.save(proposed)

    for session in sessions {
      session.folderId = id
      if id != nil { session.isPinned = false }
    }
  }

  /// Saves the link; the sessions take it when the workspace files them again.
  func setParent(_ parent: Session?, for sessions: [Session]) throws {
    var proposed = records.value

    for session in sessions {
      proposed[session.id, default: Record()].parentId = parent?.id
      if parent != nil { proposed[session.id, default: Record()].isPinned = false }
    }

    try records.save(proposed)
  }

  private func update(_ id: String, _ change: (inout Record) -> Void) throws {
    var proposed = records.value
    change(&proposed[id, default: Record()])
    try records.save(proposed)
  }

  // MARK: Folders

  func createFolder(in project: Project, named name: String) throws -> SessionFolder {
    let folder = SessionFolder(id: UUID().uuidString.lowercased(), name: name)
    try changeFolders(of: project) { $0.append(folder) }
    return folder
  }

  func renameFolder(_ id: String, in project: Project, to name: String) throws {
    try changeFolders(of: project) { folders in
      if let index = folders.firstIndex(where: { $0.id == id }) { folders[index].name = name }
    }
  }

  /// When the sessions fail to save, the folder is put back, so a failure leaves both as they were.
  func deleteFolder(_ id: String, in project: Project) throws {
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

  func restoreFolder(_ folder: SessionFolder, at index: Int, in project: Project) throws {
    try changeFolders(of: project) { folders in
      guard !folders.contains(where: { $0.id == folder.id }) else { return }

      folders.insert(folder, at: min(index, folders.count))
    }
  }

  func deleteFolders(of project: Project) throws { try changeFolders(of: project) { $0.removeAll() } }

  private func changeFolders(of project: Project, _ change: (inout [SessionFolder]) -> Void) throws {
    folders.reload()

    var changed = folders.value[project.path.path] ?? []
    change(&changed)
    var proposed = folders.value
    proposed[project.path.path] = changed.isEmpty ? nil : changed
    try folders.save(proposed)
    project.folders = changed
  }
}
