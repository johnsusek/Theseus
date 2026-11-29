import AppKit
import ClaudeWorkspace

/// A project's window: the session sidebar and one conversation beside it. Picking a session in the sidebar swaps the conversation in
/// place, and picking a project in the sidebar's pull-down swaps the project; the conversations swapped out keep running, with their
/// drafts and side panes, until the window closes, and the window returns to a project's last one.
final class ProjectWindowController: NSWindowController, NSWindowDelegate {
  /// The project of the conversation on screen.
  private(set) var project: URL
  unowned let app: AppDelegate
  let controls = WindowControls()
  private lazy var split = ProjectSplitController(controls: controls)
  /// The window's conversations of every project it has shown, the one on screen last. A blank one, at most one per project, is what
  /// New Conversation returns to.
  private(set) var conversations: [ConversationController] = []
  var current: ConversationController? { conversations.last }
  var sidebar: SessionSidebar { split.sidebar }
  private var isClosed = false
  private var chrome: WindowChrome?
  private var sidebarTicker: Timer?
  /// Counts project swaps, so only the newest pass of the sidebar's observation keeps running.
  private var sidebarPass = 0

  private var frameName: String { "Project \(project.path)" }
  var projectName: String { projectTitle(project, scratch: app.workspace.scratchDirectory) }

  init(app: AppDelegate, project: URL) {
    self.app = app
    self.project = project
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)

    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    // Quit and Keep Windows, or the system's setting to keep windows, brings the window back with its conversation.
    window.isRestorable = true
    window.restorationClass = ProjectWindowRestoration.self
    window.identifier = NSUserInterfaceItemIdentifier("Project")
    window.collectionBehavior.formUnion([.fullScreenNone, .managed, .participatesInCycle])
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    window.delegate = self
    controls.window = window
    sidebar.onOpen = { [unowned self] picked in app.showConversation(picked, in: self) }
    sidebar.onOpenInNewWindow = { [unowned self] picked in app.showConversationInNewWindow(picked) }
    sidebar.commandTarget = self
    sidebar.projectButton.fill = { [unowned self] menu in
      let listing = app.listing
      menu.items += projectItems([listing.shown, listing.recent], current: project, action: #selector(switchProject(_:)), target: self, newWindow: #selector(AppDelegate.showProjectInNewWindow(_:)))
      menu.addItem(.separator())
      menu.addItem(withTitle: "Open…", action: #selector(AppDelegate.openProject(_:)), keyEquivalent: "").target = app
    }
    chrome = WindowChrome(window: window, split: split, controls: controls) { [unowned self] in retitle() }
    watchSidebar()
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

  /// Shows `conversation`, adding it to the window when it is new here, and its project with it. Focus stays in the sidebar when a pick
  /// there made the swap.
  func show(_ conversation: ConversationController) {
    let previous = current
    let keepsFocus = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: sidebar.view) == true } ?? false

    conversations.removeAll { $0 === conversation }
    conversations.append(conversation)
    conversation.host = self

    guard conversation !== previous else { return }

    project = conversation.project

    if previous?.project.path != project.path { watchSidebar() }

    split.slot.show(conversation.panes)
    controls.show(app.controls.project(conversation.browserFolder), for: conversation)
    sidebar.current = conversation.session
    retitle()
    window?.invalidateRestorableState()
    conversation.windowActiveChanged()
    conversation.markReadIfShown()

    if !keepsFocus { window?.makeFirstResponder(conversation.focusView) }
  }

  /// Takes `conversation` out of the window, which shows the project's one before it, or a blank one when it was the project's last.
  func remove(_ conversation: ConversationController) {
    let wasCurrent = conversation === current
    conversations.removeAll { $0 === conversation }

    guard wasCurrent else { return }

    if let next = conversations.last(where: { $0.project.path == project.path }) { return show(next) }

    newConversation(nil)
  }

  /// File > New Conversation: the project's blank conversation in this window, made when it has none.
  @objc func newConversation(_ sender: Any?) {
    show(conversations.first { $0.isBlank && $0.project.path == project.path } ?? ConversationController(app: app, host: self, session: nil))
  }

  /// The project pull-down: the project's last conversation in this window, or a blank one there.
  @objc func switchProject(_ sender: NSMenuItem) {
    guard let picked = sender.representedObject as? URL, picked.path != project.path else { return }

    // A new conversation starts in the window's project.
    project = picked
    show(conversations.last { $0.project.path == picked.path } ?? ConversationController(app: app, host: self, session: nil))
    app.noteOpened(picked)
  }

  /// File > New Window: another window of this project.
  @objc func newWindow(_ sender: Any?) {
    app.openWindow(for: project)
  }

  /// The title is the project and the subtitle the conversation on screen, joined in the title while the toolbar is hidden. How the
  /// project's controls are doing takes the conversation's place while there is something to say.
  func retitle() {
    let conversation = controls.activity.status ?? current?.conversationTitle ?? "New Conversation"
    let showsToolbar = window?.toolbar?.isVisible == true
    let title = showsToolbar ? projectName : "\(projectName) – \(conversation)"
    let subtitle = showsToolbar ? conversation : ""

    if window?.title != title { window?.title = title }

    if window?.subtitle != subtitle { window?.subtitle = subtitle }
  }

  /// Restarts the sidebar's observations, which read the window's project. The pull-down has its own, so a session changing in another
  /// project leaves the list alone.
  private func watchSidebar() {
    sidebarPass += 1
    keepCurrent(self) { [pass = sidebarPass] window in
      if window.sidebarPass == pass { window.refreshSidebar() }
    }
    keepCurrent(self) { [pass = sidebarPass] window in
      guard window.sidebarPass == pass else { return }

      let othersWaiting = window.app.workspace.projects.contains { $0.path.standardizedFileURL.path != window.project.path && projectMarks($0.sessions).waiting > 0 }
      window.sidebar.projectButton.show(project: window.projectName, othersWaiting: othersWaiting)
    }
  }

  /// The sidebar lists the project's sessions as the sidebar style says, subsessions under their parent.
  private func refreshSidebar() {
    guard !isClosed else { return }

    let style = SidebarSettings.shared.style

    if style.messageAge == nil {
      sidebarTicker?.invalidate()
      sidebarTicker = nil
    } else if sidebarTicker == nil {
      sidebarTicker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSidebar() } }
    }

    let roots = app.workspace.projects.first { $0.path.standardizedFileURL.path == project.path }?.rootSessions ?? []
    sidebar.show(roots, style: style)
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

    for conversation in conversations { conversation.close() }

    app.closed(self)
    conversations = []
  }
}

/// A project window's content: the session sidebar, and a slot that holds the conversation on screen over the log pane. Showing or
/// hiding the sidebar is remembered, so new windows start the way it was left.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let autosaveName = "ProjectSplit"
  let sidebar = SessionSidebar()
  let slot: ConversationSlot
  let sidebarItem: NSSplitViewItem
  let contentItem: NSSplitViewItem
  /// The first window's sidebar starts 240 pt wide once the split view has a width; later ones take the last width set.
  private var placesSidebar = false

  init(controls: WindowControls) {
    slot = ConversationSlot(controls: controls)
    sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    contentItem = NSSplitViewItem(viewController: slot)
    super.init(nibName: nil, bundle: nil)
    sidebarItem.minimumThickness = 180
    sidebarItem.maximumThickness = 360
    addSplitViewItem(sidebarItem)
    addSplitViewItem(contentItem)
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
    guard placesSidebar, splitView.bounds.width > 0 else { return }

    placesSidebar = false
    splitView.setPosition(240, ofDividerAt: 0)
  }

  override func toggleSidebar(_ sender: Any?) {
    UserDefaults.standard.set(sidebarItem.isCollapsed, forKey: Self.showsSidebarKey)
    super.toggleSidebar(sender)
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(toggleSidebar(_:)) { (item as? NSMenuItem)?.title = sidebarItem.isCollapsed ? "Show Sidebar" : "Hide Sidebar" }

    return super.validateUserInterfaceItem(item)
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
