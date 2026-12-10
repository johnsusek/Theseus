import AppKit
import ClaudeEngine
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

  /// This menu for the list `commands` changes; the sort menu holds the grouping too.
  @MainActor func menu(_ commands: SessionListCommands) -> NSMenu {
    let section = { (kind: SidebarMenu) in [NSMenuItem.sectionHeader(title: kind.title)] + sidebarMenuItems(kind, commands) }
    let menu = NSMenu(title: title)
    menu.items = section(self)

    if self == .order { menu.items += [.separator()] + section(.grouping) }

    return menu
  }
}

/// Items for the View menu, the sidebar's bar, the toolbar's sidebar menus and the sessions popover, aimed at the list `commands` changes.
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
  case .messageAge:
    let action = #selector(SessionListCommands.changeSidebarMessageAge(_:))
    let custom = item(String(localized: .sidebarMessageAgeCustom), #selector(SessionListCommands.customSidebarMessageAge(_:)), 0)
    return [item(String(localized: .sidebarMessageAgeAnyTime), action, 0), .separator()] + SidebarStyle.messageAges.map { item(SidebarStyle.messageAgeTitle($0), action, $0) } + [.separator(), custom]
  case .grouping:
    return SidebarStyle.Grouping.allCases.map { item($0.title, #selector(SessionListCommands.groupSidebar(_:)), $0.rawValue) }
  case .order:
    return SidebarStyle.Order.allCases.map { item($0.title, #selector(SessionListCommands.sortSidebar(_:)), $0.rawValue) }
  }
}

/// Sort, grouping, filter and row commands for one session list: a project window's sidebar, whose filter is its own and the rest
/// shared by every window, or the sessions popover, which has its own. They apply while a project window is in front.
@MainActor
final class SessionListCommands: NSObject, NSMenuItemValidation {
  static let picker = SessionListCommands(get: { SidebarSettings.shared.pickerStyle }, set: { SidebarSettings.shared.pickerStyle = $0 })
  private let get: () -> SidebarStyle
  private let set: (SidebarStyle) -> Void

  var style: SidebarStyle {
    get { get() }
    set { set(newValue) }
  }

  private init(get: @escaping () -> SidebarStyle, set: @escaping (SidebarStyle) -> Void) {
    self.get = get
    self.set = set
  }

  /// A window's sidebar: the shared style with the window's message age.
  convenience init(sidebar viewSettings: ProjectViewSettings) {
    self.init(get: {
      var style = SidebarSettings.shared.style
      style.messageAge = viewSettings.messageAge
      return style
    }, set: { style in
      var shared = style
      shared.messageAge = nil
      viewSettings.messageAge = style.messageAge

      if shared != SidebarSettings.shared.style { SidebarSettings.shared.style = shared }
    })
  }

  @objc func sortSidebar(_ sender: NSMenuItem) {
    guard let order = SidebarStyle.Order(rawValue: sender.tag) else { return }

    style.order = order
  }

  @objc func groupSidebar(_ sender: NSMenuItem) {
    guard let grouping = SidebarStyle.Grouping(rawValue: sender.tag) else { return }

    if grouping == .topics { SidebarTopics.shared.retry() }

    style.grouping = grouping
  }

  @objc func showResponseLines(_ sender: NSMenuItem) { style.responseLines = sender.tag }

  @objc func changeSidebarMessageAge(_ sender: NSMenuItem) { style.messageAge = sender.tag == 0 ? nil : sender.tag }

  /// A sheet on the project window asking for hours.
  @objc func customSidebarMessageAge(_ sender: Any?) {
    guard let window = NSApp.mainWindow else { return }

    let alert = NSAlert()
    let field = NSTextField(string: style.messageAge.map(String.init) ?? "")

    field.frame = NSRect(x: 0, y: 0, width: 80, height: 22)
    field.placeholderString = String(localized: .sidebarMessageAgeHours)
    alert.messageText = String(localized: .sidebarMessageAgePrompt)
    alert.accessoryView = field
    alert.addButton(withTitle: String(localized: .sidebarMessageAgeShow))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.window.initialFirstResponder = field

    alert.beginSheetModal(for: window) { [self] response in
      guard response == .alertFirstButtonReturn, let hours = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), hours > 0 else { return }

      style.messageAge = hours
    }
  }

  @objc func toggleLastPrompt(_ sender: Any?) { style.showsPrompt.toggle() }

  @objc func toggleArchivedSessions(_ sender: Any?) { style.showsArchived.toggle() }

  @objc func toggleFilterBar(_ sender: Any?) { SidebarSettings.shared.showsFilterBar.toggle() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(sortSidebar(_:)): menuItem.state = menuItem.tag == style.order.rawValue ? .on : .off
    case #selector(groupSidebar(_:)):
      // With the helpers off, Topics is hidden and its lists group as None.
      let helpers = GeneralSettings.shared.usesClaudeHelpers
      let shown = !helpers && style.grouping == .topics ? .none : style.grouping
      menuItem.state = menuItem.tag == shown.rawValue ? .on : .off
      menuItem.isHidden = menuItem.tag == SidebarStyle.Grouping.topics.rawValue && !helpers
    case #selector(showResponseLines(_:)): menuItem.state = menuItem.tag == style.responseLines ? .on : .off
    case #selector(changeSidebarMessageAge(_:)): menuItem.state = menuItem.tag == (style.messageAge ?? 0) ? .on : .off
    case #selector(customSidebarMessageAge(_:)):
      let custom = style.messageAge.flatMap { SidebarStyle.messageAges.contains($0) ? nil : $0 }
      menuItem.state = custom == nil ? .off : .on
      menuItem.title = custom.map { String(localized: .sidebarMessageAgeCustomValue(age: SidebarStyle.messageAgeTitle($0))) } ?? String(localized: .sidebarMessageAgeCustom)
    case #selector(toggleLastPrompt(_:)): menuItem.title = String(localized: style.showsPrompt ? .menuViewHideLastPrompt : .menuViewShowLastPrompt)
    case #selector(toggleFilterBar(_:)): menuItem.title = String(localized: SidebarSettings.shared.showsFilterBar ? .menuViewHideFilterBar : .menuViewShowFilterBar)
    case #selector(toggleArchivedSessions(_:)): menuItem.title = String(localized: style.showsArchived ? .menuViewHideArchivedSessions : .menuViewShowArchivedSessions)
    default: break
    }

    return NSApp.mainWindow?.windowController is ProjectWindowController
  }
}

/// Session commands for the sidebar's selection, its context menu, the sessions popover and the Session menu.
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

  /// The first unread session after the one on screen in this window's sidebar, wrapping around, then the first in each other
  /// project window's sidebar, front to back.
  private var nextUnread: (Session, ProjectWindowController)? {
    let listed = sidebar.listedSessions
    let start = listed.firstIndex { $0 === current?.session }.map { $0 + 1 } ?? 0

    if let session = (listed[start...] + listed[..<start]).first(where: \.isUnread) { return (session, self) }

    let others = NSApp.orderedWindows.compactMap { $0.windowController as? ProjectWindowController }.filter { $0 !== self }

    for host in others {
      if let session = host.sidebar.listedSessions.first(where: \.isUnread) { return (session, host) }
    }

    return nil
  }

  @objc func showNextUnread(_ sender: Any?) {
    guard let (session, host) = nextUnread else { return }

    app.showConversation(session, in: host)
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
    let sessions = commandSessions(sender)
    let shown = current?.session
    let listed = sidebar.listedSessions
    let index = listed.firstIndex { $0 === shown } ?? 0
    // A subsession leaves the list with the session it is under.
    let remaining = { (session: Session) in
      var ancestor: Session? = session

      while let checked = ancestor {
        if sessions.contains(where: { $0 === checked }) { return false }

        ancestor = checked.parent
      }

      return true
    }
    let next = listed[index...].first(where: remaining) ?? listed[..<index].last(where: remaining)

    toggleFlag(sender, \.isArchived, failure: String(localized: .sidebarArchiveFailed), set: app.workspace.setArchived)

    // When this archived the conversation on screen, the sidebar no longer lists it, so like Mail the window moves to the
    // session below it, or above it when it was last, or goes back. A Scratch window keeps its one conversation.
    guard !isLoneScratch, let shown, sessions.contains(where: { $0 === shown }), shown.isArchived, !SidebarSettings.shared.style.showsArchived else { return }
    guard let next else { return leave() }

    app.showConversation(next, in: self)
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

  /// Session > Reveal in Finder, for scratch sessions: their folders, selected in Finder.
  @objc func revealSessionFolder(_ sender: Any?) {
    NSWorkspace.shared.activateFileViewerSelecting(commandSessions(sender).map(\.workingDirectory))
  }

  /// Session > Move to Folder…: a scratch session's files and transcript move into the folder picked, and the session opens there as
  /// that project's. Its Scratch window closes.
  @objc func moveToFolder(_ sender: Any?) {
    let sessions = commandSessions(sender)

    guard canMoveToFolder(sessions), let session = sessions.first, let window else { return }

    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = String(localized: .sidebarMoveConfirm)

    Task {
      guard await panel.beginSheetModal(for: window) == .OK, let folder = panel.url else { return }

      do {
        try await app.workspace.move(session, to: folder)
      } catch WorkspaceError.nameTaken(let name, let taken) {
        return showError(ToolFailure(String(localized: .sidebarMoveNameTaken(name: name, folder: taken.lastPathComponent))), as: String(localized: .sidebarMoveFailed), on: window)
      } catch {
        return showError(error, as: String(localized: .sidebarMoveFailed), on: window)
      }

      if let open = app.conversation(for: session) {
        open.host.remove(open)
        open.close()
      }

      app.showConversation(session)
    }
  }

  /// The sidebar's Stop: stops the running subagents among the sessions, which this app's own process runs.
  @objc func stopAgents(_ sender: Any?) {
    let agents = stoppableAgents(commandSessions(sender))

    Task { [weak self] in
      do {
        for (live, taskId) in agents { try await live.engine.stopTask(taskId) }
      } catch {
        showError(error, as: String(localized: .conversationAgentStopFailed), on: self?.window)
      }
    }
  }

  private func stoppableAgents(_ sessions: [Session]) -> [(LiveSession, String)] {
    sessions.compactMap { session in
      guard session.isAgentRunning, let live = session.agentRoot?.live, live.isRunning, let taskId = session.agentTask?.taskId else { return nil }

      return (live, taskId)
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
    switch menuItem.action {
    case #selector(toggleBottomPanel(_:)): menuItem.title = String(localized: panel.isShown ? .menuViewHideBottomPanel : .menuViewShowBottomPanel)
    case #selector(closeTerminal(_:)): return panel.isShown && panel.selectedTerminal != nil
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
    case #selector(revealSessionFolder(_:)):
      menuItem.isHidden = !areScratch(commandSessions(menuItem))
      return !menuItem.isHidden
    case #selector(moveToFolder(_:)):
      let sessions = commandSessions(menuItem)
      menuItem.isHidden = !areScratch(sessions)
      return canMoveToFolder(sessions) && window?.attachedSheet == nil
    case #selector(suggestArchiving(_:)):
      menuItem.isHidden = !GeneralSettings.shared.usesClaudeHelpers
      return !isLoneScratch && window?.attachedSheet == nil
    case #selector(stopAgents(_:)): return !stoppableAgents(commandSessions(menuItem)).isEmpty
    case #selector(goBack(_:)): return canGoBack
    case #selector(goForward(_:)): return canGoForward
    case #selector(showNextUnread(_:)): return nextUnread != nil
    case #selector(switchSession(_:)): return !isLoneScratch
    case #selector(showNextProject(_:)), #selector(showPreviousProject(_:)): return projects.all.count > 1
    case #selector(closeProject(_:)): return !isLoneScratch
    case #selector(moveToNewWindow(_:)): return !isLoneScratch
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
    case #selector(showNextUnread(_:)):
      let hasUnread = nextUnread != nil
      item.image = NSImage(systemSymbolName: hasUnread ? "tray.badge" : "tray", accessibilityDescription: item.label)
      return hasUnread
    default: return true
    }
  }
}
