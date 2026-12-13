import AppKit
import ClaudeWorkspace
import TheseusCore

/// A toolbar pull-down listing every project's conversations that show a status dot or were active in the last 15 minutes,
/// grouped by project, with the count of those with a status badged on its symbol in the color of the most pressing one.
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
    menuNeedsUpdate(menu)
    item.menu = menu
    keepCurrent(self) { $0.showCount() }
  }

  /// Sessions with a mark or active in the last 15 minutes, subagents left out, grouped by project. Sessions and projects order by
  /// their most pressing mark, then the newest.
  private var groups: [Group] {
    let recent = Date.now.addingTimeInterval(-15 * 60)
    let rank = { (mark: StatusMark?) in mark?.rawValue ?? StatusMark.allCases.count }
    let groups: [Group] = host.app.workspace.projects.compactMap { project in
      let sessions = project.sessions.filter { !$0.isArchived && $0.agentRoot == nil }.compactMap { session -> (session: Session, mark: StatusMark?)? in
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
    let marks = host.app.workspace.projects.flatMap(\.sessions).filter { !$0.isArchived && $0.agentRoot == nil }.compactMap(StatusMark.init)
    let summary = String(localized: .toolbarStatusSessionsCount(count: marks.count))
    item.image = badgedImage(marks.count, color: marks.min { $0.rawValue < $1.rawValue }?.color, label: summary)
    item.toolTip = marks.isEmpty ? item.label : summary
  }

  /// Built as the menu opens, so sessions leave the recent window without a timer. Like a pull-down button, the toolbar item
  /// takes the first item as its title and leaves it out of the menu, so a blank one leads.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let groups = groups

    guard !groups.isEmpty else {
      let empty = NSMenuItem(title: String(localized: .toolbarStatusSessionsEmpty), action: nil, keyEquivalent: "")
      empty.isEnabled = false
      menu.items = [NSMenuItem(), empty]
      return
    }

    menu.items = [NSMenuItem()] + groups.flatMap { group in
      [NSMenuItem.sectionHeader(title: group.name)] + group.sessions.map { session, mark in
        let item = NSMenuItem(title: session.rowTitle, action: #selector(showSession(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = session
        item.toolTip = mark?.title
        item.image = statusStrip(mark.map { [$0] } ?? [], slots: 1)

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

  /// The symbol with `count` in a filled capsule over its top right corner, left off at zero.
  private func badgedImage(_ count: Int, color: NSColor?, label: String) -> NSImage {
    let symbol = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: label)!.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))!
    guard count > 0, let color else { return symbol }

    let text = (count > 99 ? "99+" : "\(count)") as NSString
    let font = NSFont.systemFont(ofSize: 9, weight: .bold)
    let textSize = text.size(withAttributes: [.font: font])
    let badge = NSSize(width: max(13, ceil(textSize.width) + 6), height: 13)
    let size = NSSize(width: symbol.size.width + badge.width / 2, height: symbol.size.height + 4)

    let image = NSImage(size: size, flipped: false) { rect in
      // Drawn when the toolbar draws, so the symbol and colors follow its appearance.
      let tinted = symbol.withSymbolConfiguration(.init(paletteColors: [.labelColor])) ?? symbol
      tinted.draw(in: NSRect(x: 0, y: 0, width: symbol.size.width, height: symbol.size.height))
      let frame = NSRect(x: rect.width - badge.width, y: rect.height - badge.height, width: badge.width, height: badge.height)
      NSColor.windowBackgroundColor.setFill()
      NSBezierPath(roundedRect: frame.insetBy(dx: -1.5, dy: -1.5), xRadius: badge.height / 2 + 1.5, yRadius: badge.height / 2 + 1.5).fill()
      color.setFill()
      NSBezierPath(roundedRect: frame, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
      text.draw(at: NSPoint(x: frame.midX - textSize.width / 2, y: frame.midY - textSize.height / 2), withAttributes: [.font: font, .foregroundColor: NSColor.white])
      return true
    }

    image.accessibilityDescription = label
    return image
  }
}
