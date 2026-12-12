import AppKit
import Observation
import TheseusCore

/// A project as one window holds it: its sidebar lists, filters and git watch. A window keeps one per project it holds, so a project
/// that is not on screen keeps its list, selection, scroll position and filter text.
@MainActor
final class WindowProject {
  let project: URL
  let viewSettings: ProjectViewSettings
  let uncommitted: UncommittedFiles
  let sidebar = SessionSidebar()
  let container: SidebarContainer
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it goes back to sessions.
  var filteredByUncommitted = false
  /// The session a relaunch shows on the project's first showing.
  var restoreSession: String?

  init(project: URL) {
    self.project = project
    viewSettings = ProjectViewSettings.of(project)
    uncommitted = UncommittedFiles(root: project)
    container = SidebarContainer(sessions: sidebar, triggers: TriggerSidebar(), commands: SessionListCommands(sidebar: viewSettings))
  }

  var triggers: TriggerSidebar { container.triggers }
  var files: FileSidebar? { container.files }

  /// Lists `root`'s files in the sidebar, or none while it is nil.
  func showFiles(in root: URL?) {
    guard root?.standardizedFileURL.path != container.files?.rootPath else { return }

    container.files = root.map { FileSidebar(root: $0, viewSettings: viewSettings, git: $0.standardizedFileURL == project ? uncommitted : UncommittedFiles(root: $0)) }
  }
}

/// The projects a window holds, in the column's order, the one on screen, and whether the window shows its projects column.
@MainActor @Observable
final class WindowProjects {
  private(set) var all: [WindowProject]
  private(set) var shown: WindowProject
  var showsColumn = false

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
