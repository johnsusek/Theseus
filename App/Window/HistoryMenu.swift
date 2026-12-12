import AppKit
import ClaudeWorkspace
import TheseusCore

/// Fills the History menu below its commands: the projects last active, the newest conversations of every project, and a submenu for
/// each earlier day of the last week. A search field above the commands narrows the rows to the conversations matching it.
/// The commands have shortcuts, so unlike the project menus it leaves `menuHasKeyEquivalent` out.
@MainActor
final class HistoryMenuDelegate: NSObject, NSMenuDelegate, NSSearchFieldDelegate {
  private unowned let app: AppDelegate
  private let search = NSSearchField(frame: NSRect(x: 14, y: 4, width: 212, height: 22))
  let searchItem = NSMenuItem()

  init(app: AppDelegate) {
    self.app = app
    super.init()
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
    container.autoresizingMask = .width
    search.autoresizingMask = .width
    search.placeholderString = String(localized: .historySearch)
    search.delegate = self
    container.addSubview(search)
    searchItem.view = container
  }

  func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

  /// Puts the cursor in the search field once the menu's window shows it.
  func menuWillOpen(_ menu: NSMenu) {
    perform(#selector(focusSearch), with: nil, afterDelay: 0, inModes: [.eventTracking])
  }

  @objc private func focusSearch() { search.window?.makeFirstResponder(search) }

  func menuDidClose(_ menu: NSMenu) {
    search.stringValue = ""

    for item in menu.items { item.isHidden = false }
  }

  /// Return opens the first match.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard commandSelector == #selector(NSResponder.insertNewline(_:)), !search.stringValue.isEmpty, let menu = searchItem.menu else { return false }
    guard let session = menu.items.lazy.compactMap({ $0.representedObject as? Session }).first else { return true }

    menu.cancelTracking()
    app.showConversation(session)
    return true
  }

  // The field's action waits for a timer that menu tracking never runs, so the rows follow each edit instead.
  func controlTextDidChange(_ notification: Notification) {
    guard let menu = searchItem.menu else { return }

    fill(menu)
  }

  private func fill(_ menu: NSMenu) {
    var rows = search.stringValue.isEmpty ? listingRows() : searchRows()

    // Without an action the item is disabled.
    if rows.isEmpty { rows = [.separator(), NSMenuItem(title: String(localized: .menuHistoryNone), action: nil, keyEquivalent: "")] }

    // The commands stay in the menu, so a shortcut pressed while the rows change still finds its item.
    for item in menu.items.drop(while: { !$0.isSeparatorItem }) { menu.removeItem(item) }

    for row in rows { menu.addItem(row) }

    // While searching, the matches sit right under the field, so Down reaches the first one.
    for item in menu.items.prefix(while: { !$0.isSeparatorItem }) where item !== searchItem { item.isHidden = !search.stringValue.isEmpty }

    rows.first?.isHidden = !search.stringValue.isEmpty
  }

  /// The newest conversations matching the search, as the History page filters.
  private func searchRows() -> [NSMenuItem] {
    let scratch = app.workspace.scratchDirectory
    let found = historySearch(app.workspace.projects, search: search.stringValue) { projectTitle(of: $0, scratch: scratch) }

    if found.isEmpty { return [] }

    return [.separator()] + sessionItems(found, slots: found.contains { StatusMark($0) != nil } ? 1 : 0)
  }

  private func listingRows() -> [NSMenuItem] {
    let listing = historyListing(app.workspace.projects, open: app.openProjects, now: .now) { FileManager.default.fileExists(atPath: $0.path) }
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

    return rows
  }

  /// A row for each session: its title after its status mark. Each item carries its session.
  private func sessionItems(_ sessions: [Session], slots: Int) -> [NSMenuItem] {
    sessions.map { session in
      let title = session.rowTitle
      let item = NSMenuItem(title: title, action: #selector(showSession(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = session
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
