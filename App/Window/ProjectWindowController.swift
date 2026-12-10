import AppKit
import ClaudeWorkspace
import WebKit

/// A project window: the session sidebar, one conversation beside it, and that conversation's Viewer at the right. Picking a session
/// in the sidebar swaps the conversation in place; the ones swapped out keep running, with their drafts and Viewers, until the window
/// closes. Back and Forward move through the conversations the window has shown. A window can hold several projects, listed in its
/// projects column, and shows one at a time; showing a conversation of another project shows that project. A Scratch window holds one
/// conversation, with no sidebar and a smaller toolbar, and closes when that conversation leaves it.
final class ProjectWindowController: NSWindowController, NSWindowDelegate {
  unowned let app: AppDelegate
  let projects: WindowProjects
  /// A Scratch window that holds one conversation, with no sidebar, which never holds other projects.
  let isLoneScratch: Bool
  lazy var servers = WindowServers(runner: app.previewServers)
  private lazy var column = ProjectColumn(app: app, projects: projects)
  private lazy var split = ProjectSplitController(projects: projects, column: column, hasSidebar: !isLoneScratch, servers: servers, runner: app.previewServers)
  /// The conversations the window has shown. A blank one, at most one per project, is what New Conversation returns to.
  private var history = NavigationHistory<ConversationController>()
  /// Conversations that left the forward history with unsaved Viewer edits.
  private var conversationsWithDrafts: [ConversationController] = []
  /// The conversation on screen, which can trail `current` while a removal picks the next one.
  private weak var shown: ConversationController?
  private var inputMonitor: Any?
  var conversations: [ConversationController] { history.unique + conversationsWithDrafts }
  var current: ConversationController? { history.current }
  var sidebar: SessionSidebar { split.sidebar }
  var files: FileSidebar? { split.container.files }
  var sidebarCommandSelection: [Session]? { split.shows(.sessions) ? sidebar.commandSelection : nil }
  var panel: BottomPanel { split.slot.panel }
  private var isClosed = false
  private var isConfirmingClose = false
  private var chrome: WindowChrome?
  private(set) lazy var searchRun = SearchRun(host: self)
  private let planPopover = ControlPopover()
  private let serversPopover = ControlPopover()
  private let projectPopover = ControlPopover()
  private let sessionPopover = ControlPopover()
  private lazy var sessionPicker = {
    let picker = SessionPicker()
    picker.list.onOpen = { [unowned self] picked in
      sessionPopover.popover?.close()
      app.showConversation(picked, in: self)
    }
    picker.list.commandTarget = self
    picker.onNew = { [unowned self] in
      sessionPopover.popover?.close()
      newConversation(nil)
    }
    picker.onDone = { [unowned self] in sessionPopover.popover?.close() }
    return picker
  }()
  /// The model the conversation on screen runs, which decides the model-scoped plan limits the toolbar shows.
  let shownModel = ShownModel()
  private var sidebarTicker: Timer?

  /// Fixed by the first project, so a window of one project reopens where that project's window last was.
  private let frameName: String
  /// The project on screen.
  var project: URL { projects.shown.project }
  var projectName: String { projectTitle(project, scratch: app.workspace.scratchDirectory) }
  var planMeter: PlanMeter { PlanMeter(app.workspace.planUsage, model: shownModel.id) }
  /// It shows its projects column or holds more than one project, so the projects asked for go to it.
  var collects: Bool { !isLoneScratch && (projects.showsColumn || projects.all.count > 1) }

  /// A window of Scratch alone is a lone Scratch window unless `isLoneScratch` says otherwise, as for a restored window that collects.
  init(app: AppDelegate, project: URL, isLoneScratch: Bool? = nil) {
    self.app = app
    projects = WindowProjects(WindowProject(project: project))
    self.isLoneScratch = isLoneScratch ?? (project.path == app.workspace.scratchDirectory.path)
    frameName = "Project \(project.path)"
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)

    window.isReleasedWhenClosed = false
    // The app saves and reopens its project windows itself, so they come back whatever the system's setting for closing windows on quit.
    window.isRestorable = false
    window.collectionBehavior.formUnion([.fullScreenNone, .managed, .participatesInCycle])
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    window.delegate = self
    servers.window = window
    split.slot.onPanelFocusLost = { [weak self] in self?.window?.makeFirstResponder(self?.current?.focusView) }
    attach(projects.shown)
    column.onSelect = { [unowned self] held in showProject(held) }
    column.onReorder = { [unowned self] in app.saveWindows() }
    column.onCommand = { [unowned self] command, held in
      switch command {
      case .newConversation: newConversation(in: held.project)
      case .moveToNewWindow: move(held, to: nil)
      case .close: close(held)
      }
    }
    chrome = WindowChrome(window: window, split: split, servers: servers, host: self)
    projectPopover.onClose = { [unowned self] in for crumb in chrome?.crumbs ?? [] { crumb.project.isOpen = false } }
    sessionPopover.onClose = { [unowned self] in for crumb in chrome?.crumbs ?? [] { crumb.session.isOpen = false } }
    keepCurrent(self) { $0.refreshSidebar() }
    keepCurrent(self) { $0.retitle() }
    NotificationCenter.default.addObserver(self, selector: #selector(viewerResized), name: NSSplitView.didResizeSubviewsNotification, object: split.slot.viewerSplit.splitView)
    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp, .swipe, .scrollWheel]) { [weak self] event in
      // Local monitors run on the main thread.
      nonisolated(unsafe) let incoming = event
      let handled = MainActor.assumeIsolated { self?.navigate(incoming) ?? false }
      return handled ? nil : event
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectWindowController is built in code") }

  /// The project's place in the window, added as the last row when the window does not hold it yet.
  @discardableResult
  func hold(_ project: URL) -> WindowProject {
    if let held = projects.holding(project) { return held }

    let held = WindowProject(project: project.standardizedFileURL)
    attach(held)
    projects.add(held)
    return held
  }

  /// Points a project's lists at this window. Scratch has no files of its own.
  private func attach(_ held: WindowProject) {
    held.sidebar.onOpen = { [unowned self] picked in app.showConversation(picked, in: self) }
    held.sidebar.onBlur = { [unowned self] in SidebarSettings.shared.readInView.formIntersection(app.conversations.filter(\.isShown).compactMap { $0.session?.id }) }
    held.sidebar.commandTarget = self
    held.sidebar.onRename = { [unowned self] in commitRename($0, to: $1) }
    held.triggers.onTrigger = { [unowned self] item in current?.showInViewer(.file(URL(filePath: item.path))) }
    held.triggers.onRun = { [unowned self] run in
      guard let session = run.session.flatMap(app.workspace.session) else { return NSSound.beep() }

      app.showConversation(session, in: self)
    }
    held.triggers.commandTarget = self
    held.container.search.run = searchRun
    held.container.search.onFocusField = { [unowned self] in chrome?.focusSearch() }
    held.showFiles(in: held.project == app.workspace.scratchDirectory ? nil : held.project)
    held.files?.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
  }

  /// Puts the window on screen where the project's window last was. A second window of the project, or one whose place another window
  /// holds, steps down and right from the front window, back to the screen's top left when that would leave the screen.
  func open() {
    guard let window else { return }

    let restored = window.setFrameUsingName(frameName)
    // The frontmost project window, whether or not the app is active: a folder opened from Finder arrives while it is not.
    let front = NSApp.orderedWindows.first { $0 !== window && $0.windowController is ProjectWindowController && $0.isVisible }
    let covers = NSApp.windows.contains { $0 !== window && $0.windowController is ProjectWindowController && $0.isVisible && $0.frame.origin == window.frame.origin }
    let visible = (front?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame
    var frame = window.frame

    // These set the frame outright: `center()` and `setFrameTopLeftPoint` leave a window this early where it is.
    if let front, !restored || covers {
      frame.origin = NSPoint(x: front.frame.minX + 24, y: front.frame.maxY - 24 - frame.height)

      if let visible, frame.maxX > visible.maxX || frame.minY < visible.minY { frame.origin = NSPoint(x: visible.minX + 24, y: visible.maxY - 24 - frame.height) }

      window.setFrame(frame, display: false)
    } else if !restored, let visible {
      frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + (visible.height - frame.height) * 2 / 3)
      window.setFrame(frame, display: false)
    }

    window.makeKeyAndOrderFront(nil)
  }

  /// Shows `conversation` as the newest entry in the window's history, adding it to the window when it is new here.
  /// A conversation dropped from the forward history stays open while it has unsaved Viewer edits.
  func show(_ conversation: ConversationController) {
    let before = history.unique
    conversationsWithDrafts.removeAll { $0 === conversation }
    history.visit(conversation)
    present(conversation)

    for dropped in before where !history.entries.contains(where: { $0 === dropped }) {
      if dropped.viewer.hasUnsavedFileDrafts { conversationsWithDrafts.append(dropped) } else { dropped.close() }
    }
  }

  /// Puts `conversation` on screen, and its project with it. Focus stays in the sidebar when a pick there or in the projects column
  /// made the swap.
  private func present(_ conversation: ConversationController) {
    let previous = shown
    let keepsFocus = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: split.columns.view) == true } ?? false

    conversation.host = self
    shown = conversation

    guard conversation !== previous else { return }

    showOwnProject(of: conversation)
    previous?.setShown(false)
    followFiles()

    // While the list has focus, a session read there keeps its rank, so arrowing on does not reorder the rows underfoot.
    if !keepsFocus, let id = previous?.session?.id { SidebarSettings.shared.readInView.remove(id) }

    split.slot.show(conversation.content)
    conversation.setShown(true)
    previous?.viewer.place()
    conversation.viewer.place()
    servers.show(conversation.folder, for: conversation)
    shownModel.show(conversation.session?.live?.model)
    sidebar.current = conversation.session
    retitle()
    app.saveWindows()
    conversation.windowActiveChanged()
    conversation.markReadIfShown()

    // A swap of the sidebar's lists drops the focus of the list that left.
    if !keepsFocus || window?.firstResponder === window { window?.makeFirstResponder(conversation.focusView) }
  }

  /// Makes the conversation's project the one on screen, adding it to the window when it is new here.
  private func showOwnProject(of conversation: ConversationController) {
    let held = hold(conversation.project)
    guard held !== projects.shown else { return }

    projects.show(held)
    split.showShownProject()
    refreshSidebar()

    if window?.isMainWindow == true { noteRecentProject() }
  }

  /// A row of the projects column, Next Project and the placement rule: the conversation this window last showed of the project,
  /// else the session a relaunch saved for it, else its blank one.
  func showProject(_ held: WindowProject) {
    if let last = history.entries.last(where: { $0.project.path == held.project.path && isListed($0) }) { return show(last) }

    let saved = held.restoreSession.flatMap(app.workspace.session)
    held.restoreSession = nil

    if let saved, app.conversation(for: saved) == nil { return show(ConversationController(app: app, host: self, project: held.project, session: saved)) }

    newConversation(in: held.project)
  }

  /// A relaunch brings back the projects column of a window that showed it.
  func restoreProjectsColumn() { split.showProjects(true, widens: false) }

  /// View > Show Next Project and Show Previous Project, wrapping at the ends.
  @objc func showNextProject(_ sender: Any?) { stepProject(by: 1) }

  @objc func showPreviousProject(_ sender: Any?) { stepProject(by: -1) }

  private func stepProject(by step: Int) {
    let all = projects.all
    guard all.count > 1, let index = all.firstIndex(where: { $0 === projects.shown }) else { return }

    showProject(all[(index + step + all.count) % all.count])
  }

  /// File > Close Project.
  @objc func closeProject(_ sender: Any?) { close(projects.shown, sender: sender) }

  /// `held` leaves the window with its conversations, after the same check for unsaved Viewer edits a window close makes, and the next
  /// row shows when it was on screen. Closing the last project closes the window.
  func close(_ held: WindowProject, sender: Any? = nil) {
    guard let window else { return }
    guard projects.all.count > 1 else { return window.performClose(sender) }

    let closing = conversations.filter { $0.project.path == held.project.path }

    Task {
      for conversation in closing {
        guard await conversation.viewer.confirmClosingFileDrafts(in: window) else { return }
      }

      if held === projects.shown, let next = neighbor(of: held) { showProject(next) }

      release(held, closing: true)
    }
  }

  /// The row after `held`, or before it when it is last; nil when it is the only one.
  private func neighbor(of held: WindowProject) -> WindowProject? {
    guard projects.all.count > 1, let index = projects.all.firstIndex(where: { $0 === held }) else { return nil }

    return projects.all[index + 1 < projects.all.count ? index + 1 : index - 1]
  }

  /// Window > Move to Window > New Window.
  @objc func moveToNewWindow(_ sender: Any?) { move(projects.shown, to: nil) }

  /// Window > Move to Window: the window the item carries. A lone Scratch window's conversation goes to that window's Scratch row.
  @objc func moveToWindow(_ sender: NSMenuItem) {
    guard let target = sender.representedObject as? ProjectWindowController else { return }

    move(projects.shown, to: target)
  }

  /// Moves `held` with its open conversations, still running, to `target` or a new window, and shows it there: the conversations go in
  /// history order, the one this window last showed of it last. A window left with no project closes.
  func move(_ held: WindowProject, to target: ProjectWindowController?) {
    let path = held.project.path
    let last = held === projects.shown ? current : history.entries.last { $0.project.path == path }
    let moving = conversations.filter { $0.project.path == path && $0 !== last } + (last.map { [$0] } ?? [])

    if held === projects.shown, let next = neighbor(of: held) { showProject(next) }

    release(held, closing: false)

    let host = target ?? app.newWindow(for: held.project)
    let moved = host.hold(held.project)
    moved.restoreSession = held.restoreSession

    for conversation in moving { host.show(conversation) }

    if moving.isEmpty { host.showProject(moved) }

    if target == nil { host.open() } else { host.window?.makeKeyAndOrderFront(nil) }

    if projects.all.isEmpty { close() }
  }

  /// Takes `held` and its conversations out of the window. Closing ends them; a move leaves them to the window they go to.
  private func release(_ held: WindowProject, closing: Bool) {
    for conversation in conversations where conversation.project.path == held.project.path {
      history.remove(conversation)
      conversationsWithDrafts.removeAll { $0 === conversation }

      if closing { conversation.close() }
    }

    projects.remove(held)
    refreshSidebar()
    app.saveWindows()
  }

  /// Takes `conversation` out of the window and its history.
  func remove(_ conversation: ConversationController) {
    let wasCurrent = conversation === current
    conversationsWithDrafts.removeAll { $0 === conversation }
    history.remove(conversation)
    guard wasCurrent else { return }

    // The entry before the removed one is now current but not yet on screen.
    guard let current, isListed(current), current.project.path == project.path else { return leave() }

    present(current)
  }

  /// Shows the nearest listed conversation of the project on screen behind the one on screen, else ahead of it, else the project's
  /// blank one. A Scratch window closes.
  func leave() {
    if isLoneScratch { return close() }

    let isHere = { [unowned self] (conversation: ConversationController) in isListed(conversation) && conversation.project.path == project.path }
    guard let position = history.back(isHere).first ?? history.forward(isHere).first else { return newConversation(in: project) }

    go(to: position)
  }

  /// The sidebar lists the conversation's session, or it has none yet. Back and Forward pass over the rest.
  private func isListed(_ conversation: ConversationController) -> Bool { conversation.session?.isArchived != true || SidebarSettings.shared.style.showsArchived }

  private func go(to position: Int) {
    history.move(to: position)

    if let current { present(current) }
  }

  var canGoBack: Bool { !history.back(isListed).isEmpty }
  var canGoForward: Bool { !history.forward(isListed).isEmpty }

  /// Session > Back and the toolbar's Back. Cmd-[ reaches a web page instead while it has focus.
  @objc func goBack(_ sender: Any?) {
    if let position = history.back(isListed).first { go(to: position) }
  }

  @objc func goForward(_ sender: Any?) {
    if let position = history.forward(isListed).first { go(to: position) }
  }

  /// An item of the Back or Forward button's menu.
  @objc func goToHistoryEntry(_ sender: NSMenuItem) { go(to: sender.tag) }

  /// The conversations a press on Back or Forward lists, nearest first.
  func historyItems(forward: Bool) -> [NSMenuItem] {
    let positions = forward ? history.forward(isListed) : history.back(isListed)

    return positions.map { position in
      let item = NSMenuItem(title: history.entries[position].conversationTitle, action: #selector(goToHistoryEntry(_:)), keyEquivalent: "")
      item.target = self
      item.tag = position
      return item
    }
  }

  /// The mouse's back and forward buttons, and swipes over the conversation, which the window takes when this returns true. Over a
  /// web page the buttons go back and forward in it, and over the Viewer they take its Back and Forward.
  private func navigate(_ event: NSEvent) -> Bool {
    guard event.window === window, let content = window?.contentView, let hit = content.hitTest(event.locationInWindow) else { return false }

    switch event.type {
    case .otherMouseUp:
      guard event.buttonNumber == 3 || event.buttonNumber == 4 else { return false }

      let back = event.buttonNumber == 3

      if let viewer = current?.viewer, hit.isDescendant(of: viewer.viewController.view) {
        if back { viewer.viewerBack(nil) } else { viewer.viewerForward(nil) }

        return true
      }

      var view: NSView? = hit

      while let candidate = view, !(candidate is WKWebView) { view = candidate.superview }

      if let page = view as? WKWebView {
        if back { page.goBack() } else { page.goForward() }
      } else if back {
        goBack(nil)
      } else {
        goForward(nil)
      }

      return true
    case .swipe:
      if let viewer = current?.viewer, hit.isDescendant(of: viewer.viewController.view), event.deltaX != 0 {
        if event.deltaX > 0 { viewer.viewerBack(nil) } else { viewer.viewerForward(nil) }

        return true
      }

      guard let current, hit.isDescendant(of: current.content), event.deltaX != 0 else { return false }

      if event.deltaX > 0 { goBack(nil) } else { goForward(nil) }

      return true
    case .scrollWheel:
      return trackSwipe(event, over: hit)
    default:
      return false
    }
  }

  /// Follows a horizontal two-finger swipe over the conversation, when the system setting allows it and nothing under the pointer
  /// scrolls sideways, and goes back or forward once the swipe completes. Over the Viewer the swipe is the Viewer's.
  private func trackSwipe(_ event: NSEvent, over hit: NSView) -> Bool {
    guard event.phase == .began, NSEvent.isSwipeTrackingFromScrollEventsEnabled, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }

    let scrollsSideways = { (top: NSView) in
      var view: NSView? = hit

      while let candidate = view, candidate !== top {
        if let scroll = candidate as? NSScrollView, let document = scroll.documentView, document.frame.width > scroll.contentView.bounds.width { return true }

        view = candidate.superview
      }

      return false
    }

    if let viewer = current?.viewer, hit.isDescendant(of: viewer.viewController.view) {
      return !scrollsSideways(viewer.viewController.view) && viewer.trackSwipe(event)
    }

    guard let current, hit.isDescendant(of: current.content), canGoBack || canGoForward, !scrollsSideways(current.content) else { return false }

    event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: canGoForward ? -1 : 0, max: canGoBack ? 1 : 0) { [weak self] amount, _, isComplete, _ in
      guard isComplete else { return }

      MainActor.assumeIsolated {
        if amount >= 1 { self?.goBack(nil) } else if amount <= -1 { self?.goForward(nil) }
      }
    }

    return true
  }

  /// File > New Conversation: the window's blank conversation, made when it has none, with its prompt in focus. Its Viewer opens or
  /// stays closed as the conversation on screen had it. A Scratch window whose conversation has started opens another Scratch window.
  @objc func newConversation(_ sender: Any?) {
    if isLoneScratch, current?.isBlank == false { return app.openConversation(in: project) }

    newConversation(in: project)
  }

  /// The blank conversation of `project` in this window, made when it has none, which shows that project.
  func newConversation(in project: URL) {
    let showsViewer = current?.viewer.wantsShown
    let conversation = conversations.first { $0.isBlank && $0.project.path == project.standardizedFileURL.path } ?? ConversationController(app: app, host: self, project: project.standardizedFileURL, session: nil)

    if let showsViewer, conversation !== current { conversation.viewer.wantsShown = showsViewer }

    show(conversation)
    window?.makeFirstResponder(conversation.focusView)
  }

  /// The prompt's plan usage popover. Opening it reads the limits again.
  @objc func showPlanUsage(_ sender: Any?) {
    guard let gauge = sender as? NSView else { return }

    let list = MeterListController()
    list.action = MeterListAction(title: String(localized: .planUsageSeeAll), symbol: "arrow.right") { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) }
    planPopover.open(list) { popover in
      keepCurrent(list) { [weak self] list in
        guard let meter = self?.planMeter else { return }

        list.header = meter.header
        list.rows = meter.rows()
      }

      popover.show(relativeTo: gauge.bounds, of: gauge, preferredEdge: .minY)
      Task { await current?.session?.live?.readPlanUsage() }
    }
  }

  /// The toolbar's servers popover, or why launch.json can't be read. A server's Show Log closes it and opens the bottom panel on
  /// that server's output.
  @objc func showServers(_ sender: Any?) {
    guard let item = sender as? NSToolbarItem else { return }

    if servers.offer.problem != nil { return servers.showLaunchFileProblem(nil) }

    let list = ServerListController(servers: servers) { [unowned self] name in
      serversPopover.popover?.close()
      panel.showLog(name)
    }

    serversPopover.open(list) { popover in
      keepCurrent(list) { [weak servers] list in
        guard let servers else { return }

        list.rows = ServerListRow.rows(servers)
      }
      servers.seeFailures()
      popover.show(relativeTo: item)
    }
  }

  /// View > Switch Project… and the breadcrumb's project: the projects popover.
  @objc func switchProject(_ sender: Any?) {
    sessionPopover.popover?.close()
    let picker = ProjectPicker(app: app, current: project)

    projectPopover.open(picker) { popover in
      picker.onDone = { [weak popover] in popover?.close() }
      present(popover, at: chrome?.crumbs.map(\.project))
      picker.trackPress()
    }
  }

  /// View > Switch Session… and the breadcrumb's session: the sessions popover.
  @objc func switchSession(_ sender: Any?) {
    projectPopover.popover?.close()

    sessionPopover.open(sessionPicker) { popover in
      sessionPicker.prepare(current: current?.session)
      refreshSidebar()
      present(popover, at: chrome?.crumbs.map(\.session))
      sessionPicker.list.trackPress()
    }
  }

  /// Hangs `popover` from the first of `segments` in the toolbar, or from the top middle of the window while none is on screen.
  private func present(_ popover: NSPopover, at segments: [BreadcrumbSegment]?) {
    guard let window, let content = window.contentView else { return }

    if let segment = segments?.first(where: { $0.window === window }), window.toolbar?.isVisible == true {
      segment.isOpen = true
      popover.show(relativeTo: segment.bounds, of: segment, preferredEdge: segment.isFlipped ? .maxY : .minY)
      return
    }

    popover.show(relativeTo: NSRect(x: content.bounds.midX, y: window.contentLayoutRect.maxY - 1, width: 1, height: 1), of: content, preferredEdge: .minY)
  }

  /// File > New Window: another window of this project.
  @objc func newWindow(_ sender: Any?) {
    app.openWindow(for: project)
  }

  /// A new terminal row in the bottom panel, running `code` when it is given some. Its shell takes the keyboard.
  func runInTerminal(_ code: String?, in directory: URL) {
    panel.newTerminal(in: directory, code: code)
    split.slot.focusPanel()
  }

  /// View > Show Bottom Panel. A panel with no rows opens a terminal, and a selected terminal takes the keyboard.
  @objc func toggleBottomPanel(_ sender: Any?) {
    panel.toggle(in: current?.folder ?? project)
    split.slot.focusPanel()
  }

  @objc func newTerminal(_ sender: Any?) {
    runInTerminal(nil, in: current?.folder ?? project)
  }

  /// Closes the selected row when it is a terminal.
  @objc func closeTerminal(_ sender: Any?) {
    if let id = panel.rows.selectedId { panel.closeTerminal(id) }
  }

  func closeTerminals() { panel.closeTerminals() }

  /// The panes show_pane and close_pane name. The Viewer is the conversation's own; the others belong to the window.
  enum Pane: String, CaseIterable {
    case viewer, bottomPanel = "bottom_panel", files, changedFiles = "changed_files", sidebar
  }

  /// The sidebar's panes answer only for a conversation of the project on screen.
  func isShown(_ pane: Pane, for conversation: ConversationController) -> Bool {
    if ![.viewer, .bottomPanel].contains(pane), conversation.project.path != project.path { return false }

    return switch pane {
    case .viewer: conversation.viewer.wantsShown
    case .bottomPanel: panel.isShown
    case .files: split.shows(.files)
    case .changedFiles: split.shows(.files) && split.viewSettings.changedFilesOnly
    case .sidebar: split.hasSidebar && !split.sidebarItem.isCollapsed
    }
  }

  /// Opens or closes `pane` without taking the keyboard. Closing the files or the changed files closes the sidebar.
  func setPane(_ pane: Pane, shown: Bool, for conversation: ConversationController) {
    let isWindowPane = ![.viewer, .bottomPanel].contains(pane)
    guard isShown(pane, for: conversation) != shown, !isWindowPane || split.hasSidebar && conversation.project.path == project.path else { return }

    switch pane {
    case .viewer: shown ? conversation.viewer.show() : conversation.viewer.hide()
    case .bottomPanel: panel.toggle(in: current?.folder ?? project)
    case .files: shown ? split.showSidebar(.files) : split.toggleSidebar(nil)
    case .changedFiles: shown ? split.showUncommitted(nil) : split.toggleSidebar(nil)
    case .sidebar: split.toggleSidebar(nil)
    }
  }

  /// Brings the right panel in line with the conversation on screen: its Viewer while that is shown attached, or nothing.
  func placeViewer() { split.slot.viewerSplit.showViewer(current?.viewer) }

  /// The breadcrumb names the project and the conversation on screen. The window title joins them for the Window menu and Mission
  /// Control. A Scratch window's title is its conversation's.
  func retitle() {
    let conversation = current?.conversationTitle ?? String(localized: .conversationNew)
    let title = isLoneScratch ? conversation : String(localized: .windowTitle(project: projectName, conversation: conversation))

    let icon = folderIcon(project)

    for crumb in chrome?.crumbs ?? [] { crumb.show(project: projectName, icon: icon, session: conversation) }

    if window?.title != title { window?.title = title }
  }

  /// The sidebar lists the project's sessions as the sidebar style says, subsessions under their parent, the sessions popover
  /// lists them in its own style, and the projects column shows each project's status.
  private func refreshSidebar() {
    guard !isClosed, !isLoneScratch else { return }

    let style = split.container.commands.style
    let pickerStyle = SidebarSettings.shared.shownPickerStyle

    // Ages, date groups and the message-age filter all move with the clock.
    if sidebarTicker == nil {
      sidebarTicker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSidebar() } }
    }

    let triggers = app.triggers.items(in: project)
    let runSessions = Set(triggers.flatMap { $0.runs.compactMap(\.session) })
    let roots = (app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path }?.rootSessions ?? []).filter { !runSessions.contains($0.id) }
    sidebar.show(roots, style: style)
    split.container.triggers.show(triggers, agentOn: app.triggers.agentStatus == .enabled)

    if sessionPicker.isViewLoaded { sessionPicker.show(roots, style: pickerStyle) }

    column.refresh()
  }

  /// The Scratch row's Files list follows the folder of the conversation on screen, none before it has one.
  func followFiles() {
    let held = projects.shown
    guard !isLoneScratch, held.project.path == app.workspace.scratchDirectory.path else { return }

    held.showFiles(in: current?.session?.workingDirectory)
    held.files?.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
  }

  /// Shows the Files sidebar with `url` selected, opening the folders that hold it.
  func revealInSidebar(_ url: URL) {
    split.showSidebar(.files)
    files?.reveal(url)
  }

  @objc func searchAllProjects(_ sender: Any?) { chrome?.focusSearch() }

  func showSessionsList() { split.showSidebar(.sessions) }

  var showsSearchList: Bool { split.shows(.search) }

  /// Command-Return in the search field: the Search list with the typed text.
  func showSearchList() { split.showSidebar(.search) }

  /// Shows the Triggers list with the trigger at `path` selected, and its file in the Viewer, as a click on it does.
  func revealTrigger(_ path: String) {
    split.showSidebar(.triggers)
    split.container.triggers.select(path)
    current?.showInViewer(.file(URL(filePath: path)))
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let current, let target = current.target(forAction: action) { return target }

    if split.container.commands.responds(to: action) { return split.container.commands }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  // MARK: Window

  /// A project counts as opened whenever it comes to the front, by its window or by a switch inside the front window, so macOS's
  /// recent folders (Open Recent and the Dock menu) follow the projects in use. Scratch is not a project there.
  private func noteRecentProject() {
    guard project != app.workspace.scratchDirectory, FileManager.default.fileExists(atPath: project.path) else { return }

    NSDocumentController.shared.noteNewRecentDocumentURL(project)
  }

  func windowDidBecomeMain(_ notification: Notification) {
    noteRecentProject()
    app.saveWindows()
    current?.windowActiveChanged()
    current?.markReadIfShown()
  }

  func windowDidResignMain(_ notification: Notification) {
    current?.windowActiveChanged()
  }

  /// What a relaunch needs to open the window again as it is now: each project with the session it last showed here.
  var saved: SavedWindow {
    let held = projects.all.map { held in
      let last = held === projects.shown ? current : history.entries.last { $0.project.path == held.project.path }
      return SavedWindow.Project(path: held.project.path, session: last?.restorableSessionId ?? held.restoreSession)
    }

    return SavedWindow(projects: held, shown: project.path, showsProjects: projects.showsColumn, frame: window?.frame ?? .zero)
  }

  func windowDidMove(_ notification: Notification) {
    window?.saveFrame(usingName: frameName)
    app.saveWindows()
  }

  func windowDidResize(_ notification: Notification) {
    window?.saveFrame(usingName: frameName)
    app.saveWindows()
  }

  /// A drag of the Viewer's divider changes the width a relaunch brings back.
  @objc private func viewerResized(_ notification: Notification) { app.saveWindows() }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard !isConfirmingClose else { return false }
    guard conversations.contains(where: { $0.viewer.hasUnsavedFileDrafts }) else { return true }

    isConfirmingClose = true
    Task {
      defer { isConfirmingClose = false }

      for conversation in conversations {
        guard await conversation.viewer.confirmClosingFileDrafts(in: sender) else { return }
      }

      sender.close()
    }
    return false
  }

  /// Every conversation closes with the window. One that has run a turn keeps its process; one that never sent a prompt is discarded.
  func windowWillClose(_ notification: Notification) {
    guard !isClosed else { return }

    isClosed = true
    sidebarTicker?.invalidate()
    sidebarTicker = nil
    closeTerminals()

    for conversation in conversations { conversation.close() }

    app.closed(self)
    history = NavigationHistory()
    conversationsWithDrafts.removeAll()

    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }

    inputMonitor = nil
  }
}

/// A project window's content: the sidebar of sessions or files, and a slot that holds the conversation on screen and the Viewer over
/// the bottom panel. Showing or hiding the sidebar is remembered for every window. A window too narrow for everything hides the Viewer,
/// and widening brings it back; the sidebar and the conversation stay. A Scratch window has the slot alone.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let autosaveName = "ProjectPanels"
  private static let placedSidebarKey = "PlacedSidebar"
  private static let sidebarWidths = 220.0...440.0
  let projects: WindowProjects
  let columns: SidebarColumns
  let hasSidebar: Bool
  let slot: ConversationSlot
  let sidebarItem: NSSplitViewItem
  let contentItem: NSSplitViewItem
  /// The first window's sidebar starts 300 points wide once the split view has a width; later ones take the last width set.
  private var placesSidebar = !UserDefaults.standard.bool(forKey: ProjectSplitController.placedSidebarKey)
  var shown: WindowProject { projects.shown }
  var sidebar: SessionSidebar { shown.sidebar }
  var container: SidebarContainer { shown.container }
  var viewSettings: ProjectViewSettings { shown.viewSettings }
  var uncommitted: UncommittedFiles { shown.uncommitted }

  init(projects: WindowProjects, column: ProjectColumn, hasSidebar: Bool, servers: WindowServers, runner: PreviewServers) {
    self.projects = projects
    self.hasSidebar = hasSidebar
    slot = ConversationSlot(project: projects.shown.project, servers: servers, runner: runner)
    columns = SidebarColumns(column: column, container: projects.shown.container)
    sidebarItem = NSSplitViewItem(sidebarWithViewController: columns)
    contentItem = NSSplitViewItem(viewController: slot)
    super.init(nibName: nil, bundle: nil)
    fitSidebar(span: 0)
    // The slot's Viewer collapses for a narrow window on its own; the holding priority gives a wider window to the slot.
    sidebarItem.canCollapseFromWindowResize = false
    contentItem.canCollapseFromWindowResize = false
    sidebarItem.holdingPriority = .defaultLow + 10

    if hasSidebar { addSplitViewItem(sidebarItem) }

    addSplitViewItem(contentItem)
    columns.onColumnResize = { [unowned self] in fitSidebar(span: columns.columnSpan) }
  }

  /// Fits the toolbar's sidebar section (window buttons, toggle, and the optional sort and filter), which AppKit otherwise sends to
  /// the overflow menu when the sidebar collapses, and the projects column's `span` beside the lists.
  private func fitSidebar(span: Double) {
    sidebarItem.minimumThickness = Self.sidebarWidths.lowerBound + span
    sidebarItem.maximumThickness = Self.sidebarWidths.upperBound + span
  }

  /// Puts the lists of the project on screen in the sidebar, and its Viewer width in the slot.
  func showShownProject() {
    columns.show(shown.container)
    slot.viewerSplit.project = shown.project
  }

  /// View > Show Projects and Hide Projects.
  @objc func toggleProjects(_ sender: Any?) { showProjects(!projects.showsColumn) }

  /// Adds the projects column to the sidebar, opening the sidebar when it is closed, or takes it away. The sidebar widens or narrows by
  /// the column so the lists beside it keep their width; a relaunch, whose sidebar width was saved with the column in it, passes false.
  func showProjects(_ shows: Bool, widens: Bool = true) {
    guard hasSidebar, shows != columns.showsColumn else { return }

    projects.showsColumn = shows

    if shows, sidebarItem.isCollapsed {
      UserDefaults.standard.set(true, forKey: Self.showsSidebarKey)
      sidebarItem.isCollapsed = false
      splitView.layoutSubtreeIfNeeded()
    }

    let width = columns.view.frame.width

    guard shows else {
      let span = columns.columnSpan
      columns.showColumn(false)
      fitSidebar(span: 0)

      if widens, !sidebarItem.isCollapsed { splitView.setPosition(width - span, ofDividerAt: 0) }

      return
    }

    // The sidebar widens first, so the lists keep their minimum once the column takes its share.
    let span = SidebarColumns.columnWidth + splitView.dividerThickness
    fitSidebar(span: span)
    splitView.setPosition(widens ? width + span : max(width, Self.sidebarWidths.lowerBound + span), ofDividerAt: 0)
    splitView.layoutSubtreeIfNeeded()
    columns.showColumn(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectSplitController is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    guard hasSidebar else { return }

    splitView.autosaveName = Self.autosaveName
    sidebarItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsSidebarKey) as? Bool ?? true)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    guard hasSidebar, placesSidebar, splitView.bounds.width > 0 else { return }

    placesSidebar = false
    UserDefaults.standard.set(true, forKey: Self.placedSidebarKey)
    splitView.setPosition(300, ofDividerAt: 0)
  }

  override func toggleSidebar(_ sender: Any?) {
    guard hasSidebar else { return }

    UserDefaults.standard.set(sidebarItem.isCollapsed, forKey: Self.showsSidebarKey)
    super.toggleSidebar(sender)
  }

  func shows(_ kind: SidebarKind) -> Bool { hasSidebar && !sidebarItem.isCollapsed && container.kind == kind }

  /// Shows `kind`'s list, opening the sidebar first when it is closed.
  func showSidebar(_ kind: SidebarKind) {
    guard hasSidebar else { return NSSound.beep() }

    if sidebarItem.isCollapsed { toggleSidebar(nil) }

    if kind == .sessions, shown.filteredByUncommitted {
      viewSettings.changedFilesOnly = false
      shown.filteredByUncommitted = false
    }

    container.show(kind)
  }

  /// View > Sessions, Files and Triggers.
  @objc func showSidebarKind(_ sender: NSMenuItem) {
    guard let kind = SidebarKind(rawValue: sender.tag) else { return }

    showSidebar(kind)
  }

  /// The toolbar's uncommitted item: the files narrowed to the changed ones, or back to sessions when they already show. Going back
  /// takes the filter off again unless the user put it on.
  @objc func showUncommitted(_ sender: Any?) {
    if shows(.files), viewSettings.changedFilesOnly { return showSidebar(.sessions) }

    if !viewSettings.changedFilesOnly {
      viewSettings.changedFilesOnly = true
      shown.filteredByUncommitted = true
    }

    showSidebar(.files)
  }

  /// View > Transcript and the toolbar's Transcript menu, for every conversation in the project.
  @objc func showTranscriptLevel(_ sender: NSMenuItem) {
    guard let level = TranscriptLevel(rawValue: sender.tag) else { return }

    viewSettings.transcriptLevel = level
  }

  /// Narrows the files sidebar to the files git has changes to, or shows every file again.
  @objc func toggleChangedFiles(_ sender: Any?) {
    shown.filteredByUncommitted = false
    viewSettings.changedFilesOnly.toggle()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    let sidebarActions = [#selector(toggleSidebar(_:)), #selector(showSidebarKind(_:)), #selector(showUncommitted(_:)), #selector(toggleChangedFiles(_:)), #selector(toggleProjects(_:))]

    if !hasSidebar, let action = item.action, sidebarActions.contains(action) { return false }

    if item.action == #selector(toggleProjects(_:)) {
      (item as? NSMenuItem)?.title = String(localized: projects.showsColumn ? .menuViewHideProjects : .menuViewShowProjects)
      return true
    }

    if item.action == #selector(showTranscriptLevel(_:)) {
      (item as? NSMenuItem)?.state = item.tag == viewSettings.transcriptLevel.rawValue ? .on : .off
      return true
    }

    if item.action == #selector(toggleChangedFiles(_:)) {
      (item as? NSMenuItem)?.state = viewSettings.changedFilesOnly ? .on : .off
      return shows(.files)
    }

    if item.action == #selector(showSidebarKind(_:)) {
      (item as? NSMenuItem)?.state = shows(SidebarKind(rawValue: item.tag) ?? .sessions) ? .on : .off
      return true
    }

    let isValid = super.validateUserInterfaceItem(item)

    if item.action == #selector(toggleSidebar(_:)) { (item as? NSMenuItem)?.title = String(localized: sidebarItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar) }

    return isValid
  }
}

/// The model of the conversation on screen, observable so the toolbar follows a switch of conversation as well as a change of model.
@MainActor @Observable
final class ShownModel {
  private(set) var id: String?

  func show(_ id: String?) {
    if id != self.id { self.id = id }
  }
}
