import AppKit
import ClaudeWorkspace

/// A project's window: the session sidebar, one conversation beside it, and that conversation's Viewer at the right. Picking a session
/// in the sidebar swaps the conversation in place; the ones swapped out keep running, with their drafts and Viewers, until the window closes.
final class ProjectWindowController: NSWindowController, NSWindowDelegate {
  let project: URL
  unowned let app: AppDelegate
  lazy var servers = WindowServers(runner: app.previewServers)
  private lazy var split = ProjectSplitController(project: project, servers: servers, runner: app.previewServers)
  /// The window's conversations, the one on screen last. A blank one, at most one per window, is what New Conversation returns to.
  private(set) var conversations: [ConversationController] = []
  var current: ConversationController? { conversations.last }
  var sidebar: SessionSidebar { split.sidebar }
  var files: FileSidebar { split.container.files }
  var sidebarCommandSelection: [Session]? { split.sidebarItem.isCollapsed || split.container.kind != .sessions ? nil : sidebar.commandSelection }
  var panel: BottomPanel { split.slot.panel }
  private var isClosed = false
  private var chrome: WindowChrome?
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

  private var frameName: String { "Project \(project.path)" }
  var projectName: String { projectTitle(project, scratch: app.workspace.scratchDirectory) }
  private var planMeter: PlanMeter { PlanMeter(app.workspace.planUsage, model: shownModel.id) }

  init(app: AppDelegate, project: URL) {
    self.app = app
    self.project = project
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)

    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    // A relaunch brings the window back with its conversation.
    window.isRestorable = true
    window.restorationClass = ProjectWindowRestoration.self
    window.identifier = NSUserInterfaceItemIdentifier("Project")
    window.collectionBehavior.formUnion([.fullScreenNone, .managed, .participatesInCycle])
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    window.delegate = self
    servers.window = window
    split.slot.onPanelFocusLost = { [weak self] in self?.window?.makeFirstResponder(self?.current?.focusView) }
    sidebar.onOpen = { [unowned self] picked in app.showConversation(picked, in: self) }
    sidebar.commandTarget = self
    files.onPreview = { [unowned self] url in current?.showInViewer(.file(url)) }
    chrome = WindowChrome(window: window, split: split, servers: servers, planMeter: { [unowned self] in planMeter }) { [unowned self] in retitle() }
    projectPopover.onClose = { [unowned self] in chrome?.breadcrumb.project.isOpen = false }
    sessionPopover.onClose = { [unowned self] in chrome?.breadcrumb.session.isOpen = false }
    keepCurrent(self) { $0.refreshSidebar() }
    keepCurrent(self) { $0.retitle() }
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

  /// Shows `conversation`, adding it to the window when it is new here. Focus stays in the sidebar when a pick there made the swap.
  func show(_ conversation: ConversationController) {
    let previous = current
    let keepsFocus = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: sidebar.view) == true } ?? false

    conversations.removeAll { $0 === conversation }
    conversations.append(conversation)
    conversation.host = self

    guard conversation !== previous else { return }

    split.slot.show(conversation.content)
    previous?.viewer.place()
    conversation.viewer.place()
    files.changedFiles = conversation.session?.transcript.changedFiles.map(\.path) ?? []
    servers.show(conversation.folder, for: conversation)
    shownModel.show(conversation.session?.live?.model)
    sidebar.current = conversation.session
    retitle()
    window?.invalidateRestorableState()
    conversation.windowActiveChanged()
    conversation.markReadIfShown()

    if !keepsFocus { window?.makeFirstResponder(conversation.focusView) }
  }

  /// Takes `conversation` out of the window, which shows the one before it, or a blank one when it was the last.
  func remove(_ conversation: ConversationController) {
    let wasCurrent = conversation === current
    conversations.removeAll { $0 === conversation }

    guard wasCurrent else { return }

    if let next = conversations.popLast() { return show(next) }

    newConversation(nil)
  }

  /// File > New Conversation: the window's blank conversation, made when it has none.
  @objc func newConversation(_ sender: Any?) {
    show(conversations.first(where: \.isBlank) ?? ConversationController(app: app, host: self, session: nil))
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

  /// Hangs `popover` from the breadcrumb `segment`, or from the top middle of the window while the toolbar hides it.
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
  func placeViewer() { split.showViewer(current?.viewer.attachedController) }

  /// The breadcrumb names the project and the conversation on screen. The window title joins them for the Window menu and Mission
  /// Control, and shows in the title bar only while the toolbar, and with it the breadcrumb, is hidden.
  func retitle() {
    let conversation = current?.conversationTitle ?? String(localized: .conversationNew)
    let title = String(localized: .windowTitle(project: projectName, conversation: conversation))
    let visibility: NSWindow.TitleVisibility = window?.toolbar?.isVisible == true ? .hidden : .visible
    let projects = app.workspace.projects
    let others = projects.filter { $0.path.standardizedFileURL.path != project.path }
    let sessions = projects.first { $0.path.standardizedFileURL.path == project.path }?.sessions.filter { $0 !== current?.session } ?? []
    let marks = projectMarks(sessions).marks.filter { $0 != .running }

    chrome?.breadcrumb.show(project: projectName, icon: folderIcon(project), othersWaiting: others.contains { projectMarks($0.sessions).waiting > 0 }, session: conversation, marks: marks)

    if window?.title != title { window?.title = title }

    if window?.titleVisibility != visibility { window?.titleVisibility = visibility }
  }

  /// The sidebar lists the project's sessions as the sidebar style says, subsessions under their parent, and the sessions popover
  /// lists them in its own style.
  private func refreshSidebar() {
    guard !isClosed else { return }

    let style = SidebarSettings.shared.style
    let pickerStyle = SidebarSettings.shared.shownPickerStyle

    if style.messageAge == nil, pickerStyle.messageAge == nil {
      sidebarTicker?.invalidate()
      sidebarTicker = nil
    } else if sidebarTicker == nil {
      sidebarTicker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSidebar() } }
    }

    let roots = app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path }?.rootSessions ?? []
    sidebar.show(roots, style: style)

    if sessionPicker.isViewLoaded { sessionPicker.show(roots, style: pickerStyle) }
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let current, let target = current.target(forAction: action) { return target }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  // MARK: Window

  func windowDidBecomeMain(_ notification: Notification) {
    current?.windowActiveChanged()
    current?.markReadIfShown()
  }

  func windowDidResignMain(_ notification: Notification) {
    current?.windowActiveChanged()
  }

  func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
    state.encode(project.path as NSString, forKey: ProjectWindowRestoration.projectKey)

    if let id = current?.restorableSessionId { state.encode(id as NSString, forKey: ProjectWindowRestoration.sessionKey) }
  }

  func windowDidMove(_ notification: Notification) {
    window?.saveFrame(usingName: frameName)
  }

  func windowDidResize(_ notification: Notification) {
    window?.saveFrame(usingName: frameName)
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
    conversations = []
  }
}

/// A project window's content: the session sidebar, a slot that holds the conversation on screen over the bottom panel, and the
/// Viewer's panel at the right, full height. Showing or hiding the sidebar is remembered, so new windows start the way it was left.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let viewerWidthKey = "ViewerWidth"
  /// The conversation's width the Viewer takes room from before the window grows.
  private static let conversationFloor = 920.0
  private static let autosaveName = "ProjectPanels"
  let sidebar = SessionSidebar()
  let container: SidebarContainer
  let slot: ConversationSlot
  let sidebarItem: NSSplitViewItem
  let contentItem: NSSplitViewItem
  private let viewerPanel = ViewerPanel()
  private let viewerItem: NSSplitViewItem
  /// The first window's sidebar starts 300 points wide once the split view has a width; later ones take the last width set.
  private var placesSidebar = false
  private var hasAppeared = false
  /// How much wider the window got to make room for the Viewer, given back when the Viewer hides.
  private var viewerGrowth = 0.0
  private var viewerWidth: Double { UserDefaults.standard.object(forKey: Self.viewerWidthKey) as? Double ?? 420 }

  init(project: URL, servers: WindowServers, runner: PreviewServers) {
    slot = ConversationSlot(servers: servers, runner: runner)
    container = SidebarContainer(sessions: sidebar, files: FileSidebar(root: project))
    sidebarItem = NSSplitViewItem(sidebarWithViewController: container)
    contentItem = NSSplitViewItem(viewController: slot)
    viewerItem = NSSplitViewItem(viewController: viewerPanel)
    super.init(nibName: nil, bundle: nil)
    // Fits the toolbar's sidebar section (window buttons, toggle, and the optional sort and filter), which AppKit otherwise sends to
    // the overflow menu when the sidebar collapses.
    sidebarItem.minimumThickness = 220
    sidebarItem.maximumThickness = 440
    // A wider window widens the Viewer first, then the conversation, and the sidebar last.
    contentItem.holdingPriority = .defaultLow + 5
    viewerItem.minimumThickness = 320
    viewerItem.canCollapse = true
    viewerItem.isCollapsed = true
    addSplitViewItem(sidebarItem)
    addSplitViewItem(contentItem)
    addSplitViewItem(viewerItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectSplitController is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.autosaveName = Self.autosaveName
    placesSidebar = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(Self.autosaveName)") == nil
    sidebarItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsSidebarKey) as? Bool ?? true)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    // The saved layout can bring the panel back open with no Viewer in it.
    if viewerPanel.children.isEmpty, !viewerItem.isCollapsed { viewerItem.isCollapsed = true }

    guard placesSidebar, splitView.bounds.width > 0 else { return }

    placesSidebar = false
    splitView.setPosition(300, ofDividerAt: 0)
  }

  /// A window that opens with the Viewer shown takes its saved frame after the panel opened, and the panel takes up the difference;
  /// it goes back to the width last dragged.
  override func viewDidAppear() {
    super.viewDidAppear()
    guard !hasAppeared else { return }

    hasAppeared = true
    // The saved frame already holds the room the Viewer took.
    viewerGrowth = 0

    if !viewerItem.isCollapsed { splitView.setPosition(splitView.bounds.width - viewerWidth - splitView.dividerThickness, ofDividerAt: 1) }
  }

  /// Puts `controller`'s view in the right panel at the width the Viewer was last dragged to, or closes the panel for nil. The
  /// conversation gives up room down to `conversationFloor`, and the window grows to its right for the rest, as far as its screen
  /// allows; closing gives that growth back.
  func showViewer(_ controller: NSViewController?) {
    guard let controller else { return closeViewer() }
    guard controller !== viewerPanel.children.first else { return }

    viewerPanel.show(controller)
    guard viewerItem.isCollapsed else { return }

    let spare = max(0, slot.view.frame.width - Self.conversationFloor)

    if let window = view.window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
      var frame = window.frame

      viewerGrowth = max(0, min(viewerWidth - spare, visible.width - frame.width))
      frame.size.width += viewerGrowth
      frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
      window.setFrame(frame, display: true)
    }

    viewerItem.isCollapsed = false
    splitView.layoutSubtreeIfNeeded()
    splitView.setPosition(splitView.bounds.width - viewerWidth - splitView.dividerThickness, ofDividerAt: 1)
  }

  private func closeViewer() {
    guard !viewerItem.isCollapsed else { return }

    viewerPanel.show(nil)
    viewerItem.isCollapsed = true

    if let window = view.window, viewerGrowth > 0 { window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: window.frame.width - viewerGrowth, height: window.frame.height)), display: true) }

    viewerGrowth = 0
  }

  /// The Viewer's width is remembered as the user drags its divider. Opening the panel moves the same divider, first to the panel's
  /// narrowest, which is not a width anyone chose.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    guard notification.userInfo?["NSSplitViewDividerIndex"] as? Int == 1, NSApp.currentEvent?.type == .leftMouseDragged, !viewerItem.isCollapsed else { return }

    UserDefaults.standard.set(viewerPanel.view.frame.width, forKey: Self.viewerWidthKey)
  }

  override func toggleSidebar(_ sender: Any?) {
    UserDefaults.standard.set(sidebarItem.isCollapsed, forKey: Self.showsSidebarKey)
    super.toggleSidebar(sender)
  }

  /// View > Sessions and View > Files, which also bring back a hidden sidebar.
  @objc func showSidebarKind(_ sender: NSMenuItem) {
    guard let kind = SidebarKind(rawValue: sender.tag) else { return }

    if sidebarItem.isCollapsed { toggleSidebar(sender) }

    container.show(kind)
  }

  @objc func toggleModifiedFiles(_ sender: Any?) { FileFilter.shared.modifiedOnly.toggle() }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(toggleModifiedFiles(_:)) {
      (item as? NSMenuItem)?.state = FileFilter.shared.modifiedOnly ? .on : .off
      return !sidebarItem.isCollapsed && container.kind == .files
    }

    if item.action == #selector(showSidebarKind(_:)) { (item as? NSMenuItem)?.state = !sidebarItem.isCollapsed && item.tag == container.kind.rawValue ? .on : .off }

    if item.action == #selector(toggleSidebar(_:)) { (item as? NSMenuItem)?.title = String(localized: sidebarItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar) }

    return super.validateUserInterfaceItem(item)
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

/// Rebuilds a project window from its restorable state: its project, and the session it showed once that had a turn.
/// AppKit puts the restored windows back in their frames.
final class ProjectWindowRestoration: NSObject, NSWindowRestoration {
  static let projectKey = "project"
  static let sessionKey = "session"

  static func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping (NSWindow?, (any Error)?) -> Void) {
    let path = state.decodeObject(of: NSString.self, forKey: projectKey) as String?
    let id = state.decodeObject(of: NSString.self, forKey: sessionKey) as String?
    nonisolated(unsafe) let done = completionHandler

    MainActor.assumeIsolated {
      guard let app = NSApp.delegate as? AppDelegate, let path else { return done(nil, nil) }

      app.restoreWindow(for: URL(filePath: path, directoryHint: .isDirectory), sessionId: id) { done($0, nil) }
    }
  }
}
