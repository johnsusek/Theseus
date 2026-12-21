import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore
import TheseusUI

enum SidebarMenu: CaseIterable {
  case grouping, order

  var title: String {
    switch self {
    case .grouping: String(localized: .menuViewGroupBy)
    case .order: String(localized: .menuViewSortBy)
    }
  }

  /// This menu for the list `commands` changes; the sort menu holds the grouping too.
  @MainActor func menu(_ commands: SessionListCommands) -> NSMenu {
    let section = { (kind: SidebarMenu) in [NSMenuItem.sectionHeader(title: kind.title)] + sidebarMenuItems(kind, commands) }
    let menu = NSMenu(title: title)
    menu.items = section(self)

    if self == .order { menu.items += [.separator()] + section(.grouping) }

    return menu
  }
}

/// Items for the View menu, the sidebar's bar and the toolbar's sidebar menus, aimed at the sidebar `commands` changes.
/// With no `commands`, as in the View menu, they reach the front window's sidebar.
@MainActor
func sidebarMenuItems(_ kind: SidebarMenu, _ commands: SessionListCommands?) -> [NSMenuItem] {
  let item = { (title: String, action: Selector, tag: Int) in
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.tag = tag
    item.target = commands
    return item
  }

  switch kind {
  case .grouping:
    return SidebarStyle.Grouping.allCases.map { item($0.title, #selector(SessionListCommands.groupSidebar(_:)), $0.rawValue) }
  case .order:
    return SidebarStyle.Order.allCases.map { item($0.title, #selector(SessionListCommands.sortSidebar(_:)), $0.rawValue) }
  }
}

/// A list or view whose selection Pin and Add Bookmark act on, found by walking the responder chain from the window's first responder.
@MainActor
protocol LinkSource: AnyObject {
  var selectedLinks: [ItemLink] { get }
}

/// Pin or Unpin and Add or Remove Bookmark items for `links`, which `SessionCommands` titles as it validates them. A page has no Pin.
@MainActor
func linkMenuItems(_ links: [ItemLink], target: AnyObject? = nil) -> [NSMenuItem] {
  let commands = [(LocalizedStringResource.menuConversationPin, #selector(SessionCommands.togglePinned(_:))), (.bookmarkAdd, #selector(SessionCommands.toggleBookmark(_:)))]

  return commands.filter { $0.1 != #selector(SessionCommands.togglePinned(_:)) || !links.contains { $0.kind == .page } }.map { title, action in
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
    item.target = target
    item.representedObject = links
    return item
  }
}

/// The running subagents among `sessions` that this app's processes own, with the task id that stops each.
@MainActor
func stoppableAgents(_ sessions: [Session]) -> [(LiveSession, String)] {
  sessions.compactMap { session in
    guard session.isAgentRunning, let live = session.agentRoot?.live, live.isRunning, let taskId = session.agentTask?.taskId else { return nil }

    return (live, taskId)
  }
}

/// Stops the running subagents among `sessions`, reporting a failure on `window`.
@MainActor
func stopRunningAgents(_ sessions: [Session], window: NSWindow?) {
  let agents = stoppableAgents(sessions)

  Task { [weak window] in
    var failure: (any Error)?

    for (live, taskId) in agents {
      do {
        try await live.engine.stopTask(taskId)
      } catch {
        failure = error
      }
    }

    if let failure { showError(failure, as: String(localized: .conversationAgentStopFailed), on: window) }
  }
}

/// Sort, grouping, filter and row commands for a project window's sidebar, which set the window's sidebar choices. They apply while a
/// project window with a sidebar is in front.
@MainActor @Observable
final class SessionListCommands: NSObject, NSMenuItemValidation {
  var query = ""
  var filter = ConversationFilter()
  @ObservationIgnored private unowned let window: ProjectWindowState

  init(window: ProjectWindowState) {
    self.window = window
    super.init()
  }

  @objc func sortSidebar(_ sender: NSMenuItem) {
    guard let order = SidebarStyle.Order(rawValue: sender.tag) else { return }

    window.sessionStyle.order = order
  }

  @objc func groupSidebar(_ sender: NSMenuItem) {
    guard let grouping = SidebarStyle.Grouping(rawValue: sender.tag) else { return }

    window.sessionStyle.grouping = grouping
  }

  @objc func toggleSidebarFilter(_ sender: Any?) { filter.isOn.toggle() }

  /// Checking or unchecking a status, whose item carries its `SidebarStatus` tag, turns the filter on.
  @objc func filterSidebarByStatus(_ sender: NSMenuItem) {
    guard let status = SidebarStatus(rawValue: sender.tag) else { return }

    if filter.statuses.contains(status) { filter.statuses.remove(status) } else { filter.statuses.insert(status) }

    filter.isOn = true
  }

  @objc func filterSidebarPinned(_ sender: Any?) {
    filter.keepsPinned.toggle()
    filter.isOn = true
  }

  /// The filter bar's filter menu: Filter on or off, then the statuses and Pinned it keeps.
  var filterMenu: NSMenu {
    let item = { (title: String, action: Selector, tag: Int) in
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.tag = tag
      item.target = self
      return item
    }
    let menu = NSMenu(title: String(localized: .projectsFilter))
    menu.items = [item(String(localized: .projectsFilter), #selector(toggleSidebarFilter(_:)), 0), .separator()]
      + SidebarStatus.allCases.map { item($0.title, #selector(filterSidebarByStatus(_:)), $0.rawValue) }
      + [.separator(), item(String(localized: SidebarSection.pinnedTitle), #selector(filterSidebarPinned(_:)), 0)]
    return menu
  }

  @objc func showResponseLines(_ sender: NSMenuItem) { window.sessionStyle.responseLines = sender.tag }

  @objc func toggleLastPrompt(_ sender: Any?) { window.sessionStyle.showsPrompt.toggle() }

  @objc func toggleStatusLine(_ sender: Any?) { window.sessionStyle.showsStatus.toggle() }

  @objc func toggleFilterBar(_ sender: Any?) { window.showsFilterBar.toggle() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let style = window.sessionStyle

    switch menuItem.action {
    case #selector(sortSidebar(_:)): menuItem.state = menuItem.tag == style.order.rawValue ? .on : .off
    case #selector(groupSidebar(_:)):
      menuItem.state = menuItem.tag == style.grouping.rawValue ? .on : .off
    case #selector(toggleSidebarFilter(_:)): menuItem.state = filter.isOn ? .on : .off
    case #selector(filterSidebarByStatus(_:)): menuItem.state = SidebarStatus(rawValue: menuItem.tag).map(filter.statuses.contains) == true ? .on : .off
    case #selector(filterSidebarPinned(_:)): menuItem.state = filter.keepsPinned ? .on : .off
    case #selector(showResponseLines(_:)): menuItem.state = menuItem.tag == style.responseLines ? .on : .off
    case #selector(toggleLastPrompt(_:)): menuItem.title = String(localized: style.showsPrompt ? .menuViewHideLastPrompt : .menuViewShowLastPrompt)
    case #selector(toggleStatusLine(_:)): menuItem.title = String(localized: style.showsStatus ? .menuViewHideStatusLine : .menuViewShowStatusLine)
    case #selector(toggleFilterBar(_:)): menuItem.title = String(localized: window.showsFilterBar ? .menuViewHideFilterBar : .menuViewShowFilterBar)
    default: break
    }

    // The quick conversation and an app's panel have no sidebar to change.
    return window.container != nil && NSApp.mainWindow?.windowController is ProjectWindowController
  }
}
