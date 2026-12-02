import AppKit

/// A Viewer's own window. It holds the Viewer's view whenever the conversation's window does not, and is on screen only while the
/// Viewer is shown detached; its close button hides the Viewer and keeps its items. Its toolbar holds the Viewer's items.
final class ViewerWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
  private static let frameName = "Viewer"
  private static let defaultItems: [NSToolbarItem.Identifier] = [.viewerBack, .viewerForward, .viewerReload, .viewerAddress, .flexibleSpace, .viewerFind]
  private unowned let viewer: Viewer
  private let viewerToolbar = ViewerToolbar()

  init(viewer: Viewer) {
    self.viewer = viewer
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    super.init(window: window)

    let toolbar = NSToolbar(identifier: "ViewerWindowToolbar")

    toolbar.delegate = self
    toolbar.autosavesConfiguration = true
    toolbar.allowsUserCustomization = true
    viewerToolbar.isShown = true
    window.toolbar = toolbar
    window.titleVisibility = .hidden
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
  func host(_ controller: ViewerViewController) {
    guard let content = window?.contentView, controller.view.superview !== content else { return }

    controller.removeFromParent()
    controller.view.removeFromSuperview()
    controller.view.frame = content.bounds
    controller.view.autoresizingMask = [.width, .height]
    controller.view.translatesAutoresizingMaskIntoConstraints = true
    content.addSubview(controller.view)
    controller.toolbar = viewerToolbar
    viewerToolbar.controller = controller
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { ViewerToolbar.identifiers + [.flexibleSpace, .space] }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
    viewerToolbar.item(itemIdentifier, forToolbar: flag)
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
