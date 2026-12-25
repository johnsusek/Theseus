import AppKit

/// View > Show Viewer in Window: one window for the app that holds, in place of the project windows' right panels, the Viewer of the
/// conversation on screen in the project window that was main last. Any other window becoming main, such as Settings or the quick
/// conversation, leaves it empty under a watermark; this window becoming main changes nothing. Its close button hides the Viewer and
/// keeps its tabs.
@MainActor
final class ViewerWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
  private static let enabledKey = "ViewerInWindow"
  private static let shownKey = "ViewerWindowShown"
  private static let frameName = "Viewer Window"
  private static let items: [NSToolbarItem.Identifier] = [.viewerBack, .viewerForward, .viewerTabs, .viewerMarkdownSource, .viewerNewTab]

  /// The Viewer shows here, not in the project windows' panels.
  private(set) var isEnabled = UserDefaults.standard.bool(forKey: ViewerWindow.enabledKey)
  /// The window is open, whichever Viewer it holds, and comes back open at launch.
  var isShown = UserDefaults.standard.bool(forKey: ViewerWindow.shownKey) {
    didSet { UserDefaults.standard.set(isShown, forKey: Self.shownKey) }
  }
  /// The project window whose conversation the window follows, nil while another kind of window was main last.
  private(set) weak var followed: ProjectWindowController?
  private let panel = ViewerPanel()
  /// The open project windows, whose panels give up or take back their Viewers as the option changes.
  private let hosts: () -> [ProjectWindowController]

  /// The followed conversation's Viewer, while the option is on.
  private var followedViewer: Viewer? { isEnabled ? followed?.current?.viewer : nil }

  init(hosts: @escaping () -> [ProjectWindowController]) {
    self.hosts = hosts
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    super.init(window: window)

    // A split item gives the file bar the same place under the toolbar as in a project window.
    let split = NSSplitViewController()
    let item = NSSplitViewItem(viewController: panel)
    item.addTopAlignedAccessoryViewController(panel.fileBar)
    split.addSplitViewItem(item)
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)

    let toolbar = NSToolbar(identifier: "ViewerWindow")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = true
    toolbar.autosavesConfiguration = true
    panel.toolbar.isShown = true
    panel.showsWatermark = true

    window.contentViewController = split
    window.toolbar = toolbar
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    // The app opens the window itself at launch, as the option and the open state say.
    window.isRestorable = false
    window.contentMinSize = NSSize(width: 480, height: 320)
    window.delegate = self

    if !window.setFrameUsingName(Self.frameName) { window.center() }

    window.setFrameAutosaveName(Self.frameName)
    retitle()
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameMain(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerWindow is built in code") }

  @objc private func windowBecameMain(_ notification: Notification) {
    // Open and save panels are main while they run, and stand for no window of their own.
    guard let main = notification.object as? NSWindow, main !== window, !(main is NSPanel) else { return }

    let host = main.windowController as? ProjectWindowController

    follow(host?.isProject == true ? host : nil)
  }

  /// Takes the Viewer of `host`'s conversation on screen, or empties the window for nil.
  func follow(_ host: ProjectWindowController?) {
    guard host !== followed else { return }

    let previous = followed?.current?.viewer
    followed = host
    guard isEnabled else { return }

    previous?.place()
    host?.current?.viewer.place()
    place()
  }

  /// Holds the followed Viewer while it shows, and opens or closes the window to match. Only showing the Viewer brings an open window
  /// in front, so following another conversation leaves the windows in their order.
  func place() {
    panel.show(followedViewer?.attachedController)
    retitle()

    guard let window else { return }
    guard isEnabled, isShown else { return window.orderOut(nil) }

    if !window.isVisible, !window.isMiniaturized { window.orderFront(nil) }
  }

  /// Claude showed something, or the user asked for the Viewer: the window comes in front, out of the Dock when minimized, as a
  /// collapsed panel opens, and the keyboard stays where it was.
  func bringForward() {
    guard isEnabled, isShown, NSApp.isActive, let window else { return }

    if window.isMiniaturized { window.deminiaturize(nil) } else { window.orderFront(nil) }
  }

  /// The Window menu lists the window under the conversation it shows.
  func retitle() {
    window?.title = followedViewer.map { $0.conversation.conversationTitle } ?? String(localized: .viewerWindowTitle)
    window?.subtitle = followedViewer.map { $0.conversation.projectWindow.projectName } ?? ""
  }

  /// View > Show Viewer in Window, or in Panel: moves the Viewer between the project windows' right panels and this window. The front
  /// window's Viewer stays open or closed as it was.
  @objc func toggleViewerWindow(_ sender: Any?) {
    if isEnabled {
      followed?.showsViewer = isShown
    } else {
      isShown = followed?.showsViewer == true
      followed?.current?.viewer.handBackKeyboard()
    }

    isEnabled.toggle()
    UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)

    for host in hosts() {
      host.current?.viewer.place()
      host.placeViewer()
    }

    place()
  }

  /// View > Hide Viewer, from this window. While it holds no Viewer, it closes the window.
  @objc func toggleViewer(_ sender: Any?) {
    guard let followedViewer else { return hideEmpty() }

    followedViewer.toggleViewer(sender)
  }

  private func hideEmpty() {
    isShown = false
    place()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleViewerWindow(_:)):
      menuItem.title = String(localized: isEnabled ? .menuViewShowViewerInPanel : .menuViewShowViewerInWindow)
    case #selector(toggleViewer(_:)):
      if let followedViewer { return followedViewer.validateMenuItem(menuItem) }

      menuItem.title = String(localized: .menuViewHideViewer)
    default:
      break
    }

    return true
  }

  /// Menu commands no view here takes reach the followed conversation: its Viewer, the commands for the applet it shows, and the
  /// conversation itself.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    followedViewer?.conversation.target(forAction: action) ?? super.supplementalTarget(forAction: action, sender: sender)
  }

  /// Back and Forward, and the commands that need the Viewer visible, read whether the window is minimized.
  func windowDidMiniaturize(_ notification: Notification) { followedViewer?.refresh() }

  func windowDidDeminiaturize(_ notification: Notification) { followedViewer?.refresh() }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if let followedViewer { followedViewer.hide() } else { hideEmpty() }

    return false
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.items }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.items + [.space, .flexibleSpace] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    panel.toolbar.item(itemIdentifier, forToolbar: flag)
  }
}
