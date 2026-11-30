import AppKit
import ClaudeWorkspace

enum SidebarMenu: CaseIterable {
  case messageAge, grouping, order

  var title: String {
    switch self {
    case .messageAge: String(localized: .menuViewLastMessage)
    case .grouping: String(localized: .menuViewGroupBy)
    case .order: String(localized: .menuViewSortBy)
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
    let custom = item(String(localized: .sidebarMessageAgeCustom), #selector(ProjectWindowController.customSidebarMessageAge(_:)), 0)
    return [item(String(localized: .sidebarMessageAgeAnyTime), action, 0), .separator()] + SidebarStyle.messageAges.map { item(SidebarStyle.messageAgeTitle($0), action, $0) } + [.separator(), custom]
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
    field.placeholderString = String(localized: .sidebarMessageAgeHours)
    alert.messageText = String(localized: .sidebarMessageAgePrompt)
    alert.accessoryView = field
    alert.addButton(withTitle: String(localized: .sidebarMessageAgeShow))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.window.initialFirstResponder = field

    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn, let hours = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), hours > 0 else { return }

      SidebarSettings.shared.style.messageAge = hours
    }
  }

  @objc func toggleLastPrompt(_ sender: Any?) { SidebarSettings.shared.style.showsPrompt.toggle() }

  @objc func toggleArchivedSessions(_ sender: Any?) { SidebarSettings.shared.style.showsArchived.toggle() }

  // MARK: Session commands

  private func commandSessions(_ sender: Any?) -> [Session] {
    if let sessions = (sender as? NSMenuItem)?.representedObject as? [Session] { return sessions }

    if let sessions = sidebarCommandSelection { return sessions }

    guard let current, !current.isBlank, let session = current.session else { return [] }

    return [session]
  }

  @objc func openInNewWindow(_ sender: Any?) {
    for session in commandSessions(sender) { app.showConversationInNewWindow(session) }
  }

  @objc func markSessionsRead(_ sender: Any?) {
    let sessions = commandSessions(sender)

    perform(String(localized: .sidebarMarkReadFailed)) {
      for session in sessions { try app.markRead(session) }
    }
  }

  /// Session > Pin and the sidebar's context menu.
  @objc func togglePinned(_ sender: Any?) {
    toggleFlag(sender, \.isPinned, failure: String(localized: .sidebarPinFailed), set: app.workspace.setPinned)
  }

  /// Session > Archive and the sidebar's context menu.
  @objc func toggleArchived(_ sender: Any?) {
    toggleFlag(sender, \.isArchived, failure: String(localized: .sidebarArchiveFailed), set: app.workspace.setArchived)
  }

  /// Session > Rename… and the sidebar's context menu: a sheet with the title to edit. An empty title goes back to the CLI's own.
  @objc func renameSession(_ sender: Any?) {
    let sessions = commandSessions(sender)

    guard sessions.count == 1, let session = sessions.first, let window else { return }

    let alert = NSAlert()
    let field = NSTextField(string: session.rowTitle)

    field.frame = NSRect(x: 0, y: 0, width: 300, height: 22)
    alert.messageText = String(localized: .sidebarRenameTitle)
    alert.accessoryView = field
    alert.addButton(withTitle: String(localized: .sidebarRenameConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.window.initialFirstResponder = field

    alert.beginSheetModal(for: window) { [unowned self] response in
      guard response == .alertFirstButtonReturn else { return }

      let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      perform(String(localized: .sidebarRenameFailed)) { try app.workspace.rename(session, to: title.isEmpty ? nil : title) }
    }
  }

  private func toggleFlag(_ sender: Any?, _ flag: KeyPath<Session, Bool>, failure: String, set: (Session, Bool) throws -> Void) {
    let sessions = commandSessions(sender)
    let enabled = sessions.contains { !$0[keyPath: flag] }

    perform(failure) {
      for session in sessions where session[keyPath: flag] != enabled {
        do {
          try set(session, enabled)
        } catch {
          // The workspace updates the flag in memory before saving it.
          try? set(session, !enabled)
          throw error
        }
      }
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
      menuItem.title = custom.map { String(localized: .sidebarMessageAgeCustomValue(age: SidebarStyle.messageAgeTitle($0))) } ?? String(localized: .sidebarMessageAgeCustom)
    case #selector(toggleLastPrompt(_:)): menuItem.title = String(localized: style.showsPrompt ? .menuViewHideLastPrompt : .menuViewShowLastPrompt)
    case #selector(toggleArchivedSessions(_:)): menuItem.title = String(localized: style.showsArchived ? .menuViewHideArchivedSessions : .menuViewShowArchivedSessions)
    case #selector(openInNewWindow(_:)):
      let sessions = commandSessions(menuItem)
      menuItem.title = String(localized: sessions.count > 1 ? .menuSessionOpenInNewWindows : .menuSessionOpenInNewWindow)
      return !sessions.isEmpty
    case #selector(markSessionsRead(_:)): return commandSessions(menuItem).contains(where: \.isUnread)
    case #selector(togglePinned(_:)):
      let sessions = commandSessions(menuItem)
      menuItem.title = !sessions.isEmpty && sessions.allSatisfy(\.isPinned) ? String(localized: .menuSessionUnpin) : String(localized: .menuSessionPin)
      return !sessions.isEmpty
    case #selector(toggleArchived(_:)):
      let sessions = commandSessions(menuItem)
      menuItem.title = !sessions.isEmpty && sessions.allSatisfy(\.isArchived) ? String(localized: .menuSessionUnarchive) : String(localized: .menuSessionArchive)
      return !sessions.isEmpty
    case #selector(renameSession(_:)): return commandSessions(menuItem).count == 1
    default: break
    }

    return true
  }
}
