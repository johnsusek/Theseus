import AppKit
import ClaudeWorkspace

enum SidebarMenu: CaseIterable {
  case messageAge, grouping, order

  var title: String {
    switch self {
    case .messageAge: "Last Message"
    case .grouping: "Group By"
    case .order: "Sort By"
    }
  }

  /// Message age fills its symbol while a filter is on.
  @MainActor var symbol: String {
    switch self {
    case .messageAge: SidebarSettings.shared.style.messageAge == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
    case .grouping, .order: "arrow.up.arrow.down"
    }
  }

  @MainActor var menu: NSMenu {
    let section = { (kind: SidebarMenu) in [NSMenuItem.sectionHeader(title: kind.title)] + sidebarMenuItems(kind) }
    let menu = NSMenu(title: title)
    menu.items = section(self)

    if self == .order { menu.items = section(.grouping) + [.separator()] + menu.items }

    return menu
  }
}

/// Items for the View menu and the toolbar's sidebar menus. Their actions reach `ProjectWindowController`, which checks the current choice.
@MainActor
func sidebarMenuItems(_ kind: SidebarMenu) -> [NSMenuItem] {
  let item = { (title: String, action: Selector, tag: Int) in
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.tag = tag
    return item
  }

  switch kind {
  case .messageAge:
    let action = #selector(ProjectWindowController.changeSidebarMessageAge(_:))
    let custom = item("Custom…", #selector(ProjectWindowController.customSidebarMessageAge(_:)), 0)
    return [item("Any Time", action, 0), .separator()] + SidebarStyle.messageAges.map { item(SidebarStyle.messageAgeTitle($0), action, $0) } + [.separator(), custom]
  case .grouping:
    return SidebarStyle.Grouping.allCases.map { item($0.title, #selector(ProjectWindowController.groupSidebar(_:)), $0.rawValue) }
  case .order:
    return SidebarStyle.Order.allCases.map { item($0.title, #selector(ProjectWindowController.sortSidebar(_:)), $0.rawValue) }
  }
}

/// Sidebar commands shared by the toolbar's sidebar menus and the View menu. Every project window follows changes to `SidebarSettings`.
extension ProjectWindowController: NSMenuItemValidation {
  @objc func sortSidebar(_ sender: NSMenuItem) {
    guard let order = SidebarStyle.Order(rawValue: sender.tag) else { return }

    SidebarSettings.shared.style.order = order
  }

  @objc func groupSidebar(_ sender: NSMenuItem) {
    guard let grouping = SidebarStyle.Grouping(rawValue: sender.tag) else { return }

    SidebarSettings.shared.style.grouping = grouping
  }

  @objc func showResponseLines(_ sender: NSMenuItem) { SidebarSettings.shared.style.responseLines = sender.tag }

  @objc func changeSidebarMessageAge(_ sender: NSMenuItem) { SidebarSettings.shared.style.messageAge = sender.tag == 0 ? nil : sender.tag }

  @objc func customSidebarMessageAge(_ sender: Any?) {
    guard let window else { return }

    let alert = NSAlert()
    let field = NSTextField(string: SidebarSettings.shared.style.messageAge.map(String.init) ?? "")

    field.frame = NSRect(x: 0, y: 0, width: 80, height: 22)
    field.placeholderString = "Hours"
    alert.messageText = "Show Sessions From the Last"
    alert.accessoryView = field
    alert.addButton(withTitle: "Show")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field

    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn, let hours = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), hours > 0 else { return }

      SidebarSettings.shared.style.messageAge = hours
    }
  }

  @objc func toggleLastPrompt(_ sender: Any?) { SidebarSettings.shared.style.showsPrompt.toggle() }

  @objc func toggleArchivedSessions(_ sender: Any?) { SidebarSettings.shared.style.showsArchived.toggle() }

  // MARK: Session commands

  /// The sidebar row a context menu item carries, else the session on screen once it has a turn.
  private func commandSession(_ sender: Any?) -> Session? {
    if let session = (sender as? NSMenuItem)?.representedObject as? Session { return session }

    guard let current, !current.isBlank else { return nil }

    return current.session
  }

  /// Session > Pin and the sidebar's context menu.
  @objc func togglePinned(_ sender: Any?) {
    guard let session = commandSession(sender) else { return }

    perform("The Session Could Not Be Pinned") { try app.workspace.setPinned(session, !session.isPinned) }
  }

  /// Session > Archive and the sidebar's context menu.
  @objc func toggleArchived(_ sender: Any?) {
    guard let session = commandSession(sender) else { return }

    perform("The Session Could Not Be Archived") { try app.workspace.setArchived(session, !session.isArchived) }
  }

  /// Session > Rename… and the sidebar's context menu: a sheet with the title to edit. An empty title goes back to the CLI's own.
  @objc func renameSession(_ sender: Any?) {
    guard let window, let session = commandSession(sender) else { return }

    let alert = NSAlert()
    let field = NSTextField(string: session.rowTitle)

    field.frame = NSRect(x: 0, y: 0, width: 300, height: 22)
    alert.messageText = "Rename Conversation"
    alert.accessoryView = field
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field

    alert.beginSheetModal(for: window) { [unowned self] response in
      guard response == .alertFirstButtonReturn else { return }

      let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      perform("The Session Could Not Be Renamed") { try app.workspace.rename(session, to: title.isEmpty ? nil : title) }
    }
  }

  private func perform(_ failure: String, _ change: () throws -> Void) {
    do {
      try change()
    } catch {
      showError(error, as: failure, on: window)
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let style = SidebarSettings.shared.style

    switch menuItem.action {
    case #selector(sortSidebar(_:)): menuItem.state = menuItem.tag == style.order.rawValue ? .on : .off
    case #selector(groupSidebar(_:)): menuItem.state = menuItem.tag == style.grouping.rawValue ? .on : .off
    case #selector(showResponseLines(_:)): menuItem.state = menuItem.tag == style.responseLines ? .on : .off
    case #selector(changeSidebarMessageAge(_:)): menuItem.state = menuItem.tag == (style.messageAge ?? 0) ? .on : .off
    case #selector(customSidebarMessageAge(_:)):
      let custom = style.messageAge.flatMap { SidebarStyle.messageAges.contains($0) ? nil : $0 }
      menuItem.state = custom == nil ? .off : .on
      menuItem.title = custom.map { "Custom (\(SidebarStyle.messageAgeTitle($0)))…" } ?? "Custom…"
    case #selector(toggleLastPrompt(_:)): menuItem.title = style.showsPrompt ? "Hide Last Prompt" : "Show Last Prompt"
    case #selector(toggleArchivedSessions(_:)): menuItem.title = style.showsArchived ? "Hide Archived Sessions" : "Show Archived Sessions"
    case #selector(togglePinned(_:)):
      menuItem.title = commandSession(menuItem)?.isPinned == true ? "Unpin" : "Pin"
      return commandSession(menuItem) != nil
    case #selector(toggleArchived(_:)):
      menuItem.title = commandSession(menuItem)?.isArchived == true ? "Unarchive" : "Archive"
      return commandSession(menuItem) != nil
    case #selector(renameSession(_:)): return commandSession(menuItem) != nil
    default: break
    }

    return true
  }
}
