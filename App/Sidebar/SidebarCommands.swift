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

/// Pin or Unpin and Add or Remove Bookmark items for `links`, which the window's validation titles. A page has no Pin.
@MainActor
func linkMenuItems(_ links: [ItemLink], target: AnyObject? = nil) -> [NSMenuItem] {
  let commands = [(LocalizedStringResource.menuConversationPin, #selector(ProjectWindowController.togglePinned(_:))), (.bookmarkAdd, #selector(ProjectWindowController.toggleBookmark(_:)))]

  return commands.filter { $0.1 != #selector(ProjectWindowController.togglePinned(_:)) || !links.contains { $0.kind == .page } }.map { title, action in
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

/// A Move to Folder item's choice: the folder, nil for None, and the sessions a context menu took when it opened, nil for the selection.
struct FolderMove {
  let folderId: String?
  let sessions: [Session]?
}

/// Sort, grouping, filter and row commands for a project window's sidebar, whose filter is its own and the rest shared
/// by every window. They apply while a project window is in front.
@MainActor @Observable
final class SessionListCommands: NSObject, NSMenuItemValidation {
  var query = ""
  var filter = ConversationFilter()

  var style: SidebarStyle {
    get { SidebarSettings.shared.style }
    set { if newValue != SidebarSettings.shared.style { SidebarSettings.shared.style = newValue } }
  }

  @objc func sortSidebar(_ sender: NSMenuItem) {
    guard let order = SidebarStyle.Order(rawValue: sender.tag) else { return }

    style.order = order
  }

  @objc func groupSidebar(_ sender: NSMenuItem) {
    guard let grouping = SidebarStyle.Grouping(rawValue: sender.tag) else { return }

    style.grouping = grouping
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

  @objc func showResponseLines(_ sender: NSMenuItem) { style.responseLines = sender.tag }

  @objc func toggleLastPrompt(_ sender: Any?) { style.showsPrompt.toggle() }

  @objc func toggleStatusLine(_ sender: Any?) { style.showsStatus.toggle() }

  @objc func toggleFilterBar(_ sender: Any?) { SidebarSettings.shared.showsFilterBar.toggle() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
    case #selector(toggleFilterBar(_:)): menuItem.title = String(localized: SidebarSettings.shared.showsFilterBar ? .menuViewHideFilterBar : .menuViewShowFilterBar)
    default: break
    }

    return NSApp.mainWindow?.windowController is ProjectWindowController
  }
}

/// Session commands for the sidebar's selection, its context menu and the Conversation menu.
extension ProjectWindowController: NSMenuItemValidation {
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

  /// The first unarchived session waiting for input or unread after the one on screen in this window's sidebar, wrapping around, then the first
  /// in each other project window's sidebar, front to back.
  private var nextNeedingAttention: (Session, ProjectWindowController)? {
    let listed = listedSessions
    let start = listed.firstIndex { $0 === current?.session }.map { $0 + 1 } ?? 0

    let needsAttention = { (session: Session) in session.state.needsAttention }

    if let session = (listed[start...] + listed[..<start]).first(where: needsAttention) { return (session, self) }

    let others = NSApp.orderedWindows.compactMap { $0.windowController as? ProjectWindowController }.filter { $0 !== self }

    for host in others {
      if let session = host.listedSessions.first(where: needsAttention) { return (session, host) }
    }

    return nil
  }

  @objc func showNextNeedingAttention(_ sender: Any?) {
    guard let (session, host) = nextNeedingAttention else { return }

    app.showConversation(session, in: host)
  }

  @objc func markSessionsRead(_ sender: Any?) {
    let sessions = commandSessions(sender)

    perform(String(localized: .sidebarMarkReadFailed)) {
      for session in sessions { try app.markRead(session) }
    }
  }

  /// The things Pin acts on other than conversations: a context menu's, or the selection of the list or Viewer that has the keyboard.
  /// Nil when neither does, so Pin acts on conversations.
  private func commandLinks(_ sender: Any?) -> [ItemLink]? {
    let represented = (sender as? NSMenuItem)?.representedObject

    if let links = represented as? [ItemLink] { return links }

    if represented is [Session] { return nil }

    var responder = window?.firstResponder

    while let next = responder {
      if let source = next as? LinkSource { return source.selectedLinks }

      responder = next.nextResponder
    }

    return nil
  }

  /// Bookmarks > Pin and the lists' context menus: pins conversations, or the files, artifacts, triggers, servers and tasks selected.
  @objc func togglePinned(_ sender: Any?) {
    if let links = commandLinks(sender) { return perform(String(localized: .sidebarPinFailed)) { try app.linkStore.togglePin(links) } }

    toggleFlag(sender, \.isPinned, failure: String(localized: .sidebarPinFailed), set: app.workspace.setPinned)
  }

  /// What Add Bookmark acts on: the things Pin would, with conversations and Viewer pages as links too.
  private func bookmarkLinks(_ sender: Any?) -> [ItemLink] { commandLinks(sender) ?? commandSessions(sender).map(ItemLink.conversation) }

  /// Bookmarks > Add Bookmark and the lists' context menus.
  @objc func toggleBookmark(_ sender: Any?) {
    let links = bookmarkLinks(sender)
    perform(String(localized: .bookmarkFailed)) { try app.linkStore.toggleBookmark(links) }
  }

  /// Conversation > Archive and the sidebar's context menu.
  @objc func toggleArchived(_ sender: Any?) {
    let sessions = commandSessions(sender)
    let archiving = sessions.contains { !$0.isArchived }
    let targets = sessions.filter { $0.isArchived != archiving }

    toggleFlag(sender, \.isArchived, failure: String(localized: .sidebarArchiveFailed), set: app.workspace.setArchived)

    let changed = targets.filter { $0.isArchived == archiving }

    guard !changed.isEmpty else { return }

    // Undo flips the sessions back, which registers the redo.
    registerUndo(named: String(localized: archiving ? .menuConversationArchive : .menuConversationUnarchive)) { host in
      let item = NSMenuItem()
      item.representedObject = changed
      host.toggleArchived(item)
    }
  }

  /// Registers `undo` under `name`. While undoing or redoing, the stack carries the original name over, so Redo reads "Redo Archive".
  private func registerUndo(named name: String, _ undo: @escaping (ProjectWindowController) -> Void) {
    guard let manager = window?.undoManager else { return }

    manager.registerUndo(withTarget: self, handler: undo)

    guard !manager.isUndoing, !manager.isRedoing else { return }

    manager.setActionName(name)
  }

  /// Edits the row when the session is listed, or opens a rename sheet when the row is unavailable.
  @objc func renameSession(_ sender: Any?) {
    let sessions = commandSessions(sender)

    guard sessions.count == 1, let session = sessions.first else { return }

    showSessionsList()

    guard sidebar?.beginRename(session) != true, let window else { return }

    let rename = String(localized: .menuConversationRename)
    Task { [weak self] in
      guard let title = await askText(rename, initial: session.title ?? "", confirm: rename, width: 300, on: window) else { return }

      self?.commitRename(session, to: title.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  /// A title typed in a sidebar row; an empty one goes back to the CLI's own.
  func commitRename(_ session: Session, to title: String) {
    perform(String(localized: .sidebarRenameFailed)) { try app.workspace.rename(session, to: title.isEmpty ? nil : title) }
  }

  // MARK: Folders

  /// Project > New Folder and the sidebar's menu: adds an untitled folder and edits its name in its row.
  @objc func newFolder(_ sender: Any?) { makeFolder(filing: []) }

  /// Move to Folder > New Folder with Selection: files the sessions in a new folder, then edits its name.
  @objc func newFolderWithSelection(_ sender: Any?) { makeFolder(filing: fileable(commandSessions(sender))) }

  private func makeFolder(filing sessions: [Session]) {
    let project = workspaceProject ?? app.workspace.project(at: project)

    // An empty folder has no row while the list is filtered, so the filter goes first.
    showSessionsList()
    split.container?.clearConversationFilter()

    perform(String(localized: .sidebarFolderFailed)) {
      let folder = try app.workspace.createFolder(in: project, named: String(localized: .sidebarFolderUntitled))
      try app.workspace.setFolder(folder.id, for: sessions)
      refreshSidebar()
      if sidebar?.beginRename(folder) != true { NSSound.beep() }
    }
  }

  /// A folder's context menu item's folder, or the folder selected in the sidebar for the Project menu.
  private func commandFolder(_ sender: Any?) -> SessionFolder? {
    if let folder = (sender as? NSMenuItem)?.representedObject as? SessionFolder { return folder }

    return split.shows(.sessions) ? sidebar?.selectedFolder : nil
  }

  @objc func renameFolder(_ sender: Any?) {
    guard let folder = commandFolder(sender) else { return }

    showSessionsList()

    if sidebar?.beginRename(folder) != true { NSSound.beep() }
  }

  func commitFolderRename(_ id: String, to name: String) {
    guard let project = workspaceProject else { return }

    perform(String(localized: .sidebarFolderFailed)) { try app.workspace.renameFolder(id, in: project, to: name) }
  }

  /// A folder's Delete Folder: its conversations go back to the list outside the folders.
  @objc func deleteFolder(_ sender: Any?) {
    guard let folder = commandFolder(sender) else { return }

    removeFolder(folder.id)
  }

  /// Deletes the folder, with an undo step that puts it back in its place with its conversations.
  private func removeFolder(_ id: String) {
    guard let project = workspaceProject, let index = project.folders.firstIndex(where: { $0.id == id }) else { return }

    let folder = project.folders[index]
    let filed = project.sessions.filter { $0.folderId == id }

    do {
      try app.workspace.deleteFolder(id, in: project)
    } catch {
      return showError(error, as: String(localized: .sidebarFolderFailed), on: window)
    }

    registerUndo(named: String(localized: .sidebarFolderDelete)) { $0.restoreFolder(folder, at: index, filing: filed) }
  }

  private func restoreFolder(_ folder: SessionFolder, at index: Int, filing sessions: [Session]) {
    let project = workspaceProject ?? app.workspace.project(at: project)

    do {
      try app.workspace.restoreFolder(folder, at: index, in: project)
      try app.workspace.setFolder(folder.id, for: sessions.filter { app.workspace.session($0.id) === $0 })
    } catch {
      return showError(error, as: String(localized: .sidebarFolderFailed), on: window)
    }

    registerUndo(named: String(localized: .sidebarFolderDelete)) { $0.removeFolder(folder.id) }
  }

  @objc func moveToFolder(_ sender: NSMenuItem) {
    guard let move = sender.representedObject as? FolderMove else { return }

    fileSessions(move.sessions ?? commandSessions(nil), in: move.folderId)
  }

  /// Files the project's top-level conversations among `sessions` in the folder, or takes them out of folders when nil. Undo puts each
  /// back where it was.
  func fileSessions(_ sessions: [Session], in folderId: String?) {
    let moving = fileable(sessions).filter { $0.folderId != folderId }

    guard !moving.isEmpty else { return }

    restoreFolders(moving.map { ($0, folderId, folderId == nil && $0.isPinned) })
  }

  /// Nests `sessions` under `parent`, or makes them top-level conversations when nil. Undo puts each back under its old parent.
  func nestSessions(_ sessions: [Session], under parent: Session?) {
    let moving = sessions.filter { $0.parent !== parent }

    guard !moving.isEmpty else { return }

    restoreParents(moving.map { ($0, parent, parent == nil && $0.isPinned) })
  }

  /// Puts each session under its parent and pins it back when `isPinned`, since nesting unpins.
  private func restoreParents(_ moves: [(Session, Session?, Bool)]) {
    let before = moves.map { ($0.0, $0.0.parent, $0.0.isPinned) }

    perform(String(localized: .sidebarNestFailed)) {
      for (session, parent, isPinned) in moves {
        try app.workspace.setParent(parent, for: [session])
        if isPinned != session.isPinned { try app.workspace.setPinned(session, isPinned) }
      }
    }

    registerUndo(named: String(localized: .sidebarNest)) { $0.restoreParents(before) }
  }

  /// Puts each session in its folder and pins it back when `isPinned`, since filing unpins. A folder deleted since goes back to none.
  private func restoreFolders(_ moves: [(Session, String?, Bool)]) {
    let before = moves.map { ($0.0, $0.0.folderId, $0.0.isPinned) }
    let existing = Set(folders.map(\.id))

    perform(String(localized: .sidebarFolderFailed)) {
      for (session, folderId, isPinned) in moves {
        try app.workspace.setFolder(folderId.flatMap { existing.contains($0) ? $0 : nil }, for: [session])
        if isPinned != session.isPinned { try app.workspace.setPinned(session, isPinned) }
      }
    }

    registerUndo(named: String(localized: .menuConversationMoveToFolder)) { $0.restoreFolders(before) }
  }

  /// The sessions among `sessions` a folder can hold: this project's top-level conversations.
  private func fileable(_ sessions: [Session]) -> [Session] {
    let roots = Set((workspaceProject?.rootSessions ?? []).map(\.id))
    return sessions.filter { roots.contains($0.id) }
  }

  /// Move to Folder's items for `sessions`, or for the command selection when nil: None, each folder by name, then New Folder with
  /// Selection. Empty when none of them can go in a folder.
  func folderMenuItems(_ sessions: [Session]?) -> [NSMenuItem] {
    let targets = fileable(sessions ?? commandSessions(nil))

    guard !targets.isEmpty else { return [] }

    let current = Set(targets.map(\.folderId))
    let named = folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    let entries = [(String(localized: .menuConversationMoveToFolderNone), nil)] + named.map { ($0.name, Optional($0.id)) }
    var items = entries.map { title, folderId in
      let item = NSMenuItem(title: title, action: #selector(moveToFolder(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = FolderMove(folderId: folderId, sessions: sessions)
      item.state = current == [folderId] ? .on : .off
      return item
    }

    if !named.isEmpty { items.insert(.separator(), at: 1) }

    let new = NSMenuItem(title: String(localized: .menuConversationNewFolderWithSelection), action: #selector(newFolderWithSelection(_:)), keyEquivalent: "")
    new.target = self
    new.representedObject = sessions
    return items + [.separator(), new]
  }

  /// A conversation context menu's items for `sessions`, shared by the sidebar and the history bar.
  func conversationMenuItems(_ sessions: [Session]) -> [NSMenuItem] {
    let item = { (title: String, action: Selector) in
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = sessions
      return item
    }
    var items = [item(String(localized: .menuConversationOpenInNewWindow), #selector(openInNewWindow(_:))), .separator()]

    items += [
      (String(localized: .menuConversationMarkAsRead), #selector(markSessionsRead(_:))),
      (String(localized: .menuConversationPin), #selector(togglePinned(_:))),
      (String(localized: .bookmarkAdd), #selector(toggleBookmark(_:))),
      (String(localized: .menuConversationRename), #selector(renameSession(_:))),
      (String(localized: .menuConversationArchive), #selector(toggleArchived(_:)))
    ].map { item($0, $1) }

    let folderItems = folderMenuItems(sessions)

    if !folderItems.isEmpty {
      let move = NSMenuItem(title: String(localized: .menuConversationMoveToFolder), action: nil, keyEquivalent: "")
      move.submenu = NSMenu()
      move.submenu?.items = folderItems
      items.append(move)
    }

    guard sessions.contains(where: { $0.agent != nil }) else { return items }

    return items + [.separator(), item(String(localized: .agentsStop), #selector(stopAgents(_:)))]
  }

  /// Stops the selected running subagents owned by this app.
  @objc func stopAgents(_ sender: Any?) { stopRunningAgents(commandSessions(sender), window: window) }

  private func toggleFlag(_ sender: Any?, _ flag: KeyPath<Session, Bool>, failure: String, set: (Session, Bool) throws -> Void) {
    let sessions = commandSessions(sender)
    let enabled = sessions.contains { !$0[keyPath: flag] }

    perform(failure) {
      for session in sessions where session[keyPath: flag] != enabled { try set(session, enabled) }
    }
  }

  func perform(_ failure: String, _ change: () throws -> Void) {
    do {
      try change()
    } catch {
      showError(error, as: failure, on: window)
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleBottomPanel(_:)): menuItem.title = String(localized: panel.isShown ? .menuViewHideBottomPanel : .menuViewShowBottomPanel)
    case #selector(closeTerminal(_:)): return panel.isShown && panel.selectedTerminal != nil
    case #selector(toggleActivity(_:)):
      menuItem.title = String(localized: showsActivity ? .menuViewHideActivity : .menuViewShowActivity)
      return isProject
    case #selector(toggleJumpBar(_:)):
      menuItem.title = String(localized: split.slot.viewerSplit.jumpBar.isHidden ? .menuViewShowJumpBar : .menuViewHideJumpBar)
      return isProject
    case #selector(toggleHistoryBar(_:)):
      menuItem.title = String(localized: split.slot.viewerSplit.historyBar.isHidden ? .menuViewShowHistoryBar : .menuViewHideHistoryBar)
      return isProject
    case #selector(openInNewWindow(_:)):
      let sessions = commandSessions(menuItem)
      menuItem.title = String(localized: sessions.count > 1 ? .menuConversationOpenInNewWindows : .menuConversationOpenInNewWindow)
      return !sessions.isEmpty
    case #selector(newWindow(_:)): return true
    case #selector(markSessionsRead(_:)): return commandSessions(menuItem).contains(where: \.isUnread)
    case #selector(togglePinned(_:)):
      if let links = commandLinks(menuItem) {
        menuItem.title = String(localized: !links.isEmpty && links.allSatisfy(app.linkStore.isPinned) ? .menuConversationUnpin : .menuConversationPin)
        return !links.isEmpty && !links.contains { $0.kind == .page }
      }

      let sessions = commandSessions(menuItem)
      menuItem.title = !sessions.isEmpty && sessions.allSatisfy(\.isPinned) ? String(localized: .menuConversationUnpin) : String(localized: .menuConversationPin)
      return !sessions.isEmpty
    case #selector(toggleBookmark(_:)):
      let links = bookmarkLinks(menuItem)
      menuItem.title = String(localized: !links.isEmpty && links.allSatisfy(app.linkStore.isBookmarked) ? .bookmarkRemove : .bookmarkAdd)
      return !links.isEmpty
    case #selector(toggleArchived(_:)):
      let sessions = commandSessions(menuItem)
      menuItem.title = !sessions.isEmpty && sessions.allSatisfy(\.isArchived) ? String(localized: .menuConversationUnarchive) : String(localized: .menuConversationArchive)
      return !sessions.isEmpty
    case #selector(renameSession(_:)): return commandSessions(menuItem).count == 1
    case #selector(newFolder(_:)): return true
    case #selector(renameFolder(_:)), #selector(deleteFolder(_:)): return commandFolder(menuItem) != nil
    case #selector(newFolderWithSelection(_:)): return !fileable(commandSessions(menuItem)).isEmpty
    case #selector(stopAgents(_:)): return !stoppableAgents(commandSessions(menuItem)).isEmpty
    case #selector(goBack(_:)): return canGoBack
    case #selector(goForward(_:)): return canGoForward
    case #selector(showNextNeedingAttention(_:)): return nextNeedingAttention != nil
    default: break
    }

    return true
  }
}

extension ProjectWindowController: NSToolbarItemValidation {
  func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
    switch item.action {
    case #selector(goBack(_:)): return canGoBack
    case #selector(goForward(_:)): return canGoForward
    case #selector(showNextNeedingAttention(_:)): return app.attention.counts.needingAttention > 0
    default: return true
    }
  }
}
