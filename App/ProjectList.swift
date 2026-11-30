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

/// A project as the project menus list it.
struct ProjectEntry: Equatable {
  let path: URL
  let name: String
  /// One mark per distinct status among the project's sessions, in strip order.
  let marks: [StatusMark]
  /// Sessions that need input.
  let waiting: Int
}

/// The project menus' two groups: projects in a window or with a mark, by name, then the other recent projects, newest first.
struct ProjectListing: Equatable {
  let shown: [ProjectEntry]
  let recent: [ProjectEntry]
}

/// "Scratch" for the scratch directory, else the folder's name.
func projectTitle(_ path: URL, scratch: URL) -> String { path.standardizedFileURL.path == scratch.path ? String(localized: .projectScratch) : path.lastPathComponent }

/// The marks a strip shows for `sessions`, archived ones left out, and how many of them need input.
@MainActor
func projectMarks(_ sessions: [Session]) -> (marks: [StatusMark], waiting: Int) {
  let marks = sessions.filter { !$0.isArchived }.compactMap(StatusMark.init)
  return (Set(marks).sorted { $0.rawValue < $1.rawValue }, marks.count { $0 == .waiting })
}

/// `open` holds the projects shown in a window and `recent` the recent project folders, newest first. Folders match by path, since
/// the same folder can come as URLs that differ in a trailing slash.
@MainActor
func projectListing(_ projects: [Project], open: [URL], recent: [URL], scratch: URL) -> ProjectListing {
  let byPath = Dictionary(projects.map { ($0.path.standardizedFileURL.path, $0) }) { first, _ in first }
  let entry = { (path: String) in
    let folder = URL(filePath: path, directoryHint: .isDirectory)
    let status = projectMarks(byPath[path]?.sessions ?? [])
    return ProjectEntry(path: folder, name: projectTitle(folder, scratch: scratch), marks: status.marks, waiting: status.waiting)
  }
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  let candidates = openPaths.union(byPath.keys).map(entry).filter { openPaths.contains($0.path.path) || !$0.marks.isEmpty }
  let shown = candidates.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  var listed = Set(shown.map(\.path.path))
  var others: [ProjectEntry] = []

  for path in recent.map(\.standardizedFileURL.path) where !listed.contains(path) {
    listed.insert(path)
    others.append(entry(path))
  }

  return ProjectListing(shown: shown, recent: others)
}

/// How many marks the widest strip among `entries` holds; every item of one menu gets an image this wide, so names line up.
func markSlots(_ entries: [ProjectEntry]) -> Int { entries.map(\.marks.count).max() ?? 0 }

/// Sessions needing input across `projects`, which the Dock badge shows.
@MainActor
func waitingCount(_ projects: [Project]) -> Int { projects.reduce(0) { $0 + projectMarks($1.sessions).waiting } }
