import ClaudeWorkspace
import Foundation

/// A status a session shows as a mark, in the order a project's strip draws them.
enum StatusMark: Int, CaseIterable {
  case waiting, failed, running, unread

  var title: String { [String(localized: .statusNeedsInput), String(localized: .statusFailed), String(localized: .statusRunning), String(localized: .statusUnread)][rawValue] }

  /// The mark a session shows, nil when it is finished and read, or closed.
  @MainActor
  init?(_ session: Session) {
    switch session.rowStatus {
    case .waiting: self = .waiting
    case .failed: self = .failed
    case .running: self = .running
    case .finished, .closed:
      guard session.isUnread else { return nil }

      self = .unread
    }
  }
}

/// A project as the project menus and the projects popover list it.
struct ProjectEntry: Equatable {
  let path: URL
  var name: String
  /// One mark per distinct status among the project's sessions, in strip order.
  let marks: [StatusMark]
  /// Sessions that need input.
  let waiting: Int
  /// Sessions with replies not yet read.
  let unread: Int
  /// What its most urgent marked session is doing, empty when no session has a mark.
  let activity: String
  /// When its newest session was last active, `distantPast` for a project with none.
  let lastActive: Date
  /// Whether a window shows it.
  let isOpen: Bool
}

/// "Scratch" for the scratch directory, else the folder's name.
func projectTitle(_ path: URL, scratch: URL) -> String { path.standardizedFileURL.path == scratch.path ? String(localized: .projectScratch) : path.lastPathComponent }

/// The name of the project `session` lists under.
@MainActor
func projectTitle(of session: Session, scratch: URL) -> String { projectTitle(session.project?.path ?? session.workingDirectory, scratch: scratch) }

/// The marks a strip shows for `sessions`, archived ones left out, and how many of them need input.
@MainActor
func projectMarks(_ sessions: [Session]) -> (marks: [StatusMark], waiting: Int) {
  let marks = sessions.filter { !$0.isArchived }.compactMap(StatusMark.init)
  return (Set(marks).sorted { $0.rawValue < $1.rawValue }, marks.count { $0 == .waiting })
}

@MainActor
func projectEntry(_ path: String, project: Project?, isOpen: Bool) -> ProjectEntry {
  let folder = URL(filePath: path, directoryHint: .isDirectory)
  let sessions = project?.sessions ?? []
  let status = projectMarks(sessions)
  let marked = sessions.filter { !$0.isArchived }.compactMap { session in StatusMark(session).map { (mark: $0, session: session) } }
  // A blank conversation the app opened is not activity in the project.
  let active = sessions.filter { $0.live == nil || $0.lastTurnStartedAt != nil }
  let urgent = marked.min { ($0.mark.rawValue, $1.session.lastActive) < ($1.mark.rawValue, $0.session.lastActive) }
  return ProjectEntry(path: folder, name: folder.lastPathComponent, marks: status.marks, waiting: status.waiting, unread: sessions.count { !$0.isArchived && $0.isUnread }, activity: urgent?.session.activityText ?? "", lastActive: active.map(\.lastActive).max() ?? .distantPast, isOpen: isOpen)
}

/// The projects popover's rows: every project with sessions or in a window, whose folder `exists` (a project in a window always
/// lists), Scratch left out, narrowed to names containing `query`. Projects order by their first mark, needs input first, then the newest.
@MainActor
func projectEntries(_ projects: [Project], open: [URL], scratch: URL, query: String, exists: (URL) -> Bool) -> [ProjectEntry] {
  let byPath = Dictionary(projects.map { ($0.path.standardizedFileURL.path, $0) }) { first, _ in first }
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  let paths = Set(byPath.keys).union(openPaths).subtracting([scratch.path])
  let entries = paths.map { projectEntry($0, project: byPath[$0], isOpen: openPaths.contains($0)) }.filter { entry in
    guard entry.isOpen || exists(entry.path) else { return false }

    return query.isEmpty || entry.name.localizedStandardContains(query)
  }
  let rank = { (entry: ProjectEntry) in entry.marks.first?.rawValue ?? StatusMark.allCases.count }
  return entries.sorted { (rank($0), $1.lastActive, $0.name) < (rank($1), $0.lastActive, $1.name) }
}

/// Sessions needing input across `projects`, which the Dock badge shows.
@MainActor
func waitingCount(_ projects: [Project]) -> Int { projects.reduce(0) { $0 + projectMarks($1.sessions).waiting } }
