import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A project window: the session list, one conversation beside it, and that conversation's Viewer at the right.
/// Picking a session in the list swaps the conversation in place; the ones swapped out keep running, with their drafts and Viewers,
/// until the window closes. Back and Forward move through the conversations the window has shown. The quick conversation is a floating window of the
/// Scratch project with only the conversation in it, which hides rather than closes, so it comes back as it was.
final class ProjectWindowController: NSWindowController, NSWindowDelegate {
  private static let showsViewerKey = "ShowsViewer"
  static let showsActivityKey = "ShowsActivity"
  private static let showsJumpBarKey = "ShowsJumpBar"
  private static let showsHistoryBarKey = "ShowsHistoryBar"
  var project: URL { projectState.project }
  /// A project window; the quick conversation, floating over every app; or an app's Claude panel, floating over that app. The last two
  /// show only the conversation.
  enum Style: Equatable {
    case project, quick
    /// The app's library id.
    case appPanel(String)
  }

  unowned let app: AppDelegate
  let style: Style
  var isProject: Bool { style == .project }
  let servers: WindowServers
  let split: ProjectSplitController
  private var projectState: ProjectWindowState { split.state }
  /// The conversation on screen, which can trail `current` while a removal picks the next one.
  private weak var shown: ConversationController?
  private var chromeGeneration = 0
  private var inputMonitor: Any?
  var conversations: [ConversationController] { projectState.conversations }
  var current: ConversationController? { projectState.history.current }
  var sidebar: SessionSidebar? { split.container?.sessions }
  /// The Viewer shows in this window, whichever conversation is on screen. A new project window starts as the last one set it; the quick
  /// conversation keeps its own and starts closed.
  var showsViewer: Bool {
    didSet {
      if isProject { UserDefaults.standard.set(showsViewer, forKey: Self.showsViewerKey) }
    }
  }
  /// The right panel shows the Activity list in place of the Viewer, picked per conversation.
  var panelShowsActivity: Bool {
    get { split.slot.viewerSplit.panel.showsActivity }
    set {
      guard isProject else { return }

      current?.panelShowsActivity = newValue
      split.slot.viewerSplit.setShowsActivity(newValue)
      UserDefaults.standard.set(newValue, forKey: Self.showsActivityKey)
    }
  }
  /// The Activity list is on screen.
  var showsActivity: Bool { split.slot.viewerSplit.isActivityShown }
  var activity: ActivityPanel { split.slot.viewerSplit.panel.activity }
  var files: FileSidebar? { split.container?.files }
  var sidebarCommandSelection: [Session]? { split.shows(.sessions) ? sidebar?.commandSelection : nil }
  /// The sessions the sidebar lists, in order, as its last layout found them; the Quick Conversation window has none.
  let listed = ListedSessions()
  var listedSessions: [Session] { listed.sessions }
  var panel: BottomPanel { split.slot.panel }
  private var isClosed = false
  private var isConfirmingClose = false
  private var chrome: WindowChrome?
  private(set) lazy var searchRun = SearchRun(host: self)
  private let planPopover = ControlPopover()
  /// The model the conversation on screen runs, which decides the model-scoped plan limits the toolbar shows.
  private let shownModel = ShownModel()
  private var sidebarTicker: Timer?

  private var frameName: String {
    switch style {
    case .project: "Project \(project.path)"
    case .quick: "Quick Conversation"
    case .appPanel(let id): "App Panel \(id)"
    }
  }
  var projectName: String { project.lastPathComponent }
  var planMeter: PlanMeter { PlanMeter(app.workspace.planUsage, balance: app.workspace.creditBalance, model: shownModel.id) }

  /// The window the menu bar acts on: the main window's, as NSDocumentController picks it, so a popover's or sheet's key window passes
  /// to the window under it. An inactive app has no main window, and accessibility clients still open its menus, so the frontmost
  /// project window answers.
  static var front: ProjectWindowController? { NSApp.mainWindow?.windowController as? ProjectWindowController ?? frontProject }
  /// The same, passing over the quick conversation, for commands that act on a project the user opened.
  static var frontProject: ProjectWindowController? {
    ([NSApp.mainWindow].compactMap(\.self) + NSApp.orderedWindows).lazy.compactMap { $0.windowController as? ProjectWindowController }.first { $0.isProject }
  }

  init(app: AppDelegate, project: URL, style: Style = .project) {
    self.app = app
    self.style = style
    let isProject = style == .project
    showsViewer = isProject && UserDefaults.standard.bool(forKey: Self.showsViewerKey)
    let servers = WindowServers(runner: app.previewServers)
    self.servers = servers
    let state = ProjectWindowState(project: project, notes: isProject ? app.workspace.notesFolder(for: project) : nil, servers: servers, discovery: isProject ? app.files(in: project) : nil, pins: app.linkStore)
    split = ProjectSplitController(state: state, servers: servers)
    let window: NSWindow

    switch style {
    case .project:
      window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 520), styleMask: ProjectWindowController.styleMask, backing: .buffered, defer: false)
    case .quick:
      window = QuickWindow()
    case .appPanel:
      window = AppPanel()
    }

    super.init(window: window)

    window.isReleasedWhenClosed = false
    // The app saves and reopens its project windows itself, so they come back whatever the system's setting for closing windows on quit.
    window.isRestorable = false
    window.collectionBehavior.formUnion([.fullScreenNone, .managed, .participatesInCycle])
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    window.contentMinSize.width = split.minimumWidth

    split.slot.viewerSplit.onActivityVisibilityChanged = { [weak self] shown in
      guard let self else { return }

      if shown { current?.feedActivity() } else { activity.suspend() }
    }
    split.slot.viewerSplit.panel.toolbar.onPick = { [weak self] activity in self?.panelShowsActivity = activity }

    window.delegate = self
    servers.window = window
    split.slot.onPanelFocusLost = { [weak self] in self?.window?.makeFirstResponder(self?.current?.focusView) }
    let jumpBar = split.slot.viewerSplit.jumpBar
    // The quick conversation and a panel have no toolbar for the bars to sit under, so they show neither.
    jumpBar.isHidden = !isProject || !UserDefaults.standard.bool(forKey: Self.showsJumpBarKey)
    jumpBar.fill = { [unowned self] index in index == 0 ? projectMenu() : sessionMenu() }
    let historyBar = split.slot.viewerSplit.historyBar
    historyBar.isHidden = !isProject || !UserDefaults.standard.bool(forKey: Self.showsHistoryBarKey)
    historyBar.onPick = { [unowned self] session in app.showConversation(session, in: self) }
    historyBar.menuItems = { [unowned self] session in conversationMenuItems([session]) }

    if let container = state.container {
      wireLists(container)
      chrome = WindowChrome(window: window, split: split, servers: servers, host: self)
      container.setShown(split.isSidebarShown)
    }

    // Esc in the prompt or the transcript, not in a card, a find bar or the Viewer, and not while the prompt is composing text.
    let hidesOnEscape = { [unowned self] in
      guard let current, let responder = self.window?.firstResponder else { return false }

      let views: [NSTextView] = [current.content.prompt.textView, current.content.transcript.textView]

      return views.contains { $0 === responder && !$0.hasMarkedText() }
    }

    (window as? QuickWindow)?.hidesOnEscape = hidesOnEscape
    (window as? AppPanel)?.hidesOnEscape = hidesOnEscape

    if isProject {
      keepCurrent(self) { $0.refreshSidebar() }
      sidebarTicker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshAges() }
      }
    }
    retitle()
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

  private func wireLists(_ container: SidebarContainer) {
    container.onVisibleKindChange = { [weak self] kind in self?.projectState.sidebarKind = kind }
    let sidebar = container.sessions
    sidebar.onOpen = { [unowned self] picked in app.showConversation(picked, in: self) }
    sidebar.onBlur = { [unowned app] in SidebarSettings.shared.readInView.formIntersection(app.conversations.filter(\.isShown).compactMap { $0.session?.id }) }
    sidebar.commandTarget = self
    sidebar.onRename = { [unowned self] in commitRename($0, to: $1) }
    sidebar.onRenameFolder = { [unowned self] in commitFolderRename($0, to: $1) }
    sidebar.onFile = { [unowned self] in fileSessions($0, in: $1) }
    sidebar.onNest = { [unowned self] in nestSessions($0, under: $1) }
    sidebar.onAnswer = { [unowned self] in answer($0, with: $1) }
    container.triggers.onTrigger = { [unowned self] item in current?.showInViewer(.file(URL(filePath: item.path))) }
    container.triggers.onRun = { [unowned self] run in
      guard let session = run.session.flatMap(app.workspace.session) else { return NSSound.beep() }

      app.showConversation(session, in: self)
    }
    container.triggers.commandTarget = self
    container.triggerItems = { [weak self] in
      guard let self else { return [] }

      return app.triggers.items(in: app.files(in: project))
    }
    container.refreshTriggers = { [weak self, weak container] in
      guard let self, let container else { return }

      container.triggers.show(container.triggerItems(), agentOn: app.triggers.agentStatus == .enabled)
    }
    container.search.run = searchRun
    container.files.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
    container.files.actions.pinProject = project
    container.files.actions.pinTarget = self
    container.memories.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
    container.skills.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
    keepCurrent(self) { controller in controller.split.container?.skills.follow(controller.workspaceProject?.sessions.compactMap(\.live) ?? []) }
    container.memories.live = { [unowned self] in current?.session?.live ?? workspaceProject?.sessions.compactMap(\.live).first }
    container.artifacts.onSelect = { [unowned self] artifact in showArtifact(artifact.folder) }
    // Observation re-runs can call these after the window closes, so they hold the controller weakly.
    container.artifacts.library = { [weak self] in self?.app.extensionLoader.libraryArtifacts ?? [] }
    container.extensionLists.window = self
    container.extensionLists.onGone = { [weak container] address in container?.listGone(address) }
    container.listEntries = { [weak self] in
      guard let self else { return [] }

      return app.extensionLoader.sidebarLists(in: self)
    }
    container.memories.session = { [unowned self] id in app.workspace.session(id) }
    container.memories.onOpenSession = { [unowned self] session in app.showConversation(session, in: self) }
  }

  /// Puts the window on screen where the project's window last was. A second window of the project, or one whose place another window
  /// holds, steps down and right from the front window, back to the screen's top left when that would leave the screen.
  func open() {
    guard let window else { return }

    if style == .quick {
      if !window.setFrameUsingName(frameName), let visible = NSScreen.main?.visibleFrame {
        window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.minY + (visible.height - window.frame.height) * 2 / 3))
      }

      window.setFrameAutosaveName(frameName)
      return window.makeKeyAndOrderFront(nil)
    }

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

    // A second window of the project finds the name taken and goes unsaved.
    window.setFrameAutosaveName(frameName)
    window.makeKeyAndOrderFront(nil)
  }

  /// Puts an app's panel on screen, at its saved frame, or the first time beside `appWindow`, the app's key window, or in the middle of
  /// the screen when the app shows none. The panel takes the keyboard while the app stays the active app.
  func openPanel(beside appWindow: NSRect) {
    guard let window else { return }

    if !window.isVisible, !window.setFrameUsingName(frameName), let visible = (NSScreen.screens.first { $0.frame.intersects(appWindow) } ?? NSScreen.main)?.visibleFrame {
      var frame = window.frame

      if appWindow.isEmpty {
        frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + (visible.height - frame.height) * 2 / 3)
      } else {
        let right = appWindow.maxX + 12
        frame.origin.x = right + frame.width <= visible.maxX ? right : max(visible.minX, appWindow.minX - 12 - frame.width)
        frame.origin.y = max(visible.minY, appWindow.maxY - frame.height)
      }

      window.setFrame(frame, display: false)
    }

    window.setFrameAutosaveName(frameName)
    window.orderFrontRegardless()
    window.makeKey()
  }

  /// Shows `conversation` as the newest entry in the window's history, adding it to the window when it is new here.
  /// A conversation dropped from the forward history stays open while it has unsaved Viewer edits.
  func show(_ conversation: ConversationController) {
    let before = projectState.history.unique
    projectState.drafts.removeAll { $0 === conversation }
    projectState.history.visit(conversation)
    present(conversation)

    for dropped in before where !projectState.history.entries.contains(where: { $0 === dropped }) {
      if dropped.viewer.hasUnsavedFileDrafts { projectState.drafts.append(dropped) } else { dropped.close() }
    }
  }

  /// Puts `conversation` on screen. Focus stays in the sidebar when a pick there made the swap.
  private func present(_ conversation: ConversationController) {
    let previous = shown
    let responder = window?.firstResponder as? NSView
    let keepsFocus = split.container.map { responder?.isDescendant(of: $0.view) == true } ?? false

    conversation.host = self
    shown = conversation

    guard conversation !== previous else { return }

    // A transcript still loading has nothing to picture, so the picture from its last time on screen stays.
    if let previous, !previous.content.transcript.isLoading { previous.content.takePicture() }

    previous?.setShown(false)

    // While the list has focus, a session read there keeps its rank, so arrowing on does not reorder the rows underfoot.
    if !keepsFocus, let id = previous?.session?.id { SidebarSettings.shared.readInView.remove(id) }

    split.slot.show(conversation.content)
    observeChrome(for: conversation)
    let wasActivityShown = showsActivity

    // Turning the panel to the Activity list feeds it; a list already up gets the new conversation here. It empties at once, and
    // fills when the conversation's history is in.
    if isProject { split.slot.viewerSplit.setShowsActivity(conversation.panelShowsActivity) }

    if wasActivityShown, showsActivity { conversation.feedActivity() }

    conversation.setShown(true)
    previous?.viewer.place()
    conversation.viewer.place()
    app.saveWindows()
    conversation.markReadIfShown()

    if !keepsFocus { window?.makeFirstResponder(conversation.focusView) }
  }

  private func observeChrome(for conversation: ConversationController) {
    chromeGeneration += 1

    keepCurrent(self) { [weak conversation, chromeGeneration] controller in
      guard !controller.isClosed, controller.chromeGeneration == chromeGeneration, let conversation else { return }

      controller.servers.show(conversation.folder, for: conversation)
      controller.shownModel.show(conversation.session?.live?.model)
      controller.sidebar?.current = conversation.session
      controller.retitle()
    }
  }

  /// Takes `conversation` out of the window and its history.
  func remove(_ conversation: ConversationController) {
    let wasCurrent = conversation === current

    projectState.drafts.removeAll { $0 === conversation }
    projectState.history.remove(conversation)

    guard wasCurrent else { return }

    // The entry before the removed one is now current but not yet on screen.
    guard let current else { return leave() }

    present(current)
  }

  /// Shows the nearest conversation behind the one on screen, else ahead of it, else the blank one.
  func leave() {
    guard let position = projectState.history.back.first ?? projectState.history.forward.first else { return newConversation(nil) }

    go(to: position)
  }

  private func go(to position: Int) {
    projectState.history.move(to: position)

    if let current { present(current) }
  }

  var canGoBack: Bool { !projectState.history.back.isEmpty }
  var canGoForward: Bool { !projectState.history.forward.isEmpty }

  /// Conversation > Back and the toolbar's Back. Cmd-[ reaches a web page instead while it has focus.
  @objc func goBack(_ sender: Any?) {
    if let position = projectState.history.back.first { go(to: position) }
  }

  @objc func goForward(_ sender: Any?) {
    if let position = projectState.history.forward.first { go(to: position) }
  }

  /// An item of the Back or Forward button's menu.
  @objc func goToHistoryEntry(_ sender: NSMenuItem) { go(to: sender.tag) }

  /// The conversations a press on Back or Forward lists, nearest first.
  func historyItems(forward: Bool) -> [NSMenuItem] {
    let positions = forward ? projectState.history.forward : projectState.history.back

    return positions.map { position in
      let item = NSMenuItem(title: projectState.history.entries[position].conversationTitle, action: #selector(goToHistoryEntry(_:)), keyEquivalent: "")
      item.target = self
      item.tag = position
      return item
    }
  }

  /// The mouse's back and forward buttons, and swipes over the conversation, which the window takes when this returns true. Over the
  /// Viewer they take its Back and Forward, which go back and forward in a web page first.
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

      if back { goBack(nil) } else { goForward(nil) }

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
  /// scrolls sideways, and goes back or forward once the swipe completes. The conversation slides with the swipe, off the one Back
  /// goes to or under the one Forward brings in, unless the system reduces motion. Over the Viewer the swipe is the Viewer's.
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

    let slides = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: canGoForward ? -1 : 0, max: canGoBack ? 1 : 0) { [weak self] amount, _, isComplete, _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        let history = self.projectState.history
        let positions = amount > 0 ? history.back : history.forward

        if slides, amount != 0, let position = positions.first { self.split.slot.beginSwipe(to: history.entries[position].content, isBack: amount > 0) }

        self.split.slot.swipe(amount)
        guard isComplete else { return }

        self.split.slot.endSwipe(keepsPicture: abs(amount) >= 1)

        if amount >= 1 { self.goBack(nil) } else if amount <= -1 { self.goForward(nil) }
      }
    }

    return true
  }

  /// File > New Conversation: the window's blank conversation, made when it has none, with its prompt in focus. From a folder's context
  /// menu it is filed in that folder.
  @objc func newConversation(_ sender: Any?) {
    let conversation = projectState.conversations.first(where: \.isBlank) ?? ConversationController(app: app, host: self, session: nil)
    let folderId = ((sender as? NSMenuItem)?.representedObject as? SessionFolder)?.id
    conversation.folderId = folderId

    if let session = conversation.session, session.folderId != folderId {
      perform(String(localized: .sidebarFolderFailed)) { try app.workspace.setFolder(folderId, for: [session]) }
    }

    shown?.viewer.hide()
    showsViewer = false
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
        list.rows = meter.rows(burn: meter.creditsBurn())
        list.note = GeneralSettings.shared.promptSuggestions && meter.isNearLimit ? String(localized: .planUsageSuggestionsPaused) : nil
      }

      popover.show(relativeTo: gauge.bounds, of: gauge, preferredEdge: gauge.isFlipped ? .maxY : .minY)
      Task { await current?.session?.live?.readPlanUsage() }
    }
  }

  /// Project > Switch Project… opens the jump bar's project; the toolbar breadcrumb's project opens the same menu from itself.
  @objc func switchProject(_ sender: Any?) {
    guard let segment = sender as? BreadcrumbSegment else { return split.slot.viewerSplit.jumpBar.project.performClick(nil) }

    popUp(projectMenu(), at: segment)
  }

  /// Every project under Today, Yesterday, Previous 7 Days and Older by last activity, then Open Folder; `shown` is this project's.
  private func projectMenu() -> (items: [NSMenuItem], shown: NSMenuItem?) {
    let entries = projectEntries(app.workspace.projects, open: app.openProjects, query: "") { FileManager.default.fileExists(atPath: $0.path) }
    var items: [NSMenuItem] = []

    for (title, group) in recencySections(entries, date: \.lastActive) {
      items.append(.sectionHeader(title: title))
      items += projectItems([group], action: #selector(AppDelegate.showProject(_:)), target: app)
    }

    if !items.isEmpty { items.append(.separator()) }

    let open = NSMenuItem(title: String(localized: .projectOpen), action: #selector(AppDelegate.openProject(_:)), keyEquivalent: "")
    open.target = app
    return (items + [open], items.first { ($0.representedObject as? URL)?.path == project.path })
  }

  /// Conversation > Switch Conversation… opens the jump bar's conversation; the toolbar breadcrumb's session opens the same menu from itself.
  @objc func switchSession(_ sender: Any?) {
    guard let segment = sender as? BreadcrumbSegment else { return split.slot.viewerSplit.jumpBar.session.performClick(nil) }

    popUp(sessionMenu(), at: segment)
  }

  /// The sessions as the sidebar sorts and groups them, each with its status mark, then New Conversation;
  /// `shown` is the one on screen.
  private func sessionMenu() -> (items: [NSMenuItem], shown: NSMenuItem?) {
    let layout = sidebarLayout(conversationRoots.filter { !$0.isArchived }, folders: folders, drafts: draftSessions, style: projectState.commands.style, query: "", now: .now)
    var items: [NSMenuItem] = []

    for section in layout.sections where !section.sessions.isEmpty {
      if let title = section.title { items.append(.sectionHeader(title: title)) }

      for session in section.sessions {
        var mark = SessionMark(session)?.mark
        if mark?.size == Mark.dotSize { mark?.size = 5 }

        let item = NSMenuItem(title: session.rowTitle, action: #selector(showPickedSession(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = session
        item.toolTip = mark?.label
        item.image = mark?.image

        // macOS 27 hides menu item images unless asked to show them.
        if #available(macOS 27, *) { item.preferredImageVisibility = .visible }

        items.append(item)
      }
    }

    if !items.isEmpty { items.append(.separator()) }

    let new = NSMenuItem(title: String(localized: .conversationNew), action: #selector(newConversation(_:)), keyEquivalent: "")
    new.target = self
    return (items + [new], items.first { $0.representedObject as? Session === current?.session })
  }

  @objc private func showPickedSession(_ sender: NSMenuItem) {
    guard let session = sender.representedObject as? Session else { return }

    app.showConversation(session, in: self)
  }

  /// Opens `menu` from a toolbar breadcrumb segment with its `shown` item over the segment's icon.
  private func popUp(_ menu: (items: [NSMenuItem], shown: NSMenuItem?), at segment: BreadcrumbSegment) {
    let popUp = NSMenu()
    popUp.items = menu.items
    // The menu's item starts about 11 points left of its icon and is about 22 points tall.
    let top = segment.isFlipped ? segment.bounds.midY - 11 : segment.bounds.midY + 11
    segment.isOpen = true
    popUp.popUp(positioning: menu.shown, at: NSPoint(x: -11, y: top), in: segment)
    segment.isOpen = false
  }

  /// File > New Window: another window of this project.
  @objc func newWindow(_ sender: Any?) {
    app.openWindow(for: project)
  }

  /// A new terminal row in the bottom panel, running `code` when it is given some. Its shell takes the keyboard.
  func runInTerminal(_ code: String?, in directory: URL, onFinish: ((_ output: String, _ status: Int32?) -> Void)? = nil) {
    panel.newTerminal(in: directory, code: code, onFinish: onFinish)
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

  /// View > Show Activity.
  @objc func toggleActivity(_ sender: Any?) {
    setShowsActivity(!showsActivity)
    app.saveWindows()
  }

  /// Opens the right panel on the Activity list, or closes it while the list shows. The quick conversation and a panel have none.
  func setShowsActivity(_ shown: Bool) {
    guard isProject, let current else { return }

    if shown {
      panelShowsActivity = true
      current.viewer.show()
    } else if showsActivity {
      current.viewer.hide()
    }
  }

  /// The panes show_pane and close_pane name. The Viewer is the conversation's own; the others belong to the window.
  enum Pane: String, CaseIterable {
    case viewer, activity, bottomPanel = "bottom_panel", files, changedFiles = "changed_files", sidebar
  }

  func isShown(_ pane: Pane, for conversation: ConversationController) -> Bool {
    switch pane {
    case .viewer: conversation.viewer.isVisible
    case .activity: showsActivity
    case .bottomPanel: panel.isShown
    case .files: split.shows(.files)
    case .changedFiles: split.shows(.files) && split.viewSettings.changedFilesOnly
    case .sidebar: split.isSidebarShown
    }
  }

  /// Opens or closes `pane` without taking the keyboard. Closing the files or the changed files closes the sidebar.
  func setPane(_ pane: Pane, shown: Bool, for conversation: ConversationController) {
    guard isShown(pane, for: conversation) != shown else { return }

    switch pane {
    case .viewer: shown ? conversation.viewer.reveal() : conversation.viewer.hide()
    case .activity: setShowsActivity(shown)
    case .bottomPanel: panel.toggle(in: current?.folder ?? project)
    case .files: shown ? split.showSidebar(.files) : split.toggleSidebar(nil)
    case .changedFiles: shown ? split.showUncommitted(nil) : split.toggleSidebar(nil)
    case .sidebar: split.toggleSidebar(nil)
    }
  }

  /// Brings the right panel in line with the conversation on screen: its Viewer while that is shown attached, or nothing.
  func placeViewer() { split.slot.viewerSplit.showViewer(current?.viewer) }

  var isViewerExpanded: Bool { split.slot.viewerSplit.isViewerExpanded }

  func expandViewer() { split.slot.viewerSplit.expandViewer() }

  /// The jump bar, the toolbar's breadcrumbs and its Title item name the project and the conversation on screen; the hidden window
  /// title names the project for the Window menu, and its subtitle the conversation.
  private func retitle() {
    let conversation = current?.conversationTitle ?? String(localized: .conversationNew)
    let icon = folderIcon(project)

    for crumb in chrome?.crumbs ?? [] { crumb.show(project: projectName, icon: icon, session: conversation) }

    chrome?.title.show(title: projectName, subtitle: conversation)
    split.slot.viewerSplit.jumpBar.show(project: projectName, icon: icon, session: conversation)

    // The session on screen moves to the front; deleted sessions drop out.
    let session = current?.session
    var recent = projectState.recent.filter { $0 !== session && app.workspace.session($0.id) === $0 }
    if let session { recent.insert(session, at: 0) }
    projectState.recent = Array(recent.prefix(30))
    split.slot.viewerSplit.historyBar.show(projectState.recent, current: session)

    if window?.title != projectName { window?.title = projectName }

    if window?.subtitle != conversation { window?.subtitle = conversation }
  }

  /// Relative ages in visible lists and the Viewer's start page move with the clock, while some of the window is on screen.
  private func refreshAges() {
    guard window?.occlusionState.contains(.visible) == true else { return }

    refreshSidebar()
    current?.viewer.refreshHome()

    if let container = split.container, projectState.sidebarKind == .triggers { container.triggers.refreshCells() }
  }

  func refreshSidebar() {
    guard !isClosed, let container = split.container else { return }

    let style = container.commands.style
    let query = container.commands.query
    let layout = sidebarLayout(conversationRoots, folders: folders, drafts: draftSessions, style: style, query: query, now: .now)
    listed.sessions = layout.orderedSessions

    switch projectState.sidebarKind {
    case .sessions: container.sessions.show(layout, style: style, query: query)
    case .memories: container.memories.refreshCells()
    default: break
    }
  }

  private var conversationRoots: [Session] {
    let triggers = app.triggers.items(in: app.files(in: project))
    let runSessions = Set(triggers.filter { $0.file?.listRuns != true }.flatMap { $0.runs.compactMap(\.session) })
    let roots = workspaceProject?.rootSessions ?? []
    return roots.filter { !runSessions.contains($0.id) }
  }

  /// The workspace's record of this window's project, nil until the project has a session or a folder.
  var workspaceProject: Project? { app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path } }

  var folders: [SessionFolder] { workspaceProject?.folders ?? [] }

  /// This window's conversations that have not sent a prompt, which the sidebar lists as New Conversation.
  private var draftSessions: [Session] { conversations.filter(\.isBlank).compactMap(\.session) }

  /// Shows the Files sidebar with `url` selected, opening the folders that hold it.
  func revealInSidebar(_ url: URL) {
    split.showSidebar(.files)
    files?.reveal(url)
  }

  /// Focuses the toolbar's search field, or the Search list's when Customize Toolbar took the field out.
  @objc func searchAllProjects(_ sender: Any?) {
    if chrome?.focusSearch() == true { return }

    split.showSidebar(.search)
    split.container?.search.focusField()
  }

  func showSessionsList() { split.showSidebar(.sessions) }

  var showsSearchList: Bool { split.shows(.search) }

  /// Command-Return in the search field: the Search list with the typed text.
  func showSearchList() { split.showSidebar(.search) }

  /// Shows the Triggers list with the trigger at `path` selected, and its file in the Viewer, as a click on it does.
  func revealTrigger(_ path: String) {
    split.showSidebar(.triggers)
    split.container?.triggers.select(path)
    current?.showInViewer(.file(URL(filePath: path)))
  }

  /// Lists the artifacts and shows the one in `folder` in the Viewer.
  func revealArtifact(_ folder: URL) {
    split.showSidebar(.artifacts)
    split.container?.artifacts.select(folder.path)
    showArtifact(folder)
  }

  /// Registers the artifact so its address resolves, then shows its page, or a native artifact's first tab or list.
  func showArtifact(_ folder: URL) {
    // An app runs only in its own process, so it opens there.
    if AppBundle.isApp(folder) {
      Task {
        do {
          try await app.appHost.open(folder)
        } catch {
          presentError(error)
        }
      }
      return
    }

    guard let current else { return }

    do {
      let artifact = try app.localArtifacts.open(folder)
      guard artifact.isNative else { return current.showInViewer(.page(artifact.url.absoluteString)) }

      let loader = app.extensionLoader

      // An artifact whose manifest Theseus did not write builds nothing until its first tab's approval page is answered.
      guard loader.approval(of: artifact.folder) != .unapproved else { return current.viewer.show(loader.address(of: artifact.folder, mount: ""), title: artifact.manifest.name) }

      Task {
        do {
          try await current.showNative(artifact.folder)
        } catch {
          log.error("Showing \(folder.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
      }
    } catch {
      presentError(error)
    }
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let current, let target = current.target(forAction: action) { return target }

    if projectState.commands.responds(to: action) { return projectState.commands }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  // MARK: Window

  func windowDidBecomeMain(_ notification: Notification) {
    app.saveWindows()

    if isProject {
      app.extensionLoader.windowBecameMain(self)
      split.container?.restoreExtensionList()
    }

    current?.markReadIfShown()

    if showsActivity { activity.rebuild() }
  }

  /// The content runs under the toolbar, which draws the scroll edge effect over whatever scrolls beneath it.
  private static let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

  /// What a relaunch needs to open the window again as it is now.
  var saved: SavedWindow { SavedWindow(project: project.path, session: current?.restorableSessionId, frame: window?.frame ?? .zero, showsActivity: panelShowsActivity) }

  /// View > Show Jump Bar, above the conversation. New windows take the last choice.
  @objc func toggleJumpBar(_ sender: Any?) {
    let jumpBar = split.slot.viewerSplit.jumpBar
    jumpBar.animator().isHidden.toggle()
    UserDefaults.standard.set(!jumpBar.isHidden, forKey: Self.showsJumpBarKey)
  }

  /// View > Show History Bar, under the jump bar. New windows take the last choice.
  @objc func toggleHistoryBar(_ sender: Any?) {
    let historyBar = split.slot.viewerSplit.historyBar
    historyBar.animator().isHidden.toggle()
    UserDefaults.standard.set(!historyBar.isHidden, forKey: Self.showsHistoryBarKey)
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    if isProject { refreshAges() }
  }

  func windowDidMove(_ notification: Notification) { app.saveWindows() }

  func windowDidResize(_ notification: Notification) { app.saveWindows() }

  /// A drag of the Viewer's divider changes the width a relaunch brings back.
  @objc private func viewerResized(_ notification: Notification) { app.saveWindows() }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    // The quick conversation and a panel hide, so they come back as they were left.
    switch style {
    case .project:
      break
    case .quick:
      sender.orderOut(nil)
      return false
    case .appPanel(let id):
      app.appPanels.hide(id)
      return false
    }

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
    split.container?.setShown(false)
    split.container?.extensionLists.keep([])
    closeTerminals()

    for conversation in conversations { conversation.close() }

    app.closed(self)
    app.extensionLoader.closeWindow(self)
    servers.close()
    projectState.history = NavigationHistory()
    projectState.drafts.removeAll()

    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }

    inputMonitor = nil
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
