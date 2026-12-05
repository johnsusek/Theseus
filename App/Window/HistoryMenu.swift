import AppKit
import ClaudeWorkspace

/// Fills the History menu below its commands: the projects last active, the newest conversations of every project, and a submenu for
/// each earlier day of the last week. The commands have shortcuts, so unlike the project menus it leaves `menuHasKeyEquivalent` out.
@MainActor
final class HistoryMenuDelegate: NSObject, NSMenuDelegate {
  private unowned let app: AppDelegate

  init(app: AppDelegate) {
    self.app = app
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    let listing = historyListing(app.workspace.projects, open: app.openProjects, scratch: app.workspace.scratchDirectory, now: .now) { FileManager.default.fileExists(atPath: $0.path) }
    let front = (NSApp.mainWindow?.windowController as? ProjectWindowController)?.project
    let isMarked = listing.projects.contains { $0.waiting > 0 } || listing.recent.contains { StatusMark($0) != nil }
    let slots = isMarked ? 1 : 0
    var rows: [NSMenuItem] = []

    if !listing.projects.isEmpty {
      rows += [.separator(), .sectionHeader(title: String(localized: .menuHistoryRecentProjects))]
      rows += projectItems([listing.projects], current: front, action: #selector(AppDelegate.showProject(_:)), target: app, slots: slots)
    }

    if !listing.recent.isEmpty {
      rows += [.separator(), .sectionHeader(title: String(localized: .menuHistoryRecentConversations))]
      rows += sessionItems(listing.recent, slots: slots)
    }

    if !listing.days.isEmpty { rows.append(.separator()) }

    for day in listing.days {
      let submenu = NSMenu(title: historyDayTitle(day.day, now: .now))
      let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
      submenu.items = sessionItems(day.sessions, slots: day.sessions.contains { StatusMark($0) != nil } ? 1 : 0)
      item.submenu = submenu
      rows.append(item)
    }

    // Without an action the item is disabled.
    if rows.isEmpty { rows = [.separator(), NSMenuItem(title: String(localized: .menuHistoryNone), action: nil, keyEquivalent: "")] }

    // The commands stay in the menu, so a shortcut pressed while the rows change still finds its item.
    for item in menu.items.drop(while: { !$0.isSeparatorItem }) { menu.removeItem(item) }

    for row in rows { menu.addItem(row) }
  }

  /// A row for each session: its title after its status mark, with its project below. Each item carries its session.
  private func sessionItems(_ sessions: [Session], slots: Int) -> [NSMenuItem] {
    sessions.map { session in
      let title = session.rowTitle
      let item = NSMenuItem(title: title, action: #selector(showSession(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = session
      item.subtitle = projectTitle(of: session, scratch: app.workspace.scratchDirectory)
      item.image = statusStrip(StatusMark(session).map { [$0] } ?? [], slots: slots)

      if title.count > 60 {
        item.title = String(title.prefix(59)) + "\u{2026}"
        item.toolTip = title
      }

      // macOS 27 hides menu item images unless asked to show them.
      if #available(macOS 27, *), item.image != nil { item.preferredImageVisibility = .visible }

      return item
    }
  }

  /// Shows the session in its project's window, opening one when none shows that project.
  @objc private func showSession(_ sender: NSMenuItem) {
    guard let session = sender.representedObject as? Session else { return }

    app.showConversation(session)
  }
}
