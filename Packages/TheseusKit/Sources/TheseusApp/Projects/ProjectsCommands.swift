import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// The Projects window's commands, for the table's context menu, the toolbar and the menu bar. A menu bar command acts on the table's
/// selection, and on nothing while a section's pane hides the table; a context menu item on the conversations or groups it opened for.
extension ProjectsWindowController: NSMenuItemValidation {
  private func commandSessions(_ sender: Any?) -> [Session] {
    guard let sessions = (sender as? NSMenuItem)?.representedObject as? [Session] else { return pane == nil ? table.selectedSessions : [] }

    return sessions
  }

  /// The context menu for `sessions`, or for `groups` when no conversation is among the rows it opened for.
  func menuItems(_ sessions: [Session], _ groups: [GroupRow]) -> [NSMenuItem] {
    let item = { (title: LocalizedStringResource, action: Selector, object: Any) in
      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = object
      item.showMenuBarShortcut()
      return item
    }

    guard !sessions.isEmpty else {
      let folders = groups.compactMap { $0.group.project?.path }
      if folders.count == 1, isFolderless(folders[0]) { return [item(.projectDelete, #selector(deleteProject(_:)), folders[0])] }

      let shown = folders.filter(canReveal)
      return shown.isEmpty ? [] : [item(.changesReveal, #selector(revealProjects(_:)), shown)]
    }

    let requests: [(LocalizedStringResource, Selector)] = [(.Shared.menuConversationAllow, #selector(allowRequest(_:))), (.Shared.menuConversationDeny, #selector(denyRequest(_:)))]
    let items = SessionItems.items(sessions, target: self, extra: permissionRequests(sessions).isEmpty ? [] : requests)
    let stops = [
      (LocalizedStringResource.menuConversationStop, #selector(stopSession(_:)), !running(sessions).isEmpty),
      (.menuConversationStopSubagents, #selector(stopAgents(_:)), !stoppableAgents(sessions).isEmpty)
    ].filter(\.2)

    return stops.isEmpty ? items : items + [.separator()] + stops.map { item($0.0, $0.1, sessions) }
  }

  /// A project row's context menu in the sidebar. One made by name alone has no folder to show, and deletes rather than being removed.
  func projectMenuItems(_ project: URL) -> [NSMenuItem] {
    let new = NSMenuItem(title: String(localized: .menuFileNewConversation), action: #selector(newConversationInProject(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: #selector(revealProjects(_:)), keyEquivalent: "")
    let remove = NSMenuItem(title: String(localized: .projectsRemove), action: #selector(removeProject(_:)), keyEquivalent: "")
    let delete = NSMenuItem(title: String(localized: .projectDelete), action: #selector(deleteProject(_:)), keyEquivalent: "")
    new.representedObject = project
    reveal.representedObject = [project]
    remove.representedObject = project
    delete.representedObject = project

    for item in [new, reveal, remove, delete] { item.target = self }

    new.showMenuBarShortcut(of: #selector(newConversation(_:)))
    return isFolderless(project) ? [new, .separator(), delete] : [new, .separator(), reveal, .separator(), remove]
  }

  /// The project a context menu opened for, or for the menu bar the sidebar's.
  private func projectToDelete(_ sender: Any?) -> URL? {
    let project = (sender as? NSMenuItem)?.representedObject as? URL ?? sidebar.scope?.project.path
    return project.flatMap { isFolderless($0) ? $0 : nil }
  }

  /// Project > Delete Project… and the context menus' item, for a project made by name alone.
  @objc func deleteProject(_ sender: Any?) {
    guard let project = projectToDelete(sender), let window else { return }

    services.deleteProject(project, in: window)
  }

  /// Asks, then takes the project out of Claude: its conversations go to the Trash and its windows close. Its folder stays.
  @objc func removeProject(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? URL, let window else { return }

    let project = services.workspace.project(at: path)
    let alert = NSAlert()
    alert.messageText = String(localized: .projectsRemoveTitle(name: project.name))
    alert.informativeText = String(localized: .projectsRemoveDetail)
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.addButton(withTitle: String(localized: .projectsRemoveConfirm)).hasDestructiveAction = true

    Task {
      guard await alert.beginSheetModal(for: window) == .alertSecondButtonReturn else { return }

      do {
        try await services.workspace.remove(project)
      } catch {
        return showError(error, as: String(localized: .projectsRemoveFailed), on: window)
      }

      for host in services.windows.all where host.project.standardizedFileURL.path == project.path.path { host.window?.close() }
    }
  }

  // MARK: Conversations

  /// File > New Conversation starts one in a project's own window: the sidebar's project, else the selected row's, else the one with
  /// the latest activity.
  @objc func newConversation(_ sender: Any?) {
    guard let project = newConversationProject else { return services.windows.newConversation() }

    services.windows.openConversation(in: project.path)
  }

  /// Where New Conversation starts, nil with no project listed.
  var newConversationProject: Project? {
    let selected = table.selectedItems.lazy.compactMap { item in
      ((item as? Session).map { ($0.agentRoot ?? $0).project } ?? (item as? GroupRow)?.group.project)
    }.first
    let latest = layout.projects.max { first, second in (first.sessions.map(\.lastActive).max() ?? .distantPast) < (second.sessions.map(\.lastActive).max() ?? .distantPast) }

    return sidebar.scope?.project ?? selected ?? latest?.project
  }

  @objc func newConversationInProject(_ sender: NSMenuItem) {
    guard let project = sender.representedObject as? URL else { return }

    services.windows.openConversation(in: project)
  }

  /// Selects the next conversation after the selected one that waits or is unread, wrapping around, so the preview shows it.
  @objc func showNextNeedingAttention(_ sender: Any?) {
    guard let next = nextNeedingAttention else { return }

    table.select([next])
  }

  private var nextNeedingAttention: Session? {
    let listed = table.listedSessions
    let current = table.selectedSessions.last
    let start = listed.firstIndex { $0 === current }.map { $0 + 1 } ?? 0

    return (listed[start...] + listed[..<start]).first { $0.state.needsAttention }
  }

  /// The permission requests the sessions wait on, one each, oldest first.
  private func permissionRequests(_ sessions: [Session]) -> [(Session, PermissionRequest)] {
    sessions.compactMap { session in session.request.flatMap { RequestKind($0) == .permission ? (session, $0) : nil } }
  }

  /// The processes of the sessions in the middle of a turn.
  private func running(_ sessions: [Session]) -> [LiveSession] {
    sessions.compactMap { session in session.activityState == .working && session.live?.isRunning == true ? session.live : nil }
  }

  @objc func openInNewWindow(_ sender: Any?) {
    for session in commandSessions(sender) { services.windows.showConversationInNewWindow(session) }
  }

  /// Conversation > Allow and Deny answer the oldest permission request of each conversation, as its row's buttons would.
  @objc func allowRequest(_ sender: Any?) {
    for (session, request) in permissionRequests(commandSessions(sender)) { session.answerPermission(request, allow: true) }
  }

  @objc func denyRequest(_ sender: Any?) {
    for (session, request) in permissionRequests(commandSessions(sender)) { session.answerPermission(request, allow: false) }
  }

  @objc func stopSession(_ sender: Any?) {
    for live in running(commandSessions(sender)) {
      Task { [weak self] in
        do {
          try await live.interrupt()
        } catch {
          showError(error, as: String(localized: .Shared.conversationStopFailed), on: self?.window)
        }
      }
    }
  }

  @objc func stopAgents(_ sender: Any?) { stopRunningAgents(commandSessions(sender), window: window) }

  @objc func markSessionsRead(_ sender: Any?) {
    let sessions = commandSessions(sender)

    perform(String(localized: .sidebarMarkReadFailed)) {
      for session in sessions where session.isUnread { try services.markRead(session) }
    }
  }

  /// Pins every conversation, or unpins them when all are pinned already.
  @objc func togglePinned(_ sender: Any?) {
    let sessions = commandSessions(sender)
    let pinning = sessions.contains { !$0.isPinned }

    perform(String(localized: .sidebarPinFailed)) {
      for session in sessions where session.isPinned != pinning { try services.workspace.setPinned(session, pinning) }
    }
  }

  @objc func toggleBookmark(_ sender: Any?) {
    let links = commandSessions(sender).map(ItemLink.conversation)

    perform(String(localized: .bookmarkFailed)) { try services.bookmarkStore.toggleBookmark(links) }
  }

  /// Archives every conversation, or unarchives them when all are archived already.
  @objc func toggleArchived(_ sender: Any?) {
    let sessions = commandSessions(sender)
    let archiving = sessions.contains { !$0.isArchived }

    setArchived(sessions.filter { $0.isArchived != archiving }, archiving)
  }

  /// Delete in the table: archives the conversations that are not archived yet.
  func archive(_ sessions: [Session]) {
    guard !sessions.isEmpty else { return NSSound.beep() }

    setArchived(sessions, true)
  }

  /// Archives or unarchives `sessions`, with an undo step that flips them back.
  private func setArchived(_ sessions: [Session], _ archiving: Bool) {
    perform(String(localized: .sidebarArchiveFailed)) {
      for session in sessions { try services.workspace.setArchived(session, archiving) }
    }

    let changed = sessions.filter { $0.isArchived == archiving }

    guard !changed.isEmpty, let undo = window?.undoManager else { return }

    undo.registerUndo(withTarget: self) { $0.setArchived(changed, !archiving) }

    // While undoing or redoing, the stack carries the original name over, so Redo reads "Redo Archive".
    guard !undo.isUndoing, !undo.isRedoing else { return }

    undo.setActionName(String(localized: archiving ? .menuConversationArchive : .menuConversationUnarchive))
  }

  /// Edits the conversation's title in its row.
  @objc func renameSession(_ sender: Any?) {
    let sessions = commandSessions(sender)

    guard sessions.count == 1, table.beginRename(sessions[0]) else { return NSSound.beep() }
  }

  /// A title typed in a row; an empty one goes back to the CLI's own.
  func rename(_ session: Session, to title: String) {
    perform(String(localized: .sidebarRenameFailed)) { try services.workspace.rename(session, to: title.isEmpty ? nil : title) }
  }

  @objc func revealProjects(_ sender: NSMenuItem) {
    guard let folders = sender.representedObject as? [URL] else { return }

    NSWorkspace.shared.activateFileViewerSelecting(folders)
  }

  private func perform(_ failure: String, _ change: () throws -> Void) {
    do {
      try change()
    } catch {
      showError(error, as: failure, on: window)
    }
  }

  // MARK: View

  /// View > Sort By, whose items carry `SidebarStyle.Order` tags. Picking an order runs it forwards.
  @objc func sortSidebar(_ sender: NSMenuItem) {
    guard let order = SidebarStyle.Order(rawValue: sender.tag) else { return }

    style.order = order
    style.isReversed = false
  }

  /// View > Group By's None, Date and Status, whose items carry `SidebarStyle.Grouping` tags.
  @objc func groupSidebar(_ sender: NSMenuItem) {
    guard let grouping = SidebarStyle.Grouping(rawValue: sender.tag) else { return }

    style.grouping = projectsGrouping(grouping)
  }

  /// View > Group By > Project, which only this window offers.
  @objc func groupByProject(_ sender: Any?) { style.grouping = .project }

  /// The sidebar's sort menu, whose items carry `ProjectsListOrder` and `SidebarStyle.Grouping` tags.
  @objc func sortProjects(_ sender: NSMenuItem) {
    guard let order = ProjectsListOrder(rawValue: sender.tag) else { return }

    style.sidebar.order = order
  }

  @objc func groupProjects(_ sender: NSMenuItem) {
    guard let grouping = SidebarStyle.Grouping(rawValue: sender.tag) else { return }

    style.sidebar.grouping = grouping
  }

  /// The sidebar's date filter, whose items carry `ProjectsRecency` tags.
  @objc func filterProjects(_ sender: NSMenuItem) {
    guard let recency = ProjectsRecency(rawValue: sender.tag) else { return }

    style.sidebar.recency = recency
  }

  @objc func toggleConversationFilter(_ sender: Any?) { style.filter.isOn.toggle() }

  /// View > Filter By's statuses, whose items carry `SidebarStatus` tags. Checking or unchecking one turns the filter on.
  @objc func filterByStatus(_ sender: NSMenuItem) {
    guard let status = SidebarStatus(rawValue: sender.tag) else { return }

    if style.filter.statuses.contains(status) { style.filter.statuses.remove(status) } else { style.filter.statuses.insert(status) }

    style.filter.isOn = true
  }

  @objc func filterPinned(_ sender: Any?) {
    style.filter.keepsPinned.toggle()
    style.filter.isOn = true
  }

  @objc func toggleShowArchived(_ sender: Any?) { style.showsArchived.toggle() }

  @objc func togglePreview(_ sender: Any?) { style.showsPreview.toggle() }

  @objc func showAsTable(_ sender: Any?) { style.iconLists.remove(listKey) }

  @objc func showAsIcons(_ sender: Any?) { style.iconLists.insert(listKey) }

  /// The toolbar's Table or Icons picker.
  @objc func pickListView(_ sender: NSToolbarItemGroup) {
    if sender.selectedIndex == 1 { return showAsIcons(sender) }

    showAsTable(sender)
  }

  private func projectsGrouping(_ grouping: SidebarStyle.Grouping) -> ProjectsGrouping {
    switch grouping {
    case .none: .none
    case .date: .date
    case .status: .status
    }
  }

  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let sessions = commandSessions(menuItem)

    switch menuItem.action {
    case #selector(openInNewWindow(_:)), #selector(togglePinned(_:)), #selector(toggleBookmark(_:)), #selector(toggleArchived(_:)):
      SessionItems.retitle(menuItem, for: sessions, bookmarks: services.bookmarkStore)
      return !sessions.isEmpty
    case #selector(allowRequest(_:)), #selector(denyRequest(_:)): return !permissionRequests(sessions).isEmpty
    case #selector(stopSession(_:)): return !running(sessions).isEmpty
    case #selector(stopAgents(_:)): return !stoppableAgents(sessions).isEmpty
    case #selector(markSessionsRead(_:)): return sessions.contains(where: \.isUnread)
    case #selector(renameSession(_:)): return sessions.count == 1
    case #selector(showNextNeedingAttention(_:)): return pane == nil && nextNeedingAttention != nil
    case #selector(deleteProject(_:)): return projectToDelete(menuItem) != nil
    case #selector(goBack(_:)): return navigator.canGoBack
    case #selector(goForward(_:)): return navigator.canGoForward
    case #selector(performTextFinderAction(_:)): return menuItem.tag == NSTextFinder.Action.showFindInterface.rawValue && toolbar?.showsSearch == true
    case #selector(sortProjects(_:)):
      menuItem.state = menuItem.tag == style.sidebar.order.rawValue ? .on : .off
      return true
    case #selector(groupProjects(_:)):
      menuItem.state = menuItem.tag == style.sidebar.grouping.rawValue ? .on : .off
      // By section, the projects sit under Conversations, where headers can't go.
      return sidebar.arrangement == .projects
    case #selector(filterProjects(_:)):
      menuItem.state = menuItem.tag == style.sidebar.recency.rawValue ? .on : .off
      return true
    case #selector(sortSidebar(_:)): menuItem.state = menuItem.tag == style.order.rawValue ? .on : .off
    case #selector(groupSidebar(_:)): menuItem.state = SidebarStyle.Grouping(rawValue: menuItem.tag).map(projectsGrouping) == style.grouping ? .on : .off
    case #selector(groupByProject(_:)): menuItem.state = style.grouping == .project ? .on : .off
    case #selector(toggleConversationFilter(_:)): menuItem.state = style.filter.isOn ? .on : .off
    case #selector(filterByStatus(_:)): menuItem.state = SidebarStatus(rawValue: menuItem.tag).map(style.filter.statuses.contains) == true ? .on : .off
    case #selector(filterPinned(_:)): menuItem.state = style.filter.keepsPinned ? .on : .off
    case #selector(toggleShowArchived(_:)): menuItem.state = style.showsArchived ? .on : .off
    case #selector(togglePreview(_:)):
      menuItem.title = String(localized: style.showsPreview ? .projectsHidePreview : .projectsShowPreview)
      return true
    case #selector(showAsTable(_:)):
      menuItem.state = showsIcons ? .off : .on
      return true
    case #selector(showAsIcons(_:)):
      menuItem.state = showsIcons ? .on : .off
      return true
    default: return true
    }

    // The View menu's conversation items sit out while a section's pane shows in place of the conversations.
    return pane == nil
  }
}
