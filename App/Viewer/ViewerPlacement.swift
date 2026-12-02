import AppKit

/// Where a Viewer's view sits. Shown and attached it fills the right panel of the conversation's window while that conversation is on
/// screen; otherwise it is in the Viewer's own window, which is on screen only for a Viewer shown detached, so pages always have a size.
extension Viewer {
  var isDetached: Bool { UserDefaults.standard.bool(forKey: Self.detachedKey) }
  /// Whether the Viewer shows, the same for every conversation and kept across launches. Setting it places every Viewer.
  var wantsShown: Bool {
    get { UserDefaults.standard.bool(forKey: Self.shownKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: Self.shownKey)
      NotificationCenter.default.post(name: Self.settingsChanged, object: nil)
    }
  }
  /// On screen in the panel or in its own window.
  var isOnScreen: Bool { !isClosed && isPlaced && wantsShown && conversation.isShown }
  /// The view for the window's right panel, while the Viewer is shown attached.
  var attachedController: ViewerViewController? { isPlaced && wantsShown && !isDetached ? viewController : nil }

  /// Brings the Viewer on screen where it was last kept, without taking the keyboard. A conversation off screen, such as one whose
  /// browser tools run in the background, leaves the panel as the user set it.
  func show() {
    if conversation.isShown { wantsShown = true }
  }

  /// A Viewer that held the keyboard hands it back to the prompt.
  func hide() {
    let window = viewController.view.window

    if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: viewController.view), window === conversation.window { window?.makeFirstResponder(conversation.focusView) }

    wantsShown = false
  }

  /// Puts the view where it belongs now. Runs when the Viewer shows or hides, when its conversation comes on screen or leaves it, and
  /// when the detached default changes. A conversation on screen while the Viewer shows gets its Viewer placed, with an item selected.
  func place() {
    guard !isClosed else { return }

    let isCurrent = conversation.isShown

    if wantsShown, isCurrent {
      isPlaced = true
      list()
    }

    guard isPlaced else {
      if isCurrent { conversation.host.placeViewer() }

      return
    }

    if wantsShown && !isDetached && isCurrent {
      windowController.window?.orderOut(nil)
      conversation.host.placeViewer()
    } else {
      windowController.host(viewController)

      if isCurrent { conversation.host.placeViewer() }

      if wantsShown && isCurrent { windowController.window?.orderFront(nil) } else { windowController.window?.orderOut(nil) }
    }

    viewController.refresh()
  }
}
