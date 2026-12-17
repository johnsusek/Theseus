import AppKit
import ArtifactWire

/// The tab's input as events of the helper window. Mouse and key events go through the app's queue, where a control that tracks the
/// mouse finds the events that follow its press.
extension Stage {
  /// A point measured from the view's top left corner, as the window measures it.
  private func windowPoint(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: x, y: backdrop.bounds.height - y) }

  func mouse(_ input: MouseInput) {
    let type: NSEvent.EventType

    switch input.phase {
    case .down: type = input.isRight ? .rightMouseDown : .leftMouseDown
    case .dragged: type = input.isRight ? .rightMouseDragged : .leftMouseDragged
    case .up: type = input.isRight ? .rightMouseUp : .leftMouseUp
    case .moved: type = .mouseMoved
    }

    // A press over an open sheet or popover goes to it, and what follows the press goes where the press went.
    let point = window.convertPoint(toScreen: windowPoint(input.x, input.y))
    let target = [.dragged, .up].contains(input.phase) ? mouseTarget ?? window : window(at: point)

    mouseTarget = input.phase == .down ? target : input.phase == .up ? nil : mouseTarget

    guard let event = NSEvent.mouseEvent(with: type, location: target.convertPoint(fromScreen: point), modifierFlags: NSEvent.ModifierFlags(rawValue: input.modifiers), timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: input.phase == .moved ? 0 : input.clicks, pressure: [.down, .dragged].contains(input.phase) ? 1 : 0) else {
      return report("A mouse event could not be made.")
    }

    NSApp.postEvent(event, atStart: false)
    guard input.isRight, input.phase == .down else { return }

    // The marker is handled once the press is, after any menu it opened has closed, so if no menu said it opened by then, none did.
    guard let marker = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: HelperApplication.markerSubtype, data1: 0, data2: 0) else { return }

    isAwaitingContextMenu = true
    NSApp.postEvent(marker, atStart: false)
  }

  func key(_ input: KeyInput) {
    // An open menu tracks the keyboard itself and never sees these events, so Escape closes it here.
    if let trackingMenu, input.isDown, input.keyCode == 53 { return trackingMenu.cancelTracking() }

    guard let event = NSEvent.keyEvent(with: input.isDown ? .keyDown : .keyUp, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: input.modifiers), timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: input.characters, charactersIgnoringModifiers: input.charactersIgnoringModifiers, isARepeat: input.isRepeat, keyCode: input.keyCode) else {
      return report("A key event could not be made.")
    }

    NSApp.postEvent(event, atStart: false)
  }

  /// Moves the innermost scroll view under the point that can still go that way. A wheel event made here names no window, and a
  /// scroll view drops one that does not.
  func scroll(_ input: ScrollInput) {
    var view = backdrop.hitTest(windowPoint(input.x, input.y))

    while let scrollView = view?.enclosingScrollView {
      let clip = scrollView.contentView
      let moved = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: input.deltaX, dy: clip.isFlipped ? input.deltaY : -input.deltaY))

      if moved.origin != clip.bounds.origin {
        clip.scroll(to: moved.origin)
        return scrollView.reflectScrolledClipView(clip)
      }

      view = scrollView
    }
  }
}
