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

/// How the projects popover lists projects: its own sort, group and filters, apart from the session sidebar's.
struct ProjectListStyle: Codable, Equatable {
  enum Order: Int, CaseIterable, Codable {
    case attention, lastActive, name

    var title: String { [String(localized: .sidebarOrderAttention), String(localized: .sidebarOrderLastActive), String(localized: .projectsOrderName)][rawValue] }
  }

  enum Grouping: Int, CaseIterable, Codable {
    case none, status, location

    var title: String { [String(localized: .sidebarGroupingNone), String(localized: .sidebarGroupingStatus), String(localized: .projectsGroupingLocation)][rawValue] }
  }

  var order = Order.attention
  var grouping = Grouping.none
  var inWindowOnly = false
  /// Hours since a project's newest session was active, nil for any time.
  var activeAge: Int?

  var isFiltered: Bool { inWindowOnly || activeAge != nil }
}

/// A run of the projects popover's rows under an optional header.
struct ProjectSection: Equatable {
  let title: String?
  let entries: [ProjectEntry]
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

/// Open Recent's rows: the recent project folders, newest first, once each, Scratch left out. Folders match by path, since the same
/// folder can come as URLs that differ in a trailing slash.
@MainActor
func recentProjects(_ projects: [Project], open: [URL], recent: [URL], scratch: URL) -> [ProjectEntry] {
  let byPath = Dictionary(projects.map { ($0.path.standardizedFileURL.path, $0) }) { first, _ in first }
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  var listed: Set<String> = []
  var entries: [ProjectEntry] = []

  for path in recent.map(\.standardizedFileURL.path) where path != scratch.path && listed.insert(path).inserted {
    entries.append(projectEntry(path, project: byPath[path], isOpen: openPaths.contains(path)))
  }

  return entries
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

/// The projects popover's sections: every project with sessions, in a window or recent, whose folder `exists` (a project in a window
/// always lists), Scratch left out, narrowed to `style`'s filters and names containing `query`. Attention puts projects by their first
/// mark, needs input first, then the newest. Location groups by the enclosing folder.
@MainActor
func projectSections(_ projects: [Project], open: [URL], recent: [URL], scratch: URL, style: ProjectListStyle, query: String, now: Date, exists: (URL) -> Bool) -> [ProjectSection] {
  let byPath = Dictionary(projects.map { ($0.path.standardizedFileURL.path, $0) }) { first, _ in first }
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  let paths = Set(byPath.keys).union(openPaths).union(recent.map(\.standardizedFileURL.path)).subtracting([scratch.path])
  let cutoff = style.activeAge.map { now.addingTimeInterval(-Double($0) * 3600) }
  let entries = paths.map { projectEntry($0, project: byPath[$0], isOpen: openPaths.contains($0)) }.filter { entry in
    guard entry.isOpen || exists(entry.path), entry.isOpen || !style.inWindowOnly else { return false }

    if let cutoff, entry.lastActive < cutoff { return false }

    return query.isEmpty || entry.name.localizedStandardContains(query)
  }
  let rank = { (entry: ProjectEntry) in entry.marks.first?.rawValue ?? StatusMark.allCases.count }
  let sorted: [ProjectEntry]

  switch style.order {
  case .attention: sorted = entries.sorted { (rank($0), $1.lastActive, $0.name) < (rank($1), $0.lastActive, $1.name) }
  case .lastActive: sorted = entries.sorted { ($1.lastActive, $0.name) < ($0.lastActive, $1.name) }
  case .name: sorted = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  switch style.grouping {
  case .none:
    return sorted.isEmpty ? [] : [ProjectSection(title: nil, entries: sorted)]
  case .status:
    let status = { (entry: ProjectEntry) -> SidebarStatus in
      if entry.marks.contains(.waiting) { return .waiting }

      if entry.marks.contains(.running) { return .working }

      return entry.unread > 0 ? .unread : .idle
    }
    return SidebarStatus.allCases.map { group in ProjectSection(title: group.title, entries: sorted.filter { status($0) == group }) }.filter { !$0.entries.isEmpty }
  case .location:
    let folder = { (entry: ProjectEntry) in (entry.path.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
    let folders = Set(sorted.map(folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    return folders.map { title in ProjectSection(title: title, entries: sorted.filter { folder($0) == title }) }
  }
}

/// Sessions needing input across `projects`, which the Dock badge shows.
@MainActor
func waitingCount(_ projects: [Project]) -> Int { projects.reduce(0) { $0 + projectMarks($1.sessions).waiting } }
