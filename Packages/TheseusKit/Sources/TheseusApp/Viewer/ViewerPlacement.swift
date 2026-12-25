import AppKit

/// Where a Viewer's view sits. Shown, it fills the right panel of the conversation's window while that conversation is on screen, or
/// the Viewer window while that follows the conversation's window; otherwise it is in a window kept off screen, so pages always have
/// a size.
extension Viewer {
  /// The app's Viewer window, while the Viewer shows there instead of in its window's panel. The quick conversation keeps its panel.
  var viewerWindow: ViewerWindow? {
    let window = services.windows.viewerWindow

    return window.isEnabled && conversation.projectWindow.isProject ? window : nil
  }
  /// The conversation is on screen in its window, and the Viewer window, while in use, follows that window.
  private var isCurrent: Bool { conversation.isShown && viewerWindow.map { $0.followed === conversation.projectWindow } ?? true }
  /// The Viewer window is open, or the conversation's window shows its panel, for every conversation in it.
  var wantsShown: Bool { viewerWindow?.isShown ?? conversation.projectWindow.showsViewer }
  /// On screen in the conversation window's panel or in the Viewer window.
  var isOnScreen: Bool { !isClosed && isPlaced && wantsShown && isCurrent }
  /// On screen with its panel open, for commands: a divider drag or a narrow window can collapse the panel while the window still
  /// wants it, and the Viewer window can be minimized while open.
  var isVisible: Bool { isOnScreen && (viewerWindow.map { $0.window?.isMiniaturized != true } ?? conversation.projectWindow.isViewerExpanded) }
  /// The view for the window's right panel or the Viewer window, while the Viewer is shown.
  var attachedController: ViewerViewController? { isPlaced && wantsShown ? viewController : nil }
  /// The window for the Viewer's alerts: the one it shows in, else its conversation's.
  var window: NSWindow? { isOnScreen ? viewController.view.window : conversation.window }

  /// Opens the Viewer without taking the keyboard. A conversation off screen, such as one whose browser tools run in the background,
  /// opens it when it comes on screen, or when the Viewer window follows its window.
  func show() {
    guard isCurrent else {
      opensWhenShown = true
      return
    }

    setShown(true)
    place()
    viewerWindow?.bringForward()
    conversation.projectWindow.expandViewer()
  }

  func hide() {
    handBackKeyboard()
    opensWhenShown = false
    guard isCurrent else { return }

    setShown(false)
    place()
  }

  /// A Viewer that holds the keyboard in the conversation's window, and is about to leave it, hands the keyboard back to the prompt.
  func handBackKeyboard() {
    let holder = viewController.view.window

    if let responder = holder?.firstResponder as? NSView, responder.isDescendant(of: viewController.view), holder === conversation.window { holder?.makeFirstResponder(conversation.focusView) }
  }

  private func setShown(_ shown: Bool) {
    if let viewerWindow { viewerWindow.isShown = shown } else { conversation.projectWindow.showsViewer = shown }
  }

  /// Puts the view where it belongs now. Runs when the Viewer shows or hides, when its conversation comes on screen or leaves it, and
  /// when the Viewer window follows another window. A current conversation while the Viewer shows gets its Viewer placed, with an item
  /// selected.
  func place() {
    guard !isClosed else { return }

    let isCurrent = isCurrent

    if opensWhenShown, isCurrent {
      opensWhenShown = false
      setShown(true)
    }

    if wantsShown, isCurrent {
      isPlaced = true
      update()
    }

    guard isPlaced else {
      if isCurrent { conversation.projectWindow.placeViewer() }

      return
    }

    if !(wantsShown && isCurrent) { shelve() }

    if isCurrent { conversation.projectWindow.placeViewer() }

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
