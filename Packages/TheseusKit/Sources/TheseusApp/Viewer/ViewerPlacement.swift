import AppKit

/// Where a Viewer's view sits. Shown, it fills the right panel of the conversation's window while that conversation is on screen;
/// otherwise it is in a window kept off screen, so pages always have a size.
extension Viewer {
  /// On screen in the conversation window's panel.
  var isOnScreen: Bool { !isClosed && isPlaced && wantsShown && conversation.isShown }
  /// On screen with its panel open, for commands: a divider drag or a narrow window can collapse the panel while the window still wants it.
  var isVisible: Bool { isOnScreen && conversation.projectWindow.isViewerExpanded }
  /// The view for the window's right panel, while the Viewer is shown attached.
  var attachedController: ViewerViewController? { isPlaced && wantsShown ? viewController : nil }

  /// Opens the window's Viewer without taking the keyboard. A conversation off screen, such as one whose browser tools run in the
  /// background, opens it when it comes on screen.
  func show() {
    guard conversation.isShown else {
      opensWhenShown = true
      return
    }

    conversation.projectWindow.showsViewer = true
    place()
    conversation.projectWindow.expandViewer()
  }

  /// A Viewer that held the keyboard hands it back to the prompt.
  func hide() {
    let window = viewController.view.window

    if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: viewController.view), window === conversation.window { window?.makeFirstResponder(conversation.focusView) }

    opensWhenShown = false
    guard conversation.isShown else { return }

    conversation.projectWindow.showsViewer = false
    place()
  }

  /// Puts the view where it belongs now. Runs when the Viewer shows or hides, and when its conversation comes on screen or leaves it.
  /// A conversation on screen while the Viewer shows gets its Viewer placed, with an item selected.
  func place() {
    guard !isClosed else { return }

    let isCurrent = conversation.isShown

    if opensWhenShown, isCurrent {
      opensWhenShown = false
      conversation.projectWindow.showsViewer = true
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
