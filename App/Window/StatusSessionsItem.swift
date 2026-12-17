import AppKit
import ClaudeWorkspace
import TheseusCore

/// A toolbar pull-down listing every project's conversations that show a status mark or were active in the last 15 minutes,
/// grouped by project, with the count of those that need attention badged on its symbol.
@MainActor
final class StatusSessionsItem: NSObject, NSMenuDelegate {
  typealias Group = (name: String, sessions: [(session: Session, mark: StatusMark?)])

  let item: NSMenuToolbarItem
  private unowned let host: ProjectWindowController

  init(identifier: NSToolbarItem.Identifier, host: ProjectWindowController) {
    self.host = host
    item = NSMenuToolbarItem(itemIdentifier: identifier)
    super.init()
    let title = String(localized: .toolbarStatusSessions)
    item.label = title
    item.paletteLabel = title
    item.showsIndicator = false
    // The menu always lists an item, since a pull-down with nothing under its title item does not open.
    let menu = NSMenu()
    menu.delegate = self
    menu.items = emptyMenuItems()
    item.menu = menu
    keepCurrent(self) { $0.showCount() }
  }

  /// Sessions with a mark or active in the last 15 minutes, subagents left out, grouped by project. Sessions and projects order by
  /// their most pressing mark, then the newest.
  private var groups: [Group] {
    let recent = Date.now.addingTimeInterval(-15 * 60)
    let rank = { (mark: StatusMark?) in mark?.rawValue ?? StatusMark.allCases.count }
    let groups: [Group] = host.app.workspace.projects.compactMap { project in
      let sessions = project.sessions.filter { !$0.isArchived && $0.agent == nil }.compactMap { session -> (session: Session, mark: StatusMark?)? in
        let mark = StatusMark(session)
        // A blank conversation the app opened is not activity.
        let isRecent = session.lastActive > recent && (session.live == nil || session.lastTurnStartedAt != nil)
        return mark != nil || isRecent ? (session, mark) : nil
      }
      guard !sessions.isEmpty else { return nil }

      return (project.path.lastPathComponent, sessions.sorted { (rank($0.mark), $1.session.lastActive) < (rank($1.mark), $0.session.lastActive) })
    }
    let newest = { (group: Group) in group.sessions.map(\.session.lastActive).max() ?? .distantPast }
    return groups.sorted { (rank($0.sessions[0].mark), newest($1), $0.name) < (rank($1.sessions[0].mark), newest($0), $1.name) }
  }

  private func showCount() {
    let badge = host.app.statusBadge
    let count = badge.count
    let summary = String(localized: .toolbarStatusSessionsCount(count: count))
    let active = badge.isDone || badge.isRunning
    let symbol = NSImage(systemSymbolName: active ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right", accessibilityDescription: summary)
    item.image = symbol

    // Filled while a conversation runs or finished unread. The left bubble is the palette's secondary layer: accent when unread, gray while running.
    if badge.isDone {
      item.image = symbol?.withSymbolConfiguration(.init(paletteColors: [.labelColor, .controlAccentColor]))
    } else if badge.isRunning {
      item.image = symbol?.withSymbolConfiguration(.init(paletteColors: [.labelColor, .secondaryLabelColor]))
    }

    item.badge = count > 0 ? .count(count) : nil
    item.toolTip = count == 0 ? item.label : summary
  }

  private func emptyMenuItems() -> [NSMenuItem] {
    let empty = NSMenuItem(title: String(localized: .toolbarStatusSessionsEmpty), action: nil, keyEquivalent: "")
    empty.isEnabled = false
    return [NSMenuItem(), empty]
  }

  /// Built as the menu opens, so sessions leave the recent window without a timer. Like a pull-down button, the toolbar item
  /// takes the first item as its title and leaves it out of the menu, so a blank one leads.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let groups = groups

    guard !groups.isEmpty else {
      menu.items = emptyMenuItems()
      return
    }

    menu.items = [NSMenuItem()] + groups.flatMap { group in
      [NSMenuItem.sectionHeader(title: group.name)] + group.sessions.map { session, _ in
        let item = NSMenuItem(title: session.rowTitle, action: #selector(showSession(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = session
        let shown = SessionMark(session)?.mark
        item.toolTip = shown?.label
        item.image = menuStatusImage(shown)

        // macOS 27 hides menu item images unless asked to show them.
        if #available(macOS 27, *) { item.preferredImageVisibility = .visible }

        return item
      }
    }
  }

  @objc private func showSession(_ sender: NSMenuItem) {
    guard let session = sender.representedObject as? Session else { return }

    host.app.showConversation(session, in: host)
  }
}
