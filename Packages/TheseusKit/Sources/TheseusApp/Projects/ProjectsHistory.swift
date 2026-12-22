import AppKit
import TheseusCore

/// Back and Forward through the sidebar rows the Projects window has shown, each with the row selected there.
extension ProjectsWindowController: NSToolbarItemValidation {
  /// Back and Forward, which `HistoryToolbarItem` asks; the window's other items show its state themselves.
  public func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
    switch item.action {
    case #selector(goBack(_:)): navigator.canGoBack
    case #selector(goForward(_:)): navigator.canGoForward
    default: true
    }
  }

  func makeNavigator() -> PlaceNavigator<ProjectsSidebarRow.ID> {
    PlaceNavigator { [unowned self] place in
      // A pane's selected row, or the conversation selected first.
      if case .section(let section) = place, let pane = panes[section] { return pane.rowTable.selectedId }

      return table.selectedSessions.first.map { AnyHashable($0.id) }
    } title: { [unowned self] place in
      switch place {
      case .all: String(localized: .projectsConversations)
      case .project(let path): layout.projects.first { $0.project.path.path == path }?.project.name ?? URL(filePath: path).lastPathComponent
      case .section(let section): section.title
      }
    } show: { [unowned self] entry in
      sidebar.go(to: entry.place)

      if case .section(let section) = entry.place, let pane = panes[section] { return pane.rowTable.select(id: entry.selection) }

      wantedSession = entry.selection
    }
  }

  @objc func goBack(_ sender: Any?) { navigator.goBack() }

  @objc func goForward(_ sender: Any?) { navigator.goForward() }

  /// An item of the Back or Forward button's menu.
  @objc func goToPlace(_ sender: NSMenuItem) { navigator.go(to: sender.tag) }

  /// The places a press on Back or Forward lists, nearest first.
  func historyItems(forward: Bool) -> [NSMenuItem] { navigator.menuItems(forward: forward, target: self, action: #selector(goToPlace(_:))) }
}
