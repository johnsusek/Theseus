import AppKit

/// The helper is never the active app, so it has no key window for the app to hand a key press to. Key events go to the window they name.
final class HelperApplication: NSApplication {
  /// Controls draw without their accent color in an app that is not active.
  override var isActive: Bool { true }

  override func sendEvent(_ event: NSEvent) {
    guard [.keyDown, .keyUp].contains(event.type), let window = event.window as? HelperWindow else { return super.sendEvent(event) }

    window.press(event)
  }
}

/// The helper window is never on screen, so it claims key status to keep focus rings, carets and text input working.
final class HelperWindow: NSWindow {
  override var isKeyWindow: Bool { true }
  override var canBecomeKey: Bool { true }

  private static let editing: [String: Selector] = [
    "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)), "v": #selector(NSText.paste(_:)), "z": Selector(("undo:")), "Z": Selector(("redo:"))
  ]

  /// Hands a key press to the view, as the app would: a key equivalent first, then the editing commands a menu bar would have carried.
  func press(_ event: NSEvent) {
    guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return sendEvent(event) }

    if performKeyEquivalent(with: event) { return }

    let characters = event.charactersIgnoringModifiers ?? ""

    if let command = Self.editing[event.modifierFlags.contains(.shift) ? characters.uppercased() : characters], firstResponder?.tryToPerform(command, with: nil) == true { return }

    sendEvent(event)
  }
}
