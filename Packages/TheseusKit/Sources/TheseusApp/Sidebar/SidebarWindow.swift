import AppKit

/// View > Show Sidebar in Window: one window for the app that holds, in place of the project windows' sidebar columns, the sidebar of
/// the project window that was main last, with that window's list, filters and selection. Any other window becoming main, such as
/// Settings or the quick conversation, leaves it empty under a watermark. It takes the keyboard but never becomes main, as an inspector
/// does, so the followed window stays main for the menu bar and for marking a picked conversation read. Its close button hides the
/// sidebar.
@MainActor
final class SidebarWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
  private static let enabledKey = "SidebarInWindow"
  private static let shownKey = "SidebarWindowShown"
  private static let frameName = "Sidebar Window"

  /// The sidebars show here, not in the project windows' columns.
  private(set) var isEnabled = UserDefaults.standard.bool(forKey: SidebarWindow.enabledKey)
  /// The window is open, whichever sidebar it holds, and comes back open at launch.
  private(set) var isShown = UserDefaults.standard.bool(forKey: SidebarWindow.shownKey) {
    didSet { UserDefaults.standard.set(isShown, forKey: Self.shownKey) }
  }
  /// The project window whose sidebar the window holds, nil while another kind of window was main last.
  private(set) weak var followed: ProjectWindowController?
  private let slot = SidebarSlot(showsWatermark: true)
  /// The open project windows, whose columns give up or take back their sidebars as the option changes.
  private let hosts: () -> [ProjectWindowController]

  init(hosts: @escaping () -> [ProjectWindowController]) {
    self.hosts = hosts
    let window = KeyOnlyWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    super.init(window: window)

    // A content view controller sizes the window to its view, so the view starts at the window's size.
    slot.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = slot
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    // The app opens the window itself at launch, as the option and the open state say.
    window.isRestorable = false
    window.contentMinSize = NSSize(width: 220, height: 320)
    window.delegate = self

    if !window.setFrameUsingName(Self.frameName) { window.center() }

    window.setFrameAutosaveName(Self.frameName)
    retitle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarWindow is built in code") }

  /// Takes the sidebar of `host`, or empties the window for nil.
  func follow(_ host: ProjectWindowController?) {
    guard host !== followed else { return }

    let previous = followed
    followed = host
    guard isEnabled else { return }

    previous?.split.placeSidebar()
    place()
  }

  /// Holds the followed sidebar, and opens or closes the window to match. Only showing the sidebar brings an open window in front, so
  /// following another window leaves the windows in their order.
  func place() {
    slot.show(isEnabled ? followed?.split.container : nil)
    followed?.split.placeSidebar()
    retitle()

    guard let window else { return }
    guard isEnabled, isShown else { return window.orderOut(nil) }

    if !window.isVisible, !window.isMiniaturized { window.orderFront(nil) }
  }

  /// Opens the window in front, out of the Dock when minimized, and with the keyboard when `takesKeyboard`.
  func reveal(takesKeyboard: Bool) {
    isShown = true
    place()
    guard let window else { return }

    if window.isMiniaturized { window.deminiaturize(nil) }

    if takesKeyboard { window.makeKeyAndOrderFront(nil) } else { bringForward() }
  }

  /// At launch, the window comes in front of the project windows restored under it.
  func bringForward() {
    guard isEnabled, isShown, NSApp.isActive, let window, !window.isMiniaturized else { return }

    window.orderFront(nil)
  }

  /// A pick in this window's list keeps the keyboard here while the conversation changes in the followed window.
  func holdsKeyboard(for host: ProjectWindowController) -> Bool { isEnabled && window?.isKeyWindow == true && followed === host }

  /// The Window menu lists the window under the project it shows.
  private func retitle() {
    let name = isEnabled ? followed?.projectName : nil

    window?.title = name ?? String(localized: .sidebarWindowTitle)
  }

  /// View > Show Sidebar in Window, or in Panel: moves the sidebars between the project windows' columns and this window. The front
  /// window's sidebar stays open or closed as it was.
  @objc func toggleSidebarWindow(_ sender: Any?) {
    if isEnabled {
      followed?.split.showsSidebarPanel = isShown
    } else {
      isShown = followed?.split.isSidebarShown == true

      if let followed, let window = followed.window, let container = followed.split.container, (window.firstResponder as? NSView)?.isDescendant(of: container.view) == true {
        window.makeFirstResponder(followed.current?.focusView)
      }
    }

    isEnabled.toggle()
    UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)

    for host in hosts() { host.split.placeSidebar() }

    place()
  }

  /// View > Show Sidebar and the project windows' sidebar buttons, while the option is on.
  @objc func toggleSidebar(_ sender: Any?) {
    guard !isShown else {
      isShown = false
      return place()
    }

    reveal(takesKeyboard: false)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleSidebarWindow(_:)):
      menuItem.title = String(localized: isEnabled ? .menuViewShowSidebarInPanel : .menuViewShowSidebarInWindow)
    case #selector(toggleSidebar(_:)):
      menuItem.title = String(localized: isShown ? .menuViewHideSidebar : .menuViewShowSidebar)
    default:
      break
    }

    return true
  }

  /// Menu commands no view here takes reach the followed window: its sidebar commands, then the window and its conversation.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    guard isEnabled, let followed else { return super.supplementalTarget(forAction: action, sender: sender) }

    if followed.split.responds(to: action) { return followed.split }

    if followed.responds(to: action) { return followed }

    return followed.supplementalTarget(forAction: action, sender: sender) ?? super.supplementalTarget(forAction: action, sender: sender)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    isShown = false
    place()
    return false
  }

  /// Undo here reaches the followed window's stack, where its lists' commands register.
  func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { followed?.window?.undoManager }
}

private final class KeyOnlyWindow: NSWindow {
  override var canBecomeMain: Bool { false }
}
