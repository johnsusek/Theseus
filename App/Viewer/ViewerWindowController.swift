import AppKit

/// A Viewer's own window. It holds the Viewer's view whenever the conversation's window does not, and is on screen only while the
/// Viewer is shown detached; its close button hides the Viewer and keeps its items.
final class ViewerWindowController: NSWindowController, NSWindowDelegate {
  private static let frameName = "Viewer"
  private unowned let viewer: Viewer

  init(viewer: Viewer) {
    self.viewer = viewer
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    super.init(window: window)

    window.title = String(localized: .viewerTitle)
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.contentMinSize = NSSize(width: 320, height: 240)
    window.delegate = self
    window.center()
    window.setFrameUsingName(Self.frameName)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerWindowController is built in code") }

  /// Takes the Viewer's view from wherever it was.
  func host(_ controller: NSViewController) {
    guard let content = window?.contentView, controller.view.superview !== content else { return }

    controller.removeFromParent()
    controller.view.removeFromSuperview()
    controller.view.frame = content.bounds
    controller.view.autoresizingMask = [.width, .height]
    controller.view.translatesAutoresizingMaskIntoConstraints = true
    content.addSubview(controller.view)
  }

  /// The Viewer's commands, from the menu bar and the keyboard, reach the Viewer from this window.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    viewer.responds(to: action) ? viewer : super.supplementalTarget(forAction: action, sender: sender)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    viewer.hide()
    return false
  }

  func windowDidResize(_ notification: Notification) { window?.saveFrame(usingName: Self.frameName) }

  func windowDidMove(_ notification: Notification) { window?.saveFrame(usingName: Self.frameName) }
}
