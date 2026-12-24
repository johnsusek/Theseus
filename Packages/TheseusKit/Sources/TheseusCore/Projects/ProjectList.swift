import ClaudeWorkspace
import Foundation

/// A status a session shows as a mark, in the order a project's strip draws them.
public enum StatusMark: Int, CaseIterable {
  case waiting, failed, running, unread

  /// The localized name.
  public var title: String {
    switch self {
    case .waiting: String(localized: .statusNeedsInput)
    case .failed: String(localized: .statusFailed)
    case .running: String(localized: .statusRunning)
    case .unread: String(localized: .statusUnread)
    }
  }

  /// The mark a session shows, nil when it is finished and read, or closed.
  public init?(_ state: SessionState) {
    switch RowStatus(state) {
    case .waiting: self = .waiting
    case .failed: self = .failed
    case .running: self = .running
    case .finished, .closed:
      guard state.isUnread else { return nil }

      self = .unread
    }
  }
}

/// A project as the project menus and the projects popover list it.
public struct ProjectEntry: Equatable {
  /// The project folder.
  public let path: URL
  /// The folder's name.
  public var name: String
  /// One mark per distinct status among the project's sessions, in strip order.
  public let marks: [StatusMark]
  /// Sessions that need input.
  public let waiting: Int
  /// Sessions with replies not yet read.
  public let unread: Int
  /// When its newest session was last active, `distantPast` for a project with none.
  public let lastActive: Date
  /// Whether a window shows it.
  public let isOpen: Bool
}

extension Workspace {
  /// The projects that lists show: every one but the app folders in the library, which are not projects.
  public var listedProjects: [Project] { projects.filter { !LocalArtifacts.isInLibrary($0.path) } }
}

/// The name of the project `session` lists under.
@MainActor
public func projectTitle(of session: Session) -> String { (session.project?.path ?? session.workingDirectory).lastPathComponent }

/// The marks a strip shows for `sessions`, archived ones left out, and how many of them need input.
@MainActor
public func projectMarks(_ sessions: [Session]) -> (marks: [StatusMark], waiting: Int) {
  let counts = AttentionCounts(sessions.filter { !$0.isArchived })
  return (counts.marks.keys.sorted { $0.rawValue < $1.rawValue }, counts[.waiting])
}

/// The entry for the project folder at `path`, with the marks and counts of `project`'s sessions; nil `project` makes one with none.
@MainActor
public func projectEntry(_ path: String, project: Project?, isOpen: Bool) -> ProjectEntry {
  let folder = URL(filePath: path, directoryHint: .isDirectory)
  let sessions = project?.sessions ?? []
  let status = projectMarks(sessions)
  // A blank conversation the app opened is not activity in the project.
  let active = sessions.filter { $0.live == nil || $0.lastTurnStartedAt != nil }
  return ProjectEntry(path: folder, name: folder.lastPathComponent, marks: status.marks, waiting: status.waiting, unread: sessions.count { !$0.isArchived && $0.isUnread }, lastActive: active.map(\.lastActive).max() ?? .distantPast, isOpen: isOpen)
}

/// Whether a project's folder lists: it exists and sits outside the system's temporary folders, where scratchpads and test runs start
/// sessions of their own.
public func listsProjectFolder(_ folder: URL) -> Bool {
  let path = folder.standardizedFileURL.path + "/"
  guard !["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains(where: path.hasPrefix) else { return false }

  return FileManager.default.fileExists(atPath: folder.path)
}

/// The projects popover's rows: every project with sessions or in a window, whose folder `exists` (a project in a window always
/// lists), narrowed to names containing `query`. Projects order by their first mark, needs input first, then the newest.
@MainActor
public func projectEntries(_ projects: [Project], open: [URL], query: String, exists: (URL) -> Bool) -> [ProjectEntry] {
  let byPath = Dictionary(projects.filter { !LocalArtifacts.isInLibrary($0.path) }.map { ($0.path.standardizedFileURL.path, $0) }) { first, _ in first }
  let openPaths = Set(open.filter { !LocalArtifacts.isInLibrary($0) }.map(\.standardizedFileURL.path))
  let paths = Set(byPath.keys).union(openPaths)
  let entries = paths.map { projectEntry($0, project: byPath[$0], isOpen: openPaths.contains($0)) }.filter { entry in
    guard entry.isOpen || exists(entry.path) else { return false }

    return query.isEmpty || entry.name.localizedStandardContains(query)
  }
  let rank = { (entry: ProjectEntry) in entry.marks.first?.rawValue ?? StatusMark.allCases.count }
  return entries.sorted { (rank($0), $1.lastActive, $0.name) < (rank($1), $0.lastActive, $1.name) }
}

/// The ten projects last active or opened in a window, newest first, which Open Recent and the Dock menu list. `opened` maps
/// standardized paths to when a window last opened them. The root folder, projects never active or opened and those whose folder is
/// gone are left out, unless a window shows them. A session started at `/`, such as by a launch agent, belongs to no project.
@MainActor
public func recentProjects(_ projects: [Project], open: [URL], opened: [String: Date], exists: (URL) -> Bool) -> [ProjectEntry] {
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  let entries = projects.filter { $0.path.standardizedFileURL.path != "/" && !LocalArtifacts.isInLibrary($0.path) }.map { project in
    let path = project.path.standardizedFileURL.path
    return projectEntry(path, project: project, isOpen: openPaths.contains(path))
  }
  let recency = { (entry: ProjectEntry) in max(entry.lastActive, opened[entry.path.standardizedFileURL.path] ?? .distantPast) }
  let active = entries.filter { recency($0) > .distantPast }.sorted { (recency($1), $0.name) < (recency($0), $1.name) }
  var listed: [ProjectEntry] = []

  // Stops asking whether folders exist once the list is full.
  for entry in active where listed.count < 10 {
    if entry.isOpen || exists(entry.path) { listed.append(entry) }
  }

  return listed
}
