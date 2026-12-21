import AppKit
import TheseusCore

/// Back and Forward through the sidebar rows the Projects window has shown, each with the row selected there: Conversation > Back and
/// Forward, Cmd-[ and Cmd-], and the toolbar's buttons, whose menus list the places in each direction.
extension ProjectsWindowController: NSToolbarItemValidation {
  /// Back and Forward, which `HistoryToolbarItem` asks; the window's other items show its state themselves.
  public func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
    switch item.action {
    case #selector(goBack(_:)): canGoBack
    case #selector(goForward(_:)): canGoForward
    default: true
    }
  }

  /// The row selected in `place`: a pane's, or the conversation selected first.
  private func selection(in place: ProjectsSidebarRow.ID) -> AnyHashable? {
    if case .section(let section) = place, let pane = panes[section] { return pane.rowTable.selectedId }

    return table.selectedSessions.first.map { AnyHashable($0.id) }
  }

  /// The sidebar picked another row: the place left keeps its selection, and the new one becomes the newest.
  func recordPlace() {
    guard !isTraveling else { return }

    if let left = history.current?.place { history.remember(selection(in: left)) }

    history.visit(sidebar.place)
  }

  var canGoBack: Bool { !history.back.isEmpty }

  var canGoForward: Bool { !history.forward.isEmpty }

  @objc func goBack(_ sender: Any?) {
    if let position = history.back.first { go(to: position) }
  }

  @objc func goForward(_ sender: Any?) {
    if let position = history.forward.first { go(to: position) }
  }

  /// An item of the Back or Forward button's menu.
  @objc func goToPlace(_ sender: NSMenuItem) { go(to: sender.tag) }

  /// The places a press on Back or Forward lists, nearest first.
  func historyItems(forward: Bool) -> [NSMenuItem] {
    (forward ? history.forward : history.back).map { position in
      let item = NSMenuItem(title: title(of: history.entries[position].place), action: #selector(goToPlace(_:)), keyEquivalent: "")
      item.target = self
      item.tag = position
      return item
    }
  }

  private func title(of place: ProjectsSidebarRow.ID) -> String {
    switch place {
    case .all: String(localized: .projectsConversations)
    case .project(let path): layout.projects.first { $0.project.path.path == path }?.project.name ?? URL(filePath: path).lastPathComponent
    case .section(let section): section.title
    }
  }

  /// Picks the place at `position` and selects the row selected there when the window left it.
  private func go(to position: Int) {
    if let left = history.current?.place { history.remember(selection(in: left)) }

    guard let entry = history.move(to: position) else { return }

    isTraveling = true
    sidebar.go(to: entry.place)
    isTraveling = false

    if case .section(let section) = entry.place, let pane = panes[section] { return pane.rowTable.select(id: entry.selection) }

    wantedSession = entry.selection
  }
}
