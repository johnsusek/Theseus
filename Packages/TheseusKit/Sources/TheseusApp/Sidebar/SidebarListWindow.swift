import AppKit
import TheseusUI

/// One sidebar list in a window of its own, with Single Window Mode off. It is a utility panel: it floats over the project windows, hides
/// while the app is inactive, and takes the keyboard but never becomes main, so the followed window stays main for the menu bar and for
/// marking a picked conversation read.
@MainActor
final class SidebarListWindow: NSWindowController, NSWindowDelegate {
  let kind: SidebarKind
  private unowned let sidebars: SidebarWindows
  private let content = NSViewController()
  private let savedFrame: SavedFrame
  private weak var pane: SidebarPane?
  /// The project window whose list the window holds.
  var followed: ProjectWindowController? { sidebars.followed }

  /// A first opening cascades from `neighbor`.
  init(_ kind: SidebarKind, sidebars: SidebarWindows, neighbor: NSWindow?) {
    self.kind = kind
    self.sidebars = sidebars
    let window = SidebarPanel(sidebars)
    savedFrame = SavedFrame(window, name: "Sidebar \(kind.rawValue)")
    super.init(window: window)

    let watermark = NSImageView(image: NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) ?? NSImage())
    watermark.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 72, weight: .ultraLight)
    watermark.contentTintColor = .quaternaryLabelColor
    watermark.setAccessibilityElement(false)
    watermark.translatesAutoresizingMaskIntoConstraints = false
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    content.view = NSView(frame: NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
    content.view.addSubview(watermark)
    NSLayoutConstraint.activate([
      watermark.centerXAnchor.constraint(equalTo: content.view.safeAreaLayoutGuide.centerXAnchor),
      watermark.centerYAnchor.constraint(equalTo: content.view.safeAreaLayoutGuide.centerYAnchor)
    ])
    window.contentViewController = content
    window.contentMinSize = NSSize(width: 220, height: 200)
    window.delegate = self

    if savedFrame.restore() { return }

    guard let neighbor else {
      window.center()
      return
    }

    window.setFrameTopLeftPoint(neighbor.cascadeTopLeft(from: NSPoint(x: neighbor.frame.minX, y: neighbor.frame.maxY)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarListWindow is built in code") }

  /// Holds the list of `host`, or the watermark for nil, and opens the window without changing the order of open ones.
  func show(_ host: ProjectWindowController?) {
    hold(host?.split.container?.pane(kind))
    window?.title = host.map { String(localized: .sidebarListWindowTitle(list: kind.title, project: $0.projectName)) } ?? kind.title

    if window?.isVisible == false { window?.orderFront(nil) }
  }

  /// Closes the window and lets its list go.
  func release() {
    hold(nil)
    window?.orderOut(nil)
  }

  private func hold(_ next: SidebarPane?) {
    guard next !== pane || next?.parent !== content else { return }

    if let pane, pane.parent === content {
      pane.setShown(false)
      pane.view.removeFromSuperview()
      pane.removeFromParent()
    }

    pane = next
    content.view.subviews.first?.isHidden = next != nil
    next?.move(to: content, below: content.view.topAnchor, isCompact: true)
    next?.setShown(true)
  }

  /// Menu commands no view here takes reach the followed window: its sidebar commands, then the window and its conversation.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    guard let followed else { return super.supplementalTarget(forAction: action, sender: sender) }

    if followed.split.responds(to: action) { return followed.split }

    if followed.responds(to: action) { return followed }

    return followed.supplementalTarget(forAction: action, sender: sender) ?? super.supplementalTarget(forAction: action, sender: sender)
  }

  /// Undo here reaches the followed window's stack, where its lists' commands register.
  func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { followed?.window?.undoManager }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sidebars.close(kind)
    return false
  }
}

private final class SidebarPanel: NSPanel {
  private unowned let sidebars: SidebarWindows

  init(_ sidebars: SidebarWindows) {
    self.sidebars = sidebars
    super.init(contentRect: NSRect(x: 0, y: 0, width: 280, height: 500), styleMask: [.titled, .closable, .resizable, .utilityWindow, .fullSizeContentView], backing: .buffered, defer: true)
    titlebarAppearsTransparent = true
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true
    isFloatingPanel = true
    isReleasedWhenClosed = false
    // The app opens the window itself at launch, as the option and the open state say.
    isRestorable = false
  }

  /// A panel closes on Escape, which here would close the list from an empty filter field.
  override func cancelOperation(_ sender: Any?) {}

  /// NSWindow answers this action itself, and disables it in a window without a sidebar, before the window controller is asked.
  @objc func toggleSidebar(_ sender: Any?) { sidebars.toggle() }

  override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard menuItem.action == #selector(toggleSidebar(_:)) else { return super.validateMenuItem(menuItem) }

    menuItem.title = String(localized: sidebars.isShown ? .menuViewHideSidebar : .menuViewShowSidebar)
    return true
  }
}
