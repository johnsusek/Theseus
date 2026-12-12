import AppKit
import Observation
import TheseusCore

/// A project as one window holds it: its Files list and git watch. A window keeps one per project it holds, so a project that is not
/// on screen keeps its Files list's open folders and scroll position.
@MainActor
final class WindowProject {
  let project: URL
  let viewSettings: ProjectViewSettings
  let uncommitted: UncommittedFiles
  private(set) var files: FileSidebar?
  /// The session a relaunch shows on the project's first showing.
  var restoreSession: String?

  init(project: URL) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    uncommitted = UncommittedFiles(root: project)
  }

  /// Lists `root`'s files, or none while it is nil.
  func showFiles(in root: URL?, filters: WindowFilters) {
    guard root?.standardizedFileURL.path != files?.rootPath else { return }

    files = root.map { FileSidebar(root: $0, filters: filters, git: $0.standardizedFileURL == project ? uncommitted : UncommittedFiles(root: $0)) }
  }
}

/// A window's sidebar filters, which act on every project it holds and are saved with the window.
@MainActor @Observable
final class WindowFilters {
  /// Hours since a session's last message, nil for any time.
  var messageAge: Int? {
    didSet { onChange() }
  }
  var changedFilesOnly = false {
    didSet { onChange() }
  }
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it goes back to sessions.
  @ObservationIgnored var filteredByUncommitted = false
  @ObservationIgnored var onChange: () -> Void = {}
}

/// The projects a window holds, in the sidebar's order, the one on screen, and the window's filters.
@MainActor @Observable
final class WindowProjects {
  private(set) var all: [WindowProject]
  private(set) var shown: WindowProject
  let filters = WindowFilters()

  init(_ first: WindowProject) {
    all = [first]
    shown = first
  }

  func holding(_ project: URL) -> WindowProject? { all.first { $0.project.path == project.standardizedFileURL.path } }

  func add(_ held: WindowProject) { all.append(held) }

  func show(_ held: WindowProject) { shown = held }

  func remove(_ held: WindowProject) { all.removeAll { $0 === held } }

  /// Puts the project at `source` before the row now at `destination`, or last when that is past the end.
  func move(from source: Int, to destination: Int) {
    guard all.indices.contains(source) else { return }

    all.move(fromOffsets: [source], toOffset: min(destination, all.count))
  }
}
