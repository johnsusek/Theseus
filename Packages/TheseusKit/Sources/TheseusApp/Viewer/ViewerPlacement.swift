import AppKit

/// Where a Viewer's view sits. Shown, it fills its window's right panel, or the Viewer window while that follows its window; otherwise
/// it is in a window kept off screen, so pages always have a size.
extension Viewer {
  /// The app's Viewer window, while the Viewer shows there instead of in its window's panel. The quick conversation keeps its panel.
  var viewerWindow: ViewerWindow? {
    let window = services.windows.viewerWindow

    return window.isEnabled && projectWindow.isProject ? window : nil
  }
  /// The Viewer window, while in use, follows the Viewer's window.
  private var isCurrent: Bool { viewerWindow.map { $0.followed === projectWindow } ?? true }
  /// The Viewer window is open, or the window shows its panel.
  var wantsShown: Bool { viewerWindow?.isShown ?? projectWindow.showsViewer }
  /// On screen in its window's panel or in the Viewer window.
  var isOnScreen: Bool { !isClosed && isPlaced && wantsShown && isCurrent }
  /// On screen with its panel open, for commands: a divider drag or a narrow window can collapse the panel while the window still
  /// wants it, and the Viewer window can be minimized while open.
  var isVisible: Bool { isOnScreen && (viewerWindow.map { $0.window?.isMiniaturized != true } ?? projectWindow.isViewerExpanded) }
  /// The view for the window's right panel or the Viewer window, while the Viewer is shown.
  var attachedController: ViewerViewController? { isPlaced && wantsShown ? viewController : nil }
  /// The window for the Viewer's alerts: the one it shows in, else its project window.
  var window: NSWindow? { isOnScreen ? viewController.view.window : projectWindow.window }

  /// Opens the Viewer without taking the keyboard, unless the Viewer window follows another window.
  func show() {
    guard isCurrent else { return }

    setShown(true)
    place()
    viewerWindow?.bringForward()
    projectWindow.expandViewer()
  }

  func hide() {
    handBackKeyboard()
    guard isCurrent else { return }

    setShown(false)
    place()
  }

  /// A Viewer that holds the keyboard in its project window, and is about to leave it, hands the keyboard back to the prompt.
  func handBackKeyboard() {
    let holder = viewController.view.window

    if let responder = holder?.firstResponder as? NSView, responder.isDescendant(of: viewController.view), holder === projectWindow.window, let conversation {
      holder?.makeFirstResponder(conversation.focusView)
    }
  }

  private func setShown(_ shown: Bool) {
    if let viewerWindow { viewerWindow.isShown = shown } else { projectWindow.showsViewer = shown }
  }

  /// Puts the view where it belongs now. Runs when the Viewer shows or hides, when its window gets its first conversation, and when the
  /// Viewer window follows another window. A current Viewer that shows gets placed, with an item selected.
  func place() {
    guard !isClosed else { return }

    let isCurrent = isCurrent

    if wantsShown, isCurrent {
      isPlaced = true
      update()
    }

    guard isPlaced else {
      if isCurrent { projectWindow.placeViewer() }

      return
    }

    if !(wantsShown && isCurrent) { shelve() }

    if isCurrent { projectWindow.placeViewer() }

    refresh()
  }

  /// Moves the view into the off-screen window.
  private func shelve() {
    let window = shelf ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    shelf = window

    guard let content = window.contentView, viewController.view.superview !== content else { return }

    viewController.removeFromParent()
    viewController.view.removeFromSuperview()
    viewController.view.frame = content.bounds
    viewController.view.autoresizingMask = [.width, .height]
    viewController.view.translatesAutoresizingMaskIntoConstraints = true
    content.addSubview(viewController.view)
    viewController.toolbar = nil
  }
}
