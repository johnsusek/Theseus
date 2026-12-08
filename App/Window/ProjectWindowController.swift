import AppKit
import ClaudeEngine
import ClaudeWorkspace
import WebKit

/// A project's window: the session sidebar, one conversation beside it, and that conversation's Viewer at the right. Picking a session
/// in the sidebar swaps the conversation in place; the ones swapped out keep running, with their drafts and Viewers, until the window
/// closes. Back and Forward move through the conversations the window has shown.
final class ProjectWindowController: NSWindowController, NSWindowDelegate {
  let project: URL
  unowned let app: AppDelegate
  lazy var servers = WindowServers(runner: app.previewServers)
  private lazy var split = ProjectSplitController(project: project, servers: servers, runner: app.previewServers)
  /// The conversations the window has shown. A blank one, at most one per window, is what New Conversation returns to.
  private var history = NavigationHistory<ConversationController>()
  /// Conversations that left the forward history with unsaved Viewer edits.
  private var conversationsWithDrafts: [ConversationController] = []
  /// The conversation on screen, which can trail `current` while a removal picks the next one.
  private weak var shown: ConversationController?
  private var inputMonitor: Any?
  var conversations: [ConversationController] { history.unique + conversationsWithDrafts }
  var current: ConversationController? { history.current }
  var sidebar: SessionSidebar { split.sidebar }
  var files: FileSidebar { split.filesPanel.files }
  var sidebarCommandSelection: [Session]? { split.sidebarItem.isCollapsed ? nil : sidebar.commandSelection }
  var panel: BottomPanel { split.slot.panel }
  private var isClosed = false
  private var isConfirmingClose = false
  private var chrome: WindowChrome?
  private let planPopover = ControlPopover()
  private let serversPopover = ControlPopover()
  private let contextPopover = ControlPopover()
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
  /// How full the context of the conversation on screen is, for the toolbar's context ring and its popover.
  let shownContext = ShownContext()
  private var sidebarTicker: Timer?

  private var frameName: String { "Project \(project.path)" }
  var projectName: String { projectTitle(project, scratch: app.workspace.scratchDirectory) }
  private var planMeter: PlanMeter { PlanMeter(app.workspace.planUsage, model: shownModel.id) }

  init(app: AppDelegate, project: URL) {
    self.app = app
    self.project = project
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
    sidebar.onOpen = { [unowned self] picked in app.showConversation(picked, in: self) }
    sidebar.onTrigger = { [unowned self] item in current?.showInViewer(.file(URL(filePath: item.path))) }
    sidebar.onRun = { [unowned self] run in
      guard let session = run.session.flatMap(app.workspace.session) else { return NSSound.beep() }

      app.showConversation(session, in: self)
    }
    sidebar.commandTarget = self
    files.onPreview = { [unowned self] url in current?.showInViewer(.file(url, preview: true)) }
    chrome = WindowChrome(window: window, split: split, servers: servers, host: self, planMeter: { [unowned self] in planMeter })
    projectPopover.onClose = { [unowned self] in for crumb in chrome?.crumbs ?? [] { crumb.project.isOpen = false } }
    sessionPopover.onClose = { [unowned self] in for crumb in chrome?.crumbs ?? [] { crumb.session.isOpen = false } }
    keepCurrent(self) { $0.refreshSidebar() }
    keepCurrent(self) { $0.retitle() }
    keepCurrent(self) { host in
      _ = (host.split.filters.messageAge, host.split.filters.changedFilesOnly)
      host.app.saveWindows()
    }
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

  /// Puts `conversation` on screen. Focus stays in the sidebar when a pick there made the swap.
  private func present(_ conversation: ConversationController) {
    let previous = shown
    let keepsFocus = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: sidebar.view) == true } ?? false

    conversation.host = self
    shown = conversation

    guard conversation !== previous else { return }

    previous?.setShown(false)

    if let id = previous?.session?.id { SidebarSettings.shared.readInView.remove(id) }

    split.slot.show(conversation.content)
    conversation.setShown(true)
    previous?.viewer.place()
    conversation.viewer.place()
    shownContext.show(conversation.session?.live?.contextUsage)
    servers.show(conversation.folder, for: conversation)
    shownModel.show(conversation.session?.live?.model)
    sidebar.current = conversation.session
    retitle()
    app.saveWindows()
    conversation.windowActiveChanged()
    conversation.markReadIfShown()

    if !keepsFocus { window?.makeFirstResponder(conversation.focusView) }
  }

  /// Takes `conversation` out of the window and its history.
  func remove(_ conversation: ConversationController) {
    let wasCurrent = conversation === current
    conversationsWithDrafts.removeAll { $0 === conversation }
    history.remove(conversation)
    guard wasCurrent else { return }

    // The entry before the removed one is now current but not yet on screen.
    guard let current, isListed(current) else { return leave() }

    present(current)
  }

  /// Shows the nearest listed conversation behind the one on screen, else ahead of it, else the blank one.
  func leave() {
    guard let position = history.back(isListed).first ?? history.forward(isListed).first else { return newConversation(nil) }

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

  /// File > New Conversation: the window's blank conversation, made when it has none, with its prompt in focus.
  @objc func newConversation(_ sender: Any?) {
    let conversation = conversations.first(where: \.isBlank) ?? ConversationController(app: app, host: self, session: nil)
    show(conversation)
    window?.makeFirstResponder(conversation.focusView)
  }

  /// The toolbar's plan usage popover. Opening it reads the limits again.
  @objc func showPlanUsage(_ sender: Any?) {
    guard let item = sender as? NSToolbarItem else { return }

    let list = MeterListController()
    list.action = MeterListAction(title: String(localized: .planUsageSeeAll), symbol: "arrow.right") { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) }
    planPopover.open(list) { popover in
      keepCurrent(list) { [unowned self] list in
        let meter = planMeter
        list.header = meter.header
        list.rows = meter.rows()
      }

      popover.show(relativeTo: item)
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
      keepCurrent(list) { [unowned self] list in list.rows = ServerListRow.rows(servers) }
      servers.seeFailures()
      popover.show(relativeTo: item)
    }
  }

  /// The toolbar's context popover: how full the context is and what fills it.
  @objc func showContext(_ sender: Any?) {
    guard let item = sender as? NSToolbarItem else { return }

    let list = MeterListController()
    list.action = MeterListAction(title: String(localized: .menuSessionCompact)) { [unowned self] in
      contextPopover.popover?.close()
      current?.compactConversation(nil)
    }

    contextPopover.open(list) { popover in
      keepCurrent(list) { [unowned self] list in
        list.rows = shownContext.meter.rows(shownContext.categories)
        list.isActionEnabled = current?.canCompact == true
      }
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
    }
  }

  /// View > Switch Session… and the breadcrumb's session: the sessions popover.
  @objc func switchSession(_ sender: Any?) {
    projectPopover.popover?.close()

    sessionPopover.open(sessionPicker) { popover in
      sessionPicker.prepare(current: current?.session)
      refreshSidebar()
      present(popover, at: chrome?.crumbs.map(\.session))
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

  func isShown(_ pane: Pane, for conversation: ConversationController) -> Bool {
    switch pane {
    case .viewer: conversation.viewer.wantsShown
    case .bottomPanel: panel.isShown
    case .files: split.showsFiles
    case .changedFiles: split.showsFiles && split.filters.changedFilesOnly
    case .sidebar: !split.sidebarItem.isCollapsed
    }
  }

  /// Opens or closes `pane` without taking the keyboard. Closing the changed files closes the files sidebar.
  func setPane(_ pane: Pane, shown: Bool, for conversation: ConversationController) {
    guard isShown(pane, for: conversation) != shown else { return }

    switch pane {
    case .viewer: shown ? conversation.viewer.show() : conversation.viewer.hide()
    case .bottomPanel: panel.toggle(in: current?.folder ?? project)
    case .files: split.toggleInspector(nil)
    case .changedFiles: shown ? split.showUncommitted(nil) : split.toggleInspector(nil)
    case .sidebar: split.toggleSidebar(nil)
    }
  }

  /// Brings the right panel in line with the conversation on screen: its Viewer while that is shown attached, or nothing.
  func placeViewer() { split.slot.viewerSplit.showViewer(current?.viewer) }

  /// The breadcrumb names the project and the conversation on screen. The window title joins them for the Window menu and Mission
  /// Control.
  func retitle() {
    let conversation = current?.conversationTitle ?? String(localized: .conversationNew)
    let title = String(localized: .windowTitle(project: projectName, conversation: conversation))

    let icon = folderIcon(project)

    for crumb in chrome?.crumbs ?? [] { crumb.show(project: projectName, icon: icon, session: conversation) }

    if window?.title != title { window?.title = title }
  }

  /// The sidebar lists the project's sessions as the sidebar style says, subsessions under their parent, and the sessions popover
  /// lists them in its own style.
  private func refreshSidebar() {
    guard !isClosed else { return }

    let style = split.container.commands.style
    let pickerStyle = SidebarSettings.shared.shownPickerStyle

    // Ages, date groups and the message-age filter all move with the clock.
    if sidebarTicker == nil {
      sidebarTicker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSidebar() } }
    }

    let triggers = app.triggers.items(in: project)
    let runSessions = Set(triggers.flatMap { $0.runs.compactMap(\.session) })
    let roots = (app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path }?.rootSessions ?? []).filter { !runSessions.contains($0.id) }
    sidebar.show(roots, style: style, triggers: triggers, agentOn: app.triggers.agentStatus == .enabled)

    if sessionPicker.isViewLoaded { sessionPicker.show(roots, style: pickerStyle) }
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let current, let target = current.target(forAction: action) { return target }

    if split.container.commands.responds(to: action) { return split.container.commands }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  // MARK: Window

  /// A project counts as opened whenever its window comes to the front, however it got there, so macOS's recent folders (Open
  /// Recent and the Dock menu) follow the projects in use.
  func windowDidBecomeMain(_ notification: Notification) {
    NSDocumentController.shared.noteNewRecentDocumentURL(project)
    app.saveWindows()
    current?.windowActiveChanged()
    current?.markReadIfShown()
  }

  func windowDidResignMain(_ notification: Notification) {
    current?.windowActiveChanged()
  }

  /// What a relaunch needs to open the window again as it is now.
  var saved: SavedWindow {
    SavedWindow(project: project.path, session: current?.restorableSessionId, messageAge: split.filters.messageAge, changedFilesOnly: split.filters.changedFilesOnly, frame: window?.frame ?? .zero)
  }

  /// Takes the filters the window had at quit, before its conversation shows.
  func restore(_ saved: SavedWindow) {
    split.filters.messageAge = saved.messageAge
    split.filters.changedFilesOnly = saved.changedFilesOnly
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

/// A project window's content: the session sidebar, a slot that holds the conversation on screen and the Viewer over the bottom
/// panel, and the files sidebar at the right edge. Showing or hiding the session sidebar is remembered for every window, the files
/// sidebar for each project, and the window grows and shrinks with the files sidebar so the conversation keeps its width. A window too
/// narrow for everything hides the files sidebar and the Viewer, and widening brings them back; the session sidebar and the
/// conversation stay.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let autosaveName = "ProjectPanels"
  private static let placedSidebarKey = "PlacedSidebar"
  /// The project paths whose files sidebar is open.
  private static let showsFilesKey = "ProjectsShowingFiles"
  private let project: URL
  let sidebar = SessionSidebar()
  let filters = WindowFilters()
  let uncommitted: UncommittedFiles
  let container: SidebarContainer
  let slot: ConversationSlot
  let sidebarItem: NSSplitViewItem
  let contentItem: NSSplitViewItem
  let filesPanel: FilesPanel
  private let filesItem: NSSplitViewItem
  /// The first window's sidebar starts 300 points wide once the split view has a width; later ones take the last width set.
  private var placesSidebar = !UserDefaults.standard.bool(forKey: ProjectSplitController.placedSidebarKey)
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it closes the files sidebar.
  private var filteredByUncommitted = false

  init(project: URL, servers: WindowServers, runner: PreviewServers) {
    self.project = project
    slot = ConversationSlot(project: project, servers: servers, runner: runner)
    container = SidebarContainer(sessions: sidebar, commands: SessionListCommands(sidebar: filters))
    uncommitted = UncommittedFiles(root: project)
    filesPanel = FilesPanel(root: project, filters: filters, git: uncommitted)
    sidebarItem = NSSplitViewItem(sidebarWithViewController: container)
    contentItem = NSSplitViewItem(viewController: slot)
    filesItem = NSSplitViewItem(inspectorWithViewController: filesPanel)
    super.init(nibName: nil, bundle: nil)
    // Fits the toolbar's sidebar section (window buttons, toggle, and the optional sort and filter), which AppKit otherwise sends to
    // the overflow menu when the sidebar collapses.
    sidebarItem.minimumThickness = 220
    sidebarItem.maximumThickness = 440
    filesItem.minimumThickness = 220
    filesItem.maximumThickness = 440
    filesItem.allowsFullHeightLayout = true
    // The slot's Viewer collapses for a narrow window on its own; the holding priorities give a wider window to the slot.
    sidebarItem.canCollapseFromWindowResize = false
    contentItem.canCollapseFromWindowResize = false
    filesItem.canCollapseFromWindowResize = true
    sidebarItem.holdingPriority = .defaultLow + 10
    filesItem.holdingPriority = .defaultLow + 5
    addSplitViewItem(sidebarItem)
    addSplitViewItem(contentItem)
    addSplitViewItem(filesItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectSplitController is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.autosaveName = Self.autosaveName
    sidebarItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsSidebarKey) as? Bool ?? true)
    filesItem.isCollapsed = true
    showFiles(UserDefaults.standard.stringArray(forKey: Self.showsFilesKey)?.contains(project.path) == true)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    guard placesSidebar, splitView.bounds.width > 0 else { return }

    placesSidebar = false
    UserDefaults.standard.set(true, forKey: Self.placedSidebarKey)
    splitView.setPosition(300, ofDividerAt: 0)
  }

  override func toggleSidebar(_ sender: Any?) {
    UserDefaults.standard.set(sidebarItem.isCollapsed, forKey: Self.showsSidebarKey)
    super.toggleSidebar(sender)
  }

  override func toggleInspector(_ sender: Any?) {
    var paths = UserDefaults.standard.stringArray(forKey: Self.showsFilesKey)?.filter { $0 != project.path } ?? []

    if filesItem.isCollapsed { paths.append(project.path) }

    UserDefaults.standard.set(paths, forKey: Self.showsFilesKey)
    showFiles(filesItem.isCollapsed)
  }

  var showsFiles: Bool { !filesItem.isCollapsed }

  /// Opens or closes the files sidebar. In a window on screen the window grows or shrinks by the sidebar's width; one still opening
  /// takes its saved frame afterwards.
  func showFiles(_ shown: Bool) {
    guard shown == filesItem.isCollapsed else { return }

    if shown { filesPanel.files.activate() }

    guard let window = view.window, window.isVisible else {
      filesItem.isCollapsed = !shown
      return
    }

    if !shown {
      let width = filesPanel.view.frame.width + splitView.dividerThickness
      filesItem.isCollapsed = true
      return window.widen(by: -width)
    }

    filesItem.isCollapsed = false
    splitView.layoutSubtreeIfNeeded()
    window.widen(by: filesPanel.view.frame.width + splitView.dividerThickness)
  }

  /// The toolbar's uncommitted item: the files sidebar narrowed to the changed files, or closed when it already shows them. Closing
  /// takes the filter off again unless the user put it on.
  @objc func showUncommitted(_ sender: Any?) {
    if !filesItem.isCollapsed, filters.changedFilesOnly {
      if filteredByUncommitted { filters.changedFilesOnly = false }

      filteredByUncommitted = false
      return toggleInspector(sender)
    }

    if !filters.changedFilesOnly {
      filters.changedFilesOnly = true
      filteredByUncommitted = true
    }

    if filesItem.isCollapsed { toggleInspector(sender) }
  }

  /// Narrows the files sidebar to the files git has changes to, or shows every file again.
  @objc func toggleChangedFiles(_ sender: Any?) {
    filteredByUncommitted = false
    filters.changedFilesOnly.toggle()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(toggleChangedFiles(_:)) {
      (item as? NSMenuItem)?.state = filters.changedFilesOnly ? .on : .off
      return !filesItem.isCollapsed
    }

    let isValid = super.validateUserInterfaceItem(item)

    if item.action == #selector(toggleSidebar(_:)) { (item as? NSMenuItem)?.title = String(localized: sidebarItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar) }

    if item.action == #selector(toggleInspector(_:)) { (item as? NSMenuItem)?.title = String(localized: filesItem.isCollapsed ? .menuViewShowFiles : .menuViewHideFiles) }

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

/// How full the context of the conversation on screen is, observable so the toolbar follows its turns and a switch of conversation.
@MainActor @Observable
final class ShownContext {
  private(set) var meter = ContextMeter()
  private(set) var categories: [ContextUsage.Category] = []

  func show(_ usage: ContextUsage?) {
    let meter = ContextMeter(used: usage?.totalTokens ?? 0, max: usage?.maxTokens ?? 0)
    let categories = usage?.categories ?? []

    if meter != self.meter { self.meter = meter }

    if categories != self.categories { self.categories = categories }
  }
}

/// A project window open at quit: its project, the session it showed once that had a turn, its filters and frame.
struct SavedWindow: Codable {
  var project: String
  var session: String?
  var messageAge: Int?
  var changedFilesOnly: Bool
  var frame: CGRect
}
