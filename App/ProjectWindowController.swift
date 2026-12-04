import AppKit
import ClaudeWorkspace
import MacTabs
import WebKit

/// A project's window: the session sidebar, one conversation beside it, and that conversation's Viewer at the right. Picking a session
/// in the sidebar swaps the conversation in place; the ones swapped out keep running, with their drafts and Viewers, until the window
/// closes. Back and Forward move through the conversations the window has shown.
final class ProjectWindowController: NSWindowController, NSWindowDelegate {
  let project: URL
  unowned let app: AppDelegate
  lazy var servers = WindowServers(runner: app.previewServers)
  private lazy var split = ProjectSplitController(project: project, servers: servers, runner: app.previewServers)
  private var tabs = ConversationTabs<ConversationController>()
  private var history: NavigationHistory<ConversationController> {
    get { tabs.history }
    set { tabs.history = newValue }
  }
  /// The conversation on screen, which can trail `current` while a removal picks the next one.
  private weak var shown: ConversationController?
  private var inputMonitor: Any?
  var conversations: [ConversationController] { tabs.entries }
  var current: ConversationController? { tabs.current }
  var sidebar: SessionSidebar { split.sidebar }
  var files: FileSidebar { split.filesPanel.files }
  var sidebarCommandSelection: [Session]? { split.sidebarItem.isCollapsed ? nil : sidebar.commandSelection }
  var panel: BottomPanel { split.slot.panel }
  private var isClosed = false
  private var chrome: WindowChrome?
  private let planPopover = ControlPopover()
  private let serversPopover = ControlPopover()
  private let changesPopover = ControlPopover()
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
  /// The files the conversation on screen changed, for the toolbar's changes item and its popover.
  let shownChanges = ShownChanges()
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
    split.sessionId = { [unowned self] in current?.session?.id }
    split.slot.tabs.onAction = { [weak self] in self?.performTabAction($0) }
    split.slot.onPanelFocusLost = { [weak self] in self?.window?.makeFirstResponder(self?.current?.focusView) }
    sidebar.onOpen = { [unowned self] picked in app.showConversation(picked, in: self) }
    sidebar.commandTarget = self
    files.onPreview = { [unowned self] url in current?.viewer.openFileTab(url, preview: true) }
    files.onOpenTab = { [unowned self] url in current?.viewer.openFileTab(url, preview: false) }
    chrome = WindowChrome(window: window, split: split, servers: servers, host: self, planMeter: { [unowned self] in planMeter })
    projectPopover.onClose = { [unowned self] in chrome?.breadcrumb.project.isOpen = false }
    sessionPopover.onClose = { [unowned self] in chrome?.breadcrumb.session.isOpen = false }
    keepCurrent(self) { $0.refreshSidebar() }
    keepCurrent(self) { $0.retitle() }
    keepCurrent(self) { host in
      _ = (host.split.filters.messageAge, host.split.filters.fileScope)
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

  func show(_ conversation: ConversationController) {
    let before = conversations
    tabs.show(conversation, title: conversation.conversationTitle)
    present(conversation)
    finishTabChange(before)
  }

  private func finishTabChange(_ before: [ConversationController]) {
    let remaining = Set(conversations.map(ObjectIdentifier.init))

    for dropped in before where !remaining.contains(ObjectIdentifier(dropped)) { dropped.close() }

    retitle()
    app.saveWindows()
  }

  private func performTabAction(_ action: TabAction) {
    let before = conversations

    switch action {
    case .newTab: return newTab(nil)
    case .select(let id): tabs.select(id)
    case .close(let id):
      guard tabs.group.items.count > 1 else {
        window?.performClose(nil)
        return
      }

      tabs.close(id)
    case .closeOthers(let id): tabs.closeOthers(keeping: id)
    case .togglePin(let id): tabs.togglePin(id)
    case .move(let id, let before): tabs.move(id, before: before)
    case .promote: return
    }

    if let current { present(current) }

    finishTabChange(before)
  }

  @objc func newTab(_ sender: Any?) {
    let conversation = ConversationController(app: app, host: self, session: nil)
    tabs.add(conversation, title: conversation.conversationTitle)
    present(conversation)
  }

  @objc func selectNextConversationTab(_ sender: Any?) { selectTab(offset: 1) }

  @objc func selectPreviousConversationTab(_ sender: Any?) { selectTab(offset: -1) }

  @objc func toggleConversationTabPin(_ sender: Any?) {
    if let id = tabs.group.selection { performTabAction(.togglePin(id)) }
  }

  @objc func closeOtherConversationTabs(_ sender: Any?) {
    if let id = tabs.group.selection { performTabAction(.closeOthers(id)) }
  }

  func validateTabMenuItem(_ menuItem: NSMenuItem) -> Bool? {
    switch menuItem.action {
    case #selector(selectNextConversationTab(_:)), #selector(selectPreviousConversationTab(_:)):
      return tabs.group.items.count > 1
    case #selector(toggleConversationTabPin(_:)):
      menuItem.title = String(localized: tabs.group.selected?.kind == .pinned ? .menuTabUnpin : .menuTabPin)
      return tabs.group.selection != nil
    case #selector(closeOtherConversationTabs(_:)):
      return tabs.group.items.contains { $0.id != tabs.group.selection && $0.kind != .pinned }
    default: return nil
    }
  }

  private func selectTab(offset: Int) {
    tabs.cycle(offset)

    if let id = tabs.group.selection { performTabAction(.select(id)) }
  }

  func closeSelectedTabOrWindow() {
    guard let selected = tabs.group.selection else {
      window?.performClose(nil)
      return
    }

    performTabAction(.close(selected))
  }

  /// Puts `conversation` on screen. Focus stays in the sidebar when a pick there made the swap.
  private func present(_ conversation: ConversationController) {
    let previous = shown
    let keepsFocus = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: sidebar.view) == true } ?? false

    conversation.host = self
    shown = conversation

    guard conversation !== previous else { return }

    previous?.setShown(false)
    split.slot.show(conversation.content)
    conversation.setShown(true)
    previous?.viewer.place()
    conversation.viewer.place()
    showChanges(of: conversation.session)
    split.showFiles(SessionPanels.isShown(.files, session: conversation.session?.id))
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
    tabs.remove(conversation)
    guard wasCurrent else {
      retitle()
      app.saveWindows()
      return
    }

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
  /// web page the buttons go back and forward in it.
  private func navigate(_ event: NSEvent) -> Bool {
    guard event.window === window, let content = window?.contentView, let hit = content.hitTest(event.locationInWindow) else { return false }

    switch event.type {
    case .otherMouseUp:
      guard event.buttonNumber == 3 || event.buttonNumber == 4 else { return false }

      let back = event.buttonNumber == 3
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
  /// scrolls sideways, and goes back or forward once the swipe completes.
  private func trackSwipe(_ event: NSEvent, over hit: NSView) -> Bool {
    guard event.phase == .began, NSEvent.isSwipeTrackingFromScrollEventsEnabled, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }

    guard let current, hit.isDescendant(of: current.content), canGoBack || canGoForward else { return false }

    var view: NSView? = hit

    while let candidate = view, candidate !== current.content {
      if let scroll = candidate as? NSScrollView, let document = scroll.documentView, document.frame.width > scroll.contentView.bounds.width { return false }

      view = candidate.superview
    }

    event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: canGoForward ? -1 : 0, max: canGoBack ? 1 : 0) { [weak self] amount, _, isComplete, _ in
      guard isComplete else { return }

      MainActor.assumeIsolated {
        if amount >= 1 { self?.goBack(nil) } else if amount <= -1 { self?.goForward(nil) }
      }
    }

    return true
  }

  /// File > New Conversation reuses a blank conversation and focuses its prompt.
  @objc func newConversation(_ sender: Any?) {
    let conversation = conversations.first(where: \.isBlank) ?? ConversationController(app: app, host: self, session: nil)
    show(conversation)
    window?.makeFirstResponder(conversation.focusView)
  }

  /// The toolbar's plan usage popover. Opening it reads the limits again.
  @objc func showPlanUsage(_ sender: Any?) {
    guard let item = sender as? NSToolbarItem else { return }

    let list = MeterListController()
    list.link = (String(localized: .planUsageSeeAll), URL(string: "https://claude.ai/settings/usage")!)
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

  /// The toolbar's changes popover.
  @objc func showChanges(_ sender: Any?) {
    guard let item = sender as? NSToolbarItem else { return }

    let list = ChangeListController()

    changesPopover.open(list) { popover in
      keepCurrent(list) { [unowned self] list in list.rows = shownChanges.rows }
      popover.show(relativeTo: item)
    }
  }

  /// Marks the files `session` changed in the files sidebar and lists them under the toolbar's changes item.
  func showChanges(of session: Session?) {
    let changed = session?.transcript.changedFiles ?? []
    files.changedFiles = changed.map(\.path)
    shownChanges.show(changeRows(changed, base: session?.workingDirectory ?? project))
  }

  /// View > Switch Project… and the breadcrumb's project: the projects popover.
  @objc func switchProject(_ sender: Any?) {
    sessionPopover.popover?.close()
    let picker = ProjectPicker(app: app, current: project)

    projectPopover.open(picker) { popover in
      picker.onDone = { [weak popover] in popover?.close() }
      present(popover, at: chrome?.breadcrumb.project)
    }
  }

  /// View > Switch Session… and the breadcrumb's session: the sessions popover.
  @objc func switchSession(_ sender: Any?) {
    projectPopover.popover?.close()

    sessionPopover.open(sessionPicker) { popover in
      sessionPicker.prepare(current: current?.session)
      refreshSidebar()
      present(popover, at: chrome?.breadcrumb.session)
    }
  }

  /// Hangs `popover` from the breadcrumb `segment`, or from the top middle of the window while the breadcrumb is not on screen.
  private func present(_ popover: NSPopover, at segment: BreadcrumbSegment?) {
    guard let window, let content = window.contentView else { return }

    if let segment, segment.window === window, window.toolbar?.isVisible == true {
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

  /// Brings the right panel in line with the conversation on screen: its Viewer while that is shown attached, or nothing.
  func placeViewer() { split.slot.viewerSplit.showViewer(current?.viewer) }

  /// The breadcrumb names the project and the conversation on screen. The window title joins them for the Window menu and Mission
  /// Control.
  func retitle() {
    tabs.updateTitles(\.conversationTitle)
    split.slot.tabs.render(tabs.group)

    let conversation = current?.conversationTitle ?? String(localized: .conversationNew)
    let title = String(localized: .windowTitle(project: projectName, conversation: conversation))

    chrome?.breadcrumb.show(project: projectName, icon: folderIcon(project), session: conversation)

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

    let roots = app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path }?.rootSessions ?? []
    sidebar.show(roots, style: style)

    if sessionPicker.isViewLoaded { sessionPicker.show(roots, style: pickerStyle) }
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let current, let target = current.target(forAction: action) { return target }

    if split.container.commands.responds(to: action) { return split.container.commands }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  // MARK: Window

  func windowDidBecomeMain(_ notification: Notification) {
    app.saveWindows()
    current?.windowActiveChanged()
    current?.markReadIfShown()
  }

  func windowDidResignMain(_ notification: Notification) {
    current?.windowActiveChanged()
  }

  /// What a relaunch needs to open the window again as it is now.
  var saved: SavedWindow {
    let group = tabs.group
    let ordered = group.items.map { item in
      SavedConversationTabs.Tab(session: tabs.current(in: item.id)?.restorableSessionId, isPinned: item.kind == .pinned)
    }
    let selected = group.items.firstIndex { $0.id == group.selection } ?? 0
    return SavedWindow(project: project.path, session: current?.restorableSessionId, messageAge: split.filters.messageAge, fileScope: split.filters.fileScope, viewerWidth: split.slot.viewerSplit.viewerWidth, frame: window?.frame ?? .zero, tabLayout: SavedConversationTabs(tabs: ordered, selected: selected))
  }

  /// Takes the filters and the Viewer's width the window had at quit, before its conversation shows.
  func restore(_ saved: SavedWindow) {
    split.filters.messageAge = saved.messageAge
    split.filters.fileScope = saved.fileScope
    split.slot.viewerSplit.viewerWidth = saved.viewerWidth
  }

  func restoreTabs(_ saved: SavedWindow, resolve: (String) -> Session?) {
    let layout = saved.tabLayout ?? SavedConversationTabs(tabs: [.init(session: saved.session, isPinned: false)], selected: 0)
    let existing = tabs.group.selection
    var selected: String?

    for (index, tab) in layout.tabs.enumerated() {
      let session = tab.session.flatMap(resolve)
      guard existing == nil || session != nil else { continue }

      let conversation = ConversationController(app: app, host: self, session: session)
      let id = tabs.add(conversation, title: conversation.conversationTitle, pinned: tab.isPinned)

      if index == layout.selected { selected = id }
    }

    if let selection = existing ?? selected { tabs.select(selection) }

    if let current { present(current) } else { newTab(nil) }

    retitle()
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

  /// Every conversation closes with the window. One that has run a turn keeps its process; one that never sent a prompt is discarded.
  func windowWillClose(_ notification: Notification) {
    guard !isClosed else { return }

    isClosed = true
    sidebarTicker?.invalidate()
    sidebarTicker = nil
    closeTerminals()

    for conversation in conversations { conversation.close() }

    app.closed(self)
    tabs = ConversationTabs()

    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }

    inputMonitor = nil
  }
}

/// A project window's content: the session sidebar, a slot that holds the conversation on screen and the Viewer over the bottom
/// panel, and the files sidebar at the right edge. Showing or hiding the session sidebar is remembered for every window, the files
/// sidebar for each session, and the window grows and shrinks with the files sidebar so the conversation keeps its width. A window too
/// narrow for everything hides the files sidebar and the Viewer, and widening brings them back; the session sidebar and the
/// conversation stay.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let autosaveName = "ProjectPanels"
  private static let placedSidebarKey = "PlacedSidebar"
  let sidebar = SessionSidebar()
  let filters = WindowFilters()
  let container: SidebarContainer
  let slot: ConversationSlot
  let sidebarItem: NSSplitViewItem
  let contentItem: NSSplitViewItem
  let filesPanel: FilesPanel
  private let filesItem: NSSplitViewItem
  /// The session on screen, whose files sidebar the toggle opens or closes.
  var sessionId: () -> String? = { nil }
  /// The first window's sidebar starts 300 points wide once the split view has a width; later ones take the last width set.
  private var placesSidebar = !UserDefaults.standard.bool(forKey: ProjectSplitController.placedSidebarKey)

  init(project: URL, servers: WindowServers, runner: PreviewServers) {
    slot = ConversationSlot(servers: servers, runner: runner)
    container = SidebarContainer(sessions: sidebar, commands: SessionListCommands(sidebar: filters))
    filesPanel = FilesPanel(root: project, filters: filters)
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
    SessionPanels.set(.files, shown: filesItem.isCollapsed, session: sessionId())
    showFiles(filesItem.isCollapsed)
  }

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

  /// Turns on the files filter the item's tag names, or off when it is already on.
  @objc func showFileScope(_ sender: NSMenuItem) {
    let scope = FileScope(rawValue: sender.tag) ?? .all
    filters.fileScope = filters.fileScope == scope ? .all : scope
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(showFileScope(_:)) {
      (item as? NSMenuItem)?.state = filters.fileScope.rawValue == item.tag ? .on : .off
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

/// The changed files of the conversation on screen, observable so the toolbar follows its edits and a switch of conversation.
@MainActor @Observable
final class ShownChanges {
  private(set) var rows: [ChangeRow] = []

  func show(_ rows: [ChangeRow]) {
    if rows != self.rows { self.rows = rows }
  }
}

/// A project window open at quit: its project, the session it showed once that had a turn, its filters, Viewer width and frame.
struct SavedWindow: Codable {
  var project: String
  var session: String?
  var messageAge: Int?
  var fileScope: FileScope
  var viewerWidth: Double
  var frame: CGRect
  var tabLayout: SavedConversationTabs?
}
