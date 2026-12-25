import AppKit
import ClaudeWorkspace
import TheseusCore

/// A toolbar pull-down listing every project's conversations that show a status mark or were active in the last 15 minutes,
/// grouped by project, with the count of those waiting on you or failed badged on its symbol.
@MainActor
final class StatusSessionsItem: NSObject, NSMenuDelegate {
  typealias Group = (name: String, sessions: [(session: Session, mark: StatusMark?)])

  let item: NSToolbarItem
  private let button: PullDownButton
  private let context: WindowContext

  init(identifier: NSToolbarItem.Identifier, context: WindowContext) {
    self.context = context
    item = NSToolbarItem(itemIdentifier: identifier)
    let menu = NSMenu()
    button = PullDownButton(menu: menu)
    super.init()
    let title = String(localized: .toolbarStatusSessions)
    item.label = title
    item.paletteLabel = title
    button.bezelStyle = .toolbar
    button.imagePosition = .imageOnly
    item.view = button
    menu.delegate = self
    keepCurrent(self) { $0.showCount() }
  }

  /// The summary's sessions with a mark or active in the last 15 minutes, grouped by project. Sessions and projects order by their
  /// most pressing mark, then the newest.
  private var groups: [Group] {
    let recent = Date.now.addingTimeInterval(-15 * 60)
    let rank = { (mark: StatusMark?) in mark?.rawValue ?? StatusMark.allCases.count }
    let shown = context.services.workspaceAttention.sessions.compactMap { session -> (session: Session, mark: StatusMark?)? in
      let mark = StatusMark(session.state)
      // A blank conversation the app opened is not activity.
      let isRecent = session.lastActive > recent && (session.live == nil || session.lastTurnStartedAt != nil)
      return mark != nil || isRecent ? (session, mark) : nil
    }
    let byProject = Dictionary(grouping: shown) { $0.session.project.map(ObjectIdentifier.init) }
    let groups: [Group] = byProject.values.map { sessions in
      (projectTitle(of: sessions[0].session), sessions.sorted { (rank($0.mark), $1.session.lastActive) < (rank($1.mark), $0.session.lastActive) })
    }
    let newest = { (group: Group) in group.sessions.map(\.session.lastActive).max() ?? .distantPast }
    return groups.sorted { (rank($0.sessions[0].mark), newest($1), $0.name) < (rank($1.sessions[0].mark), newest($0), $1.name) }
  }

  private func showCount() {
    let counts = context.services.workspaceAttention.counts
    // The badge counts conversations that wait on you or failed.
    let count = counts[.waiting] + counts[.failed]
    let summary = String(localized: .toolbarStatusSessionsCount(count: count))
    let isDone = counts[.unread] > 0
    let isRunning = counts[.running] > 0
    let symbol = NSImage(systemSymbolName: isDone || isRunning ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right", accessibilityDescription: summary)
    button.image = symbol

    // Filled while a conversation runs or finished unread. The left bubble is the palette's secondary layer: accent when unread, gray while running.
    if isDone {
      button.image = symbol?.withSymbolConfiguration(.init(paletteColors: [.labelColor, .controlAccentColor]))
    } else if isRunning {
      button.image = symbol?.withSymbolConfiguration(.init(paletteColors: [.labelColor, .secondaryLabelColor]))
    }

    item.badge = count > 0 ? .count(count) : nil
    item.toolTip = count == 0 ? item.label : summary
  }

  /// Built as the menu opens, so sessions leave the recent window without a timer.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let groups = groups

    guard !groups.isEmpty else {
      let empty = NSMenuItem(title: String(localized: .toolbarStatusSessionsEmpty), action: nil, keyEquivalent: "")
      empty.isEnabled = false
      menu.items = [empty]
      return
    }

    menu.items = groups.flatMap { group in
      [NSMenuItem.sectionHeader(title: group.name)] + group.sessions.map { session, _ in
        NSMenuItem.session(session, mark: SessionMark(session)?.mark, slotted: true, action: #selector(showSession(_:)), target: self)
      }
    }
  }

  @objc private func showSession(_ sender: NSMenuItem) {
    guard let session = sender.representedObject as? Session else { return }

    context.services.windows.showConversation(session, in: context.controller)
  }
}
